// The captures. For an area or a window every screen is photographed, the photographs are laid over the
// screens, and the user chooses on them. Nothing moves underneath, and an area is cut from what was shown.
#import "clot_area.h"
#import "clot_mac.h"
#import <QuartzCore/QuartzCore.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>

static const CGFloat kLeast = 3, kZoom = 10, kSlow = 0.2, kLens = 132;

@class ClotArea;

static uint64_t g_pointer, g_window, g_system, g_lens, g_wait = 3;
// Grows with each capture, so that an answer or a timer from an earlier one does nothing.
static uint64_t g_round;
static BOOL g_busy;
static CFTimeInterval g_began;
static double g_delay;
static NSMutableArray<NSPanel *> *g_panels;
static SCShareableContent *g_content;
static id g_watch;
// Windows from front to back when the screens were frozen: @[ id, rect from the top left of the main screen ].
static NSArray<NSArray *> *g_windows;
static CGDirectDisplayID g_last_display;
static CGRect g_last;
static NSTimer *g_count;
// What an area is chosen for: BC_AREA, BC_TEXT_AREA, BC_SCROLL or BC_SCROLL_UP.
static uint64_t g_goal = BC_AREA;
static NSString *g_app;
static BOOL g_dressed;

int32_t bc_shot_dressed(void) { return g_dressed ? 1 : 0; }

NSString *bc_shot_app(void) { return g_app; }

void bc_shoot_options(uint64_t pointer, uint64_t window, uint64_t system, uint64_t lens, uint64_t delay) {
    g_pointer = pointer;
    g_window = window;
    g_system = system;
    g_lens = lens;
    g_wait = delay;
}

static void uncover(void) {
    NSArray<NSPanel *> *old = g_panels;
    g_panels = nil;
    if (g_watch) [NSNotificationCenter.defaultCenter removeObserver:g_watch];
    g_watch = nil;
    for (NSPanel *p in old) [p orderOut:nil];
    [NSCursor.arrowCursor set];
}

static void finish(uint8_t what) {
    if (!g_busy) return;
    g_busy = NO;
    g_round++;
    uncover();
    g_content = nil;
    g_windows = nil;
    bc_push(what);
}

static CGFloat main_height(void) { return NSScreen.screens.firstObject.frame.size.height; }

static NSScreen *screen_of(CGDirectDisplayID id) {
    for (NSScreen *s in NSScreen.screens)
        if ([s.deviceDescription[@"NSScreenNumber"] unsignedIntValue] == id) return s;
    return nil;
}

static CGDirectDisplayID display_of(NSScreen *s) { return [s.deviceDescription[@"NSScreenNumber"] unsignedIntValue]; }

// A screen's place, from the top left of the main screen.
static CGRect place_of(NSScreen *s) {
    NSRect f = s.frame;
    return CGRectMake(f.origin.x, main_height() - NSMaxY(f), f.size.width, f.size.height);
}

static CGImageRef cut(CGImageRef shot, CGRect area, CGSize points) CF_RETURNS_RETAINED {
    CGFloat kx = (CGFloat)CGImageGetWidth(shot) / points.width, ky = (CGFloat)CGImageGetHeight(shot) / points.height;
    CGFloat x = round(area.origin.x * kx), y = round(area.origin.y * ky);
    return CGImageCreateWithImageInRect(shot, CGRectMake(x, y, round(CGRectGetMaxX(area) * kx) - x, round(CGRectGetMaxY(area) * ky) - y));
}

#pragma mark - Photographs

// Photographs the displays in `only`, or all of them, and calls back on the main thread with what worked.
static void photograph(NSNumber *only, BOOL pointer, void (^then)(NSDictionary<NSNumber *, id> *shots)) {
    uint64_t round = g_round;
    [SCShareableContent getShareableContentExcludingDesktopWindows:NO onScreenWindowsOnly:YES completionHandler:^(SCShareableContent *content, NSError *error) {
        (void)error;
        NSMutableArray<SCWindow *> *own = [NSMutableArray array];
        for (SCWindow *w in content.windows)
            if (w.owningApplication.processID == getpid() && [w.title isEqualToString:kClotPanel]) [own addObject:w];
        dispatch_group_t all = dispatch_group_create();
        NSMutableDictionary<NSNumber *, id> *shots = [NSMutableDictionary dictionary];
        for (SCDisplay *d in content.displays) {
            if (only && only.unsignedIntValue != d.displayID) continue;
            SCContentFilter *filter = [[SCContentFilter alloc] initWithDisplay:d excludingWindows:own];
            SCStreamConfiguration *c = [SCStreamConfiguration new];
            c.width = (size_t)(filter.contentRect.size.width * filter.pointPixelScale);
            c.height = (size_t)(filter.contentRect.size.height * filter.pointPixelScale);
            c.showsCursor = pointer;
            c.captureResolution = SCCaptureResolutionBest;
            dispatch_group_enter(all);
            [SCScreenshotManager captureImageWithFilter:filter configuration:c completionHandler:^(CGImageRef img, NSError *e) {
                (void)e;
                if (img) {
                    @synchronized(shots) { shots[@(d.displayID)] = (__bridge id)img; }
                }
                dispatch_group_leave(all);
            }];
        }
        dispatch_group_notify(all, dispatch_get_main_queue(), ^{
            if (round != g_round || !g_busy) return;
            g_content = content;
            if (shots.count) then(shots);
            else finish(BC_FAILED);
        });
    }];
}

