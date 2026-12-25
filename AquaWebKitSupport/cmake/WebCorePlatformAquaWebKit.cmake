# Every backport change to WebCore's Mac CMake configuration.
#
# Source/WebCore/PlatformMac.cmake is kept BYTE-UPSTREAM and ends with a single `include()` of this
# file. Keeping the divergence here instead of in upstream's file means an upstream merge of
# PlatformMac.cmake never conflicts, and everything this port changes is visible in one place.
#
# This file is included at the END of upstream's PlatformMac.cmake, which is itself included from
# Source/WebCore/CMakeLists.txt:2730 -- before most of the lists are consumed
# (CSS_VALUE_PLATFORM_DEFINES at :2837, WebCore_USER_AGENT_SCRIPTS at :2864, GENERATE_BINDINGS at
# :2906, the WebCore target later still). So appending to, removing from, and re-setting those
# variables here all take effect. WebCore_NON_SVG_IDL_FILES is the exception: :2094 has already
# folded it into WebCore_IDL_FILES, which is the list an IDL has to be added to from here.

# The Aqua WebKit staging pipeline assembles unsigned bundles and rewrites their Mach-O load commands.
set(WebCore_POST_BUILD_COMMAND "")

# WebCoreCALayerExtras.mm reaches DynamicContentScalingTypes.h by its bare name, which the Xcode Mac
# build resolves from its source-wide header search and this CMake build resolves only from the
# directories listed here.
list(APPEND WebCore_PRIVATE_INCLUDE_DIRECTORIES
    "${WEBCORE_DIR}/platform/graphics/re"
)

# libwebrtc/CMakeLists.txt is the GTK and WPE ports' CMake, and puts libwebrtc in WebCore_LIBRARIES,
# which propagates a hard load command to everything that links WebCore -- WebKitLegacy included, which
# references nothing in it. The Cocoa build links it weakly and only where its symbols are used:
# WebCore.xcconfig and WebKit.xcconfig each pass -weak-lwebrtc.
list(REMOVE_ITEM WebCore_LIBRARIES webrtc)

# Upstream's Mac CMake links the Quartz umbrella, which loads QuartzComposer, ImageKit, QuickLookUI,
# QuartzFilters and PDFKit into every process that links WebCore. The Cocoa build links none of it:
# WebCore soft-links PDFKit and QuickLookUI out of the umbrella when it first uses them.
list(REMOVE_ITEM WebCore_LIBRARIES ${QUARTZ_LIBRARY})

# The imported LibXslt target pairs with vendored libxml2; the SDK weak lookup selects system libxslt.
macro(_AQUAWEBKIT_FINALIZE_WEBCORE_TARGET _target)
    get_target_property(_aquawebkit_webcore_link_options ${_target} LINK_OPTIONS)
    list(REMOVE_ITEM _aquawebkit_webcore_link_options "LINKER:-weak-lxslt")
    set_property(TARGET ${_target} PROPERTY LINK_OPTIONS "${_aquawebkit_webcore_link_options}")
    set_target_properties(${_target} PROPERTIES
        LINKER_LANGUAGE CXX
        LINK_FLAGS "-fuse-ld=lld -undefined dynamic_lookup -weak_framework Metal -umbrella WebKit -allowable_client WebCoreTestSupport -allowable_client WebKit2 -allowable_client WebKitLegacy -allowable_client DumpRenderTree -allowable_client WebKitTestRunner -allowable_client TestRunnerInjectedBundle -allowable_client TestWebCore -allowable_client TestWebKit -allowable_client TestWebKitAPI -allowable_client TestWebKitLegacy -allowable_client WebClipPageBundle -allowable_client WebClip")
    _AQUAWEBKIT_LINK_LIBWEBRTC(${_target})

    if (EXISTS "${WEBCORE_DIR}/platform/audio/resources/Composite.wav")
        add_custom_command(TARGET ${_target} POST_BUILD
            COMMAND ${CMAKE_COMMAND} -E make_directory "$<TARGET_FILE_DIR:${_target}>/Resources/audio"
            COMMAND ${CMAKE_COMMAND} -E copy_if_different
                "${WEBCORE_DIR}/platform/audio/resources/Composite.wav"
                "$<TARGET_FILE_DIR:${_target}>/Resources/audio/Composite.wav"
            VERBATIM)
    endif ()

    # WEB_UI_STRING looks its strings up in the WebCore bundle (copyLocalizedString ->
    # CFBundleCopyLocalizedString) and answers "localized string not found" where the table is absent, so
    # the build-dir framework carries en.lproj and the test drivers render the strings the staged product does.
    add_custom_command(TARGET ${_target} POST_BUILD
        COMMAND ${CMAKE_COMMAND} -E make_directory "$<TARGET_FILE_DIR:${_target}>/Resources/en.lproj"
        COMMAND ${CMAKE_COMMAND} -E copy_if_different
            "${WEBCORE_DIR}/en.lproj/Localizable.strings"
            "$<TARGET_FILE_DIR:${_target}>/Resources/en.lproj/Localizable.strings"
        COMMAND ${CMAKE_COMMAND} -E make_directory "$<TARGET_FILE_DIR:${_target}>/Resources/modern-media-controls/images"
        COMMAND ${CMAKE_COMMAND} -E copy_if_different
            "${WEBCORE_DIR}/en.lproj/modern-media-controls-localized-strings.js"
            "$<TARGET_FILE_DIR:${_target}>/Resources/modern-media-controls-localized-strings.js"
        COMMAND ${CMAKE_COMMAND} -E copy_directory
            "${WEBCORE_DIR}/Modules/modern-media-controls/images/macOS"
            "$<TARGET_FILE_DIR:${_target}>/Resources/modern-media-controls/images"
        VERBATIM)

    # WebCore looks its own bundled resources up by name at runtime -- missingImage[@2x,@3x] for a failed
    # <img> (ImageAdapter::loadPlatformResource), textAreaResizeCorner[@2x] for a resizable <textarea>
    # (RenderTheme::paintPlatformResizer), panIcon for pan scrolling, ContentFilterBlockedPage.html,
    # linearSRGB.icc for the linear sRGB color space -- so the whole payload goes into the bundle.
    add_custom_command(TARGET ${_target} POST_BUILD
        COMMAND ${CMAKE_COMMAND} -E copy_directory
            "${WEBCORE_DIR}/Resources"
            "$<TARGET_FILE_DIR:${_target}>/Resources"
        VERBATIM)

    if (APPLE)
        target_link_options(${_target} PRIVATE
            "-Wl,-force_load,${AQUAWEBKIT_SUPPORT}/polyfill/build/libpolyfill_methods.a")
        set_property(TARGET ${_target} APPEND PROPERTY LINK_DEPENDS
            "${AQUAWEBKIT_SUPPORT}/polyfill/build/libpolyfill_methods.a")

        # -[NSPasteboard _setExpirationDate:]'s polyfill runs its helper from beside the WebCore image.
        add_custom_command(TARGET ${_target} POST_BUILD
            COMMAND ${CMAKE_COMMAND} -E make_directory "$<TARGET_FILE_DIR:${_target}>/Helpers"
            COMMAND ${CMAKE_COMMAND} -E copy_if_different
                "${AQUAWEBKIT_SUPPORT}/polyfill/build/pasteboard-expiration"
                "$<TARGET_FILE_DIR:${_target}>/Helpers/pasteboard-expiration"
            VERBATIM)
        set_property(TARGET ${_target} APPEND PROPERTY LINK_DEPENDS
            "${AQUAWEBKIT_SUPPORT}/polyfill/build/pasteboard-expiration")
    endif ()
endmacro()
# Runs once Source/WebCore/CMakeLists.txt has finished, after upstream has set the WebCore target's own
# link options and properties.
cmake_language(DEFER CALL _AQUAWEBKIT_FINALIZE_WEBCORE_TARGET WebCore)

# --------------------------------------------------------------------------
# Standalone backport blocks (targets, definitions, framework lookups, staging).
# --------------------------------------------------------------------------
# compile the upstream GStreamer media player (software/appsink path) for the
# Mac/CG port. GStreamer.cmake consumes the GSTREAMER_*/GLib targets set by OptionsMacGStreamer.cmake.
if (USE_GSTREAMER)
    include(platform/GStreamer.cmake)

    # Port-owned ClearKey decryption and com.widevine.alpha, served by Google's Chromium-API CDM.
    # Upstream WebKit has no Widevine key
    # system at all, so the whole subsystem is this port's -- the CDM and its proxy, the decryptor and
    # video-decoder GStreamer elements, the module host, and the runtime installation of Google's
    # module (WebKitLegacy installs it in its own process; WebKit's UIProcess installs it and hands the
    # web process a sandbox extension for it). It lives in the support tree at the Source/ path it
    # plugs into, and compiles as its own translation units.
    set(AQUAWEBKIT_WIDEVINE_DIR "${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/graphics/gstreamer/eme")
    list(APPEND WebCore_PRIVATE_INCLUDE_DIRECTORIES "${AQUAWEBKIT_WIDEVINE_DIR}")
    list(APPEND WebCore_SOURCES
        ${AQUAWEBKIT_WIDEVINE_DIR}/CDMProxyClearKey.cpp
        ${AQUAWEBKIT_WIDEVINE_DIR}/WebKitClearKeyDecryptorGStreamer.cpp
        ${AQUAWEBKIT_WIDEVINE_DIR}/CDMProxyWidevine.cpp
        ${AQUAWEBKIT_WIDEVINE_DIR}/CDMWidevine.cpp
        ${AQUAWEBKIT_WIDEVINE_DIR}/WebKitWidevineDecryptorGStreamer.cpp
        ${AQUAWEBKIT_WIDEVINE_DIR}/WebKitWidevineVideoDecoderGStreamer.cpp
        ${AQUAWEBKIT_WIDEVINE_DIR}/WidevineCdmArchive.mm
        ${AQUAWEBKIT_WIDEVINE_DIR}/WidevineCdmImage.cpp
        ${AQUAWEBKIT_WIDEVINE_DIR}/WidevineCdmInstaller.mm
        ${AQUAWEBKIT_WIDEVINE_DIR}/WidevineCdmModule.cpp
        ${AQUAWEBKIT_WIDEVINE_DIR}/WidevineFirefoxArchive.cpp
    )
    list(APPEND WebCore_LIBRARIES archive)
    # Both ports reach the installer and the module's recorded location as <WebCore/...>.
    list(APPEND WebCore_PRIVATE_FRAMEWORK_HEADERS
        ${AQUAWEBKIT_WIDEVINE_DIR}/WidevineCdmInstaller.h
        ${AQUAWEBKIT_WIDEVINE_DIR}/WidevineCdmLocation.h
    )
