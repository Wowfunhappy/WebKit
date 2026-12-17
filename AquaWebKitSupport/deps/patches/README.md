# Source patches

Patches `build_deps.sh` applies to the source trees it unpacks, on the run that unpacks them and before that module is configured (search it for `patches/`); every patch here is named explicitly and none is optional. Each patch fixes a bug or
over-strict behavior in GStreamer's **own** source — never a workaround that belongs in WebKit. Regenerate a patch against the pristine upstream tarball if its target version changes.

**If you find yourself wanting to add a new patch here, you are probably doing something wrong!** Consider:
- Is the thing you are trying to fix _really_ broken upstream for hundreds of thousands of users without anyone noticing? If not, it's probably a bug in our code, which we should fix in our code.
- Is it possible to upgrade to a newer version of the dependency instead of patching the old one? If so, it's probably better to upgrade.

## glib-macos-deployment-target.patch

**Target:** `glib-2.90.2`, `meson.build`
**Applied to:** GLib (libglib, libgobject, libgio, libgmodule, libgthread, libgirepository)

GLib's meson build stops with "GLib requires macOS 10.13 or later" when the deployment target is lower (GLib issue #3441). This runtime deploys to 10.9, so the patch removes that check. What GLib calls that 10.9 lacks is defined by the gap archive build_deps.sh force-loads into every media library: `openat`, `fstatat`, `fdopendir`, `faccessat` and `utimensat`, which GLib imports weakly from libSystem, and `LSCopyApplicationURLsForBundleIdentifier` and `LSCopyDefaultApplicationURLForContentType`, which gosxappinfo calls (`polyfill/polyfills/shared/launchservices.c` builds them on 10.9's LaunchServices). The undefined-references step at the end of build_deps.sh fails the build if any import of the deployed runtime has no definition on 10.9.

## gstreamer-multiqueue-ready-pad-activation.patch

**Target:** GStreamer 1.28.10, `plugins/elements/gstmultiqueue.c`