static CGImageRef wallpaper_under(CGPoint at) CF_RETURNS_RETAINED {
    for (NSScreen *s in NSScreen.screens) {
        if (!CGRectContainsPoint(place_of(s), at) && s != NSScreen.screens.lastObject) continue;
        NSURL *u = [NSWorkspace.sharedWorkspace desktopImageURLForScreen:s];
        CGImageSourceRef src = u ? CGImageSourceCreateWithURL((__bridge CFURLRef)u, NULL) : NULL;
        CGImageRef img = src ? CGImageSourceCreateImageAtIndex(src, 0, NULL) : NULL;
        if (src) CFRelease(src);
        return img;
    }
    return NULL;
}

// Puts a window on what was chosen for it: its shadow alone, a plain color or the wallpaper.
static CGImageRef dressed(CGImageRef win, CGFloat scale, CGPoint at) CF_RETURNS_RETAINED {
    if (g_window == 1) return CGImageRetain(win);
    CGFloat pad = 56 * scale, w = (CGFloat)CGImageGetWidth(win), h = (CGFloat)CGImageGetHeight(win);
    CGRect all = CGRectMake(0, 0, w + pad * 2, h + pad * 2);
    CGColorSpaceRef rgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(NULL, (size_t)all.size.width, (size_t)all.size.height, 8, 0, rgb, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(rgb);
    if (!c) return NULL;
    CGContextSetInterpolationQuality(c, kCGInterpolationHigh);
    CGImageRef paper = g_window == 3 ? wallpaper_under(at) : NULL;
    if (paper) {
        CGFloat pw = (CGFloat)CGImageGetWidth(paper), ph = (CGFloat)CGImageGetHeight(paper), k = MAX(all.size.width / pw, all.size.height / ph);
        CGContextDrawImage(c, CGRectMake((all.size.width - pw * k) / 2, (all.size.height - ph * k) / 2, pw * k, ph * k), paper);
        CGImageRelease(paper);
    } else if (g_window >= 2) {
        CGContextSetRGBFillColor(c, 1, 1, 1, 1);
        CGContextFillRect(c, all);
    }
    CGContextSetShadowWithColor(c, CGSizeMake(0, -14 * scale), 34 * scale, [NSColor colorWithWhite:0 alpha:0.5].CGColor);
    CGContextDrawImage(c, CGRectMake(pad, pad, w, h), win);
    CGImageRef out = CGBitmapContextCreateImage(c);
    CGContextRelease(c);
    return out;
}

static void shoot_window(CGWindowID id, SCShareableContent *content) {
    uint64_t round = g_round;
    SCWindow *win = nil;
    for (SCWindow *w in content.windows)
        if (w.windowID == id) win = w;
    if (!win) {
        finish(BC_FAILED);
        return;
    }
    SCContentFilter *filter = [[SCContentFilter alloc] initWithDesktopIndependentWindow:win];
    SCStreamConfiguration *c = [SCStreamConfiguration new];
    CGFloat scale = filter.pointPixelScale;
    c.width = (size_t)(filter.contentRect.size.width * scale);
    c.height = (size_t)(filter.contentRect.size.height * scale);
    c.showsCursor = g_pointer == 1;
    c.ignoreShadowsSingleWindow = YES;
    c.captureResolution = SCCaptureResolutionBest;
    c.backgroundColor = NSColor.clearColor.CGColor;
    [SCScreenshotManager captureImageWithFilter:filter configuration:c completionHandler:^(CGImageRef img, NSError *e) {
        (void)e;
        CGImageRetain(img);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (round == g_round && g_busy) {
                CGImageRef out = img ? dressed(img, scale, CGPointMake(CGRectGetMidX(win.frame), CGRectGetMidY(win.frame))) : NULL;
                g_dressed = g_window != 1;
                if (out) bc_doc_set(out, scale);
                CGImageRelease(out);
                finish(out ? BC_CAPTURED : BC_FAILED);
            }
            CGImageRelease(img);
        });
    }];
}

