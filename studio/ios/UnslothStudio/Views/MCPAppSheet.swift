// SPDX-License-Identifier: AGPL-3.0-only
// Copyright 2026-present the Unsloth AI Inc. team. All rights reserved. See /studio/LICENSE.AGPL-3.0

import SwiftUI
import WebKit

/// How the web app hosts an MCP App view (`mcp-app-frame.tsx`), for the
/// phone: the same content security policy, and the same bridge messages.
enum MCPApp {
    /// `mcp__<server>__<tool>`, split as the web app's `splitMcpToolName`.
    static func split(_ name: String) -> (server: String, tool: String)? {
        guard name.hasPrefix("mcp__") else { return nil }
        let rest = name.dropFirst("mcp__".count)
        guard let separator = rest.range(of: "__"), separator.lowerBound > rest.startIndex else { return nil }
        return (String(rest[..<separator.lowerBound]), String(rest[separator.upperBound...]))
    }

    // MARK: Content security policy

    /// The server's `_mcp_app_domains` rule: a bare `*` or anything else
    /// that is not a host is dropped.
    private static let domainPattern = #"\A(?:(?:https?|wss?)://)?(?:\*\.)?(?:[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?\.)*[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?(?::[0-9]{1,5})?\z"#

    private static func domains(_ declared: JSONValue, localSchemes: Bool = true) -> [String] {
        // Joined and split again, as the web app passes them to the server.
        let joined = declared.array.compactMap(\.string).filter { !$0.isEmpty }.joined(separator: ",")
        var out: [String] = []
        for part in joined.split(separator: ",", omittingEmptySubsequences: false) {
            let candidate = part.trimmingCharacters(in: .whitespacesAndNewlines)
            if localSchemes, ["blob:", "data:"].contains(candidate.lowercased()) {
                out.append(candidate.lowercased())
            } else if candidate.range(of: domainPattern, options: .regularExpression) != nil {
                out.append(candidate)
            }
        }
        return Array(out.prefix(24))
    }

    /// The policy the server's `/mcp-app-frame` sends for the view's
    /// declared `ui.csp`, less `frame-ancestors` and `sandbox`, which a
    /// `<meta>` policy cannot carry (the web view is no frame, and its
    /// navigation is held by the coordinator). `network` is false when the
    /// view declared no host to load from.
    static func policy(_ csp: JSONValue) -> (policy: String, network: Bool) {
        let connect = domains(csp["connectDomains"])
        let resource = domains(csp["resourceDomains"])
        let frame = domains(csp["frameDomains"])
        let baseURI = domains(csp["baseUriDomains"], localSchemes: false)
        let network = (connect + resource + frame).contains { $0 != "blob:" && $0 != "data:" }
        // WebKit need not hand a `blob:` worker this `<meta>` policy, so
        // where the view may reach the network it gets none rather than one
        // free to reach any host. `data:` and `blob:` frames: the coordinator.
        let localWorkers = !network && resource.contains("blob:")
        let directives: [(String, [String])] = [
            ("default-src", []),
            ("script-src", ["'unsafe-inline'"] + resource),
            ("style-src", ["'unsafe-inline'"] + resource),
            ("img-src", ["data:", "blob:"] + resource),
            ("font-src", ["data:"] + resource),
            ("media-src", ["data:", "blob:"] + resource),
            ("connect-src", connect),
            ("frame-src", frame),
            ("worker-src", localWorkers ? ["blob:"] : []),
            ("object-src", []),
            ("base-uri", baseURI),
            ("form-action", []),
        ]
        let policy = directives
            .map { "\($0.0) \($0.1.isEmpty ? "'none'" : $0.1.joined(separator: " "))" }
            .joined(separator: "; ")
        return (policy, network)
    }

    /// The view's HTML with the policy as its very first element, before
    /// anything of the view's can run, and a phone viewport the view's own
    /// can still override. A leading doctype stays first, so the view keeps
    /// its rendering mode.
    static func document(_ html: String, policy: String) -> String {
        let head = "<meta http-equiv=\"Content-Security-Policy\" content=\"\(policy)\">"
            + "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">"
        let doctype = #"\A\x{FEFF}?\s*<!doctype[^>]*>"#
        if let range = html.range(of: doctype, options: [.regularExpression, .caseInsensitive]) {
            return html.replacingCharacters(in: range.upperBound..<range.upperBound, with: head)
        }
        return head + html
    }

