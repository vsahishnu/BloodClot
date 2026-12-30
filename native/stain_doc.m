// The document: its pixels, what is drawn on it, reading it, and painting it for the window and for files.
#import "stain_area.h"
#import "stain_mac.h"
#import <CoreText/CoreText.h>
#import <IOSurface/IOSurface.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

// Rasters by number, from 1, each a CGImage. The page is a part of one of them.
static NSMutableArray *g_rasters;
static CGImageRef g_doc;
static CGFloat g_scale = 1;
// Grows whenever the page or its marks change, so that nothing kept from before is used.
static uint64_t g_version;
// The part of the page's plane that leaves the app, and what it is laid on. Lengths of the backdrop are in points.
static CGRect g_extent;
static uint64_t g_back;
static double g_back_pad, g_back_radius;
static BOOL g_back_shadow;
// Pictures added to the page, by number from 1.
static NSMutableArray *g_pictures;
static BOOL g_adding;
// Documents put aside, by number: their rasters, pictures and scale.
static NSMutableDictionary<NSNumber *, NSArray *> *g_shelf;
static uint64_t g_number, g_numbers;
// Hidden areas as they were last worked out.
static NSMutableDictionary<NSString *, id> *g_hidden;
// Everything drawn on the page, and the same without what is being changed, which floats in the view.
static NSData *g_marks, *g_shown;
// The page as RGBA, made when it is first read.
static uint8_t *g_px;
static long g_w, g_h;

static void changed(void) {
    g_version++;
    free(g_px);
    g_px = NULL;
    [g_hidden removeAllObjects];
}

static void show_page(CGImageRef img) {
    CGImageRetain(img);
    CGImageRelease(g_doc);
    g_doc = img;
    g_w = (long)CGImageGetWidth(img);
    g_h = (long)CGImageGetHeight(img);
    g_extent = CGRectMake(0, 0, (CGFloat)g_w, (CGFloat)g_h);
    changed();
}

void bs_add_next(uint64_t on) { g_adding = on != 0; }

uint64_t bs_picture_size(void) {
    CGImageRef img = (__bridge CGImageRef)g_pictures.lastObject;
    return img ? (uint64_t)CGImageGetWidth(img) << 32 | (uint64_t)CGImageGetHeight(img) : 0;
}

uint64_t bs_pictures(void) { return g_pictures.count; }

static void put_aside(void) {
    if (!g_doc) return;
    if (!g_shelf) g_shelf = [NSMutableDictionary dictionary];
    g_shelf[@(g_number)] = @[ g_rasters, g_pictures ?: [NSMutableArray array], @(g_scale) ];
}

uint64_t bs_doc_number(void) { return g_number; }

int32_t bs_doc_recall(uint64_t number) {
    NSArray *old = g_shelf[@(number)];
    if (!old) return 0;
    put_aside();
    g_number = number;
    g_rasters = old[0];
    g_pictures = old[1];
    g_scale = [old[2] doubleValue];
    g_marks = g_shown = nil;
    g_back = 0;
    show_page((__bridge CGImageRef)g_rasters.lastObject);
    [g_shelf removeObjectForKey:@(number)];
    return 1;
}

void bs_doc_forget(uint64_t number) { [g_shelf removeObjectForKey:@(number)]; }

// Everything captured or opened ends up here. While something is being added, the document stays.
void bs_doc_set(CGImageRef img, CGFloat scale) {
    if (g_adding && g_doc) {
        if (!g_pictures) g_pictures = [NSMutableArray array];
        [g_pictures addObject:(__bridge id)img];
        return;
    }
    put_aside();
    g_number = ++g_numbers;
    g_pictures = nil;
    g_back = 0;
    g_rasters = [NSMutableArray arrayWithObject:(__bridge id)img];
    g_scale = scale > 0 ? scale : 1;
    g_marks = g_shown = nil;
    show_page(img);
}

CGImageRef bs_doc(void) { return g_doc; }
double bs_doc_scale(void) { return g_scale; }

uint64_t bs_raster_size(void) {
    CGImageRef img = (__bridge CGImageRef)g_rasters.lastObject;
    return img ? (uint64_t)CGImageGetWidth(img) << 32 | (uint64_t)CGImageGetHeight(img) : 0;
}

int32_t bs_page(uint64_t raster, uint64_t x, uint64_t y, uint64_t w, uint64_t h) {
    if (raster < 1 || raster > g_rasters.count || !w || !h) return 0;
    CGImageRef img = (__bridge CGImageRef)g_rasters[raster - 1];
    CGImageRef part = CGImageCreateWithImageInRect(img, CGRectMake((CGFloat)x, (CGFloat)y, (CGFloat)w, (CGFloat)h));
    if (!part) return 0;
    show_page(part);
    CGImageRelease(part);
    return 1;
}

static CGContextRef canvas(size_t w, size_t h, CGImageRef like) CF_RETURNS_RETAINED {
    CGColorSpaceRef space = CGImageGetColorSpace(like);
    BOOL usable = space && CGColorSpaceGetModel(space) == kCGColorSpaceModelRGB && CGColorSpaceSupportsOutput(space);
    CGColorSpaceRef own = usable ? CGColorSpaceRetain(space) : CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(NULL, w, h, 8, 0, own, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(own);
    return c;
}

static uint64_t keep(CGContextRef c) {
    CGImageRef img = CGBitmapContextCreateImage(c);
    CGContextRelease(c);
    if (!img) return 0;
    [g_rasters addObject:(__bridge id)img];
    CGImageRelease(img);
    return g_rasters.count;
}

uint64_t bs_turned(uint64_t clockwise) {
    CGImageRef img = g_doc;
    if (!img) return 0;
    CGFloat w = (CGFloat)CGImageGetWidth(img), h = (CGFloat)CGImageGetHeight(img);
    CGContextRef c = canvas((size_t)h, (size_t)w, img);
    if (!c) return 0;
    if (clockwise) {
        CGContextTranslateCTM(c, 0, w);
        CGContextRotateCTM(c, -M_PI_2);
    } else {
        CGContextTranslateCTM(c, h, 0);
        CGContextRotateCTM(c, M_PI_2);
    }
    CGContextDrawImage(c, CGRectMake(0, 0, w, h), img);
    return keep(c);
}

uint64_t bs_resized(uint64_t w, uint64_t h) {
    if (!g_doc || !w || !h || w > 32768 || h > 32768) return 0;
    CGContextRef c = canvas(w, h, g_doc);
    if (!c) return 0;
    CGContextSetInterpolationQuality(c, kCGInterpolationHigh);
    CGContextDrawImage(c, CGRectMake(0, 0, (CGFloat)w, (CGFloat)h), g_doc);
    return keep(c);
}

#pragma mark - Opening

static BOOL take(CGImageSourceRef src) {
    if (!src) return NO;
    CGImageRef img = CGImageSourceCreateImageAtIndex(src, 0, (__bridge CFDictionaryRef)@{(id)kCGImageSourceShouldCacheImmediately : @YES});
    NSDictionary *about = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src, 0, NULL));
    CFRelease(src);
    if (!img) return NO;
    double dpi = [about[(id)kCGImagePropertyDPIWidth] doubleValue];
    bs_doc_set(img, dpi >= 72 ? round(dpi / 72) : 1);
    CGImageRelease(img);
    return YES;
}

BOOL bs_doc_read(NSURL *file) { return take(CGImageSourceCreateWithURL((__bridge CFURLRef)file, NULL)); }

int32_t bs_doc_open(const uint8_t *path, size_t len) {
    @autoreleasepool {
        if (!path || !len) return 0;
        NSString *p = [[NSString alloc] initWithBytes:path length:len encoding:NSUTF8StringEncoding];
        return p.length && bs_doc_read([NSURL fileURLWithPath:p]) ? 1 : 0;
    }
}

int32_t bs_doc_choose(void) {
    @autoreleasepool {
        NSOpenPanel *p = [NSOpenPanel openPanel];
        p.allowedContentTypes = @[ UTTypeImage ];
        [NSApp activateIgnoringOtherApps:YES];
        return [p runModal] == NSModalResponseOK && p.URL && bs_doc_read(p.URL) ? 1 : 0;
    }
}

