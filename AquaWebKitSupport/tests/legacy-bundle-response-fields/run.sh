#!/bin/bash
# A legacy-context injected bundle reads Set-Cookie from responses and replays its own Cookie field.
# PASS when the second navigation carries the cookie the bundle took from the first response and nothing
# from the native jar, and the page's XMLHttpRequest and fetch show its script no Set-Cookie field. Builds with the system compiler; runs against the installed WebKit, or against
# another WebKit2 named by DYLD_FRAMEWORK_PATH (the host looks its symbols up by name).
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && /bin/pwd -P)"
BUILD="$HERE/build"
PORT="${1:-8947}"
mkdir -p "$BUILD/Probe.bundle/Contents/MacOS"
{
    clang -fno-objc-arc -mmacosx-version-min=10.9 -framework Cocoa "$HERE/host.m" -o "$BUILD/host"
    clang -fno-objc-arc -mmacosx-version-min=10.9 -bundle -framework Foundation -undefined dynamic_lookup \
        "$HERE/bundle.m" -o "$BUILD/Probe.bundle/Contents/MacOS/Probe"
} >> /tmp/wk_build.log 2>&1
cat > "$BUILD/Probe.bundle/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>CFBundleExecutable</key><string>Probe</string><key>CFBundleIdentifier</key><string>org.aquawebkit.tests.legacy-bundle-response-fields</string><key>CFBundlePackageType</key><string>BNDL</string></dict></plist>
PLIST
LOG="$BUILD/requests.jsonl"
rm -f "$LOG"
python3 "$HERE/server.py" "$PORT" "$LOG" &
SERVER=$!
trap 'kill $SERVER 2>/dev/null' EXIT
sleep 1
"$BUILD/host" "$PORT" "$BUILD/Probe.bundle" || { echo "FAIL: a page did not load"; exit 1; }
python3 - "$LOG" <<'PY'
import json, sys
cookies = {}
for line in open(sys.argv[1]):
    request = json.loads(line)
    cookies.setdefault(request["path"], request["fields"].get("Cookie", ""))
expected = {"/page1": "bundle_store=none", "/page2": "bundle_store=server_cookie_seen"}
for path, cookie in expected.items():
    if cookies.get(path) != cookie:
        sys.exit("FAIL: %s sent Cookie %r, expected %r" % (path, cookies.get(path), cookie))
reports = [path for path in cookies if path.startswith("/report")]
if len(reports) != 1 or reports[0] != "/report?xhr=0&fetch=0":
    sys.exit("FAIL: page script saw Set-Cookie: %r" % reports)
print("PASS")
PY
