#!/bin/bash
# Check the published VideoToolbox encoder's profile advertisement.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
DEPS="$ROOT/AquaWebKitSupport/deps/build"
WORK=$(mktemp -d /tmp/webkit-encoder-profile-caps.XXXXXX)
trap 'rm -rf "$WORK"' EXIT
export LC_ALL=C
export AQUAWEBKIT_GST_PLUGIN_SYSTEM_PATH="$DEPS/lib/gstreamer-1.0"
export AQUAWEBKIT_GST_PLUGIN_PATH=""
export AQUAWEBKIT_GST_REGISTRY="$WORK/registry.bin"
export AQUAWEBKIT_GST_REGISTRY_FORK=no
export DYLD_FALLBACK_LIBRARY_PATH="$DEPS/lib"
"$ROOT/AquaWebKitSupport/toolchain/build/clang/bin/clang" -mmacosx-version-min=10.9 -Wall \
    "$ROOT/AquaWebKitSupport/tests/video-encoder-profile-caps.c" -o "$WORK/check" \
    -I"$DEPS/include/gstreamer-1.0" -I"$DEPS/include/glib-2.0" -I"$DEPS/lib/glib-2.0/include" \
    -L"$DEPS/lib" -Wl,-rpath,"$DEPS/lib" -lgstreamer-1.0 -lgobject-2.0 -lglib-2.0 \
    >> /tmp/wk_build.log 2>&1
perl -e 'alarm 30; exec @ARGV' "$WORK/check" "$@"
