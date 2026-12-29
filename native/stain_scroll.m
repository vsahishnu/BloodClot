// The scrolling capture: photographs an area again and again while what is in it scrolls, finds how far it went
// from one photograph to the next, and lays them over one another. It scrolls by itself where macOS allows that.
#import "stain_area.h"
#import "stain_mac.h"
#import "stain_out.h"
#import <ScreenCaptureKit/ScreenCaptureKit.h>

enum { COLS = 48 };

static uint64_t g_limit = 20000, g_speed = 1;
static BOOL g_run, g_auto, g_up, g_flip, g_sure;
static uint64_t g_turn;
static CGDirectDisplayID g_display;
static CGRect g_area; // points, from the top left of the display
static CGFloat g_scale;
static SCContentFilter *g_filter;
static NSPanel *g_frame, *g_bar;
static NSTextField *g_label;
static NSButton *g_help;

static long g_w, g_h;
static uint8_t *g_all, *g_last_sig;
static long g_room, g_tall, g_pos; // rows allocated and used, and where the last photograph lies
static long g_step;                // how far the last movement was
static int g_still;
static CGColorSpaceRef g_space;

void bs_scroll_options(uint64_t limit, uint64_t speed) {
    g_limit = limit;
    g_speed = speed;
}

#pragma mark - Matching

// Each row as the mean brightness of 48 stretches of it.
static uint8_t *signature(const uint8_t *px, long w, long h) {
    uint8_t *out = malloc((size_t)(h * COLS));
    if (!out) return NULL;
    for (long y = 0; y < h; y++) {
        const uint8_t *row = px + y * w * 4;
        for (long c = 0; c < COLS; c++) {
            long a = c * w / COLS, b = MAX(a + 1, (c + 1) * w / COLS), sum = 0, n = 0;
            for (long x = a; x < b; x += 2, n++) sum += row[x * 4] + row[x * 4 + 1] * 2 + row[x * 4 + 2];
            out[y * COLS + c] = (uint8_t)(sum / (n * 4));
        }
    }
    return out;
}

// How far the picture went from `a` to `b`: positive when what was lower is now higher, 0 when it stands still, and
// LONG_MAX when nothing fits. `top` gets the rows on top that never move.
static long movement(const uint8_t *a, const uint8_t *b, long h, long guess, long *top) {
    int live[COLS], n = 0;
    for (int c = 0; c < COLS; c++) {
        long sum = 0;
        for (long y = 0; y < h; y++) sum += abs(a[y * COLS + c] - b[y * COLS + c]);
        // Bars beside what scrolls stand still, and would pull every guess toward no movement.
        if (sum > h / 8) live[n++] = c;
    }
    *top = 0;
    if (!n) return 0;
    long t = 0, e = h;
    for (; t < h * 2 / 5; t++) {
        BOOL same = YES;
        for (int k = 0; k < n && same; k++) same = abs(a[t * COLS + live[k]] - b[t * COLS + live[k]]) <= 2;
        if (!same) break;
    }
    for (; e > h * 3 / 5; e--) {
        BOOL same = YES;
        for (int k = 0; k < n && same; k++) same = abs(a[(e - 1) * COLS + live[k]] - b[(e - 1) * COLS + live[k]]) <= 2;
        if (!same) break;
    }
    long mid = e - t, least = MAX(16, mid / 10), found = LONG_MAX;
    double best = 3.5;
    for (long s = 1; s <= mid - least; s++) {
        for (int way = 1; way >= -1; way -= 2) {
            long rows = mid - s, sum = 0, step = MAX(1, rows / 400);
            // Where much fits, as on empty paper, the usual distance is the likely one.
            double extra = 0.6 * (double)labs(s * way - guess) / (double)h;
            double most = (best - extra) * (double)n * (double)(rows / step + 1);
            if (most <= 0) continue;
            long y = 0;
            for (; y < rows && sum < most; y += step) {
                const uint8_t *p = a + (t + y + (way > 0 ? s : 0)) * COLS, *q = b + (t + y + (way > 0 ? 0 : s)) * COLS;
                for (int k = 0; k < n; k++) sum += abs(p[live[k]] - q[live[k]]);
            }
            if (y < rows) continue;
            double err = (double)sum / (double)n / (double)((rows + step - 1) / step) + extra;
            if (err < best) best = err, found = s * way;
        }
    }
    *top = t;
    return found;
}

