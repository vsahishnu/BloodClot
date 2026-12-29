#ifndef STAIN_OUT_H
#define STAIN_OUT_H
#import <AppKit/AppKit.h>
// Starts dragging the document out of `view` as a file.
void bs_drag_out(NSView *view, NSEvent *e);
void bs_tray_blink(void);
// A panel over everything, left out of captures.
NSPanel *bs_panel(NSRect frame);
void bs_dress_panel(NSPanel *p);
// A message in the way of the app's own ones. A press on `button` ends in BS_UNBREAK.
void bs_toast(NSString *text, NSString *button);
#endif