// Ordinary windows from front to back, of one process or of all.
static NSArray<NSArray *> *windows_of(pid_t pid) {
    NSMutableArray *out = [NSMutableArray array];
    NSArray *all = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID));
    for (NSDictionary *w in all) {
        CGRect r;
        if ([w[(id)kCGWindowLayer] intValue] != 0 || [w[(id)kCGWindowAlpha] doubleValue] < 0.05) continue;
        if (pid && [w[(id)kCGWindowOwnerPID] intValue] != pid) continue;
        if (!CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)w[(id)kCGWindowBounds], &r) || r.size.width < 40 || r.size.height < 40) continue;
        [out addObject:@[ w[(id)kCGWindowNumber], [NSValue valueWithRect:r] ]];
    }
    return out;
}

#pragma mark - Choosing on the frozen screens

@interface ClotPanel : NSPanel
@end
@implementation ClotPanel
- (BOOL)canBecomeKeyWindow {
    return YES;
}
@end

@interface ClotArea : NSView
@property(nonatomic) CGImageRef shot;
@property(nonatomic) CGDirectDisplayID display;
@property(nonatomic) CGRect place;
@property(nonatomic) CGFloat scale;
// On the photograph, in points. `raw` is where the pointer really was, which differs while it is slowed or zoomed.
@property(nonatomic) CGPoint at, raw, from, anchor;
@property(nonatomic) BOOL inside, dragging, square, zoomed, lens, picking;
@property(nonatomic) CGWindowID target;
@property(nonatomic, strong) CALayer *world, *glass;
@property(nonatomic, strong) CAShapeLayer *dim, *lines, *edge, *cross;
@property(nonatomic, strong) CATextLayer *size;
- (void)refresh;
@end

static void use_system_selector(void);

@implementation ClotArea
- (instancetype)initWithFrame:(NSRect)frame shot:(CGImageRef)shot screen:(NSScreen *)screen picking:(BOOL)picking {
    if (!(self = [super initWithFrame:frame])) return nil;
    _shot = CGImageRetain(shot);
    _display = display_of(screen);
    _place = place_of(screen);
    _scale = screen.backingScaleFactor;
    _picking = picking;
    _lens = g_lens != 0;
    self.wantsLayer = YES;
    self.layer.masksToBounds = YES;
    _world = [CALayer layer];
    _world.anchorPoint = CGPointZero;
    _world.contents = (__bridge id)shot;
    _world.contentsGravity = kCAGravityResize;
    _world.magnificationFilter = kCAFilterNearest;
    _dim = [CAShapeLayer layer];
    _dim.fillRule = kCAFillRuleEvenOdd;
    _dim.fillColor = [NSColor colorWithSRGBRed:0.02 green:0 blue:0 alpha:0.42].CGColor;
    _lines = [CAShapeLayer layer];
    _lines.strokeColor = [NSColor colorWithWhite:1 alpha:0.45].CGColor;
    _edge = [CAShapeLayer layer];
    _edge.fillColor = nil;
    _edge.strokeColor = [NSColor colorWithSRGBRed:0.863 green:0.122 blue:0.227 alpha:1].CGColor;
    [self.layer addSublayer:_world];
    _world.frame = self.bounds;
    for (CALayer *l in @[ _dim, _lines, _edge ]) {
        l.frame = self.bounds;
        [_world addSublayer:l];
    }
    _size = [CATextLayer layer];
    _size.fontSize = 12;
    _size.font = (__bridge CFTypeRef)[NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightMedium];
    _size.contentsScale = _scale;
    _size.alignmentMode = kCAAlignmentCenter;
    _size.cornerRadius = 5;
    _size.backgroundColor = [NSColor colorWithWhite:0 alpha:0.75].CGColor;
    [self.layer addSublayer:_size];
    _glass = [CALayer layer];
    _glass.bounds = CGRectMake(0, 0, kLens, kLens);
    _glass.cornerRadius = 12;
    _glass.masksToBounds = YES;
    _glass.borderWidth = 1;
    _glass.borderColor = [NSColor colorWithWhite:1 alpha:0.6].CGColor;
    _glass.backgroundColor = NSColor.blackColor.CGColor;
    _glass.magnificationFilter = kCAFilterNearest;
    _cross = [CAShapeLayer layer];
    _cross.fillColor = nil;
    _cross.strokeColor = _edge.strokeColor;
    _cross.lineWidth = 1;
    CGPathRef one = CGPathCreateWithRect(CGRectMake(kLens / 2 - kLens / 34, kLens / 2 - kLens / 34, kLens / 17, kLens / 17), NULL);
    _cross.path = one;
    CGPathRelease(one);
    [_glass addSublayer:_cross];
    [self.layer addSublayer:_glass];
    [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:self.bounds
                                                       options:NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways | NSTrackingCursorUpdate
                                                         owner:self
                                                      userInfo:nil]];
    [self refresh];
    return self;
}
- (void)dealloc {
    CGImageRelease(_shot);
}
- (BOOL)isFlipped {
    return YES;
}
- (BOOL)acceptsFirstResponder {
    return YES;
}
- (BOOL)acceptsFirstMouse:(NSEvent *)e {
    (void)e;
    return YES;
}

