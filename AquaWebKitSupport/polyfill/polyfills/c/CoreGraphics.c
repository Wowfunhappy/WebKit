// CoreGraphics: entry points and constants modern WebKit references that 10.9's CoreGraphics does not
// export, or exports with behaviour that has to be replaced.
#include "wk_polyfill.h"
#include "wk_icc.h"
#include "wk_helpers.h"
#include "wk_coregraphics.h"

#include <emmintrin.h>
#include <stdatomic.h>
#include <CoreFoundation/CoreFoundation.h>
#include <CoreGraphics/CoreGraphics.h>
#include <IOSurface/IOSurface.h>
#include <objc/objc.h>
#include <objc/objc-sync.h>
#include <objc/runtime.h>
#include <limits.h>
#include <math.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

WK_POLYFILL_CONST("CoreGraphics", CFStringRef, kCGColorSpaceGenericXYZ, CFSTR("kCGColorSpaceGenericXYZ"));
// Display P3 primaries with the SMPTE ST 2084 transfer function.
WK_POLYFILL_CONST("CoreGraphics", CFStringRef, kCGColorSpaceDisplayP3_PQ, CFSTR("kCGColorSpaceDisplayP3_PQ"));
// Extended ICC property lists carry the range independently of the profile's primaries and transfer.
WK_POLYFILL_CONST("CoreGraphics", CFStringRef, kCGColorSpaceExtendedRange, CFSTR("kCGColorSpaceExtendedRange"));
WK_POLYFILL_CONST("CoreGraphics", CFStringRef, kCGGradientInterpolatesPremultiplied, CFSTR("kCGGradientInterpolatesPremultiplied"));

#pragma mark - CGColorSpace name constants (10.11.2+)
WK_POLYFILL_CONST("CoreGraphics", CFStringRef, kCGColorSpaceDisplayP3, CFSTR("kCGColorSpaceDisplayP3"));
WK_POLYFILL_CONST("CoreGraphics", CFStringRef, kCGColorSpaceExtendedSRGB, CFSTR("kCGColorSpaceExtendedSRGB"));
WK_POLYFILL_CONST("CoreGraphics", CFStringRef, kCGColorSpaceLinearSRGB, CFSTR("kCGColorSpaceLinearSRGB"));
WK_POLYFILL_CONST("CoreGraphics", CFStringRef, kCGColorSpaceExtendedLinearSRGB, CFSTR("kCGColorSpaceExtendedLinearSRGB"));
WK_POLYFILL_CONST("CoreGraphics", CFStringRef, kCGColorSpaceExtendedDisplayP3, CFSTR("kCGColorSpaceExtendedDisplayP3"));
WK_POLYFILL_CONST("CoreGraphics", CFStringRef, kCGColorSpaceLinearDisplayP3, CFSTR("kCGColorSpaceLinearDisplayP3"));
WK_POLYFILL_CONST("CoreGraphics", CFStringRef, kCGColorSpaceExtendedLinearDisplayP3, CFSTR("kCGColorSpaceExtendedLinearDisplayP3"));
WK_POLYFILL_CONST("CoreGraphics", CFStringRef, kCGColorSpaceITUR_2020, CFSTR("kCGColorSpaceITUR_2020"));
WK_POLYFILL_CONST("CoreGraphics", CFStringRef, kCGColorSpaceExtendedITUR_2020, CFSTR("kCGColorSpaceExtendedITUR_2020"));
WK_POLYFILL_CONST("CoreGraphics", CFStringRef, kCGColorSpaceROMMRGB, CFSTR("kCGColorSpaceROMMRGB"));

// ---------------------------------------------------------------------------------------------
// Wide-gamut / extended-range colour space names (10.11-10.12+), all ABSENT on 10.9 (probed: only
// kCGColorSpaceSRGB exists; even kCGColorSpaceLinearSRGB is missing, and
// CGColorSpaceCreateWithName(CFSTR("kCGColorSpaceExtendedSRGB")) returns NULL).
//
// Supplying the NAMES alone would be worse than useless: DestinationColorSpace would hold a NULL
// CGColorSpaceRef and trip its own ASSERT. So the names come with a CGColorSpaceCreateWithName that
// knows what to do with them.
WK_POLYFILL_CONST("CoreGraphics", CFStringRef, kCGColorSpaceExtendedRec2020, CFSTR("kCGColorSpaceExtendedRec2020"));

// A space CGColorSpaceCreateWithName synthesizes below is built from ICC data, which 10.9 leaves unnamed;
// it carries the name it was created under. 10.9's CGColorSpaceCopyName names the spaces 10.9 knows.
static const void *wk_colorSpaceNameKey(void)
{
    return (const void *)sel_registerName("wk_colorSpaceName");
}

static CFStringRef wk_colorSpaceName(CGColorSpaceRef space)
{
    return space ? (CFStringRef)objc_getAssociatedObject((id)space, wk_colorSpaceNameKey()) : NULL;
}

static CGColorSpaceRef wk_nameColorSpace(CGColorSpaceRef space, CFStringRef name)
{
    if (space)
        objc_setAssociatedObject((id)space, wk_colorSpaceNameKey(), (id)name, OBJC_ASSOCIATION_COPY);
    return space;
}

WK_POLYFILL_REPLACES("CoreGraphics", CFStringRef, CGColorSpaceCopyName, (CGColorSpaceRef space))
{
    CFStringRef name = wk_colorSpaceName(space);
    return name ? CFRetain(name) : WK_ORIGINAL(CGColorSpaceCopyName)(space);
}

// CGColorSpaceGetName (10.12+) is CGColorSpaceCopyName with +0 "get" ownership.
WK_POLYFILL_ABSENT("CoreGraphics", CFStringRef, CGColorSpaceGetName, (CGColorSpaceRef space))
{
    CFStringRef name = CGColorSpaceCopyName(space);
    return name ? (CFStringRef)CFAutorelease(name) : NULL;
}

static const void *wk_extendedColorSpaceKey(void)
{
    return (const void *)sel_registerName("wk_extendedColorSpace");
}

static bool wk_colorSpaceUsesExtendedRange(CGColorSpaceRef space)
{
    return space && objc_getAssociatedObject((id)space, wk_extendedColorSpaceKey()) != nil;
}

