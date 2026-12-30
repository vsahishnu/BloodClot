// What happens to a finished picture: clipboard, files, the thumbnail, and telling the user.
#import "clot_out.h"
#import "clot_area.h"
#import "clot_mac.h"
#import <QuartzCore/QuartzCore.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <UserNotifications/UserNotifications.h>

static uint64_t g_format, g_half, g_notes;

void bc_out_options(uint64_t format, uint64_t half, uint64_t notes) {
    g_format = format;
    g_half = half;
    g_notes = notes;
}

static NSString *text_of(const uint8_t *p, size_t len) {
    if (!p || !len) return @"";
    return [[NSString alloc] initWithBytes:p length:len encoding:NSUTF8StringEncoding] ?: @"";
}

#pragma mark - Files

static CGImageRef redrawn(CGImageRef img, size_t w, size_t h, BOOL opaque) CF_RETURNS_RETAINED {
    CGColorSpaceRef space = CGImageGetColorSpace(img);
    BOOL usable = space && CGColorSpaceGetModel(space) == kCGColorSpaceModelRGB && CGColorSpaceSupportsOutput(space);
    CGColorSpaceRef own = usable ? CGColorSpaceRetain(space) : CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(NULL, w, h, 8, 0, own, opaque ? (CGBitmapInfo)kCGImageAlphaNoneSkipLast : (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(own);
    if (!c) return NULL;
    CGRect all = CGRectMake(0, 0, (CGFloat)w, (CGFloat)h);
    if (opaque) {
        CGContextSetRGBFillColor(c, 1, 1, 1, 1);
        CGContextFillRect(c, all);
    }
    CGContextSetInterpolationQuality(c, kCGInterpolationHigh);
    CGContextDrawImage(c, all, img);
    CGImageRef out = CGBitmapContextCreateImage(c);
    CGContextRelease(c);
    return out;
}

static NSData *encoded(CGImageRef img, UTType *type, CGFloat scale) {
    NSMutableData *out = [NSMutableData data];
    CGImageRef flat = [type isEqual:UTTypeJPEG] ? redrawn(img, CGImageGetWidth(img), CGImageGetHeight(img), YES) : CGImageRetain(img);
    CGImageDestinationRef d = flat ? CGImageDestinationCreateWithData((__bridge CFMutableDataRef)out, (__bridge CFStringRef)type.identifier, 1, NULL) : NULL;
    BOOL ok = NO;
    if (d) {
        NSDictionary *about = @{
            (id)kCGImagePropertyDPIWidth : @(72 * scale), (id)kCGImagePropertyDPIHeight : @(72 * scale), (id)kCGImageDestinationLossyCompressionQuality : @0.9
        };
        CGImageDestinationAddImage(d, flat, (__bridge CFDictionaryRef)about);
        ok = CGImageDestinationFinalize(d);
        CFRelease(d);
    }
    CGImageRelease(flat);
    return ok ? out : nil;
}

static BOOL has_alpha(CGImageRef img) {
    CGImageAlphaInfo a = CGImageGetAlphaInfo(img);
    return a != kCGImageAlphaNone && a != kCGImageAlphaNoneSkipFirst && a != kCGImageAlphaNoneSkipLast;
}

// The document as it leaves the app. `*type` is what was asked for, or nil to follow the settings.
static NSData *finished(UTType *__strong *type, CGRect part) {
    CGImageRef doc = bc_doc_final(part);
    if (!doc) return nil;
    CGFloat scale = bc_doc_scale();
    CGImageRef img = NULL;
    if (g_half && scale > 1) {
        img = redrawn(doc, (size_t)MAX(1, round((CGFloat)CGImageGetWidth(doc) / scale)), (size_t)MAX(1, round((CGFloat)CGImageGetHeight(doc) / scale)), !has_alpha(doc));
        scale = 1;
    } else {
        img = CGImageRetain(doc);
    }
    CGImageRelease(doc);
    if (!img) return nil;
    if (!*type) *type = g_format == 2 ? UTTypeJPEG : UTTypePNG;
    NSData *out = encoded(img, *type, scale);
    CGImageRelease(img);
    return out;
}

// PNG for text and flat areas, which it packs well, and JPEG for photographs, which it doesn't.
static NSData *finished_as_set(UTType *__strong *type) {
    NSData *png = finished(type, CGRectNull);
    if (g_format != 0 || !png) return png;
    CGImageRef doc = bc_doc();
    double pixels = (double)CGImageGetWidth(doc) * (double)CGImageGetHeight(doc) / (g_half ? bc_doc_scale() * bc_doc_scale() : 1);
    if ((double)png.length / pixels < 1.0 || pixels < 40000) return png;
    UTType *jpeg = UTTypeJPEG;
    NSData *small = finished(&jpeg, CGRectNull);
    if (!small || small.length * 2 > png.length) return png;
    *type = UTTypeJPEG;
    return small;
}

static NSString *g_template;

static NSString *named(NSString *template, NSString *app) {
    NSDateFormatter *f = [NSDateFormatter new];
    f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    f.calendar = [NSCalendar calendarWithIdentifier:NSCalendarIdentifierGregorian];
    NSDictionary<NSString *, NSString *> *parts = @{
        @"{date}" : @"yyyy-MM-dd", @"{time}" : @"HH.mm.ss", @"{year}" : @"yyyy", @"{month}" : @"MM", @"{monthname}" : @"MMMM", @"{day}" : @"dd",
        @"{hour}" : @"HH", @"{minute}" : @"mm", @"{second}" : @"ss", @"{week}" : @"ww"
    };
    NSString *out = [template stringByReplacingOccurrencesOfString:@"{app}" withString:app.length ? app : @"Screen"];
    for (NSString *part in parts) {
        f.dateFormat = parts[part];
        out = [out stringByReplacingOccurrencesOfString:part withString:[f stringFromDate:NSDate.date]];
    }
    // What a file can't be called, or would hide it.
    out = [[out componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"/:\n"]] componentsJoinedByString:@"-"];
    while ([out hasPrefix:@"."]) out = [out substringFromIndex:1];
    out = [out stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if (out.length > 180) out = [out substringToIndex:180];
    return out.length ? out : @"BloodClot";
}

void bc_name_files(const uint8_t *template, size_t len) {
    @autoreleasepool {
        g_template = text_of(template, len);
        bc_text_set(BC_TEXT_SAMPLE, named(g_template, @"Safari"));
    }
}

static NSString *file_name(void) { return named(g_template ?: @"BloodClot {date} at {time}", bc_shot_app()); }

static NSString *usual_folder(void) {
    return [NSSearchPathForDirectoriesInDomains(NSPicturesDirectory, NSUserDomainMask, YES).firstObject stringByAppendingPathComponent:@"BloodClot"];
}

static NSString *write_into(NSString *dir) {
    UTType *type = nil;
    NSData *data = finished_as_set(&type);
    if (!data || ![NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil]) return nil;
    NSString *base = [dir stringByAppendingPathComponent:file_name()], *ext = [type isEqual:UTTypeJPEG] ? @"jpg" : @"png";
    for (int i = 1; i < 100; i++) {
        NSString *path = [i == 1 ? base : [base stringByAppendingFormat:@" %d", i] stringByAppendingPathExtension:ext];
        NSError *e = nil;
        if ([data writeToFile:path options:NSDataWritingWithoutOverwriting error:&e]) return path;
        if (e.code != NSFileWriteFileExistsError) return nil;
    }
    return nil;
}

int32_t bc_copy(uint64_t x, uint64_t y, uint64_t w, uint64_t h) {
    @autoreleasepool {
        UTType *type = UTTypePNG;
        NSData *png = finished(&type, w && h ? CGRectMake((CGFloat)x, (CGFloat)y, (CGFloat)w, (CGFloat)h) : CGRectNull);
        if (!png) return 0;
        [NSPasteboard.generalPasteboard clearContents];
        BOOL ok = [NSPasteboard.generalPasteboard setData:png forType:NSPasteboardTypePNG];
        if (ok) bc_tray_blink();
        return ok ? 1 : 0;
    }
}

int32_t bc_save(const uint8_t *dir, size_t len) {
    @autoreleasepool {
        NSString *to = text_of(dir, len);
        NSString *path = write_into(to.length ? to.stringByExpandingTildeInPath : usual_folder());
        if (!path) return 0;
        bc_text_set(BC_TEXT_SAVED, path.stringByAbbreviatingWithTildeInPath);
        bc_tray_blink();
        return 1;
    }
}

int32_t bc_save_to(const uint8_t *path, size_t len) {
    @autoreleasepool {
        NSString *to = text_of(path, len);
        UTType *as = [UTType typeWithFilenameExtension:to.pathExtension], *type = [as conformsToType:UTTypeJPEG] ? UTTypeJPEG : UTTypePNG;
        NSData *data = to.length ? finished(&type, CGRectNull) : nil;
        return [data writeToFile:to options:NSDataWritingAtomic error:nil] ? 1 : 0;
    }
}

int32_t bc_save_as(void) {
    @autoreleasepool {
        if (!bc_doc()) return -1;
        NSSavePanel *p = [NSSavePanel savePanel];
        UTType *type = nil;
        (void)finished_as_set(&type);
        p.allowedContentTypes = @[ type ?: UTTypePNG, [type isEqual:UTTypeJPEG] ? UTTypePNG : UTTypeJPEG ];
        p.nameFieldStringValue = file_name();
        p.canCreateDirectories = YES;
        [NSApp activateIgnoringOtherApps:YES];
        if ([p runModal] != NSModalResponseOK || !p.URL) return 0;
        // The ending that was typed decides.
        UTType *as = [UTType typeWithFilenameExtension:p.URL.pathExtension];
        type = [as conformsToType:UTTypeJPEG] ? UTTypeJPEG : UTTypePNG;
        NSData *data = finished(&type, CGRectNull);
        if (![data writeToURL:p.URL options:NSDataWritingAtomic error:nil]) return -1;
        bc_text_set(BC_TEXT_SAVED, p.URL.path.stringByAbbreviatingWithTildeInPath);
        bc_tray_blink();
        return 1;
    }
}

void bc_choose_folder(void) {
    @autoreleasepool {
        NSOpenPanel *p = [NSOpenPanel openPanel];
        p.canChooseDirectories = YES;
        p.canChooseFiles = NO;
        p.canCreateDirectories = YES;
        p.prompt = @"Choose";
        [NSApp activateIgnoringOtherApps:YES];
        if ([p runModal] != NSModalResponseOK || !p.URL) return;
        bc_text_set(BC_TEXT_FOLDER, p.URL.path);
        bc_push(BC_FOLDER);
    }
}

#pragma mark - Dragging out

@interface ClotDrag : NSObject <NSDraggingSource>
@end
@implementation ClotDrag
- (NSDragOperation)draggingSession:(NSDraggingSession *)s sourceOperationMaskForDraggingContext:(NSDraggingContext)context {
    (void)s;
    (void)context;
    return NSDragOperationCopy;
}
@end

void bc_drag_out(NSView *view, NSEvent *e) {
    static ClotDrag *source;
    if (!source) source = [ClotDrag new];
    if (!bc_doc()) return;
    // Left for the system to clean up: apps like Yoink read the file much later.
    NSString *path = write_into([NSTemporaryDirectory() stringByAppendingPathComponent:@"BloodClot"]);
    if (!path) return;
    NSDraggingItem *it = [[NSDraggingItem alloc] initWithPasteboardWriter:[NSURL fileURLWithPath:path]];
    CGFloat w = (CGFloat)CGImageGetWidth(bc_doc()), h = (CGFloat)CGImageGetHeight(bc_doc()), k = MIN(1, 160 / MAX(w, h));
    NSPoint at = [view convertPoint:e.locationInWindow fromView:nil];
    NSImage *img = [[NSImage alloc] initWithCGImage:bc_doc() size:NSMakeSize(w * k, h * k)];
    [it setDraggingFrame:NSMakeRect(at.x - w * k / 2, at.y - h * k / 2, w * k, h * k) contents:img];
    [view beginDraggingSessionWithItems:@[ it ] event:e source:source];
}

#pragma mark - Panels

void bc_dress_panel(NSPanel *p) {
    p.title = kClotPanel;
    p.releasedWhenClosed = NO;
    p.level = NSStatusWindowLevel;
    p.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorStationary | NSWindowCollectionBehaviorIgnoresCycle;
    p.hidesOnDeactivate = NO;
    p.opaque = NO;
    p.backgroundColor = NSColor.clearColor;
    p.hasShadow = YES;
}

NSPanel *bc_panel(NSRect frame) {
    NSPanel *p = [[NSPanel alloc] initWithContentRect:frame styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel backing:NSBackingStoreBuffered defer:NO];
    bc_dress_panel(p);
    return p;
}

static void fade(NSPanel *p, void (^then)(void)) {
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *c) {
        c.duration = 0.18;
        p.animator.alphaValue = 0;
    } completionHandler:^{
        [p orderOut:nil];
        if (then) then();
    }];
}