#pragma mark Pointer

- (CGPoint)held:(CGPoint)p {
    return CGPointMake(MIN(MAX(p.x, 0), self.bounds.size.width), MIN(MAX(p.y, 0), self.bounds.size.height));
}
- (CGPoint)shown:(CGPoint)p {
    if (!self.zoomed) return p;
    return CGPointMake(self.anchor.x + (p.x - self.anchor.x) * kZoom, self.anchor.y + (p.y - self.anchor.y) * kZoom);
}
- (void)track:(NSEvent *)e {
    CGPoint raw = [self convertPoint:e.locationInWindow fromView:nil];
    self.inside = YES;
    self.square = (e.modifierFlags & NSEventModifierFlagShift) != 0;
    if (self.zoomed) {
        self.at = [self held:CGPointMake(self.anchor.x + (raw.x - self.anchor.x) / kZoom, self.anchor.y + (raw.y - self.anchor.y) / kZoom)];
        self.raw = raw;
    } else if (e.modifierFlags & NSEventModifierFlagCommand) {
        [self move:CGPointMake((raw.x - self.raw.x) * kSlow, (raw.y - self.raw.y) * kSlow)];
    } else {
        self.at = [self held:raw];
        self.raw = raw;
    }
}
// Moves the chosen point, and the real pointer onto it.
- (void)move:(CGPoint)by {
    self.at = [self held:CGPointMake(self.at.x + by.x, self.at.y + by.y)];
    [self warp];
}
- (void)warp {
    CGPoint p = [self shown:self.at];
    self.raw = p;
    CGWarpMouseCursorPosition(CGPointMake(self.place.origin.x + p.x, self.place.origin.y + p.y));
    // Without this macOS ignores the mouse for a quarter of a second after a jump.
    CGAssociateMouseAndMouseCursorPosition(true);
}

#pragma mark Drawing