static void turn_over(uint8_t *px, long row, long h) {
    uint8_t *spare = malloc((size_t)row);
    if (!spare) return;
    for (long y = 0; y < h / 2; y++) {
        memcpy(spare, px + y * row, (size_t)row);
        memcpy(px + y * row, px + (h - 1 - y) * row, (size_t)row);
        memcpy(px + (h - 1 - y) * row, spare, (size_t)row);
    }
    free(spare);
}

static BOOL lay(const uint8_t *px, long at, long from) {
    if (at + g_h > g_room) {
        long room = MAX(at + g_h, g_room * 3 / 2);
        uint8_t *more = realloc(g_all, (size_t)(room * g_w) * 4);
        if (!more) return NO;
        g_all = more;
        g_room = room;
    }
    memcpy(g_all + (at + from) * g_w * 4, px + from * g_w * 4, (size_t)((g_h - from) * g_w) * 4);
    g_tall = MAX(g_tall, at + g_h);
    return YES;
}

// Takes one photograph in. Returns how far it went, as `movement` does.
static long take_in(uint8_t *px) {
    if (g_flip) turn_over(px, g_w * 4, g_h);
    uint8_t *sig = signature(px, g_w, g_h);
    if (!sig) return LONG_MAX;
    if (!g_last_sig) {
        g_last_sig = sig;
        return lay(px, 0, 0) ? 0 : LONG_MAX;
    }
    long top, s = movement(g_last_sig, sig, g_h, g_step, &top);
    if (s == 0 || s == LONG_MAX) {
        free(sig);
        return s;
    }
    if (s < 0 && g_pos == 0 && g_tall == g_h) {
        // It goes upward: everything is done on its head, and turned back in the end.
        g_flip = YES;
        turn_over(g_all, g_w * 4, g_h);
        turn_over(g_last_sig, COLS, g_h);
        turn_over(px, g_w * 4, g_h);
        turn_over(sig, COLS, g_h);
        s = movement(g_last_sig, sig, g_h, -s, &top);
        if (s <= 0 || s == LONG_MAX) {
            free(sig);
            return LONG_MAX;
        }
    }
    // Going back over what is there already only moves the place.
    if (g_pos + s < 0) {
        free(sig);
        return LONG_MAX;
    }
    g_pos += s;
    g_step = s;
    if (g_pos + g_h > g_tall && !lay(px, g_pos, top)) return LONG_MAX;
    free(g_last_sig);
    g_last_sig = sig;
    return s;
}

static CGImageRef whole(void) CF_RETURNS_RETAINED {
    if (!g_all || !g_tall) return NULL;
    if (g_flip) turn_over(g_all, g_w * 4, g_tall);
    CFDataRef data = CFDataCreate(NULL, g_all, (CFIndex)(g_tall * g_w * 4));
    CGDataProviderRef from = data ? CGDataProviderCreateWithCFData(data) : NULL;
    CGImageRef img = from ? CGImageCreate((size_t)g_w, (size_t)g_tall, 8, 32, (size_t)g_w * 4, g_space, (CGBitmapInfo)kCGImageAlphaNoneSkipLast, from, NULL, false, kCGRenderingIntentDefault) : NULL;
    if (from) CGDataProviderRelease(from);
    if (data) CFRelease(data);
    return img;
}

#pragma mark - Running

static void forget(void) {
    free(g_all);
    free(g_last_sig);
    g_all = g_last_sig = NULL;
    g_room = g_tall = g_pos = g_step = 0;
    g_still = 0;
    g_flip = g_sure = NO;
    if (g_space) CGColorSpaceRelease(g_space);
    g_space = NULL;
}

static void end(BOOL keep) {
    if (!g_run) return;
    g_run = NO;
    g_turn++;
    [g_frame orderOut:nil];
    [g_bar orderOut:nil];
    g_frame = g_bar = nil;
    g_filter = nil;
    CGImageRef img = keep ? whole() : NULL;
    if (img) bs_doc_set(img, g_scale);
    CGImageRelease(img);
    forget();
    bs_push(img ? BS_CAPTURED : BS_CANCELED);
}

int32_t bs_scroll_done(void) {
    if (!g_run) return 0;
    end(YES);
    return 1;
}

static void tell(NSString *what) {
    if (![g_label.stringValue isEqualToString:what]) g_label.stringValue = what;
}

static void wheel(void) {
    double share[] = {0.2, 0.4, 0.6};
    int32_t by = (int32_t)MAX(20, g_area.size.height * share[MIN(g_speed, 2)]);
    CGRect d = CGDisplayBounds(g_display);
    CGPoint mid = CGPointMake(d.origin.x + CGRectGetMidX(g_area), d.origin.y + CGRectGetMidY(g_area));
    CGEventRef e = CGEventCreateScrollWheelEvent(NULL, kCGScrollEventUnitPixel, 1, g_up ? by : -by);
    if (!e) return;
    CGEventSetLocation(e, mid);
    CGEventPost(kCGHIDEventTap, e);
    CFRelease(e);
}