    // MARK: Bridge

    static let messageName = "unslothMcpApp"

    /// The web app's `bridgeShim`: a message port stands in for
    /// `window.parent`, and what the view posts to it reaches the app.
    static let bridgeScript = """
    (() => { try {
      const native = window.webkit.messageHandlers.\(messageName);
      const channel = new MessageChannel(), port = channel.port1, host = channel.port2;
      const raw = port.postMessage.bind(port);
      Object.defineProperty(port, "postMessage", { configurable: true, writable: true,
        value: (m, a, b) => raw(m, Array.isArray(a) ? a : Array.isArray(b) ? b : []) });
      port.onmessage = (e) => window.dispatchEvent(new MessageEvent("message", { data: e.data, source: port }));
      host.onmessage = (e) => { try { native.postMessage(JSON.stringify(e.data)); } catch (error) {} };
      Object.defineProperty(window, "__unslothMcpAppHost", { value: (m) => host.postMessage(m) });
      for (const name of ["parent", "top"]) {
        try { Object.defineProperty(window, name, { value: port, configurable: true }); } catch (error) {}
      }
    } catch (error) {} })();
    """

    /// The web app's `RESIZE_FALLBACK`: a height for a view that never
    /// reports one.
    static let resizeFallback = """
    (()=>{let last=0;const post=()=>{const html=document.documentElement,prev=html.style.height;html.style.height="max-content";const h=Math.ceil(html.getBoundingClientRect().height);html.style.height=prev;if(h!==last){last=h;parent.postMessage({mcpAppHeight:h},"*");}};const ro=new ResizeObserver(post);ro.observe(document.documentElement);if(document.body)ro.observe(document.body);addEventListener("load",post);post();})();
    """

    /// The web app's `toolResultParams`: the server's blocks, with image
    /// bytes the stored result keeps apart put back in order.
    static func toolResultParams(_ ui: JSONValue, images: [JSONValue]) -> JSONValue {
        var next = 0
        var content: [JSONValue] = []
        for block in ui["content"].array {
            guard var fields = block.object else { continue }
            let embedded = fields["type"] == .string("resource") ? fields["resource"]?.object : nil
            let complete = embedded.map { $0["blob"] != nil || $0["text"] != nil }
                ?? (fields["type"] != .string("image") || fields["data"] != nil)
            if complete {
                content.append(block)
                continue
            }
            let image = images.indices.contains(next) ? images[next].object : nil
            next += 1
            guard let image else { continue }
            if var embedded {
                embedded["blob"] = image["data"]
                fields["resource"] = .object(embedded)
            } else {
                fields.merge(image) { $1 }
            }
            content.append(.object(fields))
        }
        var params: [String: JSONValue] = ["content": .array(content)]
        if let structured = ui.object?["structuredContent"] { params["structuredContent"] = structured }
        if let meta = ui["_meta"].object { params["_meta"] = .object(meta) }
        return .object(params)
    }
}

/// A link the view asked to open, waiting for the reader's answer.
struct MCPAppLink: Identifiable {
    let id = UUID()
    let request: JSONValue
    let url: URL
}

/// A tool call the view asked for that the chat's approval mode asks about
/// first, waiting for the reader's answer.
struct MCPAppToolAsk: Identifiable {
    let id = UUID()
    /// The name the server will look up, with hidden characters spelled out.
    let name: String
    /// The arguments an Allow would send, as the web app's card shows them.
    let arguments: String
    fileprivate let decide: (_ allow: Bool, _ always: Bool) -> Void
}

/// The host side of one view's JSON-RPC bridge. It answers what the web
/// app's host answers, with the same results, and asks the reader before
/// a tool runs where the web app asks.
@MainActor @Observable
final class MCPAppBridge {
    private static let heightRange: ClosedRange<Double> = 120...900
    /// Each call can hold a server worker for a minute.
    private static let maxInFlight = 8
    /// As many questions wait as in the web app; the first is on screen.
    private static let maxAsks = 8
    private static let reviewLimit = 20_000