- (CGRect)area {
    CGFloat dx = self.at.x - self.from.x, dy = self.at.y - self.from.y;
    if (self.square) {
        CGFloat side = MIN(fabs(dx), fabs(dy));
        dx = copysign(side, dx);
        dy = copysign(side, dy);
    }
    return CGRectStandardize(CGRectMake(self.from.x, self.from.y, dx, dy));
}
- (CGRect)marked {
    if (!self.picking) return self.dragging ? self.area : CGRectNull;
    self.target = 0;
    if (!self.inside) return CGRectNull;
    CGPoint p = CGPointMake(self.at.x + self.place.origin.x, self.at.y + self.place.origin.y);
    for (NSArray *w in g_windows) {
        CGRect r = [w[1] rectValue];
        if (!CGRectContainsPoint(r, p)) continue;
        self.target = [w[0] unsignedIntValue];
        return CGRectOffset(r, -self.place.origin.x, -self.place.origin.y);
    }
    return CGRectNull;
}
- (void)refresh {
    CGSize all = self.bounds.size;
    CGRect area = self.marked;
    BOOL some = !CGRectIsNull(area);
    CGFloat zoom = self.zoomed ? kZoom : 1;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.world.affineTransform = self.zoomed ? CGAffineTransformMake(kZoom, 0, 0, kZoom, self.anchor.x * (1 - kZoom), self.anchor.y * (1 - kZoom)) : CGAffineTransformIdentity;
    CGMutablePathRef dim = CGPathCreateMutable(), lines = CGPathCreateMutable();
    CGPathAddRect(dim, NULL, self.bounds);
    if (some) CGPathAddRect(dim, NULL, area);
    if (self.inside && !self.picking) {
        CGPathMoveToPoint(lines, NULL, self.at.x, 0);
        CGPathAddLineToPoint(lines, NULL, self.at.x, all.height);
        CGPathMoveToPoint(lines, NULL, 0, self.at.y);
        CGPathAddLineToPoint(lines, NULL, all.width, self.at.y);
    }
    self.dim.path = dim;
    self.lines.path = lines;
    self.lines.lineWidth = 1 / self.scale / zoom;
    CGPathRelease(dim);
    CGPathRelease(lines);
    CGPathRef edge = some ? CGPathCreateWithRect(area, NULL) : NULL;
    self.edge.path = edge;
    self.edge.lineWidth = (self.picking ? 3 : 1) / zoom;
    CGPathRelease(edge);
    self.size.hidden = !some;
    if (some) {
        self.size.string = [NSString stringWithFormat:@"%.0f × %.0f", area.size.width, area.size.height];
        CGPoint low = [self shown:CGPointMake(CGRectGetMidX(area), CGRectGetMaxY(area))];
        CGFloat y = low.y + 8;
        if (y + 18 > all.height) y = MIN(low.y, all.height) - 26;
        self.size.frame = CGRectMake(MIN(MAX(low.x - 48, 0), all.width - 96), MAX(y, 0), 96, 18);
    }
    self.glass.hidden = !(self.lens && self.inside && !self.picking && !self.zoomed);
    if (!self.glass.hidden) [self focus];
    [CATransaction commit];
}
// The lens shows 17 by 17 pixels around the chosen point, beside it.
- (void)focus {
    CGFloat x = floor(self.at.x * self.scale) - 8, y = floor(self.at.y * self.scale) - 8;
    CGRect want = CGRectMake(x, y, 17, 17), have = CGRectIntersection(want, CGRectMake(0, 0, (CGFloat)CGImageGetWidth(self.shot), (CGFloat)CGImageGetHeight(self.shot)));
    CGImageRef part = CGRectIsEmpty(have) ? NULL : CGImageCreateWithImageInRect(self.shot, have);
    CGColorSpaceRef rgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(NULL, 17, 17, 8, 0, rgb, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(rgb);
    if (c && part) CGContextDrawImage(c, CGRectMake(have.origin.x - x, 17 - (have.origin.y - y) - have.size.height, have.size.width, have.size.height), part);
    CGImageRef seen = c ? CGBitmapContextCreateImage(c) : NULL;
    self.glass.contents = (__bridge id)seen;
    CGImageRelease(seen);
    CGImageRelease(part);
    CGContextRelease(c);
    CGFloat gx = self.at.x + 24, gy = self.at.y + 24;
    if (gx + kLens > self.bounds.size.width) gx = self.at.x - 24 - kLens;
    if (gy + kLens > self.bounds.size.height) gy = self.at.y - 24 - kLens;
    self.glass.frame = CGRectMake(gx, gy, kLens, kLens);
    self.cross.frame = self.glass.bounds;
}

#pragma mark Events

- (void)cursorUpdate:(NSEvent *)e {
    (void)e;
    [(self.picking ? NSCursor.pointingHandCursor : NSCursor.crosshairCursor) set];
}
- (void)mouseEntered:(NSEvent *)e {
    [self cursorUpdate:e];
    // Keys go to the screen the pointer is on.
    [self.window makeKeyWindow];
    self.raw = [self convertPoint:e.locationInWindow fromView:nil];
    [self track:e];
    [self refresh];
}
- (void)mouseExited:(NSEvent *)e {
    (void)e;
    if (self.dragging) return;
    self.inside = NO;
    [self refresh];
}
- (void)mouseMoved:(NSEvent *)e {
    [self track:e];
    [self refresh];
}
- (void)mouseDown:(NSEvent *)e {
    [self track:e];
    self.from = self.at;
    self.dragging = YES;
}
- (void)mouseDragged:(NSEvent *)e {
    [self track:e];
    [self refresh];
}
- (void)mouseUp:(NSEvent *)e {
    if (!self.dragging) return;
    [self track:e];
    CGRect area = self.area;
    self.dragging = NO;
    if (self.picking) {
        (void)self.marked;
        if (!self.target) return;
        CGWindowID id = self.target;
        SCShareableContent *content = g_content;
        uncover();
        shoot_window(id, content);
        return;
    }
    // A click without a drag is a slip.
    if (area.size.width * self.scale < kLeast || area.size.height * self.scale < kLeast) {
        [self refresh];
        return;
    }
    if (g_goal == BC_SCROLL || g_goal == BC_SCROLL_UP) {
        if (area.size.width < 60 || area.size.height < 60) {
            [self refresh];
            return;
        }
        CGDirectDisplayID display = self.display;
        g_busy = NO;
        g_round++;
        uncover();
        bc_scroll_begin(display, screen_of(display), area, g_goal == BC_SCROLL_UP);
        return;
    }
    CGImageRef part = cut(self.shot, area, self.bounds.size);
    if (part && g_goal == BC_TEXT_AREA) {
        bc_read_image(part);
        CGImageRelease(part);
        finish(BC_READING);
        return;
    }
    if (part) {
        bc_doc_set(part, self.scale);
        g_last_display = self.display;
        g_last = area;
    }
    CGImageRelease(part);
    finish(part ? BC_CAPTURED : BC_FAILED);
}
- (void)rightMouseDown:(NSEvent *)e {
    (void)e;
    finish(BC_CANCELED);
}
- (void)flagsChanged:(NSEvent *)e {
    self.square = (e.modifierFlags & NSEventModifierFlagShift) != 0;
    [self refresh];
}
- (void)keyDown:(NSEvent *)e {
    CGFloat step = ((e.modifierFlags & NSEventModifierFlagShift) ? 10 : 1) / self.scale;
    switch (e.keyCode) {
    case 53: finish(BC_CANCELED); return;
    case 0: case 123: [self move:CGPointMake(-step, 0)]; break;
    case 2: case 124: [self move:CGPointMake(step, 0)]; break;
    case 1: case 125: [self move:CGPointMake(0, step)]; break;
    case 13: case 126: [self move:CGPointMake(0, -step)]; break;
    case 37: self.lens = !self.lens; break;
    case 6:
        if (e.isARepeat || self.zoomed || self.picking) return;
        self.anchor = self.at;
        self.zoomed = YES;
        break;
    case 49:
        if (e.isARepeat || self.dragging || g_goal != BC_AREA) return;
        if (self.picking) {
            use_system_selector();
            return;
        }
        for (NSPanel *p in g_panels) {
            ClotArea *v = p.contentView;
            v.picking = YES;
            v.zoomed = NO;
            [v refresh];
        }
        [NSCursor.pointingHandCursor set];
        return;
    default: return;
    }
    [self refresh];
}
- (void)keyUp:(NSEvent *)e {
    if (e.keyCode != 6 || !self.zoomed) return;
    self.zoomed = NO;
    [self warp];
    [self refresh];
}
- (void)cancelOperation:(id)sender {
    (void)sender;
    finish(BC_CANCELED);
}
@end

static BOOL holds_keyboard(void) {
    for (NSPanel *p in g_panels)
        if (p.keyWindow) return YES;
    return NO;
}

// Screens covered by a picture that hears no keys would look like a frozen Mac.
static void leave_when_deaf(uint64_t round, int64_t after) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, after), dispatch_get_main_queue(), ^{
        if (round == g_round && g_busy && g_panels && !holds_keyboard()) finish(BC_CANCELED);
    });
}

