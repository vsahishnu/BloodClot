// The macOS side of BloodClot. Calls are made from the main thread.
// Sizes and positions are in pixels unless a comment says otherwise.
#ifndef CLOT_MAC_H
#define CLOT_MAC_H
#include <stddef.h>
#include <stdint.h>

// Queued by the menu bar icon, the overlay, the panels and the trackpad, and read by bc_next (0 when empty).
enum {
    BC_AREA = 1, // asked for a capture; in the order of bc_shoot
    BC_FULL = 2,
    BC_WINDOW = 3,
    BC_ACTIVE = 4,
    BC_REPEAT = 5,
    BC_DELAYED = 6,
    BC_SCROLL = 7,
    BC_TEXT_AREA = 8, // reads the text of an area
    BC_CLIPBOARD = 9, // opens the picture on the clipboard; not for bc_shoot
    BC_SHOW = 10,     // asked for the editor
    BC_SETTINGS = 11,
    BC_QUIT = 12,
    BC_CAPTURED = 13, // the capture is now the document
    BC_CANCELED = 14,
    BC_FAILED = 15,   // the screen couldn't be read
    BC_NO_AREA = 16,  // nothing to repeat yet
    BC_PINCHED = 17,  // see bc_pinch
    BC_COPY = 18,     // asked for by the thumbnail
    BC_SAVE = 19,
    BC_SAVE_AS = 20,
    BC_FOLDER = 21,   // a folder was chosen; see BC_TEXT_FOLDER
    BC_RESTART = 22,  // the app opens again once it has quit
    BC_OPENED = 23,   // a picture was opened from outside
    BC_KEY_UP = 24,   // see bc_key_up
    BC_SCROLL_UP = 25, // like BC_SCROLL, the other way
    BC_READ = 26,     // see BC_TEXT_READ
    BC_UNBREAK = 27,  // the text without its line breaks, please
    BC_COLOR = 28,    // see bc_picked_color
    BC_ADDRESS = 29,  // see BC_TEXT_ADDRESS
    BC_BACK = 30,     // the picture before this one, and the one after
    BC_FORTH = 31,
    BC_READING = 32,  // an area was chosen, and BC_READ follows
    BC_COMMAND = 33,  // see BC_TEXT_COMMAND; to be answered with bc_answer
};

// Texts read with bc_text_len and bc_text_copy.
enum { BC_TEXT_DIR = 0, BC_TEXT_RES = 1, BC_TEXT_FOLDER = 2, BC_TEXT_SAVED = 3, BC_TEXT_READ = 4, BC_TEXT_LANGUAGES = 5, BC_TEXT_SAMPLE = 6, BC_TEXT_ADDRESS = 7, BC_TEXT_COMMAND = 8, BC_TEXT_REPLY = 9, BC_TEXT_VERSION = 10, BC_TEXT_SKILL = 11, BC_TEXT_WINDOWS = 12, BC_TEXTS = 13 };
uint64_t bc_text_len(uint64_t slot);
uint64_t bc_text_copy(uint64_t slot, uint8_t *out, size_t cap);

// 0 ready, 1 another copy is running, -1 the data folder can't be used. An empty `dir` means the usual one.
int32_t bc_init(const uint8_t *dir, size_t len);

// Fills BC_TEXT_VERSION and BC_TEXT_SKILL, where the skill file is. Works without bc_init.
void bc_locate(void);
// Listens for the `bloodclot` command. To be called after bc_open.
int32_t bc_serve(void);
// Answers the command being worked on; `status` is 0 when it went well.
void bc_answer(uint64_t status, const uint8_t *text, size_t len);
// The other side: sends words, with 0x1f between them, to the running app, after starting it if `start`. Returns 0 or
// 1, as the app answered in BC_TEXT_REPLY, -1 when it isn't running, and -2 when it ended before it answered.
int32_t bc_call(const uint8_t *home, size_t home_len, const uint8_t *words, size_t len, uint64_t start);
// Makes or removes ~/.local/bin/bloodclot. 0 when that didn't work.
int32_t bc_command_link(uint64_t on);

// Adds the menu bar icon. Returns a file descriptor that becomes readable when something is queued, or -1.
int32_t bc_open(void);
int32_t bc_next(void);
// A line on top of the menu; hidden when empty.
void bc_note(const uint8_t *text, size_t len);
void bc_tray_show(uint64_t on);
// The shortcut shown beside a capture in the menu, or none.
void bc_tray_key(uint64_t kind, const uint8_t *text, size_t len);

// 1 when macOS lets the app record the screen. Never prompts.
int32_t bc_screen_access(void);
// Asks for it, opens the page in System Settings, and restarts the app once it is allowed.
void bc_screen_ask(void);