    private(set) var height: Double = 320
    var pendingLink: MCPAppLink?
    private(set) var asks: [MCPAppToolAsk] = []

    @ObservationIgnored weak var webView: WKWebView?
    @ObservationIgnored private let chat: ChatStore
    @ObservationIgnored private let call: ToolCall
    @ObservationIgnored private let serverID: String
    @ObservationIgnored private let threadID: String
    @ObservationIgnored private var theme: String
    @ObservationIgnored private var initialized = false
    @ObservationIgnored private var viewOwnsSize = false
    @ObservationIgnored private var inFlight = 0
    /// The sheet has closed: a call that comes back late asks nobody.
    @ObservationIgnored private var closed = false
    /// After a declined link the view is not heard for a moment, so a view
    /// that keeps asking cannot keep the reader from reaching Done.
    @ObservationIgnored private var quietUntil = Date.distantPast

    private struct RPCError: Error {
        static let invalidParams = -32602
        static let methodNotFound = -32601
        static let internalError = -32603
        var code = internalError
        var message: String
    }

    init(chat: ChatStore, call: ToolCall, serverID: String, threadID: String, theme: String) {
        self.chat = chat
        self.call = call
        self.serverID = serverID
        self.threadID = threadID
        self.theme = theme
    }

    func setTheme(_ theme: String) {
        guard theme != self.theme else { return }
        self.theme = theme
        if initialized {
            notify("ui/notifications/host-context-changed", ["theme": .string(theme)])
        }
    }

    /// One message the view posted, as JSON text.
    func receive(_ body: String) {
        guard case .object(let message)? = try? JSONValue(data: Data(body.utf8)) else { return }
        if case .number(let reported)? = message["mcpAppHeight"] {
            if !viewOwnsSize { height = Self.clamp(reported) }
            return
        }
        guard message["jsonrpc"] == .string("2.0"), let method = message["method"]?.string else { return }
        let params = message["params"]?.object ?? [:]
        guard let id = message["id"] else {
            notification(method, params)
            return
        }
        if method == "ui/open-link" {
            openLink(id, params)
            return
        }
        Task {
            var reply: [String: JSONValue] = ["jsonrpc": .string("2.0"), "id": id]
            do {
                reply["result"] = try await answer(method, params)
            } catch let error as RPCError {
                reply["error"] = Self.error(error.code, error.message)
            } catch {
                reply["error"] = Self.error(RPCError.internalError, error.localizedDescription)
            }
            send(.object(reply))
        }
    }

    /// The reader's answer to a link the view asked to open.
    func answer(_ link: MCPAppLink, open: Bool) {
        if open {
            UIApplication.shared.open(link.url)
        } else {
            quietUntil = .now.addingTimeInterval(2)
        }
        send(.object([
            "jsonrpc": .string("2.0"),
            "id": link.request,
            "result": .object(open ? [:] : ["isError": .bool(true)]),
        ]))
    }

    /// The reader's answer to a tool call the view asked for. Always allow
    /// covers later calls of the tool in this chat, as for the model's calls.
    func answer(_ ask: MCPAppToolAsk, allow: Bool, always: Bool = false) {
        guard let index = asks.firstIndex(where: { $0.id == ask.id }) else { return }
        asks.remove(at: index)
        ask.decide(allow, allow && always)
    }

    /// The sheet is closing: calls still waiting for an answer are declined,
    /// and one that comes back from the server later is declined too.
    func close() {
        closed = true
        pendingLink = nil
        let waiting = asks
        asks = []
        for ask in waiting { ask.decide(false, false) }
    }

    // MARK: Messages

    private func answer(_ method: String, _ params: [String: JSONValue]) async throws -> JSONValue {
        switch method {
        case "ui/initialize":
            return initializeResult
        case "tools/call":
            return try await counted { try await self.callTool(params) }
        case "resources/read":
            return try await counted { try await self.readResource(params) }
        case "ui/request-display-mode":
            return .object(["mode": .string("inline")])
        default:
            throw RPCError(code: RPCError.methodNotFound, message: "Unsupported method: \(method)")
        }
    }