int32_t bs_doc_paste(void) {
    @autoreleasepool {
        NSPasteboard *b = NSPasteboard.generalPasteboard;
        NSURL *file = [b readObjectsForClasses:@[ NSURL.class ] options:@{NSPasteboardURLReadingFileURLsOnlyKey : @YES}].firstObject;
        if (file && bs_doc_read(file)) return 1;
        NSString *type = [b availableTypeFromArray:@[ NSPasteboardTypePNG, NSPasteboardTypeTIFF, @"public.jpeg", @"public.heic" ]];
        NSData *data = type ? [b dataForType:type] : nil;
        return data && take(CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL)) ? 1 : 0;
    }
}

#pragma mark - Reading

static BOOL readable(void) {
    if (g_px) return YES;
    if (!g_doc || !(g_px = calloc((size_t)g_w * (size_t)g_h, 4))) return NO;
    // In the picture's own colors, as designers expect to read them.
    CGColorSpaceRef rgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(g_px, (size_t)g_w, (size_t)g_h, 8, (size_t)g_w * 4, rgb, (CGBitmapInfo)kCGImageAlphaNoneSkipLast);
    CGColorSpaceRelease(rgb);
    if (c) CGContextDrawImage(c, CGRectMake(0, 0, (CGFloat)g_w, (CGFloat)g_h), g_doc);
    CGContextRelease(c);
    return c != NULL;
}

static inline const uint8_t *at(long x, long y) { return g_px + (y * g_w + x) * 4; }
static inline int64_t rgb_of(const uint8_t *p) { return (int64_t)p[0] << 16 | p[1] << 8 | p[2]; }
static inline BOOL near(const uint8_t *a, const uint8_t *b, int tolerance) {
    return abs(a[0] - b[0]) <= tolerance && abs(a[1] - b[1]) <= tolerance && abs(a[2] - b[2]) <= tolerance;
}
static BOOL inside(double x, double y) { return x >= 0 && y >= 0 && x < (double)g_w && y < (double)g_h && readable(); }
static inline double light(const uint8_t *p) { return 0.299 * p[0] + 0.587 * p[1] + 0.114 * p[2]; }

// Whole pixels of an area, kept within the page.
static BOOL pixels(double x, double y, double w, double h, long r[4]) {
    if (!readable()) return NO;
    r[0] = MAX(0, lround(x)), r[1] = MAX(0, lround(y)), r[2] = MIN(g_w, lround(x + w)), r[3] = MIN(g_h, lround(y + h));
    return r[2] > r[0] && r[3] > r[1];
}

int64_t bs_pixel(double x, double y) { return inside(x, y) ? rgb_of(at((long)x, (long)y)) : -1; }

int64_t bs_average(double x, double y, double w, double h) {
    long r[4];
    if (!pixels(x, y, w, h, r)) return -1;
    uint64_t sum[3] = {0}, n = (uint64_t)((r[2] - r[0]) * (r[3] - r[1]));
    for (long j = r[1]; j < r[3]; j++)
        for (long i = r[0]; i < r[2]; i++)
            for (int k = 0; k < 3; k++) sum[k] += at(i, j)[k];
    uint8_t mean[3];
    for (int k = 0; k < 3; k++) mean[k] = (uint8_t)((sum[k] + n / 2) / n);
    return rgb_of(mean);
}

int64_t bs_darkest(double x, double y, double reach) {
    long r[4];
    if (!inside(x, y) || !pixels(x - reach, y - reach, reach * 2, reach * 2, r)) return -1;
    const uint8_t *best = at((long)x, (long)y);
    for (long j = r[1]; j < r[3]; j++)
        for (long i = r[0]; i < r[2]; i++)
            if (light(at(i, j)) < light(best)) best = at(i, j);
    return rgb_of(best);
}

static void fill(double *out, long x0, long y0, long x1, long y1) {
    out[0] = (double)x0, out[1] = (double)y0, out[2] = (double)(x1 - x0), out[3] = (double)(y1 - y0);
}

int32_t bs_flood(double x, double y, double *out, size_t len) {
    if (len < 4 || !inside(x, y)) return 0;
    uint8_t *seen = calloc((size_t)g_w * (size_t)g_h, 1);
    size_t room = 1024, n = 0;
    long(*todo)[2] = malloc(room * sizeof *todo);
    if (!seen || !todo) {
        free(seen);
        free(todo);
        return 0;
    }
    const uint8_t *want = at((long)x, (long)y);
    long x0 = (long)x, y0 = (long)y, x1 = x0 + 1, y1 = y0 + 1;
    todo[n][0] = x0, todo[n++][1] = y0;
    BOOL ok = YES;
    while (n && ok) {
        n--;
        long i = todo[n][0], j = todo[n][1], a = i, b = i;
        if (seen[j * g_w + i]) continue;
        while (a > 0 && !seen[j * g_w + a - 1] && near(at(a - 1, j), want, 6)) a--;
        while (b + 1 < g_w && !seen[j * g_w + b + 1] && near(at(b + 1, j), want, 6)) b++;
        memset(seen + j * g_w + a, 1, (size_t)(b - a + 1));
        x0 = MIN(x0, a), x1 = MAX(x1, b + 1), y0 = MIN(y0, j), y1 = MAX(y1, j + 1);
        for (long up = j - 1; up <= j + 1 && ok; up += 2) {
            if (up < 0 || up >= g_h) continue;
            BOOL run = NO;
            for (long k = a; k <= b && ok; k++) {
                BOOL hit = !seen[up * g_w + k] && near(at(k, up), want, 6);
                if (hit && !run) {
                    if (n == room) {
                        void *more = realloc(todo, (room *= 2) * sizeof *todo);
                        if (!more) ok = NO;
                        else todo = more;
                    }
                    if (ok) todo[n][0] = k, todo[n++][1] = up;
                }
                run = hit;
            }
        }
    }
    free(seen);
    free(todo);
    if (ok) fill(out, x0, y0, x1, y1);
    return ok ? 1 : 0;
}

// Whether a row or column of an area is all of one color.
static BOOL plain(long fixed, long from, long to, BOOL row, const uint8_t *want) {
    for (long k = from; k < to; k++)
        if (!near(row ? at(k, fixed) : at(fixed, k), want, 10)) return NO;
    return YES;
}

int32_t bs_snap(double x, double y, double w, double h, uint64_t edges, double *out, size_t len) {
    long r[4];
    if (len < 4 || !pixels(x, y, w, h, r)) return 0;
    // Each edge moves in over what is plain, or out until it is. Two rounds, as one edge changes what the next one sees.
    for (int round = 0; round < 2; round++) {
        for (int e = 0; e < 4; e++) {
            if (!(edges >> e & 1)) continue;
            BOOL row = e & 1;
            long from = row ? r[0] : r[1], to = row ? r[2] : r[3], in = e < 2 ? 1 : -1, other = e < 2 ? r[e + 2] : r[e - 2];
            long line = e < 2 ? r[e] : r[e] - 1, end = e < 2 ? other : other - 1, limit = e < 2 ? -1 : (row ? g_h : g_w);
            const uint8_t *want = row ? at(from, line) : at(line, from);
            if (plain(line, from, to, row, want)) {
                long k = line;
                while (k != end && plain(k, from, to, row, want)) k += in;
                // Nothing but one color: there is nothing to fit to.
                if (k == end) return 0;
                r[e] = e < 2 ? k : k + 1;
            } else if (round == 0) {
                long k = line - in;
                for (int steps = 0; k != limit && steps < 400; steps++, k -= in) {
                    const uint8_t *here = row ? at(from, k) : at(k, from);
                    if (plain(k, from, to, row, here)) break;
                }
                if (k != limit) r[e] = e < 2 ? k + 1 : k;
            }
        }
    }
    fill(out, r[0], r[1], r[2], r[3]);
    return 1;
}

int32_t bs_reach(double x, double y, uint64_t down, double tolerance, double *out, size_t len) {
    if (len < 2 || !inside(x, y)) return 0;
    long i = (long)x, j = (long)y, a = down ? j : i, b = a, end = down ? g_h : g_w;
    const uint8_t *want = at(i, j);
    while (a > 0 && near(down ? at(i, a - 1) : at(a - 1, j), want, (int)tolerance)) a--;
    while (b + 1 < end && near(down ? at(i, b + 1) : at(b + 1, j), want, (int)tolerance)) b++;
    out[0] = (double)a, out[1] = (double)(b + 1);
    return 1;
}

