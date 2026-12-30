// The macOS side of BloodStain. Calls are made from the main thread.
// Sizes and positions are in pixels unless a comment says otherwise.
#ifndef STAIN_MAC_H
#define STAIN_MAC_H
#include <stddef.h>
#include <stdint.h>

// Queued by the menu bar icon, the overlay, the panels and the trackpad, and read by bs_next (0 when empty).
enum {
    BS_AREA = 1, // asked for a capture; in the order of bs_shoot
    BS_FULL = 2,
    BS_WINDOW = 3,
    BS_ACTIVE = 4,
    BS_REPEAT = 5,
    BS_DELAYED = 6,
    BS_SCROLL = 7,
    BS_TEXT_AREA = 8, // reads the text of an area
    BS_CLIPBOARD = 9, // opens the picture on the clipboard; not for bs_shoot
    BS_SHOW = 10,     // asked for the editor
    BS_SETTINGS = 11,
    BS_QUIT = 12,
    BS_CAPTURED = 13, // the capture is now the document
    BS_CANCELED = 14,
    BS_FAILED = 15,   // the screen couldn't be read
    BS_NO_AREA = 16,  // nothing to repeat yet
    BS_PINCHED = 17,  // see bs_pinch
    BS_COPY = 18,     // asked for by the thumbnail
    BS_SAVE = 19,
    BS_SAVE_AS = 20,
    BS_FOLDER = 21,   // a folder was chosen; see BS_TEXT_FOLDER
    BS_RESTART = 22,  // the app opens again once it has quit
    BS_OPENED = 23,   // a picture was opened from outside
    BS_KEY_UP = 24,   // see bs_key_up
    BS_SCROLL_UP = 25, // like BS_SCROLL, the other way
    BS_READ = 26,     // see BS_TEXT_READ
    BS_UNBREAK = 27,  // the text without its line breaks, please
    BS_COLOR = 28,    // see bs_picked_color
    BS_ADDRESS = 29,  // see BS_TEXT_ADDRESS
    BS_BACK = 30,     // the picture before this one, and the one after
    BS_FORTH = 31,
};

// Texts read with bs_text_len and bs_text_copy.
enum { BS_TEXT_DIR = 0, BS_TEXT_RES = 1, BS_TEXT_FOLDER = 2, BS_TEXT_SAVED = 3, BS_TEXT_READ = 4, BS_TEXT_LANGUAGES = 5, BS_TEXT_SAMPLE = 6, BS_TEXT_ADDRESS = 7, BS_TEXTS = 8 };
uint64_t bs_text_len(uint64_t slot);
uint64_t bs_text_copy(uint64_t slot, uint8_t *out, size_t cap);

// 0 ready, 1 another copy is running, -1 the data folder can't be used. An empty `dir` means the usual one.
int32_t bs_init(const uint8_t *dir, size_t len);

// Adds the menu bar icon. Returns a file descriptor that becomes readable when something is queued, or -1.
int32_t bs_open(void);
int32_t bs_next(void);
// A line on top of the menu; hidden when empty.
void bs_note(const uint8_t *text, size_t len);
void bs_tray_show(uint64_t on);
// The shortcut shown beside a capture in the menu, or none.
void bs_tray_key(uint64_t kind, const uint8_t *text, size_t len);

// 1 when macOS lets the app record the screen. Never prompts.
int32_t bs_screen_access(void);
// Asks for it, opens the page in System Settings, and restarts the app once it is allowed.
void bs_screen_ask(void);

