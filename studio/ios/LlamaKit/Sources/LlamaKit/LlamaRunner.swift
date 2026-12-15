import Foundation

/// A GGUF file to run, and how much of it to hold in memory.
public struct LlamaFile: Sendable, Equatable {
    public var path: String
    /// The context window to open, capped by what the model was trained with.
    public var contextTokens: Int
    /// Free memory the load needs; less than this and it is refused.
    public var requiredBytes: Int64

    public init(path: String, contextTokens: Int, requiredBytes: Int64) {
        self.path = path
        self.contextTokens = contextTokens
        self.requiredBytes = requiredBytes
    }
}

/// A piece of a prompt. Control tokens are only read out of `special` pieces,
/// so text a person typed can never act as one.
public struct LlamaSegment: Sendable, Equatable {
    public var text: String
    public var special: Bool

    public init(_ text: String, special: Bool = false) {
        self.text = text
        self.special = special
    }
}

public struct LlamaSampling: Sendable, Equatable {
    public var temperature: Double
    public var topP: Double
    public var topK: Int
    public var minP: Double
    public var repetitionPenalty: Double
    public var presencePenalty: Double
    public var seed: UInt32?

    public init(
        temperature: Double, topP: Double, topK: Int, minP: Double,
        repetitionPenalty: Double, presencePenalty: Double, seed: UInt32?
    ) {
        self.temperature = temperature
        self.topP = topP
        self.topK = topK
        self.minP = minP
        self.repetitionPenalty = repetitionPenalty
        self.presencePenalty = presencePenalty
        self.seed = seed
    }
}

public enum LlamaEvent: Sendable {
    /// The prompt is being read: `processed` of `total` tokens so far.
    case prefill(processed: Int, total: Int)
    /// More of the reply, always whole characters.
    case text(String)
    /// Tokens per second over the reply so far.
    case speed(Double)
}

public struct LlamaResult: Sendable {
    public var promptTokens: Int
    public var completionTokens: Int
    /// The reply ended at the token limit or the end of the window, not by itself.
    public var hitLimit: Bool
    public var decodeMS: Double

    public init(promptTokens: Int, completionTokens: Int, hitLimit: Bool, decodeMS: Double) {
        self.promptTokens = promptTokens
        self.completionTokens = completionTokens
        self.hitLimit = hitLimit
        self.decodeMS = decodeMS
    }
}

public enum LlamaError: Error, Sendable, Equatable {
    /// This build has no llama.cpp in it.
    case unavailable
    case notEnoughMemory
    case loadFailed
    case contextFailed
    /// `shouldStop` said to stop.
    case stopped
    case decodeFailed(Int32)
}

public enum Llama {
    /// Whether llama.cpp is linked into this build. See build-llama.sh.
    public static var isAvailable: Bool {
        #if canImport(llama)
        true
        #else
        false
        #endif
    }
}

#if canImport(llama)
import llama
import os