    private func notification(_ method: String, _ params: [String: JSONValue]) {
        switch method {
        case "ui/notifications/initialized":
            // Nothing may be sent before `initialized`; the input goes first.
            initialized = true
            notify("ui/notifications/tool-input", ["arguments": .object(call.argumentValues.object ?? [:])])
            let images = call.resultObject.map(ToolEnvelope.mcpAppImages(of:)) ?? []
            let result = MCPApp.toolResultParams(call.resultObject?["ui"] ?? .null, images: images)
            notify("ui/notifications/tool-result", result.object ?? [:])
        case "ui/notifications/size-changed":
            guard case .number(let reported)? = params["height"] else { return }
            viewOwnsSize = true
            height = Self.clamp(reported)
        default:
            // `notifications/message` only reaches the browser's console.
            break
        }
    }

    private var initializeResult: JSONValue {
        .object([
            "protocolVersion": .string("2026-01-26"),
            "hostInfo": .object(["name": .string("Unsloth"), "version": .string("1.0.0")]),
            "hostCapabilities": .object([
                "openLinks": .object([:]),
                "serverTools": .object(["listChanged": .bool(false)]),
                "serverResources": .object(["listChanged": .bool(false)]),
                "logging": .object([:]),
            ]),
            "hostContext": .object([
                "theme": .string(theme),
                "displayMode": .string("inline"),
                "availableDisplayModes": .array([.string("inline")]),
                "containerDimensions": .object(["maxHeight": .number(Self.heightRange.upperBound)]),
                "locale": .string(Locale.current.identifier(.bcp47)),
                "timeZone": .string(TimeZone.current.identifier),
                "platform": .string("mobile"),
            ]),
        ])
    }

    private func counted(_ work: () async throws -> JSONValue) async throws -> JSONValue {
        guard inFlight < Self.maxInFlight else { throw RPCError(message: "Too many requests in flight") }
        inFlight += 1
        defer { inFlight -= 1 }
        return try await work()
    }

    /// Always this view's own server, never one the view names.
    private func callTool(_ params: [String: JSONValue]) async throws -> JSONValue {
        guard let name = params["name"]?.string, !name.isEmpty else {
            throw RPCError(code: RPCError.invalidParams, message: "tools/call requires a tool name")
        }
        let arguments = params["arguments"]?.object ?? [:]
        // The same list the model's calls use, so one Always allow covers both.
        let toolKey = "mcp__\(serverID)__\(name)"
        let remembered = chat.tools.alwaysAllowed[threadID]?.contains(toolKey) ?? false
        var response: JSONValue
        do {
            response = try await chat.callMCPAppTool(
                serverID: serverID, name: name, arguments: arguments, approved: remembered, threadID: threadID
            )
        } catch APIError.server(let status, _) where status == 409 {
            // The chat's approval mode asks about this call, as the web app does.
            let (allow, always) = try await readerAllows(name, arguments)
            guard allow else {
                return .object([
                    "content": .array([.object([
                        "type": .string("text"), "text": .string("The user declined to run this tool call."),
                    ])]),
                    "isError": .bool(true),
                ])
            }
            response = try await chat.callMCPAppTool(
                serverID: serverID, name: name, arguments: arguments, approved: true, threadID: threadID
            )
            // After the call: a failed one must not approve later calls.
            if always { chat.tools.alwaysAllowed[threadID, default: []].insert(toolKey) }
        }
        var result: [String: JSONValue] = [
            "content": .array(response["content"].array),
            "isError": .bool(response["is_error"].bool ?? false),
        ]
        if !response["structured_content"].isNull { result["structuredContent"] = response["structured_content"] }
        if let meta = response["meta"].object { result["_meta"] = .object(meta) }
        return .object(result)
    }

    /// Puts the call to the reader. Questions wait in line, as in the web
    /// app; a view that asks for more than the line holds is told so.
    private func readerAllows(_ name: String, _ arguments: [String: JSONValue]) async throws -> (Bool, Bool) {
        guard !closed else { return (false, false) }
        guard asks.count < Self.maxAsks else {
            throw RPCError(message: "Too many tool requests are waiting")
        }
        // The server looks the name up trimmed.
        let shown = Self.forReview(name.trimmingCharacters(in: .whitespacesAndNewlines))
        let preview = Self.argumentsForReview(arguments)
        return await withCheckedContinuation { done in
            asks.append(MCPAppToolAsk(name: shown, arguments: preview) { done.resume(returning: ($0, $1)) })
        }
    }