A requested multiqueue pad activates and starts a streaming task only when the
target state is PAUSED or PLAYING. This follows GStreamer's
[state contract](https://gstreamer.freedesktop.org/documentation/additional/design/states.html):
READY has inactive pads and stopped streaming threads, including pads requested
after a PAUSED-to-READY transition.

During decodebin3 shutdown, an incoming track can request a multiqueue pad after
the child reaches READY and before the bin deactivates its inputs. Starting that
pad in READY leaves a streaming task alive when `gst_decodebin3_reset()` takes
the selection lock and frees its slots. Slot destruction joins the task, while
the task's stream-start probe waits for that same selection lock. The WK1
`mediasource-detach.html` timeout has this lock cycle.

`AquaWebKitSupport/tests/multiqueue-pad-states.sh` checks pad and task state in
NULL, READY, PAUSED, PLAYING and after returning to READY, then recreates the
track-announcement window through decodebin3's normal input path 1000 times.

## gst-plugins-base-decodebin3-slot-lock-order.patch

**Target:** gst-plugins-base 1.28.10, `gst/playback/gstdecodebin3.c`

Input-side slot allocation takes multiqueue's state lock before decodebin's
selection lock. Multiqueue's PAUSED-to-READY transition owns its state lock while
joining output tasks, whose stream-start probes need the selection lock. Taking
the locks in the opposite order while a new track requests a pad forms a
three-thread cycle. A repeated WK1 `mediasource-detach.html` run captures all three
waiters. This order covers stream-start and input unblocking, which can allocate
a slot. The nested state acquisition inside multiqueue is recursive. Pad removal
examines only the existing slot whose input matches the removed stream, under
the selection lock; reset can leave that list empty. This lookup follows
[MR !12859](https://gitlab.freedesktop.org/gstreamer/gstreamer/-/merge_requests/12859)
and retains the existing drained-slot removal.

## gstreamer-pad-push-probe-deactivation.patch

**Target:** GStreamer 1.28.10, `gst/gstpad.c` and `tests/check/gst/gstpad.c`

This is upstream commit
[df4a8353acda5b08f80a6ccfecb747ab4e8d5589](https://gitlab.freedesktop.org/gstreamer/gstreamer/-/commit/df4a8353acda5b08f80a6ccfecb747ab4e8d5589),
from open MR !12859 for issue #4138, including its tests. The commit follows
the provenance header with its hunks positioned for 1.28.10; the recipe uses
`-p3` for its monorepo paths.

`gst_pad_push_data()` rechecks flushing after each of its three sticky-event
checks. Sticky-event handling and probe callbacks release the pad object lock,
allowing deactivation to clear the sticky events. Each recheck returns
`GST_FLOW_FLUSHING` before a later probe group or the peer receives the data.
The upstream `test_push_flushing_in_block_probe` and
`test_push_flushing_in_buffer_probe` cover buffers and buffer lists.

`AquaWebKitSupport/tests/multiqueue-pad-states.sh` treats WARNING and CRITICAL
logs as fatal. It checks deactivation during blocking and ordinary probes,
with successful relinking controls, then runs the pad-state and decodebin
teardown cases.

## gst-plugins-bad-vtenc-h264-profile-caps.patch

**Target:** gst-plugins-bad 1.28.10, `sys/applemedia/vtenc.c`

The H.264 source template lists Main, Baseline, constrained Baseline and High, matching vtenc's VideoToolbox profile mappings. The native compression session's supported-value list contains Baseline, Main and High families; constrained Baseline uses the Baseline mapping. High 10, High 4:2:2 and High 4:4:4 are distinct profiles, so prefix matching them to High overstates support. WebKit's registry scanner queries these templates before creating an encoder. Main is first in the list to preserve the unconstrained encoder default.

For constrained-Baseline requests, output caps preserve the native SPS constraint flags. The Baseline encoder emits these constraints; clearing them labels its output as plain Baseline and prevents negotiation with constrained-Baseline peers. Ordinary Baseline requests retain the broader Baseline caps.

`AquaWebKitSupport/tests/video-encoder-profile-caps.sh` checks profile acceptance, rejection, the default, and four-frame encoding for all four advertised profiles against the published plugin.

## gst-plugins-bad-vtdec-h264-reorder-bound.patch

**Target:** gst-plugins-bad 1.28.10, `sys/applemedia/vtdec.c`

The VideoToolbox adapter's output queue uses the SPS reorder bound, as WebKit's
Apple `ComputeH264ReorderSizeFromSPS` does. Reference-frame storage and output
reordering are different: the ordinary WPT High-profile H.264 fixture declares
three reference frames, picture-order type 2 and zero reorder frames. VideoToolbox
returns its first decoded picture immediately, and the adapter must publish it
without requiring more input or an end-of-stream flush. VUI restrictions and
intra-profile constraints bound the queue; other streams retain the existing
conservative DPB bound. Submission completion ordering still precedes PTS sorting.

`AquaWebKitSupport/tests/video-decoder-reordering.sh` checks single-frame delivery
without EOS and presentation ordering for the upstream B-frame fixture.

## gst-plugins-bad-vtdec-hw-hardware-caps-probe.patch

**Target:** `gst-plugins-bad-1.28.10`, `sys/applemedia/vtdec.c`
**Applied to:** libgstapplemedia (vtdec_hw)

`vtdec_hw` (rank primary+1, above `avdec_h264`) inherits `vtdec`'s sink pad template, which advertises every codec whether or not the machine can hardware-decode it. On a machine with no hardware decoder for the codec (any VM; H.264-only-era Macs asked for HEVC), `VTDecompressionSessionCreate(RequireHardware)` fails with **-8973** (10.9's legacy spelling of `kVTCouldNotFindVideoDecoderErr`).

The template is what every caller that does not instantiate the element reads. WebKit's `GStreamerRegistryScanner` picks a decoder factory out of factory templates, preferring the `Hardware` klass — `vtdec_hw`. `ImageDecoderGStreamer` then creates that factory and `GStreamerElementHarness` links its own pad straight into the decoder's sink pad with no accept-caps fallback: the link answers `GST_PAD_LINK_NOFORMAT`, the first buffer push returns `GST_FLOW_NOT_LINKED`, and an mp4 loaded as an image (`fast/images/animated-image-mp4.html`) decodes no frames at all. Through `decodebin3` the same claim surfaces later and harder: its candidate window closes after a caps-less READY→PAUSED succeeds, so `vtdec_hw`'s `set_format` error passes through unfiltered and kills every MSE, blob and mediastream pipeline `playbin3` builds, while a working software decoder sits one rank below.

The patch gives `vtdec_hw` its own sink template carrying only the codecs a `RequireHardware` decompression session can actually be created for, probed once per codec type with a bare `CMVideoFormatDescription` (measured: the bare-description software session succeeds while RequireHardware answers -8973, so the probe isolates hardware availability, not description validity). A status naming the decoder missing is cached; one reporting it busy or malfunctioning describes this instant rather than the machine, so the codec keeps its caps and the next query asks again. With the codec gone from the template, template readers select the next factory and decodebin3's accept-caps check fails inside its candidate window. On machines whose VideoToolbox does hardware-decode the codec, the probe succeeds and `vtdec_hw` keeps its caps, rank and hardware path.

## gst-plugins-bad-vtdec-109-sink-template-codecs.patch

**Target:** `gst-plugins-bad-1.28.10`, `sys/applemedia/vtdec.c`
**Applied to:** libgstapplemedia (vtdec, vtdec_hw)

vtdec's static sink template advertises VP9, AV1 and HEVC, and the template is what the registry serves to capability queries — WebKit's `GStreamerRegistryScanner` answers `MediaSource.isTypeSupported`, `canPlayType` and MediaCapabilities from factory templates, never from an instantiated element, and `PlatformMediaEngineConfigurationFactoryGStreamer` reports `powerEfficient` straight from the matched factory's `Hardware` klass.

10.9's VideoToolbox decodes none of the three on any hardware. The supplemental-decoder mechanism vtdec gates VP9 and AV1 on is macOS 11+; HEVC decode arrived in 10.13; and `VTIsHardwareDecodeSupported` is itself 10.13+ (the gap-archive definition probes a `RequireHardware` session, so it answers false on every 10.9 machine). Measured on this host, a VideoToolbox HEVC session fails outright — `VTDecompressionSessionCreate` returns **-12906** — while vtdec's own `getcaps` already strips VP9 and AV1 before negotiation.

With the template claiming what the machine then denies, the scanner reported decoders that can never instantiate and called their software fallback power-efficient: sites offered AV1 or HEVC on the strength of that answer streamed video that decodes in software (HEVC, via `avdec_h265`) or not at all (AV1 embeds played audio over black frames, the branch sitting undecodable behind a parser). Removing the three entries makes the registry agree with the machine, so those codecs are reported unsupported-by-VideoToolbox and `powerEfficient` is no longer asserted for a software decode path. H.264/MPEG-2/JPEG/ProRes stay: those go through the per-codec `RequireHardware` probe above or plain vtdec's software session, which 10.9's VideoToolbox does provide.

## gst-plugins-bad-vtenc-hardware-encoder-probe.patch

**Target:** `gst-plugins-bad-1.28.10`, `sys/applemedia/vtenc.c`
**Applied to:** libgstapplemedia (every vtenc element)

`gst_vtenc_register()` registers an element per codec whether or not this machine's VideoToolbox has an encoder for it, and a registered factory is what capability queries are answered from — `GStreamerRegistryScanner` reads encoder support off factory templates, never off an instantiated element, and reports `powerEfficient` from the matched factory's `Hardware` klass. Two codecs the registry claims cannot be backed here:

- **HEVC, on any 10.9 machine.** HEVC encode arrived in 10.13; `VTCopyVideoEncoderList` on 10.9 lists ProRes, H.263, H.264, JPEG and raw only, and `VTCompressionSessionCreate` answers **-12908** (`kVTCouldNotFindVideoEncoderErr`) for `hvc1` and `muxa`. With `vtenc_h265`, `vtenc_h265a` and their `_hw` variants registered, `RTCRtpSender.getCapabilities("video")` offered `video/H265`, so a peer that accepted it got a sender whose encoder cannot be created.
- **Hardware H.264, per machine.** `vtenc_h264_hw` is rank primary with klass `Hardware`, and `hasElementForCaps` stops at the first `Hardware`-klass candidate — so on a machine whose `RequireHardware` `avc1` session answers -12908, `MediaCapabilities.encodingInfo()` reported `powerEfficient` for an H.264 encode with no hardware behind it.

Both are the one defect — the registry advertising an encoder VideoToolbox cannot back — and one half is per-machine, since Macs with QuickSync do hardware-encode H.264 under 10.9. So the answer is measured: `gst_vtenc_register()` creates a compression session for the element's codec type carrying the element's own hardware-only requirement, and registers the element only if that succeeds. The result is cached per codec type per hardware-only setting, so the seven registrations cost one session creation each on registry rebuild (measured 6.7 ms for the first, which pays the framework warm-up the first real session would pay anyway, then 0.01–0.04 ms). This is the shape `vtdec` already uses to gate VP9/AV1 on `VTIsHardwareDecodeSupported`, and the shape this file already uses to ask the runtime with `__builtin_available`. On a machine whose VideoToolbox does back the codec the probe succeeds and the element keeps its rank, klass and path.

H.265 still decodes through `avdec_h265`; `h265parse` and `rtph265pay/depay` are unaffected.

## gst-plugins-bad-vtenc-drain-queued-frames.patch

**Target:** `gst-plugins-bad-1.28.10`, `sys/applemedia/vtenc.c`, `sys/applemedia/vtenc.h`
**Applied to:** libgstapplemedia (every vtenc element)

`gst_vtenc_drain_encoder()` runs `VTCompressionSessionCompleteFrames()`, whose output callbacks queue the remaining frames for the output loop, and then calls `gst_vtenc_pause_output_loop()` under the comment "This will only pause after all frames are out". `gst_pad_pause_task()` stops the `GstTask` before its next iteration, so a frame queued after the loop's last pass stays in `output_queue`: a drain (EOS, caps change) loses it, and a flush leaves it to be pushed after `FLUSH_STOP`, ahead of the next segment. 10.9's H.264 encoder refuses `kVTCompressionPropertyKey_RealTime` and holds about nine frames, all of which `CompleteFrames` delivers just before the pause.

The drain now waits on `queue_cond` until `output_queue` is empty, a pause is requested, or the loop has stopped. A loop that meets a downstream error pauses its own task and only then, under `queue_mutex`, sets `output_stopped` and broadcasts, so a frame the output callback queues after the loop's last pass never leaves the drain waiting on a loop that will not run. A flush drain that finds the error — `downstream_ret`, written under the stream lock the drain holds — first waits for `output_stopped`, then clears it under `queue_mutex` before resuming the task, so the stopping loop's own pause cannot land after that resume. The loop's per-pop wake and `gst_vtenc_pause_output_loop()`'s wake are broadcasts, because the enqueue callback waits on the same condition.

Measured deterministically with a throwaway build whose loop sleeps at two points: between the end of one pass and the next (`VTENC_DIAG_LOOP_SLEEP_US`), and between the error branch's stream unlock and `gst_pad_pause_task()` (`VTENC_DIAG_ERR_SLEEP_US`), through a `GStreamerElementHarness`-shaped pipeline. With a 300 ms pass gap and 12 frames then EOS, the unpatched element drained 7, 7 and 6 frames and the patched one 12, 12 and 12. With the harness sink failing on the first frame of the EOS drain and a 1 s gap before the loop pauses itself, a drain that waits on the task state instead of `output_stopped` never returned in 3 of 3 runs, and this one returned in 3 of 3.

## gst-plugins-bad-fdkaacdec-output-delay-and-clipping.patch

**Target:** gst-plugins-bad 1.28.10, `ext/fdkaac/gstfdkaacdec.{c,h}`

FDK AAC returns each frame's samples `CStreamInfo.outputDelay` samples after the frame that
carried them, and fdkaacdec finishes every frame with the decoder's latest output, so its audio
runs that far behind its timestamps; it also ignores the `GstAudioClippingMeta` qtdemux attaches
for iTunes gapless priming and padding.

With FDK's defaults the delay is 1685 samples on AAC-LC: 1024 for energy-interpolation
concealment, which looks one frame ahead, and 661 for the 15 ms PCM limiter. Both hold decoded
audio back, so where data stops without EOS (an MSE buffered end) that audio never plays and
playback halts short of the buffered range; `media-source-stalled-holds-sleep-assertion` and
`media-managedmse-append` fail that way. The decoder uses noise-substitution concealment and no
limiter, which leaves the codec's own delay: 0 for AAC-LC and USAC, 962 for SBR.

The decoder queues one record per input frame with that frame's clipping, discards `outputDelay`
samples at each stream start or flush, and hands out each frame's samples, trimmed by its
clipping, as they come out (`gst_audio_decoder_finish_subframe`), finishing the frame with its
last ones; the base class times them from that frame's timestamp. So only `outputDelay` samples
are ever held back, the SBR tail 10.9's AudioToolbox holds too (21.8 ms at 44.1 kHz), and an MSE
buffered end still reads as a stall: WebKit's GStreamer player treats less than one 23.976 fps
frame (41.7 ms) left before the buffered end as no future data. Draining takes the delayed
samples with `AACDEC_FLUSH` until every queued frame has its own. A decode error's output is FDK's
concealment (`IS_OUTPUT_VALID`), and it is used, since it carries earlier frames' delayed samples.
The latency is the output delay. GstAudioDecoder drops its queued frames on
FLUSH_STOP but calls `flush()` only once it has output samples, so the decoder's `sink_event`
does what `flush()` does on FLUSH_STOP. When the decoder reports a new format without a caps
change, the earlier frames take the samples already decoded under the old caps; FDK restarts on
the new configuration, and its first `outputDelay` samples there are neither format's audio (the
rest matches a fresh decode exactly), so the delay skip begins again. Channels are reordered as
samples are decoded, so pending samples always carry their own format.

Measured against avdec_aac on the layout-test AAC-LC media: zero lag by cross-correlation and the
same sample count; `silence.m4a` (iTunSMPB 2112/680) yields its 57624 valid samples. On HE-AAC
the output is 962 samples earlier than avdec_aac's: FDK removes the SBR decoder delay, which leaves
the source offset at the encoder's `nDelayCore`, the delay gapless edit lists carry, where 10.9's
AudioToolbox lands too (ADTS through `afconvert`: 2048 LC, 4095 HE v1, 6143 HE v2).

## gst-libav-register-libdav1d.patch

**Target:** `gst-libav-1.28.10`, `ext/libav/gstavviddec.c`
**Applied to:** libgstlibav

gst-libav's decoder registration skips every FFmpeg decoder whose name starts with `lib`, on the stated premise that "we have native gstreamer plugins for all of those libraries anyway". This runtime has no native AV1 decoder for that rule to point at: gst-plugins-bad 1.28 carries no dav1d wrapper (`dav1ddec` lives in gst-plugins-rs, which is not part of this build), its `ext/aom` needs a libaom this build does not vendor, and FFmpeg's native `av1` decoder is hardware-only (gst-libav skips it by name for exactly that reason). The FFmpeg built here links dav1d (`--enable-libdav1d`), so the wrapper codec is present and fully functional software decode. The patch admits `libdav1d` through the external-library skip, registering `avdec_libdav1d` (rank marginal, like the other avdec video decoders) — the runtime's AV1 decoder for `<video>`, MSE and WebCodecs.

## gst-libav-avviddec-clear-decode-only-on-copied-output.patch

**Target:** `gst-libav-1.28.10`, `ext/libav/gstavviddec.c`
**Applied to:** libgstlibav (`avdec_libdav1d`, and any other decoder that allocates its own frames)

`gst_ffmpegviddec_handle_frame()` flags every incoming `GstVideoCodecFrame` `GST_VIDEO_CODEC_FRAME_FLAG_DECODE_ONLY` — "treat frame as void until a buffer is requested for it" — and `gst_ffmpegviddec_get_buffer2()` is the only place that clears it. libavcodec calls `AVCodecContext.get_buffer2` only for decoders that allocate through `ff_get_buffer()`; `ff_libdav1d_decoder` declares no `AV_CODEC_CAP_DR1` and serves dav1d's picture allocator from its own `av_buffer_pool` (`libdav1d_picture_allocator()` in `libavcodec/libdav1d.c`), so for `avdec_libdav1d` the callback never runs. `gst_ffmpegviddec_video_frame()` finds the frame has no direct-rendered buffer and takes its own fallback — `get_output_buffer()` allocates from the decoder's pool and copies the picture in — but the frame still carries the flag, and `gst_video_decoder_finish_frame()` drops it on `!frame->output_buffer || GST_VIDEO_CODEC_FRAME_IS_DECODE_ONLY (frame)`. Every frame is discarded, so the element emits nothing, never prerolls, and errors "No valid frames decoded before end of stream" at EOS. In a page that is a `<video>` spinning forever at `readyState 0` with `networkState 2` and no `error` — every AV1 stream, whatever the container.

The patch clears the flag once that fallback has produced the buffer, unless the frame's input buffer carries `GST_BUFFER_FLAG_DECODE_ONLY`. This is the transition `get_buffer2()` already performs for every DR1 decoder, so it gives decoders that allocate their own frames the same behavior rather than a new one; on the direct-rendering path the clear is idempotent. `GST_FFMPEG_VIDEO_CODEC_FRAME_FLAG_ALLOCATED`, which `get_buffer2()` sets alongside, is deliberately not mirrored: its readers are the ghost-frame sweep further down (which tests `DECODE_ONLY`) and the input-frame unset after it, neither of which consults it on this path.

Upstream master is byte-identical here. The path is unreachable upstream because the `lib*` skip that `gst-libav-register-libdav1d.patch` opens never registers a non-DR1 wrapper decoder in the first place.

## gst-libav-avviddec-ghost-sweep-spares-held-frames.patch

**Target:** `gst-libav-1.28.10`, `ext/libav/gstavviddec.c`
**Applied to:** libgstlibav (every avdec_* video decoder)

`gst_ffmpegviddec_handle_frame` flags every incoming frame decode-only until FFmpeg requests a buffer for it, and `gst_ffmpegviddec_video_frame` ends by discarding the "ghost" frames: decode-only frames that precede the output frame in decoding order. `gst_ffmpegviddec_get_buffer2` keeps the flag on a frame whose input buffer carries `GST_BUFFER_FLAG_DECODE_ONLY`, which WebKit's MSE source sets on every frame between the preceding key frame and a seek target. An H.264 P frame in that range has its buffer and waits in FFmpeg behind the B frames that reference it; the sweep takes it for a ghost and releases it, its own output then matches no frame in the decoder's list, every later decode-only frame is swept with it, and the next `get_buffer2` fails ("Couldn't get codec frame", then "Failed to send data for decoding"). The sweep discards a frame only while it has no codec frame data, the record `gst_ffmpegviddec_video_frame_take_frame` attaches when `get_buffer2` hands the frame to its picture; a frame a picture holds is released when the last such picture is freed. `LayoutTests/fast/canvas/webgl/texImage2D-mse-flipY-false.html` (an MSE seek into the middle of a group of pictures) covers it.

## gst-libav-avviddec-select-first-software-format.patch

**Target:** `gst-libav-1.28.10`, `ext/libav/gstavviddec.c`, `ext/libav/gstavcodecmap.c`
**Applied to:** libgstlibav (every avdec_* video decoder)

libavcodec hands the output pixel format choice to the caller through `AVCodecContext.get_format`, offering the formats it can produce for the stream: hardware-accelerated ones first, software ones last, and when a decoder can produce a richer software format it lists that ahead of the plain one — the hevc decoder offers `yuva420p` before `yuv420p` for a stream carrying an alpha layer and decodes that layer **only if the caller selects the alpha format**. avviddec installs no `get_format`, so the choice falls to `avcodec_default_get_format()`, which returns the *last* software format. The alpha layer is therefore never decoded and the stream comes out as opaque I420 with the background the base layer encodes, and because the element succeeded, a page's `<source>` fallback to a VP9-alpha WebM never engages.

The patch installs a `get_format` that selects the first software format — the policy of the `ffmpeg` tool itself (`fftools/ffmpeg_dec.c`, `get_format()`), skipping `AV_PIX_FMT_FLAG_HWACCEL` entries. For every codec that offers a single software format the selection is that format, so only decoders that offer an alpha variant change behavior. The hevc decoder's alpha variants are `yuva420p`, `yuva422p`, `yuva444p` and their 10/12-bit forms; gst-libav's pixel-format table maps the 4:2:0 and 10-bit ones and lacks `yuva422p`, `yuva444p` and the 12-bit 4:2:2/4:4:4 ones, which GStreamer names `A422`, `A444`, `A422_12LE/BE` and `A444_12LE/BE` (since 1.24), so the patch adds those six entries — a selected format the table cannot name would otherwise end the stream as `unknown_format`.

Decoding the alpha layer also exercises a second part of libavcodec's `get_buffer2` contract (`libavcodec/avcodec.h`): "buf[] must contain one or more pointers to AVBufferRef structures. Each of the frame's data and extended_data pointers must be contained in these. That is, one AVBufferRef for each allocated chunk of memory, not necessarily one AVBufferRef per data[] entry." The hevc decoder decodes the alpha layer into its own frame and then points that frame's luma plane at the base frame's alpha plane (`replace_alpha_plane()` in `libavcodec/hevc/refs.c`), locating both planes' buffers through `buf[]`. avviddec's direct-rendering `get_buffer2` sets a single zero-size placeholder `AVBufferRef` that contains no plane, so the lookup fails with `AVERROR_BUG` on every alpha-layer NAL ("Invalid input packet", `MEDIA_ERR_SRC_NOT_SUPPORTED` in the page) while the bare `ffmpeg` tool, on libavcodec's own allocator, decodes the same file. The patch gives the frame one `AVBufferRef` per plane — `data[c]` and the plane's stride × height — each holding the mapped GStreamer frame through a shared parent reference whose release unmaps and returns the buffer as before; the read-only flag that forces a `get_buffer2` per output frame is carried on every plane reference. That is the shape libavcodec's own `avcodec_default_get_buffer2()` produces, and replacing one plane's buffer leaves the others holding the frame.

The A420 frames then take the same path as VP9-with-alpha WebM: gst-libav maps `yuva420p` to `A420`, and playsink's converter produces BGRA for WebKit's sink.

## gst-plugins-good-hlsdemux2-isobmff-incomplete-box.patch

**Target:** `gst-plugins-good-1.28.10`, `ext/adaptivedemux2/hls/gsthlsdemux-util.c`
**Applied to:** libgstadaptivedemux2 (hlsdemux2)

An HLS stream with fMP4 segments crashed the WebContent process (EXC_BAD_ACCESS in `gst_isoff_parse_box_header`, seen on nytimes.com video). `gst_hlsdemux_handle_content_isobmff` parses a segment's boxes as download progress hands it data, and ignored the result of `gst_byte_reader_get_sub_reader` for `moov` and `moof`: a box only partly downloaded left the sub-reader uninitialized, and the box parser read through it. An incomplete unhandled box was skipped the same way, leaving the reader at its contents to be read as box headers. Each incomplete box now ends the pass with `GST_HLS_PARSER_RESULT_NEED_MORE_DATA`, which the stream answers by keeping the data and parsing it again with the next download. GStreamer 1.29.2 still has the unchecked calls.

## gst-plugins-base-urisourcebin-reset-parsebin-on-caps-change.patch

**Target:** `gst-plugins-base-1.28.10`, `gst/playback/gsturisourcebin.c`
**Applied to:** libgstplayback (urisourcebin)

A stream whose media type changes mid-play stops at the change. The case that reaches users is an MSE SourceBuffer handed a clear period and then an encrypted one — what server-side ad insertion produces, and what CBS and Netflix serve. The clear period leaves parsebin holding an `h264parse` chain; the encrypted period arrives as `application/x-cenc`, which that chain cannot take, so the caps event is refused and the next `gst_pad_push` answers **not-negotiated**. WebKit surfaces that as `MEDIA_ERR_DECODE` ("Failed to push buffer") and the video never resumes, while the audio branch — whose decryptor was plugged for the same reason — leaves the pipeline unable to preroll, so a seek across the boundary never completes either.

decodebin3 already answers this for the parsebin *it* owns: on a caps event its chain does not accept, `gst_decodebin_input_reset_parsebin()` sets that parsebin to `GST_STATE_NULL` and syncs it back, and it re-autoplugs from the new caps — here, plugging a CENC decryptor ahead of the parser. urisourcebin owns a parsebin too, and `uridecodebin3` sets `parse-streams=TRUE` on it unconditionally, so in a playbin3 pipeline (which WebKit uses for every MSE player) the parsing happens in urisourcebin and decodebin3's own input is the `identity` passthrough. Nothing resets urisourcebin's parsebin, so the reconfiguration decodebin3 assumes exists never runs.

The patch gives urisourcebin the same reset, driven from the pad feeding parsebin rather than from parsebin's own sink: the reset deactivates that sink pad, so a probe holding its stream lock would deadlock, which is also why decodebin3 performs the reset from its ghost sink. parsebin answers accept-caps from its current chain (`gst_parse_chain_accept_caps`), and with no chain built yet the query falls through to the pad template and accepts, so the first caps of a stream never trigger a reset. The reset holds parsebin's own state lock, so a parent state change that reaches parsebin waits for it to finish; it takes no lock a downward state change holds while it stops the feeding element's task.

## gst-plugins-base-audiodecoder-reset-subframe-samples.patch

**Target:** gst-plugins-base 1.28.10, `gst-libs/gst/audio/gstaudiodecoder.c`

`subframe_samples` counts the samples pushed with `gst_audio_decoder_finish_subframe()` for the
current input frame, and returns to 0 only when that frame finishes. `gst_audio_decoder_reset()`
drops the queued frames on a flush but leaves the count, so after a seek that lands between a
frame's subframes and its finish, the next output skips `send_pending_events()` and the timestamp
resync: the new SEGMENT goes out after data, unclipped, with stale timestamps. Measured with
fdkaacdec on HE-AAC, which hands out each frame's samples as subframes: a flushing seek to 5.0 s
produced output starting at 4.876 s with "Got data flow before segment event". The reset clears
the count with the frames it belongs to.

## gst-plugins-base-audiodecoder-queued-gap-ownership.patch

**Target:** gst-plugins-base 1.28.10, `gst-libs/gst/audio/gstaudiodecoder.c` (unchanged on GStreamer main)

`gst_audio_decoder_handle_gap()` queues a GAP that arrives while a frame is only partly pushed as
subframes (`subframe_samples != 0`), so it goes out after that frame's data. It appends the event to
`pending_events` and then also unrefs it, so the queue holds a pointer it owns no reference to. When
the frame finishes, `send_pending_events()` pushes the freed event and the push frees it again (a
flush drops it twice the same way): WebContent aborted on an HLS stream with "pointer being freed
was not allocated" in `_gst_event_free` under `gst_audio_decoder_finish_frame_or_subframe()`. Only a
subclass that finishes subframes reaches the branch; fdkaacdec does under
gst-plugins-bad-fdkaacdec-output-delay-and-clipping.patch. The queue keeps the reference the caller
handed over, as it does for the SEGMENT and other serialized events the same function queues.

## gst-plugins-base-decodebin3-keep-unblocked-eos-stream.patch

**Target:** gst-plugins-base 1.28.10, `gst/playback/gstdecodebin3.c`

decodebin3 holds each input stream until some input of the same collection sees its first buffer,
then `gst_decodebin_input_unblock_streams()` unblocks them all and removes any that has reached EOS,
a stream that ended without delivering data. Each input's first buffer unblocks again, so a stream
that was already unblocked, delivered its data and reached EOS before another input's first buffer
is removed too, with its multiqueue slot and output. A later flushing seek then stops at that input
and never reaches the output's sink, which keeps the stale EOS, and the stream never plays again.
Under playbin3 every stream of a file enters decodebin3 as its own input: a 0.18 s MP4 whose
one-frame video track reaches EOS during preroll before the audio's first buffer lost its video for
good, and a looping `<video>` of it stalled (WPT `video_loop_base`). Only a stream still blocked,
which has delivered nothing, is removed.

## gst-plugins-base-decodebin3-output-target-eos.patch

**Target:** gst-plugins-base 1.28.10, `gst/playback/gstdecodebin3.c`

`decode_pad_set_target` copies its target's sticky events to the output's ghost pad. decodebin3 sets up an output on a caps event, and such an event can still be pending when EOS reaches the multiqueue pad. A copied EOS marks the ghost pad EOS, which refuses the caps, so they never reach the pad the relink checks against, and `check_sticky` restarts without end on the multiqueue thread. The copy leaves EOS out, as EOS follows through the pad itself.

## gst-plugins-base-video-format-2bit-alpha.patch

**Target:** gst-plugins-base 1.28.10, `gst-libs/gst/video/video-format.c`
**Applied to:** libgstvideo (every converter and unpacker)

`unpack_Y410`, `unpack_bgr10a2_le` and `unpack_rgb10a2_le` widen their 2-bit alpha to the 16-bit unpack range with `A = a2 << 14; A |= A >> 10`, the bit replication those functions use for their 10-bit channels. For two bits it fills only the top bits: fully opaque (3) unpacks as 0xC030, which every 8-bit output keeps as 192, so a Y410 frame converted to BGRA composites at 0.75 alpha. The patch scales the two bits across the full range (`a2 * 0x5555`: 0, 0x5555, 0xAAAA, 0xFFFF), as the 10-bit and 12-bit alpha unpacks already do for their maxima. Packing back keeps the top two bits, so a round trip is unchanged.

## gst-plugins-good-qtdemux-heif-image-sequence.patch

**Target:** `gst-plugins-good-1.28.10`, `gst/isomp4/qtdemux.c`, `gst/isomp4/fourcc.h`
**Applied to:** libgstisomp4 (qtdemux)

An ISO/IEC 23008-12 image sequence - the `.heics` an animated HEIC is - is an ISO-BMFF file with an ordinary `moov`/`trak`/`stbl`, a `VideoMediaHeaderBox` in its `minf` and an `hvc1` VisualSampleEntry in its `stsd`. The one thing that is not a video track's is the media handler in `hdlr`, which clause 7 of that standard sets to `pict`. `qtdemux_parse_trak` reads the handler into `stream->subtype`, and every branch that builds a pad, reads the sample table and produces caps tests it against `vide`, so both of WebKit's test sequences (`LayoutTests/fast/images/resources/sticker.heics`, `sea_animation.heics`) end at `gst_qtdemux_post_no_playable_stream_error`: "This file contains no playable streams". Nothing else about the file is unusual - rewriting the four handler bytes to `vide` and leaving the rest untouched decodes all 96 and all 120 frames through `qtdemux ! h265parse ! avdec_h265`.

The patch reads the handler as `vide` when it is `pict` and the file declares the `msf1` brand (major or compatible), which is what says the file is an image sequence rather than a QuickTime file with a still-picture track. Files without that brand keep the handler they have.

## gst-plugins-good-qtdemux-push-mode-segment-seek.patch

**Target:** `gst-plugins-good-1.28.10`, `gst/isomp4/qtdemux.c`, applied after `gst-plugins-good-qtdemux-heif-image-sequence.patch`
**Applied to:** libgstisomp4 (qtdemux)

A segment seek (`GST_SEEK_FLAG_SEGMENT`) asks the pipeline to post `SEGMENT_DONE` instead of EOS when playback of the requested TIME segment has been delivered; an application loops seamlessly by answering it with a non-flushing segment seek. In pull mode `qtdemux` performs the segment itself: it posts `SEGMENT_START`, and its loop posts a TIME `SEGMENT_DONE` when it has pushed the segment's last sample. In push mode, `gst_qtdemux_do_push_seek` converts the seek into a BYTES seek on its upstream element and passes the flags through unchanged, so the source performs a BYTES segment and posts a BYTES `SEGMENT_DONE` when it has pushed the last byte - which says the download completed, not that the segment's samples reached the demuxer's outputs. `GstBin` aggregates segment messages by poster, and that is the only one it sees. Measured with a byte-seekable `GstPushSrc` (WebKit's source element is one): a looping pipeline gets `SEGMENT_DONE (bytes)` from the source; behind `queue2` a fast response posts it while the start of the file is still playing, and an application restarts the loop from there.