int64_t bs_two_colors(double x, double y, double w, double h) {
    long r[4];
    if (!pixels(x, y, w, h, r)) return -1;
    enum { N = 1 << 15 };
    uint32_t *count = calloc(N, sizeof *count);
    int64_t *last = calloc(N, sizeof *last);
    if (!count || !last) {
        free(count);
        free(last);
        return -1;
    }
    uint64_t total = 0;
    for (long j = r[1]; j < r[3]; j++) {
        for (long i = r[0]; i < r[2]; i++, total++) {
            const uint8_t *p = at(i, j);
            int k = (p[0] >> 3) << 10 | (p[1] >> 3) << 5 | p[2] >> 3;
            count[k]++;
            last[k] = rgb_of(p);
        }
    }
    int back = 0, letters = -1;
    for (int k = 1; k < N; k++)
        if (count[k] > count[back]) back = k;
    uint8_t b[3] = {(uint8_t)(last[back] >> 16), (uint8_t)(last[back] >> 8), (uint8_t)last[back]};
    double far = 0;
    // The color furthest from the background, among those that aren't just a stray pixel.
    for (int k = 0; k < N; k++) {
        if (k == back || (uint64_t)count[k] * 500 < total) continue;
        uint8_t c[3] = {(uint8_t)(last[k] >> 16), (uint8_t)(last[k] >> 8), (uint8_t)last[k]};
        if (fabs(light(c) - light(b)) > far) far = fabs(light(c) - light(b)), letters = k;
    }
    int64_t out = letters < 0 ? -1 : last[back] << 32 | last[letters];
    free(count);
    free(last);
    return out;
}

void bs_copy_text(const uint8_t *text, size_t len) {
    @autoreleasepool {
        NSString *t = [[NSString alloc] initWithBytes:text length:len encoding:NSUTF8StringEncoding];
        [NSPasteboard.generalPasteboard clearContents];
        [NSPasteboard.generalPasteboard setString:t ?: @"" forType:NSPasteboardTypeString];
    }
}

#pragma mark - Painting

void bs_marks(const double *marks, size_t len) { g_marks = len ? [NSData dataWithBytes:marks length:len * sizeof(double)] : nil; }

void bs_marks_shown(const double *marks, size_t len) {
    NSData *now = [NSData dataWithBytes:marks length:len * sizeof(double)];
    if ([now isEqual:g_shown]) return;
    g_shown = now;
    g_version++;
}

void bs_extent(double x, double y, double w, double h) {
    CGRect now = CGRectMake(x, y, w, h);
    if (CGRectEqualToRect(now, g_extent)) return;
    g_extent = now;
    g_version++;
}

void bs_backdrop(uint64_t kind, double pad, double radius, uint64_t shadow) {
    if (g_back == kind && g_back_pad == pad && g_back_radius == radius && g_back_shadow == (shadow != 0)) return;
    g_back = kind;
    g_back_pad = pad;
    g_back_radius = radius;
    g_back_shadow = shadow != 0;
    g_version++;
}

static CGColorRef red(CGFloat alpha) { return [NSColor colorWithSRGBRed:0.863 green:0.122 blue:0.227 alpha:alpha].CGColor; }

static CGColorRef ink(double rgb, CGFloat alpha) {
    long c = (long)rgb;
    return [NSColor colorWithSRGBRed:(c >> 16 & 255) / 255.0 green:(c >> 8 & 255) / 255.0 blue:(c & 255) / 255.0 alpha:alpha].CGColor;
}

// White or black, whichever is read better on a color.
static NSColor *on_top_of(double rgb) {
    long c = (long)rgb;
    return 0.299 * (c >> 16 & 255) + 0.587 * (c >> 8 & 255) + 0.114 * (c & 255) > 165 ? NSColor.blackColor : NSColor.whiteColor;
}

// Pictures and letters are drawn upwards, everything else here downwards from the top left.
static void picture(CGContextRef c, CGImageRef img, CGRect r) {
    CGContextSaveGState(c);
    CGContextTranslateCTM(c, 0, r.origin.y * 2 + r.size.height);
    CGContextScaleCTM(c, 1, -1);
    CGContextDrawImage(c, r, img);
    CGContextRestoreGState(c);
}

static void letters(CGContextRef c, NSString *text, NSFont *font, NSColor *color, CGPoint at) {
    CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)[[NSAttributedString alloc] initWithString:text attributes:@{NSFontAttributeName : font, NSForegroundColorAttributeName : color}]);
    CGContextSetTextMatrix(c, CGAffineTransformMakeScale(1, -1));
    CGContextSetTextPosition(c, at.x, at.y + font.ascender);
    CTLineDraw(line, c);
    CFRelease(line);
}

static CGSize extent_of(NSString *text, NSFont *font) {
    return CGSizeMake([text sizeWithAttributes:@{NSFontAttributeName : font}].width, font.ascender - font.descender);
}

// A number on a plate, centered on a point.
static void plate(CGContextRef c, NSString *text, CGPoint mid, CGFloat one, double rgb) {
    NSFont *font = [NSFont monospacedDigitSystemFontOfSize:12 * one weight:NSFontWeightSemibold];
    CGSize s = extent_of(text, font);
    CGPathRef round = CGPathCreateWithRoundedRect(CGRectMake(mid.x - s.width / 2 - 5 * one, mid.y - s.height / 2 - 2 * one, s.width + 10 * one, s.height + 4 * one), 4 * one, 4 * one, NULL);
    CGContextAddPath(c, round);
    CGPathRelease(round);
    CGContextSetFillColorWithColor(c, ink(rgb, 1));
    CGContextFillPath(c);
    letters(c, text, font, on_top_of(rgb), CGPointMake(mid.x - s.width / 2, mid.y - s.height / 2));
}

static void segment(CGContextRef c, CGFloat x0, CGFloat y0, CGFloat x1, CGFloat y1) {
    CGContextMoveToPoint(c, x0, y0);
    CGContextAddLineToPoint(c, x1, y1);
}

#pragma mark Text

static const CGFloat kLine = 1.3;

// looks: 0 plain, 1 on a label, 2 by hand.
static NSFont *text_font(CGFloat size, int look) {
    NSFont *hand = look == 2 ? [NSFont fontWithName:@"ChalkboardSE-Bold" size:size] : nil;
    return hand ?: [NSFont systemFontOfSize:size weight:NSFontWeightSemibold];
}

void bs_text_size(const uint8_t *text, size_t len, double size, uint64_t look, double *out, size_t n) {
    if (n < 2) return;
    @autoreleasepool {
        NSString *all = len ? [[NSString alloc] initWithBytes:text length:len encoding:NSUTF8StringEncoding] : @"";
        NSFont *font = text_font(size, (int)look);
        BOOL label = look == 1;
        NSArray<NSString *> *lines = [all ?: @"" componentsSeparatedByString:@"\n"];
        CGFloat w = size * 0.3;
        for (NSString *l in lines) w = MAX(w, extent_of(l, font).width);
        CGFloat pad = label ? size * 0.4 : 0;
        out[0] = ceil(w + pad * 2);
        out[1] = ceil(size * kLine * (CGFloat)lines.count + pad);
    }
}

