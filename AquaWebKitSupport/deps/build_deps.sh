#!/bin/bash
# Build vendored dependencies for WebKit and its layout-test server on macOS 10.9:
#
#   Apple ICU 76142.5.1.200             -> libicucore.78.dylib, WebKit's one ICU: JSC Intl
#                                          (ucfpos_*/udtitvfmt_*/... that 10.9's ICU 51 libicucore
#                                          lacks), WebCore, libwebrtc, libpsl and the polyfill layer
#   libgpg-error, libgcrypt, libtasn1   -> WebCore USE(GCRYPT) WebCrypto
#   brotli (common/dec/enc)             -> WOFF2 + Brotli Content-Encoding
#   woff2 (decoder)                     -> WOFF2 web font decompression
#   OTS 9.2.0 (static)                  -> the parser behind the CoreText polyfill's memory-safe font
#                                          parser, which every @font-face payload goes through. CoreText
#                                          then opens a font OTS re-serialised from its own bounds-checked
#                                          table structures, rather than the bytes as they arrived. The
#                                          colour and AAT tables OTS models no parser for pass through
#                                          it to the CoreText polyfill's own validators.
#   libwebp 1.3.2 (static)              -> WebCore's WEBPImageDecoder. This build decodes every
#                                          image format in WebCore rather than in 10.9's ImageIO,
#                                          so each of the image libraries below is on the path
#                                          every page's images take.
#   libpng 1.6.43 (static)              -> WebCore's PNGImageDecoder
#   libjpeg-turbo 3.1.2 (static)        -> WebCore's JPEGImageDecoder
#   lcms2 2.16 (static)                 -> ICC conversion for the scalable image decoders
#   libtiff 4.7.2 (static, on libjpeg)  -> this port's TIFFImageDecoder
#   libavif 1.3.0 (static, on dav1d)    -> WebCore's AVIFImageDecoder (10.9's ImageIO
#                                          predates AVIF)
#   libjxl 0.12.0 (static decoder, on   -> WebCore's JPEGXLImageDecoder (10.9's ImageIO
#     highway 1.4.0)                       predates JPEG XL)
#   libheif 1.23.5 (static, on FFmpeg)  -> this port's HEIFImageDecoder: HEIC/HEIF stills, their
#                                          HEVC decoded by FFmpeg's hevc decoder
#   Apple libxml2 39.10 (shared)        -> WebCore XML/SVG parsing: macOS 26.5's libxml2 2.9.13, in
#                                          place of 10.9's crash-prone system libxml2 2.9.0
#   Apple libxslt 21.13 (shared)        -> WebCore XSLT: macOS 26.5's libxslt 1.1.35, built against the
#                                          libxml2 above so one process never holds two libxml2 images
#   SQLite 3.53.4 (shared)              -> WebCore databases and WAL checkpoint/truncation
#   BoringSSL (in-tree, shared)        -> curl TLS, WebCore SSL APIs and HLS AES-128 keys
#   libpsl 0.21.5 (shared, ICU)        -> public-suffix rejection in curl's cookie store
#   zlib 1.4 (shared)                   -> every zlib caller in WebKit and the media runtime, in place
#                                          of 10.9's zlib 1.2.5
#   bzip2 1.0.8 (shared)                -> matroskademux's bzlib track decompression, in place of
#                                          10.9's bzip2 1.0.6
#   zstd 1.5.7 (shared)                 -> the zstd content encoding curl decodes
#   wk_pdf on hayro 0.9.0 (shared)      -> PDFDocumentImage's PDF parser and drawing (this port's
#                                          crate, source/WebCore/platform/graphics/hayro)
#   LLVM runtimes 22.1.1 (shared)       -> the deployed libc++ and libc++abi every C++ image binds
#   nghttp2 1.70.0 + libcurl 8.22.0     -> HTTP/2 networking, on that shared BoringSSL
#   Apache httpd 2.4.68                -> layout-test HTTP/HTTPS, with the toolchain's OpenSSL
#   GLib + GStreamer (GLIB_VER/GST_VER)  -> the media runtime (core, plugins-base/
#     (+ codecs)                           good/bad, gst-libav on FFmpeg 8.1.3 with
#                                          dav1d AV1 decode, libvpx VP8/VP9, FDK AAC
#                                          2.0.3 (static) under fdkaacdec) that
#                                          MediaPlayerPrivateGStreamer drives; built
#                                          shared with @rpath install names
#
# Built with the in-tree clang-22 / 10.9 toolchain. Output lands in
# AquaWebKitSupport/deps/build/{include,lib,bin,libexec,share} -- a gitignored artifact this script
# regenerates. lib/ holds the static link libs plus the whole shared media runtime
# (with lib/gstreamer-1.0 plugins); bin/ holds gst-inspect-1.0/gst-launch-1.0 for
# running pipelines on this host, and libexec/ the plugin scanner they fork. Downloaded source tarballs, build trees, the install prefix
# and its ccache live in the gitignored deps/work; vendored sources stay in Source/.
#
# Everything here compiles against the modern SDK with deployment target 10.9 (SDKROOT
# below is clang's default -isysroot), so every libc symbol that postdates 10.9
# (openat/utimensat/fstatat$INODE64/getentropy/...) is a weak import that binds NULL on
# 10.9 and crashes on first call. The one exception is the gap archive, compiled against
# the REAL 10.9 SDK (-isysroot /) because only those headers emit the inode-ABI symbol
# spellings 64-bit callers reference; it force-loads into every media dylib, so those
# symbols resolve DEFINED at link time instead.
#
# Usage: AquaWebKitSupport/deps/build_deps.sh [--clean | --check-recipes]
#        (or via AquaWebKitSupport/bootstrap.sh)
#
# Sources, build trees and the install prefix persist in work/, so a rerun extracts and configures
# nothing it already has and each package's build system picks up where it left off. --clean discards
# work/trees; the tarball and ccache caches sit beside it and survive.
#
# --check-recipes asks whether deps/build was published by a completed run of this script with
# these inputs (see recipes_key).
set -euo pipefail
# NB: the 10.9 system bash (3.2) does NOT abort when a ( ... ) section subshell fails,
# even under set -e / trap ERR -- hence the explicit `|| exit 1` on every section.

CLEAN=""
CHECK=""
for arg in "$@"; do
    case "$arg" in
        --clean) CLEAN=1 ;;
        --check-recipes) CHECK=1 ;;
        *) echo "usage: build_deps.sh [--clean | --check-recipes]" >&2; exit 2 ;;
    esac
done

# /bin/pwd -P spells a directory as the filesystem does, so the keys and process matches below,
# which compare paths as strings, agree whatever spelling the script was reached by.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && /bin/pwd -P)"
SELF="$HERE/$(basename "${BASH_SOURCE[0]}")"
REPO="$(cd "$HERE/../.." && /bin/pwd -P)"           # repo root
# The one build log. One fd carries this script's package headers and every package's compile
# output, in order. --check-recipes answers on stdout, which under build.sh is this same log.
. "$REPO/AquaWebKitSupport/scripts/build-log.sh"
[ -n "$CHECK" ] || build_log_open
. "$REPO/AquaWebKitSupport/scripts/cctools.sh"
. "$REPO/AquaWebKitSupport/scripts/host-headers.sh"
TC="${AQUAWEBKIT_CLANG:-$REPO/AquaWebKitSupport/toolchain/build/clang}"
CMAKE="${AQUAWEBKIT_CMAKE:-$REPO/AquaWebKitSupport/toolchain/build/cmake/bin/cmake}"
NINJA="${AQUAWEBKIT_NINJA:-$REPO/AquaWebKitSupport/toolchain/build/ninja/bin/ninja}"
NASM="${AQUAWEBKIT_NASM:-$REPO/AquaWebKitSupport/toolchain/build/nasm/bin/nasm}"
SDK="${AQUAWEBKIT_SDK:-$(dirname "$REPO")/MacOSX26.1.sdk}"

# The media-runtime versions. AquaWebKitSupport/cmake/OptionsMacGStreamer.cmake states the same
# numbers to WebKit's build as GSTREAMER_VERSION/GLIB_VERSION.
GST_VER=1.28.7
GLIB_VER=2.90.1

# The Objective-C classes GLib and GStreamer define. The runtime's class namespace is process-wide,
# and an application hosting WebKit can load its own copy of these libraries, so this runtime's
# classes carry a private prefix. The Objective-C class names step fails on a class missing here.
OBJC_PRIVATE_CLASSES="GNotificationCenterDelegate GstCocoaApplicationDelegate GstGLCAOpenGLLayer GstGLNSView
    GstGLNSWindow GstGLView GstOSXVideoSinkWindow GstBufferObject GstWindowDelegate GstOSXVideoSinkObject
    GstAVFAssetReader GstAVFVideoSrcImpl"
OBJC_PRIVATE_CLASS_FLAGS=$(for c in $OBJC_PRIVATE_CLASSES; do printf ' -D%s=AquaWebKit_%s' "$c" "$c"; done)

# The in-tree clang ships the libc++ dylibs but not its headers; those live in the SDK.
# clang on Darwin reads SDKROOT as the default -isysroot, so this puts <memory>/<string>
# (and the system frameworks/headers) on the search path for every sub-build below.
export SDKROOT="$SDK"

# /usr/bin/make, gnumake, ar, etc. are xcode-select shims that forward to whatever
# developer dir is selected at the time. The toolchain's own cctools lead the PATH, and
# the DEVELOPER_DIR below fixes where the remaining shims forward, so this script is
# independent of the machine's current xcode-select state. The in-tree ninja and nasm
# dirs join the PATH for meson and the assembly-heavy codec builds.
export PATH="$(dirname "$NASM"):$(dirname "$NINJA"):$CCTOOLS:$PATH"
# Same reason, for the sub-builds that reach a tool through `xcrun` rather than PATH (libavif's
# static-library merge runs `xcrun libtool`). xcrun resolves against DEVELOPER_DIR, and with an
# Xcode selected it first tries to read SDKROOT as an SDK NAME, fails on this absolute path, and
# then reports the utility itself as missing. Either developer dir carries the tools these
# sub-builds ask xcrun for; this names whichever one is installed.
if [ -d /Library/Developer/CommandLineTools ]; then
    export DEVELOPER_DIR=/Library/Developer/CommandLineTools
else
    _devdir="$(xcode-select -p 2>/dev/null || true)"
    if [ -n "$_devdir" ]; then export DEVELOPER_DIR="$_devdir"; fi
    unset _devdir
fi

DEST="$HERE/build"                                 # gitignored output: include/ + lib/ + bin/, what WebKit links
WORK="$HERE/work"                                  # gitignored workspace, read by this script alone
# The build trees, the tools they need and the prefix they install into, kept between runs
# so a rerun is incremental. That is what makes an edit to a gap-archive source a relink of the media
# runtime rather than a rebuild of it: every object below is unchanged, only the archive force-loaded
# into them moved.
SCRATCH="$WORK/trees"
# Tarballs cache in a persistent dir so a rerun after a mid-script failure
# does not re-download everything.
SRC="$WORK/tarballs"
STAGE="$SCRATCH/install"                            # full autotools install prefix
HTTPD_STAGE="$SCRATCH/httpd-install"
HTTPD_CONFIG="$REPO/LayoutTests/http/conf/apache2.4-darwin-httpd.conf"
HTTPD_OPENSSL="$REPO/AquaWebKitSupport/toolchain/build/openssl"
RUST_TOOLCHAIN_KEY=$( (
    cd "$REPO/AquaWebKitSupport/toolchain" || exit 1
    /usr/bin/shasum -a 256 scripts/build_rust.sh scripts/build_rust.py scripts/rust-env.sh \
        scripts/rustc-wrapper.sh scripts/rust-bootstrap-inputs.json \
        scripts/build_rust_compiler.py patches/rust-macos-deployment-floor.patch
  ) | /usr/bin/shasum -a 256 | awk '{ print $1 }') || exit 1
HTTPD_INPUT_KEY=$( ( /usr/bin/shasum -a 256 < "$HTTPD_CONFIG" \
    && cd "$HTTPD_OPENSSL" && find lib/libssl.a lib/libcrypto.a include lib/pkgconfig -type f -print \
        | LC_ALL=C sort | tr '\n' '\0' | xargs -0 /usr/bin/shasum -a 256 ) \
    | /usr/bin/shasum -a 256 | awk '{ print $1 }') || exit 1

# The TLS source is the same vendored tree libwebrtc compiles. Hash its content, including
# generated assembly and build files, so an upstream roll or local edit invalidates both
# BoringSSL and curl and the published recipe stamp.
BORINGSSL_SRC="$REPO/Source/ThirdParty/libwebrtc/Source/third_party/boringssl/src"
# libwebrtc compiles its own copy of these sources for WebRTC's DTLS; the browser ClientHello
# belongs to the shared library curl and WebCore share, so the patch is applied to a copy.
BORINGSSL_TREE="$SCRATCH/boringssl-src"
BORINGSSL_KEY=$( ( cd "$BORINGSSL_SRC" && find . -type f -print | LC_ALL=C sort \
    | tr '\n' '\0' | xargs -0 /usr/bin/shasum -a 256 ) \
    | /usr/bin/shasum -a 256 | awk '{ print $1 }') || exit 1

# recipes_key covers this script, its patches, the TLS sources and the Apache inputs. The
# collect step drops deps/build's copy and the end of the run writes it back, so the key is in the
# tree only when a run carried every package and manifest through to the end.
recipes_key() {
  local p
  { /usr/bin/shasum -a 256 < "$SELF"
    printf '%s\n' "$BORINGSSL_KEY"
    printf '%s\n' "$HTTPD_INPUT_KEY"
    printf '%s\n' "$RUST_TOOLCHAIN_KEY"
    for p in "$HERE"/patches/*.patch; do printf '%s\n' "$p"; done | LC_ALL=C sort \
      | while read -r p; do printf '%s\n' "${p##*/}"; /usr/bin/shasum -a 256 < "$p"; done
  } | /usr/bin/shasum -a 256 | awk '{ print $1 }'
}
if [ -n "$CHECK" ]; then
    if [ "$(cat "$DEST/.recipes" 2>/dev/null)" = "$(recipes_key)" ]; then
        echo "### deps recipes: deps/build carries this script and these patches"
        exit 0
    fi
    echo "### deps recipes: deps/build was not published from this script and these patches"
    exit 1
fi

RECIPES_KEY=$(recipes_key) || exit 1

mkdir -p "$SCRATCH"

# One run owns the workspace, and it holds the lock (fd-lock.sh) before it reads or discards anything in
# it; a second run waits for the first. LOCK_OWNER names the holder for build.sh, which waits out a relink
# its own stale run started and checks for a running one by taking the lock for an instant.
. "$REPO/AquaWebKitSupport/scripts/fd-lock.sh"
LOCK="$WORK/.build_deps.lock"
LOCK_OWNER="$WORK/.build_deps.pid"
LOCK_HELD=""
trap 'rc=$?; fd_lock_stop_waiter; [ -n "$LOCK_HELD" ] && { rm -f "$LOCK_OWNER"; fd_unlock 7; }; build_log_report $rc' EXIT
if ! fd_lock 7 "$LOCK" try; then
    echo "### waiting: $LOCK is held (pid $(cat "$LOCK_OWNER" 2>/dev/null))"
    fd_lock 7 "$LOCK" wait || exit 1
fi
LOCK_HELD=1
echo $$ > "$LOCK_OWNER"

