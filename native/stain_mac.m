#import "stain_mac.h"
#import "stain_area.h"
#import <AppKit/AppKit.h>
#include "stain_out.h"
#include <fcntl.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>

static NSString *const kTitle = @"BloodStain";
NSString *const kStainPanel = @"BloodStain panel";

static NSString *text_of(const uint8_t *p, size_t len) {
    if (!p || !len) return @"";
    return [[NSString alloc] initWithBytes:p length:len encoding:NSUTF8StringEncoding] ?: @"";
}

static NSData *g_text[BS_TEXTS];

void bs_text_set(uint64_t slot, NSString *text) { g_text[slot] = [text dataUsingEncoding:NSUTF8StringEncoding]; }

uint64_t bs_text_len(uint64_t slot) { return slot < BS_TEXTS ? g_text[slot].length : 0; }

uint64_t bs_text_copy(uint64_t slot, uint8_t *out, size_t cap) {
    NSData *d = slot < BS_TEXTS ? g_text[slot] : nil;
    if (!out || !d.length || d.length > cap) return 0;
    memcpy(out, d.bytes, d.length);
    return d.length;
}

#pragma mark - Startup

int32_t bs_init(const uint8_t *dir, size_t len) {
    @autoreleasepool {
        umask(077);
        NSString *path = text_of(dir, len);
        if (!path.length) {
            NSString *config = NSProcessInfo.processInfo.environment[@"XDG_CONFIG_HOME"];
            if (!config.isAbsolutePath) config = [NSHomeDirectory() stringByAppendingPathComponent:@".config"];
            path = [config stringByAppendingPathComponent:@"bloodstain"];
        }
        if (![NSFileManager.defaultManager createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:nil]) return -1;
        if (chmod(path.fileSystemRepresentation, 0700) != 0) return -1;
        bs_text_set(BS_TEXT_DIR, path);
        // Inside the app the fonts sit in Resources; a bare binary finds them in the source folder.
        NSString *res = NSBundle.mainBundle.resourcePath;
        if (![NSFileManager.defaultManager fileExistsAtPath:[res stringByAppendingPathComponent:@"fonts"]])
            res = [NSFileManager.defaultManager.currentDirectoryPath stringByAppendingPathComponent:@"assets"];
        bs_text_set(BS_TEXT_RES, res);
        // Held for the life of the process, so that two copies never answer the same shortcut.
        int fd = open(path.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
        if (fd < 0) return -1;
        if (flock(fd, LOCK_EX | LOCK_NB) == 0) return 0;
        close(fd);
        return 1;
    }
}

#pragma mark - Menu bar and queue

@interface StainTray : NSObject
@property(nonatomic, strong) NSStatusItem *item;
@property(nonatomic, strong) NSMenu *menu;
@property(nonatomic, strong) NSMenuItem *note;
@end

static StainTray *g_tray;
static int g_pipe[2] = {-1, -1};
static double g_pinch[3] = {1, 0, 0};
static uint64_t g_released;

void bs_push(uint8_t what) {
    if (g_pipe[1] >= 0) (void)write(g_pipe[1], &what, 1);
}

@implementation StainTray
// Pictures dropped on the app or opened with it.
- (void)handed:(NSAppleEventDescriptor *)event reply:(NSAppleEventDescriptor *)reply {
    (void)reply;
    NSAppleEventDescriptor *list = [event paramDescriptorForKeyword:keyDirectObject];
    for (NSInteger i = 1; i <= list.numberOfItems; i++) {
        NSURL *u = [list descriptorAtIndex:i].fileURLValue;
        if (!u || !bs_doc_read(u)) continue;
        bs_push(BS_OPENED);
        return;
    }
}
// A bloodstain:// address was opened.
- (void)called:(NSAppleEventDescriptor *)event reply:(NSAppleEventDescriptor *)reply {
    (void)reply;
    bs_text_set(BS_TEXT_ADDRESS, [event paramDescriptorForKeyword:keyDirectObject].stringValue ?: @"");
    bs_push(BS_ADDRESS);
}
// The app was opened while it already runs.
- (void)reopened:(NSAppleEventDescriptor *)event reply:(NSAppleEventDescriptor *)reply {
    (void)event;
    (void)reply;
    bs_push(self.item.visible ? BS_SHOW : BS_SETTINGS);
}
- (void)picked:(NSMenuItem *)it {
    bs_push((uint8_t)it.tag);
}
@end

static void item(NSString *title, NSInteger tag) {
    NSMenuItem *it = [[NSMenuItem alloc] initWithTitle:title action:@selector(picked:) keyEquivalent:@""];
    it.target = g_tray;
    it.tag = tag;
    [g_tray.menu addItem:it];
}

static NSWindow *window_titled(NSString *title) {
    for (NSWindow *w in NSApp.windows)
        if ([w.title isEqualToString:title]) return w;
    return nil;
}

// A place in a window, in points from its top left.
static NSPoint place_in(NSWindow *w, NSPoint at) { return NSMakePoint(at.x, w.contentView.bounds.size.height - at.y); }

static void watch_events(void) {
    [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskMagnify handler:^NSEvent *(NSEvent *e) {
        if (![e.window.title isEqualToString:kTitle]) return e;
        NSPoint at = place_in(e.window, e.locationInWindow);
        BOOL waiting = g_pinch[0] != 1;
        g_pinch[0] *= 1 + e.magnification;
        g_pinch[1] = at.x;
        g_pinch[2] = at.y;
        if (!waiting) bs_push(BS_PINCHED);
        return nil;
    }];
    [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown | NSEventMaskKeyDown | NSEventMaskScrollWheel handler:^NSEvent *(NSEvent *e) {
        bs_tip(NULL, 0);
        return e;
    }];
    // Blood hears about released keys only in a focused part of the window.
    [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyUp handler:^NSEvent *(NSEvent *e) {
        if (![e.window.title isEqualToString:kTitle]) return e;
        g_released = e.keyCode;
        bs_push(BS_KEY_UP);
        return e;
    }];
}

// The app's icon as a menu bar mark: a stain in the corners of a viewfinder. Solid, the stain is cut out of a plate.
static NSImage *tray_mark(BOOL solid) {
    NSImage *img = [NSImage imageWithSize:NSMakeSize(18, 18) flipped:YES drawingHandler:^BOOL(NSRect r) {
        (void)r;
        CGContextRef c = NSGraphicsContext.currentContext.CGContext;
        const CGFloat low = 1.4, high = 16.6, bend = 3.6, side = 5.6;
        if (solid) {
            CGPathRef plate = CGPathCreateWithRoundedRect(CGRectMake(0.8, 0.8, 16.4, 16.4), 4.2, 4.2, NULL);
            CGContextAddPath(c, plate);
            CGPathRelease(plate);
            CGContextFillPath(c);
            CGContextSetBlendMode(c, kCGBlendModeClear);
        } else {
            CGContextSetLineCap(c, kCGLineCapRound);
            CGContextSetLineWidth(c, 1.35);
            for (int k = 0; k < 4; k++) {
                CGFloat x = k & 1 ? high : low, y = k & 2 ? high : low, dx = k & 1 ? -1 : 1, dy = k & 2 ? -1 : 1;
                CGContextMoveToPoint(c, x, y + dy * (side - 0.9));
                CGContextAddArcToPoint(c, x, y, x + dx * side, y, bend);
                CGContextAddLineToPoint(c, x + dx * (side - 0.9), y);
            }
            CGContextStrokePath(c);
        }
        // A pool with what splashed out of it: angle, length and width. The longest runs down.
        static const CGFloat arms[][3] = {{-98, 1.9, 0.24}, {-40, 1.5, 0.26}, {12, 1.7, 0.24}, {90, 2.7, 0.27}, {170, 1.7, 0.25}, {224, 1.3, 0.24}};
        const CGFloat x = 9, y = 8.5;
        CGMutablePathRef stain = CGPathCreateMutable();
        for (int d = 0; d < 360; d += 3) {
            CGFloat reach = 3.1;
            for (int k = 0; k < 6; k++) {
                CGFloat off = remainder((d - arms[k][0]) * M_PI / 180, 2 * M_PI) / arms[k][2];
                reach += arms[k][1] * exp(-off * off);
            }
            CGPoint p = {x + cos(d * M_PI / 180) * reach, y + sin(d * M_PI / 180) * reach};
            if (d) CGPathAddLineToPoint(stain, NULL, p.x, p.y);
            else CGPathMoveToPoint(stain, NULL, p.x, p.y);
        }
        CGPathCloseSubpath(stain);
        CGContextAddPath(c, stain);
        CGContextFillPath(c);
        CGPathRelease(stain);
        for (int k = 0; k < 6; k++) {
            CGFloat a = arms[k][0] * M_PI / 180, far = 3.1 + arms[k][1], s = k == 3 ? 1.15 : 0.95;
            CGContextFillEllipseInRect(c, CGRectMake(x + cos(a) * far - s, y + sin(a) * far - s, s * 2, s * 2));
        }
        CGContextFillEllipseInRect(c, CGRectMake(12.4, 11.9, 1.5, 1.5));
        return YES;
    }];
    img.template = YES;
    img.accessibilityDescription = kTitle;
    return img;
}

int32_t bs_open(void) {
    @autoreleasepool {
        if (g_tray) return g_pipe[0];
        if (pipe(g_pipe) != 0) return -1;
        for (int i = 0; i < 2; i++) {
            fcntl(g_pipe[i], F_SETFL, O_NONBLOCK);
            fcntl(g_pipe[i], F_SETFD, FD_CLOEXEC);
        }
        g_tray = [StainTray new];
        g_tray.menu = [NSMenu new];
        g_tray.note = [[NSMenuItem alloc] initWithTitle:@"" action:nil keyEquivalent:@""];
        g_tray.note.hidden = YES;
        [g_tray.menu addItem:g_tray.note];
        item(@"Capture Area", BS_AREA);
        item(@"Capture Full Screen", BS_FULL);
        item(@"Capture a Window…", BS_WINDOW);
        item(@"Capture Active Window", BS_ACTIVE);
        item(@"Repeat Last Area", BS_REPEAT);
        item(@"Capture After a Delay", BS_DELAYED);
        [g_tray.menu addItem:NSMenuItem.separatorItem];
        item(@"Scrolling Capture", BS_SCROLL);
        item(@"Scrolling Capture Upward", BS_SCROLL_UP);
        item(@"Read Text or QR Code", BS_TEXT_AREA);
        item(@"Load From Clipboard", BS_CLIPBOARD);
        [g_tray.menu addItem:NSMenuItem.separatorItem];
        item(@"Show Editor", BS_SHOW);
        item(@"Previous Picture", BS_BACK);
        item(@"Next Picture", BS_FORTH);
        item(@"Settings…", BS_SETTINGS);
        [g_tray.menu addItem:NSMenuItem.separatorItem];
        item(@"Quit BloodStain", BS_QUIT);
        g_tray.item = [NSStatusBar.systemStatusBar statusItemWithLength:NSVariableStatusItemLength];
        g_tray.item.button.image = tray_mark(NO);
        g_tray.item.button.imagePosition = NSImageLeading;
        g_tray.item.button.toolTip = kTitle;
        g_tray.item.menu = g_tray.menu;
        watch_events();
        [NSAppleEventManager.sharedAppleEventManager setEventHandler:g_tray andSelector:@selector(reopened:reply:) forEventClass:kCoreEventClass andEventID:kAEReopenApplication];
        [NSAppleEventManager.sharedAppleEventManager setEventHandler:g_tray andSelector:@selector(handed:reply:) forEventClass:kCoreEventClass andEventID:kAEOpenDocuments];
        [NSAppleEventManager.sharedAppleEventManager setEventHandler:g_tray andSelector:@selector(called:reply:) forEventClass:kInternetEventClass andEventID:kAEGetURL];
        return g_pipe[0];
    }
}

void bs_tray_show(uint64_t on) { g_tray.item.visible = on != 0; }

void bs_tray_title(NSString *text) { g_tray.item.button.title = text; }

void bs_tray_key(uint64_t kind, const uint8_t *text, size_t len) {
    @autoreleasepool {
        NSMenuItem *it = [g_tray.menu itemWithTag:(NSInteger)kind];
        // Only shown: the shortcut itself is a system-wide one.
        if (it) it.badge = len ? [[NSMenuItemBadge alloc] initWithString:text_of(text, len)] : nil;
    }
}

// The solid mark for a moment, for something copied or saved.
void bs_tray_blink(void) {
    NSStatusBarButton *b = g_tray.item.button;
    b.image = tray_mark(YES);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.7 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ b.image = tray_mark(NO); });
}

