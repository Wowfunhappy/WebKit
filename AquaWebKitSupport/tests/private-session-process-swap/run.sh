#!/bin/bash
# Pages of a WebKit2 C API host change session while a navigation is in flight, then close.
# snapshot: Private Browsing turns on during a load, and the page's script redirect leads to a response that carries
#   Cross-Origin-Opener-Policy. The context uses one WebProcess per session, so a cross-origin isolated response then
#   leaves the page in its process.
# redirect: Private Browsing turns off, and a server redirect leads to a site whose process the back/forward cache holds.
# PASS when every page loads and closes, /destination, /isolated, /second and /third are requested once per load, and only
# /third, outside Private Browsing, sends the persistent cookie. The host's bundle identifier starts with com.apple.Safari., the clients whose Private
# Browsing preference WebKit honors. Runs against the installed WebKit, or against another WebKit2 named by
# DYLD_FRAMEWORK_PATH.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && /bin/pwd -P)"
BUILD="$HERE/build"
PORT="${1:-8953}"
mkdir -p "$BUILD"
cat > "$BUILD/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>com.apple.Safari.private-session-process-swap</string></dict></plist>
PLIST
clang -fno-objc-arc -mmacosx-version-min=10.9 -framework Cocoa -sectcreate __TEXT __info_plist "$BUILD/Info.plist" \
    "$HERE/host.m" -o "$BUILD/host" >> /tmp/wk_build.log 2>&1
LOG="$BUILD/requests.jsonl"
rm -f "$LOG"
python3 "$HERE/server.py" "$PORT" "$LOG" &
SERVER=$!
trap 'kill $SERVER 2>/dev/null' EXIT
sleep 1
status=0
for scenario in snapshot redirect; do
    "$BUILD/host" "$PORT" $scenario || { echo "FAIL: $scenario: the host exited with status $?"; status=1; }
done
python3 - "$LOG" <<'PY' || status=1
import json, sys
sent = {}
for request in map(json.loads, open(sys.argv[1])):
    sent.setdefault(request["path"], []).append("session=persistent" in request["cookie"])
expected = {"/destination": [False, False], "/isolated": [False, False], "/second": [False], "/third": [True]}
failed = False
for path, cookies in sorted(expected.items()):
    if sent.get(path) != cookies:
        print("FAIL: %s: persistent cookie sent: %r, expected %r" % (path, sent.get(path), cookies))
        failed = True
sys.exit(failed)
PY
[ $status -eq 0 ] && echo PASS
exit $status
