/*
 * Copyright (C) 2026 Wowfunhappy. All rights reserved.
 * SPDX-License-Identifier: BSD-2-Clause
 */
#pragma once

#include <Accelerate/Accelerate.h>
#include <cmath>
#include <gst/video/video.h>

namespace WebCore {

// A colorimetry's Y'CbCr-to-R'G'B' conversion of 8-bit AYUV pixels into full-range ARGB or BGRA, as the
// fixed-point matrix, biases and divisor vImageMatrixMultiply_ARGB8888 takes: a result is rounded to the
// nearest level.
enum class RGBPixelOrder : uint8_t { ARGB, BGRA };

struct YCbCrToRGBMatrix {
    static constexpr int32_t divisor = 8192;
    int16_t matrix[16] { };
    int16_t preBias[4] { };
    int32_t postBias[4] { };
};

inline bool makeYCbCrToRGBMatrix(const GstVideoColorimetry& colorimetry, RGBPixelOrder order, YCbCrToRGBMatrix& result)
{
    double kr = 0;
    double kb = 0;
    if (!gst_video_color_matrix_get_Kr_Kb(colorimetry.matrix, &kr, &kb))
        return false;
    // Component order: Y, U, V, A.
    int offset[GST_VIDEO_MAX_COMPONENTS];
    int scale[GST_VIDEO_MAX_COMPONENTS];
    gst_video_color_range_offsets(colorimetry.range, gst_video_format_get_info(GST_VIDEO_FORMAT_AYUV), offset, scale);
    double kg = 1 - kr - kb;
    double luma = 255.0 / scale[0];
    double chromaU = 255.0 / scale[1];
    double chromaV = 255.0 / scale[2];
    auto fixed = [](double coefficient) {
        return static_cast<int16_t>(std::lround(coefficient * YCbCrToRGBMatrix::divisor));
    };
    // matrix[source * 4 + destination]; sources A, Y, U, V.
    enum { A, Y, U, V };
    bool isARGB = order == RGBPixelOrder::ARGB;
    int alpha = isARGB ? 0 : 3;
    int R = isARGB ? 1 : 2;
    int G = isARGB ? 2 : 1;
    int B = isARGB ? 3 : 0;
    result = { };
    result.matrix[A * 4 + alpha] = fixed(1);
    for (auto destination : { R, G, B })
        result.matrix[Y * 4 + destination] = fixed(luma);
    result.matrix[V * 4 + R] = fixed(2 * (1 - kr) * chromaV);
    result.matrix[U * 4 + G] = fixed(-2 * kb * (1 - kb) / kg * chromaU);
    result.matrix[V * 4 + G] = fixed(-2 * kr * (1 - kr) / kg * chromaV);
    result.matrix[U * 4 + B] = fixed(2 * (1 - kb) * chromaU);
    result.preBias[Y] = -offset[0];
    result.preBias[U] = -offset[1];
    result.preBias[V] = -offset[2];
    for (auto destination : { R, G, B })
        result.postBias[destination] = YCbCrToRGBMatrix::divisor / 2;
    return true;
}

// Converts rows of AYUV pixels to the matrix's R'G'B' order where they lie.
inline bool convertAYUVToRGB(const YCbCrToRGBMatrix& matrix, void* pixels, size_t width, size_t height, size_t rowBytes)
{
    vImage_Buffer buffer { pixels, static_cast<vImagePixelCount>(height), static_cast<vImagePixelCount>(width), rowBytes };
    return vImageMatrixMultiply_ARGB8888(&buffer, &buffer, matrix.matrix, YCbCrToRGBMatrix::divisor, matrix.preBias, matrix.postBias, kvImageNoFlags) == kvImageNoError;
}

} // namespace WebCore