int32_t bs_next(void) {
    uint8_t what = 0;
    return g_pipe[0] >= 0 && read(g_pipe[0], &what, 1) == 1 ? what : 0;
}

void bs_note(const uint8_t *text, size_t len) {
    @autoreleasepool {
        g_tray.note.title = text_of(text, len);
        g_tray.note.hidden = len == 0;
    }
}

void bs_pinch(double *out, size_t len) {
    if (len < 3) return;
    memcpy(out, g_pinch, sizeof g_pinch);
    g_pinch[0] = 1;
}

uint64_t bs_key_up(void) { return g_released; }

void bs_front(const uint8_t *title, size_t len) {
    @autoreleasepool {
        NSWindow *w = window_titled(text_of(title, len));
        if (!w.visible) return;
        [NSApp activateIgnoringOtherApps:YES];
        [w makeKeyAndOrderFront:nil];
        // macOS sometimes hands the keyboard straight back to the app before, and then ⌘C goes there.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.35 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (!w.visible || NSApp.active) return;
            [NSApp activateIgnoringOtherApps:YES];
            [w makeKeyAndOrderFront:nil];
        });
    }
}

NSScreen *bs_mouse_screen(void) {
    NSPoint mouse = NSEvent.mouseLocation;
    for (NSScreen *s in NSScreen.screens)
        if (NSMouseInRect(mouse, s.frame, NO)) return s;
    return NSScreen.mainScreen;
}

