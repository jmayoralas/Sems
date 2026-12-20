#!/bin/bash
set -euo pipefail

TOOL_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$TOOL_DIR/../.." && pwd)"
BUILD_DIR="$TOOL_DIR/.build"
HARNESS="$BUILD_DIR/harness"
ROM="$ROOT/Sems/Assets.xcassets/Rom48k.dataset/48.rom"

usage() {
    cat <<'EOF'
Uso: run.sh <tap> [outputTrace] [maxFrames] [ringCapacity]

  tap            Ruta al fichero .tap a reproducir
  outputTrace    Ruta de la traza (por defecto Tools/HeadlessHarness/.build/trace.txt)
  maxFrames      Límite de frames emulados (por defecto 5000)
  ringCapacity   Instrucciones en el buffer circular (por defecto 131072)
EOF
}

if [ "${1:-}" = "--rebuild" ]; then
    shift
    "$TOOL_DIR/build.sh"
fi

if [ "$#" -lt 1 ] || [ "$1" = "-h" ] || [ "$1" = "--help" ]; then
    usage
    exit 1
fi

if [ ! -x "$HARNESS" ] || [ ! -x "$BUILD_DIR/disasm" ]; then
    echo "El arnés no está compilado; ejecutando build.sh..." >&2
    "$TOOL_DIR/build.sh"
fi

TAP="$1"
OUTPUT="${2:-$BUILD_DIR/trace.txt}"
MAX_FRAMES="${3:-5000}"
RING_CAPACITY="${4:-131072}"

if [ ! -f "$TAP" ]; then
    echo "error: no existe el fichero .tap: $TAP" >&2
    exit 1
fi

mkdir -p "$(dirname "$OUTPUT")"
exec "$HARNESS" "$TAP" "$OUTPUT" "$ROM" "$MAX_FRAMES" "$RING_CAPACITY"