// pointer: 0 only in full screens, 1 always, 2 never. window: 0 shadow, 1 trimmed, 2 plain color, 3 wallpaper.
// system: use the selector of macOS for areas. lens: start with the lens on. delay: seconds.
void bc_shoot_options(uint64_t pointer, uint64_t window, uint64_t system, uint64_t lens, uint64_t delay);
// limit: the height in pixels at which a scrolling capture ends. speed: 0 to 2.
void bc_scroll_options(uint64_t limit, uint64_t speed);
// Starts a capture, BC_AREA to BC_TEXT_AREA or BC_SCROLL_UP. A scrolling one ends when it is asked for again. Ends with BC_CAPTURED, BC_CANCELED, BC_FAILED or BC_NO_AREA.
// Returns 0 when one is already going on; asking for the delayed one again cancels it.
int32_t bc_shoot(uint64_t kind);
// Captures this area, or reads its text, without asking. In points from the top left of the main screen. 0 when another
// capture is going on, -1 when no screen is there.
int32_t bc_shoot_rect(double x, double y, double w, double h, uint64_t read);
// Captures the window with this number from bc_windows.
int32_t bc_shoot_window(uint64_t id);
// Leaves the windows from front to back in BC_TEXT_WINDOWS: number, app, x, y, w, h and title with tabs between, or JSON.
void bc_windows(uint64_t json);
// The number of the front window of an app, 0 when there is none.
uint64_t bc_window_of(const uint8_t *app, size_t len);
// 1 when the last capture is a window with a background of its own.
int32_t bc_shot_dressed(void);
// Milliseconds from the last area or window capture until the frozen screens were up; 0 before that.
double bc_area_delay(void);
// Drags as a user would, in points from the top left of the main screen. For checks.
void bc_area_drive(double x, double y, double w, double h);
// Presses a key in the overlay, and leaves it down. For checks.
void bc_area_key(uint64_t code);

// format: 0 PNG or JPEG, whichever suits, 1 PNG, 2 JPEG. half: scale down to one pixel per point.
// notes: 0 own, 1 system, 2 none.
void bc_out_options(uint64_t format, uint64_t half, uint64_t notes);
// Copies the document, or a part of it when `w` isn't 0.
int32_t bc_copy(uint64_t x, uint64_t y, uint64_t w, uint64_t h);
// Saves into `dir`, or the usual folder when empty, and leaves the path in BC_TEXT_SAVED.
int32_t bc_save(const uint8_t *dir, size_t len);
// Saves as this file; its ending decides between PNG and JPEG.
int32_t bc_save_to(const uint8_t *path, size_t len);
// Asks where to. 1 saved, 0 canceled, -1 failed.
int32_t bc_save_as(void);
void bc_choose_folder(void);
// Tells the user what happened, in the way chosen above.
void bc_say(const uint8_t *text, size_t len);
// The same with a button that removes line breaks.
void bc_say_unbreak(const uint8_t *text, size_t len);
// How files are called. Leaves an example in BC_TEXT_SAMPLE.
void bc_name_files(const uint8_t *template, size_t len);
void bc_print(void);
// Shows the colors of macOS. Each change ends in BC_COLOR.
void bc_pick_color(uint64_t rgb);
uint64_t bc_picked_color(void);
// Shows what something is beside the pointer, after a moment. The first line is its name. Empty hides it.
void bc_tip(const uint8_t *text, size_t len);

// Reads the text or codes of the document, or of a part of it. Ends with BC_READ.
void bc_read_page(uint64_t x, uint64_t y, uint64_t w, uint64_t h);
// Gets reading ready in the background.
void bc_read_warm(void);
// Reads a picture file. 0 when it can't be opened.
int32_t bc_read_file(const uint8_t *path, size_t len);
// The language to read, or none to find out.
void bc_read_language(const uint8_t *code, size_t len);
// Leaves the codes of all languages in BC_TEXT_LANGUAGES.
void bc_languages(void);

// Whether the app opens at login. `set` returns 0 when that could not be changed.
int32_t bc_login_get(void);
int32_t bc_login_set(uint64_t on);

// Shows the document as a small picture in the corner; `stay` keeps it until it is closed.
void bc_thumb(uint64_t stay);

// Opens the picture at `path` as the document. Returns 0 when it can't be read.
int32_t bc_doc_open(const uint8_t *path, size_t len);
// Documents have numbers, and the last ones can be brought back until they are forgotten.
uint64_t bc_doc_number(void);
int32_t bc_doc_recall(uint64_t number);
void bc_doc_forget(uint64_t number);
// Lets the user choose one, or takes it from the clipboard. 0 when there is none.
int32_t bc_doc_choose(void);
int32_t bc_doc_paste(void);
// Pixels per point of the screen the document came from.
double bc_doc_scale(void);

