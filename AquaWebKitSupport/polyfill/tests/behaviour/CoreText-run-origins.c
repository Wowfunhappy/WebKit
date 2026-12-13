// CTRunGetStatus reports kCTRunStatusHasOrigins exactly when CTRunGetBaseAdvancesAndOrigins hands back an
// origin off zero, and both agree with the geometry worked out glyph by glyph from the run's own arrays, for
// runs short and long, with and without positioned marks, in fonts with and without GDEF.
#include <ApplicationServices/ApplicationServices.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int failures;

static void check(bool ok, const char *what, const char *detail)
{
    if (!ok) {
        fprintf(stderr, "FAIL %s (%s)\n", what, detail);
        ++failures;
    }
}

static unsigned be16(const uint8_t *bytes)
{
    return (unsigned)bytes[0] << 8 | bytes[1];
}


// GDEF class 3 identifies marks, including marks with a nonzero hmtx advance.
static bool glyphIsMark(CFDataRef gdef, CGGlyph glyph, CGFloat nominalAdvance)
{
    if (!gdef)
        return !nominalAdvance;
    CFIndex length = CFDataGetLength(gdef);
    const uint8_t *bytes = CFDataGetBytePtr(gdef);
    if (length < 6)
        return false;
    unsigned offset = be16(bytes + 4);
    if (!offset || offset + 4 > length)
        return false;
    const uint8_t *classes = bytes + offset;
    unsigned format = be16(classes);
    if (format == 1) {
        if (offset + 6 > length)
            return false;
        unsigned start = be16(classes + 2);
        unsigned count = be16(classes + 4);
        return glyph >= start && glyph - start < count && offset + 6 + 2 * count <= length
            && be16(classes + 6 + 2 * (glyph - start)) == 3;
    }
    if (format == 2) {
        unsigned count = be16(classes + 2);
        if (offset + 4 + 6 * count > length)
            return false;
        for (unsigned i = 0; i < count; ++i) {
            const uint8_t *range = classes + 4 + 6 * i;
            if (glyph >= be16(range) && glyph <= be16(range + 2))
                return be16(range + 4) == 3;
        }
    }
    return false;
}

// The geometry worked out the long way: every array copied out of the run, every glyph visited.
static bool referenceGeometry(CTRunRef run, CFIndex count, CGSize *advances, CGPoint *origins)
{
    bool hasOrigins = false;
    if (!count)
        return false;
    CTRunGetAdvances(run, CFRangeMake(0, 0), advances);
    CFDictionaryRef attributes = CTRunGetAttributes(run);
    CTFontRef font = attributes ? (CTFontRef)CFDictionaryGetValue(attributes, kCTFontAttributeName) : NULL;
    bool horizontal = !attributes || CFDictionaryGetValue(attributes, kCTVerticalFormsAttributeName) != kCFBooleanTrue;
    if (!font || !horizontal)
        return false;
    CGGlyph *glyphs = malloc((size_t)count * sizeof(CGGlyph));
    CGSize *nominal = malloc((size_t)count * sizeof(CGSize));
    CGPoint *positions = malloc((size_t)count * sizeof(CGPoint));
    CTRunGetGlyphs(run, CFRangeMake(0, 0), glyphs);
    CTRunGetPositions(run, CFRangeMake(0, 0), positions);
    CTFontGetAdvancesForGlyphs(font, kCTFontOrientationHorizontal, glyphs, nominal, count);
    CGPoint end = CGPointMake(positions[count - 1].x + advances[count - 1].width, positions[count - 1].y + advances[count - 1].height);
    CFDataRef gdef = CTFontCopyTable(font, kCTFontTableGDEF, kCTFontTableOptionNoOptions);
    CFIndex firstBase = 0;
    while (firstBase < count && glyphIsMark(gdef, glyphs[firstBase], nominal[firstBase].width))
        ++firstBase;
    CGFloat pen = firstBase < count ? positions[firstBase].x : end.x;
    for (CFIndex i = 0; i < count; ++i) {
        origins[i] = CGPointMake(positions[i].x - pen, positions[i].y - end.y);
        hasOrigins |= origins[i].x != 0 || origins[i].y != 0;
        CGFloat nextPen = pen;
        if (!glyphIsMark(gdef, glyphs[i], nominal[i].width)) {
            CFIndex nextBase = i + 1;
            while (nextBase < count && glyphIsMark(gdef, glyphs[nextBase], nominal[nextBase].width))
                ++nextBase;
            nextPen = nextBase < count ? positions[nextBase].x : end.x;
        }
        advances[i] = CGSizeMake(nextPen - pen, 0);
        pen = nextPen;
    }
    if (gdef)
        CFRelease(gdef);
    free(positions);
    free(nominal);
    free(glyphs);
    return hasOrigins;
}

