---
name: bloodclot
description: Takes and edits screenshots on the user's Mac with the `bloodclot` command, which controls their BloodClot app. Use to capture a window, an area or the whole screen into a file, to look at what an app shows, to annotate a picture (arrows, boxes, text, numbered steps, highlights), to blur or erase private details, to crop or resize, or to read text and QR codes from the screen or an image file.
---

# BloodClot

`bloodclot` controls the BloodClot screenshot app on this Mac. It starts the app when needed and answers when the work is done.

## Rules

- There is one **current picture**. A capture or `open` replaces it, and every edit works on it. The user may be working in the editor on the same picture: `bloodclot previous` brings back the one before, with its drawings.
- `capture area`, `capture window`, `capture scroll` and `read area` without a target **wait for the user** to pick something. Tell them first, or give a target with `--rect`, `--id` or `--app`.
- Commands wait their turn. While the user picks, the next command waits too, `status` included. Don't send one until the pick is done.
- Capture only what the task needs. The screen can show private things.
- Without `--out`, `--copy`, `--save`, `--edit` or `--thumbnail`, a capture goes where the user's settings say, which usually opens the editor. Give `--out FILE` to work without disturbing them.
- Captures get the user's backdrop, a colored border. Add `--plain` when you want the bare pixels, as when you only want to look, or need exact places.

## Capture

```sh
bloodclot windows                                         # number, app, x,y,w,h, title; front window first
bloodclot capture window --app Safari --plain --out a.png
bloodclot capture window --id 4821 --out a.png
bloodclot capture area --rect 100,80,800,600 --out a.png  # points, from the top left of the main screen
bloodclot capture full --plain --out screen.png           # the screen the pointer is on
bloodclot capture active --copy                           # the front window, to the clipboard
bloodclot capture delayed --delay 5 --out menu.png        # time to open a menu
```

It prints the path of the file, or the size when there is no file. A window captured by `--app` or `--id` may be covered by others. Windows get a transparent shadow around them unless the user set something else.

## Edit

Places are in **pixels of the current picture**, from its top left. On a Retina screen that is two for each point. `bloodclot status` gives its size and scale as JSON.

```sh
bloodclot open shot.png --quiet                           # --quiet leaves the editor closed
bloodclot crop 0 0 1200 800                               # x y width height
bloodclot draw arrow 700 500 420 310 --color red --size 3 # from its tail to its head
bloodclot draw rect 400 280 260 90
bloodclot draw text 720 520 "Click here" --style label
bloodclot draw counter 380 270                            # 1, then 2, then 3
bloodclot draw highlight 80 140 460 140                   # along a line of text
bloodclot draw spotlight 400 280 260 90                   # darkens the rest
bloodclot draw magnifier 500 320 900 600                  # shows the first place enlarged at the second
bloodclot draw pixelate 80 600 420 40                     # also: blur, erase
bloodclot backdrop violet --room 32 --corners 12          # none removes it
bloodclot resize 1200
bloodclot save --out annotated.png                        # .jpg makes a JPEG; without --out, the user's folder
```

- `--size` goes from 1 to 5. `--color` takes red, orange, yellow, green, blue, white, black or `#RRGGBB`.
- Styles: arrow `solid`, `thin`, `double`, `"by hand"`; rect and oval `outline`, `tinted`, `filled`, `"by hand"`; text `plain`, `label`, `"by hand"`; line `line`, `dashed`; magnifier `2×`, `3×`, `4×`; blur `"blur text"` and `"erase text"` hide only the letters.
- For secrets use `erase` or `pixelate` with a good margin, then look at the saved file before you share it.
- `undo`, `redo`, `rotate left|right`, `crop reset`, `merge` (makes drawings part of the picture), `copy`, `color X Y`.
- Text that starts with `--` goes after a lone `--`: `bloodclot draw text 10 10 -- "--force"`.

A typical round: capture with `--plain --out`, look at the file, draw using its pixels, `save --out`, look again.

## Read text

```sh
bloodclot read invoice.png             # a file; prints its text, or what its QR code says
bloodclot read                         # the current picture
bloodclot read --rect 100,80,800,600   # a place on the screen
```

The first time after an update it can take a minute.

## When it fails

The exit status is 1 when something failed or the user canceled, 2 when the words were wrong, and the reason is on stderr.

- **"switched off"**: ask the user to switch on BloodClot > Settings > General > "Let the bloodclot command control BloodClot". Don't edit the settings file yourself.
- **"isn't allowed to record the screen"**: only the user can allow that, in System Settings > Privacy & Security > Screen Recording.
- **"Another capture is going on"**: the user is picking something. Wait, and try again.
- **"has no window on this desktop"**: the app is hidden, minimized or on another desktop. Check `bloodclot windows`.

`bloodclot help` lists every command.