# The collect step at the end replaces deps/build/{include,lib,bin,libexec,share}, which every WebKit link reads.
# Candidates come from ps -axo pid=,command=, which lists every process with its full command line:
# those whose command ends in a build.sh, resolved below against this checkout's.
WEBKIT_BUILD="$REPO/AquaWebKitSupport/build.sh"
_webkit_build_pids() {
    local p tok cwd waiter started parent waiting
    for p in $(ps -axo pid=,command= | awk '$0 !~ / -c / && $NF ~ /(^|\/)build\.sh$/ { print $1 }'); do
        tok=$(ps -o command= -p "$p" 2>/dev/null | tr ' ' '\n' | grep -E '(^|/)build\.sh$' | head -1)
        [ -n "$tok" ] || continue
        case "$tok" in
            /*) ;;
            *)  cwd=$(lsof -a -d cwd -Fn -p "$p" 2>/dev/null | sed -n 's/^n//p' | head -1); tok="$cwd/$tok";;
        esac
        if [ "$(cd "$(dirname "$tok")" 2>/dev/null && echo "$(/bin/pwd -P)/$(basename "$tok")")" = "$WEBKIT_BUILD" ]; then
            parent="$p"; waiting=0
            while [ "${parent:-0}" -gt 1 ]; do
                waiter="$REPO/WebKitBuild/Release/.takeover-waiters/$parent"
                started="$(ps -o lstart= -p "$parent" 2>/dev/null)"
                if [ -n "$started" ] && [ "$(cat "$waiter" 2>/dev/null)" = "$started" ]; then
                    waiting=1
                    break
                fi
                parent="$(ps -o ppid= -p "$parent" 2>/dev/null | tr -d ' ')"
            done
            [ "$waiting" -eq 1 ] && continue
            echo "$p"
        fi
    done
}
# A build.sh that is blocked invoking this script has linked nothing yet and names itself in
# WK_BUILD_AWAITING_DEPS. Takeover waiters carry a process-specific marker until the
# dependency owner exits; every other build is an active consumer.
_refuse_under_webkit_build() {
    local pids
    pids="$(_webkit_build_pids | sort -un | awk -v self="${WK_BUILD_AWAITING_DEPS:-}" '$0 != self' | tr '\n' ' ')"
    [ -n "${pids// /}" ] || return 0
    echo "FATAL: a WebKit build is running (pids: $pids) and links from $DEST." >&2
    echo "       Rerun when it is done." >&2
    exit 1
}
_refuse_under_webkit_build

if [ -n "$CLEAN" ]; then
    echo "### --clean: discarding $SCRATCH"
    rm -rf "$SCRATCH"; mkdir -p "$SCRATCH"
fi

for tool in "$TC/bin/clang" "$NASM" "$CMAKE" "$NINJA"; do
    [ -x "$tool" ] || { echo "FATAL: no $tool; run AquaWebKitSupport/bootstrap.sh." >&2; exit 1; }
done

# Per-run scratch, emptied at the start of every run.
RUN="$SCRATCH/run"
rm -rf "$RUN"; mkdir -p "$RUN"

# ccache for the dependency builds. It gets its OWN cache, separate from the WebKit build's
# (WebKitBuild/ccache, ~20 GB): these are third-party sources that change only when a version here is
# bumped, so they neither need nor deserve room in the cache the WebKit tree churns through, and
# keeping them apart means a WebKit-side eviction storm cannot throw away a GStreamer rebuild's worth
# of objects (or the other way round). 1 GB holds the whole dependency set with room to spare. It sits
# in work/ beside the build trees rather than in the output tree, so neither --clean nor the collect
# step below reaches it.
#
# CCACHE_BASEDIR rewrites absolute paths under the build tree to relative and CCACHE_NOHASHDIR keeps
# the build directory out of the hash, so the cache still answers when the tree moves with the
# checkout.
# ccache 3.7 hashes LANG, LC_ALL, LC_CTYPE and LC_MESSAGES. Agent command runners inject
# LC_ALL=C.UTF-8 and LC_CTYPE=C.UTF-8 even when an interactive shell does not, which otherwise
# puts every agent compilation in a distinct cache namespace. Match the canonical interactive
# build environment explicitly so human and agent builds share the existing cache entries.
export LANG=en_US.UTF-8
unset LC_ALL LC_CTYPE LC_MESSAGES
CCACHE="${AQUAWEBKIT_CCACHE:-$REPO/AquaWebKitSupport/toolchain/build/ccache/bin/ccache}"
if [ -x "$CCACHE" ]; then
    export CCACHE_DIR="$WORK/ccache"
    export CCACHE_BASEDIR="$SCRATCH"
    export CCACHE_NOHASHDIR=1
    mkdir -p "$CCACHE_DIR"
    "$CCACHE" --max-size=1G > /dev/null || exit 1
else
    echo "### no ccache at $CCACHE — building the deps uncached"
    CCACHE=""
fi

# The bare compiler paths, for the sub-builds that need a single executable (CMake takes the launcher
# separately); everything else gets the ccache-prefixed form below, which autotools, meson and a
# direct "$CXX …" invocation all handle.
CC_BIN="$TC/bin/clang"
CXX_BIN="$TC/bin/clang++"
export CC="${CCACHE:+$CCACHE }$CC_BIN"
export CXX="${CCACHE:+$CCACHE }$CXX_BIN"
# meson probes objc separately; without these it picks up the CommandLineTools clang,
# which cannot read the modern SDK's .tbd stubs ("library not found for -lSystem").
export OBJC="$CC"
export OBJCXX="$CXX"
export AR="$TC/bin/llvm-ar"
export RANLIB="$TC/bin/llvm-ranlib"
# Classic BSD nm: libtool's symbol-pipe probing only understands its output.
export NM="$CCTOOLS/nm"
export MACOSX_DEPLOYMENT_TARGET=10.9
export CFLAGS="-O2 -mmacosx-version-min=10.9"
export CXXFLAGS="-O2 -mmacosx-version-min=10.9"
export OBJCFLAGS="-O2 -mmacosx-version-min=10.9"
# Staging gives each private dylib and its imports absolute in-bundle paths.
export LDFLAGS="-mmacosx-version-min=10.9 -Wl,-headerpad_max_install_names"

INT="$CCTOOLS/install_name_tool"
NMBIN="$CCTOOLS/nm"

# The clang-22 toolchain's clang.cfg/clang++.cfg add a default link set (libc++/
# objc/frameworks). That is correct for building WebKit but breaks autotools/gnulib
# feature probes: the auto-linked archives make AC_CHECK_FUNC/header-generation
# misbehave (libgcrypt decides getpid/clock are "missing" and compiles #error stubs;
# gnulib leaks raw typedefs into the Makefile -> /bin/sh syntax error).
#
# So the autotools deps (libgpg-error/libgcrypt/libtasn1) compile with a VANILLA
# clang (--no-default-config): the same 10.9-targeting compiler against the same SDK,
# minus that auto-linked set, so the probes measure the compiler rather than the config.

# One install prefix serves every package below, and several of them probe it: a configure run
# before another package installs into that prefix resolves a feature differently from one run
# after. So every optional feature this build depends on is stated on its own configure line --
# libgpg-error/libgcrypt/libtasn1 --disable-nls, flac --enable-ogg, -Dorc=enabled on the three
# GStreamer modules that have the option -- and a missing dependency then fails that configure
# instead of quietly dropping the feature. gnulib's search of $prefix is one such probe: it resolves
# libgpg-error's NLS against GLib's proxy libintl whenever that is already installed there.
# The resulting .a is pure object code; the polyfill that resolves any post-10.9 symbol
# is linked later at WebKit link time.
VBIN="$SCRATCH/vanilla-bin"
mkdir -p "$VBIN"
# -Wno-implicit-function-declaration / -Wno-implicit-int: pre-C99 constructs that are
# hard errors in clang >= 16 (e.g. libgcrypt's bench-slope.c calls gettimeofday
# implicitly); relaxing them is the standard way to build old autotools C with new clang.
LENIENT='-Wno-implicit-function-declaration -Wno-implicit-int'
# These go through ccache too (see the cache setup above); "$CCACHE" is empty when there is none,
# which leaves the exec line exactly as it was.
# write_stable <file>: stdin becomes <file> only when it differs from what is there, so a wrapper keeps
# its mtime -- the identity ccache's default compiler_check gives the compiler -- across runs.
write_stable() {
  cat > "$1.next" || return 1
  if cmp -s "$1.next" "$1"; then rm -f "$1.next"; else mv -f "$1.next" "$1"; fi
}
printf '#!/bin/sh\nexec %s "%s/bin/clang" --no-default-config %s "$@"\n'   "$CCACHE" "$TC" "$LENIENT" | write_stable "$VBIN/cc" || exit 1
chmod +x "$VBIN/cc"
printf '#!/bin/sh\nexec %s "%s/bin/clang++" --no-default-config %s "$@"\n' "$CCACHE" "$TC" "$LENIENT" | write_stable "$VBIN/cxx" || exit 1
chmod +x "$VBIN/cxx"
CC_VANILLA="$VBIN/cc"
CXX_VANILLA="$VBIN/cxx"

mkdir -p "$SRC" "$STAGE" "$DEST/include" "$DEST/lib"

# fetch <url> <dest-file>. Lands via a .part file carrying this run's pid, so an interrupted transfer
# cannot leave a truncated file at the cache path (which get() would then trust forever), and concurrent
# runs fetching the same URL each own their temp path.
fetch() {
  local url="$1" out="$2" tmp="$2.$$.part" rc
  curl -fsSL -m 600 -o "$tmp" "$url"; rc=$?
  if [ $rc -eq 0 ] && [ -s "$tmp" ]; then mv "$tmp" "$out"; return 0; fi
  echo "fetch: $url curl rc=$rc bytes=$(/usr/bin/stat -f%z "$tmp" 2>/dev/null || echo none)" >&2
  rm -f "$tmp"
  return 1
}

# fetch_cached <url> <dest>: fetch into the tarball cache and copy from there, so a rerun
# reuses it. For the pinned subproject sources below, whose hosts rate-limit a repeated run.
fetch_cached() {
  local url="$1" dest="$2" f
  # Keyed by the URL, so bumping a pinned revision fetches afresh rather than reusing an
  # archive saved under the same destination name.
  f="$SRC/$(printf '%s' "$url" | shasum | cut -c1-12)-$(basename "$dest")"
  [ -f "$f" ] || ( echo "download $(basename "$dest")" >&2 && fetch "$url" "$f" ) || return 1
  cp "$f" "$dest"
}

# recipe_key <line>: what the package around <line> is built from -- its own section of this script
# (from its ==== banner to the next one, so its URL, its patches by name and its configure and build
# commands are all in it), the content of every patch it names, the ambient compile flags, and the
# values behind the shared setting names the section carries. The stamps below hold a build dir to
# this key.
recipe_key() {
  local start end section names p
  start=$(awk -v n="$1" 'NR <= n && /^echo "==== /{ s = NR } END { print s + 0 }' "$SELF")
  end=$(awk -v n="$start" 'NR > n && /^echo "==== /{ print NR - 1; exit } END { print NR }' "$SELF" | head -1)
  section=$(sed -n "${start},${end}p" "$SELF")
  # The patches the section applies, named in the one form every application below is written in, so
  # a patch path belonging to another tree is not one of them. Each must be in the checkout: a name
  # that resolves to nothing otherwise hashes to a key stating a recipe the tree does not hold.
  names=$(printf '%s\n' "$section" | { grep -oE '\$HERE/patches/[A-Za-z0-9._-]+\.patch' || true; } \
          | sed 's|^\$HERE/||' | sort -u)
  for p in $names; do
    [ -f "$HERE/$p" ] || { echo "recipe_key: $p is applied by a recipe and is not in the checkout" >&2; return 1; }
  done
  { printf '%s\n' "$section"
    for p in $names; do /usr/bin/shasum -a 256 "$HERE/$p"; done
    printf '%s\n' "$CFLAGS" "$CXXFLAGS" "$OBJCFLAGS" "$LDFLAGS"
    [ -z "${CXX_RUNTIME:-}" ] || printf 'CXX_RUNTIME=%s\n' "$CXX_RUNTIME"
    # A setting a section reads by name, hashed for the sections that name it. Two are reached
    # through another name: the vanilla compiler wrappers carry $LENIENT, and "$MESON" is the pin.
    case "$section" in *BoringSSL*|*BORINGSSL*|*hls-crypto=openssl*)
                                            printf 'BORINGSSL_KEY=%s\n' "$BORINGSSL_KEY";; esac
    case "$section" in *'$GSTOPTS'*)          printf 'GSTOPTS=%s\n'   "${GSTOPTS:-}";; esac
    case "$section" in *_VANILLA*)            printf 'LENIENT=%s\n'   "${LENIENT:-}";; esac
    case "$section" in *'"$MESON"'*)          printf 'MESON_PIN=%s\n' "${MESON_PIN:-}";; esac
    case "$section" in *build_rust.sh*)        printf 'RUST_TOOLCHAIN_KEY=%s\n' "$RUST_TOOLCHAIN_KEY";; esac
    case "$section" in *HTTPD_*)              printf 'HTTPD_INPUT_KEY=%s\n' "$HTTPD_INPUT_KEY";; esac
    case "$section" in *GST_VER*)             printf 'GST_VER=%s\n' "$GST_VER";; esac
    case "$section" in *GLIB_VER*)            printf 'GLIB_VER=%s\n' "$GLIB_VER";; esac
    case "$section" in *OBJC_PRIVATE_CLASS_FLAGS*) printf 'OBJC_PRIVATE_CLASS_FLAGS=%s\n' "$OBJC_PRIVATE_CLASS_FLAGS";; esac
  } | /usr/bin/shasum -a 256 | awk '{ print $1 }'
}

# get <url> <label>: download the tarball (once) and extract it, echoing the build
# dir. To update a library, change its version in the URL on its line below.
# A dir prepared from this recipe is handed back as it stands; anything else -- a version bump, an
# edited patch or flag, an interrupted configure -- is extracted afresh.
get() {
  local url="$1" label="$2" f d key; f="$SRC/$(basename "$url")"; d="$SCRATCH/build-$label"
  key="$(recipe_key "${BASH_LINENO[0]}")"
  # NB: this function's stdout is captured by the caller ($(get ...)) as the build dir,
  # so the progress line must go to stderr or it corrupts the returned path.
  [ -f "$f" ] || ( echo "download $(basename "$url")" >&2 && fetch "$url" "$f" ) || return 1
  if [ -f "$d/.prepared" ] && [ "$(cat "$d/.recipe" 2>/dev/null)" = "$key" ]; then
    echo "$d"; return 0
  fi
  rm -rf "${d:?}"; mkdir -p "$d"
  tar xf "$f" -C "$d" --strip-components=1 || return 1
  printf '%s\n' "$key" > "$d/.recipe"
  echo "$d"
}

# prepare <dir> / prepared <dir>: the steps a build dir takes once -- patches, subproject downloads,
# configure -- around the compile and install, which every run repeats so a relink reaches every
# package. Meson refuses a second setup outright; the rest is repeated work. The stamp lands only
# once they have all succeeded, so an interrupted prepare re-extracts.
prepare()  { [ ! -f "$1/.prepared" ]; }
prepared() { : > "$1/.prepared"; }

# built <label> <product> / finished <label> <dir>: the whole-package skip, for the static libraries
# and the build tools. Neither links the gap archive, so no archive change can invalidate one: once its
# product is in the tree the package is done for this recipe, and its build dir -- ICU's is the largest
# here -- is dropped. What the dir compiled stays in manifests/<label>.json (scripts/compiled_sources.py),
# which scripts/generate-legal.py reads. <product> is a path within the tree.
built() {
  [ -e "$SCRATCH/$2" ] || return 1
  [ -f "$SCRATCH/manifests/$1.json" ] || return 1
  [ "$(cat "$SCRATCH/stamps/$1" 2>/dev/null)" = "$(recipe_key "${BASH_LINENO[0]}")" ] || return 1
  echo "  already built"
}
finished() {
  local k
  k=$(recipe_key "${BASH_LINENO[0]}") || return 1
  "$REPO/AquaWebKitSupport/toolchain/build/python3/bin/python3" -I "$REPO/AquaWebKitSupport/scripts/compiled_sources.py" \
      manifest "${2:?}" "$SCRATCH/manifests/$1.json" || return 1
  mkdir -p "$SCRATCH/stamps" && printf '%s\n' "$k" > "$SCRATCH/stamps/$1" && rm -rf "${2:?}"
}
# link_record <image> <input>...: the objects and archives a recipe links into an image itself, with no
# build system to record them, in links/<image name>.txt for scripts/generate-legal.py.
link_record() {
  local image="$1"; shift
  mkdir -p "$SCRATCH/links" && printf '%s\n' "$@" > "$SCRATCH/links/$(basename "$image").txt"
}

echo "==== Apple ICU 76142.5.1.200 ===="
# The ICU macOS 26.5 ships as libicucore (ICU 78.1, Unicode 17, with Apple's CLDR data and
# calendar astronomy), the library upstream's Cocoa port runs its Intl, IDNA and text
# segmentation against. CPPFLAGS are the definitions Apple's makefile compiles it with. Its
# C++ build tools use the full clang wrapper's libc++; unversioned exports match
# U_DISABLE_RENAMING=1. DateTimePatternGenerator includes the os_feature_enabled() SPI header,
# which the public SDK lacks; apple-sdk/ declares it as PAL's FeatureFlagsSPI.h does, and the
# polyfill layer defines _os_feature_enabled_impl. Apple's tree keeps ICU's LICENSE one level
# above where icu4c's install rule reads it.
# macOS replaces the time zone resources at run time with its current tz release; here that
# release, as ICU's tz update publishes it, is compiled into the data.
u=https://github.com/apple-oss-distributions/ICU/archive/refs/tags/ICU-76142.5.1.200.tar.gz
TZ_UPDATE=https://raw.githubusercontent.com/unicode-org/icu-data/bae5ca647fa41703393dbf00240ec1b807a9c353/tzdata/icunew/2026e/44
if ! built icu install/lib/libicuuc.a; then
    d=$(get "$u" icu) || exit 1
    for f in zoneinfo64 timezoneTypes metaZones windowsZones; do
        fetch_cached "$TZ_UPDATE/$f.txt" "$d/icu/icu4c/source/data/misc/$f.txt" || exit 1
    done
    mkdir -p "$d/apple-sdk/os" || exit 1
    printf '%s\n' '#pragma once' '#include <stdbool.h>' \
        '#define os_feature_enabled(d, f) _os_feature_enabled_impl(#d, #f)' \
        '#ifdef __cplusplus' 'extern "C"' '#endif' \
        'bool _os_feature_enabled_impl(const char *domain, const char *feature);' \
        > "$d/apple-sdk/os/feature_private.h" || exit 1
    cp -p "$d/icu/LICENSE" "$d/icu/icu4c/LICENSE" || exit 1
    # -MD: a depfile for every object, the data library's included, which ICU's own rules do not write.
    ( cd "$d/icu/icu4c/source" \
      && CPPFLAGS="-DSTD_INSPIRED -DU_SHOW_CPLUSPLUS_API=1 -DU_SHOW_INTERNAL_API=1 -DU_TIMEZONE=timezone -DUCONFIG_NO_MF2=1 -idirafter $d/apple-sdk" \
         CFLAGS="$CFLAGS -MD" CXXFLAGS="$CXXFLAGS -std=c++17 -MD" ./configure --prefix="$STAGE" \
           --enable-static --disable-shared --disable-renaming \
           --disable-samples --disable-tests --disable-extras --disable-icuio --disable-layoutex \
      && make -j2 && make install ) || exit 1
    finished icu "$d"
fi

echo "==== libgpg-error ===="
u=https://gnupg.org/ftp/gcrypt/libgpg-error/libgpg-error-1.51.tar.bz2
if ! built gpgerror install/lib/libgpg-error.a; then
    d=$(get "$u" gpgerror)
    ( cd "$d" && ./configure CC="$CC_VANILLA" --prefix="$STAGE" --disable-shared \
        --enable-static --disable-doc --disable-tests --disable-languages --disable-nls \
      && make -j2 && make install ) || exit 1
    finished gpgerror "$d"
fi

echo "==== libgcrypt ===="
u=https://gnupg.org/ftp/gcrypt/libgcrypt/libgcrypt-1.11.0.tar.bz2
# ac_cv_sys_symbol_underscore=yes: Mach-O prefixes every C symbol with an underscore, and
# mpi/sysdep.h's C_SYMBOL_NAME() adds it only when this is yes -- which is what makes the amd64 MPI
# assembly define the names the C code calls. libgcrypt's probe cannot reach that answer here:
# libtool's Darwin symbol pipe appends the bare name after the underscored one, "T _nm_test_func
# nm_test_func", so the probe's end-anchored ' _nm_test_func$' never matches and its ' nm_test_func$'
# fallback does, leaving the default no. The assembly then defines _gcry_mpih_lshift where the C
# code references __gcry_mpih_lshift. Stating the platform's own answer puts the amd64 MPI path in
# the archive instead of the pure-C one.
if ! built gcrypt install/lib/libgcrypt.a; then
    d=$(get "$u" gcrypt)
    # -MD: a depfile for the objects libgcrypt's own rules compile without automake's.
    ( cd "$d" && ./configure CC="$CC_VANILLA" CFLAGS="$CFLAGS -MD" ac_cv_sys_symbol_underscore=yes --prefix="$STAGE" \
        --disable-shared --enable-static --disable-doc --disable-nls --with-libgpg-error-prefix="$STAGE" \
      && make -j2 && make install ) || exit 1
    finished gcrypt "$d"
fi

echo "==== libtasn1 ===="
u=https://ftp.gnu.org/gnu/libtasn1/libtasn1-4.20.0.tar.gz
if ! built tasn1 install/lib/libtasn1.a; then
    d=$(get "$u" tasn1)
    ( cd "$d" && ./configure CC="$CC_VANILLA" --prefix="$STAGE" --disable-shared \
        --enable-static --disable-doc --disable-nls \
      && make -j2 && make install ) || exit 1
    finished tasn1 "$d"
fi

echo "==== brotli ===="
u=https://github.com/google/brotli/archive/refs/tags/v1.1.0.tar.gz
if ! built brotli install/lib/libbrotlidec.a; then
    d=$(get "$u" brotli)
    ( cd "$d" && mkdir -p out && cd out \
      && "$CMAKE" -G Ninja -DCMAKE_MAKE_PROGRAM="$NINJA" \
           -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF \
           -DCMAKE_C_COMPILER="$CC_BIN" -DCMAKE_CXX_COMPILER="$CXX_BIN" \
           ${CCACHE:+-DCMAKE_C_COMPILER_LAUNCHER="$CCACHE" -DCMAKE_CXX_COMPILER_LAUNCHER="$CCACHE"} \
           -DCMAKE_AR="$AR" -DCMAKE_RANLIB="$RANLIB" \
           -DCMAKE_INSTALL_PREFIX="$STAGE" .. \
      && "$NINJA" -j2 && "$NINJA" install ) || exit 1
    finished brotli "$d"
fi

echo "==== woff2 (decoder) ===="
u=https://github.com/google/woff2/archive/refs/tags/v1.0.2.tar.gz
if ! built woff2 install/lib/libwoff2dec.a; then
    d=$(get "$u" woff2)
    ( cd "$d" && \
      $CXX -std=c++11 -O2 -mmacosx-version-min=10.9 -fno-exceptions -MD \
        -Iinclude -Isrc -I"$STAGE/include" -c \
        src/woff2_dec.cc src/table_tags.cc src/variable_length.cc \
        src/woff2_common.cc src/woff2_out.cc \
      && "$AR" rcs libwoff2dec.a woff2_dec.o table_tags.o variable_length.o \
           woff2_common.o woff2_out.o \
      && mkdir -p "$STAGE/include/woff2" \
      && cp include/woff2/*.h "$STAGE/include/woff2/" \
      && cp libwoff2dec.a "$STAGE/lib/" ) || exit 1
    finished woff2 "$d"
fi

echo "==== OTS 9.2.0 (OpenType Sanitiser) ===="
# The parser standing between remote font bytes and CoreText. OTS parses a sfnt into its own
# bounds-checked table structures and writes a fresh font back out, so every table directory entry,
# offset and length CoreText reads is one OTS computed rather than one the font supplied.
# Graphite is off: CoreText renders no Graphite, and those tables are the only thing that wants lz4.
# Hidden visibility: this lands in libpolyfill.a, whose members are hidden so the layer stays
# confined to WebKit and nothing else in the process binds to it.
# Its WOFF 1.0 zlib calls bind at the WebKit link to the zlib built below; the woff2/brotli above cover
# the other WOFF paths in ots.cc.
u=https://github.com/khaledhosny/ots/releases/download/v9.2.0/ots-9.2.0.tar.xz
if ! built ots install/lib/libots.a; then
    d=$(get "$u" ots)
    ( cd "$d" \
      && printf '#define OTS_SYNTHESIZE_MISSING_GVAR 1\n#define OTS_COLR_CYCLE_CHECK 1\n' > src/config.h \
      && $CXX -std=c++11 -O2 -mmacosx-version-min=10.9 -fno-exceptions -fno-rtti \
           -fvisibility=hidden -fvisibility-inlines-hidden \
           -DHAVE_CONFIG_H -MD -Iinclude -Isrc -I"$STAGE/include" -c \
           $(ls src/*.cc | grep -v -E 'src/(feat|glat|gloc|sile|silf|sill)\.cc') \
      && "$AR" rcs libots.a *.o \
      && cp include/opentype-sanitiser.h "$STAGE/include/" \
      && cp libots.a "$STAGE/lib/" ) || exit 1
    finished ots "$d"
fi

echo "==== libwebp 1.3.2 ===="
# WebCore's own WEBPImageDecoder (USE_WEBP): 10.9's ImageIO cannot decode WebP, and the
# format is now ubiquitous. Only the decode side is used -- libwebp.a (decoder + the
# encoder objects that come with it), libwebpdemux.a for animated WebP, and libsharpyuv.a,
# which libwebp.a references. The command-line tools are off: they want libpng/libjpeg/
# giflib, none of which this build has or WebKit needs.
u=https://storage.googleapis.com/downloads.webmproject.org/releases/webp/libwebp-1.3.2.tar.gz
if ! built libwebp install/lib/libwebp.a; then
    d=$(get "$u" libwebp)
    ( cd "$d" && mkdir -p out && cd out \
      && "$CMAKE" -G Ninja -DCMAKE_MAKE_PROGRAM="$NINJA" \
           -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF \
           -DCMAKE_C_COMPILER="$CC_BIN" -DCMAKE_CXX_COMPILER="$CXX_BIN" \
           ${CCACHE:+-DCMAKE_C_COMPILER_LAUNCHER="$CCACHE" -DCMAKE_CXX_COMPILER_LAUNCHER="$CCACHE"} \
           -DCMAKE_AR="$AR" -DCMAKE_RANLIB="$RANLIB" \
           -DWEBP_BUILD_ANIM_UTILS=OFF -DWEBP_BUILD_CWEBP=OFF -DWEBP_BUILD_DWEBP=OFF \
           -DWEBP_BUILD_GIF2WEBP=OFF -DWEBP_BUILD_IMG2WEBP=OFF -DWEBP_BUILD_VWEBP=OFF \
           -DWEBP_BUILD_WEBPINFO=OFF -DWEBP_BUILD_WEBPMUX=OFF -DWEBP_BUILD_EXTRAS=OFF \
           -DCMAKE_INSTALL_PREFIX="$STAGE" .. \
      && "$NINJA" -j2 && "$NINJA" install ) || exit 1
    finished libwebp "$d"
fi

echo "==== libpng 1.6.43 ===="
# WebCore's own PNGImageDecoder (USE_PNG), which ScalableImageDecoder::create routes files
# carrying acTL to: 10.9's ImageIO reports an animated PNG as a single frame, so APNGs render
# static. Decode only, static, beside libwebp; its zlib calls bind at the WebKit link to the zlib built
# below. The command-line tools and the test programs are off.
u=https://download.sourceforge.net/libpng/libpng-1.6.43.tar.xz
if ! built libpng install/lib/libpng16.a; then
    d=$(get "$u" libpng)
    ( cd "$d" && mkdir -p out && cd out \
      && "$CMAKE" -G Ninja -DCMAKE_MAKE_PROGRAM="$NINJA" \
           -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF \
           -DCMAKE_C_COMPILER="$CC_BIN" -DCMAKE_CXX_COMPILER="$CXX_BIN" \
           ${CCACHE:+-DCMAKE_C_COMPILER_LAUNCHER="$CCACHE" -DCMAKE_CXX_COMPILER_LAUNCHER="$CCACHE"} \
           -DCMAKE_AR="$AR" -DCMAKE_RANLIB="$RANLIB" \
           -DPNG_SHARED=OFF -DPNG_STATIC=ON -DPNG_FRAMEWORK=OFF \
           -DPNG_TESTS=OFF -DPNG_TOOLS=OFF \
           -DCMAKE_INSTALL_PREFIX="$STAGE" .. \
      && "$NINJA" -j2 && "$NINJA" install ) || exit 1
    finished libpng "$d"
fi

echo "==== libjpeg-turbo 3.1.2 ===="
# WebCore's own JPEGImageDecoder. Every JPEG the engine draws decodes here, so the SIMD
# paths are required rather than optional -- REQUIRE_SIMD makes a missing nasm a configure failure
# instead of a silent fall back to the C scalar decoder. The TurboJPEG wrapper API and the Java
# bindings have no caller in WebKit.
u=https://github.com/libjpeg-turbo/libjpeg-turbo/releases/download/3.1.2/libjpeg-turbo-3.1.2.tar.gz
if ! built libjpeg install/lib/libjpeg.a; then
    d=$(get "$u" libjpeg)
    ( cd "$d" && mkdir -p out && cd out \
      && "$CMAKE" -G Ninja -DCMAKE_MAKE_PROGRAM="$NINJA" \
           -DCMAKE_BUILD_TYPE=Release \
           -DCMAKE_C_COMPILER="$CC_BIN" -DCMAKE_CXX_COMPILER="$CXX_BIN" \
           ${CCACHE:+-DCMAKE_C_COMPILER_LAUNCHER="$CCACHE" -DCMAKE_CXX_COMPILER_LAUNCHER="$CCACHE"} \
           -DCMAKE_AR="$AR" -DCMAKE_RANLIB="$RANLIB" \
           -DCMAKE_ASM_NASM_COMPILER="$NASM" \
           -DENABLE_SHARED=OFF -DENABLE_STATIC=ON -DREQUIRE_SIMD=ON \
           -DWITH_TURBOJPEG=OFF -DWITH_JAVA=OFF \
           -DCMAKE_INSTALL_PREFIX="$STAGE" -DCMAKE_INSTALL_LIBDIR=lib .. \
      && "$NINJA" -j2 && "$NINJA" install ) || exit 1
    finished libjpeg "$d"
fi

echo "==== lcms2 2.16 ===="
# Little-CMS, the ICC engine WebCore's JPEG and PNG decoders transform profiled images with
# (USE_LCMS). ImageBackingStore tags every decoded frame sRGB, so an image carrying its own profile
# shows in its own colours only if the decoder converts the pixels first, and this is what converts
# them. Built straight out of src/ like woff2: thirty translation units and no configure-time choice
# this build would make differently.
u=https://github.com/mm2/Little-CMS/releases/download/lcms2.16/lcms2-2.16.tar.gz
if ! built lcms2 install/lib/liblcms2.a; then
    d=$(get "$u" lcms2)
    ( cd "$d" \
      && $CC $CFLAGS -MD -Iinclude -Isrc -c src/*.c \
      && "$AR" rcs liblcms2.a *.o \
      && cp liblcms2.a "$STAGE/lib/" \
      && cp include/lcms2.h include/lcms2_plugin.h "$STAGE/include/" ) || exit 1
    finished lcms2 "$d"
fi

echo "==== libtiff 4.7.2 ===="
# TIFFImageDecoder (AquaWebKitSupport/source). TIFF is the macOS pasteboard's image currency --
# Pasteboard::write(PasteboardImage) writes public.tiff and Pasteboard::read hands image/tiff to the
# editor -- so copy-image and paste-image both need a TIFF decoder that is not ImageIO's.
# JPEG-in-TIFF is common enough (scanners, digital cameras) to link the libjpeg above; the other
# optional codecs and the command-line tools have no caller here.
u=https://download.osgeo.org/libtiff/tiff-4.7.2.tar.gz
if ! built libtiff install/lib/libtiff.a; then
    d=$(get "$u" libtiff)
    ( cd "$d" && mkdir -p out && cd out \
      && "$CMAKE" -G Ninja -DCMAKE_MAKE_PROGRAM="$NINJA" \
           -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF \
           -DCMAKE_C_COMPILER="$CC_BIN" -DCMAKE_CXX_COMPILER="$CXX_BIN" \
           ${CCACHE:+-DCMAKE_C_COMPILER_LAUNCHER="$CCACHE" -DCMAKE_CXX_COMPILER_LAUNCHER="$CCACHE"} \
           -DCMAKE_AR="$AR" -DCMAKE_RANLIB="$RANLIB" \
           -Dtiff-tools=OFF -Dtiff-tests=OFF -Dtiff-docs=OFF -Dtiff-contrib=OFF \
           -Dtiff-deprecated=OFF -Dtiff-cxx=OFF -Dzlib=ON -Djpeg=ON -Dold-jpeg=OFF \
           -Dwebp=OFF -Dzstd=OFF -Dlzma=OFF -Djbig=OFF -Dlerc=OFF -Dlibdeflate=OFF \
           -DJPEG_INCLUDE_DIR="$STAGE/include" -DJPEG_LIBRARY="$STAGE/lib/libjpeg.a" \
           -DCMAKE_INSTALL_PREFIX="$STAGE" -DCMAKE_INSTALL_LIBDIR=lib .. \
      && "$NINJA" -j2 && "$NINJA" install ) || exit 1
    finished libtiff "$d"
fi

# ============================ GStreamer media runtime ============================
# GLib + GStreamer (core, plugins-base/good/bad, gst-libav on FFmpeg) and their
# codec/transport libraries, all shared dylibs targeting 10.9. Meson drives most of
# these; the build tools it needs (meson itself, pkgconf, bison >= 2.4) build first
# since 10.9 ships none of them.

MESONENV="$SCRATCH/mesonenv"
TOOLS="$SCRATCH/tools"
MESON="$MESONENV/bin/meson"
# The venv carries the pin it was built from, so changing it builds a new one -- and reaches every
# meson package's recipe key, whose setup step is the pinned meson's.
MESON_PIN="meson==1.5.2 packaging"
if [ ! -x "$MESON" ] || [ "$(cat "$MESONENV/.pin" 2>/dev/null)" != "$MESON_PIN" ]; then
    rm -rf "$MESONENV"
    /usr/local/bin/python3 -m venv "$MESONENV"
    "$MESONENV/bin/pip" -q install $MESON_PIN
    printf '%s\n' "$MESON_PIN" > "$MESONENV/.pin"
fi
export PATH="$STAGE/bin:$TOOLS/bin:$MESONENV/bin:$PATH"
export PKG_CONFIG="$TOOLS/bin/pkg-config"
export PKG_CONFIG_PATH="$STAGE/lib/pkgconfig"

echo "==== pkgconf ===="
u=https://distfiles.ariadne.space/pkgconf/pkgconf-2.3.0.tar.xz
if ! built pkgconf tools/bin/pkgconf; then
    d=$(get "$u" pkgconf)
    ( cd "$d" && ./configure -q --prefix="$TOOLS" \
      && make -s -j2 && make -s install && ln -sf pkgconf "$TOOLS/bin/pkg-config" ) || exit 1
    finished pkgconf "$d"
fi

echo "==== bison ===="
u=https://ftp.gnu.org/gnu/bison/bison-3.8.2.tar.xz
if ! built bison tools/bin/bison; then
    d=$(get "$u" bison)
    ( cd "$d" && CC="$CC_VANILLA" ./configure -q --prefix="$TOOLS" > /dev/null \
      && make -s -j2 && make -s install ) || exit 1
    finished bison "$d"
fi

echo "==== 10.9 gap archive ===="
# The media dylibs below compile against the modern SDK, so every libc/LaunchServices
# symbol that postdates 10.9 is a weak import that binds NULL on 10.9 and crashes on
# first call. This archive supplies real definitions from the project's own
# polyfill sources (the same objects libpolyfill uses for WebKit),
# compiled against the REAL 10.9 SDK (-isysroot /): its headers emit the inode-ABI
# symbol spellings 64-bit callers reference (_fstatat$INODE64, _fdopendir$INODE64, ...).
#
# -Wl,-force_load makes every member a regular object in every link, and object-file
# definitions always beat dylib (SDK .tbd) exports in ld64 resolution -- so the gap
# functions link DEFINED, order-independent of -framework/-l flags. -fvisibility=hidden
# keeps the definitions out of each dylib's export table (private copies, no shadowing
# of anything the loader resolves).
#
# Sources, named one by one rather than globbed: each is force-loaded into every deployed
# media binary, so adding one is a decision about ~200 dylibs and wants to be visible here.
# Most symbols below are a pure gap on 10.9; a few are deliberate OVERRIDES of a function 10.9 has.
#
# From polyfill/polyfills/shared (plain C, so the builds with no polyfill registry compile the same
# source WebKit does; the tree carries more than this needs, hence the list):
#   time            clock_gettime/clock_gettime_nsec_np/timespec_get, mach_*_time
#   atcalls         openat + the *at() family (via per-thread chdir emulation)
#   utimensat       utimensat/futimens
#   fdopendir       fdopendir$INODE64 and friends
#   statxx          fstatat/fstatat$INODE64/fstatat64
#   clonefile       clonefile/clonefileat/fclonefileat native unsupported-filesystem contracts
#   pthread_qos     pthread QoS APIs native unsupported-platform contracts
#   pthread_stack   deliberate OVERRIDE: report the actual main-thread RLIMIT_STACK size
#   getentropy      getentropy
#   pthread_chdir   __mpls_best_fchdir closure for atcalls (private helpers)
#   os_unfair_lock  os_unfair_lock_lock/trylock/unlock/assert_owner/assert_not_owner (10.12+),
#                   os_unfair_lock_lock_with_flags/_with_options (10.15+)
#   os_log          os_log_create, os_log_type_enabled and the os_log() emit points (10.12+), which
#                   Apple's ICU and libxml2 call
#   os_feature      _os_feature_enabled_impl (10.13+), which Apple's ICU calls
#   dyld_version    dyld_program_sdk_at_least/dyld_program_minos_at_least/dyld_sdk_at_least
#                   (10.10+), which Apple's libxml2 and libxslt call
#   fd_set          __darwin_check_fd_set_overflow (11.0+), which FD_SET calls at Apple libxml2's
#                   14.0 target
#   mkostemp            mkostemp/mkostemps
#   os_version          _availability_version_check (@available lowering; lld requires a
#                       definition for compiler-rt's weak-import reference)
#   aligned_alloc       C11 aligned_alloc (10.15+)
#   ccrandom            CCRandomGenerateBytes (10.10+)
#   cv_colorimetry      the CoreVideo wide-gamut/HDR tags applemedia references (10.11/10.13+)
#   launchservices      the two LaunchServices lookups GLib's gosxappinfo calls (10.10+)
#   videotoolbox        VTIsHardwareDecodeSupported, which applemedia's vtdec calls
#                       unguarded from its caps query (10.13+)
#   pthread_jit         pthread_jit_write_protect_np/_supported_np (11.0+), weak-imported
#                       from the modern SDK's pthread.h
#   mach_timebase_info  a deliberate OVERRIDE of a function 10.9 has: its libsystem_kernel entry
#                       is the bare trap, and GLib's g_get_monotonic_time (every GStreamer clock
#                       read) calls it before each mach_absolute_time; this reads the trap once and
#                       answers from a cache
#   audiounit_max_frames  a deliberate OVERRIDE of AudioUnitInitialize: 10.9's AUHAL keeps an output
#                       unit's kAudioUnitProperty_MaximumFramesPerSlice at the DEVICE's current
#                       buffer frame size, restating it on every initialized unit driving that
#                       device each time anything in the process changes that size, and delivering
#                       the restatement after the HAL is already rendering the new size -- so each
#                       change leaves a window in which a render exceeds the declaration and fails
#                       with kAudioUnitErr_TooManyFramesToProcess, which on 10.9 also enters the
#                       CAMutex deadlock in AUHAL's error path. This declares the top of every
#                       output device's supported range instead, and holds it there from two
#                       listeners on the unit: the unit moving to another device, and AUHAL
#                       restating the property; AudioUnitUninitialize and
#                       AudioComponentInstanceDispose come with it as the units it tracks
#   vtcompression_cadence  a deliberate OVERRIDE of VTCompressionSessionCreate and
#                       VTCompressionSessionEncodeFrame: 10.9's software H.264 encoder derives a
#                       duration-less frame's rate from its absolute presentation time; frames after
#                       a session's first carry the session's average duration, and the output
#                       samples are handed back without it (vtenc submits duration-less frames); a
#                       specification requiring RequiredLowLatency gets 10.9's EncoderUsage 1; a
#                       source buffer missing a colour attachment the session declares is encoded
#                       carrying the session's value (10.9 answers -12917 for it; vtenc tags none)
#   vtdecompression_colour  a deliberate OVERRIDE of VTDecompressionSessionCreate,
#                       VTDecompressionSessionCanAcceptFormatDescription and
#                       VTDecompressionSessionDecodeFrame: 10.9's H.264 decoder accepts an avcC
#                       SPS colour description only within primaries 0-8, transfer 0-12 and matrix
#                       0-8; sessions decode as a copy naming the other fields unspecified
#   wk_symbols          loaded-image symbol lookup the overrides above resolve 10.9's entry points with
#
SHARED="$REPO/AquaWebKitSupport/polyfill/polyfills/shared"
GAPDIR="$SCRATCH/gap"
# The archive persists between runs; the objects do not, so a source dropped from GAP_SHARED leaves
# nothing for `ar` to pick up.
GAPOBJ="$GAPDIR/obj"
mkdir -p "$GAPDIR"; rm -rf "$GAPOBJ"; mkdir -p "$GAPOBJ"
GAP_SHARED="time atcalls utimensat fdopendir statxx clonefile pthread_qos pthread_stack getentropy pthread_chdir os_unfair_lock os_log os_feature dyld_version fd_set mkostemp os_version aligned_alloc ccrandom cv_colorimetry launchservices videotoolbox pthread_jit mach_timebase_info audiounit_max_frames vtcompression_cadence vtdecompression_colour wk_symbols"
GAPCFLAGS="--no-default-config -isysroot / -mmacosx-version-min=10.9 -fPIC -fvisibility=hidden -O2 -I$SHARED/include"
( for s in $GAP_SHARED; do
    "$TC/bin/clang" $GAPCFLAGS -MD -MF "$GAPOBJ/$s.d" -c "$SHARED/$s.c" -o "$GAPOBJ/$s.o" || exit 1
  done ) || exit 1
GAP_A="$GAPDIR/libmavericks_gap.a"
# llvm-ar is deterministic, so unchanged sources produce the same archive byte for byte. Writing the
# file only when its bytes change makes its mtime the moment the media runtime last had to relink.
rm -f "$GAPOBJ/next.a"
( "$AR" rcs "$GAPOBJ/next.a" "$GAPOBJ"/*.o ) || exit 1
GAP_CHANGED=""
if cmp -s "$GAPOBJ/next.a" "$GAP_A"; then
    echo "  gap archive unchanged since the last run"
else
    mv "$GAPOBJ/next.a" "$GAP_A" || exit 1
    GAP_CHANGED=1
fi

# What went into the archive, for scripts/check-gap-archive-current.sh, which holds every binary
# below to this content. The -MD dependencies name the shim headers that reached the objects; those
# are gap content on the same terms as the .c files. Publication waits for the collect step at the
# end of this script, so the manifest lands with the binaries it describes.
GAP_MANIFEST="$GAPDIR/gap-sources.sha256"
( cd "$SHARED" && sed 's/\\$//' "$GAPOBJ"/*.d | tr '[:space:]' '\n' \
    | sed -n "s|^$SHARED/||p" | sort -u | xargs /usr/bin/shasum -a 256 ) > "$GAP_MANIFEST" || exit 1
GAP_SYMBOLS="$GAPDIR/gap-symbols.txt"
"$NMBIN" -g "$GAP_A" | awk '$2 ~ /^[TDSB]$/ { sub(/^_/, "", $3); print $3 }' | sort -u > "$GAP_SYMBOLS"
# The archive's own diagnostics, long enough to belong to nothing else and held in __cstring, which
# a build that strips its local symbols keeps. They identify the archive inside FFmpeg's stripped
# dylibs, where the symbol table answers nothing.
GAP_LITERALS="$GAPDIR/gap-literals.txt"
"$CCTOOLS/strings" -a "$GAP_A" | { grep '^\[wk_polyfill\] .\{40,\}' || true; } | sort -u > "$GAP_LITERALS"
# The rest of the compile's inputs: the objects depend on these as much as on the sources.
GAP_BUILDINFO="$GAPDIR/gap-buildinfo.txt"
{ printf 'cflags\t%s\n' "${GAPCFLAGS//$SHARED/\$SHARED}"
  printf 'clang\t%s\n' "$("$TC/bin/clang" --version | head -1)"; } > "$GAP_BUILDINFO"
# The deployed images the force_load never reaches, relative to deps/build: the layout-test httpd.
GAP_UNLINKED="$GAPDIR/gap-unlinked.txt"
: > "$GAP_UNLINKED"


# Every media build below (meson via env, autotools via env, FFmpeg/OpenSSL via their
# own flag plumbing) links the gap archive.
#
# CoreFoundation rides along because force-loading pulls in every member whether the link needs it or
# not, and cv_colorimetry/launchservices/os_version are written against CF types. A configure step
# that links a bare C program -- CMake's "check for working C compiler" -- has no other reason to
# name a framework, so without this the gap archive's CF references are simply undefined and the
# compiler is reported broken.
export LDFLAGS="$LDFLAGS -Wl,-force_load,$GAP_A -framework CoreFoundation"

# carriers: NUL-separated candidate paths on stdin, one carrier path per line on stdout. A carrier is
# a Mach-O image the force_load reached, named by the archive's own diagnostics, which every
# generation of it holds.
carriers() {
  local err="$RUN/carriers.err"; : > "$err"
  { xargs -0 /usr/bin/grep -l -a -F '[wk_polyfill] ' 2>> "$err" || true; } \
    | tr '\n' '\0' \
    | { xargs -0 /usr/bin/file 2>> "$err" || true; } \
    | sed -n 's/: *Mach-O.*//p'
  [ -s "$err" ] || return 0
  echo "  FATAL: the gap-carrier scan could not read part of the tree:" >&2
  cat "$err" >&2
  return 1
}