static void draw_text(CGContextRef c, const uint8_t *bytes, size_t len, CGRect r, double rgb, CGFloat size, int look, long caret) {
    BOOL label = look == 1;
    NSString *all = [[NSString alloc] initWithBytes:bytes length:len encoding:NSUTF8StringEncoding] ?: @"";
    NSFont *font = text_font(size, look);
    NSColor *color = label ? on_top_of(rgb) : [NSColor colorWithCGColor:ink(rgb, 1)];
    CGFloat pad = label ? size * 0.4 : 0, y = r.origin.y + pad / 2;
    if (label) {
        CGPathRef round = CGPathCreateWithRoundedRect(r, MIN(size * 0.3, r.size.width / 2), MIN(size * 0.3, r.size.height / 2), NULL);
        CGContextAddPath(c, round);
        CGPathRelease(round);
        CGContextSetFillColorWithColor(c, ink(rgb, 1));
        CGContextFillPath(c);
    }
    long before = 0;
    for (NSString *l in [all componentsSeparatedByString:@"\n"]) {
        if (!label) {
            // A faint edge keeps bare letters readable on a ground of their own color.
            CGContextSaveGState(c);
            CGContextSetShadowWithColor(c, CGSizeZero, size * 0.12, [on_top_of(rgb) colorWithAlphaComponent:0.55].CGColor);
            letters(c, l, font, color, CGPointMake(r.origin.x + pad, y));
            CGContextRestoreGState(c);
        } else {
            letters(c, l, font, color, CGPointMake(r.origin.x + pad, y));
        }
        long bytes_here = (long)[l lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
        if (caret >= before && caret <= before + bytes_here) {
            NSString *left = [[NSString alloc] initWithBytes:bytes + before length:(NSUInteger)(caret - before) encoding:NSUTF8StringEncoding] ?: @"";
            CGFloat x = r.origin.x + pad + extent_of(left, font).width;
            CGContextSetFillColorWithColor(c, color.CGColor);
            CGContextFillRect(c, CGRectMake(x, y, MAX(size * 0.06, 1), size * kLine));
        }
        before += bytes_here + 1;
        y += size * kLine;
    }
}

#pragma mark Hiding

// Fills an area from the pixels around it, each side counting more the nearer it is.
static void mended(uint8_t *out, long x, long y, long w, long h) {
    long l = MAX(x - 1, 0), r = MIN(x + w, g_w - 1), t = MAX(y - 1, 0), b = MIN(y + h, g_h - 1);
    for (long j = 0; j < h; j++) {
        for (long i = 0; i < w; i++) {
            const uint8_t *side[4] = {at(l, y + j), at(r, y + j), at(x + i, t), at(x + i, b)};
            // An area at the edge of the picture has nothing to go by there.
            double part[4] = {x > 0 ? 1.0 / (double)(i + 1) : 0, x + w < g_w ? 1.0 / (double)(w - i) : 0, y > 0 ? 1.0 / (double)(j + 1) : 0, y + h < g_h ? 1.0 / (double)(h - j) : 0};
            double sum = part[0] + part[1] + part[2] + part[3];
            for (int k = 0; k < 3; k++) {
                double v = 0;
                for (int s = 0; s < 4; s++) v += part[s] * side[s][k];
                out[(j * w + i) * 4 + k] = sum > 0 ? (uint8_t)(v / sum + 0.5) : 128;
            }
            out[(j * w + i) * 4 + 3] = 255;
        }
    }
}

static CGContextRef small_canvas(void *px, long w, long h) CF_RETURNS_RETAINED {
    CGColorSpaceRef rgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(px, (size_t)w, (size_t)h, 8, (size_t)w * 4, rgb, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(rgb);
    return c;
}

// Shrinks and enlarges an area. What is lost on the way is gone from the file too, so it can't be read back.
static void coarsened(uint8_t *px, long w, long h, CGFloat cell, BOOL smooth) {
    long sw = MAX(1, lround(w / cell)), sh = MAX(1, lround(h / cell));
    CGContextRef full = small_canvas(px, w, h), less = small_canvas(NULL, sw, sh);
    if (full && less) {
        CGImageRef img = CGBitmapContextCreateImage(full);
        CGContextSetInterpolationQuality(less, kCGInterpolationHigh);
        CGContextDrawImage(less, CGRectMake(0, 0, (CGFloat)sw, (CGFloat)sh), img);
        CGImageRelease(img);
        img = CGBitmapContextCreateImage(less);
        CGContextSetInterpolationQuality(full, smooth ? kCGInterpolationHigh : kCGInterpolationNone);
        CGContextDrawImage(full, CGRectMake(0, 0, (CGFloat)w, (CGFloat)h), img);
        CGImageRelease(img);
    }
    CGContextRelease(full);
    CGContextRelease(less);
}

// looks: 0 pixelate, 1 blur, 2 erase, 3 blur text, 4 erase text.
static CGImageRef hidden(CGRect area, CGFloat strength, int look) {
    long r[4];
    if (!pixels(area.origin.x, area.origin.y, area.size.width, area.size.height, r)) return NULL;
    NSString *key = [NSString stringWithFormat:@"%ld %ld %ld %ld %.1f %d", r[0], r[1], r[2], r[3], strength, look];
    id kept = g_hidden[key];
    if (kept) return (__bridge CGImageRef)kept;
    long w = r[2] - r[0], h = r[3] - r[1];
    uint8_t *px = malloc((size_t)(w * h) * 4), *plain = look >= 2 ? malloc((size_t)(w * h) * 4) : NULL;
    if (!px || (look >= 2 && !plain)) {
        free(px);
        free(plain);
        return NULL;
    }
    for (long j = 0; j < h; j++) memcpy(px + j * w * 4, at(r[0], r[1] + j), (size_t)w * 4);
    if (plain) mended(plain, r[0], r[1], w, h);
    if (look == 2) {
        memcpy(px, plain, (size_t)(w * h) * 4);
    } else if (look < 2) {
        coarsened(px, w, h, strength * g_scale * 2.2, look == 1);
    } else {
        // Letters are what differs from the ground, with the soft pixels around them.
        uint8_t *mask = calloc((size_t)(w * h), 1), *over = look == 3 ? malloc((size_t)(w * h) * 4) : NULL;
        if (over) {
            memcpy(over, px, (size_t)(w * h) * 4);
            coarsened(over, w, h, strength * g_scale * 2.2, NO);
        }
        // Wide enough to close the gaps between letters when they are blurred: their outline alone could be read.
        long wide = MAX(1, lround(look == 3 ? strength * g_scale * 1.1 : g_scale));
        for (long j = 0; mask && j < h; j++)
            for (long i = 0; i < w; i++)
                if (!near(px + (j * w + i) * 4, plain + (j * w + i) * 4, 26))
                    for (long b = MAX(0, j - wide); b <= MIN(h - 1, j + wide); b++) memset(mask + b * w + MAX(0, i - wide), 1, (size_t)(MIN(w - 1, i + wide) - MAX(0, i - wide) + 1));
        for (long k = 0; mask && k < w * h; k++)
            if (mask[k]) memcpy(px + k * 4, (over ?: plain) + k * 4, 4);
        free(mask);
        free(over);
    }
    CGContextRef c = small_canvas(px, w, h);
    CGImageRef img = c ? CGBitmapContextCreateImage(c) : NULL;
    CGContextRelease(c);
    free(px);
    free(plain);
    if (!img) return NULL;
    if (!g_hidden) g_hidden = [NSMutableDictionary dictionary];
    if (g_hidden.count > 40) [g_hidden removeAllObjects];
    g_hidden[key] = (__bridge id)img;
    CGImageRelease(img);
    return (__bridge CGImageRef)g_hidden[key];
}

#pragma mark Marks

typedef struct {
    int kind;
    double x0, y0, x1, y1, color, width, style, value, value2;
    long caret;
    const double *path;
    size_t points, len;
    const double *text;
} Mark;

// Reads the next mark. What only floats in the view has no more than its place.
static BOOL next(const double *m, size_t n, size_t *i, Mark *out) {
    if (*i + 5 > n) return NO;
    const double *a = m + *i;
    *out = (Mark){.kind = (int)a[0], .x0 = a[1], .y0 = a[2], .x1 = a[3], .y1 = a[4]};
    if (out->kind == BS_MARK_SELECT || out->kind == BS_MARK_HINT || out->kind == BS_MARK_KNOB) {
        *i += 5;
        return YES;
    }
    if (*i + 13 > n) return NO;
    out->color = a[5], out->width = a[6], out->style = a[7], out->value = a[8], out->value2 = a[9], out->caret = (long)a[10];
    size_t points = (size_t)a[11];
    if (*i + 13 + points > n) return NO;
    out->path = a + 12, out->points = points / 2, out->len = (size_t)a[12 + points], out->text = a + 13 + points;
    *i += 13 + points + out->len;
    return *i <= n;
}

static CGRect rect_of(const Mark *m) { return CGRectStandardize(CGRectMake(m->x0, m->y0, m->x1 - m->x0, m->y1 - m->y0)); }

static void head(CGContextRef c, CGPoint tip, CGPoint from, CGFloat w) {
    CGFloat a = atan2(tip.y - from.y, tip.x - from.x), len = w * 4.2, spread = 0.46;
    CGContextMoveToPoint(c, tip.x, tip.y);
    CGContextAddLineToPoint(c, tip.x - len * cos(a - spread), tip.y - len * sin(a - spread));
    CGContextAddLineToPoint(c, tip.x - len * 0.78 * cos(a), tip.y - len * 0.78 * sin(a));
    CGContextAddLineToPoint(c, tip.x - len * cos(a + spread), tip.y - len * sin(a + spread));
    CGContextClosePath(c);
}

// A number from -1 to 1 that is always the same for the same two.
static double chance(double seed, long i) {
    uint64_t v = (uint64_t)(int64_t)(seed * 7919) * 0x9e3779b97f4a7c15u + (uint64_t)i * 0xbf58476d1ce4e5b9u;
    v = (v ^ v >> 30) * 0x94d049bb133111ebu;
    return (double)((v ^ v >> 31) >> 11) / (double)(1ull << 52) - 1;
}

// A line as a hand draws it: twice, and never quite where it should be.
static void by_hand(CGContextRef c, const CGPoint *p, int n, double seed, CGFloat w) {
    CGFloat off = 1.1 * g_scale + w * 0.35;
    CGContextSetLineCap(c, kCGLineCapRound);
    CGContextSetLineJoin(c, kCGLineJoinRound);
    CGContextSetLineWidth(c, w * 0.8);
    for (int pass = 0; pass < 2; pass++) {
        CGPoint q[64];
        n = MIN(n, 64);
        for (int i = 0; i < n; i++) q[i] = CGPointMake(p[i].x + chance(seed + pass * 31, i * 2) * off, p[i].y + chance(seed + pass * 31, i * 2 + 1) * off);
        CGContextMoveToPoint(c, q[0].x, q[0].y);
        for (int i = 1; i + 1 < n; i++) CGContextAddQuadCurveToPoint(c, q[i].x, q[i].y, (q[i].x + q[i + 1].x) / 2, (q[i].y + q[i + 1].y) / 2);
        CGContextAddLineToPoint(c, q[n - 1].x, q[n - 1].y);
    }
    CGContextStrokePath(c);
}

static void side_by_hand(CGContextRef c, CGPoint a, CGPoint b, double seed, CGFloat w) {
    CGPoint p[7];
    for (int i = 0; i < 7; i++) p[i] = CGPointMake(a.x + (b.x - a.x) * i / 6, a.y + (b.y - a.y) * i / 6);
    by_hand(c, p, 7, seed, w);
}

static void arrow(CGContextRef c, const Mark *m, CGFloat w) {
    CGFloat dx = m->x1 - m->x0, dy = m->y1 - m->y0, len = MAX(hypot(dx, dy), 1);
    CGPoint a = {m->x0, m->y0}, b = {m->x1, m->y1};
    // A curve through a point goes toward one twice as far out.
    CGPoint ctrl = {(a.x + b.x) / 2 - dy / len * m->value * 2, (a.y + b.y) / 2 + dx / len * m->value * 2};
    w = MIN(w, len / 5);
    if (m->style == 0) {
        // One tapered shape, thin at its tail.
        // It ends inside the head, which hides where.
        CGFloat back = w * 4.2 * 0.5;
        enum { N = 24 };
        CGPoint left[N + 1], right[N + 1];
        double end = MAX(0.05, 1 - back / len);
        for (int k = 0; k <= N; k++) {
            double t = end * k / N, u = 1 - t;
            CGPoint p = {u * u * a.x + 2 * u * t * ctrl.x + t * t * b.x, u * u * a.y + 2 * u * t * ctrl.y + t * t * b.y};
            double tx = 2 * u * (ctrl.x - a.x) + 2 * t * (b.x - ctrl.x), ty = 2 * u * (ctrl.y - a.y) + 2 * t * (b.y - ctrl.y), s = MAX(hypot(tx, ty), 1e-6), half = w * (0.18 + 0.62 * k / N);
            left[k] = CGPointMake(p.x - ty / s * half, p.y + tx / s * half);
            right[N - k] = CGPointMake(p.x + ty / s * half, p.y - tx / s * half);
        }
        CGContextAddLines(c, left, N + 1);
        for (int k = 0; k <= N; k++) CGContextAddLineToPoint(c, right[k].x, right[k].y);
        CGContextClosePath(c);
        CGContextFillPath(c);
        head(c, b, ctrl, w);
        CGContextFillPath(c);
        return;
    }
    if (m->style == 3) {
        CGPoint p[13];
        for (int k = 0; k < 13; k++) {
            double t = k / 12.0, u = 1 - t;
            p[k] = CGPointMake(u * u * a.x + 2 * u * t * ctrl.x + t * t * b.x, u * u * a.y + 2 * u * t * ctrl.y + t * t * b.y);
        }
        by_hand(c, p, 13, m->value2 + 1, w);
        CGFloat angle = atan2(b.y - ctrl.y, b.x - ctrl.x), reach = w * 4 + 6 * g_scale;
        side_by_hand(c, b, CGPointMake(b.x - reach * cos(angle - 0.55), b.y - reach * sin(angle - 0.55)), m->value2 + 2, w);
        side_by_hand(c, b, CGPointMake(b.x - reach * cos(angle + 0.55), b.y - reach * sin(angle + 0.55)), m->value2 + 3, w);
        return;
    }
    CGContextSetLineCap(c, kCGLineCapRound);
    CGContextSetLineJoin(c, kCGLineJoinRound);
    CGContextSetLineWidth(c, w);
    CGContextMoveToPoint(c, a.x, a.y);
    CGContextAddQuadCurveToPoint(c, ctrl.x, ctrl.y, b.x, b.y);
    for (int e = 0; e < (m->style == 2 ? 2 : 1); e++) {
        CGPoint tip = e ? a : b;
        CGFloat angle = atan2(tip.y - ctrl.y, tip.x - ctrl.x), reach = w * 4 + 3 * g_scale;
        CGContextMoveToPoint(c, tip.x - reach * cos(angle - 0.6), tip.y - reach * sin(angle - 0.6));
        CGContextAddLineToPoint(c, tip.x, tip.y);
        CGContextAddLineToPoint(c, tip.x - reach * cos(angle + 0.6), tip.y - reach * sin(angle + 0.6));
    }
    CGContextStrokePath(c);
}

// Draws one mark in pixels of the page. `one` is a point: on the page for marks that stay, on the screen for what floats.
static void draw_mark(CGContextRef c, const Mark *m, CGFloat one) {
    CGRect r = rect_of(m);
    CGFloat w = m->width * g_scale;
    CGContextSetStrokeColorWithColor(c, ink(m->color, 1));
    CGContextSetFillColorWithColor(c, ink(m->color, 1));
    CGContextSetLineWidth(c, w);
    switch (m->kind) {
    case BS_MARK_SPAN: {
        BOOL down = m->x0 == m->x1;
        CGFloat cap = 5 * one;
        CGContextSetLineWidth(c, 1.5 * one);
        segment(c, m->x0, m->y0, m->x1, m->y1);
        for (int e = 0; e < 2; e++) {
            CGFloat x = e ? m->x1 : m->x0, y = e ? m->y1 : m->y0;
            segment(c, x - (down ? cap : 0), y - (down ? 0 : cap), x + (down ? cap : 0), y + (down ? 0 : cap));
        }
        CGContextStrokePath(c);
        CGPoint mid = CGPointMake(CGRectGetMidX(r), CGRectGetMidY(r));
        // Beside a stretch too short to carry its number.
        if (down) mid.x += 26 * one;
        else if (r.size.width < 48 * one) mid.y += 16 * one;
        plate(c, [NSString stringWithFormat:@"%.0f", m->value], mid, one, m->color);
        break;
    }
    case BS_MARK_GUIDE:
        CGContextSetLineWidth(c, one);
        if (m->style == 1) segment(c, m->x0, 0, m->x0, (CGFloat)g_h);
        else segment(c, 0, m->y0, (CGFloat)g_w, m->y0);
        CGContextStrokePath(c);
        break;
    case BS_MARK_BOX: {
        CGContextSetLineWidth(c, 1.5 * one);
        CGContextStrokeRect(c, r);
        CGFloat y = CGRectGetMaxY(r) + 14 * one;
        plate(c, [NSString stringWithFormat:@"%.0f × %.0f", m->value, m->value2], CGPointMake(CGRectGetMidX(r), y + 12 * one > (CGFloat)g_h ? CGRectGetMaxY(r) - 14 * one : y), one, m->color);
        break;
    }
    case BS_MARK_SELECT: {
        CGContextAddRect(c, CGRectMake(0, 0, (CGFloat)g_w, (CGFloat)g_h));
        CGContextAddRect(c, r);
        CGContextSetRGBFillColor(c, 0.02, 0, 0, 0.5);
        CGContextEOFillPath(c);
        CGContextSetLineWidth(c, one);
        CGContextSetRGBStrokeColor(c, 1, 1, 1, 1);
        CGContextStrokeRect(c, r);
        CGFloat dash[] = {4 * one, 4 * one};
        CGContextSetLineDash(c, 0, dash, 2);
        CGContextSetStrokeColorWithColor(c, red(1));
        CGContextStrokeRect(c, r);
        break;
    }
    case BS_MARK_HINT:
        CGContextSetLineWidth(c, one);
        CGContextSetStrokeColorWithColor(c, red(1));
        CGContextSetFillColorWithColor(c, red(0.18));
        CGContextFillRect(c, r);
        CGContextStrokeRect(c, r);
        break;
    case BS_MARK_KNOB: {
        CGRect knob = CGRectMake(m->x0 - 4 * one, m->y0 - 4 * one, 8 * one, 8 * one);
        CGContextSetRGBFillColor(c, 1, 1, 1, 1);
        CGContextSetStrokeColorWithColor(c, red(1));
        CGContextSetLineWidth(c, 1.5 * one);
        CGContextFillEllipseInRect(c, knob);
        CGContextStrokeEllipseInRect(c, knob);
        break;
    }
    case BS_MARK_ARROW: arrow(c, m, w); break;
    case BS_MARK_LINE: {
        CGFloat dash[] = {w * 2.4, w * 2.2};
        if (m->style == 1) CGContextSetLineDash(c, 0, dash, 2);
        else CGContextSetLineCap(c, kCGLineCapRound);
        segment(c, m->x0, m->y0, m->x1, m->y1);
        CGContextStrokePath(c);
        break;
    }
    case BS_MARK_RECT:
    case BS_MARK_OVAL: {
        if (m->style == 3) {
            double seed = m->value2 + 1;
            if (m->kind == BS_MARK_OVAL) {
                CGPoint p[34];
                // A little more than once around, as the ends never meet.
                for (int k = 0; k < 34; k++) {
                    double turn = -1.9 + k * (2 * M_PI + 0.35) / 33;
                    p[k] = CGPointMake(CGRectGetMidX(r) + cos(turn) * r.size.width / 2, CGRectGetMidY(r) + sin(turn) * r.size.height / 2);
                }
                by_hand(c, p, 34, seed, w);
                break;
            }
            CGFloat x0 = r.origin.x, y0 = r.origin.y, x1 = CGRectGetMaxX(r), y1 = CGRectGetMaxY(r), past = 3 * g_scale;
            side_by_hand(c, CGPointMake(x0 - past, y0), CGPointMake(x1 + past, y0), seed, w);
            side_by_hand(c, CGPointMake(x1, y0 - past), CGPointMake(x1, y1 + past), seed + 1, w);
            side_by_hand(c, CGPointMake(x1 + past, y1), CGPointMake(x0 - past, y1), seed + 2, w);
            side_by_hand(c, CGPointMake(x0, y1 + past), CGPointMake(x0, y0 - past), seed + 3, w);
            break;
        }
        CGFloat round = MIN(3 * g_scale, MIN(r.size.width, r.size.height) / 2);
        CGPathRef p = m->kind == BS_MARK_OVAL ? CGPathCreateWithEllipseInRect(r, NULL) : CGPathCreateWithRoundedRect(r, round, round, NULL);
        if (m->style > 0) {
            CGContextSetFillColorWithColor(c, ink(m->color, m->style == 1 ? 0.25 : 1));
            CGContextAddPath(c, p);
            CGContextFillPath(c);
        }
        if (m->style < 2) {
            CGContextAddPath(c, p);
            CGContextStrokePath(c);
        }
        CGPathRelease(p);
        break;
    }
    case BS_MARK_FREE: {
        const double *p = m->path;
        CGContextSetLineCap(c, kCGLineCapRound);
        CGContextSetLineJoin(c, kCGLineJoinRound);
        if (!m->points) break;
        CGContextMoveToPoint(c, p[0], p[1]);
        // Through the middles between points, which takes the corners off.
        for (size_t k = 1; k + 1 < m->points; k++) CGContextAddQuadCurveToPoint(c, p[k * 2], p[k * 2 + 1], (p[k * 2] + p[k * 2 + 2]) / 2, (p[k * 2 + 1] + p[k * 2 + 3]) / 2);
        CGContextAddLineToPoint(c, p[m->points * 2 - 2], p[m->points * 2 - 1]);
        CGContextStrokePath(c);
        break;
    }
    case BS_MARK_MARKER: {
        // Ink darkens what is light. On a dark ground that would show nothing, so there it glows.
        int64_t ground = bs_average(r.origin.x, m->y0 - w / 2, MAX(r.size.width, 1), w);
        uint8_t g[3] = {(uint8_t)(ground >> 16), (uint8_t)(ground >> 8), (uint8_t)ground};
        BOOL dim = ground >= 0 && light(g) < 100;
        CGContextSetBlendMode(c, dim ? kCGBlendModeScreen : kCGBlendModeMultiply);
        CGContextSetStrokeColorWithColor(c, ink(m->color, dim ? 0.4 : 0.6));
        CGContextSetLineCap(c, m->style == 1 ? kCGLineCapRound : kCGLineCapButt);
        segment(c, m->x0, m->y0, m->x1, m->y1);
        CGContextStrokePath(c);
        break;
    }
    case BS_MARK_COUNTER: {
        CGContextSetShadowWithColor(c, CGSizeZero, 3 * g_scale, [NSColor colorWithWhite:0 alpha:0.45].CGColor);
        CGContextFillEllipseInRect(c, CGRectMake(m->x0 - w, m->y0 - w, w * 2, w * 2));
        CGContextSetShadowWithColor(c, CGSizeZero, 0, NULL);
        NSString *n = [NSString stringWithFormat:@"%.0f", m->value];
        NSFont *font = [NSFont systemFontOfSize:w * (n.length > 2 ? 0.8 : 1.15) weight:NSFontWeightBold];
        CGSize s = extent_of(n, font);
        letters(c, n, font, on_top_of(m->color), CGPointMake(m->x0 - s.width / 2, m->y0 - s.height / 2));
        break;
    }
    case BS_MARK_TEXT: {
        uint8_t *bytes = malloc(m->len + 1);
        if (!bytes) break;
        for (size_t k = 0; k < m->len; k++) bytes[k] = (uint8_t)m->text[k];
        draw_text(c, bytes, m->len, r, m->color, w, (int)m->style, m->caret);
        free(bytes);
        break;
    }
    case BS_MARK_LENS: {
        CGFloat times = m->style + 2, small = w / times;
        CGRect ring = CGRectMake(m->x1 - w, m->y1 - w, w * 2, w * 2), spot = CGRectMake(m->x0 - small, m->y0 - small, small * 2, small * 2);
        CGContextSetLineWidth(c, 2 * g_scale);
        CGFloat far = hypot(m->x1 - m->x0, m->y1 - m->y0);
        if (far > w + small) {
            CGFloat ux = (m->x1 - m->x0) / far, uy = (m->y1 - m->y0) / far;
            segment(c, m->x0 + ux * small, m->y0 + uy * small, m->x1 - ux * w, m->y1 - uy * w);
            CGContextStrokePath(c);
        }
        CGContextStrokeEllipseInRect(c, spot);
        CGContextSaveGState(c);
        CGContextSetShadowWithColor(c, CGSizeMake(0, 0), 10 * g_scale, [NSColor colorWithWhite:0 alpha:0.6].CGColor);
        CGContextSetRGBFillColor(c, 0.1, 0.1, 0.1, 1);
        CGContextFillEllipseInRect(c, ring);
        CGContextRestoreGState(c);
        CGContextSaveGState(c);
        CGContextAddEllipseInRect(c, ring);
        CGContextClip(c);
        CGContextTranslateCTM(c, m->x1 - m->x0 * times, m->y1 - m->y0 * times);
        CGContextScaleCTM(c, times, times);
        CGContextSetInterpolationQuality(c, kCGInterpolationHigh);
        picture(c, g_doc, CGRectMake(0, 0, (CGFloat)g_w, (CGFloat)g_h));
        CGContextRestoreGState(c);
        CGContextSetLineWidth(c, 3 * g_scale);
        CGContextStrokeEllipseInRect(c, ring);
        break;
    }
    case BS_MARK_HIDE: {
        CGImageRef img = hidden(r, m->width, (int)m->style);
        long p[4];
        if (img && pixels(r.origin.x, r.origin.y, r.size.width, r.size.height, p)) {
            CGContextSetInterpolationQuality(c, kCGInterpolationNone);
            picture(c, img, CGRectMake((CGFloat)p[0], (CGFloat)p[1], (CGFloat)(p[2] - p[0]), (CGFloat)(p[3] - p[1])));
        }
        break;
    }
    case BS_MARK_PICTURE: {
        size_t n = (size_t)m->value;
        if (n < 1 || n > g_pictures.count) break;
        CGContextSetAlpha(c, m->style == 1 ? 0.5 : 1);
        CGContextSetInterpolationQuality(c, kCGInterpolationHigh);
        picture(c, (__bridge CGImageRef)g_pictures[n - 1], r);
        break;
    }
    }
}

// Hidden areas belong to the picture and come first, then added pictures, what spotlights leave dark, and the rest.
static void draw_marks(CGContextRef c, const double *all, size_t n, CGFloat one) {
    for (int pass = 0; pass < 4; pass++) {
        double dark = 0;
        Mark m;
        CGMutablePathRef lit = pass == 2 ? CGPathCreateMutable() : NULL;
        for (size_t i = 0; next(all, n, &i, &m);) {
            int mine = m.kind == BS_MARK_HIDE ? 0 : m.kind == BS_MARK_PICTURE ? 1 : m.kind == BS_MARK_SPOT ? 2 : 3;
            if (mine != pass) continue;
            if (pass == 2) {
                CGFloat round = MIN(8 * g_scale, MIN(rect_of(&m).size.width, rect_of(&m).size.height) / 2);
                CGPathAddRoundedRect(lit, NULL, rect_of(&m), round, round);
                dark = m.value;
                continue;
            }
            CGContextSaveGState(c);
            draw_mark(c, &m, one);
            CGContextRestoreGState(c);
        }
        if (dark > 0) {
            CGContextSaveGState(c);
            CGContextBeginTransparencyLayer(c, NULL);
            CGContextSetRGBFillColor(c, 0, 0, 0, dark);
            CGContextFillRect(c, CGRectMake(0, 0, (CGFloat)g_w, (CGFloat)g_h));
            CGContextSetBlendMode(c, kCGBlendModeClear);
            CGContextAddPath(c, lit);
            CGContextFillPath(c);
            CGContextEndTransparencyLayer(c);
            CGContextRestoreGState(c);
        }
        CGPathRelease(lit);
    }
}

#pragma mark Backdrop

static CGRect outer(void) {
    CGFloat pad = g_back ? round(g_back_pad * g_scale) : 0;
    return CGRectInset(g_extent, -pad, -pad);
}

static void draw_backdrop(CGContextRef c) {
    static const uint32_t kPairs[][2] = {{0xff512f, 0xdd2476}, {0xdc1f3a, 0x7a0c1e}, {0x4776e6, 0x8e54e9}, {0x11998e, 0x38ef7d}, {0xf7971e, 0xffd200}, {0x232526, 0x414345}, {0xffffff, 0xe6e6e6}};
    CGRect all = outer();
    CGContextSaveGState(c);
    CGContextClipToRect(c, all);
    if (g_back <= 7) {
        CGColorSpaceRef rgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        NSArray *colors = @[ (__bridge id)ink(kPairs[g_back - 1][0], 1), (__bridge id)ink(kPairs[g_back - 1][1], 1) ];
        CGGradientRef g = CGGradientCreateWithColors(rgb, (__bridge CFArrayRef)colors, NULL);
        CGContextDrawLinearGradient(c, g, all.origin, CGPointMake(CGRectGetMaxX(all), CGRectGetMaxY(all)), kCGGradientDrawsBeforeStartLocation | kCGGradientDrawsAfterEndLocation);
        CGGradientRelease(g);
        CGColorSpaceRelease(rgb);
    } else {
        NSURL *u = [NSWorkspace.sharedWorkspace desktopImageURLForScreen:NSScreen.mainScreen];
        static CGImageRef paper;
        static NSURL *from;
        if (u && ![u isEqual:from]) {
            CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)u, NULL);
            CGImageRelease(paper);
            paper = src ? CGImageSourceCreateImageAtIndex(src, 0, NULL) : NULL;
            if (src) CFRelease(src);
            from = u;
        }
        if (paper) {
            CGFloat pw = (CGFloat)CGImageGetWidth(paper), ph = (CGFloat)CGImageGetHeight(paper), k = MAX(all.size.width / pw, all.size.height / ph);
            picture(c, paper, CGRectMake(CGRectGetMidX(all) - pw * k / 2, CGRectGetMidY(all) - ph * k / 2, pw * k, ph * k));
        }
    }
    CGContextRestoreGState(c);
}