endif ()

# no SceneKit.framework link. WebCore binds no SceneKit symbols on this
# port (the <model> element's SceneKit backing TUs are stubbed and its runtime pref defaults
# off on Mac), but a hard link records an LC_LOAD_DYLIB that loads the 10.9 system SceneKit
# into every WebKit client at launch. Apps that bundle a newer SceneKit — Xcode 6's editor
# plug-ins reference @rpath/SceneKit and ship v186 in Contents/SharedFrameworks — then get
# the already-loaded 10.9 image (dyld matches the framework's partial path
# SceneKit.framework/Versions/A/SceneKit to the loaded /System copy) instead of their bundled
# one, which lacks 10.10+ classes such as SCNParticlePropertyController, and abort at launch.

# Lookup.framework depends on WebKit.framework, creating a circular dep chain:
# WebCore -> Lookup -> WebKit -> WebKitLegacy -> WebCore
# This causes all frameworks to load simultaneously and crashes the ObjC runtime.
# Do not link Lookup directly. Every use of it in the tree goes through
# SOFT_LINK_PRIVATE_FRAMEWORK_FOR_SOURCE(PAL, Lookup) in PAL/pal/mac/LookupSoftLink.mm, so the
# framework is dlopened on first use and upstream's link line adds nothing but the load command.
# find_library(LOOKUP_FRAMEWORK Lookup HINTS ${CMAKE_OSX_SYSROOT}/System/Library/PrivateFrameworks)
# list(APPEND WebCore_LIBRARIES ${LOOKUP_FRAMEWORK})

# The platform defines the WebCore generators see, matching this build's C++ configuration: upstream's list also
# names HAVE_CORE_MATERIAL and HAVE_MATERIAL_HOSTING, which are off here.
set(CSS_VALUE_PLATFORM_DEFINES "WTF_PLATFORM_MAC WTF_PLATFORM_COCOA ENABLE_APPLE_PAY_NEW_BUTTON_TYPES")

# Apple's DerivedSources.make preprocesses every WebCore generator input with the platform defines as well
# as the feature defines; html.css's PLATFORM(COCOA) rules read them.
string(APPEND FEATURE_DEFINES_WITH_SPACE_SEPARATOR " ${CSS_VALUE_PLATFORM_DEFINES}")

# #68: also build the classic Safari 7 / Mavericks media-controls script.
# make-js-file-arrays.py names the array from the basename, emitting mediaControlsAppleJavaScript,
# which RenderThemeCocoa serves on the 10.9 deployment target instead of ModernMediaControlsJavaScript.
list(APPEND WebCore_USER_AGENT_SCRIPTS
    ${WEBCORE_DIR}/Modules/mediacontrols/mediaControlsApple.js
)

# Little-CMS (USE_LCMS=ON): the ICC engine JPEGImageDecoder and PNGImageDecoder transform profiled
# images with. WebCore/CMakeLists.txt does `list(APPEND WebCore_LIBRARIES LCMS2::LCMS2)` when
# USE_LCMS is ON -- and adds the lcms include directory and LCMSUniquePtr.h itself -- so all this
# side needs is the imported target find_package(LCMS2) would have defined.
if (NOT TARGET LCMS2::LCMS2)
    add_library(LCMS2::LCMS2 UNKNOWN IMPORTED GLOBAL)
    set_target_properties(LCMS2::LCMS2 PROPERTIES
        IMPORTED_LOCATION "${AQUAWEBKIT_DEPS}/lib/liblcms2.a"
        INTERFACE_INCLUDE_DIRECTORIES "${AQUAWEBKIT_DEPS}/include"
    )
endif ()

# libwebm headers. The `webm` library target comes from ThirdParty/libwebrtc/CMakeLists.txt, which
# stages its headers flat under ${CMAKE_BINARY_DIR}/libwebrtc/PrivateHeaders/webm/. WebCore also spells
# <webm/common/vp9_header_parser.h> and <webm/mkvmuxer/mkvmuxer.h>, and libwebm's own headers include
# each other relative to the library root ("common/webmids.h", "mkvmuxer/mkvmuxertypes.h"), so both
# layouts are staged here and put on the include path.
set(LIBWEBM_DIR "${THIRDPARTY_DIR}/libwebrtc/Source/third_party/libwebm")
set(LIBWEBM_STAGED_INCLUDE "${CMAKE_BINARY_DIR}/libwebm/Headers")
# The staging below runs at configure time: the glob tracks the header set, the property their contents.
file(GLOB_RECURSE LIBWEBM_HEADERS CONFIGURE_DEPENDS
    "${LIBWEBM_DIR}/webm_parser/include/webm/*"
    "${LIBWEBM_DIR}/mkvmuxer/*.h"
    "${LIBWEBM_DIR}/common/*.h")
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS ${LIBWEBM_HEADERS})
file(COPY "${LIBWEBM_DIR}/webm_parser/include/webm" DESTINATION "${LIBWEBM_STAGED_INCLUDE}")
file(COPY "${LIBWEBM_DIR}/mkvmuxer" DESTINATION "${LIBWEBM_STAGED_INCLUDE}/webm"
     FILES_MATCHING PATTERN "*.h")
file(COPY "${LIBWEBM_DIR}/common" DESTINATION "${LIBWEBM_STAGED_INCLUDE}/webm"
     FILES_MATCHING PATTERN "*.h")
file(COPY "${LIBWEBM_DIR}/mkvmuxer" DESTINATION "${LIBWEBM_STAGED_INCLUDE}"
     FILES_MATCHING PATTERN "*.h")
file(COPY "${LIBWEBM_DIR}/common" DESTINATION "${LIBWEBM_STAGED_INCLUDE}"
     FILES_MATCHING PATTERN "*.h")


# re-export /usr/lib/libobjc.A.dylib through WebCore, exactly as stock 10.9 did.
# (Verified against the stock framework: stock WebCore.framework/WebCore carries an LC_REEXPORT_DYLIB for
# /usr/lib/libobjc.A.dylib, and stock WebKit.framework/WebKit re-exports WebCore — so plug-ins resolve the
# old ObjC "fixup" dispatch symbols via a WebKit -> WebCore -> libobjc chain.) Legacy native plug-ins —
# Safari Web Clips' WebClip.plugin and Dashboard widget Plugin bundles such as Sol.wdgt's
# TimeZoneHelper.bundle and the Dictionary widget — two-level-bind __objc_empty_cache / __objc_empty_vtable
# / _objc_msgSend_fixup / _objc_msgSendSuper2_fixup "from WebKit" and reach them through that chain. The
# modern build SDK's libobjc.tbd dropped those symbols, but the re-export binds dynamically against the
# running 10.9 /usr/lib/libobjc.A.dylib (install_name /usr/lib/libobjc.A.dylib), which still vends all four.
# WebKitLegacy already re-exports this WebCore, so WebKit.framework reaches libobjc transitively, matching
# stock; nothing else needs the flag.
set(CMAKE_SHARED_LINKER_FLAGS "${CMAKE_SHARED_LINKER_FLAGS} -Wl,-reexport-lobjc")

# testing/MockWebAuthenticationConfiguration.idl is listed in BOTH the base CMakeLists.txt
# WebCoreTestSupport_IDL_FILES set and PlatformMac.cmake's append, so it lands in the list twice and the
# binding generator emits JSMockWebAuthenticationConfiguration.cpp as a duplicate ninja output ("defined
# as an output multiple times"). Upstream never trips this because Apple builds Mac with Xcode; the CMake
# Mac port is the first to build TestSupport with WEB_AUTHN on. Collapse the duplicate here (this include
# runs after both add sites, before GENERATE_BINDINGS) — REMOVE_DUPLICATES, not REMOVE_ITEM, so the one
# needed copy survives.
list(REMOVE_DUPLICATES WebCoreTestSupport_IDL_FILES)

# --------------------------------------------------------------------------
# Entries withheld from upstream's lists. Expressed as REMOVE_ITEM rather than by
# editing upstream's file, so PlatformMac.cmake stays byte-upstream.
# --------------------------------------------------------------------------
list(REMOVE_ITEM WebCore_LIBRARIES
    ${COMPRESSION_LIBRARY}
    ${METAL_LIBRARY}
    ${NETWORKEXTENSION_LIBRARY}
    ${SCENEKIT_LIBRARY}
    opus
    vpx
    yuv
    ${LOOKUP_FRAMEWORK}
)

# libwebrtc's Objective-C categories belong to its shared library so all clients see one implementation.
list(REMOVE_ITEM WebCore_PRIVATE_LIBRARIES webrtc webrtc_objc_categories opus vpx yuv libsrtp)
target_link_libraries(webrtc PRIVATE webrtc_objc_categories)
target_compile_options(webrtc_objc_categories PRIVATE "$<$<COMPILE_LANGUAGE:OBJC,OBJCXX>:-fobjc-arc>")

list(REMOVE_ITEM WebCore_PRIVATE_FRAMEWORK_HEADERS
    platform/mac/WebNSAttributedStringExtras.h
)

