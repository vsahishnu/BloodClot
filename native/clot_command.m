// The `bloodclot` command: a socket in the data folder, which only this user can open. The same program is both ends.
// A request is the folder the command was run in and its words, with 0x1f between them. An answer is one digit, 0 when
// it worked, and a text.
#import "clot_area.h"
#import "clot_mac.h"
#include <fcntl.h>
#include <libgen.h>
#include <mach-o/dyld.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

enum { MOST = 1 << 20 };

static NSString *text_of(const uint8_t *p, size_t len) {
    if (!p || !len) return @"";
    return [[NSString alloc] initWithBytes:p length:len encoding:NSUTF8StringEncoding] ?: @"";
}

static NSString *program(void) {
    char raw[PATH_MAX], real[PATH_MAX];
    uint32_t n = sizeof raw;
    if (_NSGetExecutablePath(raw, &n) != 0 || !realpath(raw, real)) return NSProcessInfo.processInfo.arguments.firstObject;
    return @(real);
}

// The app the program is in, also when it was started through a link; nil for a bare binary.
static NSString *bundle(void) {
    NSString *app = program().stringByDeletingLastPathComponent.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent;
    return [app hasSuffix:@".app"] ? app : nil;
}

void bc_locate(void) {
    @autoreleasepool {
        NSString *app = bundle();
        NSDictionary *about = app ? [NSDictionary dictionaryWithContentsOfFile:[app stringByAppendingPathComponent:@"Contents/Info.plist"]] : nil;
        bc_text_set(BC_TEXT_VERSION, about[@"CFBundleShortVersionString"] ?: @"dev");
        bc_text_set(BC_TEXT_SKILL, app ? [app stringByAppendingPathComponent:@"Contents/Resources/skill/SKILL.md"] : [NSFileManager.defaultManager.currentDirectoryPath stringByAppendingPathComponent:@"skills/bloodclot/SKILL.md"]);
    }
}

static BOOL address(NSString *dir, struct sockaddr_un *a) {
    NSString *path = [dir stringByAppendingPathComponent:@"control.sock"];
    const char *p = path.fileSystemRepresentation;
    *a = (struct sockaddr_un){.sun_family = AF_UNIX};
    if (strlen(p) >= sizeof a->sun_path) return NO;
    strcpy(a->sun_path, p);
    return YES;
}

static int stream(void) {
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return -1;
    int on = 1;
    fcntl(fd, F_SETFD, FD_CLOEXEC);
    // Someone who gave up waiting must not end the app.
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof on);
    return fd;
}

static BOOL send_all(int fd, NSData *d) {
    const uint8_t *p = d.bytes;
    size_t left = d.length;
    while (left) {
        ssize_t n = write(fd, p, left);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return NO;
        p += n;
        left -= (size_t)n;
    }
    return YES;
}

static NSData *read_all(int fd) {
    NSMutableData *d = [NSMutableData data];
    uint8_t part[4096];
    for (;;) {
        ssize_t n = read(fd, part, sizeof part);
        if (n < 0 && errno == EINTR) continue;
        if (n < 0 || d.length > MOST) return nil;
        if (n == 0) return d;
        [d appendBytes:part length:(NSUInteger)n];
    }
}

#pragma mark - In the app

// Requests in the order they came: @[ socket, text ]. The first one is being worked on.
static NSMutableArray<NSArray *> *g_waiting;

static void begin_next(void) {
    if (!g_waiting.count) return;
    bc_text_set(BC_TEXT_COMMAND, g_waiting.firstObject[1]);
    bc_push(BC_COMMAND);
}