// pointer: 0 only in full screens, 1 always, 2 never. window: 0 shadow, 1 trimmed, 2 plain color, 3 wallpaper.
// system: use the selector of macOS for areas. lens: start with the lens on. delay: seconds.
void bs_shoot_options(uint64_t pointer, uint64_t window, uint64_t system, uint64_t lens, uint64_t delay);
// limit: the height in pixels at which a scrolling capture ends. speed: 0 to 2.
void bs_scroll_options(uint64_t limit, uint64_t speed);
// Starts a capture, BS_AREA to BS_TEXT_AREA or BS_SCROLL_UP. A scrolling one ends when it is asked for again. Ends with BS_CAPTURED, BS_CANCELED, BS_FAILED or BS_NO_AREA.
// Returns 0 when one is already going on; asking for the delayed one again cancels it.
int32_t bs_shoot(uint64_t kind);
// 1 when the last capture is a window with a background of its own.
int32_t bs_shot_dressed(void);
// Milliseconds from the last area or window capture until the frozen screens were up; 0 before that.
double bs_area_delay(void);
// Drags as a user would, in points from the top left of the main screen. For checks.
void bs_area_drive(double x, double y, double w, double h);
// Presses a key in the overlay, and leaves it down. For checks.
void bs_area_key(uint64_t code);

// format: 0 PNG or JPEG, whichever suits, 1 PNG, 2 JPEG. half: scale down to one pixel per point.
// notes: 0 own, 1 system, 2 none.
void bs_out_options(uint64_t format, uint64_t half, uint64_t notes);
// Copies the document, or a part of it when `w` isn't 0.
int32_t bs_copy(uint64_t x, uint64_t y, uint64_t w, uint64_t h);
// Saves into `dir`, or the usual folder when empty, and leaves the path in BS_TEXT_SAVED.
int32_t bs_save(const uint8_t *dir, size_t len);
// Asks where to. 1 saved, 0 canceled, -1 failed.
int32_t bs_save_as(void);
void bs_choose_folder(void);
// Tells the user what happened, in the way chosen above.
void bs_say(const uint8_t *text, size_t len);
// The same with a button that removes line breaks.
void bs_say_unbreak(const uint8_t *text, size_t len);
// How files are called. Leaves an example in BS_TEXT_SAMPLE.
void bs_name_files(const uint8_t *template, size_t len);
void bs_print(void);
// Shows the colors of macOS. Each change ends in BS_COLOR.
void bs_pick_color(uint64_t rgb);
uint64_t bs_picked_color(void);
// Shows what something is beside the pointer, after a moment. The first line is its name. Empty hides it.
void bs_tip(const uint8_t *text, size_t len);

// Reads the text or codes of the document, or of a part of it. Ends with BS_READ.
void bs_read_page(uint64_t x, uint64_t y, uint64_t w, uint64_t h);
// Gets reading ready in the background.
void bs_read_warm(void);
// The language to read, or none to find out.
void bs_read_language(const uint8_t *code, size_t len);
// Leaves the codes of all languages in BS_TEXT_LANGUAGES.
void bs_languages(void);

// Whether the app opens at login. `set` returns 0 when that could not be changed.
int32_t bs_login_get(void);
int32_t bs_login_set(uint64_t on);

// Shows the document as a small picture in the corner; `stay` keeps it until it is closed.
void bs_thumb(uint64_t stay);

// Opens the picture at `path` as the document. Returns 0 when it can't be read.
int32_t bs_doc_open(const uint8_t *path, size_t len);
// Documents have numbers, and the last ones can be brought back until they are forgotten.
uint64_t bs_doc_number(void);
int32_t bs_doc_recall(uint64_t number);
void bs_doc_forget(uint64_t number);
// Lets the user choose one, or takes it from the clipboard. 0 when there is none.
int32_t bs_doc_choose(void);
int32_t bs_doc_paste(void);
// Pixels per point of the screen the document came from.
double bs_doc_scale(void);

// The document is a part of a raster. Rasters are never changed: turning and resizing make new ones, so that undo
// only has to go back to an old number. A new document starts again at 1.
uint64_t bs_raster_size(void); // width << 32 | height
// Shows this part of this raster. Returns 0 when there is no such raster.
int32_t bs_page(uint64_t raster, uint64_t x, uint64_t y, uint64_t w, uint64_t h);
// Make a raster and return its number, or 0. The second one scales the page to a new size.
uint64_t bs_turned(uint64_t clockwise);
uint64_t bs_resized(uint64_t w, uint64_t h);