list(REMOVE_ITEM WebCore_SOURCES
    # Native AVKit player layers belong to the VIDEO_PRESENTATION_MODE source set.
    platform/cocoa/WebAVPlayerLayer.mm
    # Service-worker routing uses the Objective-C regex implementation in AquaWebKitWebCoreGlue.mm.
    workers/service/ServiceWorkerRoute.mm

    # PlatformMac.cmake lists this beside the .cpp that exists; only the .cpp is in the tree.
    platform/mediastream/mac/RealtimeOutgoingVideoSourceCocoa.mm

    # The AudioToolbox WebCodecs pair. USE(GSTREAMER) wins the backend selection in
    # platform/AudioEncoder.cpp and platform/AudioDecoder.cpp, so nothing calls either class, but their
    # own guard is ENABLE(WEB_CODECS) && USE(AVFOUNDATION) and both are true here. AudioEncoderCocoa
    # calls PlatformRawAudioDataCocoa::sampleBuffer(), whose TU is withheld below because its
    # PlatformRawAudioData factories duplicate PlatformRawAudioDataGStreamer.cpp's. Upstream lists these
    # two in SourcesCocoa.txt as well; withholding them there alone drops their HEADER_FILE_ONLY marking
    # and hands them to this list to compile standalone.
    platform/audio/cocoa/AudioDecoderCocoa.cpp
    platform/audio/cocoa/AudioEncoderCocoa.cpp

    # ImageDecoderCG is 10.9's ImageIO, and this port decodes every image format in WebCore instead.
    # Same two-listing shape as the pair above: PlatformMac.cmake names it here and SourcesCocoa.txt
    # names it too, so withholding it from the unified list alone drops its HEADER_FILE_ONLY marking
    # and leaves this list compiling it standalone.
    platform/graphics/cg/ImageDecoderCG.cpp

    # RevealUtilities wraps Reveal.framework's presenting context for the ENABLE(REVEAL) callers, and
    # REVEAL is off. Same two-listing shape as the pair above.
    platform/mac/RevealUtilities.mm
)

# The mock content filter belongs to the WebCore target in WebCore.xcodeproj, and WebKit.framework links
# WebCore rather than the WebCoreTestSupport archive, so both are listed in WebCore_SOURCES below.
# WebCoreTestSupport keeps the JSMockContentFilterSettings binding its IDL generates, as upstream's
# WebCoreTestSupport target does.
list(REMOVE_ITEM WebCoreTestSupport_SOURCES
    testing/MockContentFilter.cpp
    testing/MockContentFilterSettings.cpp
)


# --------------------------------------------------------------------------
# Source-list entries withheld from and added to upstream's Sources*.txt
# (AQUAWEBKIT_FILTER_SOURCE_LIST, from cmake/AquaWebKitSourceLists.cmake).
# --------------------------------------------------------------------------

# Withheld from SourcesCocoa.txt: replaced by the GCrypt/OpenSSL crypto backend, superseded by the
# GStreamer backend this port selects for media and WebCodecs, or built on frameworks, SPI and
# languages this deployment target and toolchain do not have.
set(AQUAWEBKIT_WITHHELD_COCOA_SOURCES
    # ImageDecoderCG is 10.9's ImageIO. This port decodes every image format in WebCore instead, so
    # the class is not built: a call site that reached for it again would fail to link rather than
    # quietly hand web content back to ImageIO. PlatformMac.cmake's own listing of it is removed from
    # WebCore_SOURCES above; both are needed to keep it out of the build.
    "platform/graphics/cg/ImageDecoderCG.cpp"
    # RevealUtilities serves the ENABLE(REVEAL) callers only (see the WebCore_SOURCES entry above).
    "platform/mac/RevealUtilities.mm @nonARC"
    # ScalableImageDecoder.cpp now includes PNGImageDecoder.h and JPEGImageDecoder.h, which pull in
    # <png.h> and <jpeglib.h>; jmorecfg.h defines FAR, boolean, TRUE and FALSE at file scope, so the
    # file compiles alone rather than in a bundle with unrelated Cocoa sources. It is re-added to
    # WebCore_SOURCES below, beside the decoders it dispatches to.
    "platform/image-decoders/ScalableImageDecoder.cpp"
    # decodeAudioData decodes through GStreamer here, as it does on the glib port. The Cocoa reader
    # decodes compressed data with AudioToolbox's AudioConverter, demuxing a WebM container itself
    # through libwebm first; 10.9's AudioConverter answers kAudioFormatProperty_DecodeFormatIDs with 28
    # formats, and FLAC, Opus and Vorbis are none of them, so those decode nowhere -- bare or inside
    # WebM. It also opens a raw ADTS stream without yielding a sample buffer. GStreamer decodes all of
    # them and WAV byte-identically, so one decoder serves every format rather than two whose float
    # conversions would have to agree.
    # AudioFileReaderGStreamer.cpp defines the same createBusFromInMemoryAudioFile.
    "platform/audio/cocoa/AudioFileReaderCocoa.mm @nonARC"
    "crypto/cocoa/CommonCryptoDERUtilities.cpp"
    "crypto/cocoa/CryptoAlgorithmAESCBCCocoa.cpp"
    "crypto/cocoa/CryptoAlgorithmAESCFBCocoa.cpp"
    "crypto/cocoa/CryptoAlgorithmAESCTRCocoa.cpp"
    "crypto/cocoa/CryptoAlgorithmAESGCMCocoa.cpp"
    "crypto/cocoa/CryptoAlgorithmAESKWCocoa.cpp"
    "crypto/cocoa/CryptoAlgorithmECDHCocoa.cpp"
    "crypto/cocoa/CryptoAlgorithmECDSACocoa.cpp"
    "crypto/cocoa/CryptoAlgorithmEd25519Cocoa.cpp"
    "crypto/cocoa/CryptoAlgorithmHKDFCocoa.cpp"
    "crypto/cocoa/CryptoAlgorithmHMACCocoa.cpp"
    "crypto/cocoa/CryptoAlgorithmPBKDF2Cocoa.cpp"
    "crypto/cocoa/CryptoAlgorithmRSASSA_PKCS1_v1_5Cocoa.cpp"
    "crypto/cocoa/CryptoAlgorithmRSA_OAEPCocoa.cpp"
    "crypto/cocoa/CryptoAlgorithmRSA_PSSCocoa.cpp"
    "crypto/cocoa/CryptoAlgorithmRegistryCocoa.cpp"
    "crypto/cocoa/CryptoAlgorithmX25519Cocoa.cpp"
    "crypto/cocoa/CryptoKeyECCocoa.cpp"
    "crypto/cocoa/CryptoKeyOKPCocoa.cpp"
    "crypto/cocoa/CryptoKeyRSACocoa.cpp"
    "crypto/CommonCryptoUtilities.cpp"
    "html/canvas/GPUCanvasContextCocoa.mm @nonARC"
    "platform/audio/cocoa/AudioDecoderCocoa.cpp"
    "platform/audio/cocoa/AudioEncoderCocoa.cpp"
    "platform/audio/cocoa/PlatformRawAudioDataCocoa.cpp"
    "platform/cocoa/CoreLocationGeolocationProvider.mm @nonARC"
    "platform/graphics/avfoundation/objc/SourceBufferParserAVFObjC.mm @nonARC @no-unify-when(bundle<=8) @cost:5"
    "platform/ios/PlaybackSessionInterfaceAVKitLegacy.mm @nonARC @no-unify"
    "platform/ios/PlaybackSessionInterfaceIOS.mm @nonARC @no-unify"
    "platform/ios/WebAVPlayerController.mm @nonARC"
)

# Withheld from SourcesGStreamer.txt: the GStreamer flavor of the libwebrtc glue (its
# LibWebRTCProviderGStreamer.cpp defines the same WebRTCProvider::create as LibWebRTCProviderCocoa.cpp),
# and the GStreamer capture stack -- RealtimeMediaSourceCenterGStreamer.cpp and
# MediaStreamAudioSourceGStreamer.cpp define the same symbols as the Cocoa TUs, and the GStreamer mock
# capture sources define the MockRealtime*Source::create the Cocoa mocks define. The GStreamer capture
# sources, capturers and device managers stay compiled: RealtimeMediaSourceCenterMac selects the Cocoa
# factories, so they are never instantiated, while the GStreamer player's audio-output selection and
# GStreamerCommon's teardown call into GStreamerCaptureDeviceManager, which needs the rest of them.
set(AQUAWEBKIT_WITHHELD_GSTREAMER_SOURCES
    # File-local helpers in these sources share names with other GStreamer translation units.
    "platform/graphics/gstreamer/mse/GStreamerRegistryScannerMSE.cpp"
    "platform/gstreamer/GStreamerCodecUtilities.cpp"
    "platform/mediastream/libwebrtc/gstreamer/GStreamerVideoCommon.cpp"
    "platform/mediastream/libwebrtc/gstreamer/GStreamerVideoDecoderFactory.cpp"
    "platform/mediastream/libwebrtc/gstreamer/GStreamerVideoEncoderFactory.cpp"
    "platform/mediastream/libwebrtc/gstreamer/GStreamerVideoFrameLibWebRTC.cpp"
    "platform/mediastream/libwebrtc/gstreamer/LibWebRTCProviderGStreamer.cpp"
    "platform/mediastream/libwebrtc/gstreamer/RealtimeIncomingAudioSourceLibWebRTC.cpp"
    "platform/mediastream/libwebrtc/gstreamer/RealtimeIncomingVideoSourceLibWebRTC.cpp"
    "platform/mediastream/libwebrtc/gstreamer/RealtimeOutgoingAudioSourceLibWebRTC.cpp"
    "platform/mediastream/libwebrtc/gstreamer/RealtimeOutgoingVideoSourceLibWebRTC.cpp"
    "platform/mediastream/gstreamer/MockDisplayCaptureSourceGStreamer.cpp"
    "platform/mediastream/gstreamer/MockRealtimeAudioSourceGStreamer.cpp"
    "platform/mediastream/gstreamer/MockRealtimeVideoSourceGStreamer.cpp"
    "Modules/webaudio/MediaStreamAudioSourceGStreamer.cpp"
    "platform/mediastream/gstreamer/RealtimeMediaSourceCenterGStreamer.cpp"
    # FFTFrameMac and AudioDestinationCocoa define class FFTFrame and AudioDestination::create, so
    # their GStreamer counterparts are a second definition of each. (The GStreamer audio file
    # reader is NOT withheld -- it is this port's decodeAudioData decoder; the Cocoa one it would
    # collide with is withheld from SourcesCocoa.txt instead.)
    "platform/audio/gstreamer/FFTFrameGStreamer.cpp"
    "platform/audio/gstreamer/AudioDestinationGStreamer.cpp"
    "platform/audio/gstreamer/WebKitWebAudioSourceGStreamer.cpp"
)