    /// The web app's `forReview`: bidi and invisible characters as `\uXXXX`,
    /// so what the card shows cannot read reordered or hide text.
    static func forReview(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if scalar.properties.isDefaultIgnorableCodePoint || scalar.value == 0x2028 || scalar.value == 0x2029 {
                for unit in String(scalar).utf16 {
                    let hex = String(unit, radix: 16)
                    out.append(contentsOf: ("\\u" + String(repeating: "0", count: 4 - hex.count) + hex).unicodeScalars)
                }
            } else {
                out.append(scalar)
            }
        }
        return String(out)
    }

    /// The web app's `toolArgsForReview`: the arguments as they will be
    /// sent; a very long call says how much of it is not shown.
    static func argumentsForReview(_ arguments: [String: JSONValue]) -> String {
        guard !arguments.isEmpty else { return "" }
        guard let data = try? JSONSerialization.data(
            withJSONObject: JSONValue.object(arguments).any,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        ), let json = String(data: data, encoding: .utf8) else {
            return "(the arguments cannot be shown)"
        }
        let text = forReview(json)
        guard text.count > reviewLimit else { return text }
        let hidden = (text.count - reviewLimit).formatted()
        return text.prefix(reviewLimit) + "\n… \(hidden) more characters are sent but not shown"
    }

    private func readResource(_ params: [String: JSONValue]) async throws -> JSONValue {
        guard let uri = params["uri"]?.string, !uri.isEmpty else {
            throw RPCError(code: RPCError.invalidParams, message: "resources/read requires a uri")
        }
        let resource = try await chat.mcpAppResource(serverID: serverID, uri: uri, threadID: threadID)
        if !resource["contents"].array.isEmpty { return .object(["contents": resource["contents"]]) }
        var entry: [String: JSONValue] = ["uri": resource["uri"], "mimeType": resource["mime_type"]]
        if let blob = resource["blob"].string, !blob.isEmpty {
            entry["blob"] = .string(blob)
        } else {
            entry["text"] = resource["text"]
        }
        return .object(["contents": .array([.object(entry)])])
    }

    /// Web links only, each after the reader agrees, one at a time.
    private func openLink(_ id: JSONValue, _ params: [String: JSONValue]) {
        let url = params["url"]?.string.flatMap(URL.init(string:))
        guard let url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host() != nil else {
            reply(id, error: RPCError(code: RPCError.invalidParams, message: "Only http(s) links can be opened"))
            return
        }
        guard !closed, pendingLink == nil, Date.now >= quietUntil else {
            reply(id, error: RPCError(message: "Too many requests are waiting"))
            return
        }
        pendingLink = MCPAppLink(request: id, url: url)
    }

    private func reply(_ id: JSONValue, error: RPCError) {
        send(.object(["jsonrpc": .string("2.0"), "id": id, "error": Self.error(error.code, error.message)]))
    }

    private func notify(_ method: String, _ params: [String: JSONValue]) {
        send(.object(["jsonrpc": .string("2.0"), "method": .string(method), "params": .object(params)]))
    }

    private func send(_ message: JSONValue) {
        guard let webView, let data = try? JSON.encode(message.any) else { return }
        webView.callAsyncJavaScript(
            "window.__unslothMcpAppHost?.(JSON.parse(message))",
            arguments: ["message": String(decoding: data, as: UTF8.self)],
            in: nil, in: .page, completionHandler: nil
        )
    }

    private static func error(_ code: Int, _ message: String) -> JSONValue {
        .object(["code": .number(Double(code)), "message": .string(message)])
    }

    private static func clamp(_ height: Double) -> Double {
        min(max(height, heightRange.lowerBound), heightRange.upperBound)
    }
}