The upstream BYTES seek retains `GST_SEEK_FLAG_SEGMENT`, and its answering segment carries that flag into the demuxer's TIME segment. The demuxer posts a TIME `SEGMENT_START` from its seek handler, before the source starts its byte segment, so `GstBin` holds one segment open across the source's own `SEGMENT_START`/`SEGMENT_DONE` pair and posts a single `SEGMENT_DONE` when the demuxer's arrives (a start posted only when the source's segment event reaches the demuxer came after the source's pair when a short range downloaded before the demuxer ran, and the bin posted two segment-dones per seek). It then translates the source's segment-done event after delivering the samples, sets its position to the segment stop, and posts and forwards TIME completion. At the last sample it consumes trailing bytes through that event instead of returning EOS to the queue; unused adapter bytes are discarded. The source and queue remain available for the next non-flushing seek. `SEGMENT_DONE` marks delivery, not rendering: queued frames continue playing while the next segment is prepared. `tests/media-segment-loop.sh` checks the completion format, position and sequence number, and the final rendered frame across repeated MP4 and FLV loops.

## gst-plugins-good-qtdemux-push-mode-fragmented-seek.patch

**Target:** `gst-plugins-good-1.28.10`, `gst/isomp4/qtdemux.c`, `gst/isomp4/qtdemux.h`, applied after `gst-plugins-good-qtdemux-push-mode-segment-seek.patch`
**Applied to:** libgstisomp4 (qtdemux)