// Everything in pixels of the page, downwards from its top left. The context is set up for that.
static void draw_all(CGContextRef c, BOOL backdrop, NSData *marks) {
    BOOL laid = backdrop && g_back;
    CGRect page = CGRectMake(0, 0, (CGFloat)g_w, (CGFloat)g_h);
    CGContextSaveGState(c);
    if (laid) {
        draw_backdrop(c);
        CGFloat round = MIN(g_back_radius * g_scale, MIN(page.size.width, page.size.height) / 2);
        CGPathRef p = CGPathCreateWithRoundedRect(page, round, round, NULL);
        if (g_back_shadow) {
            CGContextSaveGState(c);
            // Shadows don't follow the scale of the context.
            CGAffineTransform t = CGContextGetCTM(c);
            CGFloat k = fabs(t.d) * g_scale;
            CGContextSetShadowWithColor(c, CGSizeMake(0, -10 * k), 28 * k, [NSColor colorWithWhite:0 alpha:0.55].CGColor);
            CGContextAddPath(c, p);
            CGContextSetRGBFillColor(c, 0, 0, 0, 1);
            CGContextFillPath(c);
            CGContextRestoreGState(c);
        }
        CGContextSaveGState(c);
        CGContextAddPath(c, p);
        CGContextClip(c);
        CGPathRelease(p);
        picture(c, g_doc, page);
        CGContextRestoreGState(c);
    } else {
        picture(c, g_doc, page);
    }
    if (marks) draw_marks(c, marks.bytes, marks.length / sizeof(double), g_scale);
    CGContextRestoreGState(c);
}

