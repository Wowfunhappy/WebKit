#!/bin/bash
# hlsdemux2's URI-source downloads against the published GStreamer in deps/build.
# WK_HLS_PLUGIN_PATH names a directory whose plugins take precedence over the published ones.
# Arguments name the cases to run; all run by default.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
. "$ROOT/AquaWebKitSupport/polyfill/polyfill-env.sh"
DEPS="$ROOT/AquaWebKitSupport/deps/build"
OUT="$ROOT/WebKitBuild/Release/hls-uri-source-transfers"
WORK=$(mktemp -d /tmp/webkit-hls-uri-source.XXXXXX)
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$OUT"
"$CLANG" -x c -std=gnu11 $MODERN -Wno-unused-parameter "$ROOT/AquaWebKitSupport/tests/hls-uri-source-transfers/main.c" \
    -I"$DEPS/include/gstreamer-1.0" -I"$DEPS/include/glib-2.0" -I"$DEPS/lib/glib-2.0/include" \
    -L"$DEPS/lib" -Wl,-rpath,"$DEPS/lib" -lgstbase-1.0 -lgstreamer-1.0 -lgobject-2.0 -lglib-2.0 \
    -o "$OUT/hls-uri-source-transfers" >> /tmp/wk_build.log 2>&1
export LC_ALL=C
export AQUAWEBKIT_GST_PLUGIN_SYSTEM_PATH="$DEPS/lib/gstreamer-1.0"
export AQUAWEBKIT_GST_PLUGIN_PATH="${WK_HLS_PLUGIN_PATH:-}"
export AQUAWEBKIT_GST_REGISTRY="$WORK/registry.bin"
export AQUAWEBKIT_GST_REGISTRY_FORK=no
export RIG_ROOT="$WORK"

# Three 5 s MPEG-TS audio segments on one timeline.
for i in 0 1 2; do
    "$DEPS/bin/gst-launch-1.0" -q audiotestsrc num-buffers=216 samplesperbuffer=1024 \
        timestamp-offset=$((i * 5015510204)) ! audio/x-raw,rate=44100,channels=2 ! fdkaacenc ! aacparse \
        ! mpegtsmux ! filesink location="$WORK/seg$i.ts"
done
media() { # media <segment URI prefix>
    printf '#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:6\n#EXT-X-MEDIA-SEQUENCE:0\n'
    for i in 0 1 2; do printf '#EXTINF:5.01551,\n%sseg%s.ts\n' "$1" "$i"; done
    printf '#EXT-X-ENDLIST\n'
}
master() { # master <variant playlist URI> [extra line]
    printf '#EXTM3U\n%s#EXT-X-STREAM-INF:BANDWIDTH=128000,CODECS="mp4a.40.2"%s\n%s\n' "${2:-}" "${3:-}" "$1"
}
media "app://media.test/" > "$WORK/media-app.m3u8"
media "file://$WORK/" > "$WORK/media-file.m3u8"
master "app://media.test/media-app.m3u8" > "$WORK/master-app.m3u8"
master "file://$WORK/media-file.m3u8" > "$WORK/master-file.m3u8"
: > "$WORK/empty.m3u8"
master "app://media.test/empty.m3u8" > "$WORK/master-empty.m3u8"
# The subtitle playlist "subs-gated.m3u8" has no file: its request waits at the rig's gate, then fails.
master "app://media.test/media-app.m3u8" \
    $'#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",NAME="English",LANGUAGE="en",DEFAULT=YES,AUTOSELECT=YES,URI="app://media.test/subs-gated.m3u8"\n' \
    ',SUBTITLES="subs"' > "$WORK/master-subs.m3u8"

# The variant playlist "media-gated.m3u8" has no file either, and its request waits at the gate.
master "app://media.test/media-gated.m3u8" > "$WORK/master-held.m3u8"

status=0
[ $# -gt 0 ] || set -- mapped local remote-file manifest-scheme empty-playlist subtitle-seek teardown-manifest
for case in "$@"; do
    perl -e 'alarm 120; exec @ARGV' "$OUT/hls-uri-source-transfers" "$case" || { echo "FAIL $case (exit $?)"; status=1; }
done
exit $status
