// The presenter's Y'CbCr-to-R'G'B' conversion (YCbCrToRGBMatrixCocoa.h) against the matrix it implements.
#include "YCbCrToRGBMatrixCocoa.h"
#include <algorithm>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <vector>

using namespace WebCore;

static unsigned failures;
static void check(bool passed, const char* what)
{
    printf("%s %s\n", passed ? "PASS" : "FAIL", what);
    failures += !passed;
}

static void exact(const GstVideoColorimetry& colorimetry, int y, int u, int v, double rgb[3])
{
    double kr, kb;
    gst_video_color_matrix_get_Kr_Kb(colorimetry.matrix, &kr, &kb);
    bool limited = colorimetry.range == GST_VIDEO_COLOR_RANGE_16_235;
    double luma = limited ? (y - 16) / 219.0 : y / 255.0;
    double pb = (u - 128) / (limited ? 224.0 : 255.0);
    double pr = (v - 128) / (limited ? 224.0 : 255.0);
    double kg = 1 - kr - kb;
    rgb[0] = luma + 2 * (1 - kr) * pr;
    rgb[1] = luma - 2 * kb * (1 - kb) / kg * pb - 2 * kr * (1 - kr) / kg * pr;
    rgb[2] = luma + 2 * (1 - kb) * pb;
    for (int i = 0; i < 3; i++)
        rgb[i] = std::clamp(rgb[i] * 255, 0.0, 255.0);
}

static GstVideoFrame mapped(GstVideoInfo& info, GstBuffer* buffer, GstMapFlags flags)
{
    GstVideoFrame frame;
    if (!gst_video_frame_map(&frame, &info, buffer, flags))
        abort();
    return frame;
}