static CGImageRef flattened(CGRect area, BOOL backdrop) CF_RETURNS_RETAINED {
    CGContextRef c = canvas((size_t)area.size.width, (size_t)area.size.height, g_doc);
    if (!c) return NULL;
    CGContextTranslateCTM(c, -area.origin.x, CGRectGetMaxY(area));
    CGContextScaleCTM(c, 1, -1);
    draw_all(c, backdrop, g_marks);
    CGImageRef img = CGBitmapContextCreateImage(c);
    CGContextRelease(c);
    return img;
}

CGImageRef bs_doc_final(CGRect part) {
    if (!g_doc) return NULL;
    if (!CGRectIsNull(part)) return g_marks ? flattened(part, NO) : CGImageCreateWithImageInRect(g_doc, part);
    return g_marks || g_back ? flattened(outer(), YES) : CGImageRetain(g_doc);
}

uint64_t bs_baked(void) {
    CGImageRef img = g_doc ? flattened(g_extent, NO) : NULL;
    if (!img) return 0;
    [g_rasters addObject:(__bridge id)img];
    CGImageRelease(img);
    return g_rasters.count;
}

// The window may still show one surface while the next is painted.
static IOSurfaceRef surface(uint64_t w, uint64_t h) {
    static IOSurfaceRef two[2];
    static uint32_t turn;
    turn ^= 1;
    IOSurfaceRef s = two[turn];
    if (s && IOSurfaceGetWidth(s) == w && IOSurfaceGetHeight(s) == h) return s;
    if (s) CFRelease(s);
    two[turn] = IOSurfaceCreate((__bridge CFDictionaryRef)@{
        (id)kIOSurfaceWidth : @(w), (id)kIOSurfaceHeight : @(h), (id)kIOSurfaceBytesPerElement : @4, (id)kIOSurfacePixelFormat : @((uint32_t)'BGRA')
    });
    return two[turn];
}

