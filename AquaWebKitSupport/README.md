# AquaWebKitSupport

Everything that makes this WebKit fork build and run on **macOS 10.9.5 Mavericks**
with the system-installed **Safari 7.0.6**, or Apple's Safari 7.1.8 or 9.1.3 for Mavericks, kept
self-contained so a fresh clone *is* the build environment.

The build runs on a 10.9 host with a modern compiler (clang-22) against a modern
macOS SDK, with the deployment target pinned to 10.9 so the binaries bind to 10.9's
real frameworks at runtime. This directory vendors the toolchain, the from-source
polyfills for genuinely-missing-on-10.9 symbols, and the build/install scripts.

## The one rule: source vs. artifact

> **If a script can regenerate it, it's an artifact → gitignored, never committed.
> Otherwise it's committed** (source, or a binary we genuinely can't rebuild).

You never have to consult `.gitignore` to know which is which — it's visible from
the directory a file lives in (`vendor/` = committed binary, `scripts/`/`source/`/
`polyfill/` = source, `build/` = regenerable artifact).

## Layout

```
AquaWebKitSupport/
│  (top level = the things you invoke)
├── README.md                   this file
├── LICENSE                     the BSD 2-Clause license of this port's own files
├── NOTICE                      the head of the Legal file (scripts/generate-legal.py)
├── bootstrap.sh                fresh-clone setup: toolchain, SDK patches, deps, polyfill archives
├── build.sh                    build: polyfill archives, ninja (configures on first run), stage, audits
├── install.sh                  installer: copy the staged product into the 10.9 system
│
├── cmake/                      the CMake side: mac10.9-toolchain.cmake (the toolchain file) and the
│                               overlays Source/cmake includes (OptionsMacAquaWebKit, *PlatformAquaWebKit)
├── source/                     out-of-tree WebKit source the overlays add to the build (WKViewAquaWebKit.mm, webpushd, …)
├── webclip/                    the Dashboard Web Clip widget's plug-in (WebClip.plugin, WebKit 2 page view) and
│                               WebClip.{js,html,css}.patch for the widget's script, page and style sheet; its
│                               images and strings stay Apple's
├── scripts/                    stage-frameworks.sh (the build's last phase: assemble WebKitBuild/Release/staged),
│                               stage-headers.sh (the developer headers and module maps, through upstream's header rules),
│                               legacy-sdk-headers.py and legacy-sdk-prelude.h (run by staging: the headers also serve
│                               the 10.9 and 10.10 SDKs and Xcode 6's compiler),
│                               framework-layout.sh (sourced: the installed layout, shared by stage + install),
│                               check-absent-references.sh (build gate),
│                               check-gap-archive-current.sh (build.sh runs its --sources-only half; the rest by hand),
│                               check-backport-markers.sh (divergence gate),
│                               check-public-headers.sh (run by hand: every shipped header compiles, with the modern SDK and Xcode 6's, x86_64 and i386),
│                               check-imageio-decode.sh (run by hand: no page bytes reach ImageIO),
│                               generate-legal.py (run by hand: the license texts a distributed build needs),
│                               build-log.sh and host-headers.sh (sourced: the one build log, and the 10.9 header probe),
│                               run-layout-tests.sh (--wk1 | --wk2), build-localized-strings.py
├── polyfill/                   the polyfill layer -- see polyfill/README.md
├── sandbox/                    the sandbox profiles 10.9's sandbox can compile, and scripts/ (check-sandbox-profiles.sh,
│                               run by hand; check-sandbox-applied.sh; watch-sandbox-denials.sh)
├── host-abi/                   the symbols 10.9 binaries bind from our frameworks (Safari 7, the public API, every
│                               binary on a 10.9 system) + check-abi-gap.sh (build gate)
├── sdk/                        patch-sdk.sh: the two edits the build needs in the macOS SDK (run by bootstrap.sh)
├── demangler/                  the demangler guard (_Z -> _z rename so symbolication can't crash), run by staging
├── toolchain/                  the in-tree compiler + helper build tools, incl. a modern git (vendor/ committed, build/ regenerated)
├── deps/                       third-party libraries WebKit links: build/ regenerated, work/ builds it (see deps/README.md)
├── docs/                       prose: upstream-merge notes, Safari release branches, the private WebKit ABI reference, the extension APIs, SDK-aligned behaviors
└── tests/                      manual test pages (see tests/README.md)
```