# force_load resolves at link time and nothing below tracks what it loaded: meson and make see the
# same command line and the same archive path whatever its content. So when the content changes,
# every image built from the old one goes and each build system links it again -- the statement
# build.sh makes for libpolyfill.a and the four frameworks. The libtool archives go with them, being
# what a libtool package's make rules build and compare timestamps against. Only the build dirs are
# scanned: the archive itself lives in $GAPDIR, the install prefix holds copies the builds below
# replace, and the tools were linked before the force_load above joined LDFLAGS. The drop stands
# until the run reaches the collect step, so the next run continues one that stopped partway.
GAP_RELINK="$SCRATCH/.relink-pending"
if [ -n "$GAP_CHANGED" ] || [ -f "$GAP_RELINK" ]; then
    : > "$GAP_RELINK"
    find "$SCRATCH" \( -path "$STAGE" -o -path "$TOOLS" -o -path "$MESONENV" -o -path "$GAPDIR" \
        -o -path "$RUN" -o -path "$BORINGSSL_TREE" \) -prune -o -type f -print0 > "$RUN/candidates"
    carriers < "$RUN/candidates" > "$RUN/drop" || exit 1
    { tr '\0' '\n' < "$RUN/candidates" | grep '\.la$' || true; } >> "$RUN/drop"
    echo "  relinking the media runtime: dropping $(wc -l < "$RUN/drop" | tr -d ' ') images built from the archive"
    tr '\n' '\0' < "$RUN/drop" | xargs -0 rm -f
fi

echo "==== LLVM runtimes 22.1.1 (libc++, libc++abi) ===="
# The C++ runtime WebKit and every C++ image below run against, from the release the in-tree clang is,
# in the toolchain copy's shape: built against the 10.9 headers, libc++ depending on libc++abi without
# re-exporting it, both @rpath. The libc functions 10.9 lacks that libc++ calls come from the gap
# archive, force-loaded and private to each image; compiler-rt supplies __muloti4 hidden. libunwind
# builds for libc++abi's configuration only: deployment binds the unwinder references to 10.9's.
LLVM_TARBALL="$SRC/llvm-project-22.1.1.src.tar.xz"
[ -f "$LLVM_TARBALL" ] || fetch https://github.com/llvm/llvm-project/releases/download/llvmorg-22.1.1/llvm-project-22.1.1.src.tar.xz "$LLVM_TARBALL" || exit 1
echo "9c6f37f6f5f68d38f435d25f770fc48c62d92b2412205767a16dac2c942f0c95  $LLVM_TARBALL" | /usr/bin/shasum -a 256 -c - > /dev/null \
    || { echo "FATAL: $LLVM_TARBALL does not match the pinned llvmorg-22.1.1 digest" >&2; exit 1; }
d="$SCRATCH/build-llvm-runtimes"
key=$(recipe_key "$LINENO") || exit 1
if [ ! -f "$d/.prepared" ] || [ "$(cat "$d/.recipe" 2>/dev/null)" != "$key" ]; then
    rm -rf "${d:?}"; mkdir -p "$d"
    tar xJf "$LLVM_TARBALL" -C "$d" --strip-components=1 \
        llvm-project-22.1.1.src/{runtimes,libcxx,libcxxabi,libunwind,libc,cmake,llvm/cmake,llvm/utils/llvm-lit,llvm/utils/lit} || exit 1
    printf '%s\n' "$key" > "$d/.recipe"
fi
if prepare "$d"; then
    ( cd "$d" && unset SDKROOT CFLAGS CXXFLAGS CPPFLAGS LDFLAGS && "$CMAKE" -S runtimes -B out -G Ninja \
        -DCMAKE_MAKE_PROGRAM="$NINJA" -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_C_COMPILER="$CC_BIN" -DCMAKE_CXX_COMPILER="$CXX_BIN" \
        ${CCACHE:+-DCMAKE_C_COMPILER_LAUNCHER="$CCACHE" -DCMAKE_CXX_COMPILER_LAUNCHER="$CCACHE"} \
        -DCMAKE_OSX_SYSROOT=/ -DCMAKE_OSX_DEPLOYMENT_TARGET=10.9 -DCMAKE_OSX_ARCHITECTURES=x86_64 \
        "-DCMAKE_C_FLAGS=--no-default-config -isysroot / -I$SHARED/include" \
        "-DCMAKE_CXX_FLAGS=--no-default-config -isysroot / -I$SHARED/include" \
        "-DCMAKE_SHARED_LINKER_FLAGS=--no-default-config -isysroot / -Wl,-force_load,$GAP_A -framework CoreFoundation" \
        "-DCMAKE_EXE_LINKER_FLAGS=--no-default-config -isysroot /" -DCMAKE_INSTALL_NAME_DIR=@rpath \
        "-DLLVM_ENABLE_RUNTIMES=libcxx;libcxxabi;libunwind" -DLLVM_INCLUDE_TESTS=OFF \
        -DLIBCXX_INCLUDE_TESTS=OFF -DLIBCXXABI_INCLUDE_TESTS=OFF -DLIBUNWIND_INCLUDE_TESTS=OFF \
        -DLIBCXX_INCLUDE_BENCHMARKS=OFF -DLIBCXX_ENABLE_STATIC=OFF -DLIBCXXABI_ENABLE_STATIC=OFF \
        -DLIBCXXABI_USE_LLVM_UNWINDER=ON -DLIBCXX_USE_COMPILER_RT=ON -DLIBCXXABI_USE_COMPILER_RT=ON ) || exit 1
    prepared "$d"
fi
( "$NINJA" -C "$d/out" -j2 cxx cxxabi ) || exit 1
# Every C++ link below resolves its runtime against this pair, the one the collect step deploys:
# clang++-deps carries clang++.cfg's link set with this directory in place of the toolchain's, and
# the links that name their runtime themselves name this directory. recipe_key holds it, so a package
# linked below is configured against it.
CXX_RUNTIME="$d/out/lib"
printf '%s\n' "-L$CXX_RUNTIME" "-Wl,-rpath,$CXX_RUNTIME" -lunwind -lc++abi -lobjc \
    '-framework CoreFoundation' '-framework Security' '-framework CoreServices' | write_stable "$VBIN/clang++-deps.cfg" || exit 1
printf '#!/bin/sh\nexec "%s/bin/clang++" --no-default-config --config="%s" "$@"\n' "$TC" "$VBIN/clang++-deps.cfg" \
    | write_stable "$VBIN/clang++-deps" || exit 1
chmod +x "$VBIN/clang++-deps"
CXX_BIN="$VBIN/clang++-deps"
export CXX="${CCACHE:+$CCACHE }$CXX_BIN"
export OBJCXX="$CXX"

echo "==== BoringSSL (ThirdParty/libwebrtc's copy) ===="
# curl and WebCore exchange SSL_CTX/SSL objects and must bind the same shared ssl/crypto.
# HLS uses this same libcrypto through the OpenSSL-compatible EVP API. The vendored
# CMake project builds conventional libssl/libcrypto with its pregenerated assembly.
# The vanilla compiler has no automatic C++ runtime link set, so both runtime libraries
# are explicit, from the runtimes build whose pair the collect step deploys.
d="$SCRATCH/build-boringssl"
key=$(recipe_key "$LINENO") || exit 1
if [ "$(cat "$d/.recipe" 2>/dev/null)" != "$key" ]; then rm -rf "$d" "$BORINGSSL_TREE"; fi
mkdir -p "$d"
printf '%s\n' "$key" > "$d/.recipe"
if [ ! -d "$BORINGSSL_TREE" ]; then
    rm -rf "$BORINGSSL_TREE.partial"
    cp -Rp "$BORINGSSL_SRC" "$BORINGSSL_TREE.partial" || exit 1
    ( cd "$BORINGSSL_TREE.partial" \
        && patch -p1 --dry-run < "$HERE/patches/boringssl-browser-clienthello.patch" \
        && patch -p1 < "$HERE/patches/boringssl-browser-clienthello.patch" ) || exit 1
    mv "$BORINGSSL_TREE.partial" "$BORINGSSL_TREE" || exit 1
fi
if prepare "$d"; then
    ( cd "$d" && "$CMAKE" -S "$BORINGSSL_TREE" -B out -G Ninja -DCMAKE_MAKE_PROGRAM="$NINJA" \
        -DBUILD_SHARED_LIBS=ON -DBUILD_TESTING=OFF \
        "-DCMAKE_C_FLAGS_RELEASE=-O2 -DNDEBUG -g0" "-DCMAKE_CXX_FLAGS_RELEASE=-O2 -DNDEBUG -g0" \
        "-DCMAKE_ASM_FLAGS_RELEASE=-O2 -DNDEBUG -g0" \
        -DCMAKE_BUILD_TYPE=Release -DCMAKE_C_COMPILER="$CC_BIN" -DCMAKE_CXX_COMPILER="$TC/bin/clang++" \
        -DCMAKE_C_COMPILER_ARG1=--no-default-config -DCMAKE_CXX_COMPILER_ARG1=--no-default-config \
        -DCMAKE_ASM_COMPILER="$CC_BIN" -DCMAKE_ASM_COMPILER_ARG1=--no-default-config \
        ${CCACHE:+-DCMAKE_C_COMPILER_LAUNCHER="$CCACHE" -DCMAKE_CXX_COMPILER_LAUNCHER="$CCACHE"} \
        -DCMAKE_AR="$AR" -DCMAKE_RANLIB="$RANLIB" \
        -DCMAKE_OSX_SYSROOT="$SDK" -DCMAKE_OSX_DEPLOYMENT_TARGET=10.9 -DCMAKE_OSX_ARCHITECTURES=x86_64 \
        -DCMAKE_INSTALL_NAME_DIR=@rpath -DCMAKE_BUILD_WITH_INSTALL_NAME_DIR=ON \
        -DCMAKE_BUILD_RPATH="$STAGE/lib;$CXX_RUNTIME" \
        -DCMAKE_SHARED_LINKER_FLAGS="$LDFLAGS -L$CXX_RUNTIME -lc++ -lc++abi -Wl,-headerpad_max_install_names" \
        -DCMAKE_EXE_LINKER_FLAGS="$LDFLAGS -L$CXX_RUNTIME -lc++ -lc++abi" ) || exit 1
    prepared "$d"
fi
( cd "$d" && "$NINJA" -C out -j2 ssl crypto \
  && cp -p out/libssl.dylib out/libcrypto.dylib "$STAGE/lib/" \
  && rm -rf "$STAGE/include/openssl" \
  && cp -Rp "$BORINGSSL_TREE/include/openssl" "$STAGE/include/" ) || exit 1
# Meson's dependency('openssl') selects BoringSSL's 1.1.1-compatible API level;
# Version is an API compatibility value, while Name identifies the implementation.
mkdir -p "$STAGE/lib/pkgconfig"
cat > "$STAGE/lib/pkgconfig/openssl.pc" <<EOF
prefix=$STAGE
libdir=\${prefix}/lib
includedir=\${prefix}/include

Name: BoringSSL
Description: In-tree BoringSSL, OpenSSL 1.1.1-compatible API (BoringSSL API $(sed -n 's/^#define BORINGSSL_API_VERSION //p' "$BORINGSSL_TREE/include/openssl/base.h"))
Version: 1.1.1
Libs: -L\${libdir} -lssl -lcrypto
Cflags: -I\${includedir}
EOF