// Quartz preserves out-of-range components in float bitmaps. An independent ICC wrapper carries
// the storage-range contract while retaining the native profile's color matching.
static CGColorSpaceRef wk_createExtendedColorSpace(CGColorSpaceRef space)
{
    if (!space || wk_colorSpaceUsesExtendedRange(space))
        return space ? CGColorSpaceRetain(space) : NULL;
    CFDataRef profile = CGColorSpaceCopyICCProfile(space);
    if (!profile)
        return NULL;
    CGColorSpaceRef result = CGColorSpaceCreateWithICCProfile(profile);
    CFRelease(profile);
    if (result)
        objc_setAssociatedObject((id)result, wk_extendedColorSpaceKey(), (id)kCFBooleanTrue, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return result;
}

WK_POLYFILL_ABSENT("CoreGraphics", CGColorSpaceRef, CGColorSpaceCreateExtended, (CGColorSpaceRef space))
{
    return wk_createExtendedColorSpace(space);
}

WK_POLYFILL_REPLACES("CoreGraphics", bool, CGColorSpaceEqualToColorSpace, (CGColorSpaceRef first, CGColorSpaceRef second))
{
    return wk_colorSpaceUsesExtendedRange(first) == wk_colorSpaceUsesExtendedRange(second)
        && WK_ORIGINAL(CGColorSpaceEqualToColorSpace)(first, second);
}

// An ICC-based space's property list is its profile data.
WK_POLYFILL_REPLACES("CoreGraphics", CFPropertyListRef, CGColorSpaceCopyPropertyList, (CGColorSpaceRef space))
{
    // A named space's property list is its name.
    CFStringRef name = wk_colorSpaceName(space);
    if (name)
        return CFRetain(name);
    if (!wk_colorSpaceUsesExtendedRange(space)) {
        CFDataRef original = wk_iccOriginalProfile(space);
        return original ? CFRetain(original) : WK_ORIGINAL(CGColorSpaceCopyPropertyList)(space);
    }
    CFDataRef profile = CGColorSpaceCopyICCProfile(space);
    if (!profile)
        return NULL;
    const void *keys[] = { CFSTR("kCGColorSpaceICCData"), CFSTR("kCGColorSpaceExtendedRange") };
    const void *values[] = { profile, kCFBooleanTrue };
    CFDictionaryRef result = CFDictionaryCreate(NULL, keys, values, 2, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFRelease(profile);
    return result;
}

WK_POLYFILL_REPLACES("CoreGraphics", CGColorSpaceRef, CGColorSpaceCreateWithPropertyList, (CFPropertyListRef propertyList))
{
    if (propertyList && CFGetTypeID(propertyList) == CFDictionaryGetTypeID()) {
        CFDictionaryRef dictionary = (CFDictionaryRef)propertyList;
        CFTypeRef extended = CFDictionaryGetValue(dictionary, CFSTR("kCGColorSpaceExtendedRange"));
        CFTypeRef profile = CFDictionaryGetValue(dictionary, CFSTR("kCGColorSpaceICCData"));
        if (extended == kCFBooleanTrue && profile && CFGetTypeID(profile) == CFDataGetTypeID()) {
            CGColorSpaceRef result = CGColorSpaceCreateWithICCProfile((CFDataRef)profile);
            if (result)
                objc_setAssociatedObject((id)result, wk_extendedColorSpaceKey(), (id)kCFBooleanTrue, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            return result;
        }
    }
    if (propertyList && CFGetTypeID(propertyList) == CFDataGetTypeID())
        return CGColorSpaceCreateWithICCProfile((CFDataRef)propertyList);
    if (propertyList && CFGetTypeID(propertyList) == CFStringGetTypeID())
        return CGColorSpaceCreateWithName((CFStringRef)propertyList);
    return WK_ORIGINAL(CGColorSpaceCreateWithPropertyList)(propertyList);
}

WK_SYSTEM_FN("IOSurface", kern_return_t, IOSurfaceLock, (IOSurfaceRef, uint32_t, uint32_t *));
WK_SYSTEM_FN("IOSurface", kern_return_t, IOSurfaceUnlock, (IOSurfaceRef, uint32_t, uint32_t *));
WK_SYSTEM_FN("IOSurface", void *, IOSurfaceGetBaseAddress, (IOSurfaceRef));
WK_SYSTEM_FN("IOSurface", size_t, IOSurfaceGetAllocSize, (IOSurfaceRef));
WK_SYSTEM_FN("IOSurface", size_t, IOSurfaceGetBytesPerRow, (IOSurfaceRef));

extern IOSurfaceRef CGIOSurfaceContextGetSurface(CGContextRef);
extern CGColorSpaceRef CGIOSurfaceContextGetColorSpace(CGContextRef);
extern size_t CGIOSurfaceContextGetWidth(CGContextRef);
extern size_t CGIOSurfaceContextGetHeight(CGContextRef);
extern size_t CGIOSurfaceContextGetBitsPerComponent(CGContextRef);
extern size_t CGIOSurfaceContextGetBitsPerPixel(CGContextRef);
extern size_t CGIOSurfaceContextGetBitmapInfo(CGContextRef);

static const void *wk_surfaceGetBytePointer(void *info)
{
    IOSurfaceRef surface = info;
    if (WK_SYSTEM(IOSurfaceLock)(surface, kIOSurfaceLockReadOnly, NULL))
        return NULL;
    return WK_SYSTEM(IOSurfaceGetBaseAddress)(surface);
}

static void wk_surfaceReleaseBytePointer(void *info, const void *pointer)
{
    (void)pointer;
    WK_SYSTEM(IOSurfaceUnlock)(info, kIOSurfaceLockReadOnly, NULL);
}

static size_t wk_surfaceGetBytesAtPosition(void *info, void *buffer, off_t position, size_t count)
{
    IOSurfaceRef surface = info;
    size_t length = WK_SYSTEM(IOSurfaceGetAllocSize)(surface);
    if (position < 0 || (size_t)position >= length)
        return 0;
    if (count > length - (size_t)position)
        count = length - (size_t)position;
    if (WK_SYSTEM(IOSurfaceLock)(surface, kIOSurfaceLockReadOnly, NULL))
        return 0;
    memcpy(buffer, (const uint8_t *)WK_SYSTEM(IOSurfaceGetBaseAddress)(surface) + position, count);
    WK_SYSTEM(IOSurfaceUnlock)(surface, kIOSurfaceLockReadOnly, NULL);
    return count;
}

static void wk_surfaceReleaseProvider(void *info)
{
    CFRelease(info);
}

// A direct provider retains the surface and locks it while CoreGraphics reads its pixels.
WK_POLYFILL_ABSENT("CoreGraphics", CGImageRef, CGIOSurfaceContextCreateImageReference, (CGContextRef context))
{
    if (!context)
        return NULL;
    CGContextFlush(context);
    IOSurfaceRef surface = CGIOSurfaceContextGetSurface(context);
    if (!surface)
        return NULL;
    size_t width = CGIOSurfaceContextGetWidth(context);
    size_t height = CGIOSurfaceContextGetHeight(context);
    size_t stride = WK_SYSTEM(IOSurfaceGetBytesPerRow)(surface);
    if (!height || !stride || height > INT64_MAX / stride)
        return NULL;
    const CGDataProviderDirectCallbacks callbacks = {
        0, wk_surfaceGetBytePointer, wk_surfaceReleaseBytePointer,
        wk_surfaceGetBytesAtPosition, wk_surfaceReleaseProvider
    };
    CGDataProviderRef provider = CGDataProviderCreateDirect((void *)CFRetain(surface), (off_t)(height * stride), &callbacks);
    if (!provider) {
        CFRelease(surface);
        return NULL;
    }
    CGImageRef image = CGImageCreate(width, height, CGIOSurfaceContextGetBitsPerComponent(context),
        CGIOSurfaceContextGetBitsPerPixel(context), stride, CGIOSurfaceContextGetColorSpace(context),
        (CGBitmapInfo)CGIOSurfaceContextGetBitmapInfo(context), provider, NULL, true, kCGRenderingIntentDefault);
    CGDataProviderRelease(provider);
    return image;
}

// CGPathAddUnevenCornersRoundedRect is macOS 10.13+. It appends a closed rounded-rect subpath whose four
// corners may each have their own radii, in the order [0] bottom-left, [1] bottom-right, [2] top-right,
// [3] top-left, where "top" is the rect's minY edge in the caller's y-down space: PathCG.cpp fills the
// array in exactly that order, and upstream's software equivalent (PathImpl::beziersForRoundedRect)
// applies topLeftRadius at (x, y) and bottomLeftRadius at (x, maxY). Built from four elliptical quadrants
// joined by straight edges, following CGPathAddRoundedRect's own seam: start at the midpoint of the right
// edge and close from the last quadrant's end back to the start, so a path built with it strokes (dash
// phase included) and fills identically. The transform is applied by CoreGraphics to every element, as it
// is for CGPathAddRoundedRect.
#define WK_KAPPA 0.5522847498307933

WK_POLYFILL_ABSENT("CoreGraphics", void, CGPathAddUnevenCornersRoundedRect,
                   (CGMutablePathRef path, const CGAffineTransform *transform, CGRect rect, const CGSize corners[4]))
{
    if (!path || CGRectIsNull(rect) || CGRectIsInfinite(rect))
        return;
    CGFloat minX = CGRectGetMinX(rect), maxX = CGRectGetMaxX(rect);
    CGFloat minY = CGRectGetMinY(rect), maxY = CGRectGetMaxY(rect);
    CGFloat w = CGRectGetWidth(rect), h = CGRectGetHeight(rect);

    CGFloat blw = fmax(corners[0].width, 0), blh = fmax(corners[0].height, 0);
    CGFloat brw = fmax(corners[1].width, 0), brh = fmax(corners[1].height, 0);
    CGFloat trw = fmax(corners[2].width, 0), trh = fmax(corners[2].height, 0);
    CGFloat tlw = fmax(corners[3].width, 0), tlh = fmax(corners[3].height, 0);

    // Two radii sharing an edge cannot together exceed it; scaling all eight by the tightest offending
    // ratio keeps every edge running forwards. CoreGraphics' own rule for the uniform-radius API is
    // stricter -- CGPath.cc asserts 2 * corner <= extent per radius -- so a pair like 0.6w and 0.3w is
    // accepted here and rejected there. Being the more permissive of the two never yields a wrong path.
    CGFloat scale = 1;
    if (blw + brw > w)
        scale = fmin(scale, w / (blw + brw));
    if (tlw + trw > w)
        scale = fmin(scale, w / (tlw + trw));
    if (blh + tlh > h)
        scale = fmin(scale, h / (blh + tlh));
    if (brh + trh > h)
        scale = fmin(scale, h / (brh + trh));
    blw *= scale; blh *= scale;
    brw *= scale; brh *= scale;
    trw *= scale; trh *= scale;
    tlw *= scale; tlh *= scale;

    // With every radius zero CGPathAddRoundedRect degenerates to CGPathAddRect, which starts at the
    // rect's origin rather than the right edge; match that seam too.
    if (!blw && !blh && !brw && !brh && !trw && !trh && !tlw && !tlh) {
        CGPathAddRect(path, transform, rect);
        return;
    }

    CGPathMoveToPoint(path, transform, maxX, minY + h / 2);
    CGPathAddLineToPoint(path, transform, maxX, maxY - brh);
    CGPathAddCurveToPoint(path, transform, maxX, maxY - brh + brh * WK_KAPPA,
        maxX - brw + brw * WK_KAPPA, maxY, maxX - brw, maxY);
    CGPathAddLineToPoint(path, transform, minX + blw, maxY);
    CGPathAddCurveToPoint(path, transform, minX + blw - blw * WK_KAPPA, maxY,
        minX, maxY - blh + blh * WK_KAPPA, minX, maxY - blh);
    CGPathAddLineToPoint(path, transform, minX, minY + tlh);
    CGPathAddCurveToPoint(path, transform, minX, minY + tlh - tlh * WK_KAPPA,
        minX + tlw - tlw * WK_KAPPA, minY, minX + tlw, minY);
    CGPathAddLineToPoint(path, transform, maxX - trw, minY);
    CGPathAddCurveToPoint(path, transform, maxX - trw + trw * WK_KAPPA, minY,
        maxX, minY + trh - trh * WK_KAPPA, maxX, minY + trh);
    CGPathCloseSubpath(path);
}

// CGContextDrawConicGradient is macOS 10.12+; 10.9 CoreGraphics has no conic gradient of any kind.
// The gradient is evaluated once per destination pixel, which is what the real API does: the ramp is
// sampled by asking 10.9's own CGContextDrawLinearGradient to paint it into a floating-point 1xN strip of
// the gradient's own colour space (so a space coarser than the destination's loses none of the levels the
// destination keeps, each lands rounded, and an extended-range space's out-of-range components survive), so
// colours, interpolation and alpha match every other gradient path exactly, and each pixel takes the ramp
// entry its angle around the centre falls in. The pixels are an image in that space, which the context
// matches like any other draw. The drawing CTM maps onto the drawable's pixels so the pixel grid is the
// context's own whatever transform the caller had -- a scaled, flipped or rotated context needs no
// special case -- and each sample is mapped back through the caller's transform to the space the centre
// and the angle are stated in. Measured on this host against the geometry of
// fast/canvas/canvas-conic-gradient-angle.html (hard stops on the quadrant boundaries): pixel-identical
// to the same figure drawn as four rectangles, at 1x and at 2x, with the clip at the origin and offset,
// and invariant under a rotated CTM.

// The ramp carries four samples per pixel of arc at the farthest point the clip reaches. One sample per
// pixel makes the colour at a given angle right but leaves a sample boundary up to half a pixel from the
// stop it represents, which a hard stop shows as a stepped edge; four keeps that boundary within an
// eighth of a pixel. Measured against fast/canvas/canvas-conic-gradient-angle's own geometry: one sample
// per pixel is exact at 1x and misplaces 6 pixels at 2x, two per pixel and up are exact at both.
static size_t wk_conicRampSamples(CGContextRef context, CGPoint center)
{
    const double samplesPerRimPixel = 4;
    CGRect clip = CGContextConvertRectToDeviceSpace(context, CGContextGetClipBoundingBox(context));
    CGPoint deviceCenter = CGContextConvertPointToDeviceSpace(context, center);
    CGFloat dx = fmax(fabs(CGRectGetMinX(clip) - deviceCenter.x), fabs(CGRectGetMaxX(clip) - deviceCenter.x));
    CGFloat dy = fmax(fabs(CGRectGetMinY(clip) - deviceCenter.y), fabs(CGRectGetMaxY(clip) - deviceCenter.y));
    double samples = ceil(samplesPerRimPixel * 2 * M_PI * hypot(dx, dy));
    if (!(samples > 4))
        return 4;
    return (size_t)samples;
}

extern CGColorSpaceRef CGGradientGetColorSpace(CGGradientRef);

// The layout a conic gradient's ramp and pixels take in its colour space.
typedef struct {
    CGColorSpaceRef space;
    size_t bitsPerComponent;
    size_t pixelBytes;
    CGBitmapInfo bitmapInfo;
} wk_conic_layout;

static CGAffineTransform wk_drawableCTM(CGContextRef);

static void wk_paintConicGradient(CGContextRef context, const uint8_t *ramp, size_t rampSamples, const wk_conic_layout *layout,
    CGPoint center, CGFloat angle)
{
    const double twoPi = 6.283185307179586;
    CGAffineTransform userFromBase = CGAffineTransformInvert(wk_drawableCTM(context));

    CGContextSaveGState(context);
    CGContextConcatCTM(context, userFromBase);

    CGRect clip = CGRectIntegral(CGContextGetClipBoundingBox(context));
    size_t columns = (size_t)CGRectGetWidth(clip);
    size_t rows = (size_t)CGRectGetHeight(clip);
    size_t pixelBytes = layout->pixelBytes;
    uint8_t *pixels = (columns && rows) ? (uint8_t *)malloc(columns * rows * pixelBytes) : NULL;
    if (!pixels) {
        CGContextRestoreGState(context);
        return;
    }

    double start = fmod((double)angle, twoPi);
    if (start < 0)
        start += twoPi;
    double scale = rampSamples / twoPi;

    for (size_t row = 0; row < rows; ++row) {
        // CGContextDrawImage lays a bitmap's first row along the destination rect's maxY edge.
        CGPoint first = CGPointApplyAffineTransform(
            CGPointMake(CGRectGetMinX(clip) + 0.5, CGRectGetMaxY(clip) - row - 0.5), userFromBase);
        double x = first.x - center.x;
        double y = first.y - center.y;
        uint8_t *out = pixels + row * columns * pixelBytes;
        for (size_t column = 0; column < columns; ++column, x += userFromBase.a, y += userFromBase.b) {
            double turn = atan2(y, x) - start;
            if (turn < 0)
                turn += twoPi;
            if (turn < 0)
                turn += twoPi;
            size_t index = (size_t)(turn * scale);
            if (index >= rampSamples)
                index = rampSamples - 1;
            memcpy(out + column * pixelBytes, ramp + index * pixelBytes, pixelBytes);
        }
    }

    CGContextRef bitmap = CGBitmapContextCreate(pixels, columns, rows, layout->bitsPerComponent, columns * pixelBytes, layout->space,
        layout->bitmapInfo);
    CGImageRef image = bitmap ? CGBitmapContextCreateImage(bitmap) : NULL;
    if (bitmap)
        CGContextRelease(bitmap);
    if (image) {
        CGContextSetInterpolationQuality(context, kCGInterpolationNone);
        CGContextDrawImage(context, clip, image);
        CGImageRelease(image);
    }
    CGContextRestoreGState(context);
    free(pixels);
}

WK_POLYFILL_ABSENT("CoreGraphics", void, CGContextDrawConicGradient,
                   (CGContextRef context, CGGradientRef gradient, CGPoint center, CGFloat angle))
{
    if (!context || !gradient)
        return;
    wk_blend_read_back readBack;
    if (wk_blendReadBackBegin(context, &readBack)) {
        CGContextDrawConicGradient(readBack.target, gradient, center, angle);
        wk_blendReadBackEnd(&readBack);
        return;
    }
    CGRect clip = CGContextGetClipBoundingBox(context);
    if (CGRectIsNull(clip) || CGRectIsInfinite(clip) || CGRectIsEmpty(clip))
        return;

    // WebKit's gradients are RGB; a gradient in another model is sampled in extended sRGB, which holds its colours.
    CGColorSpaceRef gradientSpace = CGGradientGetColorSpace(gradient);
    CGColorSpaceRef space = gradientSpace && CGColorSpaceGetModel(gradientSpace) == kCGColorSpaceModelRGB
        ? CGColorSpaceRetain(gradientSpace) : CGColorSpaceCreateWithName(kCGColorSpaceExtendedSRGB);
    if (!space)
        return;
    wk_conic_layout layout = {
        space,
        32,
        16,
        kCGBitmapFloatComponents | kCGBitmapByteOrder32Host | (CGBitmapInfo)kCGImageAlphaPremultipliedLast,
    };

    size_t samples = wk_conicRampSamples(context, center);
    uint8_t *ramp = (uint8_t *)calloc(samples, layout.pixelBytes);
    if (!ramp)
        abort();
    CGContextRef strip = CGBitmapContextCreate(ramp, samples, 1, layout.bitsPerComponent, samples * layout.pixelBytes, space, layout.bitmapInfo);
    if (!strip)
        abort();
    CGContextDrawLinearGradient(strip, gradient, CGPointMake(0, 0), CGPointMake(samples, 0),
        kCGGradientDrawsBeforeStartLocation | kCGGradientDrawsAfterEndLocation);
    CGContextRelease(strip);
    wk_paintConicGradient(context, ramp, samples, &layout, center, angle);
    free(ramp);
    CGColorSpaceRelease(space);
}

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"

// CGContextDrawPathDirect (10.13+): add the path and draw it (upstream passes a null bounding box).
WK_POLYFILL_ABSENT("CoreGraphics", void, CGContextDrawPathDirect,
    (CGContextRef context, CGPathDrawingMode mode, CGPathRef path, const CGRect *boundingBox))
{
    (void)boundingBox;
    CGContextAddPath(context, path);
    CGContextDrawPath(context, mode);
}

// CGContextStrokeLineSegments: drawing into an IOSurface-backed context under a CTM with a rotation or
// skew component, 10.9's implementation strokes the segments at the wrong place or not at all. This is
// the function's documented equivalent, which rasterizes through the general path route on every
// context type.
WK_POLYFILL_REPLACES("CoreGraphics", void, CGContextStrokeLineSegments,
    (CGContextRef context, const CGPoint *points, size_t count))
{
    CGContextBeginPath(context);
    for (size_t i = 0; i + 1 < count; i += 2) {
        CGContextMoveToPoint(context, points[i].x, points[i].y);
        CGContextAddLineToPoint(context, points[i + 1].x, points[i + 1].y);
    }
    CGContextStrokePath(context);
}

// CGGradientCreateWithColorComponentsAndOptions (10.12+). The only option is
// kCGGradientInterpolatesPremultiplied, and it is not a nicety: CSS requires gradient stops to be
// interpolated with premultiplied alpha, which is what makes `linear-gradient(transparent, #fff)`
// fade cleanly instead of through the transparent black the `transparent` keyword literally means.
// 10.9's CGGradientCreateWithColorComponents interpolates the components as given, so honouring the
// option means reshaping the stop list.
//
// Between two stops, premultiplied interpolation moves the PREMULTIPLIED colour linearly:
//
//     a(t) = lerp(a0, a1, t)                       (alpha is linear either way)
//     c(t) = lerp(c0*a0, c1*a1, t) / a(t)          (unpremultiplied colour, a rational curve)
//
// Unpremultiplied interpolation instead moves c linearly, which for `transparent -> white` walks the
// colour from black to white and shows as a grey smear. Two cases need no work, and they are the
// common ones: if a0 == a1 the two interpolations are identical (a constant factor), and if the
// colours are equal c(t) is constant, which linear interpolation reproduces exactly. Only a segment
// that changes BOTH colour and alpha is resampled: intermediate stops are emitted along it holding
// the exact c(t) above, so 10.9's linear walk between them tracks the true curve. c(t) is a smooth
// monotone Möbius curve, so the residual error falls off as the square of the sample spacing; at the
// spacing below it is far under one 8-bit level. (`transparent -> #fff` is exact even at one sample:
// c(t) collapses to constant white, being (t,t,t)/t.)
static size_t wkGradientPremultipliedSamples(size_t stopCount)
{
    // Keep the rebuilt list bounded for pathological stop counts (CSS permits hundreds of stops);
    // long lists are made of short segments, where fewer samples already track the curve closely.
    if (stopCount <= 64)
        return 32;
    if (stopCount <= 256)
        return 8;
    return 4;
}

WK_POLYFILL_ABSENT("CoreGraphics", CGGradientRef, CGGradientCreateWithColorComponentsAndOptions,
    (CGColorSpaceRef space, const CGFloat *components, const CGFloat *locations, size_t count, CFDictionaryRef options))
{
    bool interpolatesPremultiplied = false;
    if (options) {
        CFTypeRef value = CFDictionaryGetValue(options, kCGGradientInterpolatesPremultiplied);
        interpolatesPremultiplied = value && CFGetTypeID(value) == CFBooleanGetTypeID() && CFBooleanGetValue((CFBooleanRef)value);
    }

    // Number of colour components per stop, plus the trailing alpha, exactly as
    // CGGradientCreateWithColorComponents reads them.
    size_t colorComponents = space ? CGColorSpaceGetNumberOfComponents(space) : 0;
    size_t stride = colorComponents + 1;

    if (!interpolatesPremultiplied || !components || count < 2 || !colorComponents)
        return CGGradientCreateWithColorComponents(space, components, locations, count);

    // A NULL locations array means evenly spaced stops (CGGradient accepts that, and any caller may
    // rely on it), so synthesize the spacing rather than dropping the premultiplied contract.
    CGFloat *evenLocations = NULL;
    if (!locations) {
        evenLocations = (CGFloat *)malloc(count * sizeof(CGFloat));
        if (!evenLocations)
            abort();
        for (size_t stop = 0; stop < count; stop++)
            evenLocations[stop] = (CGFloat)stop / (CGFloat)(count - 1);
        locations = evenLocations;
    }

    size_t samples = wkGradientPremultipliedSamples(count);
    // Worst case per segment: its start stop, (samples - 1) intermediates, and a second copy of its
    // end stop; plus the trailing stop appended after the loop.
    size_t maxStops = (count - 1) * (samples + 1) + 1;
    CGFloat *newComponents = (CGFloat *)malloc(maxStops * stride * sizeof(CGFloat));
    CGFloat *newLocations = (CGFloat *)malloc(maxStops * sizeof(CGFloat));
    if (!newComponents || !newLocations)
        abort();

    // Emitted per SEGMENT: each segment contributes its start stop (carrying the colour that segment
    // needs) and any intermediates, and the final stop is appended at the end. A stop with alpha 0
    // can end up emitted twice at the same location, once per neighbouring segment, when the two want
    // different colours for it — a zero-width step between two fully transparent colours, i.e.
    // invisible, and the only way to give each side its own exact curve.
    size_t newCount = 0;
    for (size_t segment = 0; segment + 1 < count; segment++) {
        const CGFloat *from = &components[segment * stride];
        const CGFloat *to = &components[(segment + 1) * stride];
        CGFloat alphaFrom = from[colorComponents];
        CGFloat alphaTo = to[colorComponents];

        bool colorChanges = false;
        for (size_t component = 0; component < colorComponents; component++) {
            if (from[component] != to[component]) {
                colorChanges = true;
                break;
            }
        }
        // Nothing to do when the two interpolations agree: equal alpha (a constant factor), an
        // unchanging colour (c(t) constant), or a hard stop where no interpolation happens.
        bool needsResampling = colorChanges && alphaFrom != alphaTo && locations[segment + 1] > locations[segment];

        // A transparent endpoint has no recoverable colour of its own: as t leaves it, c(t) is
        // exactly the opposite endpoint's colour. Writing that colour in makes the whole segment
        // constant-coloured, so it needs no intermediates at all -- the `transparent -> #fff` case.
        const CGFloat *startColor = (needsResampling && alphaFrom == 0) ? to : from;
        const CGFloat *endColor = (needsResampling && alphaTo == 0) ? from : to;
        bool constantColor = needsResampling && (alphaFrom == 0 || alphaTo == 0);

        CGFloat *out = &newComponents[newCount * stride];
        memcpy(out, startColor, colorComponents * sizeof(CGFloat));
        out[colorComponents] = alphaFrom;
        newLocations[newCount] = locations[segment];
        newCount++;

        if (needsResampling && !constantColor) {
            for (size_t sample = 1; sample < samples; sample++) {
                CGFloat t = (CGFloat)sample / (CGFloat)samples;
                CGFloat alpha = alphaFrom + t * (alphaTo - alphaFrom);
                out = &newComponents[newCount * stride];
                for (size_t component = 0; component < colorComponents; component++) {
                    CGFloat premultiplied = from[component] * alphaFrom + t * (to[component] * alphaTo - from[component] * alphaFrom);
                    out[component] = premultiplied / alpha;
                }
                out[colorComponents] = alpha;
                newLocations[newCount] = locations[segment] + t * (locations[segment + 1] - locations[segment]);
                newCount++;
            }
        }

        // Give this segment its own end stop when the next segment would disagree about the colour of
        // the shared stop (only possible around a transparent stop, per above).
        if (endColor != to) {
            out = &newComponents[newCount * stride];
            memcpy(out, endColor, colorComponents * sizeof(CGFloat));
            out[colorComponents] = alphaTo;
            newLocations[newCount] = locations[segment + 1];
            newCount++;
        }
    }
    // The last stop, which no segment emitted as a start stop.
    {
        const CGFloat *last = &components[(count - 1) * stride];
        const CGFloat *previous = &components[(count - 2) * stride];
        CGFloat *out = &newComponents[newCount * stride];
        memcpy(out, last[colorComponents] == 0 ? previous : last, colorComponents * sizeof(CGFloat));
        out[colorComponents] = last[colorComponents];
        newLocations[newCount] = locations[count - 1];
        newCount++;
    }

    CGGradientRef gradient = CGGradientCreateWithColorComponents(space, newComponents, newLocations, newCount);
    free(newComponents);
    free(newLocations);
    free(evenLocations);
    return gradient;
}

#pragma clang diagnostic pop

// CGContextGetColorSpace (10.11+). IOSurface contexts expose their space through their own accessor;
// CGContextCopyDeviceColorSpace supplies the native bitmap and device-context spaces.
//
// A context built on a CGContextDelegate has no colour space of its own: its colour space is the
// delegate's deGetColorSpace callback's answer, which CGContextDelegateSetCallback below keeps on the
// delegate. The callback is called as CoreGraphics calls a delegate callback, with the delegate, the
// context's rendering state and its top gstate. The key is a selector, so every image's copy of this
// archive reads and writes the same association.
//
// A Core Animation layer that draws asynchronously hands its delegate such a context, built on
// QuartzCore's delegate, whose info is the CA::CG::ContextDelegate that renders the drawing. The colour
// space it renders into, and matches every image to, is the one CA::CG::ContextDelegate::set_colorspace
// keeps at offset 0x20 of that object in 10.9's QuartzCore.
extern CGColorSpaceRef CGContextCopyDeviceColorSpace(CGContextRef);
extern CGColorSpaceRef CGIOSurfaceContextGetColorSpace(CGContextRef);

// CGIOSurfaceContextFlushQueue (10.10+) completes an IOSurface context's queued drawing, which is what
// CGContextFlush does to one on this OS.
WK_POLYFILL_ABSENT("CoreGraphics", void, CGIOSurfaceContextFlushQueue, (CGContextRef context))
{
    if (context)
        CGContextFlush(context);
}
WK_SYSTEM_FN("CoreGraphics", int, CGContextGetType, (CGContextRef));

// The scale from the context's device space onto its drawable's pixels: a window context's backing scale, which 10.9 keeps
// out of the CTM and the base CTM, in the user to device transform; the identity for every other context.
static CGAffineTransform wk_drawableScale(CGContextRef context)
{
    if (WK_SYSTEM(CGContextGetType)(context) != WK_CG_CONTEXT_TYPE_WINDOW)
        return CGAffineTransformIdentity;
    CGAffineTransform ctm = CGContextGetCTM(context), device = CGContextGetUserSpaceToDeviceSpaceTransform(context);
    CGFloat determinant = ctm.a * ctm.d - ctm.b * ctm.c;
    CGFloat scale = determinant ? sqrt(fabs((device.a * device.d - device.b * device.c) / determinant)) : 1;
    return CGAffineTransformMakeScale(scale, scale);
}

// The context's CTM onto its drawable's pixels.
static CGAffineTransform wk_drawableCTM(CGContextRef context)
{
    return CGAffineTransformConcat(CGContextGetCTM(context), wk_drawableScale(context));
}

extern void *CGContextGetDelegate(CGContextRef);
extern void *CGContextDelegateGetInfo(void *);
extern void *CGContextGetRenderingState(CGContextRef);
extern bool CGContextGetAllowsAntialiasing(CGContextRef);
extern bool CGContextGetAllowsFontAntialiasing(CGContextRef);
extern void CGContextSetAllowsFontAntialiasing(CGContextRef, bool);
extern bool CGContextGetAllowsFontSmoothing(CGContextRef);
extern bool CGContextGetAllowsFontSubpixelPositioning(CGContextRef);
extern bool CGContextGetAllowsFontSubpixelQuantization(CGContextRef);
extern CGTextDrawingMode CGContextGetTextDrawingMode(CGContextRef);
extern void *CGContextCopyTopGState(CGContextRef);
extern void CGGStateRelease(void *);

typedef CGColorSpaceRef (*wk_delegate_color_space_callback)(void *delegate, void *renderingState, void *gstate);

static CGColorSpaceRef wk_copyContextColorSpace(CGContextRef context)
{
    if (context && WK_SYSTEM(CGContextGetType)(context) == WK_CG_CONTEXT_TYPE_IOSURFACE) {
        CGColorSpaceRef space = CGIOSurfaceContextGetColorSpace(context);
        return space ? CGColorSpaceRetain(space) : NULL;
    }
    return CGContextCopyDeviceColorSpace(context);
}

static const void *wk_delegateColorSpaceCallbackKey(void)
{
    static const void *key;
    if (!key)
        key = (const void *)sel_registerName("wk_delegateColorSpaceCallback");
    return key;
}

WK_POLYFILL_ABSENT("CoreGraphics", CGColorSpaceRef, CGContextGetColorSpace, (CGContextRef context))
{
    CGColorSpaceRef colorSpace = wk_copyContextColorSpace(context);
    if (colorSpace)
        return (CGColorSpaceRef)CFAutorelease(colorSpace);

    void *delegate = context ? CGContextGetDelegate(context) : NULL;
    if (!delegate)
        return NULL;
    if (wk_drawsThroughCoreAnimationIOSurface(context))
        return *(CGColorSpaceRef *)((char *)CGContextDelegateGetInfo(delegate) + 0x20);
    wk_delegate_color_space_callback callback = (wk_delegate_color_space_callback)(void *)objc_getAssociatedObject((id)delegate, wk_delegateColorSpaceCallbackKey());
    if (!callback)
        return NULL;
    void *gstate = CGContextCopyTopGState(context);
    colorSpace = callback(delegate, CGContextGetRenderingState(context), gstate);
    if (gstate)
        CGGStateRelease(gstate);
    return colorSpace;
}

extern CGImageRef CGImageGetMask(CGImageRef);
extern const void *CGImageGetMaskingColors(CGImageRef);

// A conversion through intermediate bitmaps works in bands of rows of at most this many pixels, which
// bounds the intermediates whatever the size of the whole.
static const size_t wk_conversionBandPixels = (size_t)1 << 20;

static size_t wk_conversionBandRows(size_t width)
{
    size_t rows = width ? wk_conversionBandPixels / width : 1;
    return rows ? rows : 1;
}

// Rows of 16-bit premultiplied RGBA (host order) rounded into rows of 8-bit premultiplied BGRA
// (kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little). CoreGraphics' own 16-to-8-bit draw drops
// the low byte.
static void wk_roundRowsTo8Bit(const uint8_t *from, size_t fromRowBytes, uint8_t *to, size_t toRowBytes, size_t width, size_t rows)
{
    static const size_t order[4] = { 2, 1, 0, 3 };
    for (size_t y = 0; y < rows; y++) {
        const uint16_t *source = (const uint16_t *)(const void *)(from + y * fromRowBytes);
        uint8_t *out = to + y * toRowBytes;
        for (size_t x = 0; x < width; x++) {
            for (size_t component = 0; component < 4; component++)
                out[x * 4 + component] = (uint8_t)(((uint32_t)source[x * 4 + order[component]] * 255 + 32767) / 65535);
        }
    }
}

// An image over `context`'s pixels that does not copy them; it is used and released while the context lives.
static CGImageRef wk_createImageOverBitmap(CGContextRef context)
{
    CGDataProviderRef provider = CGDataProviderCreateWithData(NULL, CGBitmapContextGetData(context),
        CGBitmapContextGetBytesPerRow(context) * CGBitmapContextGetHeight(context), NULL);
    if (!provider)
        return NULL;
    CGImageRef image = CGImageCreate(CGBitmapContextGetWidth(context), CGBitmapContextGetHeight(context),
        CGBitmapContextGetBitsPerComponent(context), CGBitmapContextGetBitsPerPixel(context), CGBitmapContextGetBytesPerRow(context),
        CGBitmapContextGetColorSpace(context), CGBitmapContextGetBitmapInfo(context), provider, NULL, false, kCGRenderingIntentDefault);
    CGDataProviderRelease(provider);
    return image;
}

static CGContextRef wk_createBitmapWithImage(CGImageRef image, CGColorSpaceRef colorSpace, size_t bitsPerComponent, CGBitmapInfo bitmapInfo)
{
    size_t width = CGImageGetWidth(image), height = CGImageGetHeight(image);
    CGContextRef bitmap = CGBitmapContextCreate(NULL, width, height, bitsPerComponent, 0, colorSpace, bitmapInfo);
    if (!bitmap)
        return NULL;
    CGContextSetBlendMode(bitmap, kCGBlendModeCopy);
    CGContextSetInterpolationQuality(bitmap, kCGInterpolationNone);
    CGContextSetRenderingIntent(bitmap, CGImageGetRenderingIntent(image));
    CGContextDrawImage(bitmap, CGRectMake(0, 0, width, height), image);
    return bitmap;
}

// A match between two RGB colour spaces evaluated from ColorSync's parametric description of it
// (kColorSyncTransformParametricConversionData): per-channel parametric curves and 3x4 matrices, in the
// order they apply, on colour unpremultiplied in floating point. Each curve is tabulated at
// wk_curveIntervals + 1 points over [0, 1] and interpolated, and its first interval, where a gamma curve is
// steepest, at wk_curveIntervals + 1 points of its own. A pair ColorSync describes with anything else -- a
// table, a black point compensation -- has no parametric match, and is matched by CoreGraphics' bitmap
// route.
#define WK_COLORSYNC "/System/Library/Frameworks/ApplicationServices.framework/Frameworks/ColorSync.framework/ColorSync"
WK_SYSTEM_FN(WK_COLORSYNC, CFTypeRef, ColorSyncProfileCreate, (CFDataRef, CFErrorRef *));
WK_SYSTEM_FN(WK_COLORSYNC, CFTypeRef, ColorSyncTransformCreate, (CFArrayRef, CFDictionaryRef));
WK_SYSTEM_FN(WK_COLORSYNC, CFTypeRef, ColorSyncTransformCopyProperty, (CFTypeRef, CFTypeRef, CFDictionaryRef));
WK_SYSTEM_CONST(WK_COLORSYNC, CFStringRef, kColorSyncProfile);
WK_SYSTEM_CONST(WK_COLORSYNC, CFStringRef, kColorSyncRenderingIntent);
WK_SYSTEM_CONST(WK_COLORSYNC, CFStringRef, kColorSyncRenderingIntentPerceptual);
WK_SYSTEM_CONST(WK_COLORSYNC, CFStringRef, kColorSyncRenderingIntentRelative);
WK_SYSTEM_CONST(WK_COLORSYNC, CFStringRef, kColorSyncRenderingIntentSaturation);
WK_SYSTEM_CONST(WK_COLORSYNC, CFStringRef, kColorSyncRenderingIntentAbsolute);
WK_SYSTEM_CONST(WK_COLORSYNC, CFStringRef, kColorSyncTransformTag);
WK_SYSTEM_CONST(WK_COLORSYNC, CFStringRef, kColorSyncTransformDeviceToPCS);
WK_SYSTEM_CONST(WK_COLORSYNC, CFStringRef, kColorSyncTransformPCSToDevice);
WK_SYSTEM_CONST(WK_COLORSYNC, CFStringRef, kColorSyncTransformParametricConversionData);
WK_SYSTEM_CONST(WK_COLORSYNC, CFStringRef, kColorSyncConversionMatrix);
WK_SYSTEM_CONST(WK_COLORSYNC, CFStringRef, kColorSyncConversionParamCurve0);
WK_SYSTEM_CONST(WK_COLORSYNC, CFStringRef, kColorSyncConversionParamCurve1);
WK_SYSTEM_CONST(WK_COLORSYNC, CFStringRef, kColorSyncConversionParamCurve2);
WK_SYSTEM_CONST(WK_COLORSYNC, CFStringRef, kColorSyncConversionParamCurve3);
WK_SYSTEM_CONST(WK_COLORSYNC, CFStringRef, kColorSyncConversionParamCurve4);
WK_SYSTEM_CONST(WK_COLORSYNC, CFStringRef, kColorSyncConversionChannelID);

enum { wk_curveIntervals = 1024, wk_matchMaxSteps = 8, wk_matchCacheSize = 16 };

typedef struct {
    int type;          // the ICC parametric curve type, 0 to 4
    double g, a, b, c, d, e, f;
} wk_param_curve;

typedef struct {
    bool isMatrix;
    float matrix[3][4];
    wk_param_curve curves[3];
    bool hasCurve[3];
    float *tables[3];
} wk_match_step;

typedef struct {
    CGColorSpaceRef from, to;
    CGColorRenderingIntent intent;
    unsigned references; // the cache's and each caller's, under wk_matchCacheLock
    int stepCount;     // 0: no parametric match
    wk_match_step steps[wk_matchMaxSteps];
} wk_rgb_match;

static double wk_evaluateParamCurve(const wk_param_curve *curve, double x)
{
    switch (curve->type) {
    case 0:
        return pow(x, curve->g);
    case 1:
        return x >= -curve->b / curve->a ? pow(curve->a * x + curve->b, curve->g) : 0;
    case 2:
        return x >= -curve->b / curve->a ? pow(curve->a * x + curve->b, curve->g) + curve->c : curve->c;
    case 3:
        return x >= curve->d ? pow(curve->a * x + curve->b, curve->g) : curve->c * x;
    default:
        return x >= curve->d ? pow(curve->a * x + curve->b, curve->g) + curve->e : curve->c * x + curve->f;
    }
}

static bool wk_readNumbers(CFArrayRef array, double *out, CFIndex count)
{
    if (!array || CFGetTypeID(array) != CFArrayGetTypeID() || CFArrayGetCount(array) < count)
        return false;
    for (CFIndex i = 0; i < count; i++) {
        CFTypeRef value = CFArrayGetValueAtIndex(array, i);
        if (CFGetTypeID(value) == CFNumberGetTypeID())
            CFNumberGetValue((CFNumberRef)value, kCFNumberDoubleType, &out[i]);
        else if (CFGetTypeID(value) == CFStringGetTypeID())
            out[i] = CFStringGetDoubleValue((CFStringRef)value);
        else
            return false;
    }
    return true;
}

// Reads one component of the description into `match`, opening a new curve step when the last step is a
// matrix or already has a curve for this channel.
static bool wk_readMatchComponent(CFDictionaryRef component, wk_rgb_match *match)
{
    if (CFGetTypeID(component) != CFDictionaryGetTypeID())
        return false;
    CFArrayRef matrix = (CFArrayRef)CFDictionaryGetValue(component, WK_SYSTEM(kColorSyncConversionMatrix));
    if (matrix) {
        if (CFDictionaryGetCount(component) != 1 || CFGetTypeID(matrix) != CFArrayGetTypeID() || CFArrayGetCount(matrix) != 3
            || match->stepCount == wk_matchMaxSteps)
            return false;
        wk_match_step *step = &match->steps[match->stepCount++];
        step->isMatrix = true;
        for (CFIndex row = 0; row < 3; row++) {
            double values[4];
            if (!wk_readNumbers((CFArrayRef)CFArrayGetValueAtIndex(matrix, row), values, 4))
                return false;
            for (int column = 0; column < 4; column++)
                step->matrix[row][column] = (float)values[column];
        }
        return true;
    }

    CFStringRef keys[] = {
        WK_SYSTEM(kColorSyncConversionParamCurve0), WK_SYSTEM(kColorSyncConversionParamCurve1), WK_SYSTEM(kColorSyncConversionParamCurve2),
        WK_SYSTEM(kColorSyncConversionParamCurve3), WK_SYSTEM(kColorSyncConversionParamCurve4),
    };
    CFNumberRef channelNumber = (CFNumberRef)CFDictionaryGetValue(component, WK_SYSTEM(kColorSyncConversionChannelID));
    int channel = -1;
    if (!channelNumber || CFGetTypeID(channelNumber) != CFNumberGetTypeID() || !CFNumberGetValue(channelNumber, kCFNumberIntType, &channel)
        || channel < 0 || channel > 2 || CFDictionaryGetCount(component) != 2)
        return false;
    for (int type = 0; type < 5; type++) {
        CFArrayRef parameters = (CFArrayRef)CFDictionaryGetValue(component, keys[type]);
        if (!parameters)
            continue;
        double values[7];
        if (!wk_readNumbers(parameters, values, 7))
            return false;
        wk_match_step *step = match->stepCount ? &match->steps[match->stepCount - 1] : NULL;
        if (!step || step->isMatrix || step->hasCurve[channel]) {
            if (match->stepCount == wk_matchMaxSteps)
                return false;
            step = &match->steps[match->stepCount++];
        }
        wk_param_curve curve = { type, values[0], values[1], values[2], values[3], values[4], values[5], values[6] };
        if ((type == 1 || type == 2) && curve.a == 0)
            return false;
        step->curves[channel] = curve;
        step->hasCurve[channel] = true;
        return true;
    }
    return false;
}

static CFTypeRef wk_copyColorSyncProfile(CGColorSpaceRef space)
{
    CFDataRef data = CGColorSpaceCopyICCProfile(space);
    if (!data)
        return NULL;
    CFDataRef repaired = wk_iccProfileForColorSync(data);
    CFRelease(data);
    CFTypeRef profile = repaired ? WK_SYSTEM(ColorSyncProfileCreate)(repaired, NULL) : NULL;
    if (repaired)
        CFRelease(repaired);
    return profile;
}

static CFStringRef wk_colorSyncIntent(CGColorRenderingIntent intent)
{
    switch (intent) {
    case kCGRenderingIntentAbsoluteColorimetric:
        return WK_SYSTEM(kColorSyncRenderingIntentAbsolute);
    case kCGRenderingIntentRelativeColorimetric:
        return WK_SYSTEM(kColorSyncRenderingIntentRelative);
    case kCGRenderingIntentSaturation:
        return WK_SYSTEM(kColorSyncRenderingIntentSaturation);
    default:
        return WK_SYSTEM(kColorSyncRenderingIntentPerceptual);
    }
}

static void wk_buildRGBMatch(wk_rgb_match *match)
{
    CFTypeRef fromProfile = wk_copyColorSyncProfile(match->from), toProfile = wk_copyColorSyncProfile(match->to);
    CFArrayRef description = NULL;
    if (fromProfile && toProfile) {
        const void *keys[] = { WK_SYSTEM(kColorSyncProfile), WK_SYSTEM(kColorSyncRenderingIntent), WK_SYSTEM(kColorSyncTransformTag) };
        const void *fromValues[] = { fromProfile, wk_colorSyncIntent(match->intent), WK_SYSTEM(kColorSyncTransformDeviceToPCS) };
        const void *toValues[] = { toProfile, wk_colorSyncIntent(match->intent), WK_SYSTEM(kColorSyncTransformPCSToDevice) };
        CFDictionaryRef from = CFDictionaryCreate(kCFAllocatorDefault, keys, fromValues, 3, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
        CFDictionaryRef to = CFDictionaryCreate(kCFAllocatorDefault, keys, toValues, 3, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
        const void *sequence[] = { from, to };
        CFArrayRef profiles = from && to ? CFArrayCreate(kCFAllocatorDefault, sequence, 2, &kCFTypeArrayCallBacks) : NULL;
        CFTypeRef transform = profiles ? WK_SYSTEM(ColorSyncTransformCreate)(profiles, NULL) : NULL;
        if (transform) {
            description = (CFArrayRef)WK_SYSTEM(ColorSyncTransformCopyProperty)(transform, WK_SYSTEM(kColorSyncTransformParametricConversionData), NULL);
            CFRelease(transform);
        }
        if (profiles)
            CFRelease(profiles);
        if (from)
            CFRelease(from);
        if (to)
            CFRelease(to);
    }
    if (fromProfile)
        CFRelease(fromProfile);
    if (toProfile)
        CFRelease(toProfile);

    bool usable = description && CFGetTypeID(description) == CFArrayGetTypeID() && CFArrayGetCount(description) > 0;
    for (CFIndex i = 0; usable && i < CFArrayGetCount(description); i++)
        usable = wk_readMatchComponent((CFDictionaryRef)CFArrayGetValueAtIndex(description, i), match);
    if (description)
        CFRelease(description);
    for (int s = 0; usable && s < match->stepCount; s++) {
        wk_match_step *step = &match->steps[s];
        for (int channel = 0; !step->isMatrix && usable && channel < 3; channel++) {
            // The coarse table, then the fine one over its first interval; a channel the step has no curve for
            // takes the identity, which interpolates exactly.
            float *table = (float *)malloc(2 * (wk_curveIntervals + 1) * sizeof(float));
            step->tables[channel] = table;
            usable = table != NULL;
            const wk_param_curve identity = { 0, 1, 0, 0, 0, 0, 0, 0 };
            const wk_param_curve *curve = step->hasCurve[channel] ? &step->curves[channel] : &identity;
            for (int i = 0; usable && i <= wk_curveIntervals; i++) {
                table[i] = (float)wk_evaluateParamCurve(curve, (double)i / wk_curveIntervals);
                table[wk_curveIntervals + 1 + i] = (float)wk_evaluateParamCurve(curve, (double)i / wk_curveIntervals / wk_curveIntervals);
            }
        }
    }
    if (!usable) {
        for (int s = 0; s < match->stepCount; s++) {
            for (int channel = 0; channel < 3; channel++)
                free(match->steps[s].tables[channel]);
        }
        memset(match->steps, 0, sizeof(match->steps));
        match->stepCount = 0;
    }
}

static pthread_mutex_t wk_matchCacheLock = PTHREAD_MUTEX_INITIALIZER;

static void wk_freeRGBMatch(wk_rgb_match *match)
{
    for (int s = 0; s < wk_matchMaxSteps; s++) {
        for (int channel = 0; channel < 3; channel++)
            free(match->steps[s].tables[channel]);
    }
    CGColorSpaceRelease(match->from);
    CGColorSpaceRelease(match->to);
    free(match);
}

// Releases a match wk_rgbMatch answered.
static void wk_releaseRGBMatch(const wk_rgb_match *match)
{
    if (!match)
        return;
    pthread_mutex_lock(&wk_matchCacheLock);
    bool last = !--((wk_rgb_match *)match)->references;
    pthread_mutex_unlock(&wk_matchCacheLock);
    if (last)
        wk_freeRGBMatch((wk_rgb_match *)match);
}

// The parametric match from `from` to `to` under `intent`, or NULL when ColorSync describes it otherwise;
// the caller releases it. The most recent wk_matchCacheSize pairs are kept.
static const wk_rgb_match *wk_rgbMatch(CGColorSpaceRef from, CGColorSpaceRef to, CGColorRenderingIntent intent)
{
    static wk_rgb_match *cache[wk_matchCacheSize];
    static unsigned next;
    pthread_mutex_lock(&wk_matchCacheLock);
    wk_rgb_match *found = NULL, *evicted = NULL;
    for (unsigned i = 0; !found && i < wk_matchCacheSize; i++) {
        wk_rgb_match *entry = cache[i];
        if (entry && entry->intent == intent && WK_ORIGINAL(CGColorSpaceEqualToColorSpace)(entry->from, from)
            && WK_ORIGINAL(CGColorSpaceEqualToColorSpace)(entry->to, to))
            found = entry;
    }
    if (!found) {
        found = (wk_rgb_match *)calloc(1, sizeof(wk_rgb_match));
        if (found) {
            found->from = CGColorSpaceRetain(from);
            found->to = CGColorSpaceRetain(to);
            found->intent = intent;
            found->references = 1;
            wk_buildRGBMatch(found);
            unsigned slot = next++ % wk_matchCacheSize;
            evicted = cache[slot] && !--cache[slot]->references ? cache[slot] : NULL;
            cache[slot] = found;
        }
    }
    if (found && !found->stepCount)
        found = NULL;
    if (found)
        found->references++;
    pthread_mutex_unlock(&wk_matchCacheLock);
    if (evicted)
        wk_freeRGBMatch(evicted);
    return found;
}

typedef float wk_float4 __attribute__((ext_vector_type(4)));
typedef int wk_int4 __attribute__((ext_vector_type(4)));

static inline __attribute__((always_inline)) wk_float4 wk_clampUnit(wk_float4 value)
{
    return __builtin_elementwise_min(__builtin_elementwise_max(value, (wk_float4)0), (wk_float4)1);
}

// The three channels of `rgb` through their tables of a curve step.
static inline __attribute__((always_inline)) wk_float4 wk_evaluateTables(float *const tables[3], wk_float4 rgb)
{
    wk_float4 position = wk_clampUnit(rgb) * (float)wk_curveIntervals;
    wk_int4 fine = position < 1;
    position *= 1 + __builtin_convertvector(-fine, wk_float4) * (float)(wk_curveIntervals - 1);
    wk_int4 index = __builtin_elementwise_min(__builtin_convertvector(position, wk_int4), (wk_int4)(wk_curveIntervals - 1));
    wk_float4 fraction = position - __builtin_convertvector(index, wk_float4);
    index += fine & (wk_curveIntervals + 1);
    wk_float4 low = { tables[0][index.x], tables[1][index.y], tables[2][index.z], 0 };
    wk_float4 high = { tables[0][index.x + 1], tables[1][index.y + 1], tables[2][index.z + 1], 0 };
    return low + fraction * (high - low);
}

static inline __attribute__((always_inline)) wk_float4 wk_applyRGBMatch(const wk_rgb_match *match, wk_float4 rgb)
{
    for (int s = 0; s < match->stepCount; s++) {
        const wk_match_step *step = &match->steps[s];
        if (step->isMatrix) {
            const float (*m)[4] = step->matrix;
            rgb = (wk_float4) { m[0][0], m[1][0], m[2][0], 0 } * rgb.x + (wk_float4) { m[0][1], m[1][1], m[2][1], 0 } * rgb.y
                + (wk_float4) { m[0][2], m[1][2], m[2][2], 0 } * rgb.z + (wk_float4) { m[0][3], m[1][3], m[2][3], 0 };
        } else
            rgb = wk_evaluateTables(step->tables, rgb);
    }
    return rgb;
}

// One premultiplied pixel matched and written as 8-bit premultiplied BGRA: `straight` takes its colour
// components to unpremultiplied ones, and `scale` takes matched unpremultiplied ones to 8-bit premultiplied
// levels, which stay within the pixel's 8-bit alpha `alpha8`.
static inline __attribute__((always_inline)) void wk_matchPremultipliedPixel(const wk_rgb_match *match, float red, float green, float blue, float straight, float scale,
    int alpha8, uint8_t *out)
{
    if (!alpha8) {
        out[0] = out[1] = out[2] = out[3] = 0;
        return;
    }
    wk_float4 rgb = wk_applyRGBMatch(match, (wk_float4) { red, green, blue, 0 } * straight);
    wk_int4 levels = __builtin_elementwise_min(__builtin_convertvector(wk_clampUnit(rgb) * scale + 0.5f, wk_int4), (wk_int4)alpha8);
    out[0] = (uint8_t)levels.z;
    out[1] = (uint8_t)levels.y;
    out[2] = (uint8_t)levels.x;
    out[3] = (uint8_t)alpha8;
}

// Rows of 16-bit premultiplied RGBA (host order) matched into rows of 8-bit premultiplied BGRA.
static void wk_matchWideRows(const wk_rgb_match *shared, const uint8_t *from, size_t fromRowBytes, uint8_t *to, size_t toRowBytes, size_t width, size_t rows)
{
    // A copy the pixel stores cannot alias, so its steps stay in registers across the rows.
    const wk_rgb_match local = *shared, *match = &local;
    for (size_t y = 0; y < rows; y++) {
        const uint16_t *source = (const uint16_t *)(const void *)(from + y * fromRowBytes);
        uint8_t *out = to + y * toRowBytes;
        for (size_t x = 0; x < width; x++, source += 4, out += 4) {
            unsigned alpha = source[3];
            float straight = alpha ? 1.0f / (float)alpha : 0;
            wk_matchPremultipliedPixel(match, source[0], source[1], source[2], straight, (float)alpha * (255.0f / 65535.0f),
                (int)((alpha * 255 + 32767) / 65535), out);
        }
    }
}

// Rows of 8-bit premultiplied pixels whose red, green, blue and alpha lie at byte offsets `offsets`,
// matched into rows of 8-bit premultiplied BGRA.
static float wk_alphaReciprocals[256];
static void wk_build_alphaReciprocals(void)
{
    for (int alpha = 1; alpha < 256; alpha++)
        wk_alphaReciprocals[alpha] = 1.0f / (float)alpha;
}

static void wk_matchNarrowRows(const wk_rgb_match *shared, const uint8_t *from, size_t fromRowBytes, const int offsets[4], uint8_t *to, size_t toRowBytes, size_t width, size_t rows)
{
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    pthread_once(&once, wk_build_alphaReciprocals);
    float reciprocals[256];
    memcpy(reciprocals, wk_alphaReciprocals, sizeof(reciprocals));
    const wk_rgb_match local = *shared, *match = &local;
    int red = offsets[0], green = offsets[1], blue = offsets[2], alphaOffset = offsets[3];
    for (size_t y = 0; y < rows; y++) {
        const uint8_t *source = from + y * fromRowBytes;
        uint8_t *out = to + y * toRowBytes;
        for (size_t x = 0; x < width; x++, source += 4, out += 4) {
            int alpha = source[alphaOffset];
            wk_matchPremultipliedPixel(match, source[red], source[green], source[blue], reciprocals[alpha], (float)alpha, alpha, out);
        }
    }
}

// CGContextDrawLinearGradient and CGContextDrawRadialGradient — DELIBERATE REPLACEMENTS of present 10.9
// functions, for 8-bit bitmap contexts whose colour space is not the gradient's, and for radial gradients and
// linear gradients not extended both ways drawn into IOSurface contexts.
//
// 10.9's bitmap rasterizer matches the gradient's colours to the context and then dithers the matched
// values, so a stretch between two equal stops is dithered too: sRGB 0,128,0 matched into the 8-bit
// linear-sRGB buffer of an SVG filter is 55.03, which 4% of the stretch stores as 56 (sRGB 129), while 1.5%
// of its zero red stores as 1 (sRGB 13). Modern CoreGraphics leaves that stretch one colour and still
// dithers the ramps. So such a gradient is drawn undithered into a 16-bit bitmap of its own colour space,
// and natively into an 8-bit bitmap of the context's, which 10.9 dithers in the context's own quantization.
// The 16-bit bitmap is matched into the context's space at 8 bits through the pair's parametric match, or
// when ColorSync gives none, into a 16-bit bitmap of that space and rounded to 8 bits. A pixel where the
// undithered gradient varies -- differs from a neighbour -- takes the native draw's dithered colour; one
// where it is flat keeps the matched colour. An extended-range gradient space is drawn into a
// floating-point bitmap and not dithered, since an 8-bit bitmap cannot hold its out-of-range components.
//
// 10.9 draws into an IOSurface context, and into the context Core Animation hands an asynchronously
// drawing layer, through QuartzCore's renderer. On a GPU, measured on a GeForce GTX TITAN Black, a concentric
// radial gradient paints nothing past gradient position 488.28 whatever the CTM or surface size, so a 400x704 mask
// of radial-gradient(1px at -10px -10px, transparent 0, white 1px) stays largely transparent, and it and a linear
// gradient that is not extended both ways composite as copy under most separable blend modes and plus-darker.
// Those gradients are rasterized by a bitmap of the context's RGB colour space, through the matching above where
// it applies, or of the gradient's RGB space or device RGB under a context of another model, which the image draw
// then matches. Radial gradients take this route whatever their circles.
//
// The bitmaps cover the clip's device bounds, a band of rows at a time, and are drawn into the context
// as images under its own clip, alpha, blend mode and style. Under a style, which only an IOSurface draw takes
// here, the bounds are outset by the style's reach and the bands make up one image, so the style applies once
// to the whole draw, as QuartzCore composites a styled gradient over the whole clip. Without one, a bitmap is
// transparent where the gradient does not paint, so under a blend mode that changes the destination beneath a
// transparent source the image is clipped to the gradient's coverage, drawn as an opaque white gradient of
// the same geometry and clipped by rects: under such a mode a mask clip lowers the software renderer's pixels
// outside it by a level per draw.
extern bool CGContextGetAllowsDithering(CGContextRef);
extern void CGContextSetAllowsDithering(CGContextRef, bool);
extern CGBlendMode CGContextGetBlendMode(CGContextRef);
extern CGColorRenderingIntent CGContextGetRenderingIntent(CGContextRef);
typedef struct CGStyle *CGStyleRef;
extern CGStyleRef CGContextGetStyle(CGContextRef);
extern CGRect CGStyleGetDrawBoundingBox(CGStyleRef, CGRect);
extern void CGContextSetStyle(CGContextRef, CGStyleRef);

static bool wk_transparentSourceKeepsDestination(CGBlendMode mode)
{
    switch (mode) {
    case kCGBlendModeClear:
    case kCGBlendModeCopy:
    case kCGBlendModeSourceIn:
    case kCGBlendModeSourceOut:
    case kCGBlendModeDestinationIn:
    case kCGBlendModeDestinationAtop:
    case kCGBlendModePlusDarker:
        return false;
    default:
        return true;
    }
}

typedef struct {
    CGGradientRef gradient;
    bool radial;
    CGPoint startPoint;
    CGFloat startRadius;
    CGPoint endPoint;
    CGFloat endRadius;
    CGGradientDrawingOptions options;
    bool toReadBack;
} wk_gradient_draw;

static void wk_drawGradientDirectly(CGContextRef context, const wk_gradient_draw *draw);

static const CGBitmapInfo wk_gradientWideInfo = kCGBitmapByteOrder16Host | (CGBitmapInfo)kCGImageAlphaPremultipliedLast;
static const CGBitmapInfo wk_gradientFloatInfo = kCGBitmapFloatComponents | kCGBitmapByteOrder32Host | (CGBitmapInfo)kCGImageAlphaPremultipliedLast;
static const CGBitmapInfo wk_gradientNarrowInfo = kCGBitmapByteOrder32Little | (CGBitmapInfo)kCGImageAlphaPremultipliedFirst;

// `clip` outset by the reach of `style` into it: a style paints around what it is drawn with, so the drawing
// it shadows into `clip` lies within this rect. CGStyleGetDrawBoundingBox outsets a base-space rect.
static CGRect wk_styleReachOfClip(CGContextRef context, CGStyleRef style, CGRect clip)
{
    CGAffineTransform ctm = CGContextGetCTM(context);
    CGRect reach = CGStyleGetDrawBoundingBox(style, CGRectApplyAffineTransform(clip, ctm));
    if (CGRectIsNull(reach) || CGRectIsInfinite(reach))
        return clip;
    return CGRectApplyAffineTransform(reach, CGAffineTransformInvert(ctm));
}

// Draws the gradient into `bitmap`, which covers `band` of device space, under `ctm`, dithered and
// matched as `context` dithers and matches.
static void wk_drawGradientInBand(CGContextRef bitmap, CGContextRef context, const wk_gradient_draw *draw, CGRect band,
    CGAffineTransform ctm)
{
    CGContextSetAllowsDithering(bitmap, CGContextGetAllowsDithering(context));
    CGContextSetRenderingIntent(bitmap, CGContextGetRenderingIntent(context));
    CGContextTranslateCTM(bitmap, -band.origin.x, -band.origin.y);
    CGContextConcatCTM(bitmap, ctm);
    wk_drawGradientDirectly(bitmap, draw);
}

// A bitmap of `space` covering `band` of device space, with the gradient drawn into it.
static CGContextRef wk_createGradientBand(CGContextRef context, const wk_gradient_draw *draw, CGColorSpaceRef space, CGRect band,
    CGAffineTransform ctm, size_t bitsPerComponent, CGBitmapInfo bitmapInfo)
{
    CGContextRef bitmap = CGBitmapContextCreate(NULL, (size_t)band.size.width, (size_t)band.size.height, bitsPerComponent, 0, space, bitmapInfo);
    if (!bitmap)
        abort();
    wk_drawGradientInBand(bitmap, context, draw, band, ctm);
    return bitmap;
}

// Pixels of `matched` where the undithered gradient in `exact` (16-bit RGBA) differs from a neighbour take the
// pixel of `native` (laid out as `matched`); the rest keep their own.
static void wk_ditherGradientRamps(CGContextRef exact, CGContextRef native, CGContextRef matched)
{
    size_t width = CGBitmapContextGetWidth(exact), height = CGBitmapContextGetHeight(exact);
    size_t exactRowBytes = CGBitmapContextGetBytesPerRow(exact);
    const uint8_t *exactBase = (const uint8_t *)CGBitmapContextGetData(exact);
    for (size_t y = 0; y < height; y++) {
        const uint8_t *row = exactBase + y * exactRowBytes;
        const uint8_t *above = y ? row - exactRowBytes : NULL;
        const uint8_t *below = y + 1 < height ? row + exactRowBytes : NULL;
        const uint8_t *nativeRow = (const uint8_t *)CGBitmapContextGetData(native) + y * CGBitmapContextGetBytesPerRow(native);
        uint8_t *out = (uint8_t *)CGBitmapContextGetData(matched) + y * CGBitmapContextGetBytesPerRow(matched);
        for (size_t x = 0; x < width; x++) {
            const uint8_t *pixel = row + x * 8;
            bool varies = (x && memcmp(pixel - 8, pixel, 8)) || (x + 1 < width && memcmp(pixel + 8, pixel, 8))
                || (above && memcmp(above + x * 8, pixel, 8)) || (below && memcmp(below + x * 8, pixel, 8));
            if (varies)
                memcpy(out + x * 4, nativeRow + x * 4, 4);
        }
    }
}

// Fills `out`, an 8-bit BGRA bitmap of `contextSpace` covering `band`, with the gradient matched from its own
// colour space, the ramps dithered as `context` dithers them.
static void wk_matchGradientIntoBand(CGContextRef out, CGContextRef context, const wk_gradient_draw *draw, CGColorSpaceRef gradientSpace,
    CGColorSpaceRef contextSpace, const wk_rgb_match *match, bool extended, CGRect band, CGAffineTransform ctm)
{
    size_t width = (size_t)band.size.width, rows = (size_t)band.size.height;
    CGContextRef exact = wk_createGradientBand(context, draw, gradientSpace, band, ctm, extended ? 32 : 16,
        extended ? wk_gradientFloatInfo : wk_gradientWideInfo);
    if (match)
        wk_matchWideRows(match, CGBitmapContextGetData(exact), CGBitmapContextGetBytesPerRow(exact), CGBitmapContextGetData(out),
            CGBitmapContextGetBytesPerRow(out), width, rows);
    else {
        CGImageRef exactImage = wk_createImageOverBitmap(exact);
        CGContextRef matched = exactImage ? wk_createBitmapWithImage(exactImage, contextSpace, 16, wk_gradientWideInfo) : NULL;
        if (!matched)
            abort();
        wk_roundRowsTo8Bit(CGBitmapContextGetData(matched), CGBitmapContextGetBytesPerRow(matched), CGBitmapContextGetData(out),
            CGBitmapContextGetBytesPerRow(out), width, rows);
        CGContextRelease(matched);
        CGImageRelease(exactImage);
    }
    if (!extended) {
        CGContextRef native = wk_createGradientBand(context, draw, contextSpace, band, ctm, 8, wk_gradientNarrowInfo);
        wk_ditherGradientRamps(exact, native, out);
        CGContextRelease(native);
    }
    CGContextRelease(exact);
}

// The gradient's coverage of `band`, as gray rows of its width: 255 where it paints, 0 where it does not. NULL
// when it covers every pixel.
static uint8_t *wk_createGradientCoverage(const wk_gradient_draw *draw, CGRect band, CGAffineTransform ctm)
{
    size_t width = (size_t)band.size.width, rows = (size_t)band.size.height;
    uint8_t *data = calloc(rows, width);
    CGColorSpaceRef gray = CGColorSpaceCreateDeviceGray();
    const CGFloat white[] = { 1, 1, 1, 1 };
    wk_gradient_draw shape = *draw;
    shape.gradient = CGGradientCreateWithColorComponents(gray, white, NULL, 2);
    CGContextRef mask = data ? CGBitmapContextCreate(data, width, rows, 8, width, gray, (CGBitmapInfo)kCGImageAlphaNone) : NULL;
    if (!mask || !shape.gradient)
        abort();
    CGContextSetAllowsDithering(mask, false);
    CGContextTranslateCTM(mask, -band.origin.x, -band.origin.y);
    CGContextConcatCTM(mask, ctm);
    wk_drawGradientDirectly(mask, &shape);
    CGContextRelease(mask);
    CGGradientRelease(shape.gradient);
    CGColorSpaceRelease(gray);
    for (size_t i = 0; i < width * rows; i++) {
        if (data[i] != 255)
            return data;
    }
    free(data);
    return NULL;
}

static void wk_freeBitmapData(void *info, void *data)
{
    (void)info;
    free(data);
}

static void wk_releaseBitmapOfImage(void *info, const void *data, size_t size)
{
    (void)data;
    (void)size;
    CGContextRelease((CGContextRef)info);
}

// Clips `context`, whose CTM is the identity, to the pixels `coverage` selects (gray rows from the top of `band`),
// a rect for each run of a row. Answers whether it selects any.
static bool wk_clipToGradientCoverage(CGContextRef context, CGRect band, const uint8_t *coverage)
{
    size_t width = (size_t)band.size.width, rows = (size_t)band.size.height, count = 0;
    for (size_t i = 0; i < width * rows; i++)
        count += coverage[i] && (i % width == 0 || !coverage[i - 1]);
    if (!count)
        return false;
    CGRect *runs = malloc(count * sizeof(CGRect));
    if (!runs)
        abort();
    count = 0;
    for (size_t row = 0; row < rows; row++) {
        const uint8_t *samples = coverage + row * width;
        for (size_t x = 0; x < width; x++) {
            if (!samples[x])
                continue;
            size_t first = x;
            while (x < width && samples[x])
                x++;
            runs[count++] = CGRectMake(band.origin.x + (CGFloat)first, CGRectGetMaxY(band) - (CGFloat)(row + 1), (CGFloat)(x - first), 1);
        }
    }
    CGContextClipToRects(context, runs, count);
    free(runs);
    return true;
}

// Draws the pixels of `bitmap` into `band` of `context`, whose CTM is the identity, within `coverage` when there
// is one. An IOSurface context queues its drawing, so the image retains `bitmap`.
static void wk_drawGradientBitmap(CGContextRef context, CGContextRef bitmap, CGRect band, const uint8_t *coverage)
{
    size_t width = (size_t)band.size.width, rows = (size_t)band.size.height;
    CGContextRetain(bitmap);
    CGDataProviderRef provider = CGDataProviderCreateWithData(bitmap, CGBitmapContextGetData(bitmap),
        CGBitmapContextGetBytesPerRow(bitmap) * rows, wk_releaseBitmapOfImage);
    CGImageRef image = provider ? CGImageCreate(width, rows, CGBitmapContextGetBitsPerComponent(bitmap), CGBitmapContextGetBitsPerPixel(bitmap),
        CGBitmapContextGetBytesPerRow(bitmap), CGBitmapContextGetColorSpace(bitmap), CGBitmapContextGetBitmapInfo(bitmap), provider, NULL, false,
        kCGRenderingIntentDefault) : NULL;
    if (!image)
        abort();
    CGDataProviderRelease(provider);
    CGContextSaveGState(context);
    if (!coverage || wk_clipToGradientCoverage(context, band, coverage))
        CGContextDrawImage(context, band, image);
    CGContextRestoreGState(context);
    CGImageRelease(image);
}

// Answers whether the draw is this route's; a draw that is not goes to 10.9's own definition.
static bool wk_drawGradientInBands(CGContextRef context, const wk_gradient_draw *draw)
{
    CGColorSpaceRef gradientSpace = draw->gradient ? CGGradientGetColorSpace(draw->gradient) : NULL;
    if (!gradientSpace)
        return false;
    int type = WK_SYSTEM(CGContextGetType)(context);
    bool surface = false, narrow = true;
    CGColorSpaceRef contextSpace;
    CGRect bounds = CGRectInfinite;
    if (type == WK_CG_CONTEXT_TYPE_BITMAP) {
        contextSpace = CGBitmapContextGetColorSpace(context);
        narrow = CGBitmapContextGetBitsPerComponent(context) == 8 && !(CGBitmapContextGetBitmapInfo(context) & kCGBitmapFloatComponents);
        bounds = CGRectMake(0, 0, CGBitmapContextGetWidth(context), CGBitmapContextGetHeight(context));
    } else if ((draw->radial || draw->toReadBack || draw->options != (kCGGradientDrawsBeforeStartLocation | kCGGradientDrawsAfterEndLocation))
        && wk_drawsThroughCoreAnimationIOSurface(context)) {
        surface = true;
        contextSpace = CGContextGetColorSpace(context);
        if (type == WK_CG_CONTEXT_TYPE_IOSURFACE)
            bounds = CGRectMake(0, 0, CGIOSurfaceContextGetWidth(context), CGIOSurfaceContextGetHeight(context));
    } else
        return false;
    bool contextIsRGB = contextSpace && CGColorSpaceGetModel(contextSpace) == kCGColorSpaceModelRGB;
    bool gradientIsRGB = CGColorSpaceGetModel(gradientSpace) == kCGColorSpaceModelRGB;
    bool matches = narrow && CGContextGetAllowsDithering(context) && contextIsRGB && gradientIsRGB
        && !WK_ORIGINAL(CGColorSpaceEqualToColorSpace)(gradientSpace, contextSpace);
    CGStyleRef style = CGContextGetStyle(context);
    if (!surface && (!matches || style))
        return false;

    // A CTM whose determinant is zero or not finite paints nothing, as 10.9's own draw does; one whose translation
    // is not finite is 10.9's to draw.
    CGAffineTransform ctm = CGContextGetCTM(context);
    CGFloat determinant = ctm.a * ctm.d - ctm.b * ctm.c;
    if (!determinant || !isfinite(determinant))
        return true;
    if (!isfinite(ctm.tx) || !isfinite(ctm.ty))
        return false;
    CGRect clip = CGContextGetClipBoundingBox(context);
    if (CGRectIsNull(clip) || CGRectIsEmpty(clip))
        return true;
    CGRect device = CGRectIntegral(CGRectApplyAffineTransform(style ? wk_styleReachOfClip(context, style, clip) : clip, ctm));
    if (!style)
        device = CGRectIntersection(device, bounds);
    if (CGRectIsNull(device) || CGRectIsEmpty(device))
        return true;
    if (!isfinite(device.origin.x) || !isfinite(device.origin.y) || !isfinite(device.size.width) || !isfinite(device.size.height))
        return false;

    size_t width = (size_t)device.size.width, height = (size_t)device.size.height, rowBytes = width * 4;
    size_t bandRows = wk_conversionBandRows(width);
    bool clipsToCoverage = !style && !wk_transparentSourceKeepsDestination(CGContextGetBlendMode(context));
    CGColorSpaceRef bandSpace = contextIsRGB ? CGColorSpaceRetain(contextSpace) : gradientIsRGB ? CGColorSpaceRetain(gradientSpace)
        : CGColorSpaceCreateDeviceRGB();
    uint8_t *whole = NULL;
    if (style) {
        whole = calloc(height, rowBytes);
        if (!whole)
            abort();
    }

    bool extended = matches && wk_colorSpaceUsesExtendedRange(gradientSpace);
    const wk_rgb_match *match = matches && !extended ? wk_rgbMatch(gradientSpace, contextSpace, CGContextGetRenderingIntent(context)) : NULL;
    CGContextSaveGState(context);
    CGContextConcatCTM(context, CGAffineTransformInvert(ctm));
    CGContextSetInterpolationQuality(context, kCGInterpolationNone);
    for (size_t first = 0; first < height; first += bandRows) {
        size_t rows = MIN(bandRows, height - first);
        CGRect band = CGRectMake(device.origin.x, CGRectGetMaxY(device) - (CGFloat)(first + rows), device.size.width, (CGFloat)rows);
        CGContextRef out = CGBitmapContextCreate(whole ? whole + first * rowBytes : NULL, width, rows, 8, rowBytes, bandSpace, wk_gradientNarrowInfo);
        if (!out)
            abort();
        if (matches)
            wk_matchGradientIntoBand(out, context, draw, gradientSpace, contextSpace, match, extended, band, ctm);
        else
            wk_drawGradientInBand(out, context, draw, band, ctm);
        if (!whole) {
            uint8_t *coverage = clipsToCoverage ? wk_createGradientCoverage(draw, band, ctm) : NULL;
            wk_drawGradientBitmap(context, out, band, coverage);
            free(coverage);
        }
        CGContextRelease(out);
    }
    if (whole) {
        CGContextRef bitmap = CGBitmapContextCreateWithData(whole, width, height, 8, rowBytes, bandSpace, wk_gradientNarrowInfo, wk_freeBitmapData, NULL);
        if (!bitmap)
            abort();
        wk_drawGradientBitmap(context, bitmap, device, NULL);
        CGContextRelease(bitmap);
    }
    CGContextRestoreGState(context);
    wk_releaseRGBMatch(match);
    CGColorSpaceRelease(bandSpace);
    return true;
}

WK_POLYFILL_REPLACES("CoreGraphics", void, CGContextDrawLinearGradient,
    (CGContextRef context, CGGradientRef gradient, CGPoint startPoint, CGPoint endPoint, CGGradientDrawingOptions options))
{
    wk_blend_read_back readBack;
    bool readingBack = wk_blendReadBackBegin(context, &readBack);
    CGContextRef target = readingBack ? readBack.target : context;
    wk_gradient_draw draw = { gradient, false, startPoint, 0, endPoint, 0, options, readingBack };
    if (!target || !wk_drawGradientInBands(target, &draw))
        wk_drawGradientDirectly(target, &draw);
    if (readingBack)
        wk_blendReadBackEnd(&readBack);
}

// Fills the clip with the gradient's colour at location 0 (`start`) or 1: the gradient drawn linearly across
// `device`, entirely before its start or past its end. The context's CTM is the device transform's inverse.
static void wk_fillWithGradientEnd(CGContextRef context, CGGradientRef gradient, CGRect device, bool start)
{
    CGFloat edge = start ? CGRectGetMaxX(device) + 1 : CGRectGetMinX(device) - 1;
    wk_gradient_draw past = { gradient, false, CGPointMake(edge - (start ? 0 : 1), 0), 0, CGPointMake(edge + (start ? 1 : 0), 0), 0,
        start ? kCGGradientDrawsBeforeStartLocation : kCGGradientDrawsAfterEndLocation, false };
    if (!wk_drawGradientInBands(context, &past))
        wk_drawGradientDirectly(context, &past);
}

// Fills the device pixels of `box` that `mask` (gray rows from the top of `box`) selects, and frees `mask`.
static void wk_fillMaskWithGradientEnd(CGContextRef context, CGGradientRef gradient, CGRect box, uint8_t *mask, bool start)
{
    CGContextSaveGState(context);
    if (wk_clipToGradientCoverage(context, box, mask))
        wk_fillWithGradientEnd(context, gradient, box, start);
    CGContextRestoreGState(context);
    free(mask);
}

// The shading of concentric circles with radii `startRadius` < `endRadius` < `startRadius` + 2e-6, sampled at the
// clip's device pixel centres: the start colour within the end circle (within the start circle only under
// kCGGradientDrawsBeforeStartLocation), the end colour beyond it under kCGGradientDrawsAfterEndLocation. Pixels
// are sampled within the end circle's device bounds; the rest of the clip lies beyond it. Fills of disjoint whole
// pixels compose as one draw, except under a style, which the fills share through one transparency layer.
static void wk_drawThinRadialGradient(CGContextRef context, CGGradientRef gradient, CGPoint center, CGFloat startRadius,
    CGFloat endRadius, CGGradientDrawingOptions options)
{
    // A transform whose determinant is zero or not finite paints nothing, as 10.9's own draw does; one whose
    // translation is not finite is 10.9's to draw.
    CGAffineTransform toDevice = CGContextGetUserSpaceToDeviceSpaceTransform(context);
    CGFloat determinant = toDevice.a * toDevice.d - toDevice.b * toDevice.c;
    if (!determinant || !isfinite(determinant))
        return;
    if (!isfinite(toDevice.tx) || !isfinite(toDevice.ty)) {
        wk_gradient_draw draw = { gradient, true, center, startRadius, center, endRadius, options, false };
        wk_drawGradientDirectly(context, &draw);
        return;
    }
    CGRect clip = CGContextGetClipBoundingBox(context);
    if (CGRectIsNull(clip) || CGRectIsEmpty(clip) || CGRectIsInfinite(clip))
        return;
    // The shading is drawn as far beyond the clip as a style reaches into it.
    CGStyleRef style = CGContextGetStyle(context);
    if (style)
        clip = wk_styleReachOfClip(context, style, clip);
    CGAffineTransform toUser = CGAffineTransformInvert(toDevice);
    CGRect device = CGRectIntegral(CGRectApplyAffineTransform(clip, toDevice));
    if (CGRectIsEmpty(device))
        return;
    CGPoint deviceCenter = CGPointApplyAffineTransform(center, toDevice);
    CGFloat extentX = endRadius * hypot(toDevice.a, toDevice.c), extentY = endRadius * hypot(toDevice.b, toDevice.d);
    CGRect box = CGRectIntersection(device, CGRectIntegral(CGRectMake(deviceCenter.x - extentX - 1, deviceCenter.y - extentY - 1,
        2 * extentX + 2, 2 * extentY + 2)));
    if (CGRectIsNull(box))
        box = CGRectZero;
    bool before = options & kCGGradientDrawsBeforeStartLocation, after = options & kCGGradientDrawsAfterEndLocation;

    // Beyond the box: the bands of the clip above, below and beside it.
    CGRect bands[4];
    size_t bandCount = 0;
    if (after) {
        if (CGRectIsEmpty(box))
            bands[bandCount++] = device;
        else {
            CGRect candidates[4] = {
                CGRectMake(CGRectGetMinX(device), CGRectGetMaxY(box), device.size.width, CGRectGetMaxY(device) - CGRectGetMaxY(box)),
                CGRectMake(CGRectGetMinX(device), CGRectGetMinY(device), device.size.width, CGRectGetMinY(box) - CGRectGetMinY(device)),
                CGRectMake(CGRectGetMinX(device), CGRectGetMinY(box), CGRectGetMinX(box) - CGRectGetMinX(device), box.size.height),
                CGRectMake(CGRectGetMaxX(box), CGRectGetMinY(box), CGRectGetMaxX(device) - CGRectGetMaxX(box), box.size.height),
            };
            for (size_t i = 0; i < 4; i++) {
                if (!CGRectIsEmpty(candidates[i]))
                    bands[bandCount++] = candidates[i];
            }
        }
    }

    size_t width = (size_t)box.size.width, height = (size_t)box.size.height;
    uint8_t *startMask = NULL, *endMask = NULL;
    bool anyStart = false, anyEnd = false;
    if (width && height) {
        startMask = calloc(width, height);
        endMask = after ? calloc(width, height) : NULL;
        if (!startMask || (after && !endMask))
            abort();
        CGFloat startSquared = startRadius * startRadius, endSquared = endRadius * endRadius;
        for (size_t row = 0; row < height; row++) {
            CGPoint point = CGPointApplyAffineTransform(CGPointMake(box.origin.x + 0.5, CGRectGetMaxY(box) - row - 0.5), toUser);
            CGFloat x = point.x - center.x, y = point.y - center.y;
            for (size_t column = 0; column < width; column++, x += toUser.a, y += toUser.b) {
                CGFloat squared = x * x + y * y;
                if (squared > endSquared) {
                    if (after) {
                        endMask[row * width + column] = 255;
                        anyEnd = true;
                    }
                } else if (before || squared >= startSquared) {
                    startMask[row * width + column] = 255;
                    anyStart = true;
                }
            }
        }
    }

    unsigned fills = anyStart + anyEnd + (bandCount > 0);
    if (fills) {
        CGContextSaveGState(context);
        CGContextConcatCTM(context, toUser);
        bool layer = fills > 1 && style;
        if (layer)
            CGContextBeginTransparencyLayerWithRect(context, device, NULL);
        if (anyStart) {
            wk_fillMaskWithGradientEnd(context, gradient, box, startMask, true);
            startMask = NULL;
        }
        if (anyEnd) {
            wk_fillMaskWithGradientEnd(context, gradient, box, endMask, false);
            endMask = NULL;
        }
        if (bandCount) {
            CGContextSaveGState(context);
            CGContextClipToRects(context, bands, bandCount);
            wk_fillWithGradientEnd(context, gradient, device, false);
            CGContextRestoreGState(context);
        }
        if (layer)
            CGContextEndTransparencyLayer(context);
        CGContextRestoreGState(context);
    }
    free(startMask);
    free(endMask);
}

WK_POLYFILL_REPLACES("CoreGraphics", void, CGContextDrawRadialGradient,
    (CGContextRef context, CGGradientRef gradient, CGPoint startCenter, CGFloat startRadius, CGPoint endCenter, CGFloat endRadius, CGGradientDrawingOptions options))
{
    wk_blend_read_back readBack;
    if (wk_blendReadBackBegin(context, &readBack)) {
        CGContextDrawRadialGradient(readBack.target, gradient, startCenter, startRadius, endCenter, endRadius, options);
        wk_blendReadBackEnd(&readBack);
        return;
    }
    // Modern CoreGraphics moves an end radius within 1e-6 of the start radius out by 1e-6, and evaluates the
    // shading of the concentric circles that results exactly.
    if (fabs(startRadius - endRadius) < 1e-6) {
        endRadius += 1e-6;
        if (context && gradient && startCenter.x == endCenter.x && startCenter.y == endCenter.y) {
            wk_drawThinRadialGradient(context, gradient, startCenter, startRadius, endRadius, options);
            return;
        }
    }
    wk_gradient_draw draw = { gradient, true, startCenter, startRadius, endCenter, endRadius, options, false };
    if (!context || !wk_drawGradientInBands(context, &draw))
        wk_drawGradientDirectly(context, &draw);
}

static void wk_drawGradientDirectly(CGContextRef context, const wk_gradient_draw *draw)
{
    if (draw->radial)
        WK_ORIGINAL(CGContextDrawRadialGradient)(context, draw->gradient, draw->startPoint, draw->startRadius, draw->endPoint, draw->endRadius, draw->options);
    else
        WK_ORIGINAL(CGContextDrawLinearGradient)(context, draw->gradient, draw->startPoint, draw->endPoint, draw->options);
}

// Lockdown Mode for PDF (macOS 13+). No Lockdown Mode on 10.9.
WK_POLYFILL_ABSENT("CoreGraphics", void, CGEnterLockdownModeForPDF, (void))
{
}

// CGColorSpaceIsWideGamutRGB is further down, with the wide-gamut spaces it answers about.

// Extended-range metadata selects floating-point backing storage in WebCore.
WK_POLYFILL_ABSENT("CoreGraphics", bool, CGColorSpaceUsesExtendedRange, (CGColorSpaceRef space))
{
    return wk_colorSpaceUsesExtendedRange(space);
}

// CGColorCreateSRGB (10.15+) — build the color through the named sRGB color space (available since 10.5).
WK_POLYFILL_ABSENT("CoreGraphics", CGColorRef, CGColorCreateSRGB, (CGFloat r, CGFloat g, CGFloat b, CGFloat a)) {
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGFloat comps[4] = { r, g, b, a };
    CGColorRef color = CGColorCreate(cs, comps);
    CGColorSpaceRelease(cs);
    return color;
}

// CGContextDelegateSetCallback — a DELIBERATE REPLACEMENT of a present 10.9 function. Its delegate
// carries callback slots 0 through 23; its get_callback_address CGPostError()s and abort()s on any
// higher name. Every name 10.9 carries reaches its implementation unchanged. deGetColorSpace (30) is
// kept on the delegate as an association, which CGContextGetColorSpace above answers from; the other
// names above the ceiling are ones this CoreGraphics never asks for.
WK_POLYFILL_REPLACES("CoreGraphics", void, CGContextDelegateSetCallback,
                     (void *delegate, int name, void (*callback)(void)))
{
    static const int deGetColorSpace = 30;
    if (name == deGetColorSpace) {
        if (delegate)
            objc_setAssociatedObject((id)delegate, wk_delegateColorSpaceCallbackKey(), (id)(void *)callback, OBJC_ASSOCIATION_ASSIGN);
        return;
    }
    if (name > 23)
        return;
    WK_ORIGINAL(CGContextDelegateSetCallback)(delegate, name, callback);
}

// CGContextSetOwnerIdentity (12+): tags a context's backing store to another process's memory
// ledger, using a task identity token. 10.9 has neither -- see task_create_identity_token in
// libSystem.m -- so there is no ledger to move the pages to and no token that could name one. The
// faithful answer on this OS is that the pages stay attributed to the process that allocated them,
// which is what doing nothing means here. Unreachable in practice for the same reason the token is:
// every caller gates on a valid ProcessIdentity, which 10.9 never produces. WebCore soft-links this
// one (PAL/pal/cg/CoreGraphicsSoftLink.cpp) with the required form, so without an entry here the
// lookup would RELEASE_ASSERT rather than reach any of that.
WK_POLYFILL_ABSENT("CoreGraphics", void, CGContextSetOwnerIdentity, (CGContextRef context, unsigned int owner))
{
    (void)context;
    (void)owner;
}

// VTIsHardwareDecodeSupported lives in polyfills/shared/videotoolbox.c: GStreamer's applemedia
// plugin calls it too, so the deps builds compile the same source into their gap archive.

// CGColorSpaceCreateWithName IS present on 10.9 and works for the names 10.9 knows; it returns NULL for
// the ones above. REPLACES rather than ABSENT for exactly that reason: the real function is asked first
// and its answer is returned untouched, so every colour space 10.9 understands behaves identically. Only a
// NULL answer for one of the names 10.9 lacks is substituted.
//
// The substitute depends on the name's TRANSFER FUNCTION, which is the part of these spaces 10.9 can
// still represent exactly even though it has no wide-gamut or extended-range display path.
//
// GAMUT is a matter of primaries and a white point, which CGColorSpaceCreateCalibratedRGB takes: the
// Display P3, Rec. 2020 and ROMM RGB names are answered with their own published primaries, so values
// tagged with them are interpreted as what they are and clamp where clamping belongs, at the
// conversion to the display.
//
// The LINEAR names are different, and getting them wrong is not a gamut approximation but a wrong
// answer. A space named "linear sRGB" whose transfer function is sRGB's ~2.2 gamma misreports every
// value in it: WebCore composites SVG filters in linearRGB by default, so returning a gamma space
// there silently moves filter maths into the wrong domain. The linear spaces are CoreGraphics' own
// sRGB profile with its colorants (Display P3's, for linear Display P3) and identity tone curves, so a
// match between a linear space and its gamma-encoded one is the tone curve alone, as modern macOS gives
// for kCGColorSpaceLinearSRGB: every 8-bit sRGB level lands on its exact linearization.
//
// EVERY colour-space name this file publishes is answered. Probed on this host, stock CGColorSpaceCreateWithName
// returns NULL for all eleven of them, and a NULL colour space is not a lesser answer but a broken one:
// it fails the caller's ASSERT, leaves CGBitmapContext creation without a colour space, and makes
// distinct absent spaces compare equal to each other.
WK_SYSTEM_FN("CoreGraphics", CGColorSpaceRef, CGColorSpaceCreateWithName, (CFStringRef));
WK_SYSTEM_FN("CoreGraphics", bool, CGColorSpaceEqualToColorSpace, (CGColorSpaceRef, CGColorSpaceRef));

static CGColorSpaceRef wk_createICCSpaceFromSRGB(const uint32_t colorants[3][3], bool linear, const char *description);

// Linear sRGB, built once; the returned space is retained per call to match CGColorSpaceCreateWithName's
// Create semantics.
static CGColorSpaceRef wk_linear_sRGB_storage;
static void wk_build_linear_sRGB(void)
{
    wk_linear_sRGB_storage = wk_createICCSpaceFromSRGB(NULL, true, "Linear sRGB");
}

static CGColorSpaceRef wk_linear_sRGB_space(void)
{
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    pthread_once(&once, wk_build_linear_sRGB);
    return wk_linear_sRGB_storage;
}

// XYZ-D50. 10.9 has no XYZ colour space, but an RGB space whose primary matrix is the identity IS
// XYZ: the components pass through unchanged. This is the construction upstream's own FIXME in
// ColorSpaceCG.cpp proposes for the missing XYZ space.
static CGColorSpaceRef wk_xyz_D50_storage;
static void wk_build_xyz_D50(void)
{
    const CGFloat whitePointD50[3] = { 0.9642, 1.0, 0.8249 };
    const CGFloat blackPoint[3] = { 0.0, 0.0, 0.0 };
    const CGFloat gammaLinear[3] = { 1.0, 1.0, 1.0 };
    const CGFloat identity[9] = { 1.0, 0.0, 0.0,  0.0, 1.0, 0.0,  0.0, 0.0, 1.0 };
    wk_xyz_D50_storage = CGColorSpaceCreateCalibratedRGB(whitePointD50, blackPoint, gammaLinear, identity);
}

static CGColorSpaceRef wk_xyz_D50_space(void)
{
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    pthread_once(&once, wk_build_xyz_D50);
    return wk_xyz_D50_storage;
}

// The wide-gamut spaces. CGColorSpaceCreateCalibratedRGB takes the XYZ coordinates of the red, green
// and blue primaries as its matrix (columns) and one gamma per channel, which is what a space whose
// transfer function IS a power curve needs. Display P3 and linear Display P3 are built from an ICC
// profile instead -- see below.
static const CGFloat wk_whitePointD65[3] = { 0.9505, 1.0, 1.0890 };
static const CGFloat wk_whitePointD50[3] = { 0.9642, 1.0, 0.8249 };
static const CGFloat wk_blackPoint[3] = { 0.0, 0.0, 0.0 };

static const CGFloat wk_rec2020PrimariesToXYZ[9] = {
    0.6369580, 0.2627002, 0.0000000,
    0.1446169, 0.6779981, 0.0280727,
    0.1688810, 0.0593017, 1.0609851,
};
static const CGFloat wk_rommPrimariesToXYZ[9] = {
    0.7976749, 0.2880402, 0.0000000,
    0.1351917, 0.7118741, 0.0000000,
    0.0313534, 0.0000857, 0.8252100,
};

static CGColorSpaceRef wk_makeCalibratedRGB(const CGFloat whitePoint[3], CGFloat transfer, const CGFloat primaries[9])
{
    const CGFloat gamma[3] = { transfer, transfer, transfer };
    return CGColorSpaceCreateCalibratedRGB(whitePoint, wk_blackPoint, gamma, primaries);
}

// Display P3: P3's primaries with sRGB's transfer function. That transfer function is piecewise -- a
// linear segment below 0.04045 and a 2.4 power above it -- and CGColorSpaceCreateCalibratedRGB takes
// one exponent per channel, so a calibrated space cannot carry it. The nearest exponent, 2.2, costs a
// 1/255 step: measured on this host by filling into an sRGB bitmap, the P3 green (0.26374, 0.59085,
// 0.16434) lands on 0,154,0 through a 2.2 exponent and on 0,153,0 (sRGB #009900) through the real curve.
//
// So the space is built from an ICC profile: this CoreGraphics' own sRGB profile with the three
// colorant tags replaced by the Display P3 primaries. Every curve in it is the one this CoreGraphics
// already uses for sRGB, so gamut is the only thing that differs from sRGB, which is exactly what
// Display P3 is.

// The D50-adapted XYZ of the Display P3 red, green and blue primaries, one row per primary, in the
// s15Fixed16 encoding an ICC XYZType tag holds. Bradford adaptation maps Display P3's D65
// primaries to the ICC PCS white point (0.9642, 1.0, 0.8249).
static const uint32_t wk_displayP3ColorantsD50[3][3] = {
    { 0x000083dfu, 0x00003dbfu, 0xffffffbbu },
    { 0x00004abfu, 0x0000b137u, 0x00000ab9u },
    { 0x00002838u, 0x0000110bu, 0x0000c8b9u },
};

static uint32_t wk_iccReadUInt32(const uint8_t *p)
{
    return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | (uint32_t)p[3];
}

static void wk_iccWriteUInt32(uint8_t *p, uint32_t value)
{
    p[0] = (uint8_t)(value >> 24);
    p[1] = (uint8_t)(value >> 16);
    p[2] = (uint8_t)(value >> 8);
    p[3] = (uint8_t)value;
}

// An ICC textDescriptionType tag: a 4-byte type signature, 4 reserved bytes, the ASCII length
// including its terminator, the ASCII text, then a Unicode section (language code and length) and a
// ScriptCode one (code, length and a 67-byte field), which zeros leave empty. The whole tag is
// rewritten rather than edited because those two sections sit directly behind the text.
static bool wk_iccWriteDescription(uint8_t *tag, uint32_t tagSize, const char *text)
{
    const size_t bytesBesidesTheText = 12 + 4 + 4 + 2 + 1 + 67;
    size_t textSize = strlen(text) + 1;
    if (memcmp(tag, "desc", 4) || tagSize < bytesBesidesTheText + textSize)
        return false;
    memset(tag, 0, tagSize);
    memcpy(tag, "desc", 4);
    wk_iccWriteUInt32(tag + 8, (uint32_t)textSize);
    memcpy(tag + 12, text, textSize);
    return true;
}

// This CoreGraphics' sRGB profile with its colorant tags replaced by `colorants` (D50-adapted XYZ rows
// in s15Fixed16) unless they are NULL, its tone curves by the identity when `linear`, and its description
// by `description`; NULL when the profile cannot be rewritten.
static CGColorSpaceRef wk_createICCSpaceFromSRGB(const uint32_t colorants[3][3], bool linear, const char *description)
{
    CGColorSpaceRef sRGB = WK_SYSTEM(CGColorSpaceCreateWithName)(kCGColorSpaceSRGB);
    if (!sRGB)
        return NULL;
    CFDataRef sRGBProfile = CGColorSpaceCopyICCProfile(sRGB);
    CGColorSpaceRelease(sRGB);
    if (!sRGBProfile)
        return NULL;

    CFMutableDataRef profile = CFDataCreateMutableCopy(NULL, 0, sRGBProfile);
    CFRelease(sRGBProfile);
    if (!profile)
        return NULL;

    // The tag table follows the 128-byte header: a count, then one 12-byte entry per tag carrying its
    // signature, its offset from the start of the profile and its size.
    uint8_t *bytes = CFDataGetMutableBytePtr(profile);
    size_t length = (size_t)CFDataGetLength(profile);
    unsigned colorantsWritten = 0, curvesWritten = 0;
    bool described = false;
    if (length >= 132) {
        static const char *const colorantTags[3] = { "rXYZ", "gXYZ", "bXYZ" };
        static const char *const curveTags[3] = { "rTRC", "gTRC", "bTRC" };
        uint32_t tagCount = wk_iccReadUInt32(bytes + 128);
        for (uint32_t i = 0; i < tagCount && 132 + 12 * (size_t)(i + 1) <= length; i++) {
            const uint8_t *entry = bytes + 132 + 12 * (size_t)i;
            uint32_t offset = wk_iccReadUInt32(entry + 4);
            uint32_t size = wk_iccReadUInt32(entry + 8);
            if (offset > length || size > length - offset)
                continue;
            uint8_t *tag = bytes + offset;
            if (!memcmp(entry, "desc", 4)) {
                described = wk_iccWriteDescription(tag, size, description);
                continue;
            }
            // An XYZType tag is its signature, 4 reserved bytes and three s15Fixed16 numbers.
            for (unsigned c = 0; colorants && c < 3; c++) {
                if (memcmp(entry, colorantTags[c], 4) || size < 20 || memcmp(tag, "XYZ ", 4))
                    continue;
                for (unsigned component = 0; component < 3; component++)
                    wk_iccWriteUInt32(tag + 8 + 4 * component, colorants[c][component]);
                colorantsWritten++;
            }
            // A curveType tag with no entries is the identity: its signature, 4 reserved bytes and a zero
            // count. The three curves share one tag, so each entry's size is rewritten to that.
            for (unsigned c = 0; linear && c < 3; c++) {
                if (memcmp(entry, curveTags[c], 4) || size < 12 || memcmp(tag, "curv", 4))
                    continue;
                wk_iccWriteUInt32(tag + 8, 0);
                wk_iccWriteUInt32((uint8_t *)entry + 8, 12);
                curvesWritten++;
            }
        }
    }

    CGColorSpaceRef space = (!colorants || colorantsWritten == 3) && (!linear || curvesWritten == 3) && described
        ? CGColorSpaceCreateWithICCProfile(profile) : NULL;
    CFRelease(profile);
    return space;
}

static CGColorSpaceRef wk_displayP3_storage;
static void wk_build_displayP3(void)
{
    wk_displayP3_storage = wk_createICCSpaceFromSRGB(wk_displayP3ColorantsD50, false, "Display P3");
}
static CGColorSpaceRef wk_displayP3_space(void)
{
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    pthread_once(&once, wk_build_displayP3);
    return wk_displayP3_storage;
}

static void wk_iccWriteUInt16(uint8_t *bytes, uint16_t value)
{
    bytes[0] = value >> 8;
    bytes[1] = value;
}

// SMPTE ST 2084, linear 1.0 at 10000 cd/m^2.
__attribute__((visibility("hidden"))) double wk_pqEOTF(double encoded)
{
    double p = pow(encoded, 32.0 / 2523.0);
    return pow(fmax(p - 3424.0 / 4096.0, 0.0) / (2413.0 / 128.0 - (2392.0 / 128.0) * p), 16384.0 / 2610.0);
}

__attribute__((visibility("hidden"))) double wk_pqOETF(double linear)
{
    double p = pow(linear, 2610.0 / 16384.0);
    return pow((3424.0 / 4096.0 + (2413.0 / 128.0) * p) / (1 + (2392.0 / 128.0) * p), 2523.0 / 32.0);
}

enum { wk_pqSamples = 16384, wk_pqCurveSize = 12 + 2 * wk_pqSamples };

static uint32_t wk_iccWriteMLUC(uint8_t *bytes, const char *text)
{
    size_t count = strlen(text);
    memcpy(bytes, "mluc", 4);
    wk_iccWriteUInt32(bytes + 8, 1);
    wk_iccWriteUInt32(bytes + 12, 12);
    memcpy(bytes + 16, "enUS", 4);
    wk_iccWriteUInt32(bytes + 20, 2 * count);
    wk_iccWriteUInt32(bytes + 24, 28);
    for (size_t i = 0; i < count; ++i)
        wk_iccWriteUInt16(bytes + 28 + 2 * i, text[i]);
    return 28 + 2 * count;
}

static CGColorSpaceRef wk_displayP3PQ_storage;

// A matrix/TRC profile: the Display P3 colorants scaled so 1.0 is 80 cd/m^2 against ST 2084's 10000, and
// the transfer function sampled as each channel's TRC. 10.9's ColorSync evaluates no curve of an lut tag
// below x/16, so a TRC is the closest it comes to ST 2084; WebKit's own HDR conversions evaluate ST 2084
// exactly (ImageIOHDR.m).
static void wk_build_displayP3PQ(void)
{
    CGColorSpaceRef base = wk_displayP3_space();
    CFDataRef source = base ? CGColorSpaceCopyICCProfile(base) : NULL;
    if (!source)
        return;
    enum { tagCount = 11, tableEnd = 132 + 12 * tagCount };
    size_t capacity = tableEnd + wk_pqCurveSize + 256;
    CFMutableDataRef profile = CFDataCreateMutable(NULL, 0);
    CFDataSetLength(profile, capacity);
    uint8_t *bytes = CFDataGetMutableBytePtr(profile);
    memset(bytes, 0, capacity);
    memcpy(bytes, CFDataGetBytePtr(source), 128);
    CFRelease(source);
    wk_iccWriteUInt32(bytes + 8, 0x04300000);
    memset(bytes + 84, 0, 16);
    wk_iccWriteUInt32(bytes + 128, tagCount);
    const char *signatures[] = { "desc", "cprt", "wtpt", "rXYZ", "gXYZ", "bXYZ", "lumi", "cicp", "rTRC", "gTRC", "bTRC" };
    uint32_t cursor = tableEnd;
    for (unsigned i = 0; i < tagCount; ++i) {
        uint8_t *tag = bytes + cursor;
        uint32_t size;
        if (i < 2)
            size = wk_iccWriteMLUC(tag, i ? "Aqua WebKit" : "Display P3 PQ");
        else if (i < 7) {
            size = 20;
            memcpy(tag, "XYZ ", 4);
            for (unsigned c = 0; c < 3; ++c) {
                uint32_t value;
                if (i == 2) {
                    static const uint32_t white[] = { 0xf6d6, 0x10000, 0xd32d };
                    value = white[c];
                } else if (i == 6)
                    value = c == 1 ? 10000u << 16 : 0;
                else
                    value = (int32_t)wk_displayP3ColorantsD50[i - 3][c] * 125;
                wk_iccWriteUInt32(tag + 8 + 4 * c, value);
            }
        } else if (i == 7) {
            size = 12;
            memcpy(tag, "cicp", 4);
            tag[8] = 12;
            tag[9] = 16;
            tag[11] = 1;
        } else if (i == 8) {
            size = wk_pqCurveSize;
            memcpy(tag, "curv", 4);
            wk_iccWriteUInt32(tag + 8, wk_pqSamples);
            for (unsigned sample = 0; sample < wk_pqSamples; ++sample)
                wk_iccWriteUInt16(tag + 12 + 2 * sample, (uint16_t)lround(wk_pqEOTF((double)sample / (wk_pqSamples - 1)) * 65535));
        } else {
            // The three channels share one curve.
            uint8_t *entry = bytes + 132 + 12 * i;
            memcpy(entry, signatures[i], 4);
            memcpy(entry + 4, entry - 12 + 4, 8);
            continue;
        }
        uint8_t *entry = bytes + 132 + 12 * i;
        memcpy(entry, signatures[i], 4);
        wk_iccWriteUInt32(entry + 4, cursor);
        wk_iccWriteUInt32(entry + 8, size);
        cursor += (size + 3) & ~3u;
    }
    wk_iccWriteUInt32(bytes, cursor);
    CFDataSetLength(profile, cursor);
    wk_displayP3PQ_storage = CGColorSpaceCreateWithICCProfile(profile);
    CFRelease(profile);
}

static CGColorSpaceRef wk_displayP3PQ_space(void)
{
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    pthread_once(&once, wk_build_displayP3PQ);
    return wk_displayP3PQ_storage;
}

__attribute__((visibility("hidden"))) bool wk_isDisplayP3PQSpace(CGColorSpaceRef space)
{
    return space && space == wk_displayP3PQ_space();
}

__attribute__((visibility("hidden"))) unsigned wk_colorSpaceTransferFunction(CGColorSpaceRef space)
{
    if (!space)
        return false;
    CFDataRef profile = CGColorSpaceCopyICCProfile(space);
    if (!profile)
        return false;
    const uint8_t *bytes = CFDataGetBytePtr(profile);
    size_t length = (size_t)CFDataGetLength(profile);
    unsigned transfer = 0;
    if (length >= 132) {
        uint32_t count = wk_iccReadUInt32(bytes + 128);
        for (uint32_t i = 0; i < count && 132 + 12 * (size_t)(i + 1) <= length; ++i) {
            const uint8_t *entry = bytes + 132 + 12 * i;
            uint32_t offset = wk_iccReadUInt32(entry + 4), size = wk_iccReadUInt32(entry + 8);
            if (!memcmp(entry, "cicp", 4) && offset <= length && size >= 12 && size <= length - offset
                && !memcmp(bytes + offset, "cicp", 4)) {
                transfer = bytes[offset + 9];
                break;
            }
        }
    }
    CFRelease(profile);
    return transfer;
}

WK_POLYFILL_ABSENT("CoreGraphics", bool, CGColorSpaceUsesITUR_2100TF, (CGColorSpaceRef space))
{
    unsigned transfer = wk_colorSpaceTransferFunction(space);
    return transfer == 16 || transfer == 18;
}

// The same primaries with a linear transfer.
static CGColorSpaceRef wk_linearDisplayP3_storage;
static void wk_build_linearDisplayP3(void)
{
    wk_linearDisplayP3_storage = wk_createICCSpaceFromSRGB(wk_displayP3ColorantsD50, true, "Linear Display P3");
}
static CGColorSpaceRef wk_linearDisplayP3_space(void)
{
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    pthread_once(&once, wk_build_linearDisplayP3);
    return wk_linearDisplayP3_storage;
}

// ITU-R BT.2020: 2020 primaries, D65, the BT.1886 display transfer.
static CGColorSpaceRef wk_rec2020_storage;
static void wk_build_rec2020(void)
{
    wk_rec2020_storage = wk_makeCalibratedRGB(wk_whitePointD65, 2.4, wk_rec2020PrimariesToXYZ);
}
static CGColorSpaceRef wk_rec2020_space(void)
{
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    pthread_once(&once, wk_build_rec2020);
    return wk_rec2020_storage;
}

// ROMM RGB (ProPhoto): ROMM primaries, D50, gamma 1.8.
static CGColorSpaceRef wk_romm_storage;
static void wk_build_romm(void)
{
    wk_romm_storage = wk_makeCalibratedRGB(wk_whitePointD50, 1.8, wk_rommPrimariesToXYZ);
}
static CGColorSpaceRef wk_romm_space(void)
{
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    pthread_once(&once, wk_build_romm);
    return wk_romm_storage;
}

WK_SYSTEM_FN(WK_COLORSYNC, bool, ColorSyncProfileIsWideGamut, (CFTypeRef));

// ColorSync classifies the profile's chromaticity triangle against the NTSC gamut threshold.
WK_POLYFILL_ABSENT("CoreGraphics", bool, CGColorSpaceIsWideGamutRGB, (CGColorSpaceRef space))
{
    if (!space || CGColorSpaceGetModel(space) != kCGColorSpaceModelRGB)
        return false;
    CFDataRef data = CGColorSpaceCopyICCProfile(space);
    if (!data)
        return false;
    CFDataRef repaired = wk_iccProfileForColorSync(data);
    CFRelease(data);
    CFTypeRef profile = WK_SYSTEM(ColorSyncProfileCreate)(repaired, NULL);
    CFRelease(repaired);
    if (!profile)
        return false;
    bool result = WK_SYSTEM(ColorSyncProfileIsWideGamut)(profile);
    CFRelease(profile);
    return result;
}

WK_POLYFILL_REPLACES("CoreGraphics", CGColorSpaceRef, CGColorSpaceCreateWithName, (CFStringRef name))
{
    CGColorSpaceRef space = WK_SYSTEM(CGColorSpaceCreateWithName)(name);
    if (space || !name)
        return space;   // 10.9 knew this name (or there is no name): its answer stands

    // Linear transfer function and sRGB primaries, with independent storage-range metadata.
    static const CFStringRef linear[] = {
        CFSTR("kCGColorSpaceLinearSRGB"), CFSTR("kCGColorSpaceExtendedLinearSRGB"),
    };
    for (size_t i = 0; i < sizeof(linear) / sizeof(linear[0]); i++) {
        if (CFStringCompare(name, linear[i], 0) == kCFCompareEqualTo) {
            CGColorSpaceRef linearSRGB = wk_linear_sRGB_space();
            return wk_nameColorSpace(CFStringHasPrefix(name, CFSTR("kCGColorSpaceExtended")) ? wk_createExtendedColorSpace(linearSRGB) : (linearSRGB ? CGColorSpaceRetain(linearSRGB) : NULL), name);
        }
    }

    if (CFStringCompare(name, CFSTR("kCGColorSpaceGenericXYZ"), 0) == kCFCompareEqualTo) {
        CGColorSpaceRef xyz = wk_xyz_D50_space();
        return wk_nameColorSpace(xyz ? CGColorSpaceRetain(xyz) : NULL, name);
    }

    // Wide-gamut spaces retain their primaries, white point and transfer in both storage ranges.
    static const struct { CFStringRef name; CGColorSpaceRef (*space)(void); } wideGamut[] = {
        { CFSTR("kCGColorSpaceDisplayP3"), wk_displayP3_space },
        { CFSTR("kCGColorSpaceDisplayP3_PQ"), wk_displayP3PQ_space },
        { CFSTR("kCGColorSpaceExtendedDisplayP3"), wk_displayP3_space },
        { CFSTR("kCGColorSpaceLinearDisplayP3"), wk_linearDisplayP3_space },
        { CFSTR("kCGColorSpaceExtendedLinearDisplayP3"), wk_linearDisplayP3_space },
        { CFSTR("kCGColorSpaceITUR_2020"), wk_rec2020_space },
        { CFSTR("kCGColorSpaceExtendedITUR_2020"), wk_rec2020_space },
        { CFSTR("kCGColorSpaceExtendedRec2020"), wk_rec2020_space },
        { CFSTR("kCGColorSpaceROMMRGB"), wk_romm_space },
    };
    for (size_t i = 0; i < sizeof(wideGamut) / sizeof(wideGamut[0]); i++) {
        if (CFStringCompare(name, wideGamut[i].name, 0) == kCFCompareEqualTo) {
            CGColorSpaceRef wide = wideGamut[i].space();
            return wk_nameColorSpace(CFStringHasPrefix(name, CFSTR("kCGColorSpaceExtended")) ? wk_createExtendedColorSpace(wide) : (wide ? CGColorSpaceRetain(wide) : NULL), name);
        }
    }

    if (CFStringCompare(name, CFSTR("kCGColorSpaceExtendedSRGB"), 0) == kCFCompareEqualTo) {
        CGColorSpaceRef srgb = WK_SYSTEM(CGColorSpaceCreateWithName)(kCGColorSpaceSRGB);
        CGColorSpaceRef extended = wk_createExtendedColorSpace(srgb);
        if (srgb)
            CGColorSpaceRelease(srgb);
        return wk_nameColorSpace(extended, name);
    }

    return NULL;   // some other unknown name: 10.9's own answer, unchanged
}

// Transparency-layer bookkeeping shared with CTFontDrawGlyphs in CoreText.c, which converts a glyph
// run painted into a CGPDFContext while a layer is open into outlines. 10.9 offers no way to ask a
// context whether a layer is open (CGContextGetTransparencyLayerDepth and
// CGContextIsInTransparencyLayer are both absent from CoreGraphics here), so the layer entry points
// below carry the count.

struct wk_transparency_layer_entry {
    CGContextRef context;
    unsigned depth;
    struct wk_transparency_layer_entry *next;
};

static pthread_mutex_t wk_transparencyLayerLock = PTHREAD_MUTEX_INITIALIZER;
static struct wk_transparency_layer_entry *wk_transparencyLayerHead;
// Total layers open across every tracked context. wk_isInsideTransparencyLayer runs once per glyph
// run painted (CTFontDrawGlyphs), so the zero case — all of screen painting — must not take the lock.
static int wk_transparencyLayerOpenCount;


// CGContextDrawImage — a DELIBERATE REPLACEMENT of a present 10.9 function, for IOSurface contexts and for
// 8-bit bitmap contexts drawing a premultiplied image of another colour space (wk_matchesBitmapDraw).
// 10.9 implements those in QuartzCore (CAIOSurfaceContextVTable), whose CA::Render::copy_image
// colour-matches an image once and keeps the result in an image cache keyed by the CGImage alone, so
// every later draw of that image into an IOSurface context reuses the first destination's matching
// whatever its own colour space is: an sRGB image drawn into a Display P3 surface and then into an
// sRGB one reads 234,51,35 in both. It also matches all but small images through its renderer's colour
// cube, interpolating between nodes eight 8-bit levels apart, which puts level 1 of a linear-sRGB image
// at sRGB 6 where ColorSync answers 13. An IOSurface draw is therefore made through an image kept for
// that destination colour space and released with the image. An image in another colour space is
// matched into that space by CoreGraphics' bitmap route, which QuartzCore then draws unmatched; an
// image already in it is a CGImageCreateCopy, which shares its pixels and has a cache entry of its own
// that no other caller can fill. An image over the renderer's texture limit (below) is drawn in parts
// of its per-space image.
//
// The one image drawn as it is: a CGIOSurfaceContextCreateImage image, into destinations of the first
// colour space it is drawn into. QuartzCore registers that image's identifier against its surface
// (CA::CG::IOSurfaceDataProvider::set_image), draws it from the surface's texture and matches its
// colour at draw time; any other image over the same pixels, a CGImageCreateCopy included, is read
// through the provider, which copies the whole surface on every draw. A write to the surface while the
// image lives detaches it onto a copy of its bytes, after which it is cached like any other image, so
// draws into any other colour space take the per-space image. The software renderer's colour match
// reads out of bounds for a pixel whose alpha is 0 and colour is not (tex_color_match, below), which a
// WebGL drawing buffer can hold, so there the first space is the image's own, and a draw into another
// space matches the part the clip can show, which QuartzCore copies out of the image by drawing it into a
// surface of the image's own space.
//
// Every image in the process carries its own copy of this archive, so the association keys are
// selectors and the lock is one object the runtime's association table holds for the whole process.

static const void *wk_surfaceContextImageKey(void)
{
    static const void *key;
    if (!key)
        key = (const void *)sel_registerName("wk_surfaceContextImage");
    return key;
}

static id wk_ioSurfaceImageLock(void);
static bool wk_hasAcceleratedCoreAnimationRenderer(void);

// The surface a marked image was made from, an identity that is never dereferenced.
static const void *wk_surfaceContextImageSurfaceKey(void)
{
    static const void *key;
    if (!key)
        key = (const void *)sel_registerName("wk_surfaceContextImageSurface");
    return key;
}

static void wk_watchSurfaceWrites(CGContextRef);

// CGIOSurfaceContextCreateImage — a DELIBERATE REPLACEMENT of a present 10.9 function that marks the
// image it returns for the CGContextDrawImage replacement.
WK_POLYFILL_REPLACES("CoreGraphics", CGImageRef, CGIOSurfaceContextCreateImage, (CGContextRef context))
{
    CGImageRef image = WK_ORIGINAL(CGIOSurfaceContextCreateImage)(context);
    if (image) {
        wk_watchSurfaceWrites(context);
        objc_setAssociatedObject((id)image, wk_surfaceContextImageKey(), (id)kCFBooleanTrue, OBJC_ASSOCIATION_ASSIGN);
        objc_setAssociatedObject((id)image, wk_surfaceContextImageSurfaceKey(), (id)CGIOSurfaceContextGetSurface(context), OBJC_ASSOCIATION_ASSIGN);
    }
    return image;
}

// A marked image is bound to the colour space of its first draw here; the association holds it.
static bool wk_drawsFromItsSurface(CGImageRef image, CGColorSpaceRef colorSpace)
{
    CGColorSpaceRef imageSpace = CGImageGetColorSpace(image);
    bool bindable = wk_hasAcceleratedCoreAnimationRenderer()
        || (imageSpace && WK_SYSTEM(CGColorSpaceEqualToColorSpace)(imageSpace, colorSpace));
    id lock = wk_ioSurfaceImageLock();
    objc_sync_enter(lock);
    id bound = objc_getAssociatedObject((id)image, wk_surfaceContextImageKey());
    bool draws = false;
    if (bound == (id)kCFBooleanTrue) {
        if (bindable)
            objc_setAssociatedObject((id)image, wk_surfaceContextImageKey(), (id)colorSpace, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        draws = bindable;
    } else if (bound)
        draws = WK_SYSTEM(CGColorSpaceEqualToColorSpace)((CGColorSpaceRef)(void *)bound, colorSpace);
    objc_sync_exit(lock);
    return draws;
}

static const void *wk_ioSurfaceImageDrawsKey(void)
{
    static const void *key;
    if (!key)
        key = (const void *)sel_registerName("wk_ioSurfaceImageDraws");
    return key;
}

static id wk_ioSurfaceImageLock(void)
{
    static id lock;
    if (lock)
        return lock;
    id anchor = (id)objc_getClass("NSObject");
    const void *key = (const void *)sel_registerName("wk_ioSurfaceImageLock");
    objc_sync_enter(anchor);
    id existing = objc_getAssociatedObject(anchor, key);
    if (!existing) {
        CFMutableDataRef token = CFDataCreateMutable(kCFAllocatorDefault, 0);
        if (token) {
            objc_setAssociatedObject(anchor, key, (id)(void *)token, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            CFRelease(token);
            existing = objc_getAssociatedObject(anchor, key);
        }
    }
    objc_sync_exit(anchor);
    lock = existing;
    return lock;
}

// 10.9's QuartzCore keeps an image drawn into an IOSurface context referenced from that context's queue until
// the queue renders. A drawing operation queued on the image's own surface while the image is referenced
// detaches it onto a copy of the whole surface (CA::CG::IOSurfaceQueue::will_draw ->
// IOSurfaceDrawable::detach_providers -> IOSurfaceDataProvider::detach: a lock that reads the surface back,
// then a memmove). A marked image drawn as itself into a context on QuartzCore's IOSurface delegate is
// therefore recorded with its surface, the destination's delegate and the drawing thread, and before the
// surface's context queues a drawing operation on that thread, the recorded delegates render their queues.
// Only IOSurface contexts are destinations: draws into any other context, a CGLayer's or a Core Animation
// layer's own drawing context included, are not recorded. A record does not hold its delegate:
// the delegate's finalization, its context's render, or that drawing operation removes it.
//
// The delegates of recorded destinations and of watched surfaces run each QuartzCore callback under a lock of
// their own, which a render of the delegate's queue also takes, so the render never meets a drawing operation
// another thread queues on the delegate. The records are kept under a process-wide mutex that is never held
// while a delegate's lock is taken or QuartzCore is called. A render takes one record at a time and pins its
// delegate until the render ends; a finalization removes the delegate's records and waits for its pins before
// QuartzCore's.
typedef struct {
    const void *surface;
    void *destination;
    pthread_t thread;
} wk_surface_image_draw;

extern void *CGContextDelegateGetCallback(void *delegate, int name);
extern void CGContextDelegateSetCallback(void *delegate, int name, void (*callback)(void));

// CGContextDelegate callback names of QuartzCore's CA::CG::ContextDelegate, with its parameters as 10.9 declares
// them. Every IOSurface context's delegate carries the same functions.
enum {
    wk_finalizeCallback = 0, wk_drawLinesCallback = 4, wk_drawRectsCallback = 5, wk_drawPathCallback = 6,
    wk_drawImageCallback = 7, wk_drawGlyphsCallback = 8, wk_drawShadingCallback = 9, wk_drawImagesCallback = 11,
    wk_operationCallback = 14, wk_drawWindowContentsCallback = 15, wk_beginTransparencyLayerCallback = 17,
    wk_endTransparencyLayerCallback = 18, wk_drawLayerCallback = 20, wk_drawLinearGradientCallback = 21,
    wk_drawRadialGradientCallback = 22, wk_drawImageFromRectCallback = 23, wk_delegateCallbackCount = 24
};

// Process-wide state kept with the lock's anchor: the record count, the records, and QuartzCore's callbacks.
typedef struct {
    _Atomic long count;
    bool learned;
    void *callbacks[wk_delegateCallbackCount];
    pthread_mutex_t mutex;
    pthread_cond_t unpinned;
} wk_surface_image_draw_state;

static wk_surface_image_draw_state *wk_surfaceImageDrawState(void)
{
    static wk_surface_image_draw_state *state;
    if (state)
        return state;
    id anchor = (id)objc_getClass("NSObject");
    const void *key = (const void *)sel_registerName("wk_surfaceImageDrawState");
    id lock = wk_ioSurfaceImageLock();
    objc_sync_enter(lock);
    CFMutableDataRef storage = (CFMutableDataRef)(void *)objc_getAssociatedObject(anchor, key);
    if (!storage) {
        storage = CFDataCreateMutable(kCFAllocatorDefault, sizeof(wk_surface_image_draw_state));
        if (!storage)
            abort();
        CFDataSetLength(storage, sizeof(wk_surface_image_draw_state));
        wk_surface_image_draw_state *created = (wk_surface_image_draw_state *)(void *)CFDataGetMutableBytePtr(storage);
        pthread_mutex_init(&created->mutex, NULL);
        pthread_cond_init(&created->unpinned, NULL);
        objc_setAssociatedObject(anchor, key, (id)(void *)storage, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        CFRelease(storage);
    }
    objc_sync_exit(lock);
    state = (wk_surface_image_draw_state *)(void *)CFDataGetMutableBytePtr(storage);
    return state;
}

// The records. Called with the mutex held.
static CFMutableArrayRef wk_surfaceImageDraws(void)
{
    static CFMutableArrayRef draws;
    if (draws)
        return draws;
    id anchor = (id)objc_getClass("NSObject");
    const void *key = (const void *)sel_registerName("wk_surfaceImageDraws");
    CFMutableArrayRef existing = (CFMutableArrayRef)(void *)objc_getAssociatedObject(anchor, key);
    if (!existing) {
        existing = CFArrayCreateMutable(kCFAllocatorDefault, 0, &kCFTypeArrayCallBacks);
        if (!existing)
            abort();
        objc_setAssociatedObject(anchor, key, (id)(void *)existing, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        CFRelease(existing);
    }
    draws = existing;
    return draws;
}

static const wk_surface_image_draw *wk_surfaceImageDrawAtIndex(CFArrayRef draws, CFIndex index)
{
    return (const wk_surface_image_draw *)(const void *)CFDataGetBytePtr((CFDataRef)CFArrayGetValueAtIndex(draws, index));
}

// A wrapped delegate's lock; the surface its context draws into when it is a watched surface's delegate; and the
// number of renders of its queue in progress, which its finalization waits out.
typedef struct {
    pthread_mutex_t lock;
    _Atomic(const void *) surface;
    long pins;
} wk_context_delegate_state;

static const void *wk_contextDelegateStateKey(void)
{
    static const void *key;
    if (!key)
        key = (const void *)sel_registerName("wk_contextDelegateState");
    return key;
}

static wk_context_delegate_state *wk_contextDelegateState(void *delegate)
{
    CFMutableDataRef storage = (CFMutableDataRef)(void *)objc_getAssociatedObject((id)delegate, wk_contextDelegateStateKey());
    return storage ? (wk_context_delegate_state *)(void *)CFDataGetMutableBytePtr(storage) : NULL;
}

// QuartzCore's callbacks, read once from the first IOSurface context's delegate to be wrapped. Called with the
// mutex held.
static void wk_learnContextDelegateCallbacks(void *delegate)
{
    wk_surface_image_draw_state *state = wk_surfaceImageDrawState();
    if (state->learned)
        return;
    for (int name = 0; name < wk_delegateCallbackCount; ++name)
        state->callbacks[name] = CGContextDelegateGetCallback(delegate, name);
    state->learned = true;
}

// Removes the records `matches` selects. Called with the mutex held.
static void wk_removeSurfaceImageDraws(bool (*matches)(const wk_surface_image_draw *, const void *), const void *argument)
{
    CFMutableArrayRef draws = wk_surfaceImageDraws();
    for (CFIndex index = CFArrayGetCount(draws); index-- > 0;) {
        if (matches(wk_surfaceImageDrawAtIndex(draws, index), argument))
            CFArrayRemoveValueAtIndex(draws, index);
    }
    atomic_store(&wk_surfaceImageDrawState()->count, CFArrayGetCount(draws));
}

// Removes the first record `matches` selects and pins its delegate, or answers NULL. Called with the mutex held.
static void *wk_takeSurfaceImageDraw(bool (*matches)(const wk_surface_image_draw *, const void *), const void *argument)
{
    CFMutableArrayRef draws = wk_surfaceImageDraws();
    for (CFIndex index = 0; index < CFArrayGetCount(draws); ++index) {
        void *destination = wk_surfaceImageDrawAtIndex(draws, index)->destination;
        if (!matches(wk_surfaceImageDrawAtIndex(draws, index), argument))
            continue;
        CFArrayRemoveValueAtIndex(draws, index);
        atomic_store(&wk_surfaceImageDrawState()->count, CFArrayGetCount(draws));
        wk_contextDelegateState(destination)->pins++;
        return destination;
    }
    return NULL;
}

static bool wk_drawIsOfSurfaceOnThisThread(const wk_surface_image_draw *draw, const void *surface)
{
    return draw->surface == surface && pthread_equal(draw->thread, pthread_self());
}

static bool wk_drawIsInto(const wk_surface_image_draw *draw, const void *destination)
{
    return draw->destination == destination;
}

static void wk_wrapContextDelegate(void *delegate);

static void wk_recordSurfaceImageDraw(CGImageRef image, CGContextRef destination)
{
    const void *surface = objc_getAssociatedObject((id)image, wk_surfaceContextImageSurfaceKey());
    if (WK_SYSTEM(CGContextGetType)(destination) != WK_CG_CONTEXT_TYPE_IOSURFACE || CGIOSurfaceContextGetSurface(destination) == surface)
        return;
    void *delegate = CGContextGetDelegate(destination);
    wk_surface_image_draw draw = { surface, delegate, pthread_self() };
    wk_surface_image_draw_state *state = wk_surfaceImageDrawState();
    pthread_mutex_lock(&state->mutex);
    CFMutableArrayRef draws = wk_surfaceImageDraws();
    bool recorded = false;
    for (CFIndex index = 0; !recorded && index < CFArrayGetCount(draws); ++index) {
        const wk_surface_image_draw *other = wk_surfaceImageDrawAtIndex(draws, index);
        recorded = wk_drawIsOfSurfaceOnThisThread(other, surface) && other->destination == delegate;
    }
    if (!recorded) {
        wk_wrapContextDelegate(delegate);
        CFDataRef record = CFDataCreate(kCFAllocatorDefault, (const UInt8 *)&draw, sizeof draw);
        if (!record)
            abort();
        CFArrayAppendValue(draws, record);
        CFRelease(record);
        atomic_store(&state->count, CFArrayGetCount(draws));
    }
    pthread_mutex_unlock(&state->mutex);
}

// Renders the queues of the destinations this thread drew `surface`'s images into, one at a time.
static void wk_renderDrawsOfSurface(const void *surface)
{
    wk_surface_image_draw_state *state = wk_surfaceImageDrawState();
    if (!surface || !atomic_load(&state->count))
        return;
    typedef intptr_t (*operation_fn)(void *, void *, void *, CFStringRef, CFDictionaryRef);
    for (;;) {
        pthread_mutex_lock(&state->mutex);
        void *destination = wk_takeSurfaceImageDraw(wk_drawIsOfSurfaceOnThisThread, surface);
        pthread_mutex_unlock(&state->mutex);
        if (!destination)
            return;
        wk_context_delegate_state *delegateState = wk_contextDelegateState(destination);
        pthread_mutex_lock(&delegateState->lock);
        ((operation_fn)state->callbacks[wk_operationCallback])(destination, NULL, NULL, CFSTR("kCGContextFlush"), NULL);
        pthread_mutex_unlock(&delegateState->lock);
        pthread_mutex_lock(&state->mutex);
        delegateState->pins--;
        pthread_cond_broadcast(&state->unpinned);
        pthread_mutex_unlock(&state->mutex);
    }
}

// Drops the records of draws into `context`, whose queue has rendered.
static void wk_forgetDrawsInto(CGContextRef context)
{
    if (!context || !atomic_load(&wk_surfaceImageDrawState()->count) || !wk_drawsThroughCoreAnimationIOSurface(context))
        return;
    void *delegate = CGContextGetDelegate(context);
    wk_surface_image_draw_state *state = wk_surfaceImageDrawState();
    pthread_mutex_lock(&state->mutex);
    wk_removeSurfaceImageDraws(wk_drawIsInto, delegate);
    pthread_mutex_unlock(&state->mutex);
}

// Renders the recorded destinations of a watched surface's delegate, then takes the delegate's lock.
static wk_context_delegate_state *wk_beginDelegateCallback(void *delegate, bool writes)
{
    wk_context_delegate_state *delegateState = wk_contextDelegateState(delegate);
    if (writes && atomic_load(&wk_surfaceImageDrawState()->count))
        wk_renderDrawsOfSurface(atomic_load(&delegateState->surface));
    pthread_mutex_lock(&delegateState->lock);
    return delegateState;
}

// The callbacks that queue a drawing operation, and the operation callback, which queues one for kCGContextClear
// and kCGContextErase.
#define WK_DELEGATE_WRAPPER(NAME, PARAMS, ARGS) \
    static intptr_t wk_delegate_##NAME PARAMS \
    { \
        wk_context_delegate_state *delegateState = wk_beginDelegateCallback(delegate, true); \
        intptr_t result = ((intptr_t (*) PARAMS)wk_surfaceImageDrawState()->callbacks[wk_##NAME##Callback]) ARGS; \
        pthread_mutex_unlock(&delegateState->lock); \
        return result; \
    }
WK_DELEGATE_WRAPPER(drawLines, (void *delegate, void *state, void *gstate, const CGPoint *points, size_t count),
    (delegate, state, gstate, points, count))
WK_DELEGATE_WRAPPER(drawRects, (void *delegate, void *state, void *gstate, CGPathDrawingMode mode, const CGRect *rects, size_t count),
    (delegate, state, gstate, mode, rects, count))
WK_DELEGATE_WRAPPER(drawPath, (void *delegate, void *state, void *gstate, CGPathDrawingMode mode, CGPathRef path),
    (delegate, state, gstate, mode, path))
WK_DELEGATE_WRAPPER(drawImage, (void *delegate, void *state, void *gstate, CGRect rect, CGImageRef image),
    (delegate, state, gstate, rect, image))
WK_DELEGATE_WRAPPER(drawGlyphs, (void *delegate, void *state, void *gstate, const CGAffineTransform *matrix, const CGGlyph *glyphs,
    const CGPoint *positions, size_t count), (delegate, state, gstate, matrix, glyphs, positions, count))
WK_DELEGATE_WRAPPER(drawShading, (void *delegate, void *state, void *gstate, CGShadingRef shading), (delegate, state, gstate, shading))
WK_DELEGATE_WRAPPER(drawImages, (void *delegate, void *state, void *gstate, const CGRect *rects, const CGImageRef *images,
    const CGRect *sourceRects, size_t count), (delegate, state, gstate, rects, images, sourceRects, count))
WK_DELEGATE_WRAPPER(drawWindowContents, (void *delegate, void *state, void *gstate, CGRect rect, unsigned int window,
    unsigned int connection, CGRect source), (delegate, state, gstate, rect, window, connection, source))
WK_DELEGATE_WRAPPER(beginTransparencyLayer, (void *delegate, void *state, void *gstate, CGRect rect, CFDictionaryRef info,
    void *layerDelegate), (delegate, state, gstate, rect, info, layerDelegate))
WK_DELEGATE_WRAPPER(endTransparencyLayer, (void *delegate, void *state, void *gstate), (delegate, state, gstate))
WK_DELEGATE_WRAPPER(drawLayer, (void *delegate, void *state, void *gstate, CGRect rect, void *layerDelegate),
    (delegate, state, gstate, rect, layerDelegate))
WK_DELEGATE_WRAPPER(drawLinearGradient, (void *delegate, void *state, void *gstate, CGGradientRef gradient, CGPoint start,
    CGPoint end, unsigned int options), (delegate, state, gstate, gradient, start, end, options))
WK_DELEGATE_WRAPPER(drawRadialGradient, (void *delegate, void *state, void *gstate, CGGradientRef gradient, CGPoint startCenter,
    double startRadius, CGPoint endCenter, double endRadius, unsigned int options),
    (delegate, state, gstate, gradient, startCenter, startRadius, endCenter, endRadius, options))
WK_DELEGATE_WRAPPER(drawImageFromRect, (void *delegate, void *state, void *gstate, CGRect rect, CGImageRef image, CGRect source),
    (delegate, state, gstate, rect, image, source))
#undef WK_DELEGATE_WRAPPER

static intptr_t wk_delegate_operation(void *delegate, void *state, void *gstate, CFStringRef operation, CFDictionaryRef info)
{
    bool writes = operation && (CFEqual(operation, CFSTR("kCGContextClear")) || CFEqual(operation, CFSTR("kCGContextErase")));
    wk_context_delegate_state *delegateState = wk_beginDelegateCallback(delegate, writes);
    intptr_t result = ((intptr_t (*)(void *, void *, void *, CFStringRef, CFDictionaryRef))wk_surfaceImageDrawState()->callbacks[wk_operationCallback])(
        delegate, state, gstate, operation, info);
    pthread_mutex_unlock(&delegateState->lock);
    return result;
}

static void wk_delegate_finalize(void *delegate)
{
    wk_surface_image_draw_state *state = wk_surfaceImageDrawState();
    wk_context_delegate_state *delegateState = wk_contextDelegateState(delegate);
    pthread_mutex_lock(&state->mutex);
    wk_removeSurfaceImageDraws(wk_drawIsInto, delegate);
    while (delegateState->pins)
        pthread_cond_wait(&state->unpinned, &state->mutex);
    pthread_mutex_unlock(&state->mutex);
    ((void (*)(void *))state->callbacks[wk_finalizeCallback])(delegate);
}

static const struct {
    int name;
    void *wrapper;
} wk_delegateWrappers[] = {
    { wk_finalizeCallback, (void *)wk_delegate_finalize },
    { wk_drawLinesCallback, (void *)wk_delegate_drawLines },
    { wk_drawRectsCallback, (void *)wk_delegate_drawRects },
    { wk_drawPathCallback, (void *)wk_delegate_drawPath },
    { wk_drawImageCallback, (void *)wk_delegate_drawImage },
    { wk_drawGlyphsCallback, (void *)wk_delegate_drawGlyphs },
    { wk_drawShadingCallback, (void *)wk_delegate_drawShading },
    { wk_drawImagesCallback, (void *)wk_delegate_drawImages },
    { wk_operationCallback, (void *)wk_delegate_operation },
    { wk_drawWindowContentsCallback, (void *)wk_delegate_drawWindowContents },
    { wk_beginTransparencyLayerCallback, (void *)wk_delegate_beginTransparencyLayer },
    { wk_endTransparencyLayerCallback, (void *)wk_delegate_endTransparencyLayer },
    { wk_drawLayerCallback, (void *)wk_delegate_drawLayer },
    { wk_drawLinearGradientCallback, (void *)wk_delegate_drawLinearGradient },
    { wk_drawRadialGradientCallback, (void *)wk_delegate_drawRadialGradient },
    { wk_drawImageFromRectCallback, (void *)wk_delegate_drawImageFromRect },
};

// Wraps an IOSurface context's delegate's callbacks, once per delegate across every copy of this archive. Called
// with the mutex held.
static void wk_wrapContextDelegate(void *delegate)
{
    if (wk_contextDelegateState(delegate))
        return;
    wk_learnContextDelegateCallbacks(delegate);
    size_t count = sizeof wk_delegateWrappers / sizeof *wk_delegateWrappers;
    CFMutableDataRef storage = CFDataCreateMutable(kCFAllocatorDefault, sizeof(wk_context_delegate_state));
    if (!storage)
        abort();
    CFDataSetLength(storage, sizeof(wk_context_delegate_state));
    wk_context_delegate_state *delegateState = (wk_context_delegate_state *)(void *)CFDataGetMutableBytePtr(storage);
    pthread_mutexattr_t attributes;
    pthread_mutexattr_init(&attributes);
    pthread_mutexattr_settype(&attributes, PTHREAD_MUTEX_RECURSIVE);
    pthread_mutex_init(&delegateState->lock, &attributes);
    pthread_mutexattr_destroy(&attributes);
    objc_setAssociatedObject((id)delegate, wk_contextDelegateStateKey(), (id)(void *)storage, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    CFRelease(storage);
    for (size_t index = 0; index < count; ++index)
        CGContextDelegateSetCallback(delegate, wk_delegateWrappers[index].name, (void (*)(void))wk_delegateWrappers[index].wrapper);
}

// Watches the writes of an IOSurface context whose image is made.
static void wk_watchSurfaceWrites(CGContextRef context)
{
    void *delegate = CGContextGetDelegate(context);
    wk_surface_image_draw_state *state = wk_surfaceImageDrawState();
    pthread_mutex_lock(&state->mutex);
    wk_wrapContextDelegate(delegate);
    atomic_store(&wk_contextDelegateState(delegate)->surface, (const void *)CGIOSurfaceContextGetSurface(context));
    pthread_mutex_unlock(&state->mutex);
}

// CGContextFlush and CGContextSynchronize — DELIBERATE REPLACEMENTS of present 10.9 functions: once an IOSurface
// context's queue has rendered, the records of surface images drawn into it go.
WK_POLYFILL_REPLACES("CoreGraphics", void, CGContextFlush, (CGContextRef context))
{
    WK_ORIGINAL(CGContextFlush)(context);
    wk_forgetDrawsInto(context);
}

WK_POLYFILL_REPLACES("CoreGraphics", void, CGContextSynchronize, (CGContextRef context))
{
    WK_ORIGINAL(CGContextSynchronize)(context);
    wk_forgetDrawsInto(context);
}

// The bytes of an unmasked image whose pixels are 8-bit premultiplied RGB in 32 bits, as its provider holds
// them, or NULL for any other image, which is read through a bitmap.
static CFDataRef wk_copyPremultipliedPixels(CGImageRef image)
{
    CGImageAlphaInfo alpha = CGImageGetAlphaInfo(image);
    CGBitmapInfo order = CGImageGetBitmapInfo(image) & kCGBitmapByteOrderMask;
    if (CGImageGetBitsPerComponent(image) != 8 || CGImageGetBitsPerPixel(image) != 32 || CGImageGetDecode(image) || CGImageGetMask(image)
        || (alpha != kCGImageAlphaPremultipliedFirst && alpha != kCGImageAlphaPremultipliedLast)
        || (order != kCGBitmapByteOrderDefault && order != kCGBitmapByteOrder32Big && order != kCGBitmapByteOrder32Little))
        return NULL;
    CFDataRef data = CGDataProviderCopyData(CGImageGetDataProvider(image));
    if (data && (size_t)CFDataGetLength(data) < CGImageGetBytesPerRow(image) * (CGImageGetHeight(image) - 1) + CGImageGetWidth(image) * 4) {
        CFRelease(data);
        return NULL;
    }
    return data;
}

// The byte offsets of red, green, blue and alpha in a pixel of an image wk_copyPremultipliedPixels reads.
static void wk_premultipliedOffsets(CGImageRef image, int offsets[4])
{
    bool alphaFirst = CGImageGetAlphaInfo(image) == kCGImageAlphaPremultipliedFirst;
    bool little = (CGImageGetBitmapInfo(image) & kCGBitmapByteOrderMask) == kCGBitmapByteOrder32Little;
    // Components in memory order for a big-endian word: alpha first is A R G B, alpha last is R G B A.
    int alphaIndex = alphaFirst ? 0 : 3, redIndex = alphaFirst ? 1 : 0;
    for (int i = 0; i < 3; i++)
        offsets[i] = little ? 3 - (redIndex + i) : redIndex + i;
    offsets[3] = little ? 3 - alphaIndex : alphaIndex;
}

// `image` matched into a bitmap of `colorSpace` at the image's component depth. The bitmap carries alpha
// unless the image is opaque: no alpha channel, no mask and no masking colours. 10.9's CoreGraphics matches
// a premultiplied 8-bit image after unpremultiplying it at 8 bits, which moves dark translucent colours by
// up to 5 levels: a linear-sRGB 41 at alpha 191 lands on sRGB 95 where the colour is 95.63. Such an image is
// matched through the pair's parametric match, and when ColorSync gives none, widened to 16 bits in its own
// colour space, matched there and rounded back to 8 bits, a band of rows at a time.
static CGImageRef wk_createImageMatchedToColorSpace(CGImageRef image, CGColorSpaceRef colorSpace)
{
    size_t width = CGImageGetWidth(image), height = CGImageGetHeight(image);
    CGImageAlphaInfo alpha = CGImageGetAlphaInfo(image);
    bool opaque = (alpha == kCGImageAlphaNone || alpha == kCGImageAlphaNoneSkipFirst || alpha == kCGImageAlphaNoneSkipLast)
        && !CGImageGetMask(image) && !CGImageGetMaskingColors(image);
    bool premultiplied = alpha == kCGImageAlphaPremultipliedFirst || alpha == kCGImageAlphaPremultipliedLast;
    size_t bitsPerComponent;
    CGBitmapInfo bitmapInfo;
    if (CGImageGetBitmapInfo(image) & kCGBitmapFloatComponents) {
        bitsPerComponent = 32;
        bitmapInfo = kCGBitmapFloatComponents | kCGBitmapByteOrder32Host
            | (CGBitmapInfo)(opaque ? kCGImageAlphaNoneSkipLast : kCGImageAlphaPremultipliedLast);
    } else if (CGImageGetBitsPerComponent(image) > 8) {
        bitsPerComponent = 16;
        bitmapInfo = kCGBitmapByteOrder16Host | (CGBitmapInfo)(opaque ? kCGImageAlphaNoneSkipLast : kCGImageAlphaPremultipliedLast);
    } else {
        bitsPerComponent = 8;
        bitmapInfo = kCGBitmapByteOrder32Little | (CGBitmapInfo)(opaque ? kCGImageAlphaNoneSkipFirst : kCGImageAlphaPremultipliedFirst);
    }

    CGColorSpaceRef imageSpace = CGImageGetColorSpace(image);
    if (!premultiplied || bitsPerComponent != 8 || CGColorSpaceGetModel(imageSpace) != kCGColorSpaceModelRGB) {
        CGContextRef bitmap = wk_createBitmapWithImage(image, colorSpace, bitsPerComponent, bitmapInfo);
        if (!bitmap)
            return NULL;
        CGImageRef pixels = CGBitmapContextCreateImage(bitmap);
        CGContextRelease(bitmap);
        if (!pixels)
            return NULL;
        CGImageRef matched = CGImageCreate(width, height, bitsPerComponent, CGImageGetBitsPerPixel(pixels), CGImageGetBytesPerRow(pixels),
            colorSpace, bitmapInfo, CGImageGetDataProvider(pixels), NULL, CGImageGetShouldInterpolate(image), CGImageGetRenderingIntent(image));
        CGImageRelease(pixels);
        return matched;
    }

    CFMutableDataRef pixels = CFDataCreateMutable(kCFAllocatorDefault, 0);
    if (!pixels)
        return NULL;
    CFDataSetLength(pixels, (CFIndex)(width * height * 4));
    uint8_t *out = CFDataGetMutableBytePtr(pixels);
    const wk_rgb_match *match = wk_rgbMatch(imageSpace, colorSpace, CGImageGetRenderingIntent(image));
    CFDataRef source = match ? wk_copyPremultipliedPixels(image) : NULL;
    bool complete = out != NULL;
    if (source && out) {
        int offsets[4];
        wk_premultipliedOffsets(image, offsets);
        wk_matchNarrowRows(match, CFDataGetBytePtr(source), CGImageGetBytesPerRow(image), offsets, out, width * 4, width, height);
    }
    const CGBitmapInfo wideInfo = kCGBitmapByteOrder16Host | (CGBitmapInfo)kCGImageAlphaPremultipliedLast;
    const CGBitmapInfo narrowInfo = kCGBitmapByteOrder32Little | (CGBitmapInfo)kCGImageAlphaPremultipliedFirst;
    static const int narrowOffsets[4] = { 2, 1, 0, 3 };
    size_t bandRows = wk_conversionBandRows(width);
    for (size_t top = 0; !source && complete && top < height; top += bandRows) {
        size_t rows = height - top < bandRows ? height - top : bandRows;
        CGImageRef band = CGImageCreateWithImageInRect(image, CGRectMake(0, top, width, rows));
        CGContextRef wide = band ? wk_createBitmapWithImage(band, imageSpace, match ? 8 : 16, match ? narrowInfo : wideInfo) : NULL;
        CGImageRef wideImage = wide && !match ? wk_createImageOverBitmap(wide) : NULL;
        CGContextRef matched = wideImage ? wk_createBitmapWithImage(wideImage, colorSpace, 16, wideInfo) : NULL;
        if (match && wide)
            wk_matchNarrowRows(match, CGBitmapContextGetData(wide), CGBitmapContextGetBytesPerRow(wide), narrowOffsets, out + top * width * 4, width * 4, width, rows);
        else if (matched)
            wk_roundRowsTo8Bit(CGBitmapContextGetData(matched), CGBitmapContextGetBytesPerRow(matched), out + top * width * 4, width * 4, width, rows);
        complete = match ? wide != NULL : matched != NULL;
        if (matched)
            CGContextRelease(matched);
        if (wideImage)
            CGImageRelease(wideImage);
        if (wide)
            CGContextRelease(wide);
        if (band)
            CGImageRelease(band);
    }
    if (source)
        CFRelease(source);
    wk_releaseRGBMatch(match);
    CGDataProviderRef provider = complete ? CGDataProviderCreateWithCFData(pixels) : NULL;
    CFRelease(pixels);
    if (!provider)
        return NULL;
    CGImageRef matched = CGImageCreate(width, height, 8, 32, width * 4, colorSpace, bitmapInfo, provider, NULL,
        CGImageGetShouldInterpolate(image), CGImageGetRenderingIntent(image));
    CGDataProviderRelease(provider);
    return matched;
}

// The image kept for `colorSpace` in `draws`, a flat array of (colour space, image) pairs, or NULL.
static CGImageRef wk_findImageForColorSpace(CFArrayRef draws, CGColorSpaceRef colorSpace)
{
    CFIndex count = draws ? CFArrayGetCount(draws) : 0;
    for (CFIndex index = 0; index + 1 < count; index += 2) {
        if (WK_SYSTEM(CGColorSpaceEqualToColorSpace)((CGColorSpaceRef)CFArrayGetValueAtIndex(draws, index), colorSpace))
            return (CGImageRef)CFArrayGetValueAtIndex(draws, index + 1);
    }
    return NULL;
}

// The image a context of this colour space draws for `image`, kept on the image as an association. It is
// made outside the lock, and a thread that loses the race to keep one uses the winner's.
static CGImageRef wk_imageForDestinationColorSpace(CGImageRef image, CGColorSpaceRef colorSpace)
{
    id lock = wk_ioSurfaceImageLock();
    objc_sync_enter(lock);
    CGImageRef answer = wk_findImageForColorSpace((CFArrayRef)(void *)objc_getAssociatedObject((id)image, wk_ioSurfaceImageDrawsKey()), colorSpace);
    objc_sync_exit(lock);
    if (answer)
        return answer;

    CGColorSpaceRef imageSpace = CGImageGetColorSpace(image);
    bool matched = imageSpace && !CGImageIsMask(image) && CGColorSpaceGetModel(colorSpace) == kCGColorSpaceModelRGB
        && !WK_SYSTEM(CGColorSpaceEqualToColorSpace)(imageSpace, colorSpace);
    CGImageRef copy = matched ? wk_createImageMatchedToColorSpace(image, colorSpace) : NULL;
    if (!copy)
        copy = CGImageCreateCopy(image);
    if (!copy)
        return NULL;

    objc_sync_enter(lock);
    CFMutableArrayRef draws = (CFMutableArrayRef)(void *)objc_getAssociatedObject((id)image, wk_ioSurfaceImageDrawsKey());
    answer = wk_findImageForColorSpace(draws, colorSpace);
    if (!answer) {
        if (!draws) {
            draws = CFArrayCreateMutable(kCFAllocatorDefault, 0, &kCFTypeArrayCallBacks);
            if (draws) {
                objc_setAssociatedObject((id)image, wk_ioSurfaceImageDrawsKey(), (id)(void *)draws, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                CFRelease(draws);
            }
        }
        if (draws) {
            CFArrayAppendValue(draws, colorSpace);
            CFArrayAppendValue(draws, copy);
            answer = copy;
        }
    }
    objc_sync_exit(lock);
    CGImageRelease(copy);
    return answer;
}

// 10.9's software CoreAnimation renderer draws nothing of an image wider or taller than 16384
// (CA::OGL::SWContext::get, checked in SWContext::bind_image_impl), and CA::CG::IOSurfaceRenderer::acquire
// draws with it when no accelerated renderer is available. A GeForce GTX TITAN Black with a 16384 texture limit
// drew a 40000-wide image correctly. Under the software renderer an oversized image is drawn from the part the clip
// leaves visible, and when that part is itself over the limit, from tiles of it, each within the limit and
// clipped to its own share of the destination.
WK_SYSTEM_FN("OpenGL", int, CGLChoosePixelFormat, (const int *, void **, int *));
WK_SYSTEM_FN("OpenGL", int, CGLDestroyPixelFormat, (void *));
WK_SYSTEM_FN("OpenGL", int, CGLCreateContext, (void *, void *, void **));
WK_SYSTEM_FN("OpenGL", int, CGLDestroyContext, (void *));
extern bool CGContextGetShouldAntialias(CGContextRef);

static bool wk_hasAcceleratedCoreAnimationRenderer_storage;
static pthread_once_t wk_acceleratedCoreAnimationRendererOnce = PTHREAD_ONCE_INIT;
static void wk_build_acceleratedCoreAnimationRenderer(void)
{
    // CA::CG::IOSurfaceRenderer::acquire's sequence, which falls to its SWContext when either step fails. Its static
    // attributes: colour size 32, accelerated, no recovery, offline renderers allowed, 1262.
    static const int acquireAttributes[] = { 8, 32, 73, 72, 96, 1262, 0 };
    void *pixelFormat = NULL;
    int formats = 0;
    if (!WK_SYSTEM(CGLChoosePixelFormat)(acquireAttributes, &pixelFormat, &formats) && pixelFormat) {
        void *glContext = NULL;
        if (formats > 0 && !WK_SYSTEM(CGLCreateContext)(pixelFormat, NULL, &glContext) && glContext) {
            wk_hasAcceleratedCoreAnimationRenderer_storage = true;
            WK_SYSTEM(CGLDestroyContext)(glContext);
        }
        WK_SYSTEM(CGLDestroyPixelFormat)(pixelFormat);
    }
}

static bool wk_hasAcceleratedCoreAnimationRenderer(void)
{
    pthread_once(&wk_acceleratedCoreAnimationRendererOnce, wk_build_acceleratedCoreAnimationRenderer);
    return wk_hasAcceleratedCoreAnimationRenderer_storage;
}

size_t wk_coreAnimationTextureLimit(void)
{
    return wk_hasAcceleratedCoreAnimationRenderer() ? 0 : 16384;
}

static bool wk_drawOversizedImageInIOSurface(CGContextRef, CGRect, CGImageRef);
static bool wk_drawVisibleSurfaceRowsMatched(CGContextRef, CGRect, CGImageRef, CGColorSpaceRef);

// Direct IOSurface contexts and asynchronous CA layer contexts share this renderer delegate.
extern CGContextRef CGIOSurfaceContextCreate(IOSurfaceRef, size_t, size_t, size_t, size_t, CGColorSpaceRef, CGBitmapInfo);
WK_SYSTEM_FN("IOSurface", IOSurfaceRef, IOSurfaceCreate, (CFDictionaryRef));
WK_SYSTEM_CONST("IOSurface", CFStringRef, kIOSurfaceWidth);
WK_SYSTEM_CONST("IOSurface", CFStringRef, kIOSurfaceHeight);
WK_SYSTEM_CONST("IOSurface", CFStringRef, kIOSurfaceBytesPerElement);
static const void *wk_coreAnimationIOSurfaceDelegateVTable;

static const void *wk_contextDelegateVTable(CGContextRef context)
{
    void *delegate = context ? CGContextGetDelegate(context) : NULL;
    void *info = delegate ? CGContextDelegateGetInfo(delegate) : NULL;
    return info ? *(const void **)info : NULL;
}

static void wk_learnIOSurfaceDelegate(void)
{
    int one = 1, pixelBytes = 4;
    CFNumberRef dimension = CFNumberCreate(NULL, kCFNumberIntType, &one);
    CFNumberRef bytes = CFNumberCreate(NULL, kCFNumberIntType, &pixelBytes);
    const void *keys[] = {
        WK_SYSTEM(kIOSurfaceWidth),
        WK_SYSTEM(kIOSurfaceHeight),
        WK_SYSTEM(kIOSurfaceBytesPerElement),
    };
    const void *values[] = { dimension, dimension, bytes };
    CFDictionaryRef properties = CFDictionaryCreate(NULL, keys, values, 3,
        &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    IOSurfaceRef surface = WK_SYSTEM(IOSurfaceCreate)(properties);
    CFRelease(properties);
    CFRelease(bytes);
    CFRelease(dimension);
    if (!surface)
        return;
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGIOSurfaceContextCreate(surface, 1, 1, 8, 32, space,
        kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    wk_coreAnimationIOSurfaceDelegateVTable = wk_contextDelegateVTable(context);
    if (context)
        CGContextRelease(context);
    CGColorSpaceRelease(space);
    CFRelease(surface);
}

bool wk_drawsThroughCoreAnimationIOSurface(CGContextRef context)
{
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    pthread_once(&once, wk_learnIOSurfaceDelegate);
    return wk_coreAnimationIOSurfaceDelegateVTable
        && wk_contextDelegateVTable(context) == wk_coreAnimationIOSurfaceDelegateVTable;
}

// An 8-bit bitmap context of another RGB colour space than a premultiplied 8-bit RGB image draws the image's
// per-space image, as an IOSurface context does. 10.9's bitmap route unpremultiplies at 8 bits and matches
// through an 8-bit table, which lands opaque levels up to 0.55 of a level from exact -- sRGB 7 becomes
// linear-sRGB 0 where it is 0.54 -- and translucent ones up to 5 levels away.
static bool wk_matchesBitmapDraw(CGContextRef context, CGImageRef image, CGColorSpaceRef *contextSpace)
{
    if (WK_SYSTEM(CGContextGetType)(context) != WK_CG_CONTEXT_TYPE_BITMAP || CGBitmapContextGetBitsPerComponent(context) != 8
        || (CGBitmapContextGetBitmapInfo(context) & kCGBitmapFloatComponents))
        return false;
    CGColorSpaceRef destination = CGBitmapContextGetColorSpace(context);
    CGColorSpaceRef source = CGImageGetColorSpace(image);
    CGImageAlphaInfo alpha = CGImageGetAlphaInfo(image);
    if (!destination || !source || CGImageIsMask(image) || CGImageGetBitsPerComponent(image) != 8 || CGImageGetBitsPerPixel(image) != 32
        || (alpha != kCGImageAlphaPremultipliedFirst && alpha != kCGImageAlphaPremultipliedLast)
        || CGColorSpaceGetModel(destination) != kCGColorSpaceModelRGB || CGColorSpaceGetModel(source) != kCGColorSpaceModelRGB
        || WK_SYSTEM(CGColorSpaceEqualToColorSpace)(source, destination))
        return false;
    *contextSpace = destination;
    return true;
}

WK_POLYFILL_REPLACES("CoreGraphics", void, CGContextDrawImage, (CGContextRef context, CGRect rect, CGImageRef image))
{
    wk_blend_read_back readBack;
    if (wk_blendReadBackBegin(context, &readBack)) {
        CGContextDrawImage(readBack.target, rect, image);
        wk_blendReadBackEnd(&readBack);
        return;
    }
    CGColorSpaceRef bitmapSpace = NULL;
    if (context && image && wk_drawsThroughCoreAnimationIOSurface(context)) {
        CGColorSpaceRef colorSpace = CGContextGetColorSpace(context);
        bool fromSurface = colorSpace && wk_drawsFromItsSurface(image, colorSpace);
        if (colorSpace && !fromSurface && wk_drawVisibleSurfaceRowsMatched(context, rect, image, colorSpace))
            return;
        CGImageRef copy = colorSpace && !fromSurface ? wk_imageForDestinationColorSpace(image, colorSpace) : NULL;
        CGImageRef drawn = copy ? copy : image;
        if (!wk_drawOversizedImageInIOSurface(context, rect, drawn))
            WK_ORIGINAL(CGContextDrawImage)(context, rect, drawn);
        if (fromSurface)
            wk_recordSurfaceImageDraw(image, context);
    } else if (context && image && wk_matchesBitmapDraw(context, image, &bitmapSpace)) {
        CGImageRef copy = wk_imageForDestinationColorSpace(image, bitmapSpace);
        WK_ORIGINAL(CGContextDrawImage)(context, rect, copy ? copy : image);
    } else
        WK_ORIGINAL(CGContextDrawImage)(context, rect, image);
}

// CGContextClipToRect and CGContextClipToRects — DELIBERATE REPLACEMENTS of present 10.9 functions, for
// IOSurface contexts. 10.9 draws those through CoreAnimation, which drops a clip whose device-space extent
// is too large to rasterize: measured on this OS, a 40-unit-wide rect clips at a height of 2e9 and is
// ignored at 2e12 or at FloatRect::infiniteRect()'s FLT_MAX, while CGContextGetClipBoundingBox reports
// the clip applied. The clip is an intersection with the current one, so each rect is first intersected
// with the current clip's bounding box, widened along each user axis by as many units as span wk_clipReach
// device units along it. That bounds every side to about twice the reach in device space, under any scale,
// rotation or shear, well inside what CoreAnimation rasterizes, and leaves the clip unchanged as far past the
// drawable as any content can cast a ring or a shadow into it. An axis the transform collapses keeps the box.
static const CGFloat wk_clipReach = 5e8;

static bool wk_boundsClipToContext(CGContextRef context)
{
    return context && wk_drawsThroughCoreAnimationIOSurface(context);
}

static CGRect wk_clipRectWithinClip(CGContextRef context, CGRect rect)
{
    CGRect clip = CGContextGetClipBoundingBox(context);
    CGAffineTransform toDevice = CGContextGetUserSpaceToDeviceSpaceTransform(context);
    CGFloat xLength = hypot(toDevice.a, toDevice.b), yLength = hypot(toDevice.c, toDevice.d);
    if (!CGRectIsNull(clip))
        clip = CGRectInset(clip, xLength > 0 ? -wk_clipReach / xLength : 0, yLength > 0 ? -wk_clipReach / yLength : 0);
    CGRect bounded = CGRectIntersection(CGRectStandardize(rect), clip);
    return CGRectIsNull(bounded) ? CGRectZero : bounded;
}

WK_POLYFILL_REPLACES("CoreGraphics", void, CGContextClipToRect, (CGContextRef context, CGRect rect))
{
    if (wk_boundsClipToContext(context))
        rect = wk_clipRectWithinClip(context, rect);
    WK_ORIGINAL(CGContextClipToRect)(context, rect);
}

WK_POLYFILL_REPLACES("CoreGraphics", void, CGContextClipToRects, (CGContextRef context, const CGRect *rects, size_t count))
{
    if (!wk_boundsClipToContext(context) || !rects || !count) {
        WK_ORIGINAL(CGContextClipToRects)(context, rects, count);
        return;
    }
    CGRect *bounded = (CGRect *)malloc(count * sizeof(CGRect));
    if (!bounded)
        abort();
    for (size_t i = 0; i < count; ++i)
        bounded[i] = wk_clipRectWithinClip(context, rects[i]);
    WK_ORIGINAL(CGContextClipToRects)(context, bounded, count);
    free(bounded);
}

// Image pixels run with the rect's x, and the image's first row lies along the rect's maxY edge.
static void wk_drawImagePart(CGContextRef context, CGRect rect, CGImageRef image, double left, double top, double right, double bottom)
{
    double pixelsPerUnitX = CGImageGetWidth(image) / rect.size.width;
    double pixelsPerUnitY = CGImageGetHeight(image) / rect.size.height;
    CGImageRef part = CGImageCreateWithImageInRect(image, CGRectMake(left, top, right - left, bottom - top));
    if (!part)
        return;
    CGRect partRect = CGRectMake(CGRectGetMinX(rect) + left / pixelsPerUnitX, CGRectGetMaxY(rect) - bottom / pixelsPerUnitY,
        (right - left) / pixelsPerUnitX, (bottom - top) / pixelsPerUnitY);
    WK_ORIGINAL(CGContextDrawImage)(context, partRect, part);
    CGImageRelease(part);
}

// The part of `rect` an image drawn into it can show through the clip, and the device pixels per image pixel along the
// tighter axis; false when no part can. A style -- a shadow, a focus ring -- paints around what it is drawn with, so the
// part that matters is the one whose styled output meets the clip. CGStyleGetDrawBoundingBox outsets a base-space rect
// by the style's reach, the same distance on every side, which is also the farthest a source pixel outside the clip can
// paint into it.
static bool wk_visibleImageRect(CGContextRef context, CGRect rect, CGImageRef image, CGRect *visible, double *devicePerPixel)
{
    CGAffineTransform ctm = CGContextGetCTM(context);
    CGRect clip = CGContextGetClipBoundingBox(context);
    CGStyleRef style = CGContextGetStyle(context);
    if (style) {
        CGRect reach = CGStyleGetDrawBoundingBox(style, CGRectApplyAffineTransform(clip, ctm));
        if (!CGRectIsNull(reach) && !CGRectIsInfinite(reach))
            clip = CGRectApplyAffineTransform(reach, CGAffineTransformInvert(ctm));
    }
    *visible = CGRectIntersection(rect, clip);
    if (CGRectIsNull(*visible) || CGRectIsEmpty(*visible))
        return false;
    double pixelsPerUnitX = CGImageGetWidth(image) / rect.size.width, pixelsPerUnitY = CGImageGetHeight(image) / rect.size.height;
    *devicePerPixel = fmin(hypot(ctm.a, ctm.b) / pixelsPerUnitX, hypot(ctm.c, ctm.d) / pixelsPerUnitY);
    return true;
}

// The image pixels behind `visible`, `margin` more on every side within the image, as left, top, right and bottom.
static void wk_visibleImagePixels(CGRect rect, CGImageRef image, CGRect visible, double margin, double pixels[4])
{
    double width = CGImageGetWidth(image), height = CGImageGetHeight(image);
    double pixelsPerUnitX = width / rect.size.width, pixelsPerUnitY = height / rect.size.height;
    pixels[0] = fmax(floor((CGRectGetMinX(visible) - CGRectGetMinX(rect)) * pixelsPerUnitX) - margin, 0);
    pixels[1] = fmax(floor((CGRectGetMaxY(rect) - CGRectGetMaxY(visible)) * pixelsPerUnitY) - margin, 0);
    pixels[2] = fmin(ceil((CGRectGetMaxX(visible) - CGRectGetMinX(rect)) * pixelsPerUnitX) + margin, width);
    pixels[3] = fmin(ceil((CGRectGetMaxY(rect) - CGRectGetMinY(visible)) * pixelsPerUnitY) + margin, height);
}

// Answers whether the draw was made here; false leaves it to 10.9, which draws an image within the limit.
static bool wk_drawOversizedImageInIOSurface(CGContextRef context, CGRect rect, CGImageRef image)
{
    size_t limit = wk_coreAnimationTextureLimit();
    size_t width = CGImageGetWidth(image), height = CGImageGetHeight(image);
    if (!limit || (width <= limit && height <= limit))
        return false;
    if (CGImageIsMask(image) || !(rect.size.width > 0) || !(rect.size.height > 0))
        return false;

    CGRect visible;
    double devicePerPixel;
    if (!wk_visibleImageRect(context, rect, image, &visible, &devicePerPixel))
        return true;

    // The source pixels a filter reads beyond a part's edge: a couple, widened by how far the draw shrinks. A
    // tile's core still has to cover a destination pixel, which bounds the margin on either side of it.
    double pixelsPerUnitX = width / rect.size.width, pixelsPerUnitY = height / rect.size.height;
    double pixelsPerDevicePixel = ceil(1 / fmin(devicePerPixel, 1));
    double margin = fmax(fmin(ceil(2 / fmin(devicePerPixel, 1)) + 2, floor((limit - pixelsPerDevicePixel) / 2)), 0);

    double pixels[4];
    wk_visibleImagePixels(rect, image, visible, margin, pixels);
    double left = pixels[0], top = pixels[1], right = pixels[2], bottom = pixels[3];
    if (right <= left || bottom <= top)
        return true;
    if (right - left <= limit && bottom - top <= limit) {
        wk_drawImagePart(context, rect, image, left, top, right, bottom);
        return true;
    }

    // Tiles meet along image pixel boundaries. Each is clipped, without antialiasing, to its share of the
    // destination -- extended past the rect on the part's outer sides -- so every destination pixel is
    // painted by exactly one tile, and each tile carries the neighbours its filter reads. The tiles paint
    // into one transparency layer, so the context's alpha, blend mode and shadow apply to the image once.
    double core = limit - 2 * margin;
    bool antialias = CGContextGetShouldAntialias(context);
    CGContextBeginTransparencyLayerWithRect(context, visible, NULL);
    for (double rowStart = top; rowStart < bottom; rowStart += core) {
        double rowEnd = fmin(rowStart + core, bottom);
        double clipTop = rowStart == top ? CGRectGetMaxY(rect) + rect.size.height : CGRectGetMaxY(rect) - rowStart / pixelsPerUnitY;
        double clipBottom = rowEnd == bottom ? CGRectGetMinY(rect) - rect.size.height : CGRectGetMaxY(rect) - rowEnd / pixelsPerUnitY;
        for (double columnStart = left; columnStart < right; columnStart += core) {
            double columnEnd = fmin(columnStart + core, right);
            double clipLeft = columnStart == left ? CGRectGetMinX(rect) - rect.size.width : CGRectGetMinX(rect) + columnStart / pixelsPerUnitX;
            double clipRight = columnEnd == right ? CGRectGetMaxX(rect) + rect.size.width : CGRectGetMinX(rect) + columnEnd / pixelsPerUnitX;
            CGContextSaveGState(context);
            CGContextSetShouldAntialias(context, false);
            CGContextClipToRect(context, CGRectMake(clipLeft, clipBottom, clipRight - clipLeft, clipTop - clipBottom));
            CGContextSetShouldAntialias(context, antialias);
            wk_drawImagePart(context, rect, image, fmax(columnStart - margin, 0), fmax(rowStart - margin, 0),
                fmin(columnEnd + margin, width), fmin(rowEnd + margin, height));
            CGContextRestoreGState(context);
        }
    }
    CGContextEndTransparencyLayer(context);
    return true;
}

static void wk_freeRowBytes(void *info, const void *data, size_t size)
{
    (void)info;
    (void)size;
    free((void *)data);
}

// Answers whether the draw was made here: under the software renderer, the part of a marked image the clip can show,
// drawn by QuartzCore into a surface of the image's own colour space and matched from there into `colorSpace` as a
// whole image would be. False leaves the draw to the per-space image.
static bool wk_drawVisibleSurfaceRowsMatched(CGContextRef context, CGRect rect, CGImageRef image, CGColorSpaceRef colorSpace)
{
    if (wk_hasAcceleratedCoreAnimationRenderer() || !objc_getAssociatedObject((id)image, wk_surfaceContextImageKey())
        || CGImageIsMask(image) || !(rect.size.width > 0) || !(rect.size.height > 0))
        return false;
    CGColorSpaceRef imageSpace = CGImageGetColorSpace(image);
    CGImageAlphaInfo alpha = CGImageGetAlphaInfo(image);
    if (!imageSpace || CGImageGetBitsPerComponent(image) != 8 || CGImageGetBitsPerPixel(image) != 32 || CGImageGetDecode(image)
        || (alpha != kCGImageAlphaPremultipliedFirst && alpha != kCGImageAlphaPremultipliedLast)
        || !wk_drawsFromItsSurface(image, imageSpace))
        return false;

    CGRect visible;
    double devicePerPixel;
    if (!wk_visibleImageRect(context, rect, image, &visible, &devicePerPixel))
        return true;
    double pixels[4];
    wk_visibleImagePixels(rect, image, visible, ceil(2 / fmin(devicePerPixel, 1)) + 2, pixels);
    int columns = (int)(pixels[2] - pixels[0]), rows = (int)(pixels[3] - pixels[1]), pixelBytes = 4;
    if (columns <= 0 || rows <= 0)
        return true;

    CFNumberRef width = CFNumberCreate(NULL, kCFNumberIntType, &columns);
    CFNumberRef height = CFNumberCreate(NULL, kCFNumberIntType, &rows);
    CFNumberRef bytes = CFNumberCreate(NULL, kCFNumberIntType, &pixelBytes);
    const void *keys[] = { WK_SYSTEM(kIOSurfaceWidth), WK_SYSTEM(kIOSurfaceHeight), WK_SYSTEM(kIOSurfaceBytesPerElement) };
    const void *values[] = { width, height, bytes };
    CFDictionaryRef properties = CFDictionaryCreate(NULL, keys, values, 3, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    IOSurfaceRef surface = WK_SYSTEM(IOSurfaceCreate)(properties);
    CFRelease(properties);
    CFRelease(bytes);
    CFRelease(height);
    CFRelease(width);
    if (!surface)
        return false;
    const CGBitmapInfo partInfo = kCGBitmapByteOrder32Little | (CGBitmapInfo)kCGImageAlphaPremultipliedFirst;
    CGContextRef part = CGIOSurfaceContextCreate(surface, columns, rows, 8, 32, imageSpace, partInfo);
    if (!part) {
        CFRelease(surface);
        return false;
    }
    double imageWidth = CGImageGetWidth(image), imageHeight = CGImageGetHeight(image);
    CGContextSetBlendMode(part, kCGBlendModeCopy);
    CGContextSetInterpolationQuality(part, kCGInterpolationNone);
    CGRect imageRect = CGRectMake(-pixels[0], pixels[3] - imageHeight, imageWidth, imageHeight);
    if (!wk_drawOversizedImageInIOSurface(part, imageRect, image))
        WK_ORIGINAL(CGContextDrawImage)(part, imageRect, image);
    CGContextFlush(part);
    CGContextRelease(part);

    size_t stride = WK_SYSTEM(IOSurfaceGetBytesPerRow)(surface);
    uint8_t *copied = malloc((size_t)columns * rows * 4);
    if (!copied)
        abort();
    if (WK_SYSTEM(IOSurfaceLock)(surface, kIOSurfaceLockReadOnly, NULL)) {
        free(copied);
        CFRelease(surface);
        return false;
    }
    const uint8_t *base = (const uint8_t *)WK_SYSTEM(IOSurfaceGetBaseAddress)(surface);
    for (int row = 0; row < rows; row++)
        memcpy(copied + (size_t)row * columns * 4, base + row * stride, (size_t)columns * 4);
    WK_SYSTEM(IOSurfaceUnlock)(surface, kIOSurfaceLockReadOnly, NULL);
    CFRelease(surface);

    CGDataProviderRef provider = CGDataProviderCreateWithData(NULL, copied, (size_t)columns * rows * 4, wk_freeRowBytes);
    if (!provider) {
        free(copied);
        return false;
    }
    CGImageRef partImage = CGImageCreate(columns, rows, 8, 32, (size_t)columns * 4, imageSpace, partInfo, provider, NULL,
        CGImageGetShouldInterpolate(image), CGImageGetRenderingIntent(image));
    CGDataProviderRelease(provider);
    CGImageRef matched = partImage ? wk_createImageMatchedToColorSpace(partImage, colorSpace) : NULL;
    if (partImage)
        CGImageRelease(partImage);
    if (!matched)
        return false;
    double pixelsPerUnitX = imageWidth / rect.size.width, pixelsPerUnitY = imageHeight / rect.size.height;
    CGRect partRect = CGRectMake(CGRectGetMinX(rect) + pixels[0] / pixelsPerUnitX, CGRectGetMaxY(rect) - pixels[3] / pixelsPerUnitY,
        columns / pixelsPerUnitX, rows / pixelsPerUnitY);
    if (!wk_drawOversizedImageInIOSurface(context, partRect, matched))
        WK_ORIGINAL(CGContextDrawImage)(context, partRect, matched);
    CGImageRelease(matched);
    return true;
}

// CGContextDrawTiledImage and the pattern setters below draw a private copy of the pixels of a
// premultiplied image QuartzCore colour-matches. 10.9's software colour match
// (CA::OGL::SW::tex_color_match) unpremultiplies each sampled 8-bit pixel by its alpha to index a colour
// cube, and only when the alpha is not 255. At alpha 0 the reciprocal is +inf and the Newton step
// 0 * inf is NaN, which cvttss2si turns into INT_MIN, and the cube is read far out of bounds; any
// nonzero alpha stays in range through the cube's own upper clamp.
// So the dangerous pixel is one whose alpha samples to 0 (8-bit alpha 0, or a 16-bit alpha below
// 0x0100) with a colour that does not. The CGContextDrawImage replacement above escapes this: its
// per-colour-space image takes a route that never colour-matches. Tile and pattern draws use that image,
// which is unmatched by QuartzCore whenever it is in the destination's colour space.
//
// The image drawn has a direct provider that reads the source image's bytes when CoreGraphics asks for a
// range, through an access session, and cleans them in CoreGraphics' own buffer before answering, so each
// pixel CoreGraphics receives is cleaned from one read and every draw reads the backing as it is then.
// 10.9 asks for whole rows; a pixel a request holds only part of is read whole, and kept for the request
// that asks for the rest of it.
//
// Every premultiplied integer layout that reaches the colour match is copied: 8- and 16-bit-per-
// component colour-plus-alpha and grey-plus-alpha, alpha first or last, in every byte order, and an
// identity decode array (every pair {0, 1}), which 10.9 stores as none. Any other decode takes a route
// that does not index the cube with the stored alpha. A non-premultiplied image, a float image (32-bit
// float does not reach this index, and 10.9 cannot build a half-float CGImage), a mask, and a
// non-identity decode pass through untouched.

typedef struct {
    size_t pixelBytes;       // 2, 4 or 8
    size_t alphaByteOffset;  // first byte of the alpha component within a pixel
    size_t alphaByteCount;   // 1 or 2
    bool little;             // for a 16-bit alpha, the component's byte order
} wk_premultiplied_desc;

// Whether a decode array maps every component onto itself. 10.9 keeps two values per component of an
// image, alpha included.
static bool wk_identityDecode(const CGFloat *decode, size_t components)
{
    for (size_t i = 0; i < 2 * components; i += 2) {
        if (decode[i] != 0 || decode[i + 1] != 1)
            return false;
    }
    return true;
}

// Whether `image` is a premultiplied integer layout the colour cube can index out of bounds, and where
// its alpha sits in each stored pixel.
static bool wk_premultipliedDescribe(CGImageRef image, wk_premultiplied_desc *desc)
{
    if (CGImageIsMask(image))
        return false;
    CGBitmapInfo info = CGImageGetBitmapInfo(image);
    if (info & kCGBitmapFloatComponents)
        return false;
    CGImageAlphaInfo alpha = CGImageGetAlphaInfo(image);
    if (alpha != kCGImageAlphaPremultipliedFirst && alpha != kCGImageAlphaPremultipliedLast)
        return false;
    bool first = alpha == kCGImageAlphaPremultipliedFirst;
    size_t bpc = CGImageGetBitsPerComponent(image);
    size_t bpp = CGImageGetBitsPerPixel(image);
    if (bpc != 8 && bpc != 16)
        return false;
    if (bpp != bpc * 2 && bpp != bpc * 4)
        return false;   // grey+alpha (two components) or colour+alpha (four)
    size_t components = bpp / bpc;
    size_t componentBytes = bpc / 8;

    const CGFloat *decode = CGImageGetDecode(image);
    if (decode) {
        CGColorSpaceRef space = CGImageGetColorSpace(image);
        if (!space || CGColorSpaceGetNumberOfComponents(space) + 1 != components)
            return false;
        if (!wk_identityDecode(decode, components))
            return false;
    }

    size_t alphaComponent = first ? 0 : components - 1;
    CGBitmapInfo order = info & kCGBitmapByteOrderMask;
    desc->pixelBytes = bpp / 8;
    desc->alphaByteCount = componentBytes;
    if (componentBytes == 1) {
        // A four-byte pixel is one 32-bit word, reversed by 32Little. A two-byte pixel is reversed by
        // 16Little, and tagged 32Little it carries its alpha in the second byte, named first or last.
        if (desc->pixelBytes == 4)
            desc->alphaByteOffset = order == kCGBitmapByteOrder32Little ? 3 - alphaComponent : alphaComponent;
        else if (order == kCGBitmapByteOrder32Little)
            desc->alphaByteOffset = 1;
        else
            desc->alphaByteOffset = order == kCGBitmapByteOrder16Little ? 1 - alphaComponent : alphaComponent;
        desc->little = false;
    } else {
        // 16-bit components: 16Little stores each one little-endian in place; 32Little reverses each
        // 32-bit word, which swaps the two components in it and stores them little-endian; every other
        // order stores them big-endian in place.
        size_t stored = order == kCGBitmapByteOrder32Little ? alphaComponent ^ 1 : alphaComponent;
        desc->alphaByteOffset = stored * 2;
        desc->little = order == kCGBitmapByteOrder16Little || order == kCGBitmapByteOrder32Little;
    }
    return true;
}

static uint16_t wk_read16(const uint8_t *p, bool little)
{
    return little ? (uint16_t)(p[0] | (p[1] << 8)) : (uint16_t)((p[0] << 8) | p[1]);
}

static bool wk_pixelSamplesToAlphaZero(const uint8_t *pixel, const wk_premultiplied_desc *desc)
{
    if (desc->alphaByteCount == 1)
        return pixel[desc->alphaByteOffset] == 0;
    return wk_read16(pixel + desc->alphaByteOffset, desc->little) < 0x100;
}

// Zero the colour bytes of `pixel` when its alpha samples to 0.
static void wk_cleanPixel(uint8_t *pixel, const wk_premultiplied_desc *desc)
{
    if (!wk_pixelSamplesToAlphaZero(pixel, desc))
        return;
    for (size_t b = 0; b < desc->pixelBytes; b++) {
        if (b < desc->alphaByteOffset || b >= desc->alphaByteOffset + desc->alphaByteCount)
            pixel[b] = 0;
    }
}

// The access-session SPI is the reader CGDataProviderCopyData uses on 10.9.
WK_SYSTEM_FN("CoreGraphics", void *, CGAccessSessionCreate, (CGDataProviderRef));
WK_SYSTEM_FN("CoreGraphics", off_t, CGAccessSessionSkipForward, (void *, off_t));
WK_SYSTEM_FN("CoreGraphics", size_t, CGAccessSessionGetBytes, (void *, void *, size_t));
WK_SYSTEM_FN("CoreGraphics", void, CGAccessSessionRelease, (void *));

typedef struct {
    CGDataProviderRef source;
    size_t width;
    size_t height;
    size_t bytesPerRow;
    size_t length;           // height * bytesPerRow
    size_t required;         // through the last pixel of the last row
    wk_premultiplied_desc layout;
    pthread_mutex_t lock;
    bool haveKept;
    size_t keptStart;
    uint8_t kept[8];
} wk_premultiplied_provider;

// Reads up to `count` source bytes at `position`, answering how many it read.
static size_t wk_premultipliedReadSource(CGDataProviderRef source, uint8_t *out, size_t position, size_t count)
{
    void *session = WK_SYSTEM(CGAccessSessionCreate)(source);
    if (!session)
        return 0;
    size_t copied = 0;
    if ((size_t)WK_SYSTEM(CGAccessSessionSkipForward)(session, (off_t)position) == position) {
        while (copied < count) {
            size_t read = WK_SYSTEM(CGAccessSessionGetBytes)(session, out + copied, count - copied);
            if (!read)
                break;
            copied += read;
        }
    }
    WK_SYSTEM(CGAccessSessionRelease)(session);
    return copied;
}

static size_t wk_premultipliedGetBytesAtPosition(void *info, void *buffer, off_t offset, size_t count)
{
    wk_premultiplied_provider *provider = info;
    if (offset < 0 || (size_t)offset >= provider->length || !count)
        return 0;
    size_t start = (size_t)offset;
    if (count > provider->length - start)
        count = provider->length - start;
    size_t end = start + count;
    uint8_t *out = buffer;
    size_t read = wk_premultipliedReadSource(provider->source, out, start, count);
    if (read < count) {
        // Only the padding after the last row's pixels may be missing from the source.
        if (start + read < provider->required)
            return 0;
        memset(out + read, 0, count - read);
    }

    size_t pixelBytes = provider->layout.pixelBytes;
    pthread_mutex_lock(&provider->lock);
    for (size_t row = start / provider->bytesPerRow; row < provider->height; row++) {
        size_t rowStart = row * provider->bytesPerRow;
        if (rowStart >= end)
            break;
        size_t pixelsEnd = rowStart + provider->width * pixelBytes;
        size_t pixel = start > rowStart ? rowStart + (start - rowStart) / pixelBytes * pixelBytes : rowStart;
        for (; pixel < pixelsEnd && pixel < end; pixel += pixelBytes) {
            if (pixel >= start && pixel + pixelBytes <= end) {
                wk_cleanPixel(out + (pixel - start), &provider->layout);
                continue;
            }
            uint8_t whole[8];
            if (provider->haveKept && provider->keptStart == pixel)
                memcpy(whole, provider->kept, pixelBytes);
            else {
                if (wk_premultipliedReadSource(provider->source, whole, pixel, pixelBytes) < pixelBytes) {
                    pthread_mutex_unlock(&provider->lock);
                    return 0;
                }
                wk_cleanPixel(whole, &provider->layout);
                memcpy(provider->kept, whole, pixelBytes);
                provider->keptStart = pixel;
                provider->haveKept = true;
            }
            size_t from = pixel > start ? pixel : start;
            size_t to = pixel + pixelBytes < end ? pixel + pixelBytes : end;
            memcpy(out + (from - start), whole + (from - pixel), to - from);
        }
    }
    pthread_mutex_unlock(&provider->lock);
    return count;
}

static void wk_premultipliedReleaseProvider(void *info)
{
    wk_premultiplied_provider *provider = info;
    CGDataProviderRelease(provider->source);
    pthread_mutex_destroy(&provider->lock);
    free(provider);
}

static CGImageRef wk_premultipliedImage(CGImageRef image)
{
    wk_premultiplied_desc desc;
    if (!wk_premultipliedDescribe(image, &desc))
        return (CGImageRef)CGImageRetain(image);

    size_t width = CGImageGetWidth(image), height = CGImageGetHeight(image), stride = CGImageGetBytesPerRow(image);
    if (!height || !stride || width > SIZE_MAX / desc.pixelBytes || width * desc.pixelBytes > stride || height > INT64_MAX / stride)
        return NULL;
    wk_premultiplied_provider *info = calloc(1, sizeof(*info));
    if (!info)
        return NULL;
    info->source = CGDataProviderRetain(CGImageGetDataProvider(image));
    info->width = width;
    info->height = height;
    info->bytesPerRow = stride;
    info->length = height * stride;
    info->required = (height - 1) * stride + width * desc.pixelBytes;
    info->layout = desc;
    pthread_mutex_init(&info->lock, NULL);
    const CGDataProviderDirectCallbacks callbacks = {
        0, NULL, NULL, wk_premultipliedGetBytesAtPosition, wk_premultipliedReleaseProvider
    };
    CGDataProviderRef provider = CGDataProviderCreateDirect(info, (off_t)info->length, &callbacks);
    if (!provider) {
        wk_premultipliedReleaseProvider(info);
        return NULL;
    }
    CGImageRef result = CGImageCreate(width, height, CGImageGetBitsPerComponent(image),
        CGImageGetBitsPerPixel(image), CGImageGetBytesPerRow(image), CGImageGetColorSpace(image), CGImageGetBitmapInfo(image),
        provider, CGImageGetDecode(image), CGImageGetShouldInterpolate(image), CGImageGetRenderingIntent(image));
    CGDataProviderRelease(provider);
    return result;
}

// Tile and pattern draws share the destination-specific image cache with direct draws.
static CGImageRef wk_copyImageForIOSurfacePattern(CGContextRef context, CGImageRef image)
{
    CGColorSpaceRef destination = CGContextGetColorSpace(context);
    CGImageRef copy = destination ? wk_imageForDestinationColorSpace(image, destination) : NULL;
    if (!copy)
        return NULL;
    CGColorSpaceRef source = CGImageGetColorSpace(copy);
    if (source && WK_SYSTEM(CGColorSpaceEqualToColorSpace)(source, destination))
        return CGImageRetain(copy);
    return wk_premultipliedImage(copy);
}

WK_POLYFILL_REPLACES("CoreGraphics", void, CGContextDrawTiledImage, (CGContextRef context, CGRect rect, CGImageRef image))
{
    wk_blend_read_back readBack;
    if (wk_blendReadBackBegin(context, &readBack)) {
        CGContextDrawTiledImage(readBack.target, rect, image);
        wk_blendReadBackEnd(&readBack);
        return;
    }
    CGImageRef drawn = NULL;
    if (context && image) {
        if (wk_drawsThroughCoreAnimationIOSurface(context))
            drawn = wk_copyImageForIOSurfacePattern(context, image);
    }
    WK_ORIGINAL(CGContextDrawTiledImage)(context, rect, drawn ? drawn : image);
    if (drawn)
        CGImageRelease(drawn);
}

extern CGPatternRef CGPatternCreateWithImage2(CGImageRef, CGAffineTransform, CGPatternTiling);
extern CGImageRef CGPatternGetImage(CGPatternRef);
extern CGAffineTransform CGPatternGetMatrix(CGPatternRef);
extern CGPatternTiling CGPatternGetTiling(CGPatternRef);

// Image patterns use the same IOSurface provider as direct image draws, retaining the pattern transform
// and tiling mode.
static bool wk_cleanedPattern(CGContextRef context, CGPatternRef pattern, CGPatternRef *replacement)
{
    *replacement = NULL;
    CGImageRef image = pattern ? CGPatternGetImage(pattern) : NULL;
    if (!context || !image)
        return false;
    if (!wk_drawsThroughCoreAnimationIOSurface(context))
        return false;
    CGImageRef cleaned = wk_copyImageForIOSurfacePattern(context, image);
    if (cleaned) {
        *replacement = CGPatternCreateWithImage2(cleaned, CGPatternGetMatrix(pattern), CGPatternGetTiling(pattern));
        CGImageRelease(cleaned);
    }
    return true;
}

// CGContextSetFillPattern, CGContextSetStrokePattern, CGContextSetFillColorWithColor and
// CGContextSetStrokeColorWithColor — DELIBERATE REPLACEMENTS of present 10.9 functions, for image
// patterns set on IOSurface contexts.
WK_POLYFILL_REPLACES("CoreGraphics", void, CGContextSetFillPattern, (CGContextRef context, CGPatternRef pattern, const CGFloat *components))
{
    CGPatternRef replacement;
    if (!wk_cleanedPattern(context, pattern, &replacement)) {
        WK_ORIGINAL(CGContextSetFillPattern)(context, pattern, components);
        return;
    }
    WK_ORIGINAL(CGContextSetFillPattern)(context, replacement, components);
    if (replacement)
        CGPatternRelease(replacement);
}

WK_POLYFILL_REPLACES("CoreGraphics", void, CGContextSetStrokePattern, (CGContextRef context, CGPatternRef pattern, const CGFloat *components))
{
    CGPatternRef replacement;
    if (!wk_cleanedPattern(context, pattern, &replacement)) {
        WK_ORIGINAL(CGContextSetStrokePattern)(context, pattern, components);
        return;
    }
    WK_ORIGINAL(CGContextSetStrokePattern)(context, replacement, components);
    if (replacement)
        CGPatternRelease(replacement);
}

// The pattern colour to set in place of `color`, or NULL to set `color` itself. `*replaced` says whether a
// replacement applies; a replacement that could not be made is NULL with `*replaced` true.
static CGColorRef wk_copyCleanedPatternColor(CGContextRef context, CGColorRef color, bool *replaced)
{
    *replaced = false;
    CGPatternRef pattern = color ? CGColorGetPattern(color) : NULL;
    if (!pattern)
        return NULL;
    CGPatternRef replacement;
    if (!wk_cleanedPattern(context, pattern, &replacement))
        return NULL;
    *replaced = true;
    if (!replacement)
        return NULL;
    CGColorRef result = CGColorCreateWithPattern(CGColorGetColorSpace(color), replacement, CGColorGetComponents(color));
    CGPatternRelease(replacement);
    return result;
}

WK_POLYFILL_REPLACES("CoreGraphics", void, CGContextSetFillColorWithColor, (CGContextRef context, CGColorRef color))
{
    bool replaced;
    CGColorRef replacement = wk_copyCleanedPatternColor(context, color, &replaced);
    WK_ORIGINAL(CGContextSetFillColorWithColor)(context, replaced ? replacement : color);
    if (replacement)
        CGColorRelease(replacement);
}

WK_POLYFILL_REPLACES("CoreGraphics", void, CGContextSetStrokeColorWithColor, (CGContextRef context, CGColorRef color))
{
    bool replaced;
    CGColorRef replacement = wk_copyCleanedPatternColor(context, color, &replaced);
    WK_ORIGINAL(CGContextSetStrokeColorWithColor)(context, replaced ? replacement : color);
    if (replacement)
        CGColorRelease(replacement);
}

// Only a PDF context is tracked (wk_helpers.h): everything else returns before the lock, so a
// screen context's layers cost one type query here and nothing below.
static bool wk_transparencyLayerTracks(CGContextRef context)
{
    return context && WK_SYSTEM(CGContextGetType)(context) == WK_CG_CONTEXT_TYPE_PDF;
}

// The context is retained for as long as an entry exists. Core Graphics requires
// begin and end to balance, but nothing can enforce that a caller does not release a
// context with a layer still open; retaining means the address can never be recycled
// underneath a live entry, so a later context can never inherit a stale "inside a
// layer" answer and have its text silently converted to outlines.
void wk_transparencyLayerBegan(CGContextRef context)
{
    if (!wk_transparencyLayerTracks(context))
        return;
    pthread_mutex_lock(&wk_transparencyLayerLock);
    struct wk_transparency_layer_entry *entry = wk_transparencyLayerHead;
    while (entry && entry->context != context)
        entry = entry->next;
    if (entry) {
        entry->depth++;
        __atomic_fetch_add(&wk_transparencyLayerOpenCount, 1, __ATOMIC_RELEASE);
    } else if ((entry = (struct wk_transparency_layer_entry *)malloc(sizeof(*entry)))) {
        entry->context = CGContextRetain(context);
        entry->depth = 1;
        entry->next = wk_transparencyLayerHead;
        wk_transparencyLayerHead = entry;
        __atomic_fetch_add(&wk_transparencyLayerOpenCount, 1, __ATOMIC_RELEASE);
    }
    pthread_mutex_unlock(&wk_transparencyLayerLock);
}

void wk_transparencyLayerEnded(CGContextRef context)
{
    if (!context || !__atomic_load_n(&wk_transparencyLayerOpenCount, __ATOMIC_ACQUIRE))
        return;
    CGContextRef release = NULL;
    pthread_mutex_lock(&wk_transparencyLayerLock);
    struct wk_transparency_layer_entry **link = &wk_transparencyLayerHead;
    while (*link && (*link)->context != context)
        link = &(*link)->next;
    if (*link) {
        __atomic_fetch_sub(&wk_transparencyLayerOpenCount, 1, __ATOMIC_RELEASE);
        if (--(*link)->depth == 0) {
            struct wk_transparency_layer_entry *closed = *link;
            *link = closed->next;
            release = closed->context;
            free(closed);
        }
    }
    pthread_mutex_unlock(&wk_transparencyLayerLock);
    if (release)
        CGContextRelease(release);
}

bool wk_isInsideTransparencyLayer(CGContextRef context)
{
    if (!__atomic_load_n(&wk_transparencyLayerOpenCount, __ATOMIC_ACQUIRE))
        return false;
    bool inside = false;
    pthread_mutex_lock(&wk_transparencyLayerLock);
    for (struct wk_transparency_layer_entry *entry = wk_transparencyLayerHead; entry; entry = entry->next) {
        if (entry->context == context) {
            inside = true;
            break;
        }
    }
    pthread_mutex_unlock(&wk_transparencyLayerLock);
    return inside;
}

// The transparency layers open on a QuartzCore-rendered context, innermost first. A draw inside an offscreen layer
// has a destination no read-back can reach, so WebKit opens a layer whose contents blend through
// wk_beginBlendingGroupLayer, which opens no offscreen: its draws land on the cleared surface, where read-back
// reaches them, and its result composites with the destination at its end.
typedef enum { wk_layerOffscreen, wk_layerOffscreenUnderReadBack, wk_layerOnSurface } wk_surface_layer_kind;
struct wk_surface_layer {
    CGContextRef context;
    wk_surface_layer_kind kind;
    wk_blend_read_back readBack;
    CGFloat alpha;
    struct wk_surface_layer *next;
};
static struct wk_surface_layer *wk_surfaceLayers;
static int wk_surfaceLayerCount;
extern CGFloat CGContextGetAlpha(CGContextRef);

static bool wk_insideOffscreenSurfaceLayer(CGContextRef context)
{
    if (!__atomic_load_n(&wk_surfaceLayerCount, __ATOMIC_ACQUIRE))
        return false;
    bool inside = false;
    pthread_mutex_lock(&wk_transparencyLayerLock);
    for (struct wk_surface_layer *layer = wk_surfaceLayers; layer && !inside; layer = layer->next)
        inside = layer->context == context && layer->kind != wk_layerOnSurface;
    pthread_mutex_unlock(&wk_transparencyLayerLock);
    return inside;
}

static bool wk_hasSurfaceLayer(CGContextRef context)
{
    if (!__atomic_load_n(&wk_surfaceLayerCount, __ATOMIC_ACQUIRE))
        return false;
    bool has = false;
    pthread_mutex_lock(&wk_transparencyLayerLock);
    for (struct wk_surface_layer *layer = wk_surfaceLayers; layer && !has; layer = layer->next)
        has = layer->context == context;
    pthread_mutex_unlock(&wk_transparencyLayerLock);
    return has;
}

static void wk_pushSurfaceLayer(CGContextRef context, wk_surface_layer_kind kind, const wk_blend_read_back *readBack, CGFloat alpha)
{
    struct wk_surface_layer *layer = malloc(sizeof(*layer));
    if (!layer)
        abort();
    layer->context = (CGContextRef)CGContextRetain(context);
    layer->kind = kind;
    if (readBack)
        layer->readBack = *readBack;
    layer->alpha = alpha;
    pthread_mutex_lock(&wk_transparencyLayerLock);
    layer->next = wk_surfaceLayers;
    wk_surfaceLayers = layer;
    __atomic_fetch_add(&wk_surfaceLayerCount, 1, __ATOMIC_RELEASE);
    pthread_mutex_unlock(&wk_transparencyLayerLock);
}

static struct wk_surface_layer *wk_popSurfaceLayer(CGContextRef context)
{
    struct wk_surface_layer *found = NULL;
    pthread_mutex_lock(&wk_transparencyLayerLock);
    for (struct wk_surface_layer **link = &wk_surfaceLayers; *link; link = &(*link)->next) {
        if ((*link)->context == context) {
            found = *link;
            *link = found->next;
            __atomic_fetch_sub(&wk_surfaceLayerCount, 1, __ATOMIC_RELEASE);
            break;
        }
    }
    pthread_mutex_unlock(&wk_transparencyLayerLock);
    return found;
}

static bool wk_beginReadBack(CGContextRef context, CGBlendMode mode, wk_blend_read_back *readBack);
static void wk_endReadBack(wk_blend_read_back *readBack, CGFloat alpha);
static bool wk_blendModeTakesReadBack(CGBlendMode mode);
static bool wk_dropsStyle(CGStyleRef style);
static bool wk_isFocusRing(CGStyleRef style);

static bool wk_isHSLBlendMode(CGBlendMode);

// 10.9's raster delegate (libRIP) is told by its BeginLayer callback, at offset 0xb8 of the delegate, learned from a bitmap
// context made here; it stacks the transparency layers open on a context at offset 0x58 of its context, the delegate's
// info, and draws into the top one, which the bitmap's data does not hold.
static const void *wk_rasterBeginLayerCallback;

static void wk_learnRasterDelegate(void)
{
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(NULL, 1, 1, 8, 4, space, kCGBitmapByteOrder32Little | (CGBitmapInfo)kCGImageAlphaPremultipliedFirst);
    wk_rasterBeginLayerCallback = *(const void **)((const char *)CGContextGetDelegate(context) + 0xb8);
    CGContextRelease(context);
    CGColorSpaceRelease(space);
}

static bool wk_rasterContextHasOpenLayer(CGContextRef context)
{
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    pthread_once(&once, wk_learnRasterDelegate);
    void *delegate = CGContextGetDelegate(context);
    if (*(const void **)((const char *)delegate + 0xb8) != wk_rasterBeginLayerCallback)
        return true;
    return *(void **)((char *)CGContextDelegateGetInfo(delegate) + 0x58) != NULL;
}

// A bitmap context 10.9's raster delegate draws into directly, 8 bits per component in 32-bit pixels of an RGB colour
// space: 10.9's CoreGraphics composites hue and saturation into one wrong for some orders of a colour's components, so
// draws under the HSL modes composite through read-back as they do on a QuartzCore-rendered surface.
static bool wk_readsBackBitmap(CGContextRef context)
{
    if (!context || WK_SYSTEM(CGContextGetType)(context) != WK_CG_CONTEXT_TYPE_BITMAP)
        return false;
    CGColorSpaceRef space = CGBitmapContextGetColorSpace(context);
    CGBitmapInfo info = CGBitmapContextGetBitmapInfo(context);
    CGImageAlphaInfo alpha = (CGImageAlphaInfo)(info & kCGBitmapAlphaInfoMask);
    CGBitmapInfo order = info & kCGBitmapByteOrderMask;
    return CGBitmapContextGetData(context) && CGBitmapContextGetBitsPerComponent(context) == 8 && CGBitmapContextGetBitsPerPixel(context) == 32
        && space && CGColorSpaceGetModel(space) == kCGColorSpaceModelRGB && !(info & kCGBitmapFloatComponents)
        && (alpha == kCGImageAlphaPremultipliedFirst || alpha == kCGImageAlphaPremultipliedLast
            || alpha == kCGImageAlphaNoneSkipFirst || alpha == kCGImageAlphaNoneSkipLast)
        && (order == kCGBitmapByteOrderDefault || order == kCGBitmapByteOrder32Big || order == kCGBitmapByteOrder32Little)
        && !wk_rasterContextHasOpenLayer(context);
}

extern CGImageRef CGWindowContextCreateImage(CGContextRef);

// A window context 10.9's raster delegate draws into directly: its backing store, which CGWindowContextCreateImage reads.
static bool wk_readsBackWindow(CGContextRef context)
{
    return context && WK_SYSTEM(CGContextGetType)(context) == WK_CG_CONTEXT_TYPE_WINDOW && !wk_rasterContextHasOpenLayer(context);
}

// A bitmap or window whose pixels carry alpha, which a transparency layer's draws land on and read-back recovers; a
// borderless opaque window's backing store skips it.
static bool wk_readsBackLayers(CGContextRef context)
{
    CGImageAlphaInfo alpha = kCGImageAlphaNone;
    if (wk_readsBackBitmap(context))
        alpha = (CGImageAlphaInfo)(CGBitmapContextGetBitmapInfo(context) & kCGBitmapAlphaInfoMask);
    else if (wk_readsBackWindow(context)) {
        CGImageRef backing = CGWindowContextCreateImage(context);
        alpha = CGImageGetAlphaInfo(backing);
        CGImageRelease(backing);
    }
    return alpha == kCGImageAlphaPremultipliedFirst || alpha == kCGImageAlphaPremultipliedLast;
}

// Whether a draw under `mode` into `context` composites through read-back.
static bool wk_modeTakesReadBack(CGContextRef context, CGBlendMode mode)
{
    if (wk_drawsThroughCoreAnimationIOSurface(context))
        return wk_blendModeTakesReadBack(mode);
    return wk_isHSLBlendMode(mode) && (wk_readsBackBitmap(context) || wk_readsBackWindow(context));
}

// Records an offscreen layer about to open, and whether its result composites through read-back.
static void wk_beginSurfaceLayer(CGContextRef context)
{
    bool surface = context && wk_drawsThroughCoreAnimationIOSurface(context);
    if (!surface && !wk_readsBackLayers(context)) {
        // A layer inside a recorded one is recorded too: CGContextEndTransparencyLayer takes the context's innermost record.
        if (context && wk_hasSurfaceLayer(context))
            wk_pushSurfaceLayer(context, wk_layerOffscreen, NULL, 1);
        return;
    }
    wk_blend_read_back readBack;
    CGStyleRef style = CGContextGetStyle(context);
    CGFloat alpha = CGContextGetAlpha(context);
    if ((wk_modeTakesReadBack(context, CGContextGetBlendMode(context)) || (surface && style && wk_dropsStyle(style))) && !wk_insideOffscreenSurfaceLayer(context)
        && wk_beginReadBack(context, CGContextGetBlendMode(context), &readBack)) {
        // A focus ring's threshold reads its mask's alpha, so the mask stays opaque and the alpha applies to the ring.
        bool focusRing = surface && style && wk_isFocusRing(style);
        if (focusRing)
            CGContextSetAlpha(context, 1);
        wk_pushSurfaceLayer(context, wk_layerOffscreenUnderReadBack, &readBack, focusRing ? alpha : 1);
    }
    else
        wk_pushSurfaceLayer(context, wk_layerOffscreen, NULL, 1);
}

WK_POLYFILL_REPLACES("CoreGraphics", void, CGContextBeginTransparencyLayer, (CGContextRef context, CFDictionaryRef auxiliaryInfo))
{
    wk_beginSurfaceLayer(context);
    wk_transparencyLayerBegan(context);
    WK_ORIGINAL(CGContextBeginTransparencyLayer)(context, auxiliaryInfo);
}

WK_POLYFILL_REPLACES("CoreGraphics", void, CGContextBeginTransparencyLayerWithRect, (CGContextRef context, CGRect rect, CFDictionaryRef auxiliaryInfo))
{
    wk_beginSurfaceLayer(context);
    wk_transparencyLayerBegan(context);
    WK_ORIGINAL(CGContextBeginTransparencyLayerWithRect)(context, rect, auxiliaryInfo);
}

// A transparency layer for WebKit's blending groups. On a QuartzCore-rendered context, or a bitmap or window
// wk_readsBackLayers takes, outside any offscreen layer, it opens none, so read-back reaches the draws inside;
// CGContextEndTransparencyLayer composites it. Anywhere else it is an ordinary transparency layer.
void wk_beginBlendingGroupLayer(CGContextRef context)
{
    if (context && (wk_drawsThroughCoreAnimationIOSurface(context) || wk_readsBackLayers(context)) && !wk_insideOffscreenSurfaceLayer(context)) {
        CGFloat alpha = CGContextGetAlpha(context);
        wk_blend_read_back readBack;
        if (wk_beginReadBack(context, CGContextGetBlendMode(context), &readBack)) {
            CGContextSaveGState(context);
            CGContextSetAlpha(context, 1);
            CGContextSetShadowWithColor(context, CGSizeZero, 0, NULL);
            wk_pushSurfaceLayer(context, wk_layerOnSurface, &readBack, alpha);
            return;
        }
    }
    CGContextBeginTransparencyLayer(context, NULL);
}

WK_POLYFILL_REPLACES("CoreGraphics", void, CGContextEndTransparencyLayer, (CGContextRef context))
{
    struct wk_surface_layer *layer = context && __atomic_load_n(&wk_surfaceLayerCount, __ATOMIC_ACQUIRE) ? wk_popSurfaceLayer(context) : NULL;
    if (layer && layer->kind == wk_layerOnSurface) {
        CGContextRestoreGState(context);
        wk_endReadBack(&layer->readBack, layer->alpha);
    } else {
        WK_ORIGINAL(CGContextEndTransparencyLayer)(context);
        wk_transparencyLayerEnded(context);
        if (layer && layer->kind == wk_layerOffscreenUnderReadBack)
            wk_endReadBack(&layer->readBack, layer->alpha);
    }
    if (layer) {
        CGContextRelease(context);
        free(layer);
    }
}

// Hue, saturation, color and luminosity: QuartzCore composites these as normal on either renderer, and its software
// renderer computes plus-darker as max(0, D + S - 1) on all four premultiplied channels. A draw under one of them
// into a surface runs with the blend mode normal over a cleared destination, so the surface then holds its source;
// the destination read beforehand and that source are composited under the mode in a CG bitmap, and the result
// replaces the destination, unclipped, since the source already carries the clip's coverage. A transparency layer's
// style moves to the CG bitmap, which composites a shadow and then its source; that source is read unclipped, and the
// clip applies when the result replaces the destination.
//
// A primitive under a style draws in a CG bitmap the whole way, holding a copy of the context's graphics state, so CG's
// own reach paints what a shape past the drawable casts into it. QuartzCore's software renderer drops a focus ring's
// style, so a primitive under one draws this way under any blend mode, and a transparency layer reads back.
extern void CGContextResetClip(CGContextRef);
extern void *CGContextCopyTopGState(CGContextRef);
extern void CGContextReplaceTopGState(CGContextRef, void *);
extern CGAffineTransform CGContextGetBaseCTM(CGContextRef);
extern void CGContextSetBaseCTM(CGContextRef, CGAffineTransform);

// The context's base CTM onto its drawable's pixels.
static CGAffineTransform wk_drawableBaseCTM(CGContextRef context)
{
    return CGAffineTransformConcat(CGContextGetBaseCTM(context), wk_drawableScale(context));
}

extern void *CGContextGetDelegate(CGContextRef);
extern void *CGContextDelegateGetInfo(void *);
WK_SYSTEM_FN("IOSurface", size_t, IOSurfaceGetBytesPerElement, (IOSurfaceRef));

static bool wk_blendModeTakesReadBack(CGBlendMode mode)
{
    switch (mode) {
    case kCGBlendModeHue:
    case kCGBlendModeSaturation:
    case kCGBlendModeColor:
    case kCGBlendModeLuminosity:
        return true;
    case kCGBlendModePlusDarker:
        return !wk_hasAcceleratedCoreAnimationRenderer();
    default:
        return false;
    }
}

extern int CGStyleGetType(CGStyleRef);
extern const void *CGStyleGetData(CGStyleRef);
extern CGColorRef CGStyleGetColor(CGStyleRef);
extern CGStyleRef CGStyleCreateFocusRingWithColor(const void *, CGColorRef);
enum { wk_styleTypeShadow = 1, wk_styleTypeFocusRing = 2 };

// CGShadowStyle, as Source/WebCore/PAL/pal/spi/cg/CoreGraphicsSPI.h declares it.
typedef struct {
    unsigned a;
    CGFloat b, azimuth, c, height, radius, d;
} wk_shadow_style;

typedef struct {
    unsigned version;
    int tint;
    int ordering;
    CGFloat alpha, radius, threshold;
    CGRect bounds;
    int accumulate;
} wk_focus_ring_style;

static bool wk_isFocusRing(CGStyleRef style)
{
    return CGStyleGetType(style) == wk_styleTypeFocusRing;
}

static bool wk_dropsStyle(CGStyleRef style)
{
    return wk_isFocusRing(style) && !wk_hasAcceleratedCoreAnimationRenderer();
}

// CG's bitmap ignores global alpha on a focus ring, and a surface multiplies the ring's own alpha by it, under every
// blend mode. Sets the focus ring `style` on `bitmap` with that alpha, which leaves the bitmap's global alpha at 1.
static void wk_setFocusRingAtAlpha(CGContextRef bitmap, CGStyleRef style, CGFloat alpha)
{
    wk_focus_ring_style data = *(const wk_focus_ring_style *)CGStyleGetData(style);
    data.alpha *= alpha;
    CGStyleRef scaled = CGStyleCreateFocusRingWithColor(&data, CGStyleGetColor(style));
    CGContextSetStyle(bitmap, scaled);
    CFRelease(scaled);
    CGContextSetAlpha(bitmap, 1);
}

// AppKit draws a cell's focus ring mask with 10.9's own functions, inside the transparency layer the caller opened
// under the ring's style, which this archive reads back. Each mask also draws, unstyled, into one bitmap the layer's
// read-back holds: its region of the drawable widened by the style's reach, so the part of a mask past the drawable is
// kept. wk_endReadBack rings what the layer drew together with those parts.
CGContextRef wk_beginFocusRingMask(CGContextRef context)
{
    if (!context || !__atomic_load_n(&wk_surfaceLayerCount, __ATOMIC_ACQUIRE))
        return NULL;
    struct wk_surface_layer *layer;
    pthread_mutex_lock(&wk_transparencyLayerLock);
    for (layer = wk_surfaceLayers; layer && layer->context != context; layer = layer->next) { }
    pthread_mutex_unlock(&wk_transparencyLayerLock);
    if (!layer || layer->kind != wk_layerOffscreenUnderReadBack || !layer->readBack.style || !wk_dropsStyle((CGStyleRef)layer->readBack.style)
        || !wk_drawsThroughCoreAnimationIOSurface(context))
        return NULL;
    wk_blend_read_back *readBack = &layer->readBack;
    CGRect region = readBack->region;
    CGAffineTransform toBitmap = CGAffineTransformMakeTranslation(readBack->maskReach - region.origin.x, readBack->maskReach - region.origin.y);
    if (!readBack->masks) {
        // CoreGraphics measures the ring's radius in base space; one more pixel holds its antialiased edge.
        CGAffineTransform base = wk_drawableBaseCTM(context);
        const wk_focus_ring_style *ring = (const wk_focus_ring_style *)CGStyleGetData((CGStyleRef)readBack->style);
        readBack->maskReach = (int)ceil(ring->radius * fmax(hypot(base.a, base.b), hypot(base.c, base.d))) + 1;
        toBitmap = CGAffineTransformMakeTranslation(readBack->maskReach - region.origin.x, readBack->maskReach - region.origin.y);
        size_t width = (size_t)region.size.width + 2 * (size_t)readBack->maskReach;
        size_t rows = (size_t)region.size.height + 2 * (size_t)readBack->maskReach;
        readBack->masks = CGBitmapContextCreate(NULL, width, rows, 8, width * 4, CGContextGetColorSpace(context), wk_gradientNarrowInfo);
        if (!readBack->masks)
            abort();
        CGContextSetBaseCTM(readBack->masks, CGAffineTransformConcat(base, toBitmap));
    }
    CGContextRef bitmap = readBack->masks;
    CGContextSaveGState(bitmap);
    CGContextConcatCTM(bitmap, CGAffineTransformInvert(CGContextGetCTM(bitmap)));
    // The read-back opened the layer with the context's clip reset to its drawable, so a side of the clip that reaches
    // the drawable's edge is open beyond it, and the bitmap's reach past that side stays unclipped.
    CGRect clip = CGContextGetClipBoundingBox(context);
    CGRect bounds = CGRectZero;
    if (!CGRectIsNull(clip) && !CGRectIsEmpty(clip)) {
        CGRect device = CGRectApplyAffineTransform(clip, wk_drawableCTM(context));
        CGFloat reach = readBack->maskReach;
        CGFloat minX = CGRectGetMinX(device) <= CGRectGetMinX(region) ? CGRectGetMinX(region) - reach : CGRectGetMinX(device);
        CGFloat minY = CGRectGetMinY(device) <= CGRectGetMinY(region) ? CGRectGetMinY(region) - reach : CGRectGetMinY(device);
        CGFloat maxX = CGRectGetMaxX(device) >= CGRectGetMaxX(region) ? CGRectGetMaxX(region) + reach : CGRectGetMaxX(device);
        CGFloat maxY = CGRectGetMaxY(device) >= CGRectGetMaxY(region) ? CGRectGetMaxY(region) + reach : CGRectGetMaxY(device);
        bounds = CGRectApplyAffineTransform(CGRectMake(minX, minY, maxX - minX, maxY - minY), toBitmap);
    }
    CGContextClipToRect(bitmap, bounds);
    CGContextConcatCTM(bitmap, CGAffineTransformConcat(wk_drawableCTM(context), toBitmap));
    return bitmap;
}

void wk_endFocusRingMask(CGContextRef bitmap)
{
    CGContextRestoreGState(bitmap);
}

// Rows of `region` of the context's drawable: a bitmap context's own data, a window context's backing store, or the
// surface of a QuartzCore-rendered one.
// CA::CG::IOSurfaceContextDelegate keeps its IOSurfaceDrawable at offset 0xd0, which keeps its surface at 0x8 and the
// drawable's origin and size in it at 0x20, in 10.9's QuartzCore.
typedef struct {
    IOSurfaceRef surface;
    uint8_t *bitmap;
    bool window;
    size_t rowBytes;
    int originX, originY, width, height;
} wk_surface_drawable;

static bool wk_contextDrawable(CGContextRef context, wk_surface_drawable *out)
{
    out->window = false;
    if (WK_SYSTEM(CGContextGetType)(context) == WK_CG_CONTEXT_TYPE_WINDOW) {
        CGImageRef backing = wk_readsBackWindow(context) ? CGWindowContextCreateImage(context) : NULL;
        if (!backing)
            return false;
        out->surface = NULL;
        out->bitmap = NULL;
        out->window = true;
        out->rowBytes = 0;
        out->originX = out->originY = 0;
        out->width = (int)CGImageGetWidth(backing);
        out->height = (int)CGImageGetHeight(backing);
        CGImageRelease(backing);
        return true;
    }
    if (WK_SYSTEM(CGContextGetType)(context) == WK_CG_CONTEXT_TYPE_BITMAP) {
        out->surface = NULL;
        out->bitmap = (uint8_t *)CGBitmapContextGetData(context);
        out->rowBytes = CGBitmapContextGetBytesPerRow(context);
        out->originX = out->originY = 0;
        out->width = (int)CGBitmapContextGetWidth(context);
        out->height = (int)CGBitmapContextGetHeight(context);
        return wk_readsBackBitmap(context);
    }
    out->bitmap = NULL;
    char *info = (char *)CGContextDelegateGetInfo(CGContextGetDelegate(context));
    char *drawable = *(char **)(info + 0xd0);
    out->surface = *(IOSurfaceRef *)(drawable + 0x8);
    out->originX = *(int *)(drawable + 0x20);
    out->originY = *(int *)(drawable + 0x24);
    out->width = *(int *)(drawable + 0x28);
    out->height = *(int *)(drawable + 0x2c);
    return WK_SYSTEM(IOSurfaceGetBytesPerElement)(out->surface) == 4;
}

static uint8_t *wk_copyDrawableRegion(const wk_blend_read_back *readBack)
{
    wk_surface_drawable drawable;
    size_t width = (size_t)readBack->region.size.width, rows = (size_t)readBack->region.size.height;
    uint8_t *pixels = malloc(width * rows * 4);
    if (!pixels || !wk_contextDrawable(readBack->context, &drawable)
        || (drawable.surface && WK_SYSTEM(IOSurfaceLock)(drawable.surface, kIOSurfaceLockReadOnly, NULL)))
        abort();
    if (drawable.window) {
        // The part of the backing the region covers, drawn as premultiplied BGRA rows.
        CGImageRef backing = CGWindowContextCreateImage(readBack->context);
        CGRect rect = CGRectMake(readBack->region.origin.x, drawable.height - CGRectGetMaxY(readBack->region), width, rows);
        CGImageRef part = backing ? CGImageCreateWithImageInRect(backing, rect) : NULL;
        CGContextRef bitmap = part ? CGBitmapContextCreate(pixels, width, rows, 8, width * 4, CGContextGetColorSpace(readBack->context), wk_gradientNarrowInfo) : NULL;
        if (!bitmap)
            abort();
        CGContextSetBlendMode(bitmap, kCGBlendModeCopy);
        CGContextSetInterpolationQuality(bitmap, kCGInterpolationNone);
        WK_ORIGINAL(CGContextDrawImage)(bitmap, CGRectMake(0, 0, width, rows), part);
        CGContextRelease(bitmap);
        CGImageRelease(part);
        CGImageRelease(backing);
        return pixels;
    }
    const uint8_t *base = drawable.bitmap ? drawable.bitmap : (const uint8_t *)WK_SYSTEM(IOSurfaceGetBaseAddress)(drawable.surface);
    size_t rowBytes = drawable.bitmap ? drawable.rowBytes : WK_SYSTEM(IOSurfaceGetBytesPerRow)(drawable.surface);
    size_t top = (size_t)drawable.originY + (size_t)(drawable.height - CGRectGetMaxY(readBack->region));
    size_t left = (size_t)drawable.originX + (size_t)readBack->region.origin.x;
    for (size_t row = 0; row < rows; row++)
        memcpy(pixels + row * width * 4, base + (top + row) * rowBytes + left * 4, width * 4);
    if (drawable.surface)
        WK_SYSTEM(IOSurfaceUnlock)(drawable.surface, kIOSurfaceLockReadOnly, NULL);
    return pixels;
}

static void wk_freeReadBackPixels(void *info, const void *data, size_t size)
{
    (void)info;
    (void)size;
    free((void *)data);
}

// The layout of a drawable's pixels: a bitmap context's own, or a surface's premultiplied BGRA.
static CGBitmapInfo wk_drawableBitmapInfo(CGContextRef context)
{
    if (WK_SYSTEM(CGContextGetType)(context) == WK_CG_CONTEXT_TYPE_BITMAP)
        return CGBitmapContextGetBitmapInfo(context) & (kCGBitmapAlphaInfoMask | kCGBitmapByteOrderMask);
    return wk_gradientNarrowInfo;
}

static CGImageRef wk_createReadBackImage(const wk_blend_read_back *readBack, uint8_t *pixels, CGColorSpaceRef space)
{
    size_t width = (size_t)readBack->region.size.width, rows = (size_t)readBack->region.size.height;
    CGDataProviderRef provider = CGDataProviderCreateWithData(NULL, pixels, width * rows * 4, wk_freeReadBackPixels);
    CGImageRef image = provider ? CGImageCreate(width, rows, 8, 32, width * 4, space, wk_drawableBitmapInfo(readBack->context), provider, NULL,
        false, kCGRenderingIntentDefault) : NULL;
    if (!image)
        abort();
    CGDataProviderRelease(provider);
    return image;
}

// Under the context's state with no clip, CTM onto the drawable's pixels, no alpha or shadow, and `mode`.
static void wk_beginUnclippedDeviceDraw(CGContextRef context, CGBlendMode mode)
{
    CGContextSaveGState(context);
    CGContextResetClip(context);
    CGContextConcatCTM(context, CGAffineTransformInvert(wk_drawableCTM(context)));
    CGContextSetBlendMode(context, mode);
    CGContextSetAlpha(context, 1);
    CGContextSetShadowWithColor(context, CGSizeZero, 0, NULL);
    CGContextSetInterpolationQuality(context, kCGInterpolationNone);
}

static bool wk_beginReadBack(CGContextRef context, CGBlendMode mode, wk_blend_read_back *readBack)
{
    wk_surface_drawable drawable;
    readBack->context = NULL;
    if (!wk_contextDrawable(context, &drawable))
        return false;
    CGAffineTransform ctm = wk_drawableCTM(context);
    CGRect bounds = CGRectMake(0, 0, drawable.width, drawable.height);
    CGRect region = CGContextGetStyle(context) ? bounds
        : CGRectIntersection(CGRectIntegral(CGRectApplyAffineTransform(CGContextGetClipBoundingBox(context), ctm)), bounds);
    if (CGRectIsNull(region) || CGRectIsEmpty(region) || !(ctm.a * ctm.d - ctm.b * ctm.c))
        return false;
    readBack->context = context;
    readBack->target = context;
    readBack->mode = mode;
    readBack->region = region;
    readBack->hsl = false;
    readBack->shadow = NULL;
    readBack->masks = NULL;
    readBack->maskReach = 0;
    CGContextFlush(context);
    readBack->destination = wk_copyDrawableRegion(readBack);
    CGPathRef path = CGContextIsPathEmpty(context) ? NULL : CGContextCopyPath(context);
    wk_beginUnclippedDeviceDraw(context, kCGBlendModeClear);
    CGContextFillRect(context, region);
    CGContextRestoreGState(context);
    if (path) {
        CGContextBeginPath(context);
        CGContextAddPath(context, path);
        CGPathRelease(path);
    }
    readBack->style = CGContextGetStyle(context);
    if (readBack->style) {
        CFRetain(readBack->style);
        CGContextSaveGState(context);
        CGContextResetClip(context);
        CGContextSetShadowWithColor(context, CGSizeZero, 0, NULL);
    }
    CGContextSetBlendMode(context, kCGBlendModeNormal);
    return true;
}

static bool wk_isHSLBlendMode(CGBlendMode);
static void wk_compositeHSLImage(uint8_t *destination, CGBitmapInfo destinationInfo, CGImageRef, CGBlendMode, CGFloat alpha, CGStyleRef,
    bool ringAtAlpha, CGColorSpaceRef, CGAffineTransform baseScale);

// `blends` composites over the destination in the bitmap, or, under an HSL mode, after it, as wk_compositeHSLImage
// composites; otherwise the bitmap holds the draw alone, which reaches the context under the context's own blend mode.
static bool wk_beginStyledDraw(CGContextRef context, CGBlendMode mode, bool blends, wk_blend_read_back *readBack)
{
    wk_surface_drawable drawable;
    if (!wk_contextDrawable(context, &drawable))
        return false;
    CGAffineTransform ctm = wk_drawableCTM(context);
    CGRect region = CGRectIntersection(CGRectIntegral(CGRectApplyAffineTransform(CGContextGetClipBoundingBox(context), ctm)),
        CGRectMake(0, 0, drawable.width, drawable.height));
    if (CGRectIsNull(region) || CGRectIsEmpty(region) || !(ctm.a * ctm.d - ctm.b * ctm.c))
        return false;
    CGColorSpaceRef space = CGContextGetColorSpace(context);
    size_t width = (size_t)region.size.width, rows = (size_t)region.size.height;
    CGContextRef bitmap = CGBitmapContextCreate(NULL, width, rows, 8, width * 4, space, wk_gradientNarrowInfo);
    if (!bitmap)
        abort();
    readBack->context = context;
    readBack->target = bitmap;
    readBack->mode = mode;
    readBack->region = region;
    readBack->destination = NULL;
    readBack->style = NULL;
    readBack->blends = blends;
    readBack->hsl = blends && wk_isHSLBlendMode(mode);
    readBack->shadow = NULL;
    if (blends && !readBack->hsl) {
        CGContextFlush(context);
        CGImageRef destination = wk_createReadBackImage(readBack, wk_copyDrawableRegion(readBack), space);
        CGContextSetInterpolationQuality(bitmap, kCGInterpolationNone);
        WK_ORIGINAL(CGContextDrawImage)(bitmap, CGRectMake(0, 0, width, rows), destination);
        CGImageRelease(destination);
    }

    void *state = CGContextCopyTopGState(context);
    CGContextReplaceTopGState(bitmap, state);
    CGGStateRelease(state);
    readBack->textPosition = CGContextGetTextPosition(context);
    readBack->textMode = CGContextGetTextDrawingMode(context);
    CGContextSetTextMatrix(bitmap, CGContextGetTextMatrix(context));
    CGContextSetTextPosition(bitmap, readBack->textPosition.x, readBack->textPosition.y);
    CGContextSetAllowsAntialiasing(bitmap, CGContextGetAllowsAntialiasing(context));
    CGContextSetAllowsDithering(bitmap, CGContextGetAllowsDithering(context));
    CGContextSetAllowsFontAntialiasing(bitmap, CGContextGetAllowsFontAntialiasing(context));
    CGContextSetAllowsFontSmoothing(bitmap, CGContextGetAllowsFontSmoothing(context));
    CGContextSetAllowsFontSubpixelPositioning(bitmap, CGContextGetAllowsFontSubpixelPositioning(context));
    CGContextSetAllowsFontSubpixelQuantization(bitmap, CGContextGetAllowsFontSubpixelQuantization(context));
    CGAffineTransform toBitmap = CGAffineTransformMakeTranslation(-region.origin.x, -region.origin.y);
    CGContextConcatCTM(bitmap, CGAffineTransformConcat(CGAffineTransformConcat(ctm, toBitmap), CGAffineTransformInvert(CGContextGetCTM(context))));
    CGContextSetBaseCTM(bitmap, CGAffineTransformConcat(wk_drawableBaseCTM(context), toBitmap));
    CGContextResetClip(bitmap);
    if (!blends || readBack->hsl)
        CGContextSetBlendMode(bitmap, kCGBlendModeNormal);
    CGStyleRef style = CGContextGetStyle(context);
    bool ring = wk_isFocusRing(style);
    if (ring && wk_drawsThroughCoreAnimationIOSurface(context))
        wk_setFocusRingAtAlpha(bitmap, style, CGContextGetAlpha(context));
    else if (readBack->hsl && style && !ring) {
        // The shadow composites on its own ahead of the draw, from the draw's own pixels.
        readBack->shadow = CFRetain(style);
        CGContextSetStyle(bitmap, NULL);
    }
    if (!CGContextIsPathEmpty(context)) {
        CGPathRef path = CGContextCopyPath(context);
        CGContextAddPath(bitmap, path);
        CGPathRelease(path);
    }
    return true;
}

static void wk_endStyledDraw(wk_blend_read_back *readBack)
{
    CGContextRef context = readBack->context, bitmap = readBack->target;
    if (CGContextIsPathEmpty(bitmap))
        CGContextBeginPath(context);
    CGPoint textPosition = CGContextGetTextPosition(bitmap);
    CGContextSetTextPosition(context, textPosition.x, textPosition.y);
    CGImageRef image = CGBitmapContextCreateImage(bitmap);
    if (readBack->hsl) {
        CGColorSpaceRef space = CGContextGetColorSpace(context);
        CGAffineTransform base = wk_drawableBaseCTM(context);
        CGContextFlush(context);
        uint8_t *composite = wk_copyDrawableRegion(readBack);
        wk_compositeHSLImage(composite, wk_drawableBitmapInfo(context), image, readBack->mode, 1, (CGStyleRef)readBack->shadow, false, space,
            CGAffineTransformMakeScale(hypot(base.a, base.b), hypot(base.c, base.d)));
        CGImageRelease(image);
        image = wk_createReadBackImage(readBack, composite, space);
        if (readBack->shadow)
            CFRelease(readBack->shadow);
        readBack->shadow = NULL;
    }
    CGContextSaveGState(context);
    CGContextConcatCTM(context, CGAffineTransformInvert(wk_drawableCTM(context)));
    CGContextSetStyle(context, NULL);
    CGContextSetInterpolationQuality(context, kCGInterpolationNone);
    CGContextSetAlpha(context, 1);
    if (readBack->blends)
        CGContextSetBlendMode(context, kCGBlendModeCopy);
    CGContextDrawImage(context, readBack->region, image);
    CGContextRestoreGState(context);
    CGImageRelease(image);
    CGContextRelease(bitmap);
}

bool wk_blendReadBackBegin(CGContextRef context, wk_blend_read_back *readBack)
{
    readBack->context = NULL;
    if (!context)
        return false;
    CGBlendMode mode = CGContextGetBlendMode(context);
    CGStyleRef style = CGContextGetStyle(context);
    bool surface = wk_drawsThroughCoreAnimationIOSurface(context);
    bool takesReadBack = wk_modeTakesReadBack(context, mode), dropsStyle = surface && style && wk_dropsStyle(style);
    if (!takesReadBack && !dropsStyle)
        return false;
    bool blends = (takesReadBack || (dropsStyle && mode != kCGBlendModeNormal)) && !wk_insideOffscreenSurfaceLayer(context);
    if (!blends && !dropsStyle)
        return false;
    if (style || !surface)
        return wk_beginStyledDraw(context, mode, blends, readBack);
    return wk_beginReadBack(context, mode, readBack);
}

// Hue, saturation, color and luminosity as Compositing and Blending Level 1 defines them, composited source over onto 8-bit
// pixels of any 32-bit RGB layout from premultiplied BGRA ones. 10.9's CoreGraphics computes SetSat wrong for some orders
// of a colour's components, so its hue and saturation land up to 199 levels away from the definition.
static bool wk_isHSLBlendMode(CGBlendMode mode)
{
    return mode == kCGBlendModeHue || mode == kCGBlendModeSaturation || mode == kCGBlendModeColor || mode == kCGBlendModeLuminosity;
}

// Byte offsets of red, green, blue and alpha in a 32-bit pixel of the layout `info`, and whether its alpha is kept.
static bool wk_pixelOffsets(CGBitmapInfo info, int offsets[4])
{
    CGImageAlphaInfo alpha = (CGImageAlphaInfo)(info & kCGBitmapAlphaInfoMask);
    bool first = alpha == kCGImageAlphaPremultipliedFirst || alpha == kCGImageAlphaNoneSkipFirst || alpha == kCGImageAlphaFirst;
    bool little = (info & kCGBitmapByteOrderMask) == kCGBitmapByteOrder32Little;
    int alphaIndex = first ? 0 : 3, redIndex = first ? 1 : 0;
    for (int i = 0; i < 3; i++)
        offsets[i] = little ? 3 - (redIndex + i) : redIndex + i;
    offsets[3] = little ? 3 - alphaIndex : alphaIndex;
    return alpha == kCGImageAlphaPremultipliedFirst || alpha == kCGImageAlphaPremultipliedLast;
}

static inline __m128 wk_hslSelect(__m128 mask, __m128 a, __m128 b)
{
    return _mm_or_ps(_mm_and_ps(mask, a), _mm_andnot_ps(mask, b));
}

// 1 / x to about 23 bits: the reciprocal estimate and one Newton step.
static inline __m128 wk_hslReciprocal(__m128 x)
{
    __m128 r = _mm_rcp_ps(x);
    return _mm_mul_ps(r, _mm_sub_ps(_mm_set1_ps(2), _mm_mul_ps(x, r)));
}

static inline __m128 wk_hslLum(const __m128 c[3])
{
    return _mm_add_ps(_mm_add_ps(_mm_mul_ps(c[0], _mm_set1_ps(0.3f)), _mm_mul_ps(c[1], _mm_set1_ps(0.59f))), _mm_mul_ps(c[2], _mm_set1_ps(0.11f)));
}

static inline __m128 wk_hslMin(const __m128 c[3])
{
    return _mm_min_ps(_mm_min_ps(c[0], c[1]), c[2]);
}

static inline __m128 wk_hslMax(const __m128 c[3])
{
    return _mm_max_ps(_mm_max_ps(c[0], c[1]), c[2]);
}

// SetSat: the largest component becomes `sat`, the smallest 0, the middle one scaled between them, which is
// (c - min) * sat / (max - min) for every component; all 0 when they are equal.
static inline void wk_hslSetSat(__m128 c[3], __m128 sat)
{
    __m128 min = wk_hslMin(c), range = _mm_sub_ps(wk_hslMax(c), min);
    __m128 scale = _mm_and_ps(_mm_cmpgt_ps(range, _mm_setzero_ps()), _mm_mul_ps(sat, wk_hslReciprocal(_mm_max_ps(range, _mm_set1_ps(1e-6f)))));
    for (int i = 0; i < 3; i++)
        c[i] = _mm_mul_ps(_mm_sub_ps(c[i], min), scale);
}

// SetLum, then ClipColor, whose two clips each scale c - l from the same lum, min and max.
static inline void wk_hslSetLum(__m128 c[3], __m128 lum)
{
    __m128 d = _mm_sub_ps(lum, wk_hslLum(c));
    for (int i = 0; i < 3; i++)
        c[i] = _mm_add_ps(c[i], d);
    __m128 l = wk_hslLum(c), n = wk_hslMin(c), x = wk_hslMax(c);
    __m128 one = _mm_set1_ps(1), tiny = _mm_set1_ps(1e-6f);
    __m128 low = wk_hslSelect(_mm_cmplt_ps(n, _mm_setzero_ps()), _mm_mul_ps(l, wk_hslReciprocal(_mm_max_ps(_mm_sub_ps(l, n), tiny))), one);
    __m128 high = wk_hslSelect(_mm_cmpgt_ps(x, one), _mm_mul_ps(_mm_sub_ps(one, l), wk_hslReciprocal(_mm_max_ps(_mm_sub_ps(x, l), tiny))), one);
    __m128 scale = _mm_mul_ps(low, high);
    for (int i = 0; i < 3; i++)
        c[i] = _mm_add_ps(l, _mm_mul_ps(_mm_sub_ps(c[i], l), scale));
}

static inline __m128 wk_hslChannel(__m128i pixels, int byteOffset)
{
    __m128i bytes = _mm_and_si128(_mm_srl_epi32(pixels, _mm_cvtsi32_si128(8 * byteOffset)), _mm_set1_epi32(0xff));
    return _mm_mul_ps(_mm_cvtepi32_ps(bytes), _mm_set1_ps(1.0f / 255));
}

static inline __m128i wk_hslBytes(__m128 unit, int byteOffset)
{
    unit = _mm_min_ps(_mm_max_ps(unit, _mm_setzero_ps()), _mm_set1_ps(1));
    __m128i bytes = _mm_cvttps_epi32(_mm_add_ps(_mm_mul_ps(unit, _mm_set1_ps(255)), _mm_set1_ps(0.5f)));
    return _mm_sll_epi32(bytes, _mm_cvtsi32_si128(8 * byteOffset));
}

// Four pixels: `source` premultiplied BGRA, `destination` in the layout `offsets` and `destinationAlpha` give.
static inline void wk_compositeHSLFour(uint8_t *destination, const uint8_t *source, const int offsets[4], bool destinationAlpha, CGBlendMode mode)
{
    __m128i sourcePixels = _mm_loadu_si128((const __m128i *)source), destinationPixels = _mm_loadu_si128((const __m128i *)destination);
    __m128 sp[3] = { wk_hslChannel(sourcePixels, 2), wk_hslChannel(sourcePixels, 1), wk_hslChannel(sourcePixels, 0) };
    __m128 bp[3] = { wk_hslChannel(destinationPixels, offsets[0]), wk_hslChannel(destinationPixels, offsets[1]), wk_hslChannel(destinationPixels, offsets[2]) };
    __m128 as = wk_hslChannel(sourcePixels, 3), ab = destinationAlpha ? wk_hslChannel(destinationPixels, offsets[3]) : _mm_set1_ps(1);
    __m128 zero = _mm_setzero_ps(), one = _mm_set1_ps(1), tiny = _mm_set1_ps(1e-6f);
    __m128 sourceLive = _mm_cmpgt_ps(as, zero);
    __m128 sourceScale = _mm_and_ps(sourceLive, wk_hslReciprocal(_mm_max_ps(as, tiny)));
    __m128 backdropScale = _mm_and_ps(_mm_cmpgt_ps(ab, zero), wk_hslReciprocal(_mm_max_ps(ab, tiny)));
    __m128 cs[3], cb[3], blended[3];
    for (int i = 0; i < 3; i++) {
        cs[i] = _mm_min_ps(_mm_mul_ps(sp[i], sourceScale), one);
        cb[i] = _mm_min_ps(_mm_mul_ps(bp[i], backdropScale), one);
    }
    switch (mode) {
    case kCGBlendModeHue:
        memcpy(blended, cs, sizeof(blended));
        wk_hslSetSat(blended, _mm_sub_ps(wk_hslMax(cb), wk_hslMin(cb)));
        wk_hslSetLum(blended, wk_hslLum(cb));
        break;
    case kCGBlendModeSaturation:
        memcpy(blended, cb, sizeof(blended));
        wk_hslSetSat(blended, _mm_sub_ps(wk_hslMax(cs), wk_hslMin(cs)));
        wk_hslSetLum(blended, wk_hslLum(cb));
        break;
    case kCGBlendModeColor:
        memcpy(blended, cs, sizeof(blended));
        wk_hslSetLum(blended, wk_hslLum(cb));
        break;
    default:
        memcpy(blended, cb, sizeof(blended));
        wk_hslSetLum(blended, wk_hslLum(cs));
        break;
    }
    __m128 both = _mm_mul_ps(as, ab), notAs = _mm_sub_ps(one, as), notAb = _mm_sub_ps(one, ab);
    __m128i out = _mm_setzero_si128();
    for (int i = 0; i < 3; i++)
        out = _mm_or_si128(out, wk_hslBytes(_mm_add_ps(_mm_add_ps(_mm_mul_ps(sp[i], notAb), _mm_mul_ps(bp[i], notAs)), _mm_mul_ps(both, blended[i])), offsets[i]));
    if (destinationAlpha)
        out = _mm_or_si128(out, wk_hslBytes(_mm_sub_ps(_mm_add_ps(as, ab), both), offsets[3]));
    else
        out = _mm_or_si128(out, _mm_and_si128(destinationPixels, _mm_sll_epi32(_mm_set1_epi32(0xff), _mm_cvtsi32_si128(8 * offsets[3]))));
    // A pixel the source does not cover keeps the destination's.
    __m128i covered = _mm_castps_si128(sourceLive);
    out = _mm_or_si128(_mm_and_si128(covered, out), _mm_andnot_si128(covered, destinationPixels));
    _mm_storeu_si128((__m128i *)destination, out);
}

// `source` is premultiplied BGRA; `destination` is in the layout `offsets` and `destinationAlpha` give.
static void wk_compositeHSLRows(uint8_t *destination, const int offsets[4], bool destinationAlpha, const uint8_t *source, size_t pixels,
    CGBlendMode mode)
{
    size_t whole = pixels & ~(size_t)3;
    for (size_t p = 0; p < whole; p += 4)
        wk_compositeHSLFour(destination + p * 4, source + p * 4, offsets, destinationAlpha, mode);
    if (whole < pixels) {
        uint8_t destinationTail[16] = { 0 }, sourceTail[16] = { 0 };
        size_t bytes = (pixels - whole) * 4;
        memcpy(destinationTail, destination + whole * 4, bytes);
        memcpy(sourceTail, source + whole * 4, bytes);
        wk_compositeHSLFour(destinationTail, sourceTail, offsets, destinationAlpha, mode);
        memcpy(destination + whole * 4, destinationTail, bytes);
    }
}

// `pixels`, premultiplied BGRA rows, as an image that does not own them.
static CGImageRef wk_createImageOverPixels(const uint8_t *pixels, size_t width, size_t rows, CGColorSpaceRef space)
{
    CGDataProviderRef provider = CGDataProviderCreateWithData(NULL, pixels, width * rows * 4, NULL);
    CGImageRef image = provider ? CGImageCreate(width, rows, 8, 32, width * 4, space, wk_gradientNarrowInfo, provider, NULL, false, kCGRenderingIntentDefault) : NULL;
    if (!image)
        abort();
    CGDataProviderRelease(provider);
    return image;
}


// The shadow `style` casts from `image`, alone, in a transparent bitmap of the image's size: the image lies past the
// bitmap's edge and the shadow's offset carries the shadow back. A shadow style holds its offset as an azimuth 180
// degrees from the offset's direction and a height equal to its length.
static uint8_t *wk_copyShadowAlone(CGImageRef image, CGStyleRef style, CGColorSpaceRef space, CGAffineTransform baseScale)
{
    if (!style || CGStyleGetType(style) != wk_styleTypeShadow)
        return NULL;
    wk_shadow_style shadow = *(const wk_shadow_style *)CGStyleGetData(style);
    double azimuth = (shadow.azimuth - 180) * M_PI / 180, height = shadow.height, radius = shadow.radius;
    size_t width = CGImageGetWidth(image), rows = CGImageGetHeight(image);
    uint8_t *pixels = calloc(width * rows, 4);
    CGContextRef bitmap = pixels ? CGBitmapContextCreate(pixels, width, rows, 8, width * 4, space, wk_gradientNarrowInfo) : NULL;
    if (!bitmap)
        abort();
    double away = 2 * (double)width + 4 * radius + 4 * height + 64;
    CGContextSetBaseCTM(bitmap, baseScale);
    CGContextSetShadowWithColor(bitmap, CGSizeMake(height * cos(azimuth) - away / baseScale.a, height * sin(azimuth)), radius, CGStyleGetColor(style));
    CGContextConcatCTM(bitmap, CGAffineTransformInvert(CGContextGetCTM(bitmap)));
    CGContextSetInterpolationQuality(bitmap, kCGInterpolationNone);
    WK_ORIGINAL(CGContextDrawImage)(bitmap, CGRectMake(away, 0, width, rows), image);
    CGContextRelease(bitmap);
    return pixels;
}

// `destination`, rows of `image`'s size in the layout `destinationInfo`, with `image` composited onto it under `mode`, one
// of the HSL modes, at `alpha`: under a shadow style, the shadow first and then the image, as CoreGraphics composites a
// styled draw; under any other style, the image and its style together, a focus ring at `alpha` too when `ringAtAlpha`,
// as a surface draws one.
static void wk_compositeHSLImage(uint8_t *destination, CGBitmapInfo destinationInfo, CGImageRef image, CGBlendMode mode, CGFloat alpha,
    CGStyleRef style, bool ringAtAlpha, CGColorSpaceRef space, CGAffineTransform baseScale)
{
    int offsets[4];
    bool destinationAlpha = wk_pixelOffsets(destinationInfo, offsets);
    size_t width = CGImageGetWidth(image), rows = CGImageGetHeight(image);
    uint8_t *source = calloc(width * rows, 4);
    CGContextRef bitmap = source ? CGBitmapContextCreate(source, width, rows, 8, width * 4, space, wk_gradientNarrowInfo) : NULL;
    if (!bitmap)
        abort();
    CGContextSetInterpolationQuality(bitmap, kCGInterpolationNone);
    CGContextSetAlpha(bitmap, alpha);
    uint8_t *shadow = NULL;
    if (style) {
        CGContextSetBaseCTM(bitmap, baseScale);
        if (wk_isFocusRing(style) && ringAtAlpha)
            wk_setFocusRingAtAlpha(bitmap, style, alpha);
        else if (CGStyleGetType(style) != wk_styleTypeShadow)
            CGContextSetStyle(bitmap, style);
    }
    WK_ORIGINAL(CGContextDrawImage)(bitmap, CGRectMake(0, 0, width, rows), image);
    CGContextRelease(bitmap);
    if (style && !wk_isFocusRing(style)) {
        CGImageRef sourceImage = wk_createImageOverPixels(source, width, rows, space);
        shadow = wk_copyShadowAlone(sourceImage, style, space, baseScale);
        CGImageRelease(sourceImage);
    }
    if (shadow) {
        wk_compositeHSLRows(destination, offsets, destinationAlpha, shadow, width * rows, mode);
        free(shadow);
    }
    wk_compositeHSLRows(destination, offsets, destinationAlpha, source, width * rows, mode);
    free(source);
}

static void wk_endReadBack(wk_blend_read_back *readBack, CGFloat alpha)
{
    CGContextRef context = readBack->context;
    size_t width = (size_t)readBack->region.size.width, rows = (size_t)readBack->region.size.height;
    CGColorSpaceRef space = CGContextGetColorSpace(context);
    if (readBack->style)
        CGContextRestoreGState(context);
    CGContextFlush(context);
    uint8_t *source = wk_copyDrawableRegion(readBack);
    CGImageRef destinationImage = wk_createReadBackImage(readBack, readBack->destination, space);
    CGImageRef sourceImage = wk_createReadBackImage(readBack, source, space);
    // CoreGraphics measures a style in base space.
    CGAffineTransform base = wk_drawableBaseCTM(context);
    CGAffineTransform baseScale = CGAffineTransformMakeScale(hypot(base.a, base.b), hypot(base.c, base.d));
    CGStyleRef style = (CGStyleRef)readBack->style;
    CGFloat sourceAlpha = alpha;
    if (readBack->masks) {
        // The parts of the focus ring masks past the region join what the layer drew, which replaces them within it,
        // and the style rings both at once over the region widened by its reach; the ringed source then composites as
        // an unstyled one.
        int reach = readBack->maskReach;
        size_t wideWidth = width + 2 * (size_t)reach, wideRows = rows + 2 * (size_t)reach;
        CGContextRef wide = CGBitmapContextCreate(NULL, wideWidth, wideRows, 8, wideWidth * 4, space, wk_gradientNarrowInfo);
        CGContextRef ringed = CGBitmapContextCreate(NULL, width, rows, 8, width * 4, space, wk_gradientNarrowInfo);
        if (!wide || !ringed)
            abort();
        CGContextSetInterpolationQuality(wide, kCGInterpolationNone);
        CGImageRef masks = CGBitmapContextCreateImage(readBack->masks);
        WK_ORIGINAL(CGContextDrawImage)(wide, CGRectMake(0, 0, wideWidth, wideRows), masks);
        CGImageRelease(masks);
        CGContextSetBlendMode(wide, kCGBlendModeCopy);
        WK_ORIGINAL(CGContextDrawImage)(wide, CGRectMake(reach, reach, width, rows), sourceImage);
        CGImageRef wideImage = CGBitmapContextCreateImage(wide);
        CGContextRelease(wide);
        CGContextRelease(readBack->masks);
        readBack->masks = NULL;
        CGContextSetInterpolationQuality(ringed, kCGInterpolationNone);
        CGContextSetBaseCTM(ringed, baseScale);
        wk_setFocusRingAtAlpha(ringed, style, alpha);
        WK_ORIGINAL(CGContextDrawImage)(ringed, CGRectMake(-reach, -reach, wideWidth, wideRows), wideImage);
        CGImageRelease(wideImage);
        CGImageRelease(sourceImage);
        sourceImage = CGBitmapContextCreateImage(ringed);
        CGContextRelease(ringed);
        style = NULL;
        sourceAlpha = 1;
    }
    CGImageRef result;
    CGContextRef bitmap = NULL;
    if (wk_isHSLBlendMode(readBack->mode)) {
        uint8_t *composite = malloc(width * rows * 4);
        if (!composite)
            abort();
        memcpy(composite, readBack->destination, width * rows * 4);
        wk_compositeHSLImage(composite, wk_drawableBitmapInfo(context), sourceImage, readBack->mode, sourceAlpha, style,
            wk_drawsThroughCoreAnimationIOSurface(context), space, baseScale);
        result = wk_createReadBackImage(readBack, composite, space);
    } else {
        bitmap = CGBitmapContextCreate(NULL, width, rows, 8, width * 4, space, wk_gradientNarrowInfo);
        if (!bitmap)
            abort();
        CGRect all = CGRectMake(0, 0, width, rows);
        CGContextSetInterpolationQuality(bitmap, kCGInterpolationNone);
        WK_ORIGINAL(CGContextDrawImage)(bitmap, all, destinationImage);
        CGContextSetBlendMode(bitmap, readBack->mode);
        CGContextSetAlpha(bitmap, sourceAlpha);
        if (style) {
            CGContextSetBaseCTM(bitmap, baseScale);
            if (wk_isFocusRing(style) && wk_drawsThroughCoreAnimationIOSurface(context))
                wk_setFocusRingAtAlpha(bitmap, style, alpha);
            else
                CGContextSetStyle(bitmap, style);
        }
        WK_ORIGINAL(CGContextDrawImage)(bitmap, all, sourceImage);
        result = CGBitmapContextCreateImage(bitmap);
    }
    wk_beginUnclippedDeviceDraw(context, kCGBlendModeCopy);
    CGContextDrawImage(context, readBack->region, readBack->style ? destinationImage : result);
    CGContextRestoreGState(context);
    if (readBack->style) {
        // The source and its shadow were read back unclipped, so the clip applies here.
        CGContextSaveGState(context);
        CGContextConcatCTM(context, CGAffineTransformInvert(wk_drawableCTM(context)));
        CGContextSetBlendMode(context, kCGBlendModeCopy);
        CGContextSetAlpha(context, 1);
        CGContextSetShadowWithColor(context, CGSizeZero, 0, NULL);
        CGContextSetInterpolationQuality(context, kCGInterpolationNone);
        CGContextDrawImage(context, readBack->region, result);
        CGContextRestoreGState(context);
        CFRelease(readBack->style);
    }
    CGContextSetBlendMode(context, readBack->mode);
    CGImageRelease(result);
    if (bitmap)
        CGContextRelease(bitmap);
    CGImageRelease(sourceImage);
    CGImageRelease(destinationImage);
}

void wk_blendReadBackEnd(wk_blend_read_back *readBack)
{
    if (readBack->target != readBack->context)
        wk_endStyledDraw(readBack);
    else
        wk_endReadBack(readBack, 1);
}

bool wk_blendReadBackTextClipBegin(wk_blend_read_back *readBack)
{
    if (readBack->target == readBack->context || readBack->textMode < kCGTextFillClip)
        return false;
    CGContextRef context = readBack->context;
    readBack->style = CGContextGetStyle(context);
    CFRetain(readBack->style);
    readBack->mode = CGContextGetBlendMode(context);
    CGContextSetStyle(context, NULL);
    CGContextSetBlendMode(context, kCGBlendModeNormal);
    CGContextSetTextDrawingMode(context, kCGTextClip);
    CGContextSetTextPosition(context, readBack->textPosition.x, readBack->textPosition.y);
    return true;
}

void wk_blendReadBackTextClipEnd(wk_blend_read_back *readBack)
{
    CGContextRef context = readBack->context;
    CGContextSetTextDrawingMode(context, readBack->textMode);
    CGContextSetBlendMode(context, readBack->mode);
    CGContextSetStyle(context, (CGStyleRef)readBack->style);
    CFRelease(readBack->style);
}

#define WK_READ_BACK_TEXT_DRAW(NAME, PARAMS, ARGUMENTS) \
    WK_POLYFILL_REPLACES("CoreGraphics", void, NAME, PARAMS) \
    { \
        wk_blend_read_back readBack; \
        CGContextRef original = context; \
        bool active = wk_blendReadBackBegin(context, &readBack); \
        if (active) \
            context = readBack.target; \
        WK_ORIGINAL(NAME) ARGUMENTS; \
        if (active) { \
            wk_blendReadBackEnd(&readBack); \
            context = original; \
            if (wk_blendReadBackTextClipBegin(&readBack)) { \
                WK_ORIGINAL(NAME) ARGUMENTS; \
                wk_blendReadBackTextClipEnd(&readBack); \
            } \
        } \
    }

#define WK_READ_BACK_DRAW(NAME, PARAMS, ARGUMENTS) \
    WK_POLYFILL_REPLACES("CoreGraphics", void, NAME, PARAMS) \
    { \
        wk_blend_read_back readBack; \
        bool active = wk_blendReadBackBegin(context, &readBack); \
        if (active) \
            context = readBack.target; \
        WK_ORIGINAL(NAME) ARGUMENTS; \
        if (active) \
            wk_blendReadBackEnd(&readBack); \
    }

WK_READ_BACK_DRAW(CGContextFillRect, (CGContextRef context, CGRect rect), (context, rect))
WK_READ_BACK_DRAW(CGContextFillRects, (CGContextRef context, const CGRect *rects, size_t count), (context, rects, count))
WK_READ_BACK_DRAW(CGContextFillPath, (CGContextRef context), (context))
WK_READ_BACK_DRAW(CGContextEOFillPath, (CGContextRef context), (context))
WK_READ_BACK_DRAW(CGContextStrokePath, (CGContextRef context), (context))
WK_READ_BACK_DRAW(CGContextDrawPath, (CGContextRef context, CGPathDrawingMode mode), (context, mode))
WK_READ_BACK_DRAW(CGContextStrokeRect, (CGContextRef context, CGRect rect), (context, rect))
WK_READ_BACK_DRAW(CGContextStrokeRectWithWidth, (CGContextRef context, CGRect rect, CGFloat width), (context, rect, width))
WK_READ_BACK_DRAW(CGContextFillEllipseInRect, (CGContextRef context, CGRect rect), (context, rect))
WK_READ_BACK_DRAW(CGContextStrokeEllipseInRect, (CGContextRef context, CGRect rect), (context, rect))
WK_READ_BACK_DRAW(CGContextDrawShading, (CGContextRef context, CGShadingRef shading), (context, shading))
WK_READ_BACK_DRAW(CGContextDrawLayerInRect, (CGContextRef context, CGRect rect, CGLayerRef layer), (context, rect, layer))
WK_READ_BACK_DRAW(CGContextDrawPDFPage, (CGContextRef context, CGPDFPageRef page), (context, page))
WK_READ_BACK_DRAW(CGContextDrawLayerAtPoint, (CGContextRef context, CGPoint point, CGLayerRef layer), (context, point, layer))
WK_READ_BACK_TEXT_DRAW(CGContextShowGlyphsAtPositions, (CGContextRef context, const CGGlyph *glyphs, const CGPoint *positions, size_t count), (context, glyphs, positions, count))
WK_READ_BACK_TEXT_DRAW(CGContextShowGlyphs, (CGContextRef context, const CGGlyph *glyphs, size_t count), (context, glyphs, count))
WK_READ_BACK_TEXT_DRAW(CGContextShowGlyphsAtPoint, (CGContextRef context, CGFloat x, CGFloat y, const CGGlyph *glyphs, size_t count), (context, x, y, glyphs, count))
WK_READ_BACK_TEXT_DRAW(CGContextShowGlyphsWithAdvances, (CGContextRef context, const CGGlyph *glyphs, const CGSize *advances, size_t count), (context, glyphs, advances, count))
WK_READ_BACK_TEXT_DRAW(CGContextShowText, (CGContextRef context, const char *string, size_t length), (context, string, length))
WK_READ_BACK_TEXT_DRAW(CGContextShowTextAtPoint, (CGContextRef context, CGFloat x, CGFloat y, const char *string, size_t length), (context, x, y, string, length))

// The display's Metal device, absent from 10.9 CoreGraphics along with Metal itself (see Metal.c). nil
// is the same "this display has no Metal device" answer MTLCreateSystemDefaultDevice gives, and ANGLE's
// GetGPUInformation falls through to its CGL/IOKit path on it.
WK_POLYFILL_ABSENT("CoreGraphics", id, CGDirectDisplayCopyCurrentMetalDevice, (CGDirectDisplayID displayID))
{ (void)displayID; return nil; }

// The 10.10+ non-varargs form of the scroll-wheel event constructor. 10.9 CoreGraphics exports only
// CGEventCreateScrollWheelEvent, which takes the same source, unit, wheel count and per-wheel deltas
// through a varargs list, so forwarding to it reproduces the entry point exactly.
WK_POLYFILL_ABSENT("CoreGraphics", CGEventRef, CGEventCreateScrollWheelEvent2, (CGEventSourceRef source, CGScrollEventUnit units, uint32_t wheelCount, int32_t wheel1, int32_t wheel2, int32_t wheel3))
{
    return CGEventCreateScrollWheelEvent(source, units, wheelCount, wheel1, wheel2, wheel3);
}