/// Runs one GGUF model at a time. Every call names its file and loads it if
/// another one is in memory, so no call can act on the wrong model.
public actor LlamaRunner {
    public static let shared = LlamaRunner()

    // The C calls block for seconds, so they run on a queue of their own
    // instead of holding a thread of the cooperative pool.
    private let queue = DispatchSerialQueue(label: "LlamaKit.LlamaRunner", qos: .userInitiated)

    public nonisolated var unownedExecutor: UnownedSerialExecutor {
        queue.asUnownedSerialExecutor()
    }

    public private(set) var loadedPath: String?

    private var model: OpaquePointer?
    private var context: OpaquePointer?
    private var vocab: OpaquePointer?
    private var window = 0

    private static let batchSize = 512
    #if !targetEnvironment(simulator)
    private static let headroomBytes: Int64 = 250 * 1024 * 1024
    #endif

    private static let backend: Void = {
        llama_log_set({ level, text, _ in
            #if DEBUG
            if level == GGML_LOG_LEVEL_ERROR, let text {
                print(String(cString: text), terminator: "")
            }
            #endif
        }, nil)
        llama_backend_init()
    }()

    /// Loads `file`, replacing any other model, and returns its context window.
    public func load(_ file: LlamaFile) throws -> Int {
        try ensureLoaded(file)
        return window
    }

    public func unload() {
        if let context { llama_free(context) }
        if let model { llama_model_free(model) }
        context = nil
        model = nil
        vocab = nil
        window = 0
        loadedPath = nil
    }

    /// The number of tokens `segments` come to in `file`.
    public func count(_ segments: [LlamaSegment], in file: LlamaFile) throws -> Int {
        try ensureLoaded(file)
        return try tokenize(segments).count
    }

    /// Reads `segments` and writes a reply of at most `maxTokens` tokens.
    public func generate(
        _ segments: [LlamaSegment], in file: LlamaFile, sampling: LlamaSampling, maxTokens: Int,
        shouldStop: @Sendable () -> Bool, onEvent: @Sendable (LlamaEvent) -> Void
    ) throws -> LlamaResult {
        try ensureLoaded(file)
        do {
            return try run(segments, sampling: sampling, maxTokens: maxTokens, shouldStop: shouldStop, onEvent: onEvent)
        } catch let failure as ProcessFailure {
            // Unloaded here, after run has freed its batch. The next call loads
            // afresh, which also clears a GPU error that would stick to the context.
            unload()
            throw LlamaError.decodeFailed(failure.code)
        }
    }

    private func ensureLoaded(_ file: LlamaFile) throws {
        if loadedPath == file.path, context != nil { return }
        unload()
        _ = Self.backend

        #if !targetEnvironment(simulator)
        if Int64(os_proc_available_memory()) < file.requiredBytes { throw LlamaError.notEnoughMemory }
        #endif

        var params = llama_model_default_params()
        // Mapped, so the weights are paged in from the file and never locked.
        params.load_mode = LLAMA_LOAD_MODE_MMAP
        #if targetEnvironment(simulator)
        // The Simulator's Metal can't run the model, so only the CPU is offered.
        params.n_gpu_layers = 0
        var devices: [ggml_backend_dev_t?] = [ggml_backend_dev_by_type(GGML_BACKEND_DEVICE_TYPE_CPU), nil]
        let loaded = devices.withUnsafeMutableBufferPointer { list in
            var cpuOnly = params
            cpuOnly.devices = list.baseAddress
            return llama_model_load_from_file(file.path, cpuOnly)
        }
        #else
        params.n_gpu_layers = -1
        let loaded = llama_model_load_from_file(file.path, params)
        #endif
        guard let loaded else { throw LlamaError.loadFailed }

        let trained = Int(llama_model_n_ctx_train(loaded))
        let requested = max(1, trained > 0 ? min(file.contextTokens, trained) : file.contextTokens)
        let threads = Int32(max(1, min(8, ProcessInfo.processInfo.activeProcessorCount - 2)))

        var contextParams = llama_context_default_params()
        contextParams.n_ctx = UInt32(requested)
        contextParams.n_batch = UInt32(Self.batchSize)
        contextParams.n_ubatch = 256
        contextParams.n_seq_max = 1
        contextParams.n_threads = threads
        contextParams.n_threads_batch = threads
        contextParams.no_perf = true
        #if targetEnvironment(simulator)
        contextParams.op_offload = false
        #endif

        guard let created = llama_init_from_model(loaded, contextParams) else {
            llama_model_free(loaded)
            throw LlamaError.contextFailed
        }
        model = loaded
        context = created
        vocab = llama_model_get_vocab(loaded)
        window = Int(llama_n_ctx(created))
        loadedPath = file.path

        #if !targetEnvironment(simulator)
        if Int64(os_proc_available_memory()) < Self.headroomBytes {
            unload()
            throw LlamaError.notEnoughMemory
        }
        #endif
    }

    private func tokenize(_ segments: [LlamaSegment]) throws -> [llama_token] {
        guard let vocab else { throw LlamaError.contextFailed }
        var tokens: [llama_token] = []
        for (index, segment) in segments.enumerated() {
            let text = Array(segment.text.utf8CString)
            let length = Int32(text.count - 1)
            let addSpecial = index == 0
            var capacity = Int32(text.count + 8)
            var buffer = [llama_token](repeating: 0, count: Int(capacity))
            var found = llama_tokenize(vocab, text, length, &buffer, capacity, addSpecial, segment.special)
            if found < 0, found != Int32.min {
                capacity = -found
                buffer = [llama_token](repeating: 0, count: Int(capacity))
                found = llama_tokenize(vocab, text, length, &buffer, capacity, addSpecial, segment.special)
            }
            guard found >= 0 else { throw LlamaError.decodeFailed(found) }
            tokens += buffer.prefix(Int(found))
        }
        return tokens
    }

    private func run(
        _ segments: [LlamaSegment], sampling: LlamaSampling, maxTokens: Int,
        shouldStop: @Sendable () -> Bool, onEvent: @Sendable (LlamaEvent) -> Void
    ) throws -> LlamaResult {
        guard let context, let vocab else { throw LlamaError.contextFailed }
        let prompt = try tokenize(segments)
        // Nothing to sample from, or more than the window holds.
        guard !prompt.isEmpty, prompt.count <= window else { throw LlamaError.decodeFailed(-1) }

        // Hybrid models can't drop part of their state, so every reply reads the prompt afresh.
        llama_memory_clear(llama_get_memory(context), true)

        guard let batch = llama_batch_ext_init(context) else { throw LlamaError.contextFailed }
        defer { llama_batch_ext_free(batch) }

        // The batch holds n_batch tokens, which llama.cpp may have lowered.
        let chunk = max(1, min(Self.batchSize, Int(llama_n_batch(context))))
        var start = 0
        while start < prompt.count {
            try check(shouldStop)
            let end = min(start + chunk, prompt.count)
            llama_batch_ext_clear(batch)
            for position in start..<end {
                try add(prompt[position], at: position, logits: position == prompt.count - 1, to: batch)
            }
            try process(batch, in: context, shouldStop: shouldStop)
            start = end
            onEvent(.prefill(processed: end, total: prompt.count))
        }

        let sampler = makeSampler(sampling, vocab: vocab)
        defer { llama_sampler_free(sampler) }

        let clock = SuspendingClock()
        let began = clock.now
        var carry = UTF8Carry()
        var generated = 0
        var position = prompt.count
        var hitLimit = false

        while true {
            try check(shouldStop)
            // Also accepts the token, so the penalties see it.
            let token = llama_sampler_sample(sampler, context, -1)
            if llama_vocab_is_eog(vocab, token) { break }

            let text = carry.append(piece(token, vocab: vocab))
            if !text.isEmpty { onEvent(.text(text)) }
            generated += 1

            // The token is only read back when another one is wanted and it has a place in the window.
            if generated >= maxTokens || position >= window {
                hitLimit = true
                break
            }
            llama_batch_ext_clear(batch)
            try add(token, at: position, logits: true, to: batch)
            try process(batch, in: context, shouldStop: shouldStop)
            position += 1

            if generated % 16 == 0 {
                let seconds = Self.seconds(clock.now - began)
                if seconds > 0 { onEvent(.speed(Double(generated) / seconds)) }
            }
        }

        let rest = carry.flush()
        if !rest.isEmpty { onEvent(.text(rest)) }

        return LlamaResult(
            promptTokens: prompt.count, completionTokens: generated, hitLimit: hitLimit,
            decodeMS: Self.seconds(clock.now - began) * 1000
        )
    }

    private func check(_ shouldStop: @Sendable () -> Bool) throws {
        try Task.checkCancellation()
        if shouldStop() { throw LlamaError.stopped }
    }

    private func add(_ token: llama_token, at position: Int, logits: Bool, to batch: OpaquePointer) throws {
        let index = llama_batch_ext_add_token(batch, 0, token)
        guard index >= 0 else { throw LlamaError.decodeFailed(index) }
        var pos = llama_pos(position)
        llama_batch_ext_set_pos(batch, index, &pos)
        if logits { llama_batch_ext_set_output_logits(batch, index, true) }
    }

    private func process(_ batch: OpaquePointer, in context: OpaquePointer, shouldStop: @Sendable () -> Bool) throws {
        let code = llama_process(context, LLAMA_PROCESS_TYPE_DECODE, batch)
        guard code != 0 else { return }
        // Leaving the app revokes the GPU's work, which shows up here as an error.
        if shouldStop() { throw LlamaError.stopped }
        throw ProcessFailure(code: code)
    }

    private func makeSampler(_ sampling: LlamaSampling, vocab: OpaquePointer) -> UnsafeMutablePointer<llama_sampler> {
        var params = llama_sampler_chain_default_params()
        params.no_perf = true
        let chain = llama_sampler_chain_init(params)!
        if sampling.repetitionPenalty != 1 || sampling.presencePenalty != 0 {
            llama_sampler_chain_add(chain, llama_sampler_init_penalties(
                llama_vocab_n_tokens(vocab), 64, Float(sampling.repetitionPenalty), 0, Float(sampling.presencePenalty)
            ))
        }
        if sampling.topK > 0 {
            llama_sampler_chain_add(chain, llama_sampler_init_top_k(Int32(clamping: sampling.topK)))
        }
        if sampling.topP < 1 {
            llama_sampler_chain_add(chain, llama_sampler_init_top_p(Float(sampling.topP), 1))
        }
        if sampling.minP > 0 {
            llama_sampler_chain_add(chain, llama_sampler_init_min_p(Float(sampling.minP), 1))
        }
        if sampling.temperature <= 0 {
            llama_sampler_chain_add(chain, llama_sampler_init_greedy())
        } else {
            llama_sampler_chain_add(chain, llama_sampler_init_temp(Float(sampling.temperature)))
            let seed = sampling.seed ?? UInt32(truncatingIfNeeded: LLAMA_DEFAULT_SEED)
            llama_sampler_chain_add(chain, llama_sampler_init_dist(seed))
        }
        return chain
    }

    /// The bytes of `token` as text. Control tokens come out empty, so they never reach the reply.
    private func piece(_ token: llama_token, vocab: OpaquePointer) -> [UInt8] {
        var capacity: Int32 = 32
        var buffer = [CChar](repeating: 0, count: Int(capacity))
        var written = llama_token_to_piece(vocab, token, &buffer, capacity, 0, false)
        if written < 0 {
            capacity = -written
            buffer = [CChar](repeating: 0, count: Int(capacity))
            written = llama_token_to_piece(vocab, token, &buffer, capacity, 0, false)
        }
        return buffer.prefix(Int(max(0, written))).map { UInt8(bitPattern: $0) }
    }

    private static func seconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }
}

