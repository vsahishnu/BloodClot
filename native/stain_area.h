// What the parts of the bridge share.
#ifndef STAIN_AREA_H
#define STAIN_AREA_H
#import <AppKit/AppKit.h>
#include <stdint.h>

// Panels with this title never show up in a capture.
extern NSString *const kStainPanel;

void bs_push(uint8_t what);
// `scale` is pixels per point.
void bs_doc_set(CGImageRef img, CGFloat scale);
CGImageRef bs_doc(void);
// Opens a picture file as the document.
BOOL bs_doc_read(NSURL *file);
// The document with its marks, or the part of it that was asked for. The caller releases it.
CGImageRef bs_doc_final(CGRect part) CF_RETURNS_RETAINED;
void bs_text_set(uint64_t slot, NSString *text);
// Shown beside the menu bar icon.
void bs_tray_title(NSString *text);
NSScreen *bs_mouse_screen(void);
// The app that was in front when the last capture began.
NSString *bs_shot_app(void);
// Reads a picture in the background, and ends with BS_READ.
void bs_read_image(CGImageRef img);
// Starts the scrolling capture of an area, in points from the top left of its screen.
void bs_scroll_begin(CGDirectDisplayID display, NSScreen *screen, CGRect area, BOOL up);
// Ends one that is going on and keeps what it has. 0 when there is none.
int32_t bs_scroll_done(void);
#endif