# Added to SourcesCocoa.txt: the GCrypt crypto backend that replaces the withheld CommonCrypto one,
# this port's own glue TU, and Cocoa TUs upstream builds only from WebCore.xcodeproj. Lines are copied
# verbatim, so @nonARC / @no-unify are preserved.
set(AQUAWEBKIT_ADDED_COCOA_SOURCES
    # the CGDisplayStream screen capturer serving getDisplayMedia below ScreenCaptureKit (macOS < 12.3).
    "platform/mediastream/cocoa/ScreenDisplayCapturerMac.mm @nonARC"
    "crypto/gcrypt/CryptoAlgorithmAESCBCGCrypt.cpp"
    "crypto/gcrypt/CryptoAlgorithmAESCFBGCrypt.cpp"
    "crypto/gcrypt/CryptoAlgorithmAESCTRGCrypt.cpp"
    "crypto/gcrypt/CryptoAlgorithmAESGCMGCrypt.cpp"
    "crypto/gcrypt/CryptoAlgorithmAESKWGCrypt.cpp"
    "crypto/gcrypt/CryptoAlgorithmECDHGCrypt.cpp"
    "crypto/gcrypt/CryptoAlgorithmECDSAGCrypt.cpp"
    "crypto/gcrypt/CryptoAlgorithmEd25519GCrypt.cpp"
    "crypto/gcrypt/CryptoAlgorithmHKDFGCrypt.cpp"
    "crypto/gcrypt/CryptoAlgorithmHMACGCrypt.cpp"
    "crypto/gcrypt/CryptoAlgorithmPBKDF2GCrypt.cpp"
    "crypto/gcrypt/CryptoAlgorithmRSASSA_PKCS1_v1_5GCrypt.cpp @no-unify"
    "crypto/gcrypt/CryptoAlgorithmRSA_OAEPGCrypt.cpp @no-unify"
    "crypto/gcrypt/CryptoAlgorithmRSA_PSSGCrypt.cpp @no-unify"
    "crypto/gcrypt/CryptoAlgorithmRegistryGCrypt.cpp"
    "crypto/gcrypt/CryptoAlgorithmX25519GCrypt.cpp"
    "crypto/gcrypt/CryptoKeyECGCrypt.cpp"
    "crypto/gcrypt/CryptoKeyOKPGCrypt.cpp"
    "crypto/gcrypt/CryptoKeyRSAGCrypt.cpp"
    "crypto/gcrypt/GCryptRFC7748.cpp"
    "crypto/gcrypt/GCryptRFC8032.cpp"
    "crypto/gcrypt/GCryptUtilities.cpp"
    "platform/image-decoders/webp/WEBPImageDecoder.cpp"
    # the DualShock 4's standard mapping, which upstream gets from GameController.framework.
    "platform/gamepad/mac/Dualshock4HIDGamepad.cpp"
    # the wired Xbox 360 controller's standard mapping, a HID gamepad here through the 360Controller driver.
    "platform/gamepad/mac/Xbox360HIDGamepad.cpp"
    # DictionaryLookup over Lookup.framework, for ENABLE(REVEAL) off.
    "editing/mac/DictionaryLookupLegacy.mm @nonARC @no-unify"
)

# Added to SourcesGStreamer.txt: the CoreGraphics/Cocoa halves of the GStreamer player that upstream's
# GTK/WPE-oriented list does not carry, plus the SourcesGLib.txt entries the GStreamer set calls into
# (GStreamerDataChannelHandler delivers binary datachannel messages via SharedBuffer::create(GBytes*)).
set(AQUAWEBKIT_ADDED_GSTREAMER_SOURCES
    "platform/graphics/gstreamer/mse/GStreamerRegistryScannerMSE.cpp @no-unify"
    "platform/gstreamer/GStreamerCodecUtilities.cpp @no-unify"
    "platform/glib/ApplicationGLib.cpp"
    "platform/glib/SharedBufferGlib.cpp"
    "platform/graphics/gstreamer/ImageGStreamerCG.cpp"
)

set(AQUAWEBKIT_WITHHELD_WEBCORE_SOURCES "")

# Added to Sources.txt: WEB_AUTHN and DASHBOARD_SUPPORT are on for this port, so the sources behind
# AuthenticationExtensionsClientInputs/Outputs and CSSDashboardRegionValue are built. BeforeLoadEvent
# (the restored beforeload event uBlock's network blocking uses) and TextListParser compile standalone.
set(AQUAWEBKIT_ADDED_WEBCORE_SOURCES
    "css/CSSDashboardRegionValue.cpp"
    "dom/BeforeLoadEvent.cpp @no-unify"
    "editing/TextListParser.cpp @no-unify"
)

AQUAWEBKIT_FILTER_SOURCE_LIST("${WEBCORE_DIR}" WebCore_UNIFIED_SOURCE_LIST_FILES "Sources.txt" AQUAWEBKIT_WITHHELD_WEBCORE_SOURCES AQUAWEBKIT_ADDED_WEBCORE_SOURCES)
# Port-owned translation units mirror their WebCore paths under AquaWebKitSupport/source.
# GStreamer Cocoa glue follows USE_GSTREAMER below; unified sources stay in Source/.
list(APPEND WebCore_SOURCES
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/cocoa/AquaWebKitWebCoreGlue.mm
    # MediaRecorder's MP4 container writer, which packages the frames MediaRecorderPrivateEncoder
    # compresses. MediaRecorderPrivateWriter.cpp reaches its header by bare name, so the directory
    # goes on the include path below. Its own translation unit: it includes FFmpeg's headers, whose
    # macros must not reach any other source.
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/mediarecorder/MediaRecorderPrivateWriterMP4.cpp
    # Safari 7 extensions' tabs.insertCSS style sheets.
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/dom/LegacyExtensionStyleSheets.cpp
    # The documents of Safari 7 extensions' mimeHandler viewers.
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/html/LegacyExtensionMimeHandlerDocument.cpp
    # The files of Safari 7 extensions that web pages can use.
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/loader/LegacyExtensionResourceAccess.cpp
    # Safari 7 extensions' webRequest for the loads WebKit 1 makes.
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/loader/LegacyLoadInterceptor.cpp
    # The article document Safari 7's Reader article finder runs against.
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/page/SafariReaderMozillaReadability.cpp
    # Scroll anchoring suppression the Web Clip plug-in's injected bundle holds.
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/ScrollAnchoringSuppressionHandle.cpp
)
# SafariReaderMozillaReadability.cpp evaluates Readability and the script that builds the article
# document from it as one source.
add_custom_command(
    OUTPUT ${WebCore_DERIVED_SOURCES_DIR}/SafariReaderMozillaReadabilityScriptSource.h ${WebCore_DERIVED_SOURCES_DIR}/SafariReaderMozillaReadabilityScript.js
    DEPENDS ${AQUAWEBKIT_DEPS}/include/readability/Readability.js
        ${AQUAWEBKIT_SUPPORT}/source/WebCore/page/SafariReaderMozillaReadability.js
        ${JavaScriptCore_SCRIPTS_DIR}/xxd.pl
    COMMAND ${CMAKE_COMMAND} -E cat ${AQUAWEBKIT_DEPS}/include/readability/Readability.js
        ${AQUAWEBKIT_SUPPORT}/source/WebCore/page/SafariReaderMozillaReadability.js
        > ${WebCore_DERIVED_SOURCES_DIR}/SafariReaderMozillaReadabilityScript.js
    COMMAND ${PERL_EXECUTABLE} ${JavaScriptCore_SCRIPTS_DIR}/xxd.pl SafariReaderMozillaReadabilityScriptSource ${WebCore_DERIVED_SOURCES_DIR}/SafariReaderMozillaReadabilityScript.js ${WebCore_DERIVED_SOURCES_DIR}/SafariReaderMozillaReadabilityScriptSource.h
    VERBATIM)
# Firefox's Reader View availability test, which SafariReaderMozillaReadability.cpp evaluates by itself
# at every Reader availability check: Readability-readerable.js and Firefox's Readerable.js, joined as
# Firefox joins them, with the Gecko globals Readerable.js reads between them.
add_custom_command(
    OUTPUT ${WebCore_DERIVED_SOURCES_DIR}/SafariReaderFirefoxReaderableScriptSource.h ${WebCore_DERIVED_SOURCES_DIR}/SafariReaderFirefoxReaderableScript.js
    DEPENDS ${AQUAWEBKIT_DEPS}/include/readability/ReadabilityReaderable.js
        ${AQUAWEBKIT_SUPPORT}/source/WebCore/page/SafariReaderFirefoxReaderable.js
        ${AQUAWEBKIT_DEPS}/include/readability/FirefoxReaderable.js
        ${JavaScriptCore_SCRIPTS_DIR}/xxd.pl
    COMMAND ${CMAKE_COMMAND} -E cat ${AQUAWEBKIT_DEPS}/include/readability/ReadabilityReaderable.js
        ${AQUAWEBKIT_SUPPORT}/source/WebCore/page/SafariReaderFirefoxReaderable.js
        ${AQUAWEBKIT_DEPS}/include/readability/FirefoxReaderable.js
        > ${WebCore_DERIVED_SOURCES_DIR}/SafariReaderFirefoxReaderableScript.js
    COMMAND ${PERL_EXECUTABLE} ${JavaScriptCore_SCRIPTS_DIR}/xxd.pl SafariReaderFirefoxReaderableScriptSource ${WebCore_DERIVED_SOURCES_DIR}/SafariReaderFirefoxReaderableScript.js ${WebCore_DERIVED_SOURCES_DIR}/SafariReaderFirefoxReaderableScriptSource.h
    VERBATIM)