echo "==== nghttp2 1.70.0 ===="
# HTTP/2 framing for libcurl. The library-only build needs none of nghttp2's servers,
# command-line clients, TLS backends or documentation generators.
d=$(get https://github.com/nghttp2/nghttp2/releases/download/v1.70.0/nghttp2-1.70.0.tar.gz nghttp2) || exit 1
if prepare "$d"; then
    ( cd "$d" && "$CMAKE" -S . -B out -G Ninja -DCMAKE_MAKE_PROGRAM="$NINJA" \
        -DCMAKE_BUILD_TYPE=Release -DENABLE_LIB_ONLY=ON -DBUILD_SHARED_LIBS=ON \
        "-DCMAKE_C_FLAGS_RELEASE=-O2 -DNDEBUG -g0" "-DCMAKE_CXX_FLAGS_RELEASE=-O2 -DNDEBUG -g0" \
        -DBUILD_STATIC_LIBS=OFF -DBUILD_TESTING=OFF -DENABLE_DOC=OFF \
        -DCMAKE_C_COMPILER="$CC_BIN" -DCMAKE_CXX_COMPILER="$CXX_BIN" \
        -DCMAKE_C_COMPILER_ARG1=--no-default-config -DCMAKE_CXX_COMPILER_ARG1=--no-default-config \
        ${CCACHE:+-DCMAKE_C_COMPILER_LAUNCHER="$CCACHE" -DCMAKE_CXX_COMPILER_LAUNCHER="$CCACHE"} \
        -DCMAKE_AR="$AR" -DCMAKE_RANLIB="$RANLIB" \
        -DCMAKE_OSX_SYSROOT="$SDK" -DCMAKE_OSX_DEPLOYMENT_TARGET=10.9 -DCMAKE_OSX_ARCHITECTURES=x86_64 \
        -DCMAKE_INSTALL_PREFIX="$STAGE" -DCMAKE_INSTALL_NAME_DIR=@rpath \
        -DCMAKE_SHARED_LINKER_FLAGS="$LDFLAGS" -DCMAKE_EXE_LINKER_FLAGS="$LDFLAGS" ) || exit 1
    prepared "$d"
fi
( cd "$d" && "$NINJA" -C out -j2 && "$NINJA" -C out install ) || exit 1

echo "==== ICU dylib (libicucore.78.dylib) ===="
# One image carries WebKit's ICU, as libicucore does for Apple's port: the three archives above,
# force-loaded into one dylib that JavaScriptCore, WebCore, libwebrtc, libpsl and the polyfill layer all
# link, with os_log and os_feature_enabled from the gap archive. The install name's leaf is distinct
# from the system's libicucore.A.dylib, which 10.9's own frameworks load into the same process.
ICU_DYLIB="$STAGE/lib/libicucore.78.dylib"
"$CXX_BIN" -dynamiclib $LDFLAGS -install_name @rpath/libicucore.78.dylib \
    -compatibility_version 1.0.0 -current_version 78.1.0 \
    -Wl,-force_load,"$STAGE/lib/libicuuc.a" -Wl,-force_load,"$STAGE/lib/libicui18n.a" \
    -Wl,-force_load,"$STAGE/lib/libicudata.a" -o "$ICU_DYLIB.next" || exit 1
link_record "$ICU_DYLIB" "$STAGE/lib/libicuuc.a" "$STAGE/lib/libicui18n.a" "$STAGE/lib/libicudata.a" || exit 1
if cmp -s "$ICU_DYLIB.next" "$ICU_DYLIB"; then rm -f "$ICU_DYLIB.next"; else mv -f "$ICU_DYLIB.next" "$ICU_DYLIB" || exit 1; fi

echo "==== libpsl 0.21.5 ===="
# curl's cookie store rejects public-suffix domains using the bundled PSL. ICU supplies
# Unicode/IDNA conversion; NLS is unused. U_DISABLE_RENAMING matches the unversioned exports of
# this tree's ICU build.
d=$(get https://github.com/rockdaboot/libpsl/releases/download/0.21.5/libpsl-0.21.5.tar.gz libpsl) || exit 1
if prepare "$d"; then
    ( cd "$d" && CC="$CC_VANILLA" CXX="$CXX_VANILLA" \
        LIBICU_CFLAGS="-I$STAGE/include -DU_DISABLE_RENAMING=1" LIBICU_LIBS="-L$STAGE/lib -licucore.78" \
        LDFLAGS="$LDFLAGS -L$CXX_RUNTIME -Wl,-rpath,$CXX_RUNTIME -Wl,-rpath,$STAGE/lib" \
        LIBS="-lc++ -lc++abi" ./configure --prefix="$STAGE" --disable-static --enable-shared \
        --enable-runtime=libicu --enable-builtin --disable-nls --disable-gtk-doc --disable-man ) || exit 1
    prepared "$d"
fi
( cd "$d" && make -j2 && make install ) || exit 1

echo "==== zlib 1.4 ===="
# The zlib every zlib caller in the media runtime and in WebKit links, in place of 10.9's zlib 1.2.5:
# curl's gzip and deflate content decoding, GIO, libxml2, FFmpeg's demuxers, the GStreamer tag, ISO
# and Matroska libraries, DecompressionStream, and the PNG, TIFF and WOFF decoders.
d=$(get https://github.com/madler/zlib/releases/download/v1.4/zlib-1.4.tar.gz zlib) || exit 1
if prepare "$d"; then
    ( cd "$d" && "$CMAKE" -S . -B out -G Ninja -DCMAKE_MAKE_PROGRAM="$NINJA" \
        -DCMAKE_BUILD_TYPE=Release -DZLIB_BUILD_SHARED=ON -DZLIB_BUILD_STATIC=OFF \
        -DZLIB_BUILD_TESTING=OFF \
        "-DCMAKE_C_FLAGS_RELEASE=-O2 -DNDEBUG -g0" \
        -DCMAKE_C_COMPILER="$CC_BIN" -DCMAKE_C_COMPILER_ARG1=--no-default-config \
        ${CCACHE:+-DCMAKE_C_COMPILER_LAUNCHER="$CCACHE"} \
        -DCMAKE_AR="$AR" -DCMAKE_RANLIB="$RANLIB" \
        -DCMAKE_OSX_SYSROOT="$SDK" -DCMAKE_OSX_DEPLOYMENT_TARGET=10.9 -DCMAKE_OSX_ARCHITECTURES=x86_64 \
        -DCMAKE_INSTALL_PREFIX="$STAGE" -DCMAKE_INSTALL_LIBDIR=lib -DCMAKE_INSTALL_NAME_DIR=@rpath \
        -DCMAKE_SHARED_LINKER_FLAGS="$LDFLAGS" -DCMAKE_EXE_LINKER_FLAGS="$LDFLAGS" ) || exit 1
    prepared "$d"
fi
( cd "$d" && "$NINJA" -C out -j2 && "$NINJA" -C out install ) || exit 1

echo "==== bzip2 1.0.8 ===="
# matroskademux decompresses bzlib-compressed Matroska tracks through it, in place of 10.9's bzip2 1.0.6.
# The release's makefiles build a shared library only for Linux, so the library's seven sources link here.
d=$(get https://sourceware.org/pub/bzip2/bzip2-1.0.8.tar.gz bzip2) || exit 1
if prepare "$d"; then
    prepared "$d"
fi
mkdir -p "$d/out" || exit 1
for s in blocksort huffman crctable randtable compress decompress bzlib; do
    $CC --no-default-config -O2 -mmacosx-version-min=10.9 -D_FILE_OFFSET_BITS=64 -MD -c "$d/$s.c" -o "$d/out/$s.o" || exit 1
done
BZIP2_DYLIB="$STAGE/lib/libbz2.1.0.dylib"
"$CC_BIN" --no-default-config -dynamiclib $LDFLAGS -install_name @rpath/libbz2.1.0.dylib \
    -compatibility_version 1.0.0 -current_version 1.0.8 "$d"/out/*.o -o "$BZIP2_DYLIB.next" || exit 1
link_record "$BZIP2_DYLIB" "$d"/out/*.o || exit 1
if cmp -s "$BZIP2_DYLIB.next" "$BZIP2_DYLIB"; then rm -f "$BZIP2_DYLIB.next"; else mv -f "$BZIP2_DYLIB.next" "$BZIP2_DYLIB" || exit 1; fi
ln -sf libbz2.1.0.dylib "$STAGE/lib/libbz2.dylib" || exit 1
cp -p "$d/bzlib.h" "$STAGE/include/" || exit 1

echo "==== zstd 1.5.7 ===="
# Zstandard is one of the content encodings a modern browser accepts; curl advertises it and the
# Cocoa curl transfer decodes it.
# The library-only build needs neither the command-line tools nor its worker threads,
# which serve compression this build never performs.
d=$(get https://github.com/facebook/zstd/releases/download/v1.5.7/zstd-1.5.7.tar.gz zstd) || exit 1
if prepare "$d"; then
    ( cd "$d" && "$CMAKE" -S build/cmake -B out -G Ninja -DCMAKE_MAKE_PROGRAM="$NINJA" \
        -DCMAKE_BUILD_TYPE=Release -DZSTD_BUILD_SHARED=ON -DZSTD_BUILD_STATIC=OFF \
        -DZSTD_BUILD_PROGRAMS=OFF -DZSTD_BUILD_TESTS=OFF -DZSTD_BUILD_CONTRIB=OFF \
        -DZSTD_LEGACY_SUPPORT=OFF -DZSTD_MULTITHREAD_SUPPORT=OFF \
        "-DCMAKE_C_FLAGS_RELEASE=-O2 -DNDEBUG -g0" \
        -DCMAKE_C_COMPILER="$CC_BIN" -DCMAKE_C_COMPILER_ARG1=--no-default-config \
        ${CCACHE:+-DCMAKE_C_COMPILER_LAUNCHER="$CCACHE"} \
        -DCMAKE_AR="$AR" -DCMAKE_RANLIB="$RANLIB" \
        -DCMAKE_OSX_SYSROOT="$SDK" -DCMAKE_OSX_DEPLOYMENT_TARGET=10.9 -DCMAKE_OSX_ARCHITECTURES=x86_64 \
        -DCMAKE_INSTALL_PREFIX="$STAGE" -DCMAKE_INSTALL_NAME_DIR=@rpath \
        -DCMAKE_SHARED_LINKER_FLAGS="$LDFLAGS" -DCMAKE_EXE_LINKER_FLAGS="$LDFLAGS" ) || exit 1
    prepared "$d"
fi
( cd "$d" && "$NINJA" -C out -j2 && "$NINJA" -C out install ) || exit 1

echo "==== libcurl 8.22.0 ===="
# BoringSSL supplies both the conventional headers and shared -lssl/-lcrypto in STAGE.
# No built-in CA file/path: callers supply CAINFO or the native-trust SSL_CTX callback.
# The CLI accepts --cacert for verification on this host. Optional backends are explicit
# so a rerun cannot select another TLS, compression or transport library from $STAGE.
# The CLI stages outside bin/ so the dependency fetcher keeps using the host curl.
# Apple GSS.framework supplies Negotiate; NTLM is explicit because curl defaults it off.
# The in-tree Brotli and Zstandard decoders decode br and zstd responses; with zlib they
# are the four encodings Accept-Encoding advertises.
# libpsl protects curl's cookie store against cookies scoped to public suffixes.
# The HTTP/2 request a server sees -- the settings of the connection preface, in their
# order, the connection window that follows, and one header per cookie pair -- carries the
# values a browser sends. The ClientHello it travels on is WebCore's, shaped through the
# SSL_CTX callback.
# Each network partition keeps its TLS sessions in a curl share sized for the peers one partition's pages
# reach: up to about 160 for a news front page with its ad exchanges. WebCore's CocoaCurlConnectionPool
# retains four such caches, 1024 peers in all, the size of Chromium's client session cache.
d=$(get https://curl.se/download/curl-8.22.0.tar.gz curl) || exit 1
if prepare "$d"; then
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/curl-reusable-preconnect.patch" \
        && patch -p1 < "$HERE/patches/curl-reusable-preconnect.patch" ) || exit 1
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/curl-boringssl-async-credentials.patch" \
        && patch -p1 < "$HERE/patches/curl-boringssl-async-credentials.patch" ) || exit 1
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/curl-gss-explicit-credentials.patch" \
        && patch -p1 < "$HERE/patches/curl-gss-explicit-credentials.patch" ) || exit 1
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/curl-http2-completed-stream.patch" \
        && patch -p1 < "$HERE/patches/curl-http2-completed-stream.patch" ) || exit 1
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/curl-http1-framing.patch" \
        && patch -p1 < "$HERE/patches/curl-http1-framing.patch" ) || exit 1
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/curl-bare-cr-ends-field-line.patch" \
        && patch -p1 < "$HERE/patches/curl-bare-cr-ends-field-line.patch" ) || exit 1
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/curl-digest-request-target.patch" \
        && patch -p1 < "$HERE/patches/curl-digest-request-target.patch" ) || exit 1
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/curl-browser-http2.patch" \
        && patch -p1 < "$HERE/patches/curl-browser-http2.patch" ) || exit 1
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/curl-pipewait-connection-ready.patch" \
        && patch -p1 < "$HERE/patches/curl-pipewait-connection-ready.patch" ) || exit 1
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/curl-idle-connection-input.patch" \
        && patch -p1 < "$HERE/patches/curl-idle-connection-input.patch" ) || exit 1
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/curl-idle-connection-expiry.patch" \
        && patch -p1 < "$HERE/patches/curl-idle-connection-expiry.patch" ) || exit 1
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/curl-primary-canonical-name.patch" \
        && patch -p1 < "$HERE/patches/curl-primary-canonical-name.patch" ) || exit 1
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/curl-share-session-cache-size.patch" \
        && patch -p1 < "$HERE/patches/curl-share-session-cache-size.patch" ) || exit 1
    ( cd "$d" && CC="$CC_VANILLA" CXX="$CXX_VANILLA" PKG_CONFIG=/usr/bin/false \
        CPPFLAGS="-I$STAGE/include -DCURL_TLS_SESSION_SIZE=256" \
        LDFLAGS="-L$STAGE/lib $LDFLAGS -L$CXX_RUNTIME -Wl,-rpath,$STAGE/lib -Wl,-rpath,$CXX_RUNTIME -Wl,-headerpad_max_install_names -F$SDK/System/Library/PrivateFrameworks" \
        LIBS="-lc++ -lc++abi -framework Heimdal" ./configure --prefix="$STAGE" --bindir="$STAGE/libexec" \
        --enable-shared --disable-static \
        --with-openssl="$STAGE" --with-nghttp2="$STAGE" --with-zlib="$STAGE" \
        --with-libpsl="$STAGE" --without-libssh2 --without-libssh --without-librtmp \
        --without-libidn2 --without-apple-idn --with-brotli="$STAGE" --with-zstd="$STAGE" \
        --without-ngtcp2 --without-nghttp3 --without-quiche --enable-gssapi-apple --enable-ntlm \
        --without-ca-bundle --without-ca-path --disable-ldap --disable-ldaps \
        --enable-threaded-resolver --disable-manual ) || exit 1
    prepared "$d"
fi
( cd "$d" && make -s -j2 && make -s install ) || exit 1

echo "==== GLib $GLIB_VER ===="
# GLib's bundled subprojects come from meson wraps. The wrap-file sources pre-cache into
# subprojects/packagecache, where meson checks them against the wraps' hashes; gvdb, the one
# wrap-git, ships inside the release tarball at the revision its wrap names.
d=$(get https://download.gnome.org/sources/glib/${GLIB_VER%.*}/glib-$GLIB_VER.tar.xz glib) || exit 1
if prepare "$d"; then
    # GLib's meson refuses a deployment target below macOS 10.13; the gap archive above supplies
    # what it calls that 10.9 lacks. See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/glib-macos-deployment-target.patch" \
        && patch -p1 < "$HERE/patches/glib-macos-deployment-target.patch" ) \
      || { echo "GLib deployment-target patch failed to apply"; exit 1; }
    # gio: module locations read under AQUAWEBKIT_ names. See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/glib-private-gio-module-environment.patch" \
        && patch -p1 < "$HERE/patches/glib-private-gio-module-environment.patch" ) \
      || { echo "FATAL: GLib private GIO module environment patch failed to apply"; exit 1; }
    ( cd "$d/subprojects" && mkdir -p packagecache && cd packagecache \
      && fetch_cached https://github.com/PCRE2Project/pcre2/releases/download/pcre2-10.46/pcre2-10.46.tar.bz2 pcre2-10.46.tar.bz2 \
      && fetch_cached https://wrapdb.mesonbuild.com/v2/pcre2_10.46-1/get_patch pcre2_10.46-1_patch.zip \
      && fetch_cached https://github.com/libffi/libffi/releases/download/v3.5.2/libffi-3.5.2.tar.gz libffi-3.5.2.tar.gz \
      && fetch_cached https://wrapdb.mesonbuild.com/v2/libffi_3.5.2-1/get_patch libffi_3.5.2-1_patch.zip \
      && fetch_cached https://github.com/frida/proxy-libintl/archive/refs/tags/0.5.tar.gz proxy-libintl-0.5.tar.gz ) || exit 1
    # Keep the pinned subprojects in the build graph even when their installed copies are present.
    ( cd "$d" && OBJCFLAGS="$OBJCFLAGS$OBJC_PRIVATE_CLASS_FLAGS" "$MESON" setup b --prefix="$STAGE" --force-fallback-for=libpcre2-8,libffi \
        -Ddefault_library=shared -Dbuildtype=release \
        -Dtests=false -Dglib_debug=disabled -Dman-pages=disabled -Ddocumentation=false \
        -Dintrospection=disabled ) || exit 1
    prepared "$d"
fi
( cd "$d" && "$MESON" compile -C b -j 2 \
  && "$MESON" install -C b ) || exit 1

echo "==== orc / ogg / vorbis / mpg123 / opus / flac ===="
d=$(get https://gstreamer.freedesktop.org/src/orc/orc-0.4.41.tar.xz orc) || exit 1
if prepare "$d"; then
    ( cd "$d" && "$MESON" setup b --prefix="$STAGE" -Dbuildtype=release -Dtests=disabled \
        -Dexamples=disabled ) || exit 1
    prepared "$d"
fi
( cd "$d" && "$MESON" compile -C b -j 2 \
  && "$MESON" install -C b ) || exit 1
d=$(get https://downloads.xiph.org/releases/ogg/libogg-1.3.5.tar.gz ogg) || exit 1
if prepare "$d"; then
    ( cd "$d" && ./configure -q --prefix="$STAGE" --disable-static ) || exit 1
    prepared "$d"
fi
( cd "$d" && make -s -j2 && make -s install ) || exit 1
d=$(get https://downloads.xiph.org/releases/vorbis/libvorbis-1.3.7.tar.gz vorbis) || exit 1
if prepare "$d"; then
    ( cd "$d" && ./configure -q --prefix="$STAGE" --disable-static ) || exit 1
    prepared "$d"
fi
( cd "$d" && make -s -j2 && make -s install ) || exit 1
# gst-plugins-good's mpg123 decoder, the MPEG-1/2 audio decoder. decodebin inserts a parser only when
# the decoder asks for one; mpg123audiodec demands parsed=true, which puts mpegaudioparse in the chain
# to read the Xing/LAME gapless header, so an mp3 decodes without its encoder delay and padding
# (half-a-second-48000.mp3: 24000 frames).
d=$(get https://www.mpg123.de/download/mpg123-1.32.10.tar.bz2 mpg123) || exit 1
if prepare "$d"; then
    # libgstmpg123 links libmpg123 alone, so that is the only component built.
    ( cd "$d" && ./configure -q --prefix="$STAGE" --disable-static --enable-shared \
        --disable-components --enable-libmpg123 ) || exit 1
    prepared "$d"
fi
( cd "$d" && make -s -j2 && make -s install ) || exit 1
d=$(get https://downloads.xiph.org/releases/opus/opus-1.5.2.tar.gz opus) || exit 1
if prepare "$d"; then
    ( cd "$d" && ./configure -q --prefix="$STAGE" --disable-static --disable-doc \
        --disable-extra-programs ) || exit 1
    prepared "$d"
fi
( cd "$d" && make -s -j2 && make -s install ) || exit 1
d=$(get https://downloads.xiph.org/releases/flac/flac-1.4.3.tar.xz flac) || exit 1
if prepare "$d"; then
    ( cd "$d" && ./configure -q --prefix="$STAGE" --disable-static --disable-programs \
        --disable-examples --disable-cpplibs --enable-ogg ) || exit 1
    prepared "$d"
fi
( cd "$d" && make -s -j2 && make -s install ) || exit 1

echo "==== libvpx 1.14.1 ===="
# VP8/VP9 encode + decode for the gst vpx plugin: WebRTC sends VP8/VP9 through vpxenc,
# which gst-libav does not provide (FFmpeg carries no VP8/VP9 encoder of its own).
# darwin13 is the 10.9 target triple; nasm assembles the SIMD code from the PATH.
d=$(get https://github.com/webmproject/libvpx/archive/refs/tags/v1.14.1.tar.gz vpx) || exit 1
if prepare "$d"; then
    ( cd "$d" && mkdir -p b && cd b \
      && ../configure --target=x86_64-darwin13-gcc --prefix="$STAGE" \
           --enable-shared --disable-static --enable-pic --enable-vp8 --enable-vp9 --enable-vp9-highbitdepth \
           --disable-examples --disable-tools --disable-docs --disable-unit-tests \
           --as=nasm \
           --extra-cflags="-isysroot $SDK -mmacosx-version-min=10.9" \
           --extra-cxxflags="-isysroot $SDK -mmacosx-version-min=10.9" ) || exit 1
    prepared "$d"
fi
( cd "$d/b" && make -s -j2 \
  && make -s install ) || exit 1
# libvpx's makefile stamps a BARE install name (libvpx.9.dylib) instead of the staged
# path, so consumers (libgstvpx) record a bare LC_LOAD_DYLIB that normalize()'s
# "^$STAGE/lib/" rewrite never matches and 10.9 dyld can never resolve. Stamp the
# staged path here, before anything links it, so consumers record the full path and
# normalize() turns it into @rpath like every other staged dependency.
for v in "$STAGE"/lib/libvpx.*.dylib; do
  [ -L "$v" ] && continue
  "$INT" -id "$STAGE/lib/$(basename "$v")" "$v" || exit 1
done

echo "==== Apple libxml2 39.10 (libxml2 2.9.13) ===="
# The libxml2 macOS 26.5 ships, which upstream's Cocoa port parses XML, XHTML and SVG with. WebCore links it
# in place of 10.9's system libxml2 2.9.0 (OptionsMacAquaWebKit.cmake points LIBXML2_INCLUDE_DIR/LIBRARY
# here), as do the adaptive-demux, DASH and Smooth Streaming plugins and the libxslt below. Built as Apple's
# Xcode project builds its libxml2 target: that target's sources against the configuration in
# "Pregenerated Files", the dylib versions and export list Apple's xcconfigs give it, this tree's ICU (the
# converters Apple's build enables) and the zlib above. The sources compile for a 14.0 target: Apple
# compiles its behaviour for macOS 13 and 14 (XPath resource limits, the ICU pivot buffer, the node-flag
# accessors in tree.h) only at those targets. Those accessors keep internal flags in the high bits of
# existing fields (xmlAttr.atype, xmlDoc.properties, xmlNode.extra), so callers built for older targets
# see those fields as they do against macOS 26.5's own libxml2; no structure layout depends on the
# target. The dylib links for 10.9; what the 14.0 target takes from the system beyond 10.9 comes from the
# gap archive: __darwin_check_fd_set_overflow (FD_SET), _os_log_fault_impl, and
# dyld_program_sdk_at_least/dyld_program_minos_at_least for its linked-on-or-after checks, declared in
# apple-sdk/ as dyld_priv.h declares them.
u=https://github.com/apple-oss-distributions/libxml2/archive/refs/tags/libxml2-39.10.tar.gz
d=$(get "$u" libxml2) || exit 1
if prepare "$d"; then
    mkdir -p "$d/apple-sdk/mach-o" "$d/out" || exit 1
    printf '%s\n' '#pragma once' '#include <mach-o/dyld.h>' '#include <stdbool.h>' '#include <stdint.h>' \
        'typedef uint32_t dyld_platform_t;' \
        'typedef struct { dyld_platform_t platform; uint32_t version; } dyld_build_version_t;' \
        '#define DYLD_MACOSX_VERSION_10_9 0x000A0900' \
        '#define dyld_fall_2022_os_versions ({ (dyld_build_version_t) { 0xffffffff, 0x07e60901 }; })' \
        '#define dyld_fall_2023_os_versions ({ (dyld_build_version_t) { 0xffffffff, 0x07e70901 }; })' \
        '#define dyld_2024_SU_E_os_versions ({ (dyld_build_version_t) { 0xffffffff, 0x07e90301 }; })' \
        'extern const char *__progname;' \
        'extern uint32_t dyld_get_program_sdk_version(void);' \
        'extern bool dyld_program_sdk_at_least(dyld_build_version_t version);' \
        'extern bool dyld_program_minos_at_least(dyld_build_version_t version);' \
        > "$d/apple-sdk/mach-o/dyld_priv.h" || exit 1
    prepared "$d"
fi
# The 14.0 deployment target selects Apple's version-gated behaviour; -march keeps the code to the
# Core 2 instruction set 10.9 runs on, which a 14.0 target would raise.
APPLE_XML_CFLAGS="-O2 -isysroot $SDK -mmacosx-version-min=14.0 -march=core2 -std=gnu99 -DNDEBUG -DHAVE_CONFIG_H -DU_DISABLE_RENAMING=1"
APPLE_XML_SDK="$d/apple-sdk"
LIBXML2_GEN="$d/Pregenerated Files"
for s in buf c14n catalog chvalid debugXML dict DOCBparser encoding entities error globals hash HTMLparser \
    HTMLtree legacy list nanoftp nanohttp parser parserInternals pattern relaxng SAX SAX2 schematron threads tree \
    uri valid xinclude xlink xmlIO xmlmemory xmlmodule xmlreader xmlregexp xmlsave xmlschemas xmlschemastypes \
    xmlstring xmlunicode xmlwriter xpath xpointer xzlib xmlversion; do
    $CC $APPLE_XML_CFLAGS -MD -I"$LIBXML2_GEN/include" -I"$d/libxml2/include" -I"$d/libxml2" -I"$STAGE/include" \
        -idirafter "$APPLE_XML_SDK" -c "$d/libxml2/$s.c" -o "$d/out/$s.o" || exit 1
done
rm -rf "$STAGE/include/libxml2" && mkdir -p "$STAGE/include/libxml2/libxml" \
  && cp -p "$d"/libxml2/include/libxml/*.h "$STAGE/include/libxml2/libxml/" \
  && cp -p "$LIBXML2_GEN/include/libxml/xmlversion.h" "$STAGE/include/libxml2/libxml/" || exit 1
LIBXML2_DYLIB="$STAGE/lib/libxml2.2.dylib"
"$CC_BIN" -dynamiclib -isysroot "$SDK" $LDFLAGS -install_name "$LIBXML2_DYLIB" \
    -compatibility_version 10.0.0 -current_version 10.9.0 \
    -Wl,-exported_symbols_list,"$LIBXML2_GEN/libxml2.exp" "$d"/out/*.o \
    -L"$STAGE/lib" -licucore.78 -lz -o "$LIBXML2_DYLIB.next" || exit 1
link_record "$LIBXML2_DYLIB" "$d"/out/*.o || exit 1
if cmp -s "$LIBXML2_DYLIB.next" "$LIBXML2_DYLIB"; then rm -f "$LIBXML2_DYLIB.next"; else mv -f "$LIBXML2_DYLIB.next" "$LIBXML2_DYLIB" || exit 1; fi
ln -sf libxml2.2.dylib "$STAGE/lib/libxml2.dylib" || exit 1
mkdir -p "$STAGE/lib/pkgconfig" && printf '%s\n' "prefix=$STAGE" 'libdir=${prefix}/lib' 'includedir=${prefix}/include' \
    'Name: libXML' 'Version: 2.9.13' 'Description: libXML library version2.' \
    'Libs: -L${libdir} -lxml2' 'Cflags: -I${includedir}/libxml2' > "$STAGE/lib/pkgconfig/libxml-2.0.pc" || exit 1

echo "==== SQLite 3.53.4 ===="
# WebCore's automatic WAL hook uses SQLITE_CHECKPOINT_TRUNCATE, supported since 3.8.8.
# The shared library and its headers supply the same SQLite API to every WebKit caller.
SQLITE_VERSION=3.53.4
u=https://sqlite.org/2026/sqlite-autoconf-3530400.tar.gz
f="$SRC/$(basename "$u")"
[ -f "$f" ] || fetch "$u" "$f" || exit 1
f="$SRC/sqlite-$SQLITE_VERSION-LICENSE.md"
[ -f "$f" ] || fetch https://raw.githubusercontent.com/sqlite/sqlite/version-3.53.4/LICENSE.md "$f" || exit 1
d=$(get "$u" sqlite) || exit 1
if prepare "$d"; then
    # configure links -lz into everything; only the shell's archive commands call it, so the library
    # drops the load command.
    # -MD: the amalgamation's depfile, which its Makefile does not write. Only the library is built: the
    # shell's link would write its own depfile over it.
    ( cd "$d" && CC="$CC_VANILLA" CXX="$CXX_VANILLA" CFLAGS="$CFLAGS -MD" LDFLAGS="$LDFLAGS -Wl,-dead_strip_dylibs" \
        ./configure --prefix="$STAGE" \
        --enable-shared --disable-static --enable-threadsafe \
        --enable-fts3 --enable-fts4 --enable-fts5 --enable-rtree \
        --disable-readline --disable-static-shell ) || exit 1
    # Multi-thread mode, as macOS's libsqlite3 is built; configure's threadsafe option only selects 0 or 1.
    # URI filenames, because WebKit opens in-memory databases as "file::memory:" without SQLITE_OPEN_URI.
    /usr/bin/sed -i '' '/^OPT_FEATURE_FLAGS = /s/-DSQLITE_THREADSAFE=1/-DSQLITE_THREADSAFE=2 -DSQLITE_USE_URI=1/' "$d/Makefile" || exit 1
    prepared "$d"
fi
( cd "$d" && make -j2 install-dll install-headers install-pc ) || exit 1

echo "==== Apple libxslt 21.13 (libxslt 1.1.35) ===="
# The libxslt macOS 26.5 ships, the pair of the libxml2 above: WebCore parses an XSLT stylesheet with
# libxml2 and hands the document to libxslt, which frees it again through xsltFreeStylesheet, so both
# libraries must be one libxml2's. Built as Apple's Xcode project builds its libxslt and libexslt targets,
# from the same 14.0 target and dyld_priv.h declarations as libxml2 (Apple's transform code uses the
# internals its configuration declares only from macOS 14), linked for 10.9 against the libxml2 above.
u=https://github.com/apple-oss-distributions/libxslt/archive/refs/tags/libxslt-21.13.tar.gz
d=$(get "$u" libxslt) || exit 1
if prepare "$d"; then
    mkdir -p "$d/out/libxslt" "$d/out/libexslt" || exit 1
    prepared "$d"
fi
LIBXSLT_GEN="$d/Pregenerated Files"
for s in attributes attrvt documents extensions extra functions imports keys namespaces numbers pattern preproc \
    security templates transform variables xslt xsltlocale xsltutils; do
    $CC $APPLE_XML_CFLAGS -MD -D_REENTRANT -I"$LIBXSLT_GEN/include/libxslt" -I"$LIBXSLT_GEN/include" -I"$d/libxslt" \
        -I"$d/libxslt/libxslt" -I"$STAGE/include/libxml2" -I"$STAGE/include" -idirafter "$APPLE_XML_SDK" \
        -c "$d/libxslt/libxslt/$s.c" -o "$d/out/libxslt/$s.o" || exit 1
done
for s in common crypto date dynamic exslt functions math saxon sets strings; do
    $CC $APPLE_XML_CFLAGS -MD -D_REENTRANT -I"$LIBXSLT_GEN/include/libexslt" -I"$LIBXSLT_GEN/include/libxslt" \
        -I"$LIBXSLT_GEN/include" -I"$d/libxslt" -I"$d/libxslt/libxslt" -I"$d/libxslt/libexslt" \
        -I"$STAGE/include/libxml2" -I"$STAGE/include" -idirafter "$APPLE_XML_SDK" \
        -c "$d/libxslt/libexslt/$s.c" -o "$d/out/libexslt/$s.o" || exit 1
done
rm -rf "$STAGE/include/libxslt" "$STAGE/include/libexslt" \
  && mkdir -p "$STAGE/include/libxslt" "$STAGE/include/libexslt" \
  && cp -p "$d"/libxslt/libxslt/*.h "$LIBXSLT_GEN/include/libxslt/xsltconfig.h" "$STAGE/include/libxslt/" \
  && cp -p "$d"/libxslt/libexslt/*.h "$LIBXSLT_GEN/include/libexslt/exsltconfig.h" "$STAGE/include/libexslt/" || exit 1
LIBXSLT_DYLIB="$STAGE/lib/libxslt.1.dylib"
"$CC_BIN" -dynamiclib -isysroot "$SDK" $LDFLAGS -install_name "$LIBXSLT_DYLIB" \
    -compatibility_version 3.0.0 -current_version 3.26.0 \
    -Wl,-exported_symbols_list,"$LIBXSLT_GEN/libxslt.exp" "$d"/out/libxslt/*.o "$LIBXML2_DYLIB" \
    -o "$LIBXSLT_DYLIB.next" || exit 1
link_record "$LIBXSLT_DYLIB" "$d"/out/libxslt/*.o || exit 1
if cmp -s "$LIBXSLT_DYLIB.next" "$LIBXSLT_DYLIB"; then rm -f "$LIBXSLT_DYLIB.next"; else mv -f "$LIBXSLT_DYLIB.next" "$LIBXSLT_DYLIB" || exit 1; fi
LIBEXSLT_DYLIB="$STAGE/lib/libexslt.0.dylib"
"$CC_BIN" -dynamiclib -isysroot "$SDK" $LDFLAGS -install_name "$LIBEXSLT_DYLIB" \
    -compatibility_version 9.0.0 -current_version 9.15.0 \
    -Wl,-exported_symbols_list,"$LIBXSLT_GEN/libexslt.exp" "$d"/out/libexslt/*.o "$LIBXSLT_DYLIB" "$LIBXML2_DYLIB" \
    -o "$LIBEXSLT_DYLIB.next" || exit 1
link_record "$LIBEXSLT_DYLIB" "$d"/out/libexslt/*.o || exit 1
if cmp -s "$LIBEXSLT_DYLIB.next" "$LIBEXSLT_DYLIB"; then rm -f "$LIBEXSLT_DYLIB.next"; else mv -f "$LIBEXSLT_DYLIB.next" "$LIBEXSLT_DYLIB" || exit 1; fi
ln -sf libxslt.1.dylib "$STAGE/lib/libxslt.dylib" && ln -sf libexslt.0.dylib "$STAGE/lib/libexslt.dylib" || exit 1
printf '%s\n' "prefix=$STAGE" 'libdir=${prefix}/lib' 'includedir=${prefix}/include' 'Name: libxslt' 'Version: 1.1.35' \
    'Description: XSLT library version 2.' 'Requires: libxml-2.0' 'Libs: -L${libdir} -lxslt' 'Cflags: -I${includedir}' \
    > "$STAGE/lib/pkgconfig/libxslt.pc" || exit 1
printf '%s\n' "prefix=$STAGE" 'libdir=${prefix}/lib' 'includedir=${prefix}/include' 'Name: libexslt' 'Version: 0.8.20' \
    'Description: EXSLT Extension library' 'Requires: libxml-2.0 libxslt' 'Libs: -L${libdir} -lexslt' 'Cflags: -I${includedir}' \
    > "$STAGE/lib/pkgconfig/libexslt.pc" || exit 1

echo "==== dav1d 1.4.3 ===="
# FFmpeg links it (--enable-libdav1d) for AV1 via the libdav1d wrapper codec, which
# gst-libav registers as avdec_libdav1d (see the libdav1d patch in the gst-libav
# section) -- the runtime's AV1 decoder, also serving libavif below.
d=$(get https://downloads.videolan.org/pub/videolan/dav1d/1.4.3/dav1d-1.4.3.tar.xz dav1d) || exit 1
if prepare "$d"; then
    # nasm writes the assembly's dependencies only under -MD. See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/dav1d-nasm-depfile.patch" \
        && patch -p1 < "$HERE/patches/dav1d-nasm-depfile.patch" ) \
      || { echo "dav1d nasm depfile patch failed to apply"; exit 1; }
    ( cd "$d" && "$MESON" setup b --prefix="$STAGE" -Dbuildtype=release \
        -Denable_tools=false -Denable_tests=false ) || exit 1
    prepared "$d"
fi
( cd "$d" && "$MESON" compile -C b -j 2 \
  && "$MESON" install -C b ) || exit 1

echo "==== libyuv (ThirdParty/libwebrtc's copy) ===="
# libavif's libyuv. Built without a system libyuv, libavif compiles a subset of it into libavif.a
# under libyuv's own global symbol names; built against a real one it references those symbols
# instead, which keeps one definition and one vendored copy of the source. That copy is
# Source/ThirdParty/libwebrtc/Source/third_party/libyuv, the tree libwebrtc already carries, and it
# collects into deps/build so WebCore links it beside libavif.
YUV_SRC="$REPO/Source/ThirdParty/libwebrtc/Source/third_party/libyuv"
if ! built libyuv install/lib/libyuv.a; then
    d="$SCRATCH/build-libyuv"; rm -rf "$d"; mkdir -p "$d"
    ( cd "$d" \
      && "$CMAKE" -G Ninja -DCMAKE_MAKE_PROGRAM="$NINJA" \
           -DCMAKE_BUILD_TYPE=Release \
           -DCMAKE_C_COMPILER="$CC_BIN" -DCMAKE_CXX_COMPILER="$CXX_BIN" \
           ${CCACHE:+-DCMAKE_C_COMPILER_LAUNCHER="$CCACHE" -DCMAKE_CXX_COMPILER_LAUNCHER="$CCACHE"} \
           -DCMAKE_AR="$AR" -DCMAKE_RANLIB="$RANLIB" \
           -DCMAKE_DISABLE_FIND_PACKAGE_JPEG=ON "$YUV_SRC" \
      && "$NINJA" -j2 yuv \
      && cp -p libyuv.a "$STAGE/lib/libyuv.a" \
      && rm -rf "$STAGE/include/libyuv" "$STAGE/include/libyuv.h" \
      && cp -Rp "$YUV_SRC/include/libyuv" "$STAGE/include/" \
      && cp -p "$YUV_SRC/include/libyuv.h" "$STAGE/include/" ) || exit 1
    finished libyuv "$d"
fi

echo "==== libavif 1.3.0 ===="
# WebCore's AVIFImageDecoder (USE_AVIF): 10.9's ImageIO predates AVIF entirely. Decode only --
# no encoder codec is enabled, so this is the demuxer plus the AV1 decode path. It builds here
# rather than beside libwebp because it needs the dav1d above, which it finds through
# pkg-config in $STAGE, and the libyuv above (see there for why it must be libwebrtc's).
u=https://github.com/AOMediaCodec/libavif/archive/refs/tags/v1.3.0.tar.gz
if ! built libavif install/lib/libavif.a; then
    d=$(get "$u" libavif)
    ( cd "$d" && mkdir -p out && cd out \
      && "$CMAKE" -G Ninja -DCMAKE_MAKE_PROGRAM="$NINJA" \
           -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF \
           -DCMAKE_C_COMPILER="$CC_BIN" -DCMAKE_CXX_COMPILER="$CXX_BIN" \
           ${CCACHE:+-DCMAKE_C_COMPILER_LAUNCHER="$CCACHE" -DCMAKE_CXX_COMPILER_LAUNCHER="$CCACHE"} \
           -DCMAKE_AR="$AR" -DCMAKE_RANLIB="$RANLIB" \
           -DPKG_CONFIG_EXECUTABLE="$PKG_CONFIG" \
           -DAVIF_CODEC_DAV1D=SYSTEM -DAVIF_LIBYUV=SYSTEM \
           -DLIBYUV_INCLUDE_DIR="$STAGE/include" -DLIBYUV_LIBRARY="$STAGE/lib/libyuv.a" \
           -DAVIF_BUILD_APPS=OFF -DAVIF_BUILD_TESTS=OFF -DAVIF_BUILD_EXAMPLES=OFF \
           -DAVIF_BUILD_MAN_PAGES=OFF \
           -DCMAKE_INSTALL_PREFIX="$STAGE" .. \
      && "$NINJA" -j2 \
      && "$NINJA" install ) || exit 1
    finished libavif "$d"
fi

echo "==== highway 1.4.0 ===="
# libjxl's SIMD layer. Its code for each instruction-set tier is chosen at run time from CPUID, so
# the tiers above Core 2 run only on CPUs that have them.
u=https://github.com/google/highway/archive/refs/tags/1.4.0.tar.gz
if ! built highway install/lib/libhwy.a; then
    d=$(get "$u" highway)
    ( cd "$d" && mkdir -p out && cd out \
      && "$CMAKE" -G Ninja -DCMAKE_MAKE_PROGRAM="$NINJA" \
           -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF -DHWY_FORCE_STATIC_LIBS=ON \
           -DCMAKE_C_COMPILER="$CC_BIN" -DCMAKE_CXX_COMPILER="$CXX_BIN" \
           ${CCACHE:+-DCMAKE_C_COMPILER_LAUNCHER="$CCACHE" -DCMAKE_CXX_COMPILER_LAUNCHER="$CCACHE"} \
           -DCMAKE_AR="$AR" -DCMAKE_RANLIB="$RANLIB" \
           -DHWY_ENABLE_CONTRIB=OFF -DHWY_ENABLE_EXAMPLES=OFF -DHWY_ENABLE_TESTS=OFF \
           -DCMAKE_INSTALL_PREFIX="$STAGE" -DCMAKE_INSTALL_LIBDIR=lib .. \
      && "$NINJA" -j2 \
      && "$NINJA" install ) || exit 1
    finished highway "$d"
fi

echo "==== libjxl 0.12.0 ===="
# WebCore's JPEGXLImageDecoder (USE_JPEGXL): 10.9's ImageIO predates JPEG XL. Only the decoder
# library, libjxl_dec.a, is built and staged, with the headers decode.h includes. It takes highway
# and brotli from the stage. Its configure also requires a CMS for libjxl_cms, which the decoder
# library does not link, and is given the lcms2 above. The SSSE3 tier is on: it is the highest one
# a Core 2 runs.
u=https://github.com/libjxl/libjxl/archive/refs/tags/v0.12.0.tar.gz
if ! built libjxl install/lib/libjxl_dec.a; then
    d=$(get "$u" libjxl)
    ( cd "$d" && mkdir -p out && cd out \
      && "$CMAKE" -G Ninja -DCMAKE_MAKE_PROGRAM="$NINJA" \
           -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF \
           -DCMAKE_C_COMPILER="$CC_BIN" -DCMAKE_CXX_COMPILER="$CXX_BIN" \
           ${CCACHE:+-DCMAKE_C_COMPILER_LAUNCHER="$CCACHE" -DCMAKE_CXX_COMPILER_LAUNCHER="$CCACHE"} \
           -DCMAKE_AR="$AR" -DCMAKE_RANLIB="$RANLIB" \
           -DPKG_CONFIG_EXECUTABLE="$PKG_CONFIG" -DCMAKE_PREFIX_PATH="$STAGE" \
           -DJPEGXL_FORCE_SYSTEM_HWY=ON -DJPEGXL_FORCE_SYSTEM_BROTLI=ON \
           -DJPEGXL_ENABLE_SKCMS=OFF -DJPEGXL_FORCE_SYSTEM_LCMS2=ON \
           -DLCMS2_INCLUDE_DIR="$STAGE/include" -DLCMS2_LIBRARY="$STAGE/lib/liblcms2.a" \
           -DJPEGXL_ENABLE_HWY_SSSE3=ON \
           -DJPEGXL_ENABLE_TOOLS=OFF -DJPEGXL_ENABLE_DEVTOOLS=OFF -DJPEGXL_ENABLE_FUZZERS=OFF \
           -DJPEGXL_ENABLE_DOXYGEN=OFF -DJPEGXL_ENABLE_MANPAGES=OFF -DJPEGXL_ENABLE_BENCHMARK=OFF \
           -DJPEGXL_ENABLE_EXAMPLES=OFF -DJPEGXL_ENABLE_JNI=OFF -DJPEGXL_ENABLE_SJPEG=OFF \
           -DJPEGXL_ENABLE_OPENEXR=OFF -DJPEGXL_ENABLE_VIEWERS=OFF -DJPEGXL_ENABLE_TCMALLOC=OFF \
           -DJPEGXL_ENABLE_PLUGINS=OFF -DJPEGXL_ENABLE_TRANSCODE_JPEG=OFF \
           -DJPEGXL_BUNDLE_LIBPNG=OFF -DBUILD_TESTING=OFF \
           -DCMAKE_DISABLE_FIND_PACKAGE_GIF=ON -DCMAKE_DISABLE_FIND_PACKAGE_JPEG=ON \
           -DCMAKE_DISABLE_FIND_PACKAGE_PNG=ON -DCMAKE_DISABLE_FIND_PACKAGE_ZLIB=ON \
           -DCMAKE_INSTALL_PREFIX="$STAGE" .. \
      && "$NINJA" -j2 jxl_dec \
      && cp -p lib/libjxl_dec.a "$STAGE/lib/libjxl_dec.a" \
      && rm -rf "$STAGE/include/jxl" && mkdir -p "$STAGE/include/jxl" \
      && ( cd ../lib/include/jxl && cp -p decode.h cms_interface.h codestream_header.h color_encoding.h \
             memory_manager.h parallel_runner.h types.h "$STAGE/include/jxl/" ) \
      && cp -p lib/include/jxl/jxl_export.h lib/include/jxl/version.h "$STAGE/include/jxl/" ) || exit 1
    finished libjxl "$d"
fi

echo "==== x264 (H.264 encoder) ===="
u=https://code.videolan.org/videolan/x264/-/archive/b35605ace3ddf7c1a5d67a2eb553f034aef41d55/x264-b35605ace3ddf7c1a5d67a2eb553f034aef41d55.tar.gz
if ! built x264 install/lib/libx264.a; then
    d=$(get "$u" x264) || exit 1
    ( cd "$d" && AS="$NASM" STRIP= ./configure --prefix="$STAGE" \
        --enable-static --enable-pic --disable-cli \
      && make -s -j2 \
      && make -s install ) || exit 1
    finished x264 "$d"
fi

echo "==== FDK AAC 2.0.3 ===="
# Fraunhofer's AAC decoder under gst-plugins-bad's fdkaacdec, the runtime's AAC decoder: LC,
# HE-AAC v1/v2, LD, ELD and MPEG-D USAC (xHE-AAC) with its LPD speech core. Static, so the plugin
# carries it. The plugin also registers the library's encoder as fdkaacenc.
u=https://github.com/mstorsjo/fdk-aac/archive/refs/tags/v2.0.3.tar.gz
if ! built fdkaac install/lib/libfdk-aac.a; then
    d=$(get "$u" fdkaac) || exit 1
    ( cd "$d" && patch -p1 < "$HERE/patches/fdk-aac-adts-channel-configuration.patch" ) \
      || { echo "FDK AAC ADTS channel configuration patch failed to apply"; exit 1; }
    ( cd "$d" && mkdir -p out && cd out \
      && "$CMAKE" -G Ninja -DCMAKE_MAKE_PROGRAM="$NINJA" \
           -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF -DBUILD_PROGRAMS=OFF \
           -DCMAKE_C_VISIBILITY_PRESET=hidden -DCMAKE_CXX_VISIBILITY_PRESET=hidden \
           -DCMAKE_VISIBILITY_INLINES_HIDDEN=ON \
           -DCMAKE_C_COMPILER="$CC_BIN" -DCMAKE_CXX_COMPILER="$CXX_BIN" \
           ${CCACHE:+-DCMAKE_C_COMPILER_LAUNCHER="$CCACHE" -DCMAKE_CXX_COMPILER_LAUNCHER="$CCACHE"} \
           -DCMAKE_AR="$AR" -DCMAKE_RANLIB="$RANLIB" \
           -DCMAKE_INSTALL_PREFIX="$STAGE" .. \
      && "$NINJA" -j2 \
      && "$NINJA" install ) || exit 1
    finished fdkaac "$d"
fi

echo "==== GStreamer $GST_VER (core) ===="
# -Dc_std=gnu11: GStreamer 1.28's project() sets c_std=gnu11,c11 (a meson fallback list),
# which add_languages('objc') propagates to objc_std; meson 1.5.2 rejects a list for
# objc_std ("Value gnu11,c11 ... is not one of the choices"). Pin c_std to the single
# value gnu11 (fully supported by clang-22) so objc_std inherits a valid single value.
GSTOPTS="-Dbuildtype=release -Dtests=disabled -Dexamples=disabled -Ddoc=disabled -Dc_std=gnu11"
# -Dtools=enabled: gst-inspect-1.0/gst-launch-1.0 deploy into deps/build/bin for
# running pipelines against the shipped runtime.
d=$(get https://gstreamer.freedesktop.org/src/gstreamer/gstreamer-$GST_VER.tar.xz gstcore) || exit 1
if prepare "$d"; then
    # multiqueue: requested pads obey READY's inactive-pad contract. See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gstreamer-multiqueue-ready-pad-activation.patch" \
        && patch -p1 < "$HERE/patches/gstreamer-multiqueue-ready-pad-activation.patch" ) \
      || { echo "gstreamer multiqueue READY activation patch failed to apply"; exit 1; }
    # multiqueue: a flush keeps the sticky event its streaming thread had popped. See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gstreamer-multiqueue-flush-keeps-popped-sticky-event.patch" \
        && patch -p1 < "$HERE/patches/gstreamer-multiqueue-flush-keeps-popped-sticky-event.patch" ) \
      || { echo "gstreamer multiqueue popped sticky event patch failed to apply"; exit 1; }
    # GstPad: upstream df4a8353 rechecks flushing between probe groups. The patch retains monorepo paths.
    ( cd "$d" && patch -p3 --dry-run < "$HERE/patches/gstreamer-pad-push-probe-deactivation.patch" \
        && patch -p3 < "$HERE/patches/gstreamer-pad-push-probe-deactivation.patch" ) \
      || { echo "gstreamer pad probe-deactivation patch failed to apply"; exit 1; }
    # GstPad: events recheck flushing after their probes, as buffers do above. See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gstreamer-pad-event-flush-after-probes.patch" \
        && patch -p1 < "$HERE/patches/gstreamer-pad-event-flush-after-probes.patch" ) \
      || { echo "gstreamer pad event flush patch failed to apply"; exit 1; }
    # queue2: SEGMENT_DONE ends the data like EOS for buffering, as in multiqueue. See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gstreamer-queue2-segment-done-completes-buffering.patch" \
        && patch -p1 < "$HERE/patches/gstreamer-queue2-segment-done-completes-buffering.patch" ) \
      || { echo "gstreamer queue2 segment-done patch failed to apply"; exit 1; }
    # gstpreset: system presets relocate with libgstreamer, as plugins do. See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gstreamer-preset-relocated-datadir.patch" \
        && patch -p1 < "$HERE/patches/gstreamer-preset-relocated-datadir.patch" ) \
      || { echo "gstreamer preset datadir patch failed to apply"; exit 1; }
    # plugin, registry and helper locations read under AQUAWEBKIT_ names. See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gstreamer-private-installation-environment.patch" \
        && patch -p1 < "$HERE/patches/gstreamer-private-installation-environment.patch" ) \
      || { echo "FATAL: gstreamer private installation environment patch failed to apply"; exit 1; }
    ( cd "$d" && OBJCFLAGS="$OBJCFLAGS$OBJC_PRIVATE_CLASS_FLAGS" "$MESON" setup b --prefix="$STAGE" $GSTOPTS -Dintrospection=disabled \
        -Dtools=enabled -Dbenchmarks=disabled -Dlibunwind=disabled -Ddbghelp=disabled \
        -Dbash-completion=disabled ) || exit 1
    prepared "$d"
fi
( cd "$d" && "$MESON" compile -C b -j 2 \
  && "$MESON" install -C b ) || exit 1

# The plugins named -Denabled below are the ones whose absence would break a feature this port
# ships, so a missing dependency fails the
# corresponding meson setup loudly instead of silently dropping the plugin from the
# shipped runtime.
echo "==== gst-plugins-base ===="
d=$(get https://gstreamer.freedesktop.org/src/gst-plugins-base/gst-plugins-base-$GST_VER.tar.xz gstbase) || exit 1
if prepare "$d"; then
    ( cd "$d" && patch -p1 < "$HERE/patches/gst-plugins-base-video-converter-range.patch" ) || exit 1
    # urisourcebin owns the parsebin in a playbin3 pipeline, and nothing resets it
    # when a stream's media type changes mid-play, so an MSE SourceBuffer handed a clear period and then
    # an encrypted one stops at the change. This gives urisourcebin the reset decodebin3 already performs
    # on the parsebin it owns. See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gst-plugins-base-urisourcebin-reset-parsebin-on-caps-change.patch" \
        && patch -p1 < "$HERE/patches/gst-plugins-base-urisourcebin-reset-parsebin-on-caps-change.patch" ) \
      || { echo "gst-plugins-base urisourcebin parsebin-reset patch failed to apply"; exit 1; }
    # urisourcebin: sync parsebin under its own state lock. See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gst-plugins-base-urisourcebin-parsebin-state-lock.patch" \
        && patch -p1 < "$HERE/patches/gst-plugins-base-urisourcebin-parsebin-state-lock.patch" ) \
      || { echo "gst-plugins-base urisourcebin parsebin state-lock patch failed to apply"; exit 1; }
    # audiodecoder: a reset forgets the subframe samples of the frames it drops. See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gst-plugins-base-audiodecoder-reset-subframe-samples.patch" \
        && patch -p1 < "$HERE/patches/gst-plugins-base-audiodecoder-reset-subframe-samples.patch" ) \
      || { echo "gst-plugins-base audiodecoder subframe-reset patch failed to apply"; exit 1; }
    # audiodecoder: a GAP queued behind subframes keeps the queue's reference. See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gst-plugins-base-audiodecoder-queued-gap-ownership.patch" \
        && patch -p1 < "$HERE/patches/gst-plugins-base-audiodecoder-queued-gap-ownership.patch" ) \
      || { echo "gst-plugins-base audiodecoder queued-gap patch failed to apply"; exit 1; }
    # decodebin3: keep an input stream that already delivered its data when another input unblocks. See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gst-plugins-base-decodebin3-keep-unblocked-eos-stream.patch" \
        && patch -p1 < "$HERE/patches/gst-plugins-base-decodebin3-keep-unblocked-eos-stream.patch" ) \
      || { echo "gst-plugins-base decodebin3 unblocked-EOS patch failed to apply"; exit 1; }
    # decodebin3: slot allocation takes multiqueue state before selection. See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gst-plugins-base-decodebin3-slot-lock-order.patch" \
        && patch -p1 < "$HERE/patches/gst-plugins-base-decodebin3-slot-lock-order.patch" ) \
      || { echo "gst-plugins-base decodebin3 slot lock-order patch failed to apply"; exit 1; }
    # decodebin3: an output's ghost pad takes no sticky EOS from its target. See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gst-plugins-base-decodebin3-output-target-eos.patch" \
        && patch -p1 < "$HERE/patches/gst-plugins-base-decodebin3-output-target-eos.patch" ) \
      || { echo "FATAL: gst-plugins-base decodebin3 output target EOS patch failed to apply"; exit 1; }
    # video-format: 2-bit alpha unpacks to the full 16-bit range. See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gst-plugins-base-video-format-2bit-alpha.patch" \
        && patch -p1 < "$HERE/patches/gst-plugins-base-video-format-2bit-alpha.patch" ) \
      || { echo "gst-plugins-base video-format 2-bit alpha patch failed to apply"; exit 1; }
    # playbin3: a running pipeline can stop selecting its text stream. See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gst-plugins-base-playbin3-remove-text-output.patch" \
        && patch -p1 < "$HERE/patches/gst-plugins-base-playbin3-remove-text-output.patch" ) \
      || { echo "FATAL: gst-plugins-base playbin3 text output patch failed to apply"; exit 1; }
    # caopengllayersink: the layer class looked up by its prefixed name. See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gst-plugins-base-caopengllayersink-private-class-name.patch" \
        && patch -p1 < "$HERE/patches/gst-plugins-base-caopengllayersink-private-class-name.patch" ) \
      || { echo "FATAL: gst-plugins-base caopengllayersink class name patch failed to apply"; exit 1; }
    # gl-png and gl-jpeg build gloverlay, which loads an overlay picture from a file; WebKit has no
    # caller for it.
    ( cd "$d" && OBJCFLAGS="$OBJCFLAGS$OBJC_PRIVATE_CLASS_FLAGS" "$MESON" setup b --prefix="$STAGE" $GSTOPTS -Dintrospection=disabled \
        -Dogg=enabled -Dvorbis=enabled -Dopus=enabled -Dorc=enabled -Dgl-png=disabled -Dgl-jpeg=disabled ) || exit 1
    prepared "$d"
fi
( cd "$d" && "$MESON" compile -C b -j 2 \
  && "$MESON" install -C b ) || exit 1

echo "==== gst-plugins-good ===="
# HLS plays through adaptivedemux2's hlsdemux2, fetching through webkitwebsrc (the
# uri-source-transfers patch below). flx, y4m, auparse and multipart are off: no WebKit path,
# advertised type or stream inside one uses their elements.
d=$(get https://gstreamer.freedesktop.org/src/gst-plugins-good/gst-plugins-good-$GST_VER.tar.xz gstgood) || exit 1
if prepare "$d"; then
    ( cd "$d" && patch -p1 < "$HERE/patches/gst-plugins-good-rtpmp4gpay-channel-count.patch" ) || exit 1
    # deinterlace: the yadif assembly's dependencies, as nasm writes them under -MD. See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gst-plugins-good-deinterlace-nasm-depfile.patch" \
        && patch -p1 < "$HERE/patches/gst-plugins-good-deinterlace-nasm-depfile.patch" ) \
      || { echo "gst-plugins-good deinterlace nasm depfile patch failed to apply"; exit 1; }
    # aacparse: emit every complete synchronized ADTS packet without waiting for EOS. See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gst-plugins-good-aacparse-synchronized-input-minimum.patch" \
        && patch -p1 < "$HERE/patches/gst-plugins-good-aacparse-synchronized-input-minimum.patch" ) \
      || { echo "gst-plugins-good AAC synchronized-input patch failed to apply"; exit 1; }
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gst-plugins-good-scaletempo-gap-timing.patch" \
        && patch -p1 < "$HERE/patches/gst-plugins-good-scaletempo-gap-timing.patch" ) \
      || { echo "gst-plugins-good scaletempo gap timing patch failed to apply"; exit 1; }
    # qtdemux: expose the video track of an ISO/IEC 23008-12 image sequence, whose media handler is
    # 'pict'. See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gst-plugins-good-qtdemux-heif-image-sequence.patch" \
        && patch -p1 < "$HERE/patches/gst-plugins-good-qtdemux-heif-image-sequence.patch" ) \
      || { echo "gst-plugins-good qtdemux HEIF image sequence patch failed to apply"; exit 1; }
    # qtdemux: translate push-mode segment completion into TIME. See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gst-plugins-good-qtdemux-push-mode-segment-seek.patch" \
        && patch -p1 < "$HERE/patches/gst-plugins-good-qtdemux-push-mode-segment-seek.patch" ) \
      || { echo "gst-plugins-good qtdemux push-mode segment-seek patch failed to apply"; exit 1; }
    # qtdemux: in push mode, seek a fragmented file to the start of a fragment it has parsed. See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gst-plugins-good-qtdemux-push-mode-fragmented-seek.patch" \
        && patch -p1 < "$HERE/patches/gst-plugins-good-qtdemux-push-mode-fragmented-seek.patch" ) \
      || { echo "gst-plugins-good qtdemux push-mode fragmented-seek patch failed to apply"; exit 1; }
    # flvdemux: the same for a push-mode segment seek. See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gst-plugins-good-flvdemux-push-mode-segment-seek.patch" \
        && patch -p1 < "$HERE/patches/gst-plugins-good-flvdemux-push-mode-segment-seek.patch" ) \
      || { echo "gst-plugins-good flvdemux push-mode segment-seek patch failed to apply"; exit 1; }
    # matroskademux: divide a partitioned encrypted WebM block as Chromium does. See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gst-plugins-good-matroska-webm-partitions.patch" \
        && patch -p1 < "$HERE/patches/gst-plugins-good-matroska-webm-partitions.patch" ) \
      || { echo "gst-plugins-good matroska WebM partitions patch failed to apply"; exit 1; }
    # matroskademux: ask for the protection context a protected track needs. See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gst-plugins-good-matroska-webm-protection-context.patch" \
        && patch -p1 < "$HERE/patches/gst-plugins-good-matroska-webm-protection-context.patch" ) \
      || { echo "gst-plugins-good matroska protection-context patch failed to apply"; exit 1; }
    # osxaudio: a sink takes the buffer frame size it finds. See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gst-plugins-good-osxaudio-host-owns-device-buffer-size.patch" \
        && patch -p1 < "$HERE/patches/gst-plugins-good-osxaudio-host-owns-device-buffer-size.patch" ) \
      || { echo "gst-plugins-good osxaudio device-buffer patch failed to apply"; exit 1; }
    # osxaudio: a paused sink stops its AudioUnit. See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gst-plugins-good-osxaudio-pause-stops-unit.patch" \
        && patch -p1 < "$HERE/patches/gst-plugins-good-osxaudio-pause-stops-unit.patch" ) \
      || { echo "gst-plugins-good osxaudio pause patch failed to apply"; exit 1; }
    # osxaudio: built without atdec. See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gst-plugins-good-osxaudio-no-atdec.patch" \
        && patch -p1 < "$HERE/patches/gst-plugins-good-osxaudio-no-atdec.patch" ) \
      || { echo "FATAL: gst-plugins-good osxaudio atdec patch failed to apply"; exit 1; }
    # adaptivedemux2: fetch through URI source elements without libsoup. See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gst-plugins-good-adaptivedemux2-uri-source-transfers.patch" \
        && patch -p1 < "$HERE/patches/gst-plugins-good-adaptivedemux2-uri-source-transfers.patch" ) \
      || { echo "gst-plugins-good adaptivedemux2 URI source transfers patch failed to apply"; exit 1; }
    # hlsdemux2: a new parsebin for a stream whose codecs change. See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gst-plugins-good-adaptivedemux2-hls-codec-change-new-parser.patch" \
        && patch -p1 < "$HERE/patches/gst-plugins-good-adaptivedemux2-hls-codec-change-new-parser.patch" ) \
      || { echo "gst-plugins-good hlsdemux2 codec-change parser patch failed to apply"; exit 1; }
    # hlsdemux2: post the media playlist's EXT-X-DATERANGE tags. See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gst-plugins-good-adaptivedemux2-hls-date-ranges.patch" \
        && patch -p1 < "$HERE/patches/gst-plugins-good-adaptivedemux2-hls-date-ranges.patch" ) \
      || { echo "gst-plugins-good hlsdemux2 date-ranges patch failed to apply"; exit 1; }
    # hlsdemux2: tag a rendition's track with its NAME and CHARACTERISTICS. See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gst-plugins-good-adaptivedemux2-hls-rendition-tags.patch" \
        && patch -p1 < "$HERE/patches/gst-plugins-good-adaptivedemux2-hls-rendition-tags.patch" ) \
      || { echo "gst-plugins-good hlsdemux2 rendition-tags patch failed to apply"; exit 1; }
    # hlsdemux2: keep a period's tracks in the master playlist's rendition order. See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gst-plugins-good-adaptivedemux2-hls-track-order.patch" \
        && patch -p1 < "$HERE/patches/gst-plugins-good-adaptivedemux2-hls-track-order.patch" ) \
      || { echo "gst-plugins-good hlsdemux2 track-order patch failed to apply"; exit 1; }
    # adaptivedemux2: output and select timed-metadata tracks. See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gst-plugins-good-adaptivedemux2-metadata-tracks.patch" \
        && patch -p1 < "$HERE/patches/gst-plugins-good-adaptivedemux2-metadata-tracks.patch" ) \
      || { echo "gst-plugins-good adaptivedemux2 metadata-tracks patch failed to apply"; exit 1; }
    # adaptivedemux2: a track's tags carry no container-specific track ID. See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gst-plugins-good-adaptivedemux2-container-track-id.patch" \
        && patch -p1 < "$HERE/patches/gst-plugins-good-adaptivedemux2-container-track-id.patch" ) \
      || { echo "gst-plugins-good adaptivedemux2 container-track-id patch failed to apply"; exit 1; }
    # adaptivedemux2: answer buffering queries from the output queues. See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gst-plugins-good-adaptivedemux2-buffering-query.patch" \
        && patch -p1 < "$HERE/patches/gst-plugins-good-adaptivedemux2-buffering-query.patch" ) \
      || { echo "FATAL: gst-plugins-good adaptivedemux2 buffering query patch failed to apply"; exit 1; }
    # adaptivedemux2: a sparse text track does not hold back the other streams. See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gst-plugins-good-adaptivedemux2-sparse-text.patch" \
        && patch -p1 < "$HERE/patches/gst-plugins-good-adaptivedemux2-sparse-text.patch" ) \
      || { echo "FATAL: gst-plugins-good adaptivedemux2 sparse text patch failed to apply"; exit 1; }
    # hlsdemux2: validate the PKCS7 padding of a decrypted fragment. See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gst-plugins-good-adaptivedemux2-hls-pkcs7-padding.patch" \
        && patch -p1 < "$HERE/patches/gst-plugins-good-adaptivedemux2-hls-pkcs7-padding.patch" ) \
      || { echo "FATAL: gst-plugins-good hlsdemux2 PKCS7 padding patch failed to apply"; exit 1; }
    # matroska looks libbz2 up by a bare library and header search rather than pkg-config; the search
    # paths name the bzip2 above. png is disabled: WebCore decodes PNG itself.
    ( cd "$d" && LDFLAGS="-L$STAGE/lib $LDFLAGS" CPPFLAGS="-I$STAGE/include" OBJCFLAGS="$OBJCFLAGS$OBJC_PRIVATE_CLASS_FLAGS" \
        "$MESON" setup b --prefix="$STAGE" $GSTOPTS \
        -Dvpx=enabled -Dflac=enabled -Dmpg123=enabled -Dosxaudio=enabled -Dosxvideo=enabled \
        -Dflx=disabled -Dy4m=disabled -Dauparse=disabled -Dmultipart=disabled \
        -Dorc=enabled -Dadaptivedemux2=enabled -Dhls-crypto=openssl -Dbz2=enabled -Dpng=disabled ) || exit 1
    prepared "$d"
fi
( cd "$d" && "$MESON" compile -C b -j 2 \
  && "$MESON" install -C b ) || exit 1

echo "==== gst-plugins-bad ===="
# webp is off because the plugin has no caller: WebP images decode in WebCore's own
# WEBPImageDecoder. The WebRTC plugin set (webrtc, dtls, srtp, sctp, webrtcdsp) is off: WebRTC is
# libwebrtc, inside WebCore. dash, smoothstreaming, mxf, pnm, ivfparse and midi are off: no WebKit
# path, advertised type or stream inside one uses their elements.
d=$(get https://gstreamer.freedesktop.org/src/gst-plugins-bad/gst-plugins-bad-$GST_VER.tar.xz gstbad) || exit 1
if prepare "$d"; then
    # vtdec_hw inherits a sink template advertising codecs the machine cannot
    # hardware-decode, and the template is what picks the decoder for every caller that does not
    # instantiate the element -- WebKit's registry scanner among them, which hands the doomed
    # factory to ImageDecoderGStreamer's harness. This gives vtdec_hw its own sink template, built
    # from a per-codec RequireHardware session probe. See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gst-plugins-bad-vtdec-hw-hardware-caps-probe.patch" \
        && patch -p1 < "$HERE/patches/gst-plugins-bad-vtdec-hw-hardware-caps-probe.patch" ) \
      || { echo "gst-plugins-bad vtdec_hw caps-probe patch failed to apply"; exit 1; }
    # vtdec's static sink template advertises VP9, AV1 and HEVC, which 10.9's
    # VideoToolbox has no decoder for on any hardware; the template is what WebKit's registry
    # scanner answers isTypeSupported/MediaCapabilities from, and powerEfficient follows the matched
    # factory's Hardware klass, so the claim routes sites onto streams this machine decodes in
    # software or not at all. This removes the three entries. See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gst-plugins-bad-vtdec-109-sink-template-codecs.patch" \
        && patch -p1 < "$HERE/patches/gst-plugins-bad-vtdec-109-sink-template-codecs.patch" ) \
      || { echo "gst-plugins-bad vtdec sink-template patch failed to apply"; exit 1; }
    # Completed submission prefixes feed vtdec's upstream DPB-bounded PTS queue.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gst-plugins-bad-vtdec-completion-order.patch" \
        && patch -p1 < "$HERE/patches/gst-plugins-bad-vtdec-completion-order.patch" ) \
      || { echo "gst-plugins-bad vtdec completion-order patch failed to apply"; exit 1; }
    # H.264 SPS VUI supplies output colorimetry when input caps leave it unspecified.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gst-plugins-bad-vtdec-h264-sps-colorimetry.patch" \
        && patch -p1 < "$HERE/patches/gst-plugins-bad-vtdec-h264-sps-colorimetry.patch" ) \
      || { echo "gst-plugins-bad vtdec SPS colorimetry patch failed to apply"; exit 1; }
    # Output reordering follows the SPS bound used by WebKit's Apple decoder.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gst-plugins-bad-vtdec-h264-reorder-bound.patch" \
        && patch -p1 < "$HERE/patches/gst-plugins-bad-vtdec-h264-reorder-bound.patch" ) \
      || { echo "gst-plugins-bad vtdec H.264 reorder-bound patch failed to apply"; exit 1; }
    # vtenc registers an element per codec whether or not this machine's VideoToolbox
    # has an encoder for it, and the registry is what WebKit's scanner answers encoder support and
    # powerEfficient from: 10.9 has no HEVC encoder at all, and vtenc_h264_hw is registered on
    # machines with no hardware H.264 encoder. This registers each element only if a compression
    # session for its codec type, carrying its hardware-only requirement, can actually be created.
    # See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gst-plugins-bad-vtenc-hardware-encoder-probe.patch" \
        && patch -p1 < "$HERE/patches/gst-plugins-bad-vtenc-hardware-encoder-probe.patch" ) \
      || { echo "gst-plugins-bad vtenc encoder-probe patch failed to apply"; exit 1; }
    # The source template advertises the H.264 profiles vtenc maps to VideoToolbox.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gst-plugins-bad-vtenc-h264-profile-caps.patch" \
        && patch -p1 < "$HERE/patches/gst-plugins-bad-vtenc-h264-profile-caps.patch" ) \
      || { echo "gst-plugins-bad vtenc H.264 profile-caps patch failed to apply"; exit 1; }
    # H.264 output caps carry the encoded SPS colorimetry reported by h264parse.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gst-plugins-bad-vtenc-h264-output-colorimetry.patch" \
        && patch -p1 < "$HERE/patches/gst-plugins-bad-vtenc-h264-output-colorimetry.patch" ) \
      || { echo "gst-plugins-bad vtenc H.264 output-colorimetry patch failed to apply"; exit 1; }
    # vtenc's drain pauses its output task before the loop has taken every frame
    # VideoToolbox queued. See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gst-plugins-bad-vtenc-drain-queued-frames.patch" \
        && patch -p1 < "$HERE/patches/gst-plugins-bad-vtenc-drain-queued-frames.patch" ) \
      || { echo "gst-plugins-bad vtenc drain-queued-frames patch failed to apply"; exit 1; }
    # vtdec's drain pauses its output task before the loop has taken every frame
    # VideoToolbox queued. See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gst-plugins-bad-vtdec-drain-queued-frames.patch" \
        && patch -p1 < "$HERE/patches/gst-plugins-bad-vtdec-drain-queued-frames.patch" ) \
      || { echo "gst-plugins-bad vtdec drain-queued-frames patch failed to apply"; exit 1; }
    # vtenc answers GST_FLOW_ERROR for a frame VideoToolbox fails to encode. See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gst-plugins-bad-vtenc-encode-errors.patch" \
        && patch -p1 < "$HERE/patches/gst-plugins-bad-vtenc-encode-errors.patch" ) \
      || { echo "gst-plugins-bad vtenc encode-errors patch failed to apply"; exit 1; }
    ( cd "$d" && patch -p1 < "$HERE/patches/gst-plugins-bad-fdkaacenc-header-period.patch" ) \
      || { echo "gst-plugins-bad fdkaacenc header-period patch failed to apply"; exit 1; }
    # fdkaacdec: hand each frame its own samples past the decoder's output delay, run the decoder
    # without look-ahead post-processing, and honour GstAudioClippingMeta. See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gst-plugins-bad-fdkaacdec-output-delay-and-clipping.patch" \
        && patch -p1 < "$HERE/patches/gst-plugins-bad-fdkaacdec-output-delay-and-clipping.patch" ) \
      || { echo "gst-plugins-bad fdkaacdec output-delay patch failed to apply"; exit 1; }
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gst-plugins-bad-mpegtsmux-dedicated-pcr-header.patch" \
        && patch -p1 < "$HERE/patches/gst-plugins-bad-mpegtsmux-dedicated-pcr-header.patch" ) \
        || exit 1
    # Both transport muxers share the ATSC EAC3 stream mapping.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gst-plugins-bad-mpegtsmux-eac3.patch" \
        && patch -p1 < "$HERE/patches/gst-plugins-bad-mpegtsmux-eac3.patch" ) \
      || { echo "gst-plugins-bad EAC3 mux patch failed to apply"; exit 1; }
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gst-plugins-bad-atsc-rrt-fields.patch" \
        && patch -p1 < "$HERE/patches/gst-plugins-bad-atsc-rrt-fields.patch" ) \
      || { echo "gst-plugins-bad RRT fields patch failed to apply"; exit 1; }
    # Media HTTP requests use webkitwebsrc; libcurl is a WebCore networking dependency.
    # aes is disabled: WebKit uses hlsdemux2's EVP decryption and has no aesenc/aesdec caller. hls is
    # disabled: HLS plays through hlsdemux2 (gst-plugins-good). bz2 is disabled: bz2dec/bz2enc register at
    # rank none, so nothing autoplugs them, and WebKit builds no pipeline with them.
    ( cd "$d" && OBJCFLAGS="$OBJCFLAGS$OBJC_PRIVATE_CLASS_FLAGS" "$MESON" setup b --prefix="$STAGE" $GSTOPTS -Dintrospection=disabled -Dcurl=disabled \
        -Daes=disabled -Dhls=disabled -Ddash=disabled -Dsmoothstreaming=disabled -Dmxf=disabled -Dbz2=disabled \
        -Dpnm=disabled -Divfparse=disabled -Dmidi=disabled \
        -Dwebrtc=disabled -Dwebrtcdsp=disabled -Ddtls=disabled -Dsrtp=disabled -Dsctp=disabled \
        -Dapplemedia=enabled -Dfdkaac=enabled -Dwebp=disabled -Dorc=enabled ) || exit 1
    prepared "$d"
fi
( cd "$d" && "$MESON" compile -C b -j 2 \
  && "$MESON" install -C b ) || exit 1

echo "==== gst-plugins-ugly (x264) ===="
d=$(get https://gstreamer.freedesktop.org/src/gst-plugins-ugly/gst-plugins-ugly-$GST_VER.tar.xz gstugly) || exit 1
if prepare "$d"; then
    ( cd "$d" && "$MESON" setup b --prefix="$STAGE" \
        -Dbuildtype=release -Dtests=disabled -Ddoc=disabled -Dc_std=gnu11 \
        -Dauto_features=disabled -Dgpl=enabled -Dx264=enabled ) || exit 1
    prepared "$d"
fi
( cd "$d" && "$MESON" compile -C b -j 2 \
  && "$MESON" install -C b ) || exit 1

echo "==== gst-plugins-rs closedcaption 0.15.2 ===="
# WebCore converts in-band CEA-608 to WebVTT through cea608tott. The C closedcaption
# plugin alone does not provide it. Keep all Rust converters, without the optional
# native Cairo/Pango overlays: WebCore renders the resulting cues itself.
u=https://gitlab.freedesktop.org/gstreamer/gst-plugins-rs/-/archive/0.15.2/gst-plugins-rs-0.15.2.tar.gz
archive="$SRC/gst-plugins-rs-0.15.2.tar.gz"
[ -f "$archive" ] || fetch "$u" "$archive" || exit 1
d=$(get "$u" gstclosedcaption) || exit 1
if prepare "$d"; then
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gst-plugins-rs-closedcaption-optional-rendering.patch" \
        && patch -p1 < "$HERE/patches/gst-plugins-rs-closedcaption-optional-rendering.patch" ) \
      || { echo "gst-plugins-rs closedcaption rendering feature patch failed to apply"; exit 1; }
    prepared "$d"
fi
(
    bash "$REPO/AquaWebKitSupport/toolchain/scripts/build_rust.sh" || exit 1
    . "$REPO/AquaWebKitSupport/toolchain/scripts/rust-env.sh"
    export CARGO_TARGET_DIR="$d/target"
    # This release archive has no repository. Do not let plugin-version-helper
    # mistake the enclosing WebKit checkout for the plugin's source provenance.
    export GIT_CEILING_DIRECTORIES="$d"
    # Explicit-target flags apply to the plugin and rebuilt standard library. The
    # toolchain's Cargo wrapper supplies separate host-only runtime support.
    # Preserve upstream's panic=unwind release profile and its FFI panic guards.
    # target-cpu: the Core 2 instruction set 10.9 runs on, below rustc's default for this target.
    rust_flags=(
        -C target-cpu=core2
        -C "linker=$CC_BIN"
        -C link-arg=--no-default-config -C link-arg=-fuse-ld=lld
        -C link-arg=-isysroot -C "link-arg=$SDK"
        -C link-arg=-mmacosx-version-min=10.9
        -C "link-arg=-Wl,-force_load,$GAP_A"
        -C link-arg=-framework -C link-arg=CoreFoundation
        -C link-arg=-Wl,-headerpad_max_install_names
        -C link-arg=-Wl,-install_name,@rpath/libgstrsclosedcaption.dylib
    )
    CARGO_ENCODED_RUSTFLAGS=$(IFS=$'\037'; printf '%s' "${rust_flags[*]}")
    export CARGO_ENCODED_RUSTFLAGS
    cd "$d" || exit 1
    # The plugin crate alone takes link-dead-code: rustc then links it without -dead_strip, which
    # would drop the gap-archive members force_load brings in.
    "$CARGO" rustc --locked --release --lib -p gst-plugin-closedcaption \
        --no-default-features --target x86_64-apple-darwin \
        -Zbuild-std=std,panic_unwind -j 2 -- -C link-dead-code || exit 1
    cp -p "$CARGO_TARGET_DIR/x86_64-apple-darwin/release/libgstrsclosedcaption.dylib" \
        "$STAGE/lib/gstreamer-1.0/libgstrsclosedcaption.dylib" || exit 1
) || exit 1


echo "==== wk_pdf (hayro 0.9.0) ===="
# PDFDocumentImage's PDF parser and drawing: this port's crate over hayro-interpret
# (source/WebCore/platform/graphics/hayro), a C-interface dylib WebCore loads on first use. It builds
# with the closedcaption plugin's flags.
(
    bash "$REPO/AquaWebKitSupport/toolchain/scripts/build_rust.sh" || exit 1
    . "$REPO/AquaWebKitSupport/toolchain/scripts/rust-env.sh"
    export CARGO_TARGET_DIR="$SCRATCH/build-wk-pdf/target"
    rust_flags=(
        -C target-cpu=core2
        -C "linker=$CC_BIN"
        -C link-arg=--no-default-config -C link-arg=-fuse-ld=lld
        -C link-arg=-isysroot -C "link-arg=$SDK"
        -C link-arg=-mmacosx-version-min=10.9
        -C "link-arg=-Wl,-force_load,$GAP_A"
        -C link-arg=-framework -C link-arg=CoreFoundation
        -C link-arg=-Wl,-headerpad_max_install_names
        -C link-arg=-Wl,-install_name,@rpath/libwk_pdf.dylib
    )
    # rustc links a cdylib with -dead_strip, which drops the force-loaded members nothing in the crate
    # calls. Each archive symbol named as a root keeps the whole archive, as in every other carrier.
    while read -r s; do rust_flags+=(-C "link-arg=-Wl,-u,_$s"); done < "$GAP_SYMBOLS"
    CARGO_ENCODED_RUSTFLAGS=$(IFS=$'\037'; printf '%s' "${rust_flags[*]}")
    export CARGO_ENCODED_RUSTFLAGS
    cd "$REPO/AquaWebKitSupport/source/WebCore/platform/graphics/hayro" || exit 1
    "$CARGO" rustc --locked --release --lib --target x86_64-apple-darwin \
        -Zbuild-std=std,panic_unwind -j 2 || exit 1
    cp -p "$CARGO_TARGET_DIR/x86_64-apple-darwin/release/libwk_pdf.dylib" "$STAGE/lib/libwk_pdf.dylib" || exit 1
    cp -p wk_pdf.h "$STAGE/include/" || exit 1
) || exit 1

echo "==== FFmpeg 8.1.3 ===="
# Apple-framework codepaths stay off: decoding runs through FFmpeg's own codecs so
# behavior is identical on every 10.9 install. libdav1d supplies AV1 inside FFmpeg,
# surfaced as gst-libav's avdec_libdav1d (see the dav1d note above).
# FFmpeg's configure ignores the LDFLAGS environment, so the gap archive rides in
# --extra-ldflags here.
d=$(get https://ffmpeg.org/releases/ffmpeg-8.1.3.tar.xz ffmpeg) || exit 1
if prepare "$d"; then
    # The hevc decoder's VPS-extension parser answers the non-standard extension Apple's
    # VideoToolbox writes for HEVC-with-alpha with AVERROR_INVALIDDATA, which drops the VPS
    # and with it every frame of the stream. Upstream commit eedf8f0165fe keeps the already
    # parsed alpha-layer topology on that path, so both layers decode. See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/ffmpeg-hevc-alpha-videotoolbox-vps.patch" \
        && patch -p1 < "$HERE/patches/ffmpeg-hevc-alpha-videotoolbox-vps.patch" ) \
      || { echo "FFmpeg hevc-alpha VPS patch failed to apply"; exit 1; }
    # Only the components the port runs are built. Decoders: H.264, HEVC, MPEG-4 Part 2, MPEG-1/2
    # video (through mpeg2video), H.263, Sorenson Spark, Microsoft Video 1, AC-3, E-AC-3 and DTS,
    # which GStreamerRegistryScanner advertises (vtdec, ranked below them, is 10.9's VideoToolbox
    # for H.264 and MPEG-2, and nothing else decodes the rest); AAC for the streams
    # fdkaacdec's caps refuse (more than eight channels) and LOAS/LATM; ALAC for MediaRecorder's own
    # recordings; IMA4 ADPCM in QuickTime and Flash ADPCM in FLV, which qtdemux and flvdemux emit and
    # nothing else decodes; AV1 through libdav1d. libheif uses the HEVC parser. The UT Video encoder feeds
    # MediaRestreamCapture and the MP4 muxer MediaRecorderPrivateWriterMP4; both, like gst-libav,
    # read and write through their own I/O.
    ( cd "$d" && ./configure --cc="$CC" --prefix="$STAGE" --install-name-dir='@rpath' \
        --enable-shared --disable-static --disable-programs --disable-doc --disable-debug \
        --disable-audiotoolbox --disable-videotoolbox --disable-securetransport \
        --disable-iconv --disable-lzma --disable-sdl2 --disable-xlib --disable-coreimage \
        --disable-avdevice --disable-swresample --disable-swscale --disable-network \
        --disable-everything \
        --enable-decoder=aac,aac_latm,ac3,adpcm_ima_qt,adpcm_swf,alac,dca,eac3,flv,h263,h264,hevc,libdav1d,mpeg2video,mpeg4,msvideo1 \
        --enable-encoder=utvideo --enable-muxer=mp4 --enable-parser=hevc \
        --enable-libdav1d --enable-zlib \
        --x86asmexe="$NASM" \
        --extra-cflags="-mmacosx-version-min=10.9" \
        --extra-ldflags="$LDFLAGS" > /dev/null ) || exit 1
    prepared "$d"
fi
( cd "$d" && make -s -j2 > /dev/null && make -s install > /dev/null ) || exit 1

echo "==== libheif 1.23.5 ===="
# This port's HEIFImageDecoder (AquaWebKitSupport/source): HEIC/HEIF still images, which 10.9's
# ImageIO predates. The HEVC-coded items decode through FFmpeg's hevc decoder -- the one the media
# runtime already runs for HEVC video -- via libheif's FFmpeg backend compiled into libheif.a over the
# libavcodec above. Plugin loading is off, so no codec module is read from disk; the other backends,
# the encoders, the uncompressed and header-compression codecs and the tools are off too.
u=https://github.com/strukturag/libheif/releases/download/v1.23.5/libheif-1.23.5.tar.gz
if ! built libheif install/lib/libheif.a; then
    d=$(get "$u" libheif)
    # libheif's FFmpeg backend hands libavcodec packets without the input padding its HEVC parser
    # reads into. See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/libheif-ffmpeg-decoder-input-padding.patch" \
        && patch -p1 < "$HERE/patches/libheif-ffmpeg-decoder-input-padding.patch" ) \
      || { echo "libheif FFmpeg input-padding patch failed to apply"; exit 1; }
    ( cd "$d" && mkdir -p out && cd out \
      && "$CMAKE" -G Ninja -DCMAKE_MAKE_PROGRAM="$NINJA" \
           -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF \
           -DCMAKE_C_COMPILER="$CC_BIN" -DCMAKE_CXX_COMPILER="$CXX_BIN" \
           ${CCACHE:+-DCMAKE_C_COMPILER_LAUNCHER="$CCACHE" -DCMAKE_CXX_COMPILER_LAUNCHER="$CCACHE"} \
           -DCMAKE_AR="$AR" -DCMAKE_RANLIB="$RANLIB" \
           -DENABLE_PLUGIN_LOADING=OFF \
           -DWITH_FFMPEG_DECODER=ON -DWITH_FFMPEG_DECODER_PLUGIN=OFF -DFFMPEG_ROOT="$STAGE" \
           -DWITH_LIBDE265=OFF -DWITH_X265=OFF -DWITH_KVAZAAR=OFF -DWITH_UVG266=OFF \
           -DWITH_VVDEC=OFF -DWITH_VVENC=OFF -DWITH_X264=OFF -DWITH_OpenH264_DECODER=OFF \
           -DWITH_DAV1D=OFF -DWITH_AOM_DECODER=OFF -DWITH_AOM_ENCODER=OFF -DWITH_SvtEnc=OFF \
           -DWITH_RAV1E=OFF -DWITH_JPEG_DECODER=OFF -DWITH_JPEG_ENCODER=OFF \
           -DWITH_OpenJPEG_DECODER=OFF -DWITH_OpenJPEG_ENCODER=OFF -DWITH_OPENJPH_ENCODER=OFF \
           -DWITH_UNCOMPRESSED_CODEC=OFF -DWITH_WEBCODECS=OFF -DWITH_HEADER_COMPRESSION=OFF \
           -DWITH_LIBSHARPYUV=OFF -DCMAKE_DISABLE_FIND_PACKAGE_ZLIB=ON -DCMAKE_DISABLE_FIND_PACKAGE_Brotli=ON \
           -DCMAKE_DISABLE_FIND_PACKAGE_TIFF=ON -DCMAKE_DISABLE_FIND_PACKAGE_PNG=ON -DCMAKE_DISABLE_FIND_PACKAGE_JPEG=ON \
           -DWITH_EXAMPLES=OFF -DWITH_GDK_PIXBUF=OFF -DBUILD_TESTING=OFF -DBUILD_DOCUMENTATION=OFF \
           -DWITH_FUZZERS=OFF \
           -DCMAKE_INSTALL_PREFIX="$STAGE" -DCMAKE_INSTALL_LIBDIR=lib .. \
      && "$NINJA" -j2 heif \
      && "$CMAKE" --install . ) || exit 1
    finished libheif "$d"
fi

echo "==== gst-rtsp-server ===="
d=$(get https://gstreamer.freedesktop.org/src/gst-rtsp-server/gst-rtsp-server-$GST_VER.tar.xz gstrtspserver) || exit 1
if prepare "$d"; then
    ( cd "$d" && "$MESON" setup b --prefix="$STAGE" -Dbuildtype=release \
        -Dtests=disabled -Dexamples=disabled -Ddoc=disabled -Dintrospection=disabled ) || exit 1
    prepared "$d"
fi
( cd "$d" && "$MESON" compile -C b -j 2 && "$MESON" install -C b ) || exit 1

echo "==== gst-libav ===="
d=$(get https://gstreamer.freedesktop.org/src/gst-libav/gst-libav-$GST_VER.tar.xz gstlibav) || exit 1
if prepare "$d"; then
    # gst-libav skips FFmpeg's external-library ("lib*") decoders on the
    # premise that native GStreamer elements cover them; this runtime has no native AV1
    # decoder, so that rule would leave video/x-av1 with a parser and no decoder. The patch
    # admits the libdav1d wrapper (the dav1d built above, inside FFmpeg) as avdec_libdav1d.
    # See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gst-libav-register-libdav1d.patch" \
        && patch -p1 < "$HERE/patches/gst-libav-register-libdav1d.patch" ) \
      || { echo "gst-libav libdav1d patch failed to apply"; exit 1; }
    # avviddec installs no get_format callback, so avcodec_default_get_format() takes the
    # LAST software format FFmpeg offers -- for an HEVC stream with an alpha layer that is
    # the plain yuv420p, and the alpha layer is never decoded. The patch selects the first
    # software format, as the ffmpeg tool does. See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gst-libav-avviddec-select-first-software-format.patch" \
        && patch -p1 < "$HERE/patches/gst-libav-avviddec-select-first-software-format.patch" ) \
      || { echo "gst-libav get_format patch failed to apply"; exit 1; }
    # avviddec marks each incoming frame decode-only until get_buffer2 requests a buffer for
    # it, and clears that only inside get_buffer2. FFmpeg calls get_buffer2 only for decoders
    # allocating through ff_get_buffer, which libdav1d (no AV_CODEC_CAP_DR1, own dav1d pool) does
    # not, so avviddec's copy fallback supplies the buffer while finish_frame still drops every
    # AV1 frame. The patch clears the flag once that fallback has the buffer. See patches/README.md.
    ( cd "$d" && patch -p1 --dry-run < "$HERE/patches/gst-libav-avviddec-clear-decode-only-on-copied-output.patch" \
        && patch -p1 < "$HERE/patches/gst-libav-avviddec-clear-decode-only-on-copied-output.patch" ) \
      || { echo "gst-libav decode-only patch failed to apply"; exit 1; }
    ( cd "$d" && patch -p1 < "$HERE/patches/gst-libav-utvideo.patch" ) || exit 1
    # gst-libav's option set has no "examples"; it takes the shared options minus that one.
    ( cd "$d" && "$MESON" setup b --prefix="$STAGE" -Dbuildtype=release -Dtests=disabled \
        -Ddoc=disabled ) || exit 1
    prepared "$d"
fi
( cd "$d" && "$MESON" compile -C b -j 2 \
  && "$MESON" install -C b ) || exit 1

echo "==== layout-test Apache ===="
# Apache and its static dependencies use the host C headers and a private install prefix.
(
    export SDKROOT=/
    export CC="$CC_VANILLA" CXX="$CXX_VANILLA"
    export CFLAGS="-O2 -isysroot / -mmacosx-version-min=10.9"
    export CXXFLAGS="$CFLAGS" CPPFLAGS=""
    export LDFLAGS="-isysroot / -mmacosx-version-min=10.9"
    export PKG_CONFIG_PATH="$HTTPD_OPENSSL/lib/pkgconfig"
    export PKG_CONFIG_LIBDIR="$HTTPD_OPENSSL/lib/pkgconfig"

    d=$(get https://github.com/PhilipHazel/pcre2/releases/download/pcre2-10.42/pcre2-10.42.tar.bz2 httpd-pcre2)
    if prepare "$d"; then
        ( cd "$d" && ./configure --prefix="$HTTPD_STAGE" --disable-shared --enable-static ) || exit 1
        prepared "$d"
    fi
    ( cd "$d" && make -j2 && make install ) || exit 1

    d=$(get https://archive.apache.org/dist/httpd/httpd-2.4.68.tar.bz2 httpd)
    if prepare "$d"; then
        apr=$(get https://archive.apache.org/dist/apr/apr-1.7.6.tar.bz2 httpd-apr)
        apu=$(get https://archive.apache.org/dist/apr/apr-util-1.6.5.tar.bz2 httpd-apr-util)
        mv "$apr" "$d/srclib/apr"
        mv "$apu" "$d/srclib/apr-util"
        modules=$(awk '$1 == "LoadModule" && $2 != "mpm_prefork_module" { sub(/_module$/, "", $2); print $2 }' \
            "$HTTPD_CONFIG" | tr '\n' ' ')
        ( cd "$d" && ./configure --prefix="$HTTPD_STAGE" --with-included-apr \
            --disable-shared --enable-static --disable-util-dso --without-crypto --without-ldap \
            --without-pgsql --without-mysql --without-sqlite3 --without-sqlite2 --without-oracle --without-odbc \
            --with-expat=/usr --with-pcre="$HTTPD_STAGE/bin/pcre2-config" \
            --with-ssl="$HTTPD_OPENSSL" --enable-ssl-staticlib-deps \
            --with-mpm=prefork --enable-modules=none --enable-mods-static="$modules" --disable-so ) || exit 1
        prepared "$d"
    fi
    ( cd "$d" && make -j2 && make install ) || exit 1
) || exit 1


echo "==== collect into deps/build ===="
rm -f "$GAP_RELINK"
# Asked again immediately before the collect step replaces the tree those links read from.
_refuse_under_webkit_build
rm -f "$DEST/.recipes"
rm -rf "$DEST/include" "$DEST/lib" "$DEST/bin" "$DEST/libexec" "$DEST/share"
mkdir -p "$DEST/include" "$DEST/lib/gstreamer-1.0" "$DEST/bin" "$DEST/libexec/gstreamer-1.0" "$DEST/share/gstreamer-1.0"
# The element presets (x264enc's profile presets among them), in <prefix>/share beside lib, where a
# relocated libgstreamer reads them.
cp -Rp "$STAGE/share/gstreamer-1.0/presets" "$DEST/share/gstreamer-1.0/"
# GIO's module directory, beside libgio. On macOS GLib loads modules from <libgio's directory>/gio/modules
# when that directory exists (get_gio_module_dir), and from the configured prefix otherwise. No module
# ships, so it stays empty.
mkdir -p "$DEST/lib/gio/modules"
cp -p "$HTTPD_STAGE/bin/httpd" "$DEST/bin/"
echo "bin/httpd" >> "$GAP_UNLINKED"
# The Darwin configuration's modules are built into this Apache executable.
# Keep-alive occupies prefork workers; reserve six for concurrent host connections.
awk '
    $1 == "StartServers" || $1 == "MinSpareServers" { $2 = 6 }
    $1 == "MaxSpareServers" { $2 = 12 }
    $1 != "LoadModule"
' "$HTTPD_CONFIG" > "$DEST/httpd.conf"
# headers (WebKit's own link deps + the GStreamer/GLib trees WebCore compiles against).
# -p carries each staged file's mtime across, and mtime is what ninja compares: the staged
# tree only restamps a header when its package actually rebuilds, so a rerun that changes
# nothing leaves every WebKit object valid.
cp -Rp "$STAGE/include/unicode"    "$DEST/include/"
cp -p "$STAGE/include/gpg-error.h"   "$DEST/include/"
cp -p "$STAGE/include/gcrypt.h"      "$DEST/include/"
cp -p "$STAGE/include/libtasn1.h"    "$DEST/include/"
cp -p "$STAGE/include/libpsl.h"      "$DEST/include/"
cp -Rp "$STAGE/include/brotli"     "$DEST/include/"
cp -p "$STAGE/include/zstd.h" "$STAGE/include/zstd_errors.h" "$DEST/include/"
cp -p "$STAGE/include/zlib.h" "$STAGE/include/zconf.h" "$DEST/include/"
cp -p "$STAGE/include/wk_pdf.h" "$DEST/include/"
cp -Rp "$STAGE/include/woff2"      "$DEST/include/"
cp -p "$STAGE/include/opentype-sanitiser.h" "$DEST/include/"
cp -Rp "$STAGE/include/webp"       "$DEST/include/"
cp -Rp "$STAGE/include/avif"       "$DEST/include/"
cp -Rp "$STAGE/include/jxl"        "$DEST/include/"
cp -Rp "$STAGE/include/libheif"    "$DEST/include/"
# libjpeg-turbo, lcms2 and libtiff all install flat headers at the include root, which is where
# JPEGImageDecoder's <jpeglib.h>, LCMSUniquePtr.h's <lcms2.h> and TIFFImageDecoder's <tiffio.h>
# look for them. jpeglib.h includes jconfig.h and jmorecfg.h; jerror.h comes with the decoder's
# error handler. tiffio.h includes tiffvers.h and tiffconf.h.
cp -p "$STAGE/include/jpeglib.h" "$STAGE/include/jconfig.h" "$STAGE/include/jmorecfg.h" \
      "$STAGE/include/jerror.h" "$DEST/include/"
cp -p "$STAGE/include/lcms2.h" "$STAGE/include/lcms2_plugin.h" "$DEST/include/"
cp -p "$STAGE/include/tiffio.h" "$STAGE/include/tiff.h" "$STAGE/include/tiffvers.h" \
      "$STAGE/include/tiffconf.h" "$DEST/include/"
# libpng installs its headers at the include root and again under libpng16/; PNGImageDecoder
# includes <png.h>, and png.h includes pngconf.h, which includes pnglibconf.h.
cp -p "$STAGE/include/png.h" "$STAGE/include/pngconf.h" "$STAGE/include/pnglibconf.h" "$DEST/include/"
# libxml2 headers: WebCore compiles against these. OptionsMac.cmake points
# LIBXML2_INCLUDE_DIR here so the headers match the dylib deployed alongside them.
cp -Rp "$STAGE/include/libxml2"    "$DEST/include/"
# libxslt headers, from the same build and for the same reason: WebCore compiles its XSLT against these
# rather than the SDK's, so the declarations match the dylib deployed beside them.
cp -Rp "$STAGE/include/libxslt"    "$DEST/include/"
[ -d "$STAGE/include/libexslt" ] && cp -Rp "$STAGE/include/libexslt" "$DEST/include/"
cp -p "$STAGE/include/sqlite3.h" "$STAGE/include/sqlite3ext.h" "$DEST/include/"
for inc in glib-2.0 gio-unix-2.0 gstreamer-1.0 orc-0.4 openssl nghttp2 curl; do
  [ -d "$STAGE/include/$inc" ] && cp -Rp "$STAGE/include/$inc" "$DEST/include/"
done
# FFmpeg headers: WebCore's MediaRecorder MP4 writer (MediaRecorderPrivateWriterMP4.cpp) compiles
# against libavformat's ISO base media muxer, beside the three dylibs the media runtime already
# deploys for gst-libav.
for inc in libavformat libavcodec libavutil; do
  cp -Rp "$STAGE/include/$inc" "$DEST/include/" || exit 1
done
mkdir -p "$DEST/lib/glib-2.0/include"
cp -p "$STAGE/lib/glib-2.0/include/glibconfig.h" "$DEST/lib/glib-2.0/include/"
# static libs
for l in libgpg-error.a libgcrypt.a libtasn1.a \
         libbrotlicommon.a libbrotlidec.a libbrotlienc.a libwoff2dec.a \
         libwebp.a libwebpdemux.a libsharpyuv.a libavif.a libyuv.a libpng16.a \
         libjpeg.a liblcms2.a libtiff.a libots.a libheif.a libjxl_dec.a libhwy.a; do
  cp -p "$STAGE/lib/$l" "$DEST/lib/"
done

# Nothing here links 10.9's /usr/lib/libc++.1.dylib: it predates the C++17 symbols this C++
# needs, and one process must not carry two C++ runtimes. Every C++ link here and WebKit's resolve
# @rpath/libc++.1.dylib and friends against the LLVM runtimes build above, so a loaded WebKit and its
# media stack share one copy. The pair stages here so the collect loop deploys it next to them and the runtime is
# self-contained -- the deployed set loads with the toolchain directory absent. The UNWINDER is not
# copied: a process must have exactly one _Unwind_* implementation and system frames
# always drive /usr/lib/system/libunwind.dylib, so every @rpath/libunwind.1.dylib
# reference is bound to the system unwinder instead (fixed up in the collect loop;
# AquaWebKitSupport/scripts/stage-frameworks.sh enforces the same rule when it stages the tree).
for cxxlib in libc++ libc++abi; do
  cp "$SCRATCH/build-llvm-runtimes/out/lib/$cxxlib.1.0.dylib" "$STAGE/lib/$cxxlib.1.dylib" || exit 1
done

# Shared dylibs: each real file deploys UNDER ITS MAJORED INSTALL-NAME BASENAME (the
# name every dependent's LC_LOAD_DYLIB references), with the original file name and
# the staged dev-name symlinks pointing at it. Every install name, inter-library
# reference and rpath is @rpath / @loader_path relative so the deployed runtime is
# relocatable; absolute build-machine rpaths get stripped.
normalize() {  # normalize <file> <rpath-to-libdir>: @rpath deps, strip abs rpaths, add LC_RPATH
  local f="$1" rp="$2" dep r
  # staged-prefix dependencies -> @rpath/<install-name basename>
  "$CCTOOLS/otool" -L "$f" | awk 'NR>1 {print $1}' | { grep "^$STAGE/lib/" || true; } | while read -r dep; do
    "$INT" -change "$dep" "@rpath/$(basename "$dep")" "$f" || exit 1
  done
  # a stray system-libc++ reference repoints onto the deployed toolchain copy (the
  # 10.9 system libc++ lacks the modern C++ runtime symbols; the deployed copy is a
  # superset, so non-C++17 users keep working too)
  # NB: grep writes to /dev/null instead of -q throughout this script -- -q exits at
  # first match, the upstream otool then dies of SIGPIPE, and pipefail turns that
  # into a spurious failure status.
  if "$CCTOOLS/otool" -L "$f" | grep '/usr/lib/libc++\.1\.dylib' > /dev/null; then
    "$INT" -change /usr/lib/libc++.1.dylib "@rpath/libc++.1.dylib" "$f" || exit 1
  fi
  if "$CCTOOLS/otool" -L "$f" | grep '/usr/lib/libc++abi\.dylib' > /dev/null; then
    "$INT" -change /usr/lib/libc++abi.dylib "@rpath/libc++abi.1.dylib" "$f" || exit 1
  fi
  # single-unwinder rule (see the C++ runtime staging comment above): the toolchain's
  # The C++ link set links @rpath/libunwind.1.dylib; bind it to the system unwinder.
  if "$CCTOOLS/otool" -L "$f" | grep '@rpath/libunwind\.1\.dylib' > /dev/null; then
    "$INT" -change @rpath/libunwind.1.dylib /usr/lib/system/libunwind.dylib "$f" || exit 1
  fi
  # drop every absolute LC_RPATH (staged libdir, toolchain libdir) so nothing points
  # off-tree.
  "$CCTOOLS/otool" -l "$f" | awk '/LC_RPATH/{g=1} g&&/ path /{print $2; g=0}' | { grep "^/" || true; } | while read -r r; do
    "$INT" -delete_rpath "$r" "$f" || exit 1
  done
  # each binary resolves its sibling @rpath dependencies from its own location at
  # load time (WebCore dlopens these by absolute path, so nothing above them supplies
  # an rpath).
  if ! "$CCTOOLS/otool" -l "$f" | awk '/LC_RPATH/{g=1} g&&/ path /{print $2; g=0}' | grep -x -F "$rp" > /dev/null; then
    "$INT" -add_rpath "$rp" "$f" || exit 1
  fi
}
collect_dylib() {  # collect_dylib <staged-real-file> <dest-dir> <rpath-to-libdir>
  local f="$1" destdir="$2" rp="$3" id idbase filebase out
  # The canonical deployed name is the basename of the STAGED install name -- read
  # here, BEFORE the -id rewrite below replaces it. (Reading it from the copy after
  # the rewrite yields the file name instead of the majored name, the majored name
  # then never exists in the deployed tree, and every dependent -- gst-libav on
  # libavcodec.62.dylib first among them -- fails to load.)
  id=$("$CCTOOLS/otool" -D "$f" | tail -1)
  idbase=$(basename "$id"); filebase=$(basename "$f")
  case "$idbase" in *.dylib) : ;; *) idbase="$filebase" ;; esac
  out="$destdir/$idbase"
  cp "$f" "$out"
  "$INT" -id "@rpath/$idbase" "$out" || exit 1
  normalize "$out" "$rp"
  # the original on-disk name (e.g. libavcodec.62.28.102.dylib) aliases the canonical
  # majored name
  if [ "$filebase" != "$idbase" ]; then ln -sf "$idbase" "$destdir/$filebase"; fi
}
collect_tool() {  # collect_tool <staged-executable>: deploy into DEST/bin, wired to ../lib
  local f="$1" out="$DEST/bin/$(basename "$1")"
  cp "$f" "$out"
  normalize "$out" "@executable_path/../lib"
}
for f in "$STAGE"/lib/*.dylib; do
  [ -L "$f" ] && continue
  collect_dylib "$f" "$DEST/lib" "@loader_path/../lib"
done
for f in "$STAGE"/lib/gstreamer-1.0/*.dylib; do
  [ -L "$f" ] && continue
  collect_dylib "$f" "$DEST/lib/gstreamer-1.0" "@loader_path/../../lib"
done
# Alias symlinks reproduce the STAGED symlink structure (dev names like
# libgstreamer-1.0.dylib, majored aliases like libogg.0.dylib), each retargeted at
# the canonical deployed name of its ultimate target. Deriving these from the staged
# tree -- rather than pattern-editing version suffixes -- keeps multi-dotted names
# (libgstreamer-1.0.0.dylib) correct.
for l in "$STAGE"/lib/*.dylib; do
  [ -L "$l" ] || continue
  base=$(basename "$l"); real="$l"; n=0
  while [ -L "$real" ] && [ $n -lt 8 ]; do
    tgt=$(readlink "$real")
    case "$tgt" in /*) real="$tgt" ;; *) real="$(dirname "$real")/$tgt" ;; esac
    n=$((n+1))
  done
  [ -f "$real" ] || continue
  cname=$(basename "$("$CCTOOLS/otool" -D "$real" | tail -1)")
  case "$cname" in *.dylib) : ;; *) cname=$(basename "$real") ;; esac
  if [ "$base" != "$cname" ] && [ ! -e "$DEST/lib/$base" ]; then
    ln -sf "$cname" "$DEST/lib/$base"
  fi
done
# gst-inspect-1.0 and gst-launch-1.0, for running pipelines against the deployed runtime, and the
# plugin scanner they fork, where the relocated libgstreamer looks for it: libexec/gstreamer-1.0 beside lib.
for t in gst-inspect-1.0 gst-launch-1.0; do
  collect_tool "$STAGE/bin/$t"
done
cp "$STAGE/libexec/gstreamer-1.0/gst-plugin-scanner" "$DEST/libexec/gstreamer-1.0/"
normalize "$DEST/libexec/gstreamer-1.0/gst-plugin-scanner" "@executable_path/../../lib"

collect_tool "$STAGE/libexec/curl"

echo "==== Widevine CDM interface ===="
# Headers only. The module itself is Google's own Widevine CDM, which is not redistributable and
# which WebKit downloads and installs at runtime
# (AquaWebKitSupport/source/WebCore/platform/graphics/gstreamer/eme/WidevineCdmInstaller.h);
# what is needed at build time is the Chromium interface it implements and WebCore's CDMWidevine.cpp
# hosts, taken from the repository Chromium keeps it in and pinned to one revision. Googlesource
# serves a file base64-encoded.
CDM_API_REV=d6c4e1ea4c8fc3dcd98ac3ab5a981f63067223a4
mkdir -p "$DEST/include/cdm"
for h in content_decryption_module.h content_decryption_module_export.h content_decryption_module_ext.h; do
  f="$SRC/cdm-$CDM_API_REV-$h"
  if [ ! -f "$f" ]; then
    echo "download $h" >&2
    fetch "https://chromium.googlesource.com/chromium/cdm/+/$CDM_API_REV/$h?format=TEXT" "$f.b64" || exit 1
    /usr/bin/base64 -D -i "$f.b64" -o "$f" || exit 1
    rm -f "$f.b64"
  fi
  cp "$f" "$DEST/include/cdm/$h" || exit 1
done
# The Chromium license the headers name, and the Chromium code WebKit's ANGLE and libwebrtc carry,
# from Chromium's source at a pinned tag (scripts/generate-legal.py reads it here).
CHROMIUM_LICENSE_TAG=130.0.6723.0
f="$SRC/chromium-$CHROMIUM_LICENSE_TAG-LICENSE"
if [ ! -f "$f" ]; then
  echo "download Chromium LICENSE" >&2
  fetch "https://chromium.googlesource.com/chromium/src/+/refs/tags/$CHROMIUM_LICENSE_TAG/LICENSE?format=TEXT" "$f.b64" || exit 1
  /usr/bin/base64 -D -i "$f.b64" -o "$f" || exit 1
  rm -f "$f.b64"
fi
echo "  cdm interface headers at $CDM_API_REV"

echo "==== Readability ===="
# Mozilla's article extractor (Firefox Reader View), JavaScript that WebKit embeds: the document
# Safari 7's Reader article finder runs against is built from what it extracts
# (AquaWebKitSupport/source/WebCore/page/SafariReaderMozillaReadability.cpp).
# The npm release.
READABILITY_VERSION=0.6.0
f="$SRC/readability-$READABILITY_VERSION.tgz"
if [ ! -f "$f" ]; then
  echo "download readability-$READABILITY_VERSION.tgz" >&2
  fetch "https://registry.npmjs.org/@mozilla/readability/-/readability-$READABILITY_VERSION.tgz" "$f" || exit 1
fi
rm -rf "$DEST/include/readability" "$SRC/readability-$READABILITY_VERSION"
mkdir -p "$DEST/include/readability" "$SRC/readability-$READABILITY_VERSION"
tar -xzf "$f" -C "$SRC/readability-$READABILITY_VERSION" || exit 1
cp "$SRC/readability-$READABILITY_VERSION/package/Readability.js" "$DEST/include/readability/Readability.js" || exit 1
cp "$SRC/readability-$READABILITY_VERSION/package/Readability-readerable.js" "$DEST/include/readability/ReadabilityReaderable.js" || exit 1
cp "$SRC/readability-$READABILITY_VERSION/package/LICENSE.md" "$DEST/include/readability/LICENSE.md" || exit 1
echo "  readability $READABILITY_VERSION"

echo "==== Firefox Readerable ===="
# Firefox's Reader View availability test: the Readerable object that, in Firefox, decides with
# Readability's isProbablyReaderable whether a page gets the Reader View button (no button for a
# site's front page or for the hosts it lists). WebKit embeds it beside Readability. A single
# script from Mozilla's Firefox repository, pinned to the commit that last changed it.
FIREFOX_READERABLE_COMMIT=6be5ec2fff811284b3ed164cf7ae944a26341869
f="$SRC/firefox-Readerable-$FIREFOX_READERABLE_COMMIT.js"
if [ ! -f "$f" ]; then
  echo "download Readerable.js" >&2
  fetch "https://raw.githubusercontent.com/mozilla-firefox/firefox/$FIREFOX_READERABLE_COMMIT/toolkit/components/reader/Readerable.js" "$f" || exit 1
fi
cp "$f" "$DEST/include/readability/FirefoxReaderable.js" || exit 1
echo "  firefox Readerable.js at $FIREFOX_READERABLE_COMMIT"

echo "==== license texts ===="
# License texts scripts/generate-legal.py reads here beside the trees': the SPDX license list's text
# of each standard license a notice or license file names whose text its section lacks (MPL 2.0 is
# Readerable.js's, Apache 2.0 Readability's), and of each GNU license one offers or states whose text
# its library lacks (its GNU_TEXTS), and the license files of the projects whose code WebKit's own
# files carry (its UPSTREAM_TEXTS), each at a pinned release.
SPDX_RELEASE=v3.24.0
SPDX_TEXTS="MPL-2.0 Apache-2.0 PSF-2.0 BSD-3-Clause GPL-2.0-only"
for id in $SPDX_TEXTS; do
  f="$SRC/spdx-$SPDX_RELEASE-$id.txt"
  if [ ! -f "$f" ]; then
    echo "download $id.txt" >&2
    fetch "https://raw.githubusercontent.com/spdx/license-list-data/$SPDX_RELEASE/text/$id.txt" "$f" || exit 1
  fi
done
V8_LICENSE_TAG=13.0.245.9
f="$SRC/v8-$V8_LICENSE_TAG-LICENSE"
if [ ! -f "$f" ]; then
  echo "download V8 LICENSE" >&2
  fetch "https://chromium.googlesource.com/v8/v8/+/refs/tags/$V8_LICENSE_TAG/LICENSE?format=TEXT" "$f.b64" || exit 1
  /usr/bin/base64 -D -i "$f.b64" -o "$f" || exit 1
  rm -f "$f.b64"
fi
DART_LICENSE_TAG=3.5.0
f="$SRC/dart-$DART_LICENSE_TAG-LICENSE"
if [ ! -f "$f" ]; then
  echo "download Dart LICENSE" >&2
  fetch "https://raw.githubusercontent.com/dart-lang/sdk/$DART_LICENSE_TAG/LICENSE" "$f" || exit 1
fi
GO_LICENSE_TAG=go1.23.0
f="$SRC/go-$GO_LICENSE_TAG-LICENSE"
if [ ! -f "$f" ]; then
  echo "download Go LICENSE" >&2
  fetch "https://raw.githubusercontent.com/golang/go/$GO_LICENSE_TAG/LICENSE" "$f" || exit 1
fi
echo "  spdx $SPDX_RELEASE ($SPDX_TEXTS), v8 $V8_LICENSE_TAG, dart $DART_LICENSE_TAG, go $GO_LICENSE_TAG"

echo "==== Objective-C class names ===="
# Every Objective-C class a deployed library defines carries the AquaWebKit_ prefix OBJC_PRIVATE_CLASSES
# gives it.
unprefixed=$(set -e; for f in "$DEST"/lib/*.dylib "$DEST"/lib/gstreamer-1.0/*.dylib; do
    "$NMBIN" -U "$f" | awk -v f="${f#"$DEST"/}" '$NF ~ /^_OBJC_CLASS_\$_/ {
        n = $NF; sub(/^_OBJC_CLASS_\$_/, "", n); if (n !~ /^AquaWebKit_/) print "  " f ": " n }'
done) || exit 1
if [ -n "$unprefixed" ]; then
    echo "FATAL: Objective-C classes missing from OBJC_PRIVATE_CLASSES:" >&2
    echo "$unprefixed" >&2
    exit 1
fi

echo "==== undefined references ===="
# Every undefined symbol in every deployed Mach-O must resolve on this 10.9 host, asked of the library
# its own two-level import record names (dlsym follows umbrella reexports). A weak import nothing
# provides binds NULL and must be on WEAK_ALLOWED, each entry unreachable on this OS:
#   ___darwin_check_fd_set_overflow  the modern SDK's FD_SET() tests the weak symbol's address first
#   _VTRegisterSupplementalVideoDecoderIfAvailable  applemedia calls it under
#                                    __builtin_available(macOS 11.0) and dlsyms it otherwise
WEAK_ALLOWED="___darwin_check_fd_set_overflow _VTRegisterSupplementalVideoDecoderIfAvailable"
UND="$RUN/undefined"; mkdir -p "$UND"
# stdin: "<symbol>\t<library path>" per line; stdout: the pairs that library does not provide, and an
# OPEN-FAILED line per library that does not load.
cat > "$UND/dlsym_probe.c" <<'EOF'
#include <dlfcn.h>
#include <stdio.h>
#include <string.h>
#define MAXLIBS 1024
int main(void) {
    static char *paths[MAXLIBS]; static void *handles[MAXLIBS]; static int nlibs;
    char line[8192];
    while (fgets(line, sizeof line, stdin)) {
        size_t n = strlen(line);
        while (n && (line[n-1] == '\n' || line[n-1] == '\r')) line[--n] = 0;
        char *tab = strchr(line, '\t');
        if (!tab) continue;
        *tab = 0;
        const char *sym = line, *path = tab + 1;
        int i, slot = -1;
        for (i = 0; i < nlibs; i++) if (!strcmp(paths[i], path)) { slot = i; break; }
        if (slot < 0) {
            if (nlibs >= MAXLIBS) { printf("TOO-MANY-LIBS\t%s\n", path); continue; }
            void *h = dlopen(path, RTLD_LAZY);
            if (!h) printf("OPEN-FAILED\t%s\n", path);
            paths[nlibs] = strdup(path); handles[nlibs] = h; slot = nlibs++;
        }
        if (handles[slot] && !dlsym(handles[slot], sym[0] == '_' ? sym + 1 : sym))
            printf("%s\t%s\n", sym, path);
    }
    return 0;
}
EOF
"$CC_VANILLA" -O2 -mmacosx-version-min=10.9 -o "$UND/dlsym_probe" "$UND/dlsym_probe.c" || exit 1
: > "$UND/strong"; : > "$UND/weak"; : > "$UND/unattributed"
for f in "$DEST"/lib/*.dylib "$DEST"/lib/gstreamer-1.0/*.dylib "$DEST"/bin/* "$DEST"/libexec/gstreamer-1.0/*; do
  [ -L "$f" ] || [ ! -f "$f" ] && continue
  # "(from X)" names the library the symbol binds against; X is its install-name leaf minus the
  # version tail. dyld_stub_binder is libdyld's lazy-binding glue and has no C name to dlsym.
  "$CCTOOLS/otool" -l "$f" | awk '$1=="cmd"{t=$2}
    $1=="name" && (t=="LC_LOAD_DYLIB"||t=="LC_LOAD_WEAK_DYLIB"||t=="LC_REEXPORT_DYLIB"){print $2}' \
    | while read -r dep; do
        path="$dep"
        case "$dep" in @rpath/*) r="${dep#@rpath/}"
          if [ -e "$DEST/lib/$r" ]; then path="$DEST/lib/$r"; else path="$DEST/lib/gstreamer-1.0/$r"; fi;; esac
        printf '%s\t%s\n' "${dep##*/}" "$path"
      done > "$UND/deps"
  "$NMBIN" -m -arch x86_64 "$f" | awk -v UNATTR="$UND/unattributed.part" -v WEAK="$UND/weak.part" \
      -v STRONG="$UND/strong.part" '
    FILENAME == ARGV[1] { split($0, d, "\t"); names[++n] = d[1]; paths[n] = d[2]; next }
    /\(undefined\)/ {
      from = "-"
      if (match($0, /\(from [^)]*\)/)) from = substr($0, RSTART + 6, RLENGTH - 7)
      line = $0; sub(/ \(from [^)]*\)[^)]*$/, "", line)
      k = split(line, a, " "); sym = ""
      for (i = 1; i < k; ++i) if (a[i] == "external") { sym = a[i + 1]; break }
      if (sym == "dyld_stub_binder") next
      path = "-"
      if (from != "-") for (i = 1; i <= n; ++i) if (names[i] == from || index(names[i], from ".") == 1) { path = paths[i]; break }
      if (path == "-") { print sym > UNATTR; next }
      print sym "\t" path > (index($0, " weak ") ? WEAK : STRONG)
    }' "$UND/deps" -
  for k in strong weak unattributed; do [ -f "$UND/$k.part" ] && cat "$UND/$k.part" >> "$UND/$k"; rm -f "$UND/$k.part"; done