In push mode a fragmented file has a sample table only for the fragment being demuxed: `qtdemux_parse_moof` drops the previous fragment's samples, and the `mfra` index that pull mode seeks with lies at the end of the file, where a push-mode demuxer has not read it. `gst_qtdemux_handle_src_event` therefore refuses every TIME seek on a fragmented file whose upstream works in BYTES ("ignoring seek in push mode in current state", gstreamer#2801), and a progressive fMP4 `<video loop>` stops at its end: the loop seek fails. CNN's homepage loops are such files (`moov` with `mvex`, then `moof`/`mdat` pairs, no `sidx`).

The demuxer records the start time (the earliest sample decode time across its `traf`s) and `moof` offset of each fragment it parses in push mode from a BYTES upstream. Once a fragment is recorded, a TIME seek is accepted in any demuxer state (a fragmented file spends its time between fragments, outside `QTDEMUX_STATE_MOVIE`) and goes to the last recorded fragment that starts at or before the target, or the first one: `gst_qtdemux_do_push_seek` sends the BYTES seek to that `moof`, with the flags the seek carried (the segment-seek patch's TIME `SEGMENT_START` included). The BYTES segment that answers it is taken in any state; the demuxer drops the sample tables and resumes parsing at the box boundary, as it does after a flush with a TIME upstream. The TIME segment starts at the target, so an accurate seek clips the fragment's earlier samples. `tests/media-segment-loop.sh` loops a fragmented file through the push source; without this patch its first segment seek is refused. A seek past the last parsed fragment lands in that fragment and plays on from there. A hard reset clears the index.

## gst-plugins-good-flvdemux-push-mode-segment-seek.patch

**Target:** `gst-plugins-good-1.28.10`, `gst/flv/gstflvdemux.c`
**Applied to:** libgstflv (flvdemux)

The demuxer posts TIME segment start and completion messages alongside its byte-seekable source's messages, retaining the source's segment flag; the start is posted before the upstream byte seek is pushed, so `GstBin` holds the demuxer's segment open across the source's own start/done pair and reports one completion per seek. It consumes trailing tags through the source's completion event and aligns its segment position as the pull loop does. `GstBin` aggregates both participants before reporting completion. The translated byte seek owns a separate event and carries the original seek's sequence number; the original remains owned by the TIME-seek handler. The normal MP4/FLV regression in `tests/media-segment-loop.sh` verifies complete non-flushing loops.

## gst-plugins-good-matroska-webm-partitions.patch

**Target:** `gst-plugins-good-1.28.10`, `gst/matroska/matroska-read-common.c`
**Applied to:** libgstmatroska (matroskademux)

A partitioned encrypted block (WebM Encryption, 4.6) carries n partition offsets dividing the frame into n + 1 alternating sections, the first clear. With no partitions the frame is one clear section, as Chromium's `ExtractSubsamples` (`media/formats/webm/webm_crypto_helpers.cc`) reads it; a pair of empty sections stays malformed, as it is there. The protection meta's subsample layout gives a clear section 16 bits, so a longer one is written as leading `{65535, 0}` entries ahead of the entry pairing the remainder with the next encrypted section, and the subsample count is the number of entries written. Google's Widevine AV1 test stream (`wvmedia/2019/cenc/av1/24/webm/llama_av1_480p_400.webm`) has 195 zero-partition blocks.

## gst-plugins-good-matroska-webm-protection-context.patch

**Target:** `gst-plugins-good-1.28.10`, `gst/matroska/matroska-demux.c`
**Applied to:** libgstmatroska (matroskademux)

When a track's ContentEncodings make it `application/x-webm-enc`, the demuxer requests the `drm-preferred-decryption-system-id` context as qtdemux does in `gst_qtdemux_request_protection_context()`: a context query upstream, then a `need-context` message on the bus, each carrying `track-id`, `available-stream-encryption-systems` (the unspecified system, filtered by available decryptors) and `stream-encryption-events` (the track's queued protection events, which hold its ContentEncKeyIDs). An application learns a WebM stream's initialization data from that request, as it does an MP4 stream's; WebKit's regular playback raises the media element's `encrypted` event from it.

## gstreamer-multiqueue-flush-keeps-popped-sticky-event.patch

