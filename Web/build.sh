#!/bin/bash
# Builds "Tarteesh in browser.html" from the engine sources and the files in this folder.
# Needs Swift 6.0.3, the matching WebAssembly SDK from github.com/swiftwasm/swift/releases, Node and Python 3.
#   WASM_SDK   the unpacked swift-wasm-6.0.3-RELEASE-wasm32-unknown-wasi.artifactbundle
#   SWIFTC     the compiler, if it is not the swiftc on your path
set -e
cd "$(dirname "$0")"
: "${WASM_SDK:?Set WASM_SDK to the unpacked Swift WebAssembly SDK}"
SWIFTC="${SWIFTC:-swiftc}"
[ -d node_modules ] || npm ci
rm -rf src; mkdir src
for f in Geometry Document InkField ContourTracer EdgeAnalysis EdgeRefiner CurveFitter RefineEngine Editing Extrema Tips MasterFitter; do sed 's/^import Foundation/import WASILibc/' "../Sources/TarteeshCore/$f.swift" > src/$f.swift; done
cp Bridge.swift src/
B="$WASM_SDK/6.0.3-RELEASE-wasm32-unknown-wasi/wasm32-unknown-wasi"
"$SWIFTC" -target wasm32-unknown-wasi -sdk "$B"/WASI.sdk -resource-dir "$B"/swift.xctoolchain/usr/lib/swift_static -static-stdlib -O -wmo -parse-as-library -swift-version 5 -module-name TarteeshWeb src/*.swift -o engine.wasm \
 -Xclang-linker -mexec-model=reactor -Xclang-linker -resource-dir -Xclang-linker "$B"/swift.xctoolchain/usr/lib/swift_static/clang -Xlinker --gc-sections -Xlinker --strip-all -Xlinker -z -Xlinker stack-size=1048576 -enable-experimental-feature Extern
node_modules/.bin/wasm-opt -O3 --enable-bulk-memory --enable-nontrapping-float-to-int --enable-sign-ext --strip-debug --strip-producers engine.wasm -o engine.opt.wasm
gzip -9 -n -f -k engine.opt.wasm
python3 assemble.py
