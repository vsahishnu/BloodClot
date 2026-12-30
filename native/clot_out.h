#ifndef CLOT_OUT_H
#define CLOT_OUT_H
#import <AppKit/AppKit.h>
// Starts dragging the document out of `view` as a file.
void bc_drag_out(NSView *view, NSEvent *e);
void bc_tray_blink(void);
// A panel over everything, left out of captures.
NSPanel *bc_panel(NSRect frame);
void bc_dress_panel(NSPanel *p);
// A message in the way of the app's own ones. A press on `button` ends in BC_UNBREAK.
void bc_toast(NSString *text, NSString *button);
#endif