WEBKIT_ADD_SOURCE_DEPENDENCIES(${AQUAWEBKIT_SUPPORT}/source/WebCore/page/SafariReaderMozillaReadability.cpp "${WebCore_DERIVED_SOURCES_DIR}/SafariReaderMozillaReadabilityScriptSource.h;${WebCore_DERIVED_SOURCES_DIR}/SafariReaderFirefoxReaderableScriptSource.h")
list(APPEND WebCore_PRIVATE_INCLUDE_DIRECTORIES
    "${AQUAWEBKIT_SUPPORT}/source/WebCore/html"
    "${AQUAWEBKIT_SUPPORT}/source/WebCore/loader"
    "${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/network/cocoa"
    "${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/mediarecorder"
)
list(APPEND WebCore_PRIVATE_FRAMEWORK_HEADERS
    platform/AbortableTaskQueue.h
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/dom/LegacyExtensionStyleSheets.h
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/html/LegacyExtensionMimeHandlerDocument.h
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/loader/LegacyExtensionResourceAccess.h
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/loader/LegacyLoadInterceptor.h
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/page/SafariReaderMozillaReadability.h
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/ScrollAnchoringSuppressionHandle.h
    # The classic inspector frontend's bridge script, which both ports inject.
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/inspector/InspectorFrontendClassicBridge.h
)
if (USE_GSTREAMER)
    list(APPEND WebCore_PRIVATE_INCLUDE_DIRECTORIES "${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/graphics/gstreamer")
    list(APPEND WebCore_SOURCES
        ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/graphics/gstreamer/AdaptiveStreamGStreamer.cpp
        ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/graphics/gstreamer/GStreamerImageDecoderStream.cpp
        ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/graphics/gstreamer/HLSTimedMetadataGStreamer.mm
        ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/graphics/gstreamer/ID3v2FrameParser.cpp
        ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/graphics/gstreamer/GStreamerHLSTrack.cpp
        ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/graphics/gstreamer/MediaPlayerAudioOutputSuppression.cpp
        ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/graphics/gstreamer/VideoFrameGStreamerCocoa.mm
        ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/graphics/gstreamer/GLibMainContextAquaWebKit.cpp
        ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/graphics/gstreamer/GStreamerPackagingAquaWebKit.cpp
        ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/graphics/gstreamer/URLSessionMediaResourceLoaderCocoa.mm
        ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/audio/gstreamer/GStreamerAudioDataCocoa.mm
    )
endif ()

# WebCore's own image decoders, and the dispatcher that picks one. This port hands no web content to
# 10.9's ImageIO, so these decode every image the engine draws. Each is its own translation unit
# rather than a member of a unified bundle: <png.h>, <jpeglib.h> and <tiffio.h> define FAR, boolean,
# TRUE and FALSE at file scope, which no bundle can share with unrelated sources.
list(APPEND WebCore_SOURCES
    "${WEBCORE_DIR}/platform/image-decoders/ScalableImageDecoder.cpp"
    "${WEBCORE_DIR}/platform/image-decoders/bmp/BMPImageDecoder.cpp"
    "${WEBCORE_DIR}/platform/image-decoders/bmp/BMPImageReader.cpp"
    "${WEBCORE_DIR}/platform/image-decoders/gif/GIFImageDecoder.cpp"
    "${WEBCORE_DIR}/platform/image-decoders/gif/GIFImageReader.cpp"
    "${WEBCORE_DIR}/platform/image-decoders/ico/ICOImageDecoder.cpp"
    "${WEBCORE_DIR}/platform/image-decoders/jpeg/JPEGImageDecoder.cpp"
    "${WEBCORE_DIR}/platform/image-decoders/png/PNGImageDecoder.cpp"
    "${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/image-decoders/tiff/TIFFImageDecoder.cpp"
    "${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/image-decoders/heif/HEIFImageDecoder.cpp"
)
list(APPEND WebCore_PRIVATE_INCLUDE_DIRECTORIES
    "${WEBCORE_DIR}/platform/image-decoders/bmp"
    "${WEBCORE_DIR}/platform/image-decoders/gif"
    "${WEBCORE_DIR}/platform/image-decoders/ico"
    "${WEBCORE_DIR}/platform/image-decoders/jpeg"
    "${WEBCORE_DIR}/platform/image-decoders/png"
    "${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/image-decoders/tiff"
    "${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/image-decoders/heif"
)
list(APPEND WebCore_LIBRARIES
    "${AQUAWEBKIT_DEPS}/lib/libpng16.a"
    # libtiff reads JPEG-compressed TIFFs through libjpeg, so libjpeg follows it on the link line.
    "${AQUAWEBKIT_DEPS}/lib/libtiff.a"
    "${AQUAWEBKIT_DEPS}/lib/libjpeg.a"
    # libheif decodes HEVC through the libavcodec and libavutil dylibs WebCore links below.
    "${AQUAWEBKIT_DEPS}/lib/libheif.a"
    # JPEGXLImageDecoder (USE_JPEGXL) on libjxl's decoder library and its highway SIMD layer. Its
    # brotli comes from the archives every force-load consumer links.
    "${AQUAWEBKIT_DEPS}/lib/libjxl_dec.a"
    "${AQUAWEBKIT_DEPS}/lib/libhwy.a"
)

AQUAWEBKIT_FILTER_SOURCE_LIST("${WEBCORE_DIR}" WebCore_UNIFIED_SOURCE_LIST_FILES "SourcesCocoa.txt" AQUAWEBKIT_WITHHELD_COCOA_SOURCES AQUAWEBKIT_ADDED_COCOA_SOURCES)
set(AQUAWEBKIT_WITHHELD_WEBCORE_CMAKE_COCOA_SOURCES
    "platform/cocoa/WebAVPlayerLayer.mm @nonARC"
    "workers/service/ServiceWorkerRoute.mm @nonARC"
)
set(AQUAWEBKIT_ADDED_WEBCORE_CMAKE_COCOA_SOURCES "")
AQUAWEBKIT_FILTER_SOURCE_LIST("${WEBCORE_DIR}" WebCore_UNIFIED_SOURCE_LIST_FILES "SourcesCMakeCocoa.txt"
    AQUAWEBKIT_WITHHELD_WEBCORE_CMAKE_COCOA_SOURCES AQUAWEBKIT_ADDED_WEBCORE_CMAKE_COCOA_SOURCES)
AQUAWEBKIT_FILTER_SOURCE_LIST("${WEBCORE_DIR}" WebCore_UNIFIED_SOURCE_LIST_FILES "platform/SourcesGStreamer.txt" AQUAWEBKIT_WITHHELD_GSTREAMER_SOURCES AQUAWEBKIT_ADDED_GSTREAMER_SOURCES)

# --------------------------------------------------------------------------
# Entries added to upstream's lists.
# --------------------------------------------------------------------------
list(APPEND WebCoreTestSupport_SOURCES
    # WebKitTestRunner's UIScriptController and AccessibilityUIElementMac call
    # WebCoreTestSupport::serializationForCSS(NSColor *), but this source was missing from the Mac
    # WebCoreTestSupport build, leaving the symbol undefined when linking WebKitTestRunner.
    testing/cocoa/CocoaColorSerialization.mm
)

list(APPEND WebCore_IDL_FILES
    # the legacy beforeload event, which Safari extensions' network blocking dispatches on.
    dom/BeforeLoadEvent.idl

    # the Remote Playback partial interface, which adds `remote` and
    # `disableRemotePlayback` to HTMLMediaElement. DerivedSources.make lists it and CMakeLists.txt does
    # not, so the CMake port builds RemotePlayback.idl and RemotePlayback.cpp but exposes no way to
    # reach them -- same shape as the ENABLE_MEDIA_RECORDER gap in OptionsMacAquaWebKit.cmake. Without
    # `disableRemotePlayback` a page cannot satisfy HTMLMediaElement::deferredMediaSourceOpenCanProgress
    # (ManagedMediaSourceNeedsAirPlay defaults true on Mac), so a ManagedMediaSource never leaves
    # "closed" and every player that prefers it -- dash.js 5 among them -- stalls before addSourceBuffer.
    Modules/remoteplayback/HTMLMediaElement+RemotePlayback.idl

    # the Login Status API partial interface (navigator.setStatus / navigator.isLoggedIn).
    # DerivedSources.make lists it and CMakeLists.txt does not, so the CMake port compiles
    # page/NavigatorLoginStatus.cpp and IsLoggedIn.idl with no binding that reaches them.
    page/Navigator+LoginStatus.idl
)