void bs_fit_window(double extra_w, double extra_h) {
    @autoreleasepool {
        NSWindow *w = window_titled(kTitle);
        CGImageRef doc = bs_doc();
        if (!w || !doc || (w.styleMask & NSWindowStyleMaskFullScreen)) return;
        NSRect room = bs_mouse_screen().visibleFrame;
        NSSize size = NSMakeSize((CGFloat)CGImageGetWidth(doc) / bs_doc_scale() + extra_w, (CGFloat)CGImageGetHeight(doc) / bs_doc_scale() + extra_h);
        size.width = MIN(MAX(size.width, 1000), round(room.size.width * 0.85));
        size.height = MIN(MAX(size.height, 420), round(room.size.height * 0.85));
        NSRect f = [w frameRectForContentRect:(NSRect){NSZeroPoint, size}];
        f.origin = NSMakePoint(round(NSMidX(room) - f.size.width / 2), round(NSMidY(room) - f.size.height / 2));
        [w setFrame:f display:YES];
    }
}

void bs_on_top(uint64_t on) { window_titled(kTitle).level = on ? NSFloatingWindowLevel : NSNormalWindowLevel; }

// Lies over the drag button. The bar is part of the title bar, where macOS takes a drag for the window unless a view
// says that it wants it.
@interface StainHandle : NSView
@property(nonatomic, strong) NSEvent *pressed;
@end
@implementation StainHandle
- (BOOL)mouseDownCanMoveWindow {
    return NO;
}
- (BOOL)acceptsFirstMouse:(NSEvent *)e {
    (void)e;
    return YES;
}
- (void)resetCursorRects {
    [self addCursorRect:self.bounds cursor:NSCursor.openHandCursor];
}
- (void)mouseEntered:(NSEvent *)e {
    (void)e;
    const char *tip = "Drag and drop\nHold it and drag the picture into another app, as a file.";
    bs_tip((const uint8_t *)tip, strlen(tip));
}
- (void)mouseExited:(NSEvent *)e {
    (void)e;
    bs_tip(NULL, 0);
}
- (void)mouseDown:(NSEvent *)e {
    self.pressed = e;
}
- (void)mouseDragged:(NSEvent *)e {
    (void)e;
    if (!self.pressed) return;
    bs_drag_out(self, self.pressed);
    self.pressed = nil;
}
@end

