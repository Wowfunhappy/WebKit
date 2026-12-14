# Canvas video source color space

`bash AquaWebKitSupport/tests/video-frame-color-space/run-native.sh` uses the native
10.9 frameworks without WebKit polyfills. It measures VideoToolbox's pixel transfer of
identical BGRA pixels to BT709: the transfer fails without source metadata, succeeds
with their sRGB profile, and produces a different correct conversion with an explicit
calibrated gamma1.8 profile. That is the native behavior the polyfill layer's
`VTPixelTransferSessionTransferImage` (`polyfill/polyfills/c/VideoToolbox.c`) answers to.

After building/installing WebKit, run `http/wpt/mediarecorder/MediaRecorder-requestData.html`
through the coordinated layout runner. Its canvas capture enters
`VideoFrame::createFromPixelBuffer` and VP8 encoding, the path on which the native
transfer returns `kVTInsufficientSourceColorDataErr` for a source named only by its
color tags. `http/wpt/webcodecs/copyTo-same-decoder.html` covers the raw RGBA producer
followed by VP8 encoding.