Every regenerable artifact lives in one of two gitignored places, and everything else is
committed. Each component's `build/` (`toolchain/build`, `deps/build`, `polyfill/build`) holds
what the rest of the tree consumes. `deps/work/` holds what the deps build is made *with* and
nothing outside `deps/build_deps.sh` reads: the source tarballs, the per-package build trees
and install prefix, and that build's own ccache.

## Building (a fresh clone)

1. **Supply the SDK.** The macOS SDK is Apple-proprietary and not redistributed here. Place a
   `MacOSX26.1.sdk` as a **sibling of this checkout** (or set `AQUAWEBKIT_SDK`).

2. **Install Apple's Command Line Tools** (`xcode-select --install`). The toolchain's C tools, the
   third-party deps build and the polyfill layer all target 10.9's own libc, so they compile against
   the host headers in `/usr/include`, which the Command Line Tools install and Xcode.app does not.
   Also install **Xcode 6.2** at `/Applications/Xcode.app` (or put its working `ibtool` on `PATH`).
   Its Interface Builder compiler builds `WebAuthenticationPanel.nib`; bootstrap checks that
   `ibtool` runs before starting the toolchain and dependency builds.

3. **Bootstrap** (once): `bash AquaWebKitSupport/bootstrap.sh` — unpacks the in-tree clang and builds
   cctools/openssl/python3/ruby/nasm/ninja/cmake/ccache/git and GNU sort into `toolchain/build/`, applies the SDK patches, builds the
   third-party libraries into `deps/build/` and the polyfill archives into `polyfill/build/`. Budget
   a couple of hours for a cold run.

4. **Build**: `bash AquaWebKitSupport/build.sh` — configures `WebKitBuild/Release` on the first run,
   builds, stages the complete product in `WebKitBuild/Release/staged/` laid out exactly as it lands
   on disk, and runs the post-build audits. Everything logs to `/tmp/wk_build.log`; wait for
   `REBUILD DONE (rc=0)`.

5. **Install** onto the 10.9 target: `sudo bash AquaWebKitSupport/install.sh`. Installing copies the
   staged frameworks into `/System` and the staged Web Clip widget into `/Library/Widgets`, and
   reaches two things outside them. It rebuilds the system XPC service cache, so launchd finds the
   services stock 10.9 never had. And it clears the `com.apple.webkit.webpushd.relocatable` job from
   the invoking user's launchd session, so the daemon serving the previous framework is gone.

To run layout tests against the build (never the installed system), use
`bash AquaWebKitSupport/scripts/run-layout-tests.sh --wk1|--wk2 <tests...>` — the port flag is
mandatory, and the script's header lists the one-time driver-build prereqs. The layout, API, JSC and
test262 runners run a copy of the last build finished in `WebKitBuild/Release`
(`scripts/test-products-snapshot.sh`), taken under the lock build.sh holds while it changes the tree
(`scripts/products-lock.sh`).

This port's test suite is what its expectations do not skip, as for every port.
`run-layout-tests.sh --wk1|--wk2` with no test paths runs the layout suite: the suites whose behaviour
crosses into the parts of this port that differ from Apple's (the 10.9 frameworks, the polyfills, the
vendored dependencies and the process model) plus the platform/mac tests. The block at the top of
`LayoutTests/platform/mac-mavericks/TestExpectations` skips the rest; per-test exclusions live there and
in `-wk1` / `-wk2`. `run-api-tests.sh` with no binary runs TestWTF, TestWebCore and TestWebKitAPI against
upstream's `TestExpectations/apitests` and this port's `TestExpectations/platform/mac-mavericks/apitests`.
Alongside them run `tests/cocoa-curl/run.sh` and `polyfill/tests/run-behaviour-tests.sh`. Do not overlap
these runs with each other or with a build, and keep Safari closed during cookie tests (it shares the
system cookie store). Each exclusion records its evidence: an upstream record for the same symptom on the
backend whose code this port uses, a verified capability gap, or a maintainer scope decision; a
Mavericks-only failure is a port defect to fix. A `FAIL` line in an upstream text baseline is expected
output, not a reason to skip. Every executed test must pass; check the summary for zero unexpected
results and no unrun tests, not just the exit status.