static void look(void);

static void look_after(double seconds) {
    uint64_t turn = g_turn;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (g_run && turn == g_turn) look();
    });
}

static void seen(CGImageRef img) {
    long w = (long)CGImageGetWidth(img), h = (long)CGImageGetHeight(img);
    if (!g_space) {
        CGColorSpaceRef s = CGImageGetColorSpace(img);
        g_space = s && CGColorSpaceSupportsOutput(s) && CGColorSpaceGetModel(s) == kCGColorSpaceModelRGB ? CGColorSpaceRetain(s) : CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        g_w = w;
        g_h = h;
    }
    uint8_t *px = w == g_w && h == g_h ? malloc((size_t)(w * h) * 4) : NULL;
    CGContextRef c = px ? CGBitmapContextCreate(px, (size_t)w, (size_t)h, 8, (size_t)w * 4, g_space, (CGBitmapInfo)kCGImageAlphaNoneSkipLast) : NULL;
    if (!c) {
        free(px);
        end(YES);
        return;
    }
    CGContextDrawImage(c, CGRectMake(0, 0, (CGFloat)w, (CGFloat)h), img);
    CGContextRelease(c);
    long s = take_in(px);
    free(px);
    NSString *tall = [NSString stringWithFormat:@"%.0f points so far", (double)g_tall / g_scale];
    if ((uint64_t)g_tall >= g_limit) {
        end(YES);
        bs_toast(@"That is as long as Settings allow", nil);
        return;
    }
    if (!g_auto) {
        tell(s == LONG_MAX ? @"Too fast: scroll back a little" : g_tall > g_h ? tall : @"Scroll slowly through the area");
        look_after(0.03);
        return;
    }
    tell(g_tall > g_h ? tall : @"Scrolling…");
    // It scrolls on only when the last movement has come to rest.
    if (s != 0 && s != LONG_MAX) {
        g_still = 0;
        g_sure = YES;
        look_after(0.05);
    } else if (g_sure || g_still == 0) {
        g_sure = NO;
        g_still++;
        wheel();
        look_after(0.12);
    } else if (++g_still > 7) {
        // Nothing moved in the last second: this is the end.
        BOOL any = g_tall > g_h;
        end(YES);
        if (!any) bs_toast(@"Nothing scrolled there", nil);
    } else {
        look_after(0.12);
    }
}

static void look(void) {
    uint64_t turn = g_turn;
    SCStreamConfiguration *c = [SCStreamConfiguration new];
    c.sourceRect = g_area;
    c.width = (size_t)round(g_area.size.width * g_scale);
    c.height = (size_t)round(g_area.size.height * g_scale);
    c.showsCursor = NO;
    c.captureResolution = SCCaptureResolutionBest;
    [SCScreenshotManager captureImageWithFilter:g_filter configuration:c completionHandler:^(CGImageRef img, NSError *e) {
        (void)e;
        CGImageRetain(img);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (g_run && turn == g_turn) {
                if (img) seen(img);
                else end(YES);
            }
            CGImageRelease(img);
        });
    }];
}

