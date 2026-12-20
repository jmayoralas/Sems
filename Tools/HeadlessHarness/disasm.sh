#!/bin/bash
set -euo pipefail

TOOL_DIR="$(cd "$(dirname "$0")" && pwd)"
BUILD_DIR="$TOOL_DIR/.build"
DISASM="$BUILD_DIR/disasm"

if [ "$#" -lt 2 ] || [ "$#" -gt 3 ]; then
    echo "Uso: disasm.sh <mem-file> <startHex> [endHex]" >&2
    echo "Ejemplo: disasm.sh trace.txt.mem BF55 BFE8" >&2
    exit 1
fi

if [ ! -x "$DISASM" ]; then
    echo "disasm no está compilado; ejecutando build.sh..." >&2
    "$TOOL_DIR/build.sh"
fi

if [ "$#" -eq 2 ]; then
    END="$(printf '%X' $((16#$2 + 0x100)))"
    exec "$DISASM" "$1" "$2" "$END"
else
    exec "$DISASM" "$1" "$2" "$3"
fi