# definitions upstream compiles only from WebCore.xcodeproj and never added to a CMake
# source list, so the CMake Mac port compiles their callers but not the definitions. WebCore links with
# "-undefined dynamic_lookup" (Source/WebCore/CMakeLists.txt), which lets those references survive the link
# as flat-namespace undefined symbols instead of failing it -- and every one of them then aborts any client
# that binds WebCore eagerly (dlopen RTLD_NOW, or a hard-bound framework), because dyld must resolve them up
# front and nothing defines them. Listed here rather than in Sources*.txt to keep the in-tree diff off
# upstream's lists; entries added this way compile as their own TU, exactly as upstream's own PlatformMac.cmake
# entries (e.g. platform/gamepad/cocoa/GameControllerSoftLink.mm) do. Non-ARC like their SourcesCocoa.txt
# siblings, which is this build's default (WebKitMacros.cmake only adds -fobjc-arc for -ARC.mm sources).
list(APPEND WebCore_SOURCES
    # SharedVideoFrameInfo carries video frames over IPC for the GPU process; upstream's Xcode target
    # compiles the directory, so its CMake list never names this file.
    platform/cocoa/SharedVideoFrameInfo.mm
    # PixelBufferConformerCV's pixel-format constructor lives in the .mm beside the .cpp, and the GPU
    # process's video path calls it.
    platform/graphics/cv/PixelBufferConformerCV.mm
    # Plain X.690 DER length arithmetic over a Vector<uint8_t> -- despite the directory it pulls in no
    # CommonCrypto, and WebAuthn's Modules/webauthn/fido/U2fResponseConverter.cpp calls
    # bytesUsedToEncodedLength() whichever WebCrypto backend is built. SourcesCocoa.txt comments the whole
    # crypto/cocoa directory out for the libgcrypt swap, which took this file with it.
    crypto/cocoa/CommonCryptoDERUtilities.cpp
    # The MediaRecorderPrivateWriter base: create/close/writeFrames plus its ctor and dtor, all called from
    # platform/mediarecorder/MediaRecorderPrivateEncoder.cpp (which SourcesCocoa.txt does build).
    platform/mediarecorder/MediaRecorderPrivateWriter.cpp

    # The mock content filter, which WebCore.xcodeproj compiles into the WebCore target and whose headers
    # Headers.cmake installs as WebCore private framework headers. WebKit's WebMockContentFilterManager.cpp
    # and NetworkProcess/NetworkConnectionToWebProcess.cpp call MockContentFilterManager::singleton() and
    # MockContentFilterSettings::singleton() under ENABLE(CONTENT_FILTERING). MockContentFilter joins
    # ContentFilter::types() only once a test enables MockContentFilterSettings.
    testing/MockContentFilter.cpp
    testing/MockContentFilterManager.cpp
    testing/MockContentFilterSettings.cpp
)

list(APPEND WebCore_LIBRARIES
    "${AQUAWEBKIT_DEPS}/lib/libwebpdemux.a"
    "${AQUAWEBKIT_DEPS}/lib/libwebp.a"
    "${AQUAWEBKIT_DEPS}/lib/libsharpyuv.a"
    # libavif for the AVIFImageDecoder (USE_AVIF). It decodes AV1 through
    # the same libdav1d the media stack loads, so the process carries one AV1 decoder; that
    # dylib's @rpath install name is repointed at the deployed copy by stage-frameworks.sh.
    "${AQUAWEBKIT_DEPS}/lib/libavif.a"
    # libavif is built against libwebrtc's libyuv as a system library (deps/build_deps.sh), so its
    # colour-conversion and scaling paths reference libyuv rather than defining it.
    "${AQUAWEBKIT_DEPS}/lib/libyuv.a"
    # The unversioned symlink, not the majored name: it records @rpath/libdav1d.7.dylib as the
    # load command either way, and this keeps dav1d's SOVERSION out of a second file.
    "${AQUAWEBKIT_DEPS}/lib/libdav1d.dylib"
    # libavformat's ISO base media muxer packages MediaRecorder's MP4 output
    # (MediaRecorderPrivateWriterMP4.cpp). The same three dylibs the media runtime already deploys
    # for gst-libav, linked through the unversioned symlink, which records the majored install name.
    "${AQUAWEBKIT_DEPS}/lib/libavformat.dylib"
    "${AQUAWEBKIT_DEPS}/lib/libavcodec.dylib"
    "${AQUAWEBKIT_DEPS}/lib/libavutil.dylib"
    "${AQUAWEBKIT_DEPS}/lib/libgcrypt.a"
    "${AQUAWEBKIT_DEPS}/lib/libtasn1.a"
    "${AQUAWEBKIT_DEPS}/lib/libgpg-error.a"
)

