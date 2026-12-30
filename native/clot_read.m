// Reading text and QR codes.
#import "clot_area.h"
#import "clot_mac.h"
#import "clot_out.h"
#import <Vision/Vision.h>

static NSString *g_language;

void bc_read_language(const uint8_t *code, size_t len) {
    @autoreleasepool { g_language = len ? [[NSString alloc] initWithBytes:code length:len encoding:NSUTF8StringEncoding] : nil; }
}

void bc_languages(void) {
    @autoreleasepool {
        VNRecognizeTextRequest *r = [VNRecognizeTextRequest new];
        bc_text_set(BC_TEXT_LANGUAGES, [[r supportedRecognitionLanguagesAndReturnError:nil] ?: @[] componentsJoinedByString:@"\n"]);
    }
}

// macOS prepares its reading model for each app when it is first used, which takes most of a minute.
void bc_read_warm(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        @autoreleasepool {
            CGColorSpaceRef rgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
            CGContextRef c = CGBitmapContextCreate(NULL, 200, 60, 8, 0, rgb, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
            CGColorSpaceRelease(rgb);
            if (!c) return;
            CGContextSetRGBFillColor(c, 1, 1, 1, 1);
            CGContextFillRect(c, CGRectMake(0, 0, 200, 60));
            NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithCGContext:c flipped:NO];
            [@"Blood" drawAtPoint:NSMakePoint(20, 12) withAttributes:@{NSFontAttributeName : [NSFont systemFontOfSize:30]}];
            NSGraphicsContext.currentContext = nil;
            CGImageRef img = CGBitmapContextCreateImage(c);
            CGContextRelease(c);
            VNRecognizeTextRequest *r = [VNRecognizeTextRequest new];
            r.automaticallyDetectsLanguage = YES;
            [[[VNImageRequestHandler alloc] initWithCGImage:img options:@{}] performRequests:@[ r ] error:nil];
            CGImageRelease(img);
        }
    });
}

// Joins what stands on one line, from left to right, and the lines from top to bottom.
static NSString *in_order(NSArray<VNRecognizedTextObservation *> *all) {
    NSMutableArray<NSMutableArray<VNRecognizedTextObservation *> *> *lines = [NSMutableArray array];
    for (VNRecognizedTextObservation *o in [all sortedArrayUsingComparator:^(VNRecognizedTextObservation *a, VNRecognizedTextObservation *b) {
             return [@(CGRectGetMidY(b.boundingBox)) compare:@(CGRectGetMidY(a.boundingBox))];
         }]) {
        CGRect last = lines.lastObject.firstObject.boundingBox;
        if (lines.count && fabs(CGRectGetMidY(o.boundingBox) - CGRectGetMidY(last)) < MIN(o.boundingBox.size.height, last.size.height) * 0.5) [lines.lastObject addObject:o];
        else [lines addObject:[NSMutableArray arrayWithObject:o]];
    }
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    for (NSMutableArray<VNRecognizedTextObservation *> *l in lines) {
        [l sortUsingComparator:^(VNRecognizedTextObservation *a, VNRecognizedTextObservation *b) { return [@(a.boundingBox.origin.x) compare:@(b.boundingBox.origin.x)]; }];
        NSMutableArray<NSString *> *words = [NSMutableArray array];
        for (VNRecognizedTextObservation *o in l) {
            NSString *t = [o topCandidates:1].firstObject.string;
            if (t.length) [words addObject:t];
        }
        if (words.count) [out addObject:[words componentsJoinedByString:@" "]];
    }
    return [out componentsJoinedByString:@"\n"];
}

void bc_read_image(CGImageRef img) {
    CGImageRetain(img);
    NSString *language = g_language;
    __block BOOL done = NO;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (!done) bc_toast(@"Reading… The first time can take a minute", nil);
    });
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            VNRecognizeTextRequest *text = [VNRecognizeTextRequest new];
            text.recognitionLevel = VNRequestTextRecognitionLevelAccurate;
            text.usesLanguageCorrection = YES;
            if (language) text.recognitionLanguages = @[ language ];
            else text.automaticallyDetectsLanguage = YES;
            VNDetectBarcodesRequest *codes = [VNDetectBarcodesRequest new];
            VNImageRequestHandler *h = [[VNImageRequestHandler alloc] initWithCGImage:img options:@{}];
            // One at a time, so that a failure of one leaves the other's result.
            [h performRequests:@[ codes ] error:nil];
            NSMutableArray<NSString *> *found = [NSMutableArray array];
            for (VNBarcodeObservation *o in codes.results)
                if (o.payloadStringValue.length && ![found containsObject:o.payloadStringValue]) [found addObject:o.payloadStringValue];
            // Around a code is what it stands for; reading its squares as letters gives only noise.
            if (!found.count) {
                [h performRequests:@[ text ] error:nil];
                NSString *all = in_order(text.results);
                if (all.length) [found addObject:all];
            }
            CGImageRelease(img);
            dispatch_async(dispatch_get_main_queue(), ^{
                done = YES;
                bc_text_set(BC_TEXT_READ, [found componentsJoinedByString:@"\n"]);
                bc_push(BC_READ);
            });
        }
    });
}

int32_t bc_read_file(const uint8_t *path, size_t len) {
    @autoreleasepool {
        NSString *p = len ? [[NSString alloc] initWithBytes:path length:len encoding:NSUTF8StringEncoding] : nil;
        CGImageSourceRef src = p ? CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:p], NULL) : NULL;
        CGImageRef img = src ? CGImageSourceCreateImageAtIndex(src, 0, NULL) : NULL;
        if (src) CFRelease(src);
        if (!img) return 0;
        bc_read_image(img);
        CGImageRelease(img);
        return 1;
    }
}

void bc_read_page(uint64_t x, uint64_t y, uint64_t w, uint64_t h) {
    CGImageRef img = bc_doc_final(w && h ? CGRectMake((CGFloat)x, (CGFloat)y, (CGFloat)w, (CGFloat)h) : CGRectNull);
    if (!img) return;
    bc_read_image(img);
    CGImageRelease(img);
}