/// The interactive view an MCP tool returned, in a sandboxed web view: no
/// cookies, storage or token shared with the app, network only where the
/// view's declared policy allows it (none when it declares none), no
/// navigation away from the view, and only the bridge messages the web
/// app's host answers.
struct MCPAppSheet: View {
    let call: ToolCall
    let threadID: String
    /// Hands the chat to Full Studio; nil where Full Studio cannot open.
    let openInStudio: (() -> Void)?

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var page: (html: String, rules: WKContentRuleList?)?
    @State private var bridge: MCPAppBridge?
    @State private var failure: String?

    private var theme: String { colorScheme == .dark ? "dark" : "light" }

    var body: some View {
        NavigationStack {
            Group {
                if let page, let bridge {
                    ScrollView {
                        MCPAppWebView(html: page.html, rules: page.rules, bridge: bridge)
                            .frame(height: bridge.height)
                    }
                } else if let failure {
                    ContentUnavailableView(
                        "Interactive view unavailable",
                        systemImage: "exclamationmark.triangle",
                        description: Text(failure)
                    )
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.background)
            .navigationTitle(MCPApp.split(call.name)?.tool ?? "Interactive view")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                if let openInStudio {
                    ToolbarItem(placement: .bottomBar) {
                        Button("Open in Full Studio", action: openInStudio)
                    }
                }
            }
            // A view's script can ask by itself, so leaving the app always
            // takes the reader's answer, with the site named.
            .alert(
                "Open \(bridge?.pendingLink?.url.host() ?? "this site")?",
                isPresented: Binding(
                    get: { bridge?.pendingLink != nil },
                    set: { if !$0 { bridge?.pendingLink = nil } }
                ),
                presenting: bridge?.pendingLink
            ) { link in
                Button("Open") { bridge?.answer(link, open: true) }
                Button("Cancel", role: .cancel) { bridge?.answer(link, open: false) }
            } message: { _ in
                Text("The interactive view wants to open this site in your browser.")
            }
            // A tool the chat's approval mode asks about waits here for an
            // answer; Done stays in reach, and closing declines.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let bridge, let ask = bridge.asks.first {
                    MCPAppToolAskCard(ask: ask, waiting: bridge.asks.count - 1) { allow, always in
                        bridge.answer(ask, allow: allow, always: always)
                    }
                    .id(ask.id)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
                }
            }
        }
        .onDisappear { bridge?.close() }
        .onChange(of: colorScheme) { bridge?.setTheme(theme) }
        .task { await load() }
    }

    private func load() async {
        guard let server = MCPApp.split(call.name)?.server,
              let uri = call.resultObject?["ui"]["resourceUri"].string else {
            failure = "This result names no view."
            return
        }
        do {
            let resource = try await app.chat.mcpAppResource(serverID: server, uri: uri, threadID: threadID)
            let policy = MCPApp.policy(resource["ui"]["csp"])
            let rules = policy.network ? nil : try await HTMLPreview.ruleList()
            bridge = MCPAppBridge(chat: app.chat, call: call, serverID: server, threadID: threadID, theme: theme)
            page = (MCPApp.document(resource["text"].string ?? "", policy: policy.policy), rules)
        } catch is CancellationError {
        } catch {
            failure = error.localizedDescription
        }
    }
}

/// Allow, Always allow and Deny for a tool the view asked to run, with
/// the name and arguments an Allow would send.
private struct MCPAppToolAskCard: View {
    let ask: MCPAppToolAsk
    /// Other questions in line behind this one.
    let waiting: Int
    let answer: (_ allow: Bool, _ always: Bool) -> Void

    private var argumentsHeight: CGFloat {
        let lines = ask.arguments.split(separator: "\n", omittingEmptySubsequences: false).count
        return min(CGFloat(lines) * 17 + 16, 170)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Allow \(ask.name)?")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Theme.foreground)
                .lineLimit(3)
            Text("The interactive view wants to run this tool on its MCP server.")
                .font(.footnote)
                .foregroundStyle(Theme.mutedForeground)
            if !ask.arguments.isEmpty {
                ScrollView {
                    Text(ask.arguments)
                        .font(.caption.monospaced())
                        .foregroundStyle(Theme.foreground)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                }
                .frame(height: argumentsHeight)
                .background(Theme.codeBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .accessibilityLabel("Arguments: \(ask.arguments)")
            }
            if waiting > 0 {
                Text(waiting == 1 ? "1 more call is waiting." : "\(waiting) more calls are waiting.")
                    .font(.footnote)
                    .foregroundStyle(Theme.mutedForeground)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { buttons }
                VStack(alignment: .leading, spacing: 8) { buttons }
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Theme.border, lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.18), radius: 10, y: 2)
    }

