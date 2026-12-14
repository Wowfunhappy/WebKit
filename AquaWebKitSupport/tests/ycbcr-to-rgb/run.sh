#!/bin/bash
# Builds main.cpp against the published GStreamer libraries and the presenter's own header, and runs it.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
DEPS="$ROOT/AquaWebKitSupport/deps/build"
WORK=$(mktemp -d /tmp/webkit-ycbcr.XXXXXX)
trap 'rm -rf "$WORK"' EXIT
export LC_ALL=C
export AQUAWEBKIT_GST_PLUGIN_SYSTEM_PATH="$DEPS/lib/gstreamer-1.0"
export AQUAWEBKIT_GST_PLUGIN_PATH=""
export AQUAWEBKIT_GST_REGISTRY="$WORK/registry.bin"
export AQUAWEBKIT_GST_REGISTRY_FORK=no
export DYLD_FALLBACK_LIBRARY_PATH="$DEPS/lib"
"$ROOT/AquaWebKitSupport/toolchain/build/clang/bin/clang++" -isysroot "$(dirname "$ROOT")/MacOSX26.1.sdk" -mmacosx-version-min=10.9 -std=c++20 -O2 -Wall \
    "$ROOT/AquaWebKitSupport/tests/ycbcr-to-rgb/main.cpp" -o "$WORK/check" \
    -I"$ROOT/AquaWebKitSupport/source/WebCore/platform/graphics/gstreamer" \
    -I"$DEPS/include/gstreamer-1.0" -I"$DEPS/include/glib-2.0" -I"$DEPS/lib/glib-2.0/include" \
    -L"$DEPS/lib" -Wl,-rpath,"$DEPS/lib" -lgstvideo-1.0 -lgstreamer-1.0 -lgobject-2.0 -lglib-2.0 \
    -framework Accelerate >> /tmp/wk_build.log 2>&1
"$WORK/check"