done
sort -u "$UND/strong" | "$UND/dlsym_probe" | sort -u > "$UND/strong-missing"
sort -u "$UND/weak" | "$UND/dlsym_probe" | sort -u \
  | awk -F'\t' -v allowed="$WEAK_ALLOWED" 'BEGIN { n = split(allowed, a, " "); for (i = 1; i <= n; ++i) ok[a[i]] = 1 } !ok[$1]' \
  > "$UND/weak-missing"
sort -u -o "$UND/unattributed" "$UND/unattributed"
if [ -s "$UND/strong-missing" ] || [ -s "$UND/weak-missing" ] || [ -s "$UND/unattributed" ]; then
  [ -s "$UND/strong-missing" ] && { echo "  strong undefined symbols their own library does not provide on 10.9:"; sed 's/^/    /' "$UND/strong-missing"; }
  [ -s "$UND/weak-missing" ] && { echo "  weak imports that bind NULL on 10.9 and are not allow-listed:"; sed 's/^/    /' "$UND/weak-missing"; }
  [ -s "$UND/unattributed" ] && { echo "  undefined symbols with no resolvable source library:"; sed 's/^/    /' "$UND/unattributed"; }
  echo "  FAIL: the deployed runtime has unresolved references on 10.9"
  exit 1
fi
echo "  ok: every undefined reference in the deployed runtime resolves on 10.9"