    @ViewBuilder
    private var buttons: some View {
        Button {
            answer(true, false)
            Haptics.tap()
        } label: {
            capsule("Allow", primary: true)
        }
        Button {
            answer(true, true)
            Haptics.tap()
        } label: {
            capsule("Always allow", primary: false)
        }
        .accessibilityHint("Allows this tool for the rest of this chat without asking")
        Button {
            answer(false, false)
            Haptics.tap()
        } label: {
            capsule("Deny", primary: false)
        }
    }

    private func capsule(_ title: String, primary: Bool) -> some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .frame(minHeight: 34)
            .foregroundStyle(primary ? Theme.primaryForeground : Theme.foreground)
            .background(primary ? Theme.primary : Theme.secondary, in: Capsule())
    }
}

private struct MCPAppWebView: UIViewRepresentable {
    let html: String
    let rules: WKContentRuleList?
    let bridge: MCPAppBridge

    func makeCoordinator() -> Coordinator { Coordinator(bridge: bridge, offline: rules != nil) }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.defaultWebpagePreferences.preferredContentMode = .mobile
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.allowsInlineMediaPlayback = true
        let controller = configuration.userContentController
        if let rules { controller.add(rules) }
        controller.addUserScript(WKUserScript(
            source: HTMLPreview.memoryStorage, injectionTime: .atDocumentStart, forMainFrameOnly: false
        ))
        controller.addUserScript(WKUserScript(
            source: MCPApp.bridgeScript, injectionTime: .atDocumentStart, forMainFrameOnly: true
        ))
        controller.addUserScript(WKUserScript(
            source: MCPApp.resizeFallback, injectionTime: .atDocumentEnd, forMainFrameOnly: true
        ))
        controller.add(context.coordinator, contentWorld: .page, name: MCPApp.messageName)
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsLinkPreview = false
        // The sheet's background shows through a view that sets none.
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        bridge.webView = webView
        webView.loadHTMLString(html, baseURL: nil)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(
            forName: MCPApp.messageName, contentWorld: .page
        )
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        let bridge: MCPAppBridge
        /// The offline rule list holds every frame off the network.
        private let offline: Bool
        private var loaded = false

        init(bridge: MCPAppBridge, offline: Bool) {
            self.bridge = bridge
            self.offline = offline
        }

        /// No camera or microphone for a view, as in the web app's frame.
        func webView(
            _ webView: WKWebView,
            requestMediaCapturePermissionFor origin: WKSecurityOrigin,
            initiatedByFrame frame: WKFrameInfo,
            type: WKMediaCaptureType,
            decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void
        ) {
            decisionHandler(.deny)
        }

        /// Only the view's own document speaks for it, not a frame inside.
        func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            guard message.frameInfo.isMainFrame, let body = message.body as? String else { return }
            bridge.receive(body)
        }

        /// The view's document loads once and is never replaced, except to
        /// move within itself. Frames it builds load as its policy allows,
        /// except `data:` and `blob:` ones while it may reach the network:
        /// WebKit need not hand them the view's policy.
        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
        ) {
            guard let target = navigationAction.targetFrame, !navigationAction.shouldPerformDownload else {
                decisionHandler(.cancel)
                return
            }
            if !target.isMainFrame {
                let scheme = navigationAction.request.url?.scheme?.lowercased() ?? ""
                decisionHandler(offline || !["data", "blob"].contains(scheme) ? .allow : .cancel)
            } else if !loaded {
                loaded = true
                decisionHandler(.allow)
            } else {
                decisionHandler(Self.isWithinDocument(navigationAction.request.url, webView.url) ? .allow : .cancel)
            }
        }

        private static func isWithinDocument(_ url: URL?, _ current: URL?) -> Bool {
            guard let url, let current, url.fragment != nil else { return false }
            func base(_ url: URL) -> String {
                url.absoluteString.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)[0].description
            }
            return base(url) == base(current)
        }
    }
}