## Building software against the installed frameworks

The installed frameworks carry the headers and module maps Apple's build emits for this WebKit
version when it installs on an older macOS (`scripts/stage-headers.sh`), in the layout Apple's own
builds use, spelled so that the 10.9 and 10.10 SDKs and the compiler of Xcode 6.2 read them as well
as a modern SDK and compiler do:

| Framework | Contents | Import | Link |
|---|---|---|---|
| `JavaScriptCore.framework` | the JavaScriptCore API | `<JavaScriptCore/JavaScriptCore.h>` | `-framework JavaScriptCore` |
| `WebKit.framework` | the modern API (`WKWebView`, ...) and the legacy API (`WebView`, the DOM classes) | `<WebKit/WebKit.h>` or `@import WebKit;` | `-framework WebKit` |

`PrivateFrameworks/WebKit2.framework` only re-exports `WebKit.framework`, for the binaries 10.9 linked
against it, and carries no headers.

Build with any of those SDKs and `-mmacosx-version-min=10.9`, and `-F` a directory holding links to
just these two frameworks: `-F/System/Library/Frameworks` would also put 10.9's own Foundation
and AppKit headers ahead of the SDK's. The WK_ and JSC_ availability annotations are empty, since
the installed frameworks carry the API they declare on 10.9; deprecations, and the few raw
`API_AVAILABLE` annotations in upstream's text, remain. The i386 slice of every
framework is stock 10.9's, so an i386 compile reads the stock framework's declarations, and the
headers stock 10.9 has beyond this WebKit's (the Carbon API and the NPAPI plug-in interface) ship
as well.

## Safari 7.1.8 and 9.1.3

Safari 7.1.8 and 9.1.3 for Mavericks keep their own WebKit (600 and 601) in
`/System/Library/StagedFrameworks/Safari` and reach it through `DYLD_VERSIONED_FRAMEWORK_PATH`, which
picks a staged framework only when it is newer than the installed one; this port's are, so either
Safari runs on them with nothing of Apple's changed. The installed layout is the one Apple shipped 601
in, so their binds resolve (see `docs/MAVERICKS-WEBKIT-ABI-REFERENCE.md`). Their Web Inspector is the
same classic frontend Safari 7.0.6 gets, though each stages a newer one. Both load their own staged
`Safari.framework`, not the one in `/System/Library/PrivateFrameworks`.

## Playing audio and video files in the tab

A tab downloads an audio or video file it navigates to, whatever the server's `Content-Disposition`
says; the same file still plays in a frame or an `<embed>`. To play such files in the tab instead:

    defaults write -g AquaWebKitPlayMediaFilesInline -bool true

`-g` covers every app; an app's own domain (`defaults write com.apple.Safari …`) covers that app.
The next navigation uses the new value. `defaults delete -g AquaWebKitPlayMediaFilesInline` restores
downloading.

## Keeping an app's cookies apart from Safari's

On 10.9 every app's web views share Safari's cookies, through the system's account-wide cookie jar. An
app whose defaults turn `AquaWebKitUsesSystemCookieJar` off keeps its own jar for its web views instead:
the one the system's cookie daemon keeps under the app's bundle identifier (the process name for a
command-line tool) and its SHA-256 digest,
`~/Library/Cookies/<bundle identifier>.<digest>.binarycookies`:

    defaults write com.example.App AquaWebKitUsesSystemCookieJar -bool false

Quit and reopen the app for the change to take effect. `defaults delete com.example.App
AquaWebKitUsesSystemCookieJar` shares Safari's cookies again.

## Letting an app's sites receive silent pushes

WebKit removes a site's push subscription after three pushes whose `push` event ends without the
service worker showing a notification. An app that turns its user default `AquaWebKitAllowsSilentPushes`
on keeps subscriptions through such pushes, for the sites in its own web views:

    defaults write com.example.App AquaWebKitAllowsSilentPushes -bool true

An app can register the default itself, before it creates a web view. Quit and reopen the app for a
change to take effect.