static NSColor *ground(void) { return [NSColor colorWithSRGBRed:0.055 green:0.04 blue:0.043 alpha:0.97]; }
static NSColor *red(void) { return [NSColor colorWithSRGBRed:0.863 green:0.122 blue:0.227 alpha:1]; }

// A message that can be thrown away with an upward drag.
@interface ClotToast : NSView
@property(nonatomic) NSPoint from;
@end
static NSPanel *g_toast;
static uint64_t g_toast_round;

static void toast_away(void) {
    NSPanel *p = g_toast;
    g_toast = nil;
    if (p) fade(p, nil);
}

@implementation ClotToast
- (BOOL)acceptsFirstMouse:(NSEvent *)e {
    (void)e;
    return YES;
}
- (void)mouseDown:(NSEvent *)e {
    (void)e;
    self.from = NSEvent.mouseLocation;
}
- (void)mouseDragged:(NSEvent *)e {
    (void)e;
    CGFloat up = NSEvent.mouseLocation.y - self.from.y;
    if (up > 14) toast_away();
}
- (void)picked:(id)sender {
    (void)sender;
    toast_away();
    bc_push(BC_UNBREAK);
}
@end

void bc_toast(NSString *text, NSString *action) {
    [g_toast orderOut:nil];
    NSTextField *label = [NSTextField labelWithString:text];
    label.font = [NSFont systemFontOfSize:13 weight:NSFontWeightMedium];
    label.textColor = NSColor.whiteColor;
    label.lineBreakMode = NSLineBreakByTruncatingMiddle;
    [label sizeToFit];
    CGFloat words = MIN(label.frame.size.width, 460), h = 36;
    NSButton *b = nil;
    if (action) {
        b = [NSButton buttonWithTitle:action target:nil action:@selector(picked:)];
        b.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
        b.controlSize = NSControlSizeSmall;
        [b sizeToFit];
    }
    CGFloat w = words + 48 + (b ? b.frame.size.width + 8 : 0);
    NSRect room = bc_mouse_screen().visibleFrame;
    NSPanel *p = bc_panel(NSMakeRect(round(NSMidX(room) - w / 2), NSMaxY(room) - h - 12, w, h));
    ClotToast *v = [[ClotToast alloc] initWithFrame:NSMakeRect(0, 0, w, h)];
    v.wantsLayer = YES;
    v.layer.backgroundColor = ground().CGColor;
    v.layer.cornerRadius = h / 2;
    v.layer.borderWidth = 1;
    v.layer.borderColor = [NSColor colorWithWhite:1 alpha:0.12].CGColor;
    NSView *dot = [[NSView alloc] initWithFrame:NSMakeRect(16, h / 2 - 4, 8, 8)];
    dot.wantsLayer = YES;
    dot.layer.backgroundColor = red().CGColor;
    dot.layer.cornerRadius = 4;
    label.frame = NSMakeRect(32, (h - label.frame.size.height) / 2, words, label.frame.size.height);
    if (b) {
        b.target = v;
        b.frameOrigin = NSMakePoint(40 + words, (h - b.frame.size.height) / 2);
        [v addSubview:b];
    }
    [v addSubview:dot];
    [v addSubview:label];
    p.contentView = v;
    [p orderFrontRegardless];
    g_toast = p;
    uint64_t round = ++g_toast_round;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((action ? 5 : 2.5) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (round == g_toast_round) toast_away();
    });
}