static CGContextRef over_memory(void *px, uint64_t w, uint64_t h, size_t row) CF_RETURNS_RETAINED {
    CGColorSpaceRef rgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(px, w, h, 8, row, rgb, (CGBitmapInfo)kCGImageAlphaPremultipliedFirst | (CGBitmapInfo)kCGBitmapByteOrder32Little);
    CGColorSpaceRelease(rgb);
    return c;
}

static BOOL g_full;

void bs_look(uint64_t full) {
    g_full = full != 0;
    g_version++;
}

static CGImageRef art(NSString *name) CF_RETURNS_RETAINED {
    NSUInteger n = bs_text_len(BS_TEXT_RES);
    NSMutableData *res = [NSMutableData dataWithLength:n];
    bs_text_copy(BS_TEXT_RES, res.mutableBytes, n);
    NSString *path = [[[NSString alloc] initWithData:res encoding:NSUTF8StringEncoding] stringByAppendingFormat:@"/art/%@.png", name];
    CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], NULL);
    CGImageRef img = src ? CGImageSourceCreateImageAtIndex(src, 0, NULL) : NULL;
    if (src) CFRelease(src);
    return img;
}

// The frame of BloodTrails around a view of another size: its corners stay as they are, its sides are stretched.
static void draw_frame(CGContextRef c, CGImageRef frame, CGFloat w, CGFloat h, CGFloat k) {
    // Its line lies 40, 36, 40 and 64 points inside the picture, at two pixels a point. Most of that room is cut off.
    CGFloat x[4] = {52, 340, 1740, 2028}, y[4] = {40, 300, 900, 1180};
    CGFloat cx = MIN(144 * k, w / 2), top = MIN(130 * k, h / 2), low = MIN(140 * k, h / 2);
    CGFloat to_x[4] = {0, cx, w - cx, w}, to_y[4] = {0, top, h - low, h};
    for (int j = 0; j < 3; j++) {
        for (int i = 0; i < 3; i++) {
            if (i == 1 && j == 1) continue;
            CGImageRef part = CGImageCreateWithImageInRect(frame, CGRectMake(x[i], y[j], x[i + 1] - x[i], y[j + 1] - y[j]));
            CGContextDrawImage(c, CGRectMake(to_x[i], h - to_y[j + 1], to_x[i + 1] - to_x[i], to_y[j + 1] - to_y[j]), part);
            CGImageRelease(part);
        }
    }
}