// Takes pictures dropped on the window. It lies over everything but is no target for clicks.
@interface StainDrop : NSView
@end
@implementation StainDrop
- (NSView *)hitTest:(NSPoint)p {
    (void)p;
    return nil;
}
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)d {
    // Our own picture on its way out isn't one coming in.
    return d.draggingSource ? NSDragOperationNone : NSDragOperationCopy;
}
- (BOOL)performDragOperation:(id<NSDraggingInfo>)d {
    NSPasteboard *b = d.draggingPasteboard;
    NSURL *u = [b readObjectsForClasses:@[ NSURL.class ] options:@{NSPasteboardURLReadingFileURLsOnlyKey : @YES}].firstObject;
    NSImage *img = u ? nil : [b readObjectsForClasses:@[ NSImage.class ] options:nil].firstObject;
    CGImageRef raw = [img CGImageForProposedRect:NULL context:nil hints:nil];
    if (raw) bs_doc_set(raw, 1);
    if (!raw && !(u && bs_doc_read(u))) return NO;
    bs_push(BS_OPENED);
    return YES;
}
@end

void bs_drag_zone(double x, double y, double w, double h) {
    @autoreleasepool {
        static StainHandle *handle;
        NSView *all = window_titled(kTitle).contentView;
        if (!all) return;
        if (!handle) handle = [StainHandle new];
        CGFloat top = all.bounds.size.height;
        handle.frame = all.isFlipped ? NSMakeRect(x, y, w, h) : NSMakeRect(x, top - y - h, w, h);
        handle.autoresizingMask = NSViewMaxXMargin | (all.isFlipped ? NSViewMaxYMargin : NSViewMinYMargin);
        if (handle.superview != all) {
            [all addSubview:handle];
            StainDrop *drop = [[StainDrop alloc] initWithFrame:all.bounds];
            drop.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
            [drop registerForDraggedTypes:@[ NSPasteboardTypeFileURL, NSPasteboardTypePNG, NSPasteboardTypeTIFF ]];
            [all addSubview:drop];
            [handle addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways | NSTrackingInVisibleRect owner:handle userInfo:nil]];
        }
    }
}