void bc_say_unbreak(const uint8_t *text, size_t len) {
    @autoreleasepool {
        if (g_notes != 2) bc_toast(text_of(text, len), @"Remove line breaks");
    }
}

void bc_say(const uint8_t *text, size_t len) {
    @autoreleasepool {
        NSString *what = text_of(text, len);
        if (g_notes == 2 || !what.length) return;
        // Only an app bundle may use notifications; asking without one ends the process.
        if (g_notes == 0 || !NSBundle.mainBundle.bundleIdentifier) {
            bc_toast(what, nil);
            return;
        }
        UNUserNotificationCenter *center = UNUserNotificationCenter.currentNotificationCenter;
        [center requestAuthorizationWithOptions:UNAuthorizationOptionAlert completionHandler:^(BOOL granted, NSError *e) {
            (void)e;
            if (!granted) {
                dispatch_async(dispatch_get_main_queue(), ^{ bc_toast(what, nil); });
                return;
            }
            UNMutableNotificationContent *c = [UNMutableNotificationContent new];
            c.title = @"BloodClot";
            c.body = what;
            [center addNotificationRequest:[UNNotificationRequest requestWithIdentifier:NSUUID.UUID.UUIDString content:c trigger:nil] withCompletionHandler:nil];
        }];
    }
}

