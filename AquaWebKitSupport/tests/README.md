# Manual test pages

`bash private-library-isolation/run.sh` loads installed WebKit and a media plugin alongside
an independent client's libraries with colliding names, in both load orders and both dlopen
scopes. It also checks the installed private runtime's identities and dependency paths.

`bash attachment-plugin/run.sh` checks the installed WebKit1 application plug-in path with
Mail's signature quirk disabled. Attachment objects (including uppercase MIME types) and
Web Clips must create attached native views; Flash, unknown types and lookalike types must not.
Clicking an attachment in the editable document must focus it and clear the caret, as on stock. The
same host also runs as `build/Override.app`, whose Info.plist turns on `KeepEditableSelectionOnMouseFocus`
(the click must then keep the caret) and names a behavior that does not exist, and as `build/IntegerValue.app`,
which gives that behavior an integer instead of a Boolean. Both bad entries must be reported and ignored.

`api-runner/` holds the regression tests for `scripts/run-api-tests.sh`, which use fake build products
and run directly with the toolchain python: `api-runner-test.py`, `api-timeout-test.py` and `api-test-list.sh`.

`polyfill/tests/run-behaviour-tests.sh font_collections colr_filled_paths` (under
`AquaWebKitSupport/`) checks both font-collection loading entry points and colored glyph layers
under stroke mode, transformed text matrices, opacity, and shadows.

The `calayer_hierarchy` behavior probe checks native CALayer hierarchy operations and capability
detection with `methods/QuartzCore.m` loaded.

The `h264_parameter_sets` behavior probe checks count-only and indexed AVC parameter-set
queries against native parameter bytes, then decodes four frames for Baseline, High, and
High AutoLevel profiles.

The `display_p3_profile` behavior probe verifies that primary colors and translucent pixels
retain their values when drawn from an embedded Display P3 profile into the named native space.

`media-segment-loop.sh` checks repeated MP4, fragmented MP4 and FLV segment playback through a file-backed
HTTP push source, including TIME completion, seek sequence numbers, released seek events,
and complete audio/video tails at each loop boundary, with the application pausing the
pipeline while queue2 reports buffering.
It uses the published GStreamer libraries and performs no network I/O.

`hls-uri-source-transfers/run.sh` plays HLS through `uridecodebin3` with a file-backed source element in
place of `webkitwebsrc`: with the application's `uri-mapper` every URI of a manifest loads through it;
without one a `file:` manifest plays, an `http:` manifest's `file:` playlist is refused and a manifest of
another scheme is invalid; a variant playlist without data is a download error; and a seek while a
subtitle playlist loads, which then fails, leaves the other streams playing to the end; and a manifest
that reaches the demuxer during its change from PAUSED to READY does not hold the change up. Arguments name
the cases to run, and `WK_HLS_PLUGIN_PATH` puts a directory of plugins ahead of the published ones.
It performs no network I/O.

`glib-main-context/run.py` serves GLib's default context from the main run loop with WebCore's
pump (`GLibMainContextAquaWebKit.cpp`) and checks timeouts, idle sources, run-loop fairness and
the order of a descriptor source's dispatches and the RunLoop work they queue; see its README.

`cocoa-curl/` is not a manual page either: it holds the programs that exercise the Cocoa curl
transport directly -- transfers, uploads, cookies, HSTS, proxies and PAC, HTTP and proxy
authentication, client certificates, downloads and resume, the WebKitLegacy ResourceHandle, the
NetworkProcess data task -- with the Python fixture servers they talk to. `cocoa-curl/build.sh`
builds them against the current `WebKitBuild/Release` into `WebKitBuild/Release/cocoa-curl-tests/`, and
`cocoa-curl/run.sh` runs them against a copy of its products (`scripts/test-products-snapshot.sh`);
each program's leading comment names the fixture it expects and the port.