void bs_float(void) {
    @autoreleasepool {
        for (NSWindow *w in NSApp.windows) {
            // AeroSpace and its kind float windows that can't become fullscreen spaces.
            NSWindowCollectionBehavior b = w.collectionBehavior & ~(NSWindowCollectionBehavior)(NSWindowCollectionBehaviorFullScreenPrimary | NSWindowCollectionBehaviorFullScreenAllowsTiling);
            if ([w isKindOfClass:NSPanel.class] || !(w.styleMask & NSWindowStyleMaskTitled)) continue;
            w.collectionBehavior = b | NSWindowCollectionBehaviorFullScreenNone | NSWindowCollectionBehaviorFullScreenDisallowsTiling | NSWindowCollectionBehaviorMoveToActiveSpace;
        }
    }
}

#pragma mark - Permission

// macOS tells a running process its first answer until it ends, so a fresh one is asked instead.
// It counts as part of the app that started it.
static const char *const kAskOnly = "BLOODSTAIN_ACCESS_CHECK";

__attribute__((constructor)) static void answer_and_leave(void) {
    if (getenv(kAskOnly)) _exit(CGPreflightScreenCaptureAccess() ? 0 : 1);
}

static BOOL allowed_by_now(void) {
    NSTask *t = [NSTask new];
    t.executableURL = NSBundle.mainBundle.executableURL;
    NSMutableDictionary *env = [NSProcessInfo.processInfo.environment mutableCopy];
    env[@(kAskOnly)] = @"1";
    t.environment = env;
    if (![t launchAndReturnError:nil]) return NO;
    [t waitUntilExit];
    return t.terminationStatus == 0;
}