#pragma mark - Thumbnail

@interface ClotThumb : NSView
@property(nonatomic, strong) NSStackView *bar;
@property(nonatomic) BOOL over;
@property(nonatomic) BOOL pressed;
@end
static NSPanel *g_thumb;
static uint64_t g_thumb_round;

static void thumb_away(void) {
    NSPanel *p = g_thumb;
    g_thumb = nil;
    g_thumb_round++;
    if (p) fade(p, nil);
}

static void thumb_timer(void) {
    uint64_t round = ++g_thumb_round;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 6 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (round == g_thumb_round && g_thumb) thumb_away();
    });
}

@implementation ClotThumb {
    BOOL _stay;
}
- (instancetype)initWithFrame:(NSRect)f image:(CGImageRef)img stay:(BOOL)stay {
    if (!(self = [super initWithFrame:f])) return nil;
    _stay = stay;
    self.wantsLayer = YES;
    self.layer.backgroundColor = ground().CGColor;
    self.layer.cornerRadius = 10;
    self.layer.masksToBounds = YES;
    self.layer.borderWidth = 1;
    self.layer.borderColor = [NSColor colorWithWhite:1 alpha:0.18].CGColor;
    NSImageView *pic = [[NSImageView alloc] initWithFrame:self.bounds];
    pic.image = [[NSImage alloc] initWithCGImage:img size:NSZeroSize];
    pic.imageScaling = NSImageScaleProportionallyUpOrDown;
    [self addSubview:pic];
    NSMutableArray *buttons = [NSMutableArray array];
    NSArray *all = @[ @[ @"doc.on.doc", @"Copy", @(BC_COPY) ], @[ @"square.and.arrow.down", @"Save", @(BC_SAVE) ], @[ @"pencil", @"Edit", @(BC_SHOW) ], @[ @"xmark", @"Close", @0 ] ];
    for (NSArray *one in all) {
        NSImage *icon = [[NSImage imageWithSystemSymbolName:one[0] accessibilityDescription:one[1]] imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:14 weight:NSFontWeightMedium]];
        NSButton *b = [NSButton buttonWithImage:icon target:self action:@selector(picked:)];
        b.bordered = NO;
        b.contentTintColor = NSColor.whiteColor;
        b.toolTip = one[1];
        b.tag = [one[2] integerValue];
        [b.widthAnchor constraintEqualToConstant:34].active = YES;
        [b.heightAnchor constraintEqualToConstant:30].active = YES;
        [buttons addObject:b];
    }
    _bar = [NSStackView stackViewWithViews:buttons];
    _bar.spacing = 4;
    _bar.wantsLayer = YES;
    _bar.layer.backgroundColor = [NSColor colorWithWhite:0 alpha:0.78].CGColor;
    _bar.layer.cornerRadius = 8;
    _bar.frame = NSMakeRect((f.size.width - 152) / 2, 8, 152, 32);
    _bar.hidden = YES;
    [self addSubview:_bar];
    [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:self.bounds options:NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways owner:self userInfo:nil]];
    return self;
}
- (NSView *)hitTest:(NSPoint)p {
    NSView *v = [super hitTest:p];
    return [v isKindOfClass:NSButton.class] ? v : (v ? self : nil);
}
- (BOOL)acceptsFirstMouse:(NSEvent *)e {
    (void)e;
    return YES;
}
- (void)picked:(NSButton *)b {
    if (b.tag) bc_push((uint8_t)b.tag);
    thumb_away();
}
- (void)mouseEntered:(NSEvent *)e {
    (void)e;
    self.bar.hidden = NO;
    g_thumb_round++;
}
- (void)mouseExited:(NSEvent *)e {
    (void)e;
    self.bar.hidden = YES;
    if (!_stay && g_thumb) thumb_timer();
}
- (void)mouseDown:(NSEvent *)e {
    (void)e;
    self.pressed = YES;
}
- (void)mouseDragged:(NSEvent *)e {
    if (!self.pressed) return;
    self.pressed = NO;
    bc_drag_out(self, e);
}
- (void)mouseUp:(NSEvent *)e {
    (void)e;
    if (!self.pressed) return;
    self.pressed = NO;
    bc_push(BC_SHOW);
    thumb_away();
}
@end