static void cover(NSDictionary<NSNumber *, id> *shots, BOOL picking) {
    uint64_t round = g_round;
    g_windows = windows_of(0);
    g_panels = [NSMutableArray array];
    NSScreen *under = bc_mouse_screen();
    NSPanel *first = nil;
    for (NSNumber *key in shots) {
        NSScreen *screen = screen_of(key.unsignedIntValue);
        if (!screen) continue;
        ClotPanel *p = [[ClotPanel alloc] initWithContentRect:screen.frame
                                                      styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                                        backing:NSBackingStoreBuffered
                                                          defer:NO];
        p.title = kClotPanel;
        p.releasedWhenClosed = NO;
        p.level = CGShieldingWindowLevel();
        p.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorStationary | NSWindowCollectionBehaviorIgnoresCycle;
        p.animationBehavior = NSWindowAnimationBehaviorNone;
        p.hidesOnDeactivate = NO;
        p.hasShadow = NO;
        p.acceptsMouseMovedEvents = YES;
        ClotArea *v = [[ClotArea alloc] initWithFrame:(NSRect){NSZeroPoint, screen.frame.size} shot:(__bridge CGImageRef)shots[key] screen:screen picking:picking];
        p.contentView = v;
        [p setFrame:screen.frame display:YES];
        if (screen == under) {
            NSPoint m = NSEvent.mouseLocation;
            v.raw = v.at = CGPointMake(m.x - screen.frame.origin.x, NSMaxY(screen.frame) - m.y);
            v.inside = YES;
            [v refresh];
        }
        [p orderFrontRegardless];
        [p makeFirstResponder:v];
        [g_panels addObject:p];
        if (!first || screen == under) first = p;
    }
    if (!first) {
        finish(BC_FAILED);
        return;
    }
    [first makeKeyWindow];
    [(picking ? NSCursor.pointingHandCursor : NSCursor.crosshairCursor) set];
    g_watch = [NSNotificationCenter.defaultCenter addObserverForName:NSWindowDidResignKeyNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
        if ([g_panels containsObject:n.object]) leave_when_deaf(round, (int64_t)(0.2 * NSEC_PER_SEC));
    }];
    leave_when_deaf(round, NSEC_PER_SEC);
    g_delay = (CACurrentMediaTime() - g_began) * 1000;
}

// The selector macOS itself has, for spaces and fullscreen apps where an overlay gets in the way.
static void use_system_selector(void) {
    uncover();
    uint64_t round = g_round;
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingPathExtension:@"png"]];
    NSTask *t = [NSTask new];
    t.executableURL = [NSURL fileURLWithPath:@"/usr/sbin/screencapture"];
    t.arguments = @[ @"-i", @"-x", path ];
    t.terminationHandler = ^(NSTask *task) {
        (void)task;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (round != g_round) return;
            const char *p = path.UTF8String;
            int32_t ok = bc_doc_open((const uint8_t *)p, strlen(p));
            [NSFileManager.defaultManager removeItemAtPath:path error:nil];
            // Escape leaves no file.
            finish(ok ? BC_CAPTURED : BC_CANCELED);
        });
    };
    if (![t launchAndReturnError:nil]) finish(BC_FAILED);
}