@interface StainScrollBar : NSPanel
@end
@implementation StainScrollBar
- (BOOL)canBecomeKeyWindow {
    return YES;
}
- (void)keyDown:(NSEvent *)e {
    if (e.keyCode == 53) end(NO);
    else if (e.keyCode == 36 || e.keyCode == 76) end(YES);
}
- (void)done:(id)sender {
    (void)sender;
    end(YES);
}
- (void)stop:(id)sender {
    (void)sender;
    end(NO);
}
- (void)help:(id)sender {
    (void)sender;
    // Scrolling for the user counts as controlling the Mac.
    if (CGPreflightPostEventAccess() || CGRequestPostEventAccess()) {
        g_auto = YES;
        g_help.hidden = YES;
        g_still = 0;
        return;
    }
    [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"]];
    end(NO);
}
@end

static NSButton *button(NSString *title, SEL what, BOOL strong) {
    NSButton *b = [NSButton buttonWithTitle:title target:g_bar action:what];
    b.bezelStyle = NSBezelStylePush;
    if (strong) b.bezelColor = [NSColor colorWithSRGBRed:0.863 green:0.122 blue:0.227 alpha:1];
    return b;
}

static void show_bar(NSScreen *screen) {
    NSRect f = screen.frame, hole = NSMakeRect(f.origin.x + g_area.origin.x, NSMaxY(f) - CGRectGetMaxY(g_area), g_area.size.width, g_area.size.height);
    g_frame = bs_panel(NSInsetRect(hole, -3, -3));
    g_frame.ignoresMouseEvents = YES;
    g_frame.hasShadow = NO;
    g_frame.contentView.wantsLayer = YES;
    g_frame.contentView.layer.borderWidth = 2;
    g_frame.contentView.layer.borderColor = [NSColor colorWithSRGBRed:0.863 green:0.122 blue:0.227 alpha:1].CGColor;
    [g_frame orderFrontRegardless];

    CGFloat w = 480, h = 44, y = hole.origin.y - h - 12;
    if (y < screen.visibleFrame.origin.y) y = NSMaxY(hole) + 12;
    // An area as tall as the screen leaves no room beside it. The bar is left out of the photographs anyway.
    if (y + h > NSMaxY(screen.visibleFrame)) y = hole.origin.y + 16;
    CGFloat x = MIN(MAX(NSMidX(hole) - w / 2, f.origin.x + 8), NSMaxX(f) - w - 8);
    g_bar = [[StainScrollBar alloc] initWithContentRect:NSMakeRect(round(x), round(y), w, h) styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel backing:NSBackingStoreBuffered defer:NO];
    bs_dress_panel(g_bar);
    NSView *v = g_bar.contentView;
    v.wantsLayer = YES;
    v.layer.backgroundColor = [NSColor colorWithSRGBRed:0.055 green:0.04 blue:0.043 alpha:0.97].CGColor;
    v.layer.cornerRadius = 12;
    v.layer.borderWidth = 1;
    v.layer.borderColor = [NSColor colorWithWhite:1 alpha:0.14].CGColor;
    g_label = [NSTextField labelWithString:@""];
    g_label.textColor = NSColor.whiteColor;
    g_label.font = [NSFont systemFontOfSize:13 weight:NSFontWeightMedium];
    g_help = button(@"Scroll for me", @selector(help:), NO);
    g_help.hidden = g_auto;
    NSStackView *row = [NSStackView stackViewWithViews:@[ g_label, g_help, button(@"Cancel", @selector(stop:), NO), button(@"Done", @selector(done:), YES) ]];
    row.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    row.spacing = 8;
    row.edgeInsets = NSEdgeInsetsMake(0, 16, 0, 12);
    [g_label setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    row.distribution = NSStackViewDistributionFill;
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [v addSubview:row];
    [NSLayoutConstraint activateConstraints:@[
        [row.leadingAnchor constraintEqualToAnchor:v.leadingAnchor], [row.trailingAnchor constraintEqualToAnchor:v.trailingAnchor], [row.centerYAnchor constraintEqualToAnchor:v.centerYAnchor]
    ]];
    [g_bar orderFrontRegardless];
    [g_bar makeKeyWindow];
}

void bs_scroll_begin(CGDirectDisplayID display, NSScreen *screen, CGRect area, BOOL up) {
    if (g_run) return;
    forget();
    g_run = YES;
    g_auto = CGPreflightPostEventAccess();
    g_up = up;
    g_display = display;
    g_scale = screen.backingScaleFactor;
    // Whole pixels, or every photograph would be a little blurred.
    g_area = CGRectMake(round(area.origin.x * g_scale) / g_scale, round(area.origin.y * g_scale) / g_scale, round(area.size.width * g_scale) / g_scale, round(area.size.height * g_scale) / g_scale);
    uint64_t turn = ++g_turn;
    show_bar(screen);
    tell(g_auto ? @"Scrolling…" : @"Scroll slowly through the area");
    [SCShareableContent getShareableContentExcludingDesktopWindows:NO onScreenWindowsOnly:YES completionHandler:^(SCShareableContent *content, NSError *error) {
        (void)error;
        NSMutableArray<SCWindow *> *own = [NSMutableArray array];
        for (SCWindow *w in content.windows)
            if (w.owningApplication.processID == getpid() && [w.title isEqualToString:kStainPanel]) [own addObject:w];
        SCDisplay *here = nil;
        for (SCDisplay *d in content.displays)
            if (d.displayID == display) here = d;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!g_run || turn != g_turn) return;
            if (!here) {
                end(NO);
                return;
            }
            g_filter = [[SCContentFilter alloc] initWithDisplay:here excludingWindows:own];
            look();
        });
    }];
}