void bc_thumb(uint64_t stay) {
    @autoreleasepool {
        CGImageRef doc = bc_doc_final(CGRectNull);
        if (!doc) return;
        [g_thumb orderOut:nil];
        CGFloat w = (CGFloat)CGImageGetWidth(doc), h = (CGFloat)CGImageGetHeight(doc), k = MIN(MIN(240 / w, 180 / h), 1);
        NSSize size = NSMakeSize(MAX(round(w * k), 172), MAX(round(h * k), 72));
        NSRect room = bc_mouse_screen().visibleFrame;
        NSPanel *p = bc_panel(NSMakeRect(NSMaxX(room) - size.width - 20, NSMinY(room) + 20, size.width, size.height));
        p.contentView = [[ClotThumb alloc] initWithFrame:(NSRect){NSZeroPoint, size} image:doc stay:stay != 0];
        CGImageRelease(doc);
        [p orderFrontRegardless];
        g_thumb = p;
        g_thumb_round++;
        if (!stay) thumb_timer();
    }
}

#pragma mark - Printing and colors

void bc_print(void) {
    @autoreleasepool {
        CGImageRef img = bc_doc_final(CGRectNull);
        if (!img) return;
        NSSize size = NSMakeSize((CGFloat)CGImageGetWidth(img) / bc_doc_scale(), (CGFloat)CGImageGetHeight(img) / bc_doc_scale());
        NSImageView *v = [NSImageView imageViewWithImage:[[NSImage alloc] initWithCGImage:img size:size]];
        CGImageRelease(img);
        v.frame = (NSRect){NSZeroPoint, size};
        NSPrintInfo *info = [NSPrintInfo.sharedPrintInfo copy];
        info.orientation = size.width > size.height ? NSPaperOrientationLandscape : NSPaperOrientationPortrait;
        info.horizontalPagination = info.verticalPagination = NSPrintingPaginationModeFit;
        NSPrintOperation *op = [NSPrintOperation printOperationWithView:v printInfo:info];
        op.printPanel.options |= NSPrintPanelShowsOrientation | NSPrintPanelShowsPaperSize;
        [NSApp activateIgnoringOtherApps:YES];
        [op runOperation];
    }
}