## JavaScriptCore options

Every 64-bit process that runs this JavaScriptCore for an app (the app itself, including Safari's
extension pages, and the web content, networking and GPU processes it starts) reads that app's user
default `AquaWebKitJSCOptions` once, as JavaScriptCore starts. It holds JavaScriptCore options as `name=value`
pairs separated by spaces or commas, named as the `JSC_` environment variables are without the
prefix; those variables override it. To run JavaScript without the JIT in every app:

    defaults write -g AquaWebKitJSCOptions "useJIT=false"

An app's own domain covers that app, and its value replaces the global one rather than adding to it:

    defaults write com.apple.Safari AquaWebKitJSCOptions "useJIT=false"

Lockdown Mode's JavaScript settings are `useJIT=false useGenerationalGC=false useConcurrentGC=false
useLLIntICs=false useWasm=false useZombieMode=true allowDoubleShape=false alwaysHaveABadTime=true`;
any of them can be set alone. Processes started afterwards use the new value, so quit and reopen the
app. `defaults delete -g AquaWebKitJSCOptions` (or the app's domain) restores the defaults.

## `polyfill/build/` contents

- `libpolyfill.a` — the C functions and data constants: the libc gap-fills plus the
  framework entry points 10.9 lacks or gets wrong. Force-loaded into every shipped framework
  (`WEBKIT_FRAMEWORK` in `Source/cmake/WebKitMacros.cmake`), which is what makes a polyfill win
  deterministically; also listed plainly by `cmake/OptionsMacAquaWebKit.cmake` for the build-time tools.
- `libpolyfill_methods.a` — the ObjC method polyfills + the selref-scope mechanism, force-loaded into
  WebCore (`Source/WebCore/CMakeLists.txt`).
- `libpolyfill_classes.dylib` — the ObjC class polyfills, one shared definition each.
- `libpolyfill_webkit.a` — force-loaded into WebKit.framework only (`Source/WebKit/CMakeLists.txt`).
- `libwtf_compat.a` — force-loaded into JavaScriptCore (`Source/JavaScriptCore/CMakeLists.txt`).
- `libwk_marker.a` — tags a binary as ours, so method polyfills apply to it and not to a host app.
- `libwidevinegap.dylib` — installed beside Google's Widevine module by WebKit at runtime.

See `polyfill/README.md` before adding a polyfill.

## Widevine runtime files

The first Widevine request downloads Mozilla's current stable Firefox complete MAR and the CDM
offered by Mozilla's GMP update service for that Firefox version and build ID. Release checksums
authenticate both downloads over HTTPS; the CDM archive also carries Google's CRX3 signature.
Firefox's helper, launcher, XUL and their VMP signatures are extracted unchanged, alongside its
license notices and source-release link. These Firefox binaries are read for verification.

`~/Library/WebKit/WidevineCdm/<cdm-version>-<firefox-version>/` holds each complete installation.
It contains both the official signed CDM and the compatibility-adapted executable copy. The CDM's
`dladdr` and `proc_pidpath` imports bind to the local gap library, which supplies verification paths
for the CDM, WebCore and the host executable. `VerifyCdmHost_0` receives all four binary/signature
pairs before module initialization and owns the supplied file descriptors.

Each process uses its cached installation immediately and checks for updates in the background.
Firefox and CDM versions follow Mozilla automatically; downloaded updates take effect on the next
launch. Shared file locks retain installations while UI or CDM processes use them, and unused
generations are removed after a successful update check.

`tests/widevine-image/run.sh <official-cdm.dylib> <cdm.crx3> <firefox.complete.mar>` checks adaptation,
archive extraction, rejection of tampered CRX3 data and malformed MAR indexes, and scoped host paths.
Use [the castLabs VMP lab](https://castlabs.github.io/wv-vmp-lab/) in Safari for the integration check:
the license response must report `PLATFORM_SOFTWARE_VERIFIED`, and media time must advance.

`aqua.mediaPlayer.createSession(video)` exposes native browser-route, media-source and receiver-control primitives. Extension-owned helpers compose these into a handoff to an installed macOS application. Extension bundles and helpers are maintained outside the WebKit checkout. See [the API guide](docs/EXTENSION-AQUA-API.md).
