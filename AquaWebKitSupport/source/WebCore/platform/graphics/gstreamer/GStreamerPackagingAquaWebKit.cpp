#include "config.h"
#include "GStreamerPackagingAquaWebKit.h"

#if USE(GSTREAMER)

#include "GRefPtrGStreamer.h"
#include <gst/gst.h>
#include <wtf/RuntimeApplicationChecks.h>

namespace WebCore {

// A sandboxed WebKit process can neither fork nor write its home directory. Registry scanning forks a
// helper by default, so GStreamer scans in-process. ORC, GStreamer's code generator, maps the code it
// generates from a file in $XDG_RUNTIME_DIR and tries $HOME when it is unset; the GLib ports' sandbox
// launcher sets it for each child, and this process's private temporary directory is the counterpart its
// sandbox grants. An application hosting WebKit keeps its own environment, and ORC there uses its $HOME.
// The registry cache is in _CS_DARWIN_USER_CACHE_DIR, this runtime's libgstreamer's own default
// (deps/patches/README.md).
void configureGStreamerForSandbox()
{
#if PLATFORM(COCOA)
    gst_registry_fork_set_enabled(FALSE);

    std::array<char, PATH_MAX> temporaryDirectory;
    if (processType() && confstr(_CS_DARWIN_USER_TEMP_DIR, temporaryDirectory.data(), temporaryDirectory.size()) > 0)
        g_setenv("XDG_RUNTIME_DIR", temporaryDirectory.data(), FALSE);
#endif
}

// AAC decodes in fdkaacdec, on the FDK AAC library AquaWebKitSupport/deps ships, which decodes the
// object types avdec_aac does and MPEG-D USAC. The parsers ranked NONE are for formats with no decoder
// here (AMR, SBC, WavPack, H.266, JPEG 2000, PNG), raw media no demuxer here outputs unaligned, and
// MCC/SCC caption files, so decodebin never plugs them.
void configureGStreamerFeatureRanks()
{
    if (GRefPtr factory = adoptGRef(gst_element_factory_find("fdkaacdec")))
        gst_plugin_feature_set_rank(GST_PLUGIN_FEATURE_CAST(factory.get()), GST_RANK_PRIMARY + 1);
    for (auto* elementName : { "amrparse", "sbcparse", "wavpackparse", "h266parse", "jpeg2000parse", "pngparse",
        "unalignedaudioparse", "unalignedvideoparse", "mccparse", "sccparse" }) {
        if (GRefPtr factory = adoptGRef(gst_element_factory_find(elementName)))
            gst_plugin_feature_set_rank(GST_PLUGIN_FEATURE_CAST(factory.get()), GST_RANK_NONE);
    }
}

} // namespace WebCore

#endif // USE(GSTREAMER)
