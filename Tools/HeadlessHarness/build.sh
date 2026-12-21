#!/bin/bash
set -euo pipefail

TOOL_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$TOOL_DIR/../.." && pwd)"
BUILD_DIR="$TOOL_DIR/.build"
SRC_DIR="$BUILD_DIR/src"
LIB_DIR="$BUILD_DIR/lib"
JM_DIR="$ROOT/JMZeta80/JMZeta80"

if [ ! -d "$JM_DIR" ]; then
    echo "error: no existe $JM_DIR (clona/coloca el repo JMZeta80 anidado)" >&2
    exit 1
fi

rm -rf "$SRC_DIR" "$LIB_DIR" "$BUILD_DIR/harness" "$BUILD_DIR/disasm"
mkdir -p "$SRC_DIR/jm" "$SRC_DIR/sems" "$LIB_DIR"

cp "$JM_DIR"/*.swift "$SRC_DIR/jm/"
cp "$TOOL_DIR/support/JMZeta80Debug.swift" "$SRC_DIR/jm/"

cp "$ROOT/Sems/Clock.swift" \
   "$ROOT/Sems/Timings48k.swift" \
   "$ROOT/Sems/Extensions.swift" \
   "$ROOT/Sems/VirtualMachine.swift" \
   "$ROOT/Sems/VmScreen.swift" \
   "$ROOT/Sems/AudioStreamer.swift" \
   "$SRC_DIR/sems/"
cp "$ROOT/Sems/Bus"/*.swift "$SRC_DIR/sems/"
cp "$ROOT/Sems/Ula"/*.swift "$SRC_DIR/sems/"
cp "$ROOT/Sems/Tape"/*.swift "$SRC_DIR/sems/"
cp "$ROOT/Sems/Disassembler"/*.swift "$SRC_DIR/sems/"

python3 "$TOOL_DIR/patch_sources.py" "$SRC_DIR/sems"

echo "Compilando JMZeta80..."
xcrun swiftc -O -swift-version 5 \
    -emit-library -emit-module -module-name JMZeta80 \
    -emit-module-path "$LIB_DIR/JMZeta80.swiftmodule" \
    -o "$LIB_DIR/libJMZeta80.dylib" \
    "$SRC_DIR/jm"/*.swift

echo "Compilando SemsCore..."
xcrun swiftc -O -swift-version 5 -enable-testing \
    -emit-library -emit-module -module-name SemsCore \
    -I "$LIB_DIR" -L "$LIB_DIR" -lJMZeta80 \
    -Xlinker -rpath -Xlinker "$LIB_DIR" \
    -emit-module-path "$LIB_DIR/SemsCore.swiftmodule" \
    -o "$LIB_DIR/libSemsCore.dylib" \
    "$SRC_DIR/sems"/*.swift

echo "Compilando harness y disasm..."
xcrun swiftc -O -swift-version 5 \
    -I "$LIB_DIR" -L "$LIB_DIR" -lSemsCore -lJMZeta80 \
    -Xlinker -rpath -Xlinker "$LIB_DIR" \
    -o "$BUILD_DIR/harness" \
    "$TOOL_DIR/main.swift"

xcrun swiftc -O -swift-version 5 \
    -I "$LIB_DIR" -L "$LIB_DIR" -lSemsCore -lJMZeta80 \
    -Xlinker -rpath -Xlinker "$LIB_DIR" \
    -o "$BUILD_DIR/disasm" \
    "$TOOL_DIR/disasm.swift"

echo "OK: $BUILD_DIR/harness"
echo "    $BUILD_DIR/disasm"