// Lays the text out in the font and checks every run; answers whether any run reported origins.
static bool checkString(const char *fontName, CFStringRef text, const char *utf8)
{
    CFStringRef name = CFStringCreateWithCString(NULL, fontName, kCFStringEncodingUTF8);
    CTFontRef font = CTFontCreateWithName(name, 24, NULL);
    CFRelease(name);
    const void *keys[] = { kCTFontAttributeName };
    const void *values[] = { font };
    CFDictionaryRef attributes = CFDictionaryCreate(NULL, keys, values, 1, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFAttributedStringRef string = CFAttributedStringCreate(NULL, text, attributes);
    CTLineRef line = CTLineCreateWithAttributedString(string);
    CFArrayRef runs = CTLineGetGlyphRuns(line);
    bool anyOrigins = false;
    for (CFIndex r = 0; r < CFArrayGetCount(runs); ++r) {
        CTRunRef run = (CTRunRef)CFArrayGetValueAtIndex(runs, r);
        CFIndex count = CTRunGetGlyphCount(run);
        // The status is asked before the geometry, and again after it.
        bool reported = CTRunGetStatus(run) & (1u << 4);
        CGSize *advances = calloc((size_t)count + 1, sizeof(CGSize));
        CGPoint *origins = calloc((size_t)count + 1, sizeof(CGPoint));
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wunguarded-availability"
        CTRunGetBaseAdvancesAndOrigins(run, CFRangeMake(0, 0), advances, origins);
#pragma clang diagnostic pop
        bool offZero = false;
        for (CFIndex i = 0; i < count; ++i)
            offZero |= origins[i].x != 0 || origins[i].y != 0;
        CGSize *expectedAdvances = calloc((size_t)count + 1, sizeof(CGSize));
        CGPoint *expectedOrigins = calloc((size_t)count + 1, sizeof(CGPoint));
        bool expected = referenceGeometry(run, count, expectedAdvances, expectedOrigins);
        check(reported == expected, "status bit matches the reference", utf8);
        check(!memcmp(advances, expectedAdvances, (size_t)count * sizeof(CGSize)), "base advances match the reference", utf8);
        check(!memcmp(origins, expectedOrigins, (size_t)count * sizeof(CGPoint)), "origins match the reference", utf8);
        free(expectedOrigins);
        free(expectedAdvances);
        check(reported == offZero, "status bit matches the origins", utf8);
        check((bool)(CTRunGetStatus(run) & (1u << 4)) == reported, "status bit is stable", utf8);
        anyOrigins |= reported;
        free(origins);
        free(advances);
    }
    CFRelease(line);
    CFRelease(string);
    CFRelease(attributes);
    CFRelease(font);
    return anyOrigins;
}

static bool checkRuns(const char *fontName, const char *utf8, int repeat)
{
    CFMutableStringRef text = CFStringCreateMutable(NULL, 0);
    CFStringRef unit = CFStringCreateWithCString(NULL, utf8, kCFStringEncodingUTF8);
    for (int i = 0; i < repeat; ++i)
        CFStringAppend(text, unit);
    CFRelease(unit);
    bool anyOrigins = checkString(fontName, text, utf8);
    CFRelease(text);
    return anyOrigins;
}

// A base letter under each mark of a block, so the fonts CoreText picks answer for every mark class they hold.
static bool checkMarks(const char *fontName, UniChar base, UniChar firstMark, UniChar lastMark)
{
    CFMutableStringRef text = CFStringCreateMutable(NULL, 0);
    for (UniChar mark = firstMark; mark <= lastMark; ++mark) {
        const UniChar pair[] = { base, mark, ' ' };
        CFStringAppendCharacters(text, pair, 3);
    }
    bool anyOrigins = checkString(fontName, text, fontName);
    CFRelease(text);
    return anyOrigins;
}

int main(void)
{
    check(!checkRuns("Helvetica", "Hello, world. ", 1), "plain Latin has no origins", "Helvetica");
    check(!checkRuns("Helvetica Neue", "A longer line of plain text. ", 20), "long plain Latin has no origins", "Helvetica Neue");
    check(!checkRuns("Courier", "No GDEF table here. ", 12), "a font without GDEF has no origins for plain text", "Courier");
    bool marks = false;
    marks |= checkRuns("Geeza Pro", "\xD8\xA8\xD9\x90\xD8\xB3\xD9\x92\xD9\x85\xD9\x90 ", 1);
    marks |= checkRuns("Thonburi", "\xE0\xB8\x97\xE0\xB8\xB5\xE0\xB9\x88\xE0\xB8\x99\xE0\xB8\xB5\xE0\xB9\x88 ", 1);
    marks |= checkRuns("Helvetica", "e\xCC\x81o\xCC\x88u\xCC\x82 ", 1);
    marks |= checkRuns("Thonburi", "\xE0\xB8\x97\xE0\xB8\xB5\xE0\xB9\x88\xE0\xB8\x99\xE0\xB8\xB5\xE0\xB9\x88 ", 60);
    marks |= checkRuns("Courier", "e\xCC\x81o\xCC\x88u\xCC\x82 ", 40);
    const char *fonts[] = { "Helvetica", "Times New Roman", "Arial", "Lucida Grande", "Geeza Pro", "Arial Hebrew",
        "Thonburi", "Devanagari Sangam MN", "Hoefler Text", "Courier" };
    for (size_t i = 0; i < sizeof(fonts) / sizeof(*fonts); ++i) {
        marks |= checkMarks(fonts[i], 'a', 0x0300, 0x036F);
        marks |= checkMarks(fonts[i], 0x05D1, 0x0591, 0x05C7);
        marks |= checkMarks(fonts[i], 0x0628, 0x064B, 0x065F);
        marks |= checkMarks(fonts[i], 0x0915, 0x0900, 0x094D);
        marks |= checkMarks(fonts[i], 0x0E01, 0x0E31, 0x0E4E);
    }
    check(marks, "positioned marks report origins", "every font");
    if (failures)
        return 1;
    return 0;
}