`curl-canonical-name/run.sh` checks the installed curl resolver metadata with a loopback
HTTP server and an isolated resolver fixture. It covers connection reuse, DNS-cache hits,
easy-handle reset, proxy routing and a malformed request after a successful transfer.
An optional library-directory argument selects an isolated curl build for diagnosis.

`websocket/server.py` serves `websocket.html` on 127.0.0.1:18995 with WebSocket fixtures there (ws) and on
127.0.0.1:18996 (wss, with a self-signed certificate for 127.0.0.1 that `websocket/build/tls/` holds). Open
https://127.0.0.1:18996/ in Safari and accept its certificate, then open http://127.0.0.1:18995/websocket.html; it
leaves its results in `window.__results` and sets `window.__done`. It covers echo over ws and wss, 1 MB text and
5 MB binary messages, the Cookie field of the handshake and its Set-Cookie, the request's header fields,
subprotocol selection, the handshake responses a client refuses (a subprotocol or extension nobody offered, a wrong
Sec-WebSocket-Accept), close codes and reasons from either end, a connection that ends with or after the handshake,
a redirect, Basic and NTLM credentials from the URL (NTLM needs python3 with pyspnego), invalid UTF-8, a masked server
frame, fragments with a ping between them, ping and pong, and `bufferedAmount` keeping pace with a reader taking
2 MB/s.

`cocoa-curl/run.sh` also runs the page-WebSocket programs, each a WKWebView whose pages open WebSockets to a fixture.
`cocoa-curl-websocket-open-order` covers the order of open, messages and close when a read carries the handshake with
a frame, a Close or the connection's end, the client's Close echoed or dropped, a message sent at open reaching the
server only after its 101, a session whose proxy configuration names a PAC file, and a close ending the wait on a PAC
file that never arrives. `cocoa-curl-websocket-send-completion` checks that `bufferedAmount` falls at the pace of a
reader taking 2 MB/s and stays put with one taking nothing. `cocoa-curl-websocket-trust` puts trusted and untrusted
chains and every challenge disposition to the navigation delegate, and supplies or withholds a client certificate over
TLS 1.2 and 1.3. `cocoa-curl-websocket-auth` runs under `cocoa-curl-websocket-kerberos.py`, which owns a temporary
Kerberos realm: NTLM with a good and a refused credential, several offered schemes put to the delegate strongest first
with 10.9 NSURLSession's realms, and Negotiate with a ticket, a password and a cancel (needs python3 with pyspnego; the
realm is in `~/Library/Preferences/edu.mit.Kerberos` for the length of the run). `cocoa-curl-websocket-stream` drives
CocoaCurlSocketStream itself: a server certificate or client identity answered after more than the connect limit still
opens the stream, and a proxy's `failoverTimeout` still moves a connection on to the next server.

`external-url-rewrite/run.sh` loads `https://rewrite-source.invalid:18990/page.html` with `rewrite.c`'s
`WKExternalURLRewrite`, which connects every load to a fixture on 127.0.0.1:18991 and edits every load's header
fields. The page sees only the requested URL, in its address, `location`, `XMLHttpRequest.responseURL`, `fetch`
responses and navigation timing, and its navigation reports no redirect. Every request reaches the fixture with
`Host: 127.0.0.1:18991` and the rewrite's header changes (one added, `User-Agent` changed, one the page set removed),
including a load whose URL the rewrite keeps. The cookie the fixture sets belongs to the requested site: the page's
`document.cookie` holds it, and its XHR, `fetch` and next top-level navigation carry it. The WebKit1 pass inserts the
rewrite into `wk1-client.m`, which also downloads a rewritten URL with `WebDownload`. The Safari passes put it into
the installed Networking service, one at launch and one after its first load through `late-loader.c`. The script
needs sudo, relaunches Safari, and restores the service's `Info.plist` on exit.

Hand-driven pages for the 10.9 backport. Serve them over http, never `file://`:

    cd /Users/jonathan/Desktop/webkit && python3 -m http.server 8899
    open http://127.0.0.1:8899/AquaWebKitSupport/tests/<page>