list(APPEND WebCore_PRIVATE_FRAMEWORK_HEADERS
    # the restored Dashboard-region support.
    rendering/style/StyleDashboardRegion.h
    style/values/non-standard/StyleDashboardRegions.h
    # GPUConnectionToWebProcess.cpp includes this alongside MediaSessionManagerCocoa.h for all of
    # PLATFORM(COCOA); the header guards its own body with PLATFORM(IOS_FAMILY), so on Mac it
    # contributes nothing but still has to resolve.
    platform/audio/ios/MediaSessionManagerIOS.h
    # The GPU process includes these two for all of PLATFORM(COCOA) while each guards its own body more
    # narrowly, so they contribute nothing to this build but still have to resolve.
    # AVAudioSessionCaptureDeviceManager.h is ENABLE(MEDIA_STREAM) && PLATFORM(IOS_FAMILY)
    # (RemoteAudioSessionProxy.cpp, RemoteAudioMediaStreamTrackRendererInternalUnitManager.cpp);
    # MediaPlayerPrivateMediaStreamAVFObjC.h is ENABLE(MEDIA_STREAM) && USE(AVFOUNDATION), and this
    # port's media engine is GStreamer (RemoteMediaPlayerManager.cpp).
    platform/mediastream/ios/AVAudioSessionCaptureDeviceManager.h
    platform/graphics/avfoundation/objc/MediaPlayerPrivateMediaStreamAVFObjC.h
    # export PlatformDynamicRangeLimitCocoa.h — the CADynamicRange limit helper
    # WebViewImpl.mm imports as <WebCore/PlatformDynamicRangeLimitCocoa.h>. Upstream's Xcode build finds
    # it by basename; the CMake port stages private headers by explicit list, so it must be named here.
    platform/graphics/ca/cocoa/PlatformDynamicRangeLimitCocoa.h
    # export NSURLUtilities.h — the restored (un-stubbed) WKShareSheet.mm imports it as
    # <WebCore/NSURLUtilities.h>. Upstream's Xcode build finds it by basename; the CMake port needs it named.
    platform/cocoa/NSURLUtilities.h
    # export TouchEvent.h (touch-event interface header).
    dom/TouchEvent.h
    # export EditingHTMLConverter.h (HTML serialization helper).
    editing/cocoa/EditingHTMLConverter.h
    # export NodeHTMLConverter.h and TextAttachmentForSerialization.h (HTML/attachment serialization).
    editing/cocoa/NodeHTMLConverter.h
    editing/cocoa/TextAttachmentForSerialization.h
    # export ContentChangeObserver.h and DOMTimerHoldingTank.h (page/cocoa observers).
    page/cocoa/ContentChangeObserver.h
    page/cocoa/DOMTimerHoldingTank.h
    # export WebTextIndicatorLayer.h (text-indicator layer).
    page/cocoa/WebTextIndicatorLayer.h
    # export CorrectionIndicator.h (autocorrection indicator UI).
    page/mac/CorrectionIndicator.h
    # export ScrollerMac.h/ScrollerPairMac.h (mac overlay-scroller painting).
    page/scrolling/mac/ScrollerMac.h
    page/scrolling/mac/ScrollerPairMac.h
    # export ScrollingTreePluginScrollingNodeMac.h.
    page/scrolling/mac/ScrollingTreePluginScrollingNodeMac.h
    # export WebCoreMainThread.h (main-thread helper) ahead of the platform headers.
    platform/WebCoreMainThread.h
    # export AudioUtilitiesCocoa.h and SpatialAudioExperienceHelper.h (audio helpers).
    platform/audio/cocoa/AudioUtilitiesCocoa.h
    platform/audio/cocoa/SpatialAudioExperienceHelper.h
    # export additional platform/cocoa headers (visual-effect/view/geolocation/CoreVideo) the WK build references.
    platform/cocoa/AppleVisualEffect.h
    platform/cocoa/CocoaView.h
    platform/cocoa/CocoaWritingToolsTypes.h
    platform/cocoa/CoreLocationGeolocationProvider.h
    platform/cocoa/CoreVideoExtras.h
    # export the ParentalControls content/URL-filter headers + PlatformTextAlternatives.h.
    platform/cocoa/ParentalControlsContentFilter.h
    platform/cocoa/ParentalControlsURLFilter.h
    platform/cocoa/ParentalControlsURLFilterParameters.h
    platform/cocoa/PlatformTextAlternatives.h
    # export the video-presentation/fullscreen + WebKitAvailability cocoa headers the WK build references.
    platform/cocoa/VideoFullscreenCaptions.h
    platform/cocoa/VideoPresentationLayerProvider.h
    platform/cocoa/VideoPresentationModel.h
    platform/cocoa/VideoPresentationModelVideoElement.h
    platform/cocoa/WebAVPlayerLayer.h
    platform/cocoa/WebAVPlayerLayerView.h
    platform/cocoa/WebKitAvailability.h
    # GameControllerSPI.h is a Private framework header in the Xcode project
    # (so <WebCore/GameControllerSPI.h> resolves there) but the CMake port omits it from the copy
    # list; ENABLE(GAMEPAD) is ON for this port, so it must be forwarded like the other SPI headers.
    platform/gamepad/cocoa/GameControllerSPI.h
    # export MediaPlaybackTargetWirelessPlayback.h (wireless playback target type).
    platform/graphics/MediaPlaybackTargetWirelessPlayback.h
    # export MediaPlayerPrivateAVFoundation.h (base AVFoundation media player).
    platform/graphics/avfoundation/MediaPlayerPrivateAVFoundation.h
    # AudioVideoRendererAVFObjC.h (exported just above) includes
    # <WebCore/WebAVSampleBufferListener.h>, so the forwarded copy needs its dependency forwarded too.
    # Upstream's Xcode build resolves it through header maps and never needs the explicit entry.
    platform/graphics/avfoundation/WebAVSampleBufferListener.h
    # export PlatformCALayerDelegatedContents.h and ContentsFormatCocoa.h (CA layer contents/format).
    platform/graphics/ca/PlatformCALayerDelegatedContents.h
    platform/graphics/ca/cocoa/ContentsFormatCocoa.h
    # export CGWindowUtilities.h (CGS window helpers).
    platform/graphics/cg/CGWindowUtilities.h
    # export IOSurfacePoolIdentifier.h.
    platform/graphics/cg/IOSurfacePoolIdentifier.h
    # export ImageBufferCGPDFDocumentBackend.h (CG PDF-document image buffer backend).
    platform/graphics/cg/ImageBufferCGPDFDocumentBackend.h
    # export ImageDecoderCG.h (CG image decoder).
    platform/graphics/cg/ImageDecoderCG.h
    # export PathCG.h (CG path helpers).
    platform/graphics/cg/PathCG.h
    # export AV1UtilitiesCocoa.h (AV1 codec utility helpers).
    platform/graphics/cocoa/AV1UtilitiesCocoa.h
    # export DynamicContentScalingDisplayList.h.
    platform/graphics/cocoa/DynamicContentScalingDisplayList.h
    # export additional graphics/cocoa headers (font/HEVC/media-enum/presentation) the WK build references.
    platform/graphics/cocoa/FontCascadeCocoaInlines.h
    platform/graphics/cocoa/HEVCUtilitiesCocoa.h
    platform/graphics/cocoa/IOSurfaceDrawingBuffer.h
    platform/graphics/cocoa/MediaPlayerEnumsCocoa.h
    platform/graphics/cocoa/NullPlaybackSessionInterface.h
    platform/graphics/cocoa/NullVideoPresentationInterface.h
    platform/graphics/cocoa/SystemFontDatabaseCoreText.h
    platform/graphics/cocoa/TextTrackRepresentationCocoa.h
    # export VideoTargetFactory.h (video presentation target creation).
    platform/graphics/cocoa/VideoTargetFactory.h
    # export AppKitControlSystemImage.h (AppKit control system-image drawing).
    platform/graphics/mac/AppKitControlSystemImage.h
    # export ScrollbarTrackCornerSystemImageMac.h (scrollbar corner system image).
    platform/graphics/mac/ScrollbarTrackCornerSystemImageMac.h
    # export the platform/ios headers the WK build references (shared iOS-named types/stubs).
    platform/ios/AbstractPasteboard.h
    platform/ios/DeviceOrientationUpdateProvider.h
    platform/ios/KeyEventCodesIOS.h
    platform/ios/LegacyTileCache.h
    platform/ios/LocalCurrentTraitCollection.h
    platform/ios/LocalizedDeviceModel.h
    platform/ios/PlatformEventFactoryIOS.h
    # export additional playback-session/video-presentation interface headers.
    platform/ios/PlaybackSessionInterfaceAVKitLegacy.h
    platform/ios/PlaybackSessionInterfaceIOS.h
    platform/ios/PlaybackSessionInterfaceTVOS.h
    platform/ios/QuickLook.h
    platform/ios/TileControllerMemoryHandlerIOS.h
    platform/ios/UIViewControllerUtilities.h
    platform/ios/VideoPresentationInterfaceAVKitLegacy.h
    platform/ios/VideoPresentationInterfaceIOS.h
    platform/ios/VideoPresentationInterfaceTVOS.h
    # export the remaining platform/ios shared headers referenced by the WK build.
    platform/ios/WebBackgroundTaskController.h
    platform/ios/WebCoreMotionManager.h
    platform/ios/WebEvent.h
    platform/ios/WebEventPrivate.h
    platform/ios/WebItemProviderPasteboard.h
    platform/ios/WebSQLiteDatabaseTrackerClient.h
    platform/ios/WebVideoFullscreenControllerAVKit.h
    # export the full WAK/WebThread header set (WAK*/WK*/WebCoreThread*) the WK build needs.
    platform/ios/wak/WAKAppKitStubs.h
    platform/ios/wak/WAKClipView.h
    platform/ios/wak/WAKResponder.h
    platform/ios/wak/WAKScrollView.h
    platform/ios/wak/WAKView.h
    platform/ios/wak/WAKWindow.h
    platform/ios/wak/WKContentObservation.h
    platform/ios/wak/WKGraphics.h
    platform/ios/wak/WKTypes.h
    platform/ios/wak/WKUtilities.h
    platform/ios/wak/WKView.h
    platform/ios/wak/WKViewPrivate.h
    platform/ios/wak/WebCoreThread.h
    platform/ios/wak/WebCoreThreadInternal.h
    platform/ios/wak/WebCoreThreadMessage.h
    # export WebCoreThreadSystemInterface.h (part of the WAK/WebThread headers built here).
    platform/ios/wak/WebCoreThreadSystemInterface.h
    # export VideoPresentationInterfaceMac.h (video presentation/fullscreen path).
    platform/mac/VideoPresentationInterfaceMac.h
    # WebNSAttributedStringExtras.h lives under platform/cocoa here (upstream path is platform/mac).
    platform/cocoa/WebNSAttributedStringExtras.h
    # export BaseAudioMediaStreamTrackRendererUnit.h (shared base for the audio renderer unit).
    platform/mediastream/cocoa/BaseAudioMediaStreamTrackRendererUnit.h
    # export the mac capture-source headers (getUserMedia camera/audio/screen capture).
    platform/mediastream/cocoa/AVVideoCaptureSource.h
    platform/mediastream/cocoa/BaseAudioCaptureUnit.h
    platform/mediastream/cocoa/CoreAudioCaptureDeviceManager.h
    platform/mediastream/cocoa/CoreAudioCaptureSource.h
    platform/mediastream/cocoa/CoreAudioCaptureUnit.h
    # export the ScreenCaptureKit capture headers.
    platform/mediastream/cocoa/ScreenCaptureKitCaptureSource.h
    platform/mediastream/cocoa/ScreenCaptureKitSharingSessionManager.h
    # export RangeResponseGenerator.h (byte-range media response handling).
    platform/network/cocoa/RangeResponseGenerator.h
    # export WebRTCVideoDecoder.h (libwebrtc video-codecs path).
    platform/video-codecs/cocoa/WebRTCVideoDecoder.h
    # export RenderThemeMac.h (restored Aqua form-control theme; needed by the WK build).
    rendering/mac/RenderThemeMac.h
)

list(APPEND WebCore_PRIVATE_INCLUDE_DIRECTORIES
    "${WEBCORE_DIR}/crypto/gcrypt"
    # crypto/cocoa header dir for CryptoUtilitiesCocoa.h — still needed by the WebRTC
    # SFrame transformer (CommonCrypto AES-CTR helper), distinct from the libgcrypt WebCrypto impl.
    "${WEBCORE_DIR}/crypto/cocoa"
    # headers for everything AquaWebKitSupport/deps/build_deps.sh builds
    # that WebCore compiles against — libgcrypt/libtasn1/libgpg-error (WebCrypto), brotli,
    # woff2, libwebp, libavif, libxml2.
    "${AQUAWEBKIT_DEPS}/include"
    # upstream's CMake lists platform/graphics/mac but not its controls/ subdirectory
    # (nor the two directories below), so a bare `#import "ImageControlsButtonMac.h"` (RenderThemeMac.mm,
    # ControlFactoryMac.mm) does not resolve on the CMake port -- Apple builds this tree with Xcode, whose
    # header maps make every header reachable by basename regardless of directory. Nothing 10.9-specific;
    # it is a gap in the CMake port that only shows once ENABLE(SERVICE_CONTROLS) compiles those includes.
    #
    # Name the directories rather than keeping flat-path copies of the headers in Source/WebCore/: a copy
    # does not track the original, and one that sits outside its own directory cannot resolve its sibling
    # includes (ImageControlsButtonMac.h `#import "ControlMac.h"`).
    "${WEBCORE_DIR}/platform/graphics/mac/controls"
    "${WEBCORE_DIR}/platform/graphics/cocoa/controls"
    "${WEBCORE_DIR}/Modules/applepay-ams-ui"
    # Same gap, same fix: RenderThemeCocoa.mm resolves a bare `#import "DrawGlyphsRecorder.h"` whose
    # canonical home is platform/graphics/coretext/ (the only entries this file had for that directory
    # were SOURCES, never an include path).
    "${WEBCORE_DIR}/platform/graphics/coretext"
    "${WEBCORE_DIR}/platform/image-decoders"
    "${WEBCORE_DIR}/platform/image-decoders/webp"
    # USE_AVIF is ON here, so ScalableImageDecoder.cpp resolves a bare
    # `#include "AVIFImageDecoder.h"`. Upstream's Mac build never compiles that branch.
    "${WEBCORE_DIR}/platform/image-decoders/avif"
    # Likewise for `#include "JPEGXLImageDecoder.h"` under USE_JPEGXL.
    "${WEBCORE_DIR}/platform/image-decoders/jpegxl"
    # Same gap: MediaPlayerPrivateGStreamer.cpp resolves a bare `#include "GStreamerMediaStreamSource.h"`
    # from platform/mediastream/gstreamer, and GStreamerCommon.cpp reaches "ApplicationGLib.h" in
    # platform/glib, whose ApplicationGLib.cpp this port builds. Only the GTK and WPE ports list these
    # directories as include paths. No basename in either is reachable from a directory already on this list.
    "${WEBCORE_DIR}/platform/mediastream/gstreamer"
    "${WEBCORE_DIR}/platform/glib"
    "${WEBCORE_DIR}/platform/ios"
    "${LIBWEBM_STAGED_INCLUDE}"
    "${LIBWEBM_STAGED_INCLUDE}/webm"
)