**Target:** `gstreamer-1.28.10`, `plugins/elements/gstmultiqueue.c`, applied after `gstreamer-multiqueue-ready-pad-activation.patch`
**Applied to:** libgstcoreelements (multiqueue, decodebin3's stream queue)

`gst_single_queue_flush_queue()` stores the sticky events it discards on the source pad, because upstream resends a sticky event only when it changes. `gst_multi_queue_loop()` takes each object off the queue before checking `sq->flushing`, and its `out_flushing` path unrefs an object it already holds. A flush in that window loses a CAPS event. decodebin3 configures its output from that event, so the stream that follows the flush has no decoder (`not-linked`) or a decoder with no caps (`not-negotiated`), and a seek made during startup never prerolls.

The patch gives `out_flushing` the same rule as `gst_single_queue_flush_queue()`. `AquaWebKitSupport/tests/multiqueue-pad-states.sh popped` holds the streaming thread in that window through a log function and checks the source pad's caps after the flush.

## gstreamer-pad-event-flush-after-probes.patch

**Target:** `gstreamer-1.28.10`, `gst/gstpad.c`, applied after `gstreamer-pad-push-probe-deactivation.patch`
**Applied to:** libgstreamer (`GstPad`)

`gst_pad_push_event_unchecked()` releases the pad lock while it runs an event's probes. A flush-start sent in that time marks the pad flushing and reaches only the peer linked then. decodebin3 creates, links and activates a decoder from the CAPS probe on a multiqueue source pad, so a flush-start in that time leaves the decoder chain not flushing. The event then travels into that chain until a blocking probe holds it, such as playsink's reconfigure block, with the multiqueue's stream lock held. `gst_multi_queue_sink_event()` waits for that lock when it pauses the task, and nothing can release the block.

The function returns `GST_FLOW_FLUSHING` after each probe group, as `gst_pad_push_data()` does for buffers. A sticky event stays pending and is delivered after flush-stop. Flush events keep travelling. `AquaWebKitSupport/tests/gst-pad-flush-event-probe` covers both probe groups.

## gstreamer-queue2-segment-done-completes-buffering.patch

**Target:** `gstreamer-1.28.10`, `plugins/elements/gstqueue2.c`, `plugins/elements/gstqueue2.h`
**Applied to:** libgstcoreelements (queue2, urisourcebin's buffering queue)

A source that performs a segment seek ends the segment with a `SEGMENT_DONE` event instead of EOS, and no data follows until the application seeks again. `multiqueue` records that (`is_segment_done`) and counts the queue as full, as at EOS. `queue2` recognises only EOS (`is_eos`), so after a segment-done event it keeps waiting for data that is not coming: as playback drains it, it reports buffering down to 0%, and an application that pauses for buffering (WebKit's player does) stops the pipeline with the event still queued, so the demuxer never receives it and the segment never completes. Measured in Safari with a looping Range-served MP4: the second pass stopped about a second before the end, at buffering 0%, with no pipeline segment-done.

The patch gives `queue2` the same state: a queued `SEGMENT_DONE` makes the buffering level 100% until a new segment, stream-start, flush or reactivation.

## gstreamer-preset-relocated-datadir.patch

**Target:** `gstreamer-1.28.10`, `meson.build`, `gst/gstpreset.c`
**Applied to:** libgstreamer (`GstPreset`)

A relocated libgstreamer finds its plugins and its plugin scanner from its own location (`priv_gst_get_relocated_libgstreamer`, dladdr), but outside Windows `GstPreset` reads system presets only from the compile-time `GST_DATADIR`. The runtime WebKit ships lives in `WebCore.framework/Versions/A/Frameworks/gstreamer`, so `GST_DATADIR` names the build machine's install prefix: a sandboxed WebContent is denied it, and no other machine has it. `x264enc`'s `Profile Main` and `Profile High` presets, which WebKit's encoder loads for those H.264 profiles, then fail to load (`gstpreset.c:292: Unable to read preset file`), and the encoder writes Constrained Baseline whatever profile WebCodecs asked for.

The patch adds `GST_DATA_SUBDIR` (the `datadir` option) beside `GST_PLUGIN_SUBDIR` and builds the system preset directory the way `gstpluginloader.c` builds the plugin scanner's path: the relocated library directory, one `..` per component of `GST_PLUGIN_SUBDIR`, then `GST_DATA_SUBDIR`, `gstreamer-1.0/presets`. It reads `GST_DATADIR` when the library location is unknown or the datadir is absolute. `build_deps.sh` collects the presets into `deps/build/share`, and staging deploys them to `gstreamer/share` beside `gstreamer/lib`.

## gstreamer-private-installation-environment.patch

**Target:** `gstreamer-1.28.10`, `gst/gst.c`, `gst/gstplugin.c`, `gst/gstpluginfeature.c`, `gst/gstpluginloader.c`, `gst/gstpreset.c`, `gst/gstregistry.c`, `gst/gstregistrybinary.c`, `libs/gst/net/gstptpclock.c`
**Applied to:** libgstreamer (plugin registry, plugin scanner, feature ranks, presets), libgstnet (PTP helper)

GStreamer takes its plugin set and registry from the process environment: where plugins, the registry cache, presets and helper executables are (`GST_PLUGIN_PATH`, `GST_PLUGIN_SYSTEM_PATH`, `GST_REGISTRY`, `GST_PRESET_PATH`, `GST_PLUGIN_SCANNER`, `GST_PTP_HELPER`, the first four also as a `_1_0` form that wins), and how the registry is kept and ranked (`GST_REGISTRY_DISABLE`, `GST_REGISTRY_UPDATE`, `GST_REGISTRY_FORK`, `GST_REGISTRY_REUSE_PLUGIN_SCANNER`, `GST_REGISTRY_MODE`, `GST_PLUGIN_LOADING_WHITELIST`, `GST_PLUGIN_FEATURE_RANK`). Those names describe one GStreamer installation per process. This runtime is a private copy inside `WebCore.framework`, and in an application that hosts a WebKit 1 `WebView` it initializes in the application's own process, beside any GStreamer the application carries. Wine is one: its launcher exports `GST_PLUGIN_SYSTEM_PATH_1_0` naming its own plugins, so `gst_init()` here scanned them; each binds to Wine's libgstreamer and GLib, and registering one against this copy's type system fails (`G_TYPE_IS_BOXED (boxed_type)` criticals, then a segmentation fault during plugin init that GStreamer's segtrap turns into an exit of the host). Upstream's own bundle (`Tools/Scripts/generate-bundle`) pins `GST_PLUGIN_SYSTEM_PATH_1_0` and `GST_REGISTRY_1_0` to the bundle for the same reason, which a library sharing its host's environment cannot do.

The patch reads each of those settings under one name with an `AQUAWEBKIT_` prefix (`AQUAWEBKIT_GST_PLUGIN_SYSTEM_PATH`, `AQUAWEBKIT_GST_REGISTRY`, `AQUAWEBKIT_GST_REGISTRY_FORK`, ...), and drops `$XDG_DATA_HOME/gstreamer-1.0/plugins` from the default system path, which holds plugins built against whichever GStreamer the user installed them for. With no variable set the plugins are the relocated library's own `gstreamer-1.0` directory, and the registry is `gstreamer-1.0/registry.<cpu>.bin` in `confstr(_CS_DARWIN_USER_CACHE_DIR)`: a per-user cache directory a sandboxed WebContent may write, where no other installation's default (`$XDG_CACHE_HOME`, `~/.cache`) puts its registry. The binary registry format is shared across 1.x releases, so a shared file would hand one copy's plugin list to the other. The debug-output variables (`GST_DEBUG`, `GST_DEBUG_FILE`, `GST_DEBUG_DUMP_DOT_DIR`, `GST_TRACERS`, ...) keep their names: they change what is logged, not what loads, and WebKit forwards them to its child processes.

## glib-private-gio-module-environment.patch

**Target:** `glib-2.90.2`, `gio/giomodule.c`
**Applied to:** libgio (extension-point modules)

GIO loads its modules from `GIO_MODULE_DIR` and adds every module under `GIO_EXTRA_MODULES` the first time an extension point is used, which `gio` plugin registration (`g_vfs_get_default`) and `adaptivedemux2` (`g_file_new_for_uri`) both reach. A host application's variables name modules linked against its own GLib. The patch reads them as `AQUAWEBKIT_GIO_MODULE_DIR` and `AQUAWEBKIT_GIO_EXTRA_MODULES`; with neither set, modules come from `gio/modules` beside the relocated libgio.

## gst-plugins-base-caopengllayersink-private-class-name.patch

**Target:** `gst-plugins-base-1.28.10`, `ext/gl/caopengllayersink.m`
**Applied to:** libgstopengl (`caopengllayersink`)

The Objective-C runtime has one class namespace per process, so a host application carrying its own GLib or GStreamer defines the same classes this runtime does: the runtime logs `Class GstCocoaApplicationDelegate is implemented in both ...`, and a lookup by name returns either copy. `build_deps.sh` compiles GLib's and GStreamer's Objective-C under `-D` macros that give each class an `AquaWebKit_` prefix (`OBJC_PRIVATE_CLASSES`), and its Objective-C class names step fails on any deployed class without one. `caopengllayersink` is the one place that finds a class by a string, `NSClassFromString(@"GstGLCAOpenGLLayer")`; the patch spells that string from the macro-expanded class name, so the lookup names this copy's class.

## curl-reusable-preconnect.patch

**Target:** `curl-8.23.0`, `include/curl/curl.h`, `lib/urldata.h`, `lib/setopt.c`, `lib/url.c`, `lib/multi.c`, `lib/easy.c`
**Applied to:** libcurl

Adds `CURL_CONNECT_ONLY_REUSABLE` (3) as a `CURLOPT_CONNECT_ONLY` mode that completes DNS, proxy and
TLS setup and then leaves the connection in the pool. Stock `CONNECT_ONLY` excludes its connection
from reuse, so a preconnect through it would warm a connection and discard it; WebKit's
`ENABLE(SERVER_PRECONNECT)` needs the warmed connection to serve the request that follows.

## curl-boringssl-async-credentials.patch

**Target:** `curl-8.23.0`, `lib/vtls/openssl.c`
**Applied to:** libcurl

BoringSSL reports an in-flight private-key operation or certificate lookup with its own
asynchronous result codes. The patch resumes those through `curl_easy_pause()`, the same path stock
curl already uses for OpenSSL's retry verifier, so a handshake that is waiting on a `SecTrust`
decision or a keychain signature pauses instead of failing.

## curl-gss-explicit-credentials.patch

**Target:** `curl-8.23.0`, `lib/vauth/spnego_gssapi.c`, `lib/vauth/vauth.h`, `lib/curl_gssapi.h`, `configure.ac`, `configure`, `lib/curl_config.h.in`
**Applied to:** libcurl

Acquires Negotiate credentials for an explicit user name and password directly into a private
native `MEMORY` credential cache through Heimdal's `__ApplePrivate_gss_krb5_import_cred`, declared
to match the Heimdal-323.92.1 headers Mavericks ships. The password path Apple's public GSS API
offers creates an `API` cache it cannot move to `MEMORY` on 10.9, which leaves credentials from
WebKit's authentication sheet unusable for the connection that asked. `configure` checks for
`gss_acquire_cred_with_password` and `gssapi_ext.h`; the private import is declared under
`HAVE_GSSAPPLE`.

## curl-digest-request-target.patch

**Target:** `curl-8.23.0`, `lib/http.c`
**Applied to:** libcurl

Computes the Digest `uri` from the actual request-target, as RFC 7616 section 3.4.6 requires,
including requests sent through an HTTP proxy and requests carrying an explicit
`CURLOPT_REQUEST_TARGET`. CONNECT keeps its authority-form target.

## curl-bare-cr-ends-field-line.patch

**Target:** `curl-8.23.0`, `lib/http.c`
**Applied to:** libcurl

A bare CR inside a response header value fails the whole transfer
(`Curl_verify_header`: "Carriage return found in header", `CURLE_WEIRD_SERVER_REPLY`), so the page
does not load. CFNetwork, which Safari on a modern macOS loads through, ends the field value at that
CR, drops the rest of the line and delivers the response; that reading is the cross-platform
expectation of
`imported/w3c/web-platform-tests/html/cross-origin-embedder-policy/header-parsing.https.html`, which
`LayoutTests/platform/glib/` overrides with a FAIL of its own.

The two callers that own the header brigade give their line the same reading before handing it on:
the field line ends at the bare CR and keeps its CRLF, so the bytes after it are dropped rather than
read as another field, and `curlx_dyn_setlen` re-terminates the buffer. Folded continuations are
joined before this runs, so an interior CR is a bare one.

`http_rw_hd` keeps its `const` header pointer and `Curl_http_write_resp_hd` -- the HTTP/2, HTTP/3 and
WebSocket entry point, whose buffer belongs to those filters -- is untouched; HPACK and QPACK reject
a bare CR in a field value on their own. `Curl_verify_header` is untouched too, so the CONNECT-proxy
path and chunked trailers keep libcurl's strictness and a NUL byte still fails every path.

## curl-http1-framing.patch

**Target:** `curl-8.23.0`, `lib/http.c`, `lib/http.h`, `lib/http_chunks.c`, `lib/http_chunks.h`,
`lib/cf-h1-proxy.c`
**Applied to:** libcurl

RFC 9112 framing: a status line may omit the reason phrase, and extra digits after the status
code are not one; chunk extensions are parsed incrementally, so bytes following the hexadecimal
size can never turn an invalid size into an accepted chunk; the CR that ends a chunk-size line must
be followed by LF.

Only 1xx is informational: a status code below 100 is a final response whose body reaches the
client, as `imported/w3c/web-platform-tests/fetch/h1-parsing/status-code.window.js` requires.

A line in a field section that carries no colon is not a field line (RFC 9112 section 5). Because a
bare LF terminates a line (section 2.2), a `Set-Cookie: test=13<LF>ZYX` header puts one on the wire.
`Curl_header_is_field_line()` reports the shape, and the three places that hand a header line to the
client -- response headers, chunked trailers and the CONNECT response -- drop such a line and carry
on with the message, charging its bytes to the header budget, which is what
`imported/w3c/web-platform-tests/cookies/value/value.html` ("Set cookie but ignore value after LF")
requires. `Curl_verify_header()` keeps the byte checks that reject a NUL or a bare CR.

## curl-http2-completed-stream.patch

**Target:** `curl-8.23.0`, `lib/http2.c`
**Applied to:** libcurl

A failed connection-level acknowledgement does not replace the result of a stream that already
completed. The connection is retired and the failure reaches only the streams still in flight.

## curl-idle-connection-input.patch

**Target:** `curl-8.23.0`, `lib/conncache.c`
**Applied to:** libcurl

An idle connection that is not multiplexed is polled for pending input every time a transfer would
reuse it, including within a second of its last check. Bytes a server writes past the end of a
response -- a body longer than its `Content-Length` that arrives after the response completed --
retire the connection, where stock curl reads them as the next response's status line and fails
that load. CFNetwork opens a new connection in that case, and
`imported/w3c/web-platform-tests/fetch/content-length/content-length.html` loads its second script
over it.

## curl-primary-canonical-name.patch

**Target:** `curl-8.23.0`, resolver, socket filters and `curl_easy_getinfo`
**Applied to:** libcurl

`CURLINFO_PRIMARY_CANONICAL_NAME` exposes the canonical name returned by the connection's
own resolver. The socket retains that name across pool reuse; each transfer owns its
result through completion and clears it on reset. Proxied or coalesced requests whose
origin differs from the socket peer have no local canonical name. Cocoa cookie policy
consumes this result alongside the connection's remote address.

## curl-idle-connection-expiry.patch

**Target:** `curl-8.23.0`, `include/curl/multi.h`, `lib/conncache.c`, `lib/conncache.h`, `lib/multi.c`,
`lib/urldata.h`
**Applied to:** libcurl

Idle connections schedule their `CURLOPT_MAXAGE_CONN` deadline through the multi handle's existing
timer callback. The connection pool prunes at that deadline and schedules the next oldest idle
connection. `CURLMINFO_CONNECTIONS` exposes the remaining pool count so an owner can release an
empty multi handle.

## curl-browser-http2.patch

**Target:** `curl-8.23.0`, `lib/http2.c`
**Applied to:** libcurl

The HTTP/2 connection preface and request headers carry the values a browser sends. The SETTINGS
frame lists `ENABLE_PUSH`, `MAX_CONCURRENT_STREAMS`, `INITIAL_WINDOW_SIZE` and
`NO_RFC7540_PRIORITIES` (1), in that order. A stream's receive window starts at 2 MiB and is capped
there, and the connection window is `H2_CONN_WINDOW_SIZE` (10 MiB). `h2_crumble_cookies()` sends
the `cookie` field as one header per cookie pair (RFC 9113 section 8.2.3).

## curl-pipewait-connection-ready.patch

**Target:** `curl-8.23.0`, `lib/multi.c`
**Applied to:** libcurl

`CURLOPT_PIPEWAIT` holds a transfer pending while a connecting candidate's multiplexing capability
is unknown. `multistate_connecting()` schedules the pending transfers when a new connection
completes, whether it multiplexes or is single-use, so a transfer waiting on a single-use
connection opens its own.

## curl-share-session-cache-size.patch

**Target:** `curl-8.23.0`, `lib/curl_share.c`
**Applied to:** libcurl

A share's TLS session cache holds `CURL_TLS_SESSION_SIZE` peers, the macro that sizes a multi
handle's cache in `lib/multi.c`, with the same default of 25. build_deps.sh compiles libcurl with
`-DCURL_TLS_SESSION_SIZE=256`, the size of each per-partition share WebCore's
`CocoaCurlConnectionPool` keeps.

## boringssl-browser-clienthello.patch

**Target:** the in-tree BoringSSL at `Source/ThirdParty/libwebrtc/Source/third_party/boringssl/src`:
`include/openssl/ssl.h`, `include/openssl/tls1.h`, `ssl/handshake_client.cc`, `ssl/internal.h`,
`ssl/ssl_cipher.cc`, `ssl/ssl_lib.cc`, `ssl/ssl_privkey.cc`, `ssl/tls13_client.cc`
**Applied to:** the shared libssl/libcrypto that libcurl and WebCore link; build_deps.sh patches a
copy of the tree

Gives a client control over the parts of the ClientHello WebCore shapes through its `SSL_CTX`
callback. `SSL_CTX_set1_tls13_cipher_ids()` sets the TLS 1.3 cipher suites offered and their order;
an empty list keeps the hardware-dependent default, and a ServerHello must select a suite from the
configured list. `SSL_CTX_set_repeated_verify_algorithm_prefs()` sets the signature-algorithm list
as `SSL_CTX_set_verify_algorithm_prefs()` does and accepts a list that names an algorithm more than
once. The cipher table gains `ECDHE-ECDSA-DES-CBC3-SHA` (0xC008) and `ECDHE-RSA-DES-CBC3-SHA`
(0xC012), the ECDHE 3DES suites the platform TLS stack offers; they sit in the legacy tail, where
only an explicit cipher string selects them.


## gst-plugins-bad-vtdec-drain-queued-frames.patch

**Target:** `gst-plugins-bad-1.28.10`, `sys/applemedia/vtdec.c`, `sys/applemedia/vtdec.h`
**Applied to:** libgstapplemedia (`vtdec`, `vtdec_hw`)

The normal drain sets `is_draining` after the native asynchronous-frame wait. Until then, callbacks can supply lower-PTS frames and the output loop retains its reorder window. A flush sets `is_flushing` before the wait because its output is discarded. `tests/video-decoder-reordering.sh` checks all six timestamps from the ordinary WebCodecs H.264 fixture on every run.

`gst_vtdec_drain_decoder()` waits for `VTDecompressionSessionWaitForAsynchronousFrames()`, whose output callbacks sort the remaining frames into `reorder_queue`, and then calls `gst_vtdec_pause_output_loop()` under the same comment vtenc carries, with the same result: frames queued after the loop's last pass are never pushed, so EOS loses the last frames of the reorder window. The drain waits the way vtenc's does, on the same `output_stopped` protocol: the loop sets it under `queue_mutex` after pausing itself on a downstream error, a flush drain that finds the error waits for it before clearing it and resuming, and the per-pop and pause wakes are broadcasts because `handle_frame()` waits on the same condition. Frames a stopped loop leaves queued are released by the next flush drain's resumed loop or by `gst_vtdec_stop()`.

Measured the same way (`VTDEC_DIAG_LOOP_SLEEP_US`, `VTDEC_DIAG_ERR_SLEEP_US`) on 10.9's software `vtdec`, decoding 59 1080p frames through `h264parse ! vtdec`: with a 300 ms pass gap the unpatched element drained 53, 58 and 49 frames at EOS and the patched one 59, 59 and 59. With the sink failing on the first frame of the EOS drain and a 1 s gap before the loop pauses itself, a drain that waits on the task state never returned in 3 of 3 runs; this one completed the EOS drain and the following flush drain in 3 of 3.

## gst-plugins-bad-vtenc-encode-errors.patch

**Target:** `gst-plugins-bad-1.28.10`, `sys/applemedia/vtenc.c`, `sys/applemedia/vtenc.h`
**Applied to:** libgstapplemedia (every vtenc element)

A non-recoverable encode status — from `VTCompressionSessionEncodeFrame()` or in the output callback — posts `GST_ELEMENT_ERROR` and drops the frame, but `gst_vtenc_encode_frame()` returns `GST_FLOW_OK` and a drain returns the output loop's status, so a caller that watches flow returns sees every frame accepted and no output. The patch records the failure in `encode_failed`: the failing encode call returns `GST_FLOW_ERROR`, every later frame is dropped with `GST_FLOW_ERROR`, and a drain answers `GST_FLOW_ERROR`. `gst_vtenc_start()` and `gst_vtenc_flush()` clear it, as they reset `downstream_ret`. Recoverable statuses keep their session restart.

Measured by forcing -12348 (`H264_Baseline_3_0` at 1000x1000) through a `GStreamerElementHarness`-shaped pipeline: unpatched, all 12 frame pushes returned `ok`; patched, frames 2-11 returned `error` once the first failure was recorded. An unforced 1-frame encode still drains 1 output and 12+EOS+12 still drains 12.

## gst-plugins-good-osxaudio-host-owns-device-buffer-size.patch

**Target:** `gst-plugins-good-1.28.10`, `sys/osxaudio/gstosxcoreaudiohal.c`
**Applied to:** libgstosxaudio (osxaudiosink)

`gst_core_audio_initialize_impl()` lowers `kAudioDevicePropertyBufferFrameSize` to the ring buffer's own packet — `latency-time` × rate, 441 frames at 44.1 kHz — from every ring buffer acquire, i.e. once per media element per load. That size is handed to every audio unit in the process that drives the same device, and to nothing else (measured on 10.9: a unit rendering 512-frame slices is unmoved by another process setting 441, and by this process setting 441 on a different device). For the output device, WebKit is the one choosing it: `MediaSessionManagerCocoa::updateSessionState()` asks `AudioSession` for `kLowPowerVideoBufferSize` (4096 frames) for audible video, `AudioUtilities::renderQuantumSize` for Web Audio, and a 20 ms power of two while capturing. The sink overrides that per acquire (measured: with the process at 4096, an acquire puts it back to 441), so playback WebKit sized for power runs its audio I/O at ~100 wakeups a second instead of ~11.

The sink does not need the write: `gst_osx_audio_sink_io_proc()` — "HALOutput AudioUnit will request fairly arbitrarily-sized chunks of data, not of a fixed size" — carries `segoffset` across callbacks and serves any slice from any segmentation, and `gst_core_audio_initialize()` discards the size it reads back for a sink. The patch drops the write for sinks and keeps the read.

A source keeps it. `gst_core_audio_initialize()` sizes `recBufferList` from the size it reads back, so a source asks for the packet it wants; its device is an input device, which no other unit in a WebKit process drives.

## gst-plugins-good-osxaudio-pause-stops-unit.patch

**Target:** `gst-plugins-good-1.28.10`, `sys/osxaudio/gstosxcoreaudiohal.c`
**Applied to:** libgstosxaudio (osxaudiosink and osxaudiosrc; the HAL pause implementation serves both)

`gst_core_audio_pause_processing_impl()` leaves a paused HAL output unit running and has its render callback write silence (`io_proc_dropping`). Core Audio's IO thread then keeps waking the process for as long as the sink is paused: measured on 10.9 with a paused YouTube video, about 90 IO cycles a second, all of them `AUHAL::AUIOProc` driven by `coreaudiod`. Upstream's reason, in the comment the patch replaces, is that the render callback cannot be removed from inside the render-notify callback; that concerns the IO thread, not the thread that pauses.

The ring buffer pauses (`gst_audio_ring_buffer_pause_unlocked()`) from a streaming or state-change thread, under its object lock and after releasing its waiters, exactly as `gst_audio_ring_buffer_stop()` stops, and the sink's render callback takes that lock only to signal a waiter. The patch has pause stop the unit with `gst_core_audio_io_proc_stop()`, the stop path's own call, which stops the AudioUnit and then removes its render callback. Resuming goes through `gst_core_audio_io_proc_start()`, which installs the callback again and starts the unit. The S/PDIF passthrough path already removes its IO proc on pause and is unchanged.

## gst-plugins-good-osxaudio-no-atdec.patch

**Target:** `gst-plugins-good-1.28.10`, `sys/osxaudio/gstosxaudio.c`, `sys/osxaudio/meson.build`
**Applied to:** libgstosxaudio

`atdec` decodes AAC and MP3 with 10.9's AudioToolbox decoders, which no longer receive fixes. The osxaudio plugin has no build option for it, so the patch drops `gstatdec.c` from the plugin's sources and its registration from `plugin_init`: neither the element nor its AudioToolbox decoding path ships. AAC decodes in `fdkaacdec` and `avdec_aac`, MP3 in `mpg123audiodec`. `osxaudiosink`, `osxaudiosrc`, the device provider and `atenc`, which encodes audio WebKit produces, stay.

## gst-plugins-good-adaptivedemux2-uri-source-transfers.patch

**Target:** `gst-plugins-good-1.28.10`, `ext/adaptivedemux2/downloadhelper.c`, `downloadhelper.h`, `gstadaptivedemux.c`, `gstadaptivedemuxelement.c`
**Applied to:** libgstadaptivedemux2 (`hlsdemux2`)

adaptivedemux2's download helper fetches `file://` URIs through GFile and everything else through libsoup, which it dlopens; `adaptivedemux2_base_element_init` registers no element when libsoup does not load, and upstream WebKit demotes the elements regardless because their requests would bypass its network stack. This build ships no libsoup. Without it, the helper fetches with the URI source element that handles a URI, made by `gst_element_make_from_uri`, which in WebKit is `webkitwebsrc` and loads through WebCore like every other media request.

Each such transfer links the element's src pad to a pad of its own and gives the element a private bus. The element's `http-headers` event (the structure souphttpsrc sends: status code, redirection URI, request and response headers) sets the request's status, redirect, headers, `Content-Length` and, for a partial response, the `Content-Range` start; a source without one delivers data with status 200. A range goes to the element as a BYTES seek, its stop exclusive. The element's buffers become the request's data, clipped to the range; its EOS or error message ends the transfer. Its context requests are posted through the demuxer, which is in the pipeline, so WebKit hands `webkitwebsrc` its loader. The streaming thread only records the outcome: the helper's own thread stops the element and completes the transfer, as it completes the soup and file transfers, so no transfer is completed while its request lock is held. Header-only requests (dashdemux2's clock sync) are refused, as for `file://`. With no libsoup there is no cookie jar, so `downloadhelper_add_cookie` returns before it parses anything, and the element applies the cookies of the loader it loads through.

For each manifest, `handle_incoming_manifest` has the helper look up the `uri-mapper` function in the demuxer's `webkit.resource-loader` context (`downloadhelper_resolve_uri_mapper`), asking the application for the context when the demuxer has none; the helper keeps the answer under its transfer lock, and `downloadhelper_submit_request` reads it there and maps the request's URI before it queues the transfer, so the decision and the mapping are one lookup. Only a host that supplies the mapper lifts the scheme rules. A pipeline with no mapper, which is every pipeline but a media player's (an image decoder's parsebin, `gst-launch`), keeps upstream's: the manifest is `data:`, `http:`, `https:` or `file:`, a download is refused unless it is `http:`, `https:`, `data:`, or `file:` under a `file:` manifest, and `file:` loads through GFile. `tests/hls-uri-source-transfers/run.sh` covers both sides. With the mapper, every URI of the manifest, `file:` included, goes through it to its URI source element. WebKit's mapper (`gStreamerChildResourceURI`) wraps every `file:` URI, and every scheme GStreamer itself must not open, in `webkit-resource:`, the scheme only `webkitwebsrc` handles, so each variant, segment, initialization map and key a manifest names is a WebCore load: `CachedResourceLoader` applies the document's rules (an http(s) page cannot load a `file:` resource; a `file:` page can load its neighbours), and the response observer records each response's origin. Non-HTTP responses with status zero map to the downloader's successful GFile status; HTTP status and range errors keep their meanings. The libsoup backend keeps its GFile transfers and its manifest and download scheme restrictions.

## gst-plugins-good-adaptivedemux2-hls-codec-change-new-parser.patch

**Target:** `gst-plugins-good-1.28.10`, `ext/adaptivedemux2/gstadaptivedemux-stream.c`, `gstadaptivedemux-stream.h`, `hls/gsthlsdemux.c`, `hls/gsthlsdemux-stream.c`, `hls/m3u8.c`, `hls/m3u8.h`
**Applied to:** libgstadaptivedemux2 (`hlsdemux2`)

hlsdemux2 picks a variant by bitrate alone, so a master playlist offering HEVC and AVC variants (Apple's newsroom clips) switches between codecs, and a rendition change can too. Each stream feeds one parsebin for its lifetime, and the parser that parsebin plugged for the first codec refuses the next: on the newsroom clip's HEVC 720p and AVC 1080p variants, `h265parse` was offered `video/x-h264` at the first switched fragment and the stream stopped with not-negotiated. When the CODECS of the variant or rendition being switched to name other media types than the current one's (MPEG audio also keeping its MPEG-1 or MPEG-2/4 kind), or either names none, the stream's next download goes to a new parsebin: the old one is stopped between downloads, which removes its pads, and the new one's pads link to the stream's tracks as `match_parsebin_to_track` already links a parsebin's replacement pads; decodebin3 replugs the decoder for the track's new caps. Measured with `playbin3` on the newsroom clip, which unpatched hlsdemux2 stops playing at the switch: 1472 of 1477 frames, the longest gap 100 ms.

## gst-plugins-good-adaptivedemux2-hls-date-ranges.patch

**Target:** `gst-plugins-good-1.28.10`, `ext/adaptivedemux2/hls/gsthlsdemux.c`, `hls/m3u8.c`, `hls/m3u8.h`
**Applied to:** libgstadaptivedemux2 (`hlsdemux2`), after the codec-change patch

hlsdemux2's playlist parser skips `EXT-X-DATERANGE`, the HLS tag that carries timed metadata outside the media segments (ad markers, chapter and program boundaries). AVFoundation reports each one as a `com.apple.quicktime.HLS` metadata cue, and WebKit's player builds the same cues from an element message. The parser keeps each range by `ID` (a later tag with the same ID replaces it): `CLASS`, `START-DATE`, `END-DATE`, `DURATION`, `END-ON-NEXT` and the `X-` client attributes. After each variant playlist update the demuxer posts an `hls-date-ranges` element message holding them, each placed in stream time through the `EXT-X-PROGRAM-DATE-TIME` of the last segment dated at or before its start. Its duration is `DURATION`, else `END-DATE` minus `START-DATE`, else for `END-ON-NEXT=YES` the distance to the next range of its class.

## gst-plugins-good-adaptivedemux2-hls-rendition-tags.patch

**Target:** `gst-plugins-good-1.28.10`, `ext/adaptivedemux2/hls/gsthlsdemux.c`, `hls/gsthlsdemux.h`, `hls/m3u8.c`, `hls/m3u8.h`
**Applied to:** libgstadaptivedemux2 (`hlsdemux2`), after the date-ranges patch

hlsdemux2 tags the track of an `EXT-X-MEDIA` rendition with its `LANGUAGE` and flags a `DEFAULT` one for selection, and drops its `NAME` and `CHARACTERISTICS`. A player labels the track with the name, and derives its kind from the characteristics (`public.accessibility.describes-video` is a description track, `public.accessibility.transcribes-spoken-dialog` captions, and so on), as AVFoundation does for the same playlist. The parser keeps `CHARACTERISTICS`; the track's tags carry the name as `GST_TAG_TITLE` and the characteristics as the string tag `hls-characteristics`, which the element registers.

## gst-plugins-good-adaptivedemux2-hls-track-order.patch

**Target:** `gst-plugins-good-1.28.10`, `ext/adaptivedemux2/hls/gsthlsdemux.c`, `hls/gsthlsdemux.h`, `hls/gsthlsdemux-stream.c`
**Applied to:** libgstadaptivedemux2 (`hlsdemux2`), after the rendition-tags patch

A period's stream collection lists its tracks in the order the demuxer creates them. hlsdemux2 creates a rendition's track when it sets up that rendition's stream, but the variant stream's own tracks -- its video, and the rendition it carries without a URI, usually the `DEFAULT` audio -- only once its first fragment has been parsed. A master playlist declaring English (in the variant), French and Spanish audio therefore yields French, Spanish, video, English, and a player presenting the collection's audio tracks in order lists the default rendition last; AVFoundation lists a media selection group's options as the playlist declares them. After adding a rendition stream's track and after creating the variant stream's tracks, the demuxer sorts the period's tracks by the position of their rendition in the master playlist (matching each track's stream id with the one the rendition's track is created with), leaving the tracks of no rendition first in their existing order.

## gst-plugins-good-adaptivedemux2-metadata-tracks.patch

**Target:** `gst-plugins-good-1.28.10`, `ext/adaptivedemux2/gstadaptivedemux.c`, `gstadaptivedemux-private.h`, `gstadaptivedemux-period.c`, `hls/gsthlsdemux-stream.c`
**Applied to:** libgstadaptivedemux2 (`hlsdemux2`), after the track-order patch

An MPEG-TS variant can carry timed metadata, ID3 tags in a stream of type 0x15, which hlsdemux2 announces as a metadata track of its stream collection. adaptivedemux2 cannot output it: `gst_adaptive_demux_output_slot_new` has pad templates for video, audio and subtitle tracks only and reaches `g_assert_not_reached` for any other type, so an application selecting the track aborts the process. Its default selection (`gst_adaptive_demux_period_select_default_tracks`) picks one video, audio and text track, where decodebin3 selects one stream of every known type, metadata included, so a TS file played through playbin3 exposes its ID3 stream and the same stream inside HLS does not. The element gets a `metadata_%02u` pad template and output slots for metadata tracks, and its default selection also picks a metadata track.

`gst_hls_demux_stream_create_tracks` gives each track of a variant stream the caps the master playlist's `CODECS` give its stream type. `CODECS` never describes timed metadata, so the metadata track's `GstStream` has no caps and an application cannot tell an ID3 track from other metadata. A metadata track the playlist gives no caps takes the caps of the stream it is demuxed from, which the demuxer's stream collection announces.

## gst-plugins-good-adaptivedemux2-container-track-id.patch

**Target:** `gst-plugins-good-1.28.10`, `ext/adaptivedemux2/gstadaptivedemux-track.c`
**Applied to:** libgstadaptivedemux2 (`hlsdemux2`), after the metadata-tracks patch

qtdemux tags each stream with `GST_TAG_CONTAINER_SPECIFIC_TRACK_ID`, the `track_ID` its `moov` gives it, and a player presents that as the track's ID (WebKit's `AudioTrack.id`, as MSE requires for SourceBuffer tracks). A track of an adaptive demuxer is fed by many containers -- every fragment, every variant it switches to, every rendition -- so the tag names none of them: the HLS renditions of a master playlist, each its own fMP4 with `track_ID` 1, all reached the page as track "1", and a variant switch could change a track's ID mid-stream. A track drops the tag from the tag events it outputs, leaving the player to identify the track by the stream it is.

## gst-plugins-bad-vtdec-completion-order.patch

**Target:** `gst-plugins-bad-1.28.10`, `sys/applemedia/vtdec.c`, `sys/applemedia/vtdec.h`
**Applied to:** libgstapplemedia (`vtdec`, `vtdec_hw`)

VideoToolbox uses asynchronous submission, which reports malformed Annex B input as a native decode error on 10.9. Every submission records its `GstVideoCodecFrame` identity in submission order. Callbacks mark completion under the queue mutex; only the completed prefix enters the existing PTS-sorted output queue. Error and dropped-frame callbacks complete their positions too. The submission call holds a reference while checking callback ownership because 10.9 can both invoke the error callback and return an error for the same frame.

Native completion ordering and bitstream display ordering are separate stages. `AquaWebKitSupport/tests/video-decoder-reordering.c` checks presentation order through the decoder.

## gst-plugins-bad-vtdec-h264-sps-colorimetry.patch

**Target:** `gst-plugins-bad-1.28.10`, `sys/applemedia/vtdec.c`
**Applied to:** libgstapplemedia (`vtdec`, `vtdec_hw`)

H.264 SPS VUI colour descriptions populate decoder output colorimetry when input caps leave it unspecified. The mappings and precedence follow h264parse: explicit caps take precedence, and ISO matrix, transfer, primaries and full-range fields describe the compressed samples.

## gst-plugins-bad-vtenc-h264-output-colorimetry.patch

**Target:** `gst-plugins-bad-1.28.10`, `sys/applemedia/vtenc.c`
**Applied to:** libgstapplemedia (H.264 encoder output)

The encoder output state describes the SPS VUI written by VideoToolbox, using h264parse's ISO colour mappings. On 10.9, VideoToolbox rejects post-10.9 colour-property values; input colour metadata therefore does not necessarily describe the encoded SPS. Parsing the generated AVC configuration record before publishing output caps gives WebCodecs `decoderConfig.colorSpace` the encoded colour description. The input colour state supplies the values when the SPS contains no mapped description.


## gst-plugins-good-aacparse-synchronized-input-minimum.patch

`gst-plugins-good-aacparse-synchronized-input-minimum.patch` repairs aacparse's
GstBaseParse input contract. Initial sync leaves a lookahead minimum based on the
second packet's length. A smaller complete final packet stays buffered until EOS,
which MSE append boundaries do not send. The ADTS layout fixture has 95 complete
1024-sample packets at 48 kHz, but only 94 reached its SourceBuffer. Once synchronized,
the parser now requests the seven-byte header, retains incomplete packet bodies
using needed_data, and restores the header minimum after each complete packet.
Lost-sync validation keeps its upstream next-header lookahead. The native
`AquaWebKitSupport/tests/aac-parser-append` harness checks byte identity, fragmented
appends, partial completion, truncated EOS, resync, and 7/9-byte minimum headers.

## gst-plugins-rs-closedcaption-optional-rendering.patch

**Target:** gst-plugins-rs 0.15.4, `video/closedcaption`.

Split the native Cairo/Pango overlay rendering into a default-on Cargo feature.
The full default plugin keeps its existing types, modules, and registrations.
Building without that feature omits only the CEA608/CEA708 overlay elements and
renderer-only helpers; all caption parsers and text converters stay unchanged.
WebCore uses the required `cea608tott` converter and renders WebVTT cues itself,
so it needs no second native caption renderer.

`AquaWebKitSupport/tests/closed-caption/run.sh` loads the actual deployed plugin
and checks exact WebVTT text and timing through WebCore's CEA-608 conversion path.
The existing in-band exposure and CEA608 cue-endtime layout tests cover browser
integration.

## gst-plugins-bad-mpegtsmux-dedicated-pcr-header.patch

The dedicated PCR packet header uses the program's configured PID before
serialization. This initializes the first packet as well as subsequent packets.
MediaSource restreams use a dedicated PCR PID so their program tables remain
identical across independently muxed segments with different audio/video start
orders.

## gst-plugins-bad-mpegtsmux-eac3.patch

**Target:** gst-plugins-bad 1.28.10, `gst/mpegtsmux`.

The generic transport muxer accepts framed EAC3 alongside its other supported
codecs. Both muxers use the shared 0x87 stream mapping, private PES header and
EAC3 descriptors from the ATSC implementation. ATSC keeps its restricted pad
caps and AC3 descriptor behavior. The media handoff supplies `ac3parse` so
channel metadata comes from the encoded frames.

## gst-plugins-good-scaletempo-gap-timing.patch

Computes clipped GAP duration in the input segment before converting its start
timestamp to the output segment. Continuous media handoff consumes post-scaletempo
GAP events as silence, including finite audio endings at nonunit playback rates.
The isolated capture probes cover 0.5× and 2× playback through EOS.

## fdk-aac-adts-channel-configuration.patch

**Target:** `fdk-aac-3.0.0`, `cpp/libMpegTPEnc/src/tpenc_lib.cpp`
**Applied to:** libfdk-aac (fdkaacenc)

ADTS reserves three bits for the channel configuration. FDK maps rear-surround 7.1 to MPEG configuration 12, which `adtsWrite_EncodeHeader` truncates to 4. The resulting frames cannot decode. `transportEnc_Init` selects configuration zero for ADTS configurations above 7; the transport's existing Program Config Element writer supplies the complete channel layout and repeats it in the stream. Audio samples and channel positions retain their original mapping.

## gst-plugins-bad-fdkaacenc-header-period.patch

**Target:** `gst-plugins-bad-1.28.10`, `ext/fdkaac/gstfdkaacenc.c`, `ext/fdkaac/gstfdkaacenc.h`
**Applied to:** fdkaacenc

The `header-period` property exposes FDK's `AACENC_HEADER_PERIOD`, retaining its automatic default. Capture selects one frame so every AAC access unit includes any required Program Config Element and remains decodable after segment selection or encoder-delay trimming. FDK's framed ADTS output goes directly to the transport muxer.

## gst-libav-utvideo.patch

Maps FFmpeg's UT Video codec to `video/x-utvideo`, exposing the existing encoder and decoder with codec initialization data for local media transport.

## gst-plugins-good-rtpmp4gpay-channel-count.patch

MPEG-4 Generic RTP advertises the audio channel count from negotiated caps, or the AudioSpecificConfig mapping when caps omit it. The AAC channel configuration code is an index, including 7.1 layouts at indices 7 and 12. Program Config Element layouts use the caps channel count. Explicit-frequency AudioSpecificConfig reads the 24-bit frequency before the channel configuration, as the syntax requires. `tests/legacy-extensions/check-rtp-audio-config.py` covers both eight-channel configurations, stereo and explicit sample rates.


## gst-plugins-good-adaptivedemux2-buffering-query.patch

**Target:** gst-plugins-good 1.28.10, `ext/adaptivedemux2/gstadaptivedemux.c` and its private header.

Element and source-pad BUFFERING queries match queue2 in queue mode: they report
busy, the smoothed percentage, and STREAM statistics for every format. An initial
percentage of -1 reports busy at 0%. The range fields remain untouched.

Queries read `query_percent` and `query_busy` under a dedicated mutex. Buffering
updates publish the existing `percent` and `is_buffering` values with `tracks_lock`
held; reset publishes the initial values. The snapshot lock covers only these
copies, and readers release it before writing the query. No streaming, scheduler,
manifest or output lock is acquired by the query handler.

## gst-plugins-good-adaptivedemux2-sparse-text.patch

**Target:** gst-plugins-good 1.28.10, `ext/adaptivedemux2/gstadaptivedemux.c`, `gstadaptivedemux-private.h`, `gstadaptivedemux-stream.c`, `gstadaptivedemux-stream.h`, `gstadaptivedemux-track.c`, `hls/gsthlsdemux.c`, `hls/gsthlsdemux-playlist-loader.c`, `hls/gsthlsdemux-stream.c`, `hls/gsthlsdemux-stream.h`, `hls/m3u8.c`, `hls/m3u8.h`
**Applied to:** libgstadaptivedemux2 (`hlsdemux2`), after the buffering-query patch

`hlsdemux2` flags a text rendition `GST_STREAM_FLAG_SPARSE`, and playsink and the stream synchronizer honour that, but the output loop treated a track with no timed data alike for every type, so a subtitle fragment that was late held back audio and video. A dry sparse track makes the loop wait only when no other output remains, which is a presentation of sparse data, and buffering levels leave sparse tracks out. When the other outputs have ended, a dry sparse track ends with them and its stream stops, so a subtitle request still out does not hold back the element's end.

A text stream can stop by itself while selected, with its tracks' sink pads active. Deselecting drops the track's stored events, caps among them, and parsebin resends caps only when those pads are activated again, which a new decodebin3 slot needs before it exposes an output. So `handle_stream_selection` deactivates the pads of any stream that should not run, not only of one it stops.

Playbin3 releases a deselected track's output while handling `streams-selected`, and a pad being released returns `GST_FLOW_FLUSHING`. A buffer still in multiqueue at that moment leaves its queue returning `GST_FLOW_FLUSHING` to the next stream on that slot, until a flush from upstream, and the output loop stops all tracks on that return. So before the EOS of a sparse output no longer used, the deselect flushes it. Other tracks go without: a flush makes an audio or video sink lose its state, and the text sink has async state changes off.

A stream carrying only text, beside streams that do not, does not act for the presentation. It pushes no EOS in mid-playback, which decodebin3 and playbin3 answer by tearing down the text output, and which can overtake a fragment pushed just before it:
- A fragment that left the live window while downloading is dropped, and the stream goes on from its position or the playlist's first segment. A playlist that matches neither the stream's last one nor the variant's is adopted from the stream's position, and a partial segment that has gone falls back to looking up the position. Other streams still report lost sync, which seeks the demuxer to the live head.
- After exhausting its fragment retries, or when its rendition playlist cannot be fetched, it posts one warning and stops with its playlist loader. Selecting the track again restarts it. Variants, audio renditions and text-only presentations keep their errors.

`gst_adaptive_demux2_stream_handle_playlist_eos` asks whether the presentation is live, so a rendition whose own playlist had `EXT-X-ENDLIST` while the variant continued waited for a manifest update that could not help. A `media_has_ended` stream vfunc, which HLS answers from the stream's own playlist, ends it there. In forward playback `gst_adaptive_demux2_stream_end_of_manifest` stops a text stream beside others, and any other stream reaches EOS.

`MediaPlayerPrivateGStreamer::configureParsebin` stops parsebin at `application/x-subtitle-vtt`, so each WebVTT fragment reaches its track as one unparsed buffer. hlsdemux2 assigns a fragment a stream time only at a discontinuity and relies on a parser for the rest, so every WebVTT fragment takes its segment's or part's stream time. A track level measured from those times paces the stream's fetching. subparse reads neither value from its input.

The last playlist of a live stream, the one that gains `EXT-X-ENDLIST`, continues the live timeline. `gst_hls_media_playlist_parse` gives a playlist without live semantics stream times from 0, and `gst_hls_media_playlist_sync_to_playlist` carried a reference's time only to a segment with none, so cues mapped through it landed at the start of the timeline. A playlist's `on_live_timeline` records that it was synchronized to a live playlist or to one that continued a live timeline.

`gst_hls_demux_stream_handle_playlist_update` matches the current segment in a new playlist best-effort, relying on the embedded timestamps checked later, and can replace a segment that has left the playlist with the next one while the old one is downloading. Audio and video correct that from their timestamps. A WebVTT fragment has nothing that does, so advancing after it lost the replacement: a rendition selected again restarts from its out-of-date playlist, which made this routine. A WebVTT stream stays on the replacement instead of advancing.

`check_and_handle_selection_update_locked` releases the tracks lock while it posts `streams-selected`, and other paths in the loop drop it too. `gst_adaptive_demux_stop_tasks` signals `tracks_add` once, so a stop arriving in such a window reached no waiter and the output loop then waited forever, with the seek or state change that asked for the stop joined to it. The loop checks for a stop immediately before waiting, holding the lock up to the wait.

`gst_hls_demux_seek` and the snap path of `gst_adaptive_demux_handle_seek_event` wait on a stream that returns BUSY. A seek stops the streams first, and a stopped rendition without a playlist loads none, so a seek landing while a newly selected rendition fetched its first playlist spun forever on the seeking thread. The seek skips such a stream, whose restart looks up its position in the first playlist, and a snap seek keeps its target. A snap seek prefers a video stream, a backport from gst-plugins-good 1.29.2.

## gst-plugins-base-playbin3-remove-text-output.patch

**Target:** gst-plugins-base 1.28.10, `gst/playback/gstplaysink.c`, `gst/playback/gstplaybin3.c`
**Applied to:** libgstplayback

The player selects a text stream only while its track is showing or hidden, so playbin3 removes the text output of a running pipeline when captions go off.

`gst_adaptive_demux_output_slot_free` pushes EOS on a deselected track's output, and a stream that ended waits in the stream synchronizer until the other streams end or a flush arrives, holding its pad's stream lock. `gst_play_sink_release_pad` deactivates the pad, which waits for that lock, while the demuxer's output task, which feeds the other streams, is posting the `streams-selected` that caused the release. Releasing the text pad sends flush-start first, which wakes the synchronizer, and flush-stop to its target after deactivating it, because the text chain stays for a later stream.

`remove_combiner` releases the combiner's pads and clears them on their decoded pads, so a decoded pad's later removal does not release them again. When captions come back, decodebin3 can reuse a decoded pad that outlived the combiner without adding it again, so `reconfigure_output` links every decoded pad of the type to the new combiner.

## gst-plugins-good-adaptivedemux2-hls-pkcs7-padding.patch

**Target:** gst-plugins-good 1.28.10, `ext/adaptivedemux2/hls/gsthlsdemux-stream.c`
**Applied to:** libgstadaptivedemux2 (`hlsdemux2`), after the sparse text patch

hlsdemux2 rejects a decrypted fragment whose PKCS7 padding byte is 0, or above the block size or the buffer, with a flow error. The patch also posts a decrypt error for it, or ends a text-only stream as a failed download does. The flow error alone stops the stream and leaves playback stalled with nothing reported.

## gst-plugins-good-adaptivedemux2-hls-empty-playlist.patch

**Target:** gst-plugins-good 1.28.10, `ext/adaptivedemux2/hls/gsthlsdemux-playlist-loader.c`
**Applied to:** libgstadaptivedemux2 (`hlsdemux2`), after the PKCS7 padding patch

A transfer that ends without data, an empty 200 response or a zero-byte file, completes its request with no buffer: `on_read_ready` goes to `finish_transfer` on a read of 0 bytes without adding one, and an element transfer ends the same way on an EOS without data. The playlist loader's `on_download_complete` asserts the buffer, which aborts the process. The patch sends a completed download without a buffer to `handle_download_error`, so the loader retries and, after `max-retries`, reports the playlist as failed: a variant falls back to another variant or posts "Could not update any variant playlist". `tests/hls-uri-source-transfers/run.sh empty-playlist` covers it.

## gst-plugins-good-adaptivedemux2-stop-streams-before-pad-deactivation.patch

**Target:** gst-plugins-good 1.28.10, `ext/adaptivedemux2/gstadaptivedemux.c`, `gstadaptivedemux-stream.c`, `hls/gsthlsdemux.c`
**Applied to:** libgstadaptivedemux2 (`hlsdemux2`), after the empty playlist patch

`gst_hls_demux_process_initial_manifest` waits in `gst_adaptive_demux2_stream_wait_prepared()` for the first variant playlist. It runs in the sink pad's event function, on the thread that delivered the manifest, which holds the pad's stream lock. `gst_adaptive_demux_change_state` stops the streams, which wakes that wait, after the parent class's PAUSED to READY, and the parent class deactivates the sink pad, which takes the stream lock. A state change to READY while the first variant playlist is loading therefore waits for it, and never returns when the playlist fails, is refused or is empty. The patch also stops the streams before the parent class's state change, after `running` is cleared, and makes the wait follow `running` under the stream's prepare lock:

- `gst_adaptive_demux2_stream_stop_default` and the lost-sync stop in `gst_adaptive_demux2_stream_load_a_fragment` write `STOPPED` and broadcast the prepare condition with the prepare lock held, as `gst_adaptive_demux2_stream_mark_prepared` does.
- `gst_adaptive_demux2_stream_wait_prepared` waits only while the demuxer is running, and answers FALSE when it is not.
- `gst_hls_demux_wait_for_variant_playlist` checks for a stopped stream and a demuxer that is not running, and sets `WAITING_PREPARE`, with the prepare lock held.

A thread that checked `running` before it cleared holds the prepare lock until it sleeps, so the stop, which takes that lock for every stream of every period (streams join a period under the tracks lock the stop holds), finds it asleep and wakes it. A thread that checks afterwards does not wait, whatever a concurrent writer leaves in the stream's state, so a manifest that reaches the demuxer during the state change returns. The prepare lock is innermost: it is held over the state write, the check and the condition only, under the tracks, scheduler or manifest lock of the caller.

`tests/hls-uri-source-transfers/run.sh` ends its `remote-file`, `manifest-scheme` and `empty-playlist` cases with the wait in place, and its `teardown-manifest` case delivers the manifest after the streams stop.

## dav1d-nasm-depfile.patch

**Target:** dav1d 1.5.5, `meson.build`

dav1d's nasm generator names a depfile with `-MF` and no `-M`, `-MG` or `-MD`, and nasm 2.16 writes
dependencies only under one of those, so ninja records none for any assembly object and an edit to
`x86inc.asm` or `config.asm` rebuilds nothing. `-MD` makes nasm assemble and write the depfile
meson declares.

## gst-plugins-good-deinterlace-nasm-depfile.patch

**Target:** gst-plugins-good 1.28.10, `gst/deinterlace/meson.build`

The deinterlace plug-in assembles `x86/yadif.asm` with no depfile, so ninja records nothing of the
files it `%include`s. The generator declares one and passes nasm `-MQ`/`-MD` to write it.