// Quits, and opens the app again once this process is gone.
static void restart(void) {
    NSTask *t = [NSTask new];
    t.executableURL = [NSURL fileURLWithPath:@"/bin/sh"];
    t.arguments = @[ @"-c", @"while kill -0 \"$1\" 2>/dev/null; do sleep 0.1; done; exec open \"$2\"", @"sh",
                     [NSString stringWithFormat:@"%d", getpid()], NSBundle.mainBundle.bundlePath ];
    if ([t launchAndReturnError:nil]) bs_push(BS_RESTART);
}

int32_t bs_screen_access(void) { return CGPreflightScreenCaptureAccess() ? 1 : 0; }

void bs_screen_ask(void) {
    @autoreleasepool {
        static NSTimer *watch;
        if (bs_screen_access()) return;
        if (allowed_by_now()) {
            restart();
            return;
        }
        CGRequestScreenCaptureAccess();
        [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"]];
        // Picks the app up as soon as it is switched on.
        __block int left = 150;
        [watch invalidate];
        watch = [NSTimer scheduledTimerWithTimeInterval:2 repeats:YES block:^(NSTimer *timer) {
            BOOL yes = allowed_by_now();
            if (!yes && --left > 0) return;
            [timer invalidate];
            if (yes) restart();
        }];
    }
}

#pragma mark - Login

// A launch agent works for an app without a paid signature, which SMAppService doesn't promise.
static NSString *agent_path(void) { return [NSHomeDirectory() stringByAppendingPathComponent:@"Library/LaunchAgents/app.bloodstain.plist"]; }

int32_t bs_login_get(void) {
    @autoreleasepool {
        NSDictionary *agent = [NSDictionary dictionaryWithContentsOfFile:agent_path()];
        return [agent[@"ProgramArguments"] isEqual:@[ NSBundle.mainBundle.executablePath ?: @"" ]] ? 1 : 0;
    }
}

int32_t bs_login_set(uint64_t on) {
    @autoreleasepool {
        NSFileManager *fm = NSFileManager.defaultManager;
        NSString *path = agent_path();
        if (!on) return ![fm fileExistsAtPath:path] || [fm removeItemAtPath:path error:nil] ? 1 : 0;
        if (![NSBundle.mainBundle.bundlePath hasSuffix:@".app"]) return 0;
        NSDictionary *agent = @{
            @"Label" : @"app.bloodstain",
            @"ProgramArguments" : @[ NSBundle.mainBundle.executablePath ],
            @"AssociatedBundleIdentifiers" : @"app.bloodstain",
            @"LimitLoadToSessionType" : @"Aqua",
            @"ProcessType" : @"Interactive",
            @"RunAtLoad" : @YES,
        };
        [fm createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
        NSData *data = [NSPropertyListSerialization dataWithPropertyList:agent format:NSPropertyListXMLFormat_v1_0 options:0 error:nil];
        return [data writeToFile:path atomically:YES] ? 1 : 0;
    }
}