# upstream ships 0-byte husks at accessibility/AXIsolatedTree.{h,cpp} beside the real
# pair in accessibility/isolatedtree/, and lists accessibility first. Xcode's header maps resolve a bare
# `#include "AXIsolatedTree.h"` to the real file; the CMake port resolves it to the husk, so Page.cpp sees
# an incomplete AXIsolatedTree wherever ENABLE_ACCESSIBILITY_ISOLATED_TREE is on -- upstream's CMake ports
# keep it off, so only this port reaches it. Search the real directory first. AXIsolatedTree.h is the one
# basename it carries that any other directory on this list also carries.
list(REMOVE_ITEM WebCore_PRIVATE_INCLUDE_DIRECTORIES "${WEBCORE_DIR}/accessibility/isolatedtree")
list(INSERT WebCore_PRIVATE_INCLUDE_DIRECTORIES 0 "${WEBCORE_DIR}/accessibility/isolatedtree")

# #137: the text-track container and the WebVTT cue display tree are styled by
# modern-media-controls/controls/text-tracks.css, which upstream injects into the media element's shadow
# root together with the rest of ModernMediaControls.css. The classic controls this port serves inject
# nothing, so the sheet is compiled separately and Style::UserAgentStyle adds it at document scope.
# make-css-file-arrays.pl derives the array name from the basename via (\w+)\.css, which stops at the
# hyphen; copy it under a name that yields mediaTextTracksUserAgentStyleSheet.
add_custom_command(
    OUTPUT ${WebCore_DERIVED_SOURCES_DIR}/mediaTextTracks.css
    DEPENDS ${WEBCORE_DIR}/Modules/modern-media-controls/controls/text-tracks.css
    COMMAND ${CMAKE_COMMAND} -E copy_if_different
        ${WEBCORE_DIR}/Modules/modern-media-controls/controls/text-tracks.css
        ${WebCore_DERIVED_SOURCES_DIR}/mediaTextTracks.css
    VERBATIM)

list(APPEND WebCore_USER_AGENT_STYLE_SHEETS
    # #68: classic Safari 7 / Mavericks media-controls stylesheet.
    # make-css-file-arrays.pl derives the array name from the basename, so this emits
    # mediaControlsAppleUserAgentStyleSheet, which RenderThemeCocoa serves on the 10.9
    # deployment target instead of ModernMediaControlsUserAgentStyleSheet.
    ${WEBCORE_DIR}/Modules/mediacontrols/mediaControlsApple.css
    ${WebCore_DERIVED_SOURCES_DIR}/mediaTextTracks.css
)

# --------------------------------------------------------------------------
# stale entries in upstream's own PlatformMac.cmake — upstream lists these files
# but ships no file at those paths (moved or deleted upstream without updating the CMake Mac port, the
# same staleness behind its pre-rename VideoFullscreenManager[Proxy] message-file names). Withheld
# here so no file has to exist to satisfy them. Nothing includes any of these headers.
# --------------------------------------------------------------------------
list(REMOVE_ITEM WebCore_PRIVATE_FRAMEWORK_HEADERS
    platform/ios/PlaybackSessionInterfaceAVKit.h
    platform/cocoa/PlatformView.h
    # NOTE: upstream really does list this .mm under the framework-headers variable, not SOURCES.
    platform/cocoa/PublicSuffixCocoa.mm
    platform/graphics/cocoa/MediaPlaybackTargetContext.h
    platform/graphics/mac/SwitchingGPUClient.h
    platform/mac/VideoFullscreenInterfaceMac.h
)

list(REMOVE_ITEM WebCore_SOURCES
    platform/cocoa/RuntimeApplicationChecksCocoa.mm
    platform/graphics/cocoa/FontCascadeCocoa.cpp
    platform/graphics/mac/FloatPointMac.mm
    platform/graphics/mac/FloatSizeMac.mm
    platform/graphics/mac/ImageMac.mm
    platform/graphics/mac/IntPointMac.mm
    platform/graphics/mac/IntSizeMac.mm
)


# PlatformMac.cmake's lists name TextIndicatorWindow.{mm,h}, which live in WebKitLegacy.
list(REMOVE_ITEM WebCore_SOURCES page/mac/TextIndicatorWindow.mm)
list(REMOVE_ITEM WebCore_PRIVATE_FRAMEWORK_HEADERS page/mac/TextIndicatorWindow.h)

# PDFDocumentImage draws PDF images through hayro: platform/graphics/hayro, which deps/build_deps.sh builds
# into libwk_pdf.dylib and PDFDocumentImageHayro.cpp loads on first use.
list(APPEND WebCore_SOURCES ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/graphics/cg/PDFDocumentImageHayro.cpp)

# The Cocoa curl transport: curl carries every HTTP(S) transfer while WebCore's CF platform types stay
# selected, and ExternalURLRewrite retargets the connection of each HTTP(S) request those transfers send.
# These are this backport's own sources, so they live with the rest of the 10.9 glue;
# platform/network/cocoa is already on the private include path above.
find_package(CURL 8.22 REQUIRED)
find_library(COCOA_CURL_SSL_LIBRARY ssl PATHS "${AQUAWEBKIT_DEPS}/lib" NO_DEFAULT_PATH REQUIRED)
find_library(COCOA_CURL_CRYPTO_LIBRARY crypto PATHS "${AQUAWEBKIT_DEPS}/lib" NO_DEFAULT_PATH REQUIRED)
# The transfer decodes response bodies itself (CocoaCurlContentDecoder): the zlib WebCore links as
# ZLIB::ZLIB, the vendored brotli the polyfill archive's consumers already link, and the zstd curl loads.
find_library(COCOA_CURL_ZSTD_LIBRARY zstd PATHS "${AQUAWEBKIT_DEPS}/lib" NO_DEFAULT_PATH REQUIRED)
list(APPEND WebCore_LIBRARIES CURL::libcurl ${COCOA_CURL_SSL_LIBRARY} ${COCOA_CURL_CRYPTO_LIBRARY} ${COCOA_CURL_ZSTD_LIBRARY})
list(APPEND WebCore_SOURCES
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/network/cocoa/CocoaCurlContentDecoder.cpp
    ${WEBCORE_DIR}/platform/network/curl/CookieUtil.cpp
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/network/cocoa/CocoaCookie.mm
    ${WEBCORE_DIR}/platform/network/curl/CurlMultipartHandle.cpp
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/network/cocoa/CocoaCurlAuthentication.mm
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/network/cocoa/CocoaCurlConnection.mm
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/network/cocoa/CocoaCurlMultipartHandle.cpp
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/network/cocoa/CocoaCurlProxyConfiguration.mm
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/network/cocoa/CocoaCurlProxyResolver.mm
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/network/cocoa/CocoaCurlResourceHandle.mm
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/network/cocoa/CocoaCurlScheduler.mm
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/network/cocoa/CocoaCurlSocketStream.mm
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/network/cocoa/CocoaCurlTLS.mm
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/network/cocoa/CocoaCurlTransfer.mm
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/network/cocoa/CocoaMIMESniffing.cpp
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/network/cocoa/ExternalURLRewrite.mm
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/network/cocoa/HTTPStrictTransportSecurityStore.mm
)
list(APPEND WebCore_PRIVATE_FRAMEWORK_HEADERS
    platform/network/curl/CookieUtil.h
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/network/cocoa/CocoaCookie.h
    platform/network/curl/CurlMultipartHandle.h
    platform/network/curl/CurlMultipartHandleClient.h
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/network/cocoa/CocoaCurlAuthentication.h
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/network/cocoa/CocoaCurlConnection.h
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/network/cocoa/CocoaCurlMultipartHandle.h
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/network/cocoa/CocoaCurlProxyConfiguration.h
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/network/cocoa/CocoaCurlProxyResolver.h
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/network/cocoa/CocoaCurlResourceHandle.h
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/network/cocoa/CocoaCurlResourceRequest.h
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/network/cocoa/CocoaCurlScheduler.h
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/network/cocoa/CocoaCurlSocketGate.h
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/network/cocoa/CocoaCurlSocketStream.h
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/network/cocoa/CocoaCurlTLS.h
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/network/cocoa/CocoaCurlTransfer.h
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/network/cocoa/CocoaDownloadTransport.h
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/network/cocoa/CocoaMIMESniffing.h
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/network/cocoa/ExternalURLRewrite.h
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/network/cocoa/HTTPStrictTransportSecurityStore.h
)

# CookieUtil uses only platform-independent Cookie fields; enable its curl grammar in this unit.
set_source_files_properties(${WEBCORE_DIR}/platform/network/curl/CookieUtil.cpp PROPERTIES COMPILE_DEFINITIONS USE_CURL=1)
# CurlMultipartHandle uses only WTF and platform-independent WebCore types; its MIME framing is compiled the same way.
set_source_files_properties(${WEBCORE_DIR}/platform/network/curl/CurlMultipartHandle.cpp PROPERTIES COMPILE_DEFINITIONS USE_CURL=1)

list(APPEND WebCore_PRIVATE_INCLUDE_DIRECTORIES "${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/graphics/gstreamer/mse")
list(APPEND WebCore_SOURCES
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/graphics/gstreamer/mse/MediaRestreamSource.cpp
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/graphics/gstreamer/mse/MediaRestreamCapture.cpp
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/graphics/gstreamer/mse/MediaRestreamSubtitles.cpp
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/graphics/gstreamer/mse/MediaRestreamResources.cpp
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/graphics/gstreamer/mse/MediaRestreamSegmenter.cpp
)
list(APPEND WebCore_PRIVATE_FRAMEWORK_HEADERS
    ${WebCore_DERIVED_SOURCES_DIR}/JSTextTrack.h
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/graphics/gstreamer/mse/MediaRestreamFrameQueue.h
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/graphics/gstreamer/mse/MediaRestreamSource.h
    ${AQUAWEBKIT_SUPPORT}/source/WebCore/platform/graphics/gstreamer/mse/MediaRestreamSegmenter.h
)