#pragma mark - Starting

static void shoot_screen(void) {
    CGDirectDisplayID disp = display_of(bc_mouse_screen());
    photograph(@(disp), g_pointer != 2, ^(NSDictionary<NSNumber *, id> *shots) {
        CGImageRef img = (__bridge CGImageRef)shots[@(disp)];
        if (img) bc_doc_set(img, screen_of(disp).backingScaleFactor);
        finish(img ? BC_CAPTURED : BC_FAILED);
    });
}

static void count_down(void) {
    __block uint64_t left = g_wait;
    bc_tray_title([NSString stringWithFormat:@" %llu", left]);
    g_count = [NSTimer scheduledTimerWithTimeInterval:1 repeats:YES block:^(NSTimer *t) {
        if (--left > 0) {
            bc_tray_title([NSString stringWithFormat:@" %llu", left]);
            return;
        }
        [t invalidate];
        g_count = nil;
        bc_tray_title(@"");
        shoot_screen();
    }];
}

static void begin(void) {
    NSRunningApplication *front = NSWorkspace.sharedWorkspace.frontmostApplication;
    if (front.processIdentifier != getpid()) g_app = front.localizedName;
    g_busy = YES;
    g_dressed = NO;
    g_delay = 0;
    g_began = CACurrentMediaTime();
    g_round++;
}

int32_t bc_shoot_rect(double x, double y, double w, double h, uint64_t read) {
    @autoreleasepool {
        if (g_busy || g_count) return 0;
        CGRect want = CGRectMake(x, y, w, h), most = CGRectNull;
        NSScreen *on = nil;
        for (NSScreen *s in NSScreen.screens) {
            CGRect part = CGRectIntersection(place_of(s), want);
            if (CGRectIsEmpty(part) || (on && part.size.width * part.size.height <= most.size.width * most.size.height)) continue;
            most = part;
            on = s;
        }
        if (!on) return -1;
        CGRect place = place_of(on), area = CGRectOffset(most, -place.origin.x, -place.origin.y);
        CGDirectDisplayID disp = display_of(on);
        begin();
        photograph(@(disp), g_pointer == 1 && !read, ^(NSDictionary<NSNumber *, id> *shots) {
            CGImageRef img = (__bridge CGImageRef)shots[@(disp)], part = img ? cut(img, area, place.size) : NULL;
            if (part && read) bc_read_image(part);
            else if (part) bc_doc_set(part, on.backingScaleFactor);
            CGImageRelease(part);
            finish(!part ? BC_FAILED : read ? BC_READING : BC_CAPTURED);
        });
        return 1;
    }
}

int32_t bc_shoot_window(uint64_t id_) {
    @autoreleasepool {
        if (g_busy || g_count) return 0;
        begin();
        uint64_t round = g_round;
        [SCShareableContent getShareableContentExcludingDesktopWindows:NO onScreenWindowsOnly:NO completionHandler:^(SCShareableContent *content, NSError *e) {
            (void)e;
            dispatch_async(dispatch_get_main_queue(), ^{
                if (round == g_round && g_busy) shoot_window((CGWindowID)id_, content);
            });
        }];
        return 1;
    }
}

static NSArray<NSDictionary *> *listed(void) {
    NSMutableArray *out = [NSMutableArray array];
    NSArray *all = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID));
    for (NSDictionary *w in all) {
        CGRect r;
        if ([w[(id)kCGWindowLayer] intValue] != 0 || [w[(id)kCGWindowAlpha] doubleValue] < 0.05) continue;
        if (!CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)w[(id)kCGWindowBounds], &r) || r.size.width < 40 || r.size.height < 40) continue;
        [out addObject:@{
            @"id" : w[(id)kCGWindowNumber], @"app" : w[(id)kCGWindowOwnerName] ?: @"", @"title" : w[(id)kCGWindowName] ?: @"",
            @"x" : @(r.origin.x), @"y" : @(r.origin.y), @"width" : @(r.size.width), @"height" : @(r.size.height)
        }];
    }
    return out;
}

