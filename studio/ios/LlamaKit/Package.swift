// swift-tools-version: 5.9
import PackageDescription

// Builds without llama.cpp: LlamaKit is a stand-in that reports itself
// unavailable, so a fresh clone still builds and runs. build-llama.sh builds
// llama.xcframework and writes Package@swift-6.0.swift beside this file, which
// Swift then picks instead, with the framework linked. Neither is checked in.
let package = Package(
    name: "LlamaKit",
    platforms: [.iOS(.v17)],
    products: [.library(name: "LlamaKit", targets: ["LlamaKit"])],
    targets: [.target(name: "LlamaKit")]
)