// What a picture lies on in the editor. Squares also show where one is transparent.
static void draw_ground(CGContextRef c, CGFloat w, CGFloat h) {
    static CGImageRef kept;
    static CGFloat kept_w, kept_h;
    static BOOL kept_full;
    if (!kept || kept_w != w || kept_h != h || kept_full != g_full) {
        CGContextRef g = over_memory(NULL, (uint64_t)w, (uint64_t)h, 0);
        if (!g) return;
        CGFloat side = 16;
        CGContextSetRGBFillColor(g, g_full ? 0.03 : 0.098, g_full ? 0.012 : 0.086, g_full ? 0.016 : 0.09, 1);
        CGContextFillRect(g, CGRectMake(0, 0, w, h));
        if (g_full) {
            NSWindow *win = NSApp.keyWindow;
            CGFloat k = win ? win.backingScaleFactor : NSScreen.mainScreen.backingScaleFactor;
            CGImageRef veins = art(@"portal"), frame = art(@"frame3");
            CGContextSetInterpolationQuality(g, kCGInterpolationHigh);
            if (veins) CGContextDrawImage(g, CGRectMake(0, 0, w, h), veins);
            if (frame) draw_frame(g, frame, w, h, k);
            CGImageRelease(veins);
            CGImageRelease(frame);
        } else {
            CGContextSetRGBFillColor(g, 0.125, 0.112, 0.116, 1);
            for (int j = 0; j * side < h; j++)
                for (int i = j % 2; i * side < w; i += 2) CGContextFillRect(g, CGRectMake(i * side, h - (j + 1) * side, side, side));
        }
        CGImageRelease(kept);
        kept = CGBitmapContextCreateImage(g);
        CGContextRelease(g);
        kept_w = w, kept_h = h, kept_full = g_full;
    }
    CGContextDrawImage(c, CGRectMake(0, 0, w, h), kept);
}

uint64_t bs_view_paint(uint64_t w, uint64_t h, double zoom, double x, double y, const double *over, size_t len) {
    // The page without what floats over it, so that a moving selection doesn't scale the picture again.
    static uint8_t *kept;
    static uint64_t kept_w, kept_h, kept_version;
    static double kept_at[3];
    if (!w || !h || w > 16384 || h > 16384 || !(zoom > 0)) return 0;
    @autoreleasepool {
        IOSurfaceRef s = surface(w, h);
        if (!s) return 0;
        BOOL same = kept && kept_w == w && kept_h == h && kept_version == g_version && kept_at[0] == zoom && kept_at[1] == x && kept_at[2] == y;
        if (!same) {
            if (kept_w * kept_h != w * h) {
                free(kept);
                kept = malloc(w * h * 4);
            }
            CGContextRef c = kept ? over_memory(kept, w, h, w * 4) : NULL;
            if (!c) {
                kept_w = kept_h = 0;
                return 0;
            }
            draw_ground(c, (CGFloat)w, (CGFloat)h);
            if (g_doc) {
                // Past 2x single pixels are what the user wants to see.
                CGContextSetInterpolationQuality(c, zoom >= 2 ? kCGInterpolationNone : kCGInterpolationHigh);
                CGContextTranslateCTM(c, -x * zoom, (CGFloat)h + y * zoom);
                CGContextScaleCTM(c, zoom, -zoom);
                draw_all(c, YES, g_shown);
            }
            CGContextRelease(c);
            kept_w = w, kept_h = h, kept_version = g_version;
            kept_at[0] = zoom, kept_at[1] = x, kept_at[2] = y;
        }
        if (IOSurfaceLock(s, 0, NULL) != kIOReturnSuccess) return 0;
        uint8_t *to = IOSurfaceGetBaseAddress(s);
        size_t row = IOSurfaceGetBytesPerRow(s);
        for (uint64_t j = 0; j < h; j++) memcpy(to + j * row, kept + j * w * 4, w * 4);
        CGContextRef c = len && g_doc ? over_memory(to, w, h, row) : NULL;
        if (c) {
            NSWindow *win = NSApp.keyWindow;
            CGContextTranslateCTM(c, -x * zoom, (CGFloat)h + y * zoom);
            CGContextScaleCTM(c, zoom, -zoom);
            draw_marks(c, over, len, (win ? win.backingScaleFactor : NSScreen.mainScreen.backingScaleFactor) / zoom);
            CGContextRelease(c);
        }
        IOSurfaceUnlock(s, 0, NULL);
        return (uint64_t)(uintptr_t)s;
    }
}
