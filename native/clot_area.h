// What the parts of the bridge share.
#ifndef CLOT_AREA_H
#define CLOT_AREA_H
#import <AppKit/AppKit.h>
#include <stdint.h>

// Panels with this title never show up in a capture.
extern NSString *const kClotPanel;

void bc_push(uint8_t what);
// `scale` is pixels per point.
void bc_doc_set(CGImageRef img, CGFloat scale);
CGImageRef bc_doc(void);
// Opens a picture file as the document.
BOOL bc_doc_read(NSURL *file);
// The document with its marks, or the part of it that was asked for. The caller releases it.
CGImageRef bc_doc_final(CGRect part) CF_RETURNS_RETAINED;
// Where the settings are; an empty `dir` means the usual place.
NSString *bc_data_folder(NSString *dir);
void bc_text_set(uint64_t slot, NSString *text);
// Shown beside the menu bar icon.
void bc_tray_title(NSString *text);
NSScreen *bc_mouse_screen(void);
// The app that was in front when the last capture began.
NSString *bc_shot_app(void);
// Reads a picture in the background, and ends with BC_READ.
void bc_read_image(CGImageRef img);
// Starts the scrolling capture of an area, in points from the top left of its screen.
void bc_scroll_begin(CGDirectDisplayID display, NSScreen *screen, CGRect area, BOOL up);
// Ends one that is going on and keeps what it has. 0 when there is none.
int32_t bc_scroll_done(void);
#endif