/// A llama_process error that isn't a stop: the model is unloaded before it is reported.
private struct ProcessFailure: Error {
    let code: Int32
}

/// Holds back the bytes of a character split across tokens until the rest arrives.
private struct UTF8Carry {
    private var pending: [UInt8] = []

    mutating func append(_ bytes: [UInt8]) -> String {
        pending += bytes
        let whole = completeLength()
        guard whole > 0 else { return "" }
        let text = String(decoding: pending[..<whole], as: UTF8.self)
        pending.removeFirst(whole)
        return text
    }

    /// What is left at the end. An unfinished character is dropped.
    mutating func flush() -> String {
        defer { pending = [] }
        return String(bytes: pending, encoding: .utf8) ?? ""
    }

    /// The length of `pending` without a trailing character that is still missing bytes.
    private func completeLength() -> Int {
        var index = pending.count - 1
        while index >= 0, pending.count - index <= 4 {
            let byte = pending[index]
            if byte & 0xC0 != 0x80 {
                let needed: Int
                switch byte {
                case 0xF0...0xF7: needed = 4
                case 0xE0...0xEF: needed = 3
                case 0xC0...0xDF: needed = 2
                default: needed = 1
                }
                return pending.count - index < needed ? index : pending.count
            }
            index -= 1
        }
        return pending.count
    }
}

#else

/// The stand-in for a build without llama.xcframework: every call is refused.
public actor LlamaRunner {
    public static let shared = LlamaRunner()

    public private(set) var loadedPath: String?

    /// Loads `file`, replacing any other model, and returns its context window.
    public func load(_ file: LlamaFile) throws -> Int { throw LlamaError.unavailable }

    public func unload() {}

    /// The number of tokens `segments` come to in `file`.
    public func count(_ segments: [LlamaSegment], in file: LlamaFile) throws -> Int { throw LlamaError.unavailable }

    /// Reads `segments` and writes a reply of at most `maxTokens` tokens.
    public func generate(
        _ segments: [LlamaSegment], in file: LlamaFile, sampling: LlamaSampling, maxTokens: Int,
        shouldStop: @Sendable () -> Bool, onEvent: @Sendable (LlamaEvent) -> Void
    ) throws -> LlamaResult { throw LlamaError.unavailable }
}

#endif