int32_t bc_serve(void) {
    @autoreleasepool {
        size_t n = bc_text_len(BC_TEXT_DIR);
        NSMutableData *dir = [NSMutableData dataWithLength:n];
        bc_text_copy(BC_TEXT_DIR, dir.mutableBytes, n);
        struct sockaddr_un a;
        if (!address(text_of(dir.bytes, n), &a)) return 0;
        int fd = stream();
        if (fd < 0) return 0;
        // The lock on the folder is ours, so a socket that is there was left behind.
        unlink(a.sun_path);
        if (bind(fd, (struct sockaddr *)&a, sizeof a) != 0 || chmod(a.sun_path, 0600) != 0 || listen(fd, 16) != 0) {
            close(fd);
            return 0;
        }
        g_waiting = [NSMutableArray array];
        static dispatch_source_t source;
        source = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)fd, 0, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0));
        dispatch_source_set_event_handler(source, ^{
            int one = accept(fd, NULL, NULL);
            if (one < 0) return;
            int on = 1;
            struct timeval wait = {5, 0};
            fcntl(one, F_SETFD, FD_CLOEXEC);
            setsockopt(one, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof on);
            setsockopt(one, SOL_SOCKET, SO_RCVTIMEO, &wait, sizeof wait);
            setsockopt(one, SOL_SOCKET, SO_SNDTIMEO, &wait, sizeof wait);
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                NSData *d = read_all(one);
                NSString *text = d ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : nil;
                if (!text.length) {
                    close(one);
                    return;
                }
                dispatch_async(dispatch_get_main_queue(), ^{
                    [g_waiting addObject:@[ @(one), text ]];
                    if (g_waiting.count == 1) begin_next();
                });
            });
        });
        dispatch_resume(source);
        return 1;
    }
}

void bc_answer(uint64_t status, const uint8_t *text, size_t len) {
    @autoreleasepool {
        if (!g_waiting.count) return;
        int fd = [g_waiting.firstObject[0] intValue];
        [g_waiting removeObjectAtIndex:0];
        NSMutableData *d = [NSMutableData dataWithBytes:status ? "1" : "0" length:1];
        if (len) [d appendBytes:text length:len];
        send_all(fd, d);
        close(fd);
        begin_next();
    }
}

#pragma mark - In the terminal

static int reach(NSString *dir) {
    struct sockaddr_un a;
    if (!address(dir, &a)) return -1;
    int fd = stream();
    if (fd < 0) return -1;
    if (connect(fd, (struct sockaddr *)&a, sizeof a) == 0) return fd;
    close(fd);
    return -1;
}

int32_t bc_call(const uint8_t *home, size_t home_len, const uint8_t *words, size_t len, uint64_t start) {
    @autoreleasepool {
        NSString *dir = bc_data_folder(text_of(home, home_len)), *app = bundle();
        int fd = reach(dir);
        if (fd < 0 && start && app) {
            NSWorkspaceOpenConfiguration *c = [NSWorkspaceOpenConfiguration configuration];
            c.activates = NO;
            c.addsToRecentItems = NO;
            [NSWorkspace.sharedWorkspace openApplicationAtURL:[NSURL fileURLWithPath:app] configuration:c completionHandler:nil];
            for (int i = 0; i < 100 && fd < 0; i++) {
                usleep(100000);
                fd = reach(dir);
            }
        }
        if (fd < 0) return -1;
        NSMutableData *d = [[NSFileManager.defaultManager.currentDirectoryPath stringByAppendingString:@"\x1f"] dataUsingEncoding:NSUTF8StringEncoding].mutableCopy;
        [d appendBytes:words length:len];
        NSData *back = send_all(fd, d) && shutdown(fd, SHUT_WR) == 0 ? read_all(fd) : nil;
        close(fd);
        if (!back.length) return -2;
        bc_text_set(BC_TEXT_REPLY, [[NSString alloc] initWithData:[back subdataWithRange:NSMakeRange(1, back.length - 1)] encoding:NSUTF8StringEncoding]);
        return *(const uint8_t *)back.bytes == '0' ? 0 : 1;
    }
}

#pragma mark - The link

int32_t bc_command_link(uint64_t on) {
    @autoreleasepool {
        NSFileManager *fm = NSFileManager.defaultManager;
        NSString *path = [NSHomeDirectory() stringByAppendingPathComponent:@".local/bin/bloodclot"], *to = [fm destinationOfSymbolicLinkAtPath:path error:nil];
        // Something else of that name isn't ours to replace.
        if (to ? ![to.lastPathComponent isEqualToString:@"BloodClot"] : [fm fileExistsAtPath:path]) return 0;
        if (to && ![fm removeItemAtPath:path error:nil]) return 0;
        if (!on) return 1;
        if (!bundle()) return 0;
        [fm createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
        return [fm createSymbolicLinkAtPath:path withDestinationPath:program() error:nil] ? 1 : 0;
    }
}
