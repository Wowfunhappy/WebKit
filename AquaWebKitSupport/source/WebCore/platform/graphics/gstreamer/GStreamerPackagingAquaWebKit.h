// This port's GStreamer setup around gst_init(): what a sandboxed process needs before gst_init()
// scans plugins, and the element ranks applied once it returns.

#pragma once

namespace WebCore {

void configureGStreamerForSandbox();
void configureGStreamerFeatureRanks();

} // namespace WebCore