echo "==== system zlib and bzip2 ===="
# Every library and tool deps/build deploys takes zlib and bzip2 from the copies built above.
SYSTEM_COMPRESSION="$RUN/system-compression"; : > "$SYSTEM_COMPRESSION"
for f in "$DEST"/lib/*.dylib "$DEST"/lib/gstreamer-1.0/*.dylib "$DEST"/bin/* "$DEST"/libexec/gstreamer-1.0/*; do
  [ -L "$f" ] || [ ! -f "$f" ] && continue
  "$CCTOOLS/otool" -L "$f" | awk -v f="${f#$DEST/}" \
    'NR > 1 && $1 ~ /^\/usr\/lib\/lib(z|bz2)\./ { print "    " f ": " $1 }' >> "$SYSTEM_COMPRESSION"
done
if [ -s "$SYSTEM_COMPRESSION" ]; then
  cat "$SYSTEM_COMPRESSION"
  echo "  FAIL: these deployed images load the system zlib or bzip2"
  exit 1
fi
echo "  ok: no deployed image loads the system zlib or bzip2"

echo "==== gap archive manifest ===="
cp "$GAP_MANIFEST"  "$DEST/gap-sources.sha256" || exit 1
cp "$GAP_SYMBOLS"   "$DEST/gap-symbols.txt"    || exit 1
cp "$GAP_LITERALS"  "$DEST/gap-literals.txt"   || exit 1
cp "$GAP_BUILDINFO" "$DEST/gap-buildinfo.txt"  || exit 1
cp "$GAP_UNLINKED"  "$DEST/gap-unlinked.txt"   || exit 1
echo "  $(wc -l < "$DEST/gap-sources.sha256" | tr -d ' ') source files, $(wc -l < "$DEST/gap-symbols.txt" | tr -d ' ') defined symbols, $(wc -l < "$DEST/gap-literals.txt" | tr -d ' ') literals, $(wc -l < "$DEST/gap-unlinked.txt" | tr -d ' ') outside its reach"

echo "==== done. deps/build: ===="
# The key of the recipes this run started from: a script or patch edited since then leaves
# deps/build behind them, and --check-recipes says so.
printf '%s\n' "$RECIPES_KEY" > "$DEST/.recipes"
ls "$DEST/lib" | head -40; ls "$DEST/lib/gstreamer-1.0" | wc -l
echo "  build tree: $(du -sh "$SCRATCH" | awk '{ print $1 }') at $SCRATCH, $(df -h / | awk 'NR == 2 { print $4 }') free on /"