void bc_windows(uint64_t json) {
    @autoreleasepool {
        NSArray<NSDictionary *> *all = listed();
        if (json) {
            NSData *d = [NSJSONSerialization dataWithJSONObject:all options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:nil];
            bc_text_set(BC_TEXT_WINDOWS, d ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : @"[]");
            return;
        }
        NSMutableArray *lines = [NSMutableArray array];
        for (NSDictionary *w in all) {
            NSString *title = [[w[@"title"] componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet] componentsJoinedByString:@" "];
            [lines addObject:[NSString stringWithFormat:@"%@\t%@\t%@,%@,%@,%@\t%@", w[@"id"], w[@"app"], w[@"x"], w[@"y"], w[@"width"], w[@"height"], title]];
        }
        bc_text_set(BC_TEXT_WINDOWS, [lines componentsJoinedByString:@"\n"]);
    }
}

uint64_t bc_window_of(const uint8_t *app, size_t len) {
    @autoreleasepool {
        NSString *want = len ? [[NSString alloc] initWithBytes:app length:len encoding:NSUTF8StringEncoding] : nil;
        for (NSDictionary *w in listed())
            if (want && [w[@"app"] caseInsensitiveCompare:want] == NSOrderedSame) return [w[@"id"] unsignedLongLongValue];
        return 0;
    }
}

int32_t bc_shoot(uint64_t kind) {
    @autoreleasepool {
        if (g_count) {
            [g_count invalidate];
            g_count = nil;
            bc_tray_title(@"");
            finish(BC_CANCELED);
            if (kind == BC_DELAYED) return 1;
        }
        if (g_busy) return 0;
        if (bc_scroll_done()) return kind == BC_SCROLL || kind == BC_SCROLL_UP;
        g_goal = kind == BC_TEXT_AREA || kind == BC_SCROLL || kind == BC_SCROLL_UP ? kind : BC_AREA;
        begin();
        switch (kind) {
        case BC_AREA:
            if (g_system) use_system_selector();
            else photograph(nil, g_pointer == 1, ^(NSDictionary *shots) { cover(shots, NO); });
            break;
        case BC_TEXT_AREA:
        case BC_SCROLL:
        case BC_SCROLL_UP: photograph(nil, NO, ^(NSDictionary *shots) { cover(shots, NO); }); break;
        case BC_WINDOW: photograph(nil, NO, ^(NSDictionary *shots) { cover(shots, YES); }); break;
        case BC_FULL: shoot_screen(); break;
        case BC_DELAYED:
            if (g_wait) count_down();
            else shoot_screen();
            break;
        case BC_REPEAT: {
            NSScreen *s = g_last_display ? screen_of(g_last_display) : nil;
            if (!s) {
                finish(BC_NO_AREA);
                break;
            }
            CGDirectDisplayID disp = g_last_display;
            photograph(@(disp), g_pointer == 1, ^(NSDictionary<NSNumber *, id> *shots) {
                CGImageRef img = (__bridge CGImageRef)shots[@(disp)], part = img ? cut(img, g_last, s.frame.size) : NULL;
                if (part) bc_doc_set(part, s.backingScaleFactor);
                CGImageRelease(part);
                finish(part ? BC_CAPTURED : BC_FAILED);
            });
            break;
        }
        case BC_ACTIVE: {
            NSArray *one = windows_of(NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier).firstObject;
            // Nothing in front, as on an empty desktop: let the user point at one.
            if (!one) {
                photograph(nil, NO, ^(NSDictionary *shots) { cover(shots, YES); });
                break;
            }
            uint64_t round = g_round;
            [SCShareableContent getShareableContentWithCompletionHandler:^(SCShareableContent *content, NSError *e) {
                (void)e;
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (round == g_round && g_busy) shoot_window([one[0] unsignedIntValue], content);
                });
            }];
            break;
        }
        default: finish(BC_CANCELED);
        }
        return 1;
    }
}

double bc_area_delay(void) { return g_delay; }

void bc_area_drive(double x, double y, double w, double h) {
    @autoreleasepool {
        NSPanel *p = nil;
        for (NSPanel *q in g_panels)
            if (NSEqualPoints(q.frame.origin, NSZeroPoint)) p = q;
        CGFloat top = p.frame.size.height;
        NSEventType kinds[3] = {NSEventTypeLeftMouseDown, NSEventTypeLeftMouseDragged, NSEventTypeLeftMouseUp};
        for (int i = 0; i < 3; i++) {
            NSPoint at = i ? NSMakePoint(x + w, top - y - h) : NSMakePoint(x, top - y);
            [p sendEvent:[NSEvent mouseEventWithType:kinds[i] location:at modifierFlags:0 timestamp:CACurrentMediaTime() windowNumber:p.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1]];
        }
    }
}

void bc_area_key(uint64_t code) {
    @autoreleasepool {
        for (NSPanel *p in [g_panels copy]) {
            if (!p.keyWindow) continue;
            [p sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:CACurrentMediaTime() windowNumber:p.windowNumber context:nil characters:@" " charactersIgnoringModifiers:@" " isARepeat:NO keyCode:(unsigned short)code]];
        }
    }
}
