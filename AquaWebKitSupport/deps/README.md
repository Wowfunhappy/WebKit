# deps — third-party libraries WebKit links

Libraries WebKit links that the 10.9 system doesn't provide. **`build_deps.sh`** builds
them all from source with the in-tree toolchain into **`build/`** (`build/lib` +
`build/include` + `build/bin`):

- `lib/libicucore.78.dylib`, WebKit's ICU: Apple's ICU fork (ICU-76142.5.1.200, ICU 78.1) with tz 2026f;
- the static libraries WebKit links directly — libgcrypt/libgpg-error/libtasn1,
  brotli, woff2, and the image codecs. This build decodes every image format in WebCore rather
  than in 10.9's ImageIO, so libjpeg-turbo 3.2.1, libpng 1.6.59, libwebp 1.6.0, libtiff 4.7.2,
  libavif 1.4.2 (on the dav1d below), libheif 1.23.7 (on the FFmpeg below) and libjxl 0.13.0's
  decoder (on highway 1.4.0) are on the path every page's images take, with lcms2 2.20
  transforming the ones that carry an ICC profile;
- Apple's libxml2 39.10 and libxslt 21.13, macOS 26.5's libxml2 2.9.13 and libxslt 1.1.35
  (`lib/libxml2.2.dylib`, `lib/libxslt.1.dylib`, `include/libxml2`, `include/libxslt`), which WebCore
  links in place of the crash-prone 10.9 system libxml2 2.9.0;
- SQLite 3.55.0 (`lib/libsqlite3.dylib`, `include/sqlite3.h`), which supplies WebCore's
  automatic WAL truncation and 64-bit blob bindings;
- the complete GStreamer 1.28.10 runtime — glib 2.90.2, gstreamer core/base/good/bad, gst-rtsp-server and the x264 plugin from ugly,
  FFmpeg + gst-libav, libvpx, dav1d, FDK AAC 3.0.0 (the AAC and xHE-AAC decoder, under
  fdkaacdec), x264 (H.264 encoding), OpenSSL (HLS AES-128 keys),
  gst-plugins-rs 0.15.4+fixup closed-caption parsers/converters —
  plus `bin/gst-inspect-1.0` and `bin/gst-launch-1.0` for on-box debugging;
- `include/readability`, Mozilla's Readability 0.6.0 (the npm release) and Firefox's
  `Readerable.js` (pinned to a commit of Mozilla's Firefox repository), JavaScript that WebKit
  embeds behind Safari 7's Reader;
- `include/cdm`, the Chromium Content Decryption Module interface (pinned to one revision of
  Chromium's own repository) that WebCore's `CDMWidevine.cpp` hosts. Headers only: the module
  is Google's Widevine CDM, which is not redistributable and which WebCore downloads and installs
  at runtime (`AquaWebKitSupport/source/WebCore/platform/graphics/gstreamer/eme/WidevineCdmInstaller.h`).

The Rust caption plugin supplies `cea608tott`, which WebCore requires to convert
in-band CEA-608 into WebVTT. Its pinned Cargo build preserves upstream's unwind
panic strategy and rebuilds the target standard library for 10.9. The toolchain's
host-only support stays under `toolchain/build`; the deployed plugin force-loads
the same shared gap archive as the C plugins. Native Cairo/Pango overlay elements
are an optional default-on upstream feature, disabled here because WebCore renders
the converted cues. All parsers and converters remain enabled.

Every deployed Mach-O targets 10.9, and the script ends by checking, on this host, that every
undefined symbol resolves and that no weak import binds NULL beyond the documented allow-list. No compat or reexport shim dylibs are involved:
the post-10.9 libc gap is closed at link time by a gap archive built from this project's own
polyfill sources and force-loaded into each binary. The dylibs are
self-contained (own `@rpath` + `LC_RPATH @loader_path/../lib`, C++17 runtime alongside).
`scripts/stage-frameworks.sh` deploys each library into the Frameworks directory of the lowest
framework that loads it (`wk_runtime_library_homes` in `scripts/framework-layout.sh`: GLib,
libpsl and libcrypto in JavaScriptCore.framework; curl, libxml2 and the decoders in
WebCore.framework; GStreamer and its plugins' dependencies in WebCore.framework's
`gstreamer/lib`) and gives every one an absolute in-bundle install name.

The script keeps output and workspace in two gitignored directories:

    build/      include/ + lib/ + bin/ + the gap-archive manifests — what WebKit links
    work/       trees/ + tarballs/ + ccache/ — what the build is made with

`build/` is the artifact — run `AquaWebKitSupport/bootstrap.sh` (which runs this script) before
configuring WebKit. `Source/cmake/OptionsMac.cmake` points `AQUAWEBKIT_DEPS` at it and fails
configuration with a pointer to bootstrap if it is empty; `WebKitFindPackage.cmake` finds ICU
there and `OptionsMacGStreamer.cmake` points `GST_ROOT` there. Nothing outside `build_deps.sh`
reads `work/`, and the collect step at the end of a run replaces `build/{include,lib,bin,libexec,share}`
wholesale from what `work/` staged.

Sources, build trees, build tools and the install prefix live in `work/trees/`,
kept between runs: a rerun re-extracts and re-configures nothing it already has, and each
package's own build system decides what to redo. What a package is built from — its section of
`build_deps.sh`, the patches it names, and the values of the settings that section reads without
defining (the ambient compile flags, the shared GStreamer option set, the pinned meson, the
GStreamer, GLib and libffi versions) — is hashed into its build dir, so editing a patch, a flag or
one of those versions re-extracts and rebuilds that package.
Static libraries and build tools are skipped whole once their product is in the tree and their
build dirs are dropped; they are linked before the gap archive joins `LDFLAGS`, so no archive
change reaches them. A change of SDK or compiler is not in the hash; `--clean` discards
`work/trees/` for that. The install prefix inside it bakes absolute paths into its `.pc` files and
install names, so moving the checkout takes one too.

That is what makes an edit to one of the polyfill `shared/` sources cheap. They compile into
the gap archive force-loaded into every dylib here, and no build system tracks its content, so
when the archive's bytes change the script drops every image built from it — found by the
archive's own diagnostics inside them — and each package links again: a relink of the media
runtime, not a rebuild of it.

`build_deps.sh` compiles through **its own ccache** in `work/ccache` (1 GB cap) — separate
from the WebKit build's much larger cache in `WebKitBuild/ccache` so neither can evict the
other. `AQUAWEBKIT_CCACHE` overrides the binary; if none is executable the deps build compiles
uncached. Both it and `work/tarballs/` sit beside `work/trees/` rather than inside it, so
`--clean` keeps them; both are path-independent and survive a move of the checkout.

## Updating

1. Bump the version in `build_deps.sh` (the URL on the library's own line).
2. For a GStreamer bump, update `GSTREAMER_VERSION`/`GLIB_VERSION` in
   `OptionsMacGStreamer.cmake` to match.
3. `./build_deps.sh --clean`. The packages share one install prefix, which keeps the files an
   older version installed (its sonames, a plug-in it no longer builds) until `--clean` empties it.
4. Re-point any prose that names the old version: this file, `patches/README.md`'s
   **Target:** lines, and the header comments in `OptionsMac.cmake` /
   `OptionsMacGStreamer.cmake` / `WebKitFindPackage.cmake`.