// The document is a part of a raster. Rasters are never changed: turning and resizing make new ones, so that undo
// only has to go back to an old number. A new document starts again at 1.
uint64_t bc_raster_size(void); // width << 32 | height
// Shows this part of this raster. Returns 0 when there is no such raster.
int32_t bc_page(uint64_t raster, uint64_t x, uint64_t y, uint64_t w, uint64_t h);
// Make a raster and return its number, or 0. The second one scales the page to a new size.
uint64_t bc_turned(uint64_t clockwise);
uint64_t bc_resized(uint64_t w, uint64_t h);

// Makes a raster of the page with everything drawn on it.
uint64_t bc_baked(void);
// The page's own plane is larger than the page when drawings reach over its edges; this part of it goes into the file.
void bc_extent(double x, double y, double w, double h);
// Lays the picture on a gradient (1 to 7) or the wallpaper (8). Lengths are in points.
void bc_backdrop(uint64_t kind, double pad, double radius, uint64_t shadow);
// While this is on, what is captured or opened is added as a picture instead of becoming the document.
void bc_add_next(uint64_t on);
uint64_t bc_pictures(void);
uint64_t bc_picture_size(void); // of the last one, width << 32 | height

// What is drawn on the page: numbers, each mark led by its kind and x0 y0 x1 y1, in pixels of the page. SELECT, HINT
// and KNOB end there. The rest go on with color (0xRRGGBB), width in points, look, two values, the place of the caret in
// a text or -1, how many numbers follow for a path, those, how many bytes follow for a text, and those.
enum {
    BC_MARK_SPAN = 1,
    BC_MARK_GUIDE = 2,
    BC_MARK_BOX = 3,
    BC_MARK_SELECT = 4,
    BC_MARK_HINT = 5,
    BC_MARK_ARROW = 6,
    BC_MARK_LINE = 7,
    BC_MARK_RECT = 8,
    BC_MARK_OVAL = 9,
    BC_MARK_FREE = 10,
    BC_MARK_MARKER = 11,
    BC_MARK_SPOT = 12,
    BC_MARK_COUNTER = 13,
    BC_MARK_TEXT = 14,
    BC_MARK_LENS = 15,
    BC_MARK_HIDE = 16,
    BC_MARK_PICTURE = 17,
    BC_MARK_KNOB = 18, // a handle to pull; only in the view
};
void bc_marks(const double *marks, size_t len);
// The same without what is being changed, which `bc_view_paint` gets to draw over it. For the view alone.
void bc_marks_shown(const double *marks, size_t len);
// Fills the width and height of a text, in the unit of `size`.
void bc_text_size(const uint8_t *text, size_t len, double size, uint64_t label, double *out, size_t n);

// Reading the page. Colors are 0xRRGGBB, or -1 outside.
int64_t bc_pixel(double x, double y);
int64_t bc_average(double x, double y, double w, double h);
int64_t bc_darkest(double x, double y, double reach);
// These fill a rectangle: x y w h. The area of one color around a point, and an area moved to the edges of what is in
// it; `edges` has a bit for each edge that may move: 1 left, 2 top, 4 right, 8 bottom. 0 when nothing was found.
int32_t bc_flood(double x, double y, double *out, size_t len);
int32_t bc_snap(double x, double y, double w, double h, uint64_t edges, double *out, size_t len);
// How far one color reaches from a point, along or down. Fills from and to.
int32_t bc_reach(double x, double y, uint64_t down, double tolerance, double *out, size_t len);
// The two colors of text in an area: background << 32 | letters, or -1.
int64_t bc_two_colors(double x, double y, double w, double h);
void bc_copy_text(const uint8_t *text, size_t len);

// The key released last, after BC_KEY_UP.
uint64_t bc_key_up(void);
void bc_on_top(uint64_t on);

// Fills the zoom factor since the last call, and where the fingers are, in points from the top left of the window.
void bc_pinch(double *out, size_t len);

// Brings the window with this title in front of the other apps.
void bc_front(const uint8_t *title, size_t len);
// Makes the editor as large as the page and what is around it need, within the screen the pointer is on.
void bc_fit_window(double extra_w, double extra_h);
// Dragging from here, in points from the top left of the editor, takes the picture out as a file.
void bc_drag_zone(double x, double y, double w, double h);
// The ground behind pictures: plain, or full of blood.
void bc_look(uint64_t full);
// Keeps tiling window managers from tiling the app's windows. To be called when a window was made.
void bc_float(void);

// Paints the visible part of the document at `zoom`, with (x, y) at the top left of the view, and `over` on it, which
// is written like `bc_marks`. Returns the IOSurface that holds it, valid until the second paint after this one, or 0.
uint64_t bc_view_paint(uint64_t w, uint64_t h, double zoom, double x, double y, const double *over, size_t len);
#endif