@interface ClotColor : NSObject
@end
static uint32_t g_picked;
@implementation ClotColor
- (void)changed:(NSColorPanel *)p {
    NSColor *c = [p.color colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    if (!c) return;
    g_picked = (uint32_t)lround(c.redComponent * 255) << 16 | (uint32_t)lround(c.greenComponent * 255) << 8 | (uint32_t)lround(c.blueComponent * 255);
    bc_push(BC_COLOR);
}
@end

void bc_pick_color(uint64_t rgb) {
    @autoreleasepool {
        static ClotColor *target;
        if (!target) target = [ClotColor new];
        NSColorPanel *p = NSColorPanel.sharedColorPanel;
        p.target = nil;
        p.showsAlpha = NO;
        p.color = [NSColor colorWithSRGBRed:(rgb >> 16 & 255) / 255.0 green:(rgb >> 8 & 255) / 255.0 blue:(rgb & 255) / 255.0 alpha:1];
        p.continuous = YES;
        p.target = target;
        p.action = @selector(changed:);
        [p orderFront:nil];
    }
}

uint64_t bc_picked_color(void) { return g_picked; }

#pragma mark - Tips

static NSPanel *g_tip;
static uint64_t g_tip_round;

void bc_tip(const uint8_t *text, size_t len) {
    @autoreleasepool {
        NSString *what = text_of(text, len);
        BOOL shown = g_tip != nil;
        [g_tip orderOut:nil];
        g_tip = nil;
        uint64_t round = ++g_tip_round;
        if (!what.length) return;
        // From one button to the next they follow at once.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((shown ? 0.08 : 0.55) * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (round != g_tip_round || NSEvent.pressedMouseButtons) return;
            NSRange cut = [what rangeOfString:@"\n"];
            NSMutableAttributedString *t = [[NSMutableAttributedString alloc] initWithString:what attributes:@{NSFontAttributeName : [NSFont systemFontOfSize:12], NSForegroundColorAttributeName : [NSColor colorWithWhite:1 alpha:0.78]}];
            [t setAttributes:@{NSFontAttributeName : [NSFont systemFontOfSize:12.5 weight:NSFontWeightSemibold], NSForegroundColorAttributeName : NSColor.whiteColor} range:NSMakeRange(0, cut.location == NSNotFound ? what.length : cut.location)];
            NSTextField *label = [NSTextField wrappingLabelWithString:@""];
            label.attributedStringValue = t;
            label.selectable = NO;
            NSSize s = [label.cell cellSizeForBounds:NSMakeRect(0, 0, 280, 400)];
            NSPoint m = NSEvent.mouseLocation;
            NSRect room = bc_mouse_screen().visibleFrame;
            CGFloat w = ceil(s.width) + 20, h = ceil(s.height) + 14, y = m.y - 22 - h;
            if (y < room.origin.y) y = m.y + 14;
            g_tip = bc_panel(NSMakeRect(MIN(MAX(rint(m.x - w / 2), room.origin.x + 4), NSMaxX(room) - w - 4), rint(y), w, h));
            g_tip.level = NSPopUpMenuWindowLevel;
            g_tip.ignoresMouseEvents = YES;
            NSView *v = g_tip.contentView;
            v.wantsLayer = YES;
            v.layer.backgroundColor = ground().CGColor;
            v.layer.cornerRadius = 7;
            v.layer.borderWidth = 1;
            v.layer.borderColor = [NSColor colorWithWhite:1 alpha:0.16].CGColor;
            label.frame = NSMakeRect(10, 7, w - 20, h - 14);
            [v addSubview:label];
            [g_tip orderFrontRegardless];
        });
    }
}