A `file://` page that requests notification permission bricks Safari 7's Preferences window,
and several pages here reach relative resources under `LayoutTests/`, so serve from the repo root.

Scoring legend: **title** = the page writes PASS/FAIL (or the measurement) into `document.title`;
**banner** = an in-page verdict element; **visual** = judge by screenshot; **manual** = needs a
click, a key press, or a hardware/manual step.

| Page / dir | Checks | Scored | Needs |
|---|---|---|---|
| `appearance-controls-test.html` | Aqua progress bars (determinate concave track, indeterminate stripes), number spinners, switch, at 1x and `zoom:4` | visual | — |
| `avf-polyfill-test.html` | Web Speech synthesis through the AVFoundation speech polyfill (voices, start/end events, pitch path) | banner | audio out |
| `brotli-decompression-test.html` | `DecompressionStream('brotli')` decodes a known blob to the exact original | title + banner | — |
| `canvas-capture-colorspace-test.html` | canvas `captureStream()` -> VideoFrame colour-space constants soft-linked from CoreMedia; PASS = "SURVIVED 60 captured frames", no WebContent crash | banner | — |
| `canvas-text-test.html` | canvas `fillText`/`measureText`: baseline placement, alignment and metrics across generic families and sizes | title + banner | — |
| `canvas_todataurl_crash_test.html` | accelerated 2D canvas `toDataURL()` does not sink the IOSurface backend (WebContent survives the next rendering update) | banner | — |
| `cdm-proxy-key-system/run.sh [installed\|build]` | Not a page: the ClearKey decryptor, the Widevine decryptor and the Widevine video decoder are each handed a drm-cdm-proxy context holding another key system's CDMProxy (a page swapping MediaKeys mid-playback) and must refuse it; the two decryptors then decrypt one protected buffer and must fail with "CDMProxy was not retrieved in time". Then a decrypt waiting for a proxy must wake when setContext() delivers one; that proxy has no CDMInstance, so the decrypt ends there, well inside the 5 s proxy wait | shell output (PASS/FAIL) | a built tree; `installed` reads the frameworks under `/System`, `build` reads `WebKitBuild/Release/lib` |
| `cookie-accept-policy/` | Safari's Privacy > "Block cookies and other website data" decides a real load: "Always" blocks a first-party `Set-Cookie`, the other two settings store it (`-[NSHTTPCookieStorage _overrideSessionCookieAcceptPolicy]`) | manual, banner | `python …/server.py`, then http://127.0.0.1:8731/, and the Privacy radio set from the UI; see the dir's README |
| `datalist-test.html` | `<input list>` suggestion dropdown appears and a pick fires `change` | manual, banner | — |
| `dnd-test.html` | HTML5 drag-and-drop events and `dropEffect` between two elements | manual, banner | — |
| `file-drop-test.html` | Files dropped from another application reach the page as `drop` with readable `File`s (Finder paths and file promises); `?ignore` leaves the drop to the browser, which opens a dropped file | manual, banner | `file-promise-drag-source.py [legacy\|provider] [count]` | Not a page: a window whose drag promises one or two files. `legacy` is the classic promise VMware Tools' host-to-guest drag, Mail and iPhoto use; `provider` drags NSFilePromiseProvider items whose delegate writes slowly, so a destination that reads before the write finishes gets a short file | `/tmp/file-promise-drag-source.log` | `/usr/bin/python` (the system PyObjC), installed WebKit |
| `file-promise-drag-source.py` | Not a page: a window whose drag promises one file, as VMware Tools' host-to-guest drag does; the file reaches the page only if WebKit asks the source for it | `/tmp/file-promise-drag-source.log` | `/usr/bin/python` (the system PyObjC) |
| `find-many-test.html` | Cmd-F over many matches ("target" in every paragraph): highlight count and scroll-to-match | manual, visual | — |
| `fixed-background-parallax-test.html` | a `background-attachment: fixed` stripe pattern stays anchored to the viewport under isolated wheel notches while the page burns 8ms per rAF; any single-frame displacement flips the stripe colour under a fixed screen point | visual, manual | notched wheel or a synthetic line-unit `CGEventCreateScrollWheelEvent` ~180ms apart |
| `fixed-test.html` | `position:fixed` stays pinned while scrolling; title reports scrollWidth/scrollY/computed position | title + visual | — |
| `font-smoothing/run.sh` | Not a page: opens `font-smoothing/page.html` in Safari and measures each cell's colour fringes in a capture of its window. Text over opaque pixels (page tiles, an opaque composited layer, a forward-filled animation's opaque layer, an overflow scroller with an opaque background, real/heavy/synthetic bold, a web font) must be subpixel smoothed, and text in a layer without a background (composited, forward-filled, a CSS opacity group, an opaque block painted inside one) grayscale, as stock Safari 7 draws each. An overflow scroller or iframe without a background is composited for asynchronous scrolling and expected grayscale, where Safari 7 drew it subpixel. | shell output (PASS/FAIL) | installed WebKit, Safari able to come to the front |
| `forms.html` | Form controls and the scroll-corner render | visual | — |
| `gzip-suppression/server.py` | gzip `Content-Encoding` bodies CFNetwork withholds for gzip-archive responses are decoded exactly once for fetch()/XHR, over the extension x media-type x Content-Disposition matrix, plus multi-member and truncated bodies (github #74) | title + console | `python3 …/server.py`, then http://127.0.0.1:8101/ |
| `fullscreen/fullscreen-test.html` | element `requestFullscreen` / exit and the `:fullscreen` styles | manual, banner | — |
| `fullscreen/fs-tile-test.html` | full-screen page's Mission Control tile shows the page (colour grid), not a blank | manual, visual | — |
| `fullscreen/issue48-fullscreen.html` | Lion-style fullscreen: enter, exit, mid-transition exit, navigate-away; the first line after each "in" is the acceptance measurement | manual, banner | — |
| `fullscreen/video-fs-test.html` | `<video>` native fullscreen button and exit | manual, visual | `LayoutTests/media/content/test.mp4` (relative) |
| `gamepad-test.html` | Gamepad API surface (`getGamepads`, `Gamepad`, `GamepadEvent`) plus live input | title + banner; live input manual | controller for the live part |
| `github-flakiness/capture.sh`, `watch.sh` | Records fetch/XHR failures, JS errors and error UI on github.com in the front Safari tab; reports land in `/tmp/github-failure-*.txt` | shell output | Safari on github.com, network |
| `image-decoders/paste-test.html` | Copy an image out of the page and paste it back, and paste a TIFF put on the pasteboard by another application: the pasted image must decode, which is this port's TIFF decoder reading what `Pasteboard::read` hands the editor | manual (Cmd-C / Cmd-V), banner | serve the repo, then `python2.7 -c "import AppKit,Foundation; pb=AppKit.NSPasteboard.generalPasteboard(); pb.clearContents(); pb.setData_forType_(Foundation.NSData.dataWithContentsOfFile_('…/corpus/corpus-rgb.tiff'), AppKit.NSPasteboardTypeTIFF)"` for the TIFF-only case |
| `image-decoders/index.html` | Every image format this port decodes in WebCore -- PNG, animated PNG, GIF, animated GIF, BMP, ICO, JPEG, and TIFF in twelve encodings (both byte orders, greyscale, associated/unassociated/unspecified/absent alpha, one strip and many, top and bottom origin, tiled, multi-page) -- carries the same picture, and the page samples four pixels of each through a canvas | title + banner | `python3 AquaWebKitSupport/tests/image-decoders/make-corpus.py` first (the corpus is generated, not committed) |
| `image-decoders/heif/index.html` | HEIFImageDecoder on LayoutTests' HEIC files (one coded item; a 2000x800 grid with `irot`): decoded size and centre pixel through a canvas; `?photo=<url>` adds a photograph (an iPhone HEIC is a grid with an ICC profile) to judge orientation and colour | title + banner, visual for `?photo=` | serve the repo |
| `image-decoders/heif/build.sh`, `run.sh` | Not a page: the libheif call sequence HEIFImageDecoder makes, as a standalone harness. `build.sh` builds it against deps/build's libheif (`--ubsan` against a UBSan-trap libheif built from build_deps.sh's options) into `WebKitBuild/Release/heif-tests/`; `run.sh probe <files>` decodes and describes files, `run.sh fuzz <rounds> <iterations> <seed-dir>` mutates them under libgmalloc and keeps any faulting or stalling input | stdout, `crash-*.heic` | deps/build, HEIC seed files |
| `iconfont-test.html` | Material Icons ligature and codepoint glyphs render as pictograms | visual (title says "icons ready") | network (Google Fonts) |
| `multi-video-stress.html` | N concurrent GStreamer pipelines with play/pause/seek churn; RunLoop::Timer start/stop from streaming threads | banner (status line), crash count | `LayoutTests/media/content/test.mp4` (relative) |
| `pdf-transparency-test.html` | Text under opacity/blend/mask/clip/text-shadow/stroke-only survives Print-to-PDF (transparency layers on the PDF context) | manual (print), visual in the PDF | — |
| `popover-scroll-test.html` | Wheel/keyboard scrolling inside `[popover]` and `<dialog>` overflow boxes | manual, banner | — |
| `privacy-preferences/` | Advanced Tracking and Fingerprinting Protection driven by "Ask websites not to track me", the Storage Access API consent sheet (plain and organization variants), and HTTPS-by-default upgrade + fallback | see the dir's README | a local server, `127.0.0.1 wktest.example` in `/etc/hosts`, and the Privacy preference toggled between runs |
| `private-session-process-swap/run.sh` | A page whose session changes with Private Browsing while a navigation is in flight keeps one registration with the session it commits in, so closing the page is clean (#250): a script redirect to a Cross-Origin-Opener-Policy response in a single-WebProcess context, as in Safari's Top Sites snapshots, and a server redirect to a site whose process the back/forward cache holds | shell output (PASS/FAIL) | — |
| `qltest.html` | Quick Look HTML preview launches WebContent and renders (not source text) | visual | `qlmanage -p qltest.html` |
| `quicklook-webloc/*.webloc` | Quick Look preview of `.webloc` bookmarks: local host, `/etc/hosts` alias, numeric IP, dead host, https; spinner vs "cannot be displayed" card | manual, visual | `python3 -m http.server 8899`, `127.0.0.1 wktest.example` in `/etc/hosts`, network for the remote ones |
| `search-event-test.html` | `<input type=search incremental>` fires `onsearch` on Enter | manual, title + banner | — |
| `screen-capture-test.html` | `getDisplayMedia` screen sharing: the consent sheet, then a live preview of this screen; PASS = the sampled frames keep changing | manual (click + Allow), title + banner | — |
| `secure-context-window-reuse/run.sh` | A WebKit1 host that enables the whole SDK-aligned behavior set and touches JavaScript before it loads gets a fresh window for the loaded document, with `crypto.subtle`, `SubtleCrypto`, `CryptoKey` and `showPopover` on it | shell output (PASS/FAIL) | — |
| `speech-test.html` | Web Speech synthesis: voices list, speak/pause/resume/stop | manual, banner | audio out |
| `text/zerofont.html` | `font-size:0` runs measure 0 (system, UI-type and web fonts); 1px/16px controls unmoved; icon offset matches reference. Expected values in the page's head comment | title + banner | — |
| `text/zerofallback.html` | `font-size:0` through the system-fallback path (CJK, emoji, symbols, Arabic) measures 0. Expected values in head comment | title + banner | — |
| `text/textstyles.html` | `-apple-system-*` CSS shorthands realize at macOS table sizes; system-ui weight | banner ("ALL SIZES MATCH THE macOS TABLE") + visual | — |
| `text/shape.html` | `CTFontShapeGlyphs` polyfill: synthesized vs real small caps, ligatures, kerning, NBSP runs, RTL, Zapfino kern | title + banner | — |
| `transition-during-animation-test.html` | The projectzero.google nav underline (#218): `transition: all` on a link whose hover class starts a `background-position` keyframe animation. Logs `background-position-y` every frame; STEADY = it stays `calc(100% - 5px)` after the 300 ms animation, JUMP = a CSS transition restarted on each animation frame lags behind and slides back | title + banner | — |
| `upload-file-drop.html` | File drop -> `FileReader` + `FormData`/raw-file XHR POST | banner (or DRT text dump) | DRT (`eventSender`), `upload-test.png` next to the page, an upload endpoint on `127.0.0.1:8765/upload` |
| `variable-font-test.html` | Variable-font axis instances (Amstelvar wght/wdth) realize the requested point, judged by advance width | title + banner | `LayoutTests/fast/text/variations/...` (relative) |
| `virtual-list-scroll-clamp-test.html` | A keyed virtual list under a `container-type: inline-size` ancestor (the claude.ai transcript shape) holds its scroll position through style-interleaved layouts: it loads at the bottom and stays there, and a slow wheel up counts 0 jumps. `?anchor=none` turns scroll anchoring off on the scroller, which then jumps to the top | title (load) + banner (wheel) | wheel |
| `web-inspector-styles/issue87b..g.html` | Web Inspector Styles sidebar: comments in rules, one-line multi-property rules, nested rules, declarations after nested rules, non-rule braces | manual (open Inspector > Styles), visual | — |
| `webgl-shader-test.html` | ANGLE's CGL/desktop-GL backend: a shader using a loop, a short-circuiting condition and a `mat4` (the constructs the Apple GLSL tree operations rewrite) compiles, links and rasterizes a triangle | banner + visual | — |
| `webrtc-loopback-test.html` | Two in-page `RTCPeerConnection`s complete a data-channel ping/pong over libwebrtc (DTLS+SCTP+ICE), no media | banner | — |
| `webrtc-nodc-test.html` | Loopback with an audio transceiver and no data channel: offer/answer + ICE reach `connected` | banner | — |
| `webshare-quarantine-test.html` | `navigator.share({files})` -> `WKShareSheet writeFileToShareableURL:` quarantine attribute | manual, banner | — |
| `widevine-image/` | Mach-O fixup conversion and CRX3 extraction for Google's Widevine module (`WidevineCdmImage.cpp`, `WidevineCdmArchive.mm`); see `run.sh` | shell output | a built tree; optionally a real `libwidevinecdm.dylib` / `.crx3` |
| `widevine-keysystem-test.html` | `com.widevine.alpha` and `org.w3.clearkey` reach `requestMediaKeySystemAccess`, `createMediaKeys()` and `createSession()`; the Widevine arm instantiates Google's installed CDM | banner | the Widevine CDM installed (the page installs it on first run) |

`python3 AquaWebKitSupport/tests/cdm-key-wait-teardown/run.py` compiles the production CDM proxy with assertions and checks 100 instance destructions during active key waits. It verifies cancellation and immediate failure of later waits on a detached proxy. The diagnostic links installed WebCore/JSC dependencies; browser MediaKeys replacement remains covered by the layout selection.

`bash ycbcr-to-rgb/run.sh` checks the video presenter's Y'CbCr-to-R'G'B' conversion
(`source/WebCore/platform/graphics/gstreamer/YCbCrToRGBMatrixCocoa.h`) against the matrix it
implements: every luma level and a grid of all three components for BT.601, BT.709 and BT.2020
limited range and BT.601 full range, each within one level, black to 0 and white to 255; then a
1080p I420 frame through GStreamer's converter to AYUV and the matrix, with the time of that and of
the converter's own ARGB conversion. It uses the published GStreamer libraries.