// Makes a raster of the page with everything drawn on it.
uint64_t bs_baked(void);
// The page's own plane is larger than the page when drawings reach over its edges; this part of it goes into the file.
void bs_extent(double x, double y, double w, double h);
// Lays the picture on a gradient (1 to 7) or the wallpaper (8). Lengths are in points.
void bs_backdrop(uint64_t kind, double pad, double radius, uint64_t shadow);
// While this is on, what is captured or opened is added as a picture instead of becoming the document.
void bs_add_next(uint64_t on);
uint64_t bs_pictures(void);
uint64_t bs_picture_size(void); // of the last one, width << 32 | height

// What is drawn on the page: numbers, each mark led by its kind and x0 y0 x1 y1, in pixels of the page. SELECT, HINT
// and KNOB end there. The rest go on with color (0xRRGGBB), width in points, look, two values, the place of the caret in
// a text or -1, how many numbers follow for a path, those, how many bytes follow for a text, and those.
enum {
    BS_MARK_SPAN = 1,
    BS_MARK_GUIDE = 2,
    BS_MARK_BOX = 3,
    BS_MARK_SELECT = 4,
    BS_MARK_HINT = 5,
    BS_MARK_ARROW = 6,
    BS_MARK_LINE = 7,
    BS_MARK_RECT = 8,
    BS_MARK_OVAL = 9,
    BS_MARK_FREE = 10,
    BS_MARK_MARKER = 11,
    BS_MARK_SPOT = 12,
    BS_MARK_COUNTER = 13,
    BS_MARK_TEXT = 14,
    BS_MARK_LENS = 15,
    BS_MARK_HIDE = 16,
    BS_MARK_PICTURE = 17,
    BS_MARK_KNOB = 18, // a handle to pull; only in the view
};
void bs_marks(const double *marks, size_t len);
// The same without what is being changed, which `bs_view_paint` gets to draw over it. For the view alone.
void bs_marks_shown(const double *marks, size_t len);
// Fills the width and height of a text, in the unit of `size`.
void bs_text_size(const uint8_t *text, size_t len, double size, uint64_t label, double *out, size_t n);

// Reading the page. Colors are 0xRRGGBB, or -1 outside.
int64_t bs_pixel(double x, double y);
int64_t bs_average(double x, double y, double w, double h);
int64_t bs_darkest(double x, double y, double reach);
// These fill a rectangle: x y w h. The area of one color around a point, and an area moved to the edges of what is in
// it; `edges` has a bit for each edge that may move: 1 left, 2 top, 4 right, 8 bottom. 0 when nothing was found.
int32_t bs_flood(double x, double y, double *out, size_t len);
int32_t bs_snap(double x, double y, double w, double h, uint64_t edges, double *out, size_t len);
// How far one color reaches from a point, along or down. Fills from and to.
int32_t bs_reach(double x, double y, uint64_t down, double tolerance, double *out, size_t len);
// The two colors of text in an area: background << 32 | letters, or -1.
int64_t bs_two_colors(double x, double y, double w, double h);
void bs_copy_text(const uint8_t *text, size_t len);

// The key released last, after BS_KEY_UP.
uint64_t bs_key_up(void);
void bs_on_top(uint64_t on);

// Fills the zoom factor since the last call, and where the fingers are, in points from the top left of the window.
void bs_pinch(double *out, size_t len);

// Brings the window with this title in front of the other apps.
void bs_front(const uint8_t *title, size_t len);
// Makes the editor as large as the page and what is around it need, within the screen the pointer is on.
void bs_fit_window(double extra_w, double extra_h);
// Dragging from here, in points from the top left of the editor, takes the picture out as a file.
void bs_drag_zone(double x, double y, double w, double h);
// The ground behind pictures: plain, or full of blood.
void bs_look(uint64_t full);
// Keeps tiling window managers from tiling the app's windows. To be called when a window was made.
void bs_float(void);

// Paints the visible part of the document at `zoom`, with (x, y) at the top left of the view, and `over` on it, which
// is written like `bs_marks`. Returns the IOSurface that holds it, valid until the second paint after this one, or 0.
uint64_t bs_view_paint(uint64_t w, uint64_t h, double zoom, double x, double y, const double *over, size_t len);
#endif
