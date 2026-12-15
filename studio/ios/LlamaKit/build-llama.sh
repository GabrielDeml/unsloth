#!/bin/bash
# Builds llama.xcframework (iOS device + iOS Simulator) from llama.cpp at a
# pinned release and puts it beside Package.swift. The framework is not checked
# in: without it the app still builds and runs, with no downloadable models.
#
#   ./build-llama.sh
#
# Needs Xcode, git and CMake (brew install cmake). Takes about 10-20 minutes.
set -euo pipefail

TAG="b12977"                                            # llama.cpp release v1.1.1
COMMIT="1579b02545274244eb159d204218d8dfab37baf0"
REPO="https://github.com/ggml-org/llama.cpp.git"

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORK="$HERE/.work"
SOURCE="$WORK/llama.cpp"

command -v cmake >/dev/null || { echo "CMake is missing. Install it with: brew install cmake" >&2; exit 1; }
command -v xcodebuild >/dev/null || { echo "Xcode's command line tools are missing." >&2; exit 1; }

rm -rf "$WORK"
mkdir -p "$WORK"
git clone --depth 1 --branch "$TAG" "$REPO" "$SOURCE"

FOUND="$(git -C "$SOURCE" rev-parse HEAD)"
if [ "$FOUND" != "$COMMIT" ]; then
    echo "llama.cpp $TAG is at $FOUND, expected $COMMIT. Nothing was built." >&2
    rm -rf "$WORK"
    exit 1
fi

(cd "$SOURCE" && ./build-xcframework.sh ios-sim ios-device)

BUILT="$SOURCE/build-apple/llama.xcframework"
[ -f "$BUILT/Info.plist" ] || { echo "The build did not produce llama.xcframework." >&2; exit 1; }

rm -rf "$HERE/llama.xcframework" "$HERE/Package@swift-6.0.swift"
mv "$BUILT" "$HERE/llama.xcframework"
rm -rf "$WORK"

# The manifest that links the framework. It is its own file because Xcode caches
# what Package.swift evaluated to, and would go on building the stand-in. Swift
# picks it only if its tools version is above Package.swift's.
cat > "$HERE/Package@swift-6.0.swift" <<'MANIFEST'
// swift-tools-version: 5.10
// Written by build-llama.sh. To go back to building without llama.cpp, delete
// this file and llama.xcframework.
import PackageDescription

let package = Package(
    name: "LlamaKit",
    platforms: [.iOS(.v17)],
    products: [.library(name: "LlamaKit", targets: ["LlamaKit"])],
    targets: [
        .target(name: "LlamaKit", dependencies: ["llama"]),
        .binaryTarget(name: "llama", path: "llama.xcframework"),
    ]
)
MANIFEST
echo "Built $HERE/llama.xcframework"