int main()
{
    gst_init(nullptr, nullptr);
    struct { const char* name; const char* colorimetry; } cases[] = {
        { "BT.601 limited", GST_VIDEO_COLORIMETRY_BT601 }, { "BT.709 limited", GST_VIDEO_COLORIMETRY_BT709 },
        { "BT.2020 limited", GST_VIDEO_COLORIMETRY_BT2020 }, { "BT.601 full", "1:4:0:0" },
    };
    char label[160];
    for (auto& entry : cases) {
        GstVideoColorimetry colorimetry;
        if (!gst_video_colorimetry_from_string(&colorimetry, entry.colorimetry))
            abort();
        YCbCrToRGBMatrix matrix;
        snprintf(label, sizeof(label), "%s: a matrix exists", entry.name);
        check(makeYCbCrToRGBMatrix(colorimetry, RGBPixelOrder::ARGB, matrix), label);

        // Every luma level at neutral chroma, then every third level of all three.
        std::vector<uint8_t> pixels;
        std::vector<int> inputs;
        for (int y = 0; y < 256; y++)
            inputs.insert(inputs.end(), { y, 128, 128 });
        for (int y = 0; y < 256; y += 3) {
            for (int u = 0; u < 256; u += 3) {
                for (int v = 0; v < 256; v += 3)
                    inputs.insert(inputs.end(), { y, u, v });
            }
        }
        size_t count = inputs.size() / 3;
        pixels.resize(count * 4);
        for (size_t i = 0; i < count; i++) {
            pixels[i * 4] = static_cast<uint8_t>(i * 7);
            for (int k = 0; k < 3; k++)
                pixels[i * 4 + 1 + k] = static_cast<uint8_t>(inputs[i * 3 + k]);
        }
        check(convertAYUVToRGB(matrix, pixels.data(), count, 1, count * 4), "the conversion runs where the pixels lie");
        double worst = 0;
        bool alphaKept = true;
        for (size_t i = 0; i < count; i++) {
            double rgb[3];
            exact(colorimetry, inputs[i * 3], inputs[i * 3 + 1], inputs[i * 3 + 2], rgb);
            alphaKept &= pixels[i * 4] == static_cast<uint8_t>(i * 7);
            for (int k = 0; k < 3; k++)
                worst = std::max(worst, std::abs(pixels[i * 4 + 1 + k] - rgb[k]));
        }
        snprintf(label, sizeof(label), "%s: every sample within one level of the matrix (worst %.3f)", entry.name, worst);
        check(worst <= 1, label);
        check(alphaKept, "alpha passes through");
        // The same samples into BGRA are the ARGB results reordered.
        std::vector<uint8_t> reordered(count * 4);
        for (size_t i = 0; i < count; i++) {
            reordered[i * 4] = static_cast<uint8_t>(i * 7);
            for (int k = 0; k < 3; k++)
                reordered[i * 4 + 1 + k] = static_cast<uint8_t>(inputs[i * 3 + k]);
        }
        YCbCrToRGBMatrix bgra;
        bool sameInBGRA = makeYCbCrToRGBMatrix(colorimetry, RGBPixelOrder::BGRA, bgra) && convertAYUVToRGB(bgra, reordered.data(), count, 1, count * 4);
        for (size_t i = 0; i < count && sameInBGRA; i++)
            sameInBGRA = reordered[i * 4] == pixels[i * 4 + 3] && reordered[i * 4 + 1] == pixels[i * 4 + 2] && reordered[i * 4 + 2] == pixels[i * 4 + 1] && reordered[i * 4 + 3] == pixels[i * 4];
        snprintf(label, sizeof(label), "%s: the BGRA order holds the same values", entry.name);
        check(sameInBGRA, label);
        bool limited = colorimetry.range == GST_VIDEO_COLOR_RANGE_16_235;
        int black = limited ? 16 : 0, white = limited ? 235 : 255;
        snprintf(label, sizeof(label), "%s: black %d -> %d, white %d -> %d, mid-grey 128 -> %d", entry.name, black, pixels[black * 4 + 1], white, pixels[white * 4 + 1], pixels[128 * 4 + 1]);
        double grey[3];
        exact(colorimetry, 128, 128, 128, grey);
        check(!pixels[black * 4 + 1] && pixels[white * 4 + 1] == 255 && std::abs(pixels[128 * 4 + 1] - grey[0]) <= 0.5, label);
    }

    // A 1080p I420 frame through GstVideoConverter: straight to ARGB, and to AYUV followed by the matrix.
    for (auto colorimetryName : { GST_VIDEO_COLORIMETRY_BT601, GST_VIDEO_COLORIMETRY_BT709 }) {
        const int width = 1920, height = 1080;
        GstVideoInfo input, direct, packed;
        gst_video_info_set_format(&input, GST_VIDEO_FORMAT_I420, width, height);
        gst_video_colorimetry_from_string(&input.colorimetry, colorimetryName);
        gst_video_info_set_format(&direct, GST_VIDEO_FORMAT_ARGB, width, height);
        direct.colorimetry = input.colorimetry;
        direct.colorimetry.matrix = GST_VIDEO_COLOR_MATRIX_RGB;
        direct.colorimetry.range = GST_VIDEO_COLOR_RANGE_0_255;
        gst_video_info_set_format(&packed, GST_VIDEO_FORMAT_AYUV, width, height);
        packed.colorimetry = input.colorimetry;
        GstBuffer* source = gst_buffer_new_allocate(nullptr, GST_VIDEO_INFO_SIZE(&input), nullptr);
        {
            GstVideoFrame frame = mapped(input, source, GST_MAP_WRITE);
            for (int row = 0; row < height; row++) {
                for (int column = 0; column < width; column++)
                    static_cast<uint8_t*>(GST_VIDEO_FRAME_PLANE_DATA(&frame, 0))[row * GST_VIDEO_FRAME_PLANE_STRIDE(&frame, 0) + column] = 16 + column % 220;
            }
            for (int plane = 1; plane < 3; plane++)
                memset(GST_VIDEO_FRAME_PLANE_DATA(&frame, plane), 128, GST_VIDEO_FRAME_PLANE_STRIDE(&frame, plane) * (height / 2));
            gst_video_frame_unmap(&frame);
        }
        GstBuffer* directBuffer = gst_buffer_new_allocate(nullptr, GST_VIDEO_INFO_SIZE(&direct), nullptr);
        GstBuffer* packedBuffer = gst_buffer_new_allocate(nullptr, GST_VIDEO_INFO_SIZE(&packed), nullptr);
        GstVideoConverter* directConverter = gst_video_converter_new(&input, &direct, nullptr);
        GstVideoConverter* packedConverter = gst_video_converter_new(&input, &packed, nullptr);
        YCbCrToRGBMatrix matrix;
        makeYCbCrToRGBMatrix(input.colorimetry, RGBPixelOrder::ARGB, matrix);
        double best[2] = { 1e9, 1e9 };
        int directWorst = 0, matrixWorst = 0;
        for (int round = 0; round < 6; round++) {
            for (int path = 0; path < 2; path++) {
                GstVideoFrame from = mapped(input, source, GST_MAP_READ);
                GstVideoFrame to = mapped(path ? packed : direct, path ? packedBuffer : directBuffer, GST_MAP_WRITE);
                auto start = std::chrono::steady_clock::now();
                gst_video_converter_frame(path ? packedConverter : directConverter, &from, &to);
                if (path)
                    convertAYUVToRGB(matrix, GST_VIDEO_FRAME_PLANE_DATA(&to, 0), width, height, GST_VIDEO_FRAME_PLANE_STRIDE(&to, 0));
                double milliseconds = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - start).count();
                if (round)
                    best[path] = std::min(best[path], milliseconds);
                auto* row = static_cast<uint8_t*>(GST_VIDEO_FRAME_PLANE_DATA(&to, 0)) + 540 * GST_VIDEO_FRAME_PLANE_STRIDE(&to, 0);
                for (int column = 0; column < width; column++) {
                    double rgb[3];
                    exact(input.colorimetry, 16 + column % 220, 128, 128, rgb);
                    int difference = static_cast<int>(std::lround(std::abs(row[column * 4 + 1] - rgb[0])));
                    (path ? matrixWorst : directWorst) = std::max(path ? matrixWorst : directWorst, difference);
                }
                gst_video_frame_unmap(&to);
                gst_video_frame_unmap(&from);
            }
        }
        snprintf(label, sizeof(label), "%s 1080p frame: converter to AYUV + matrix within one level (worst %d; the converter's own ARGB: %d)", colorimetryName, matrixWorst, directWorst);
        check(matrixWorst <= 1, label);
        printf("     %s 1080p frame: converter to ARGB %.2f ms, converter to AYUV + matrix %.2f ms\n", colorimetryName, best[0], best[1]);
        gst_video_converter_free(directConverter);
        gst_video_converter_free(packedConverter);
        gst_buffer_unref(source);
        gst_buffer_unref(directBuffer);
        gst_buffer_unref(packedBuffer);
    }
    printf("Y'CbCr to R'G'B' matrix: FAILED=%u\n", failures);
    return failures ? 1 : 0;
}
