<img src="assets/AppIcon.png" width="128" alt="">

# BloodClot

A screenshot app for macOS, written in [Blood](https://github.com/anomalyco/blood). Capture an area, a window, the screen or a whole scrolling page, then crop it, measure it, draw on it or hide what nobody should see.

It is a remake of [Shottr](https://shottr.cc), the screenshot app I used before, and the sibling of [BloodTrails](https://github.com/vsahishnu/BloodTrails), my clipboard manager. It shares no code with Shottr. If you want the polished original, get that one.

![The editor, with hidden card numbers, a counter and a magnifier](docs/editor.png)

- Captures an area of the frozen screen, a window, the full screen, after a delay, or the last area again
- Scrolling captures, down or up
- Reads text and QR codes from anywhere on the screen
- Arrows, text, shapes, freehand, highlighter, spotlight, counters and a magnifier, also as if drawn by hand
- Pixelates, blurs or erases, everything or only the text
- Rulers, guides, a color picker and contrast checks
- Backdrops, and more captures on the same picture
- Two looks: calm, or full of blood

![The same editor with full blood](docs/full.png)

Nothing is sent anywhere. It needs macOS 15 or newer on Apple Silicon.

## Install

BloodClot was called BloodStain up to 0.1.1. If you have that, quit it and delete it after you installed this one. Your settings carry over, but macOS asks for the permissions again.

1. Download `BloodClot-<version>-arm64.zip` from the [latest release](https://github.com/vsahishnu/BloodClot/releases/latest) and unzip it.
2. Move `BloodClot.app` to your Applications folder and open it. macOS blocks it, because the app isn't signed with a paid Apple developer account.
3. Open **System Settings > Privacy & Security**, scroll down and click **Open Anyway** next to BloodClot. You do this once for each version you download.
4. Press ⌃⇧X. macOS asks for Screen Recording: allow BloodClot, and it restarts by itself.

If you'd rather not trust a download, build it yourself. To check a download, put the `.sha256` file from the release beside the zip and run `shasum -a 256 -c BloodClot-*.sha256` there.

## Build it yourself

You need Xcode Command Line Tools and Blood 0.0.23 ([install](https://github.com/anomalyco/blood#get-started)).

```sh
git clone https://github.com/vsahishnu/BloodClot.git
cd BloodClot
bash scripts/make-cert.sh              # once: a certificate of your own, see below
bash scripts/package-mac.sh --install  # builds BloodClot.app and copies it to /Applications
bash scripts/package-mac.sh --zip      # also packs it for a release
```

macOS ties the app's permissions to its signature. `make-cert.sh` puts a self-signed certificate called "BloodClot" in your login keychain, so that they outlive a rebuild. The script installs and packs only signed apps.

BloodClot lives in the menu bar as a small stain in a viewfinder.

## Permissions

| Permission | Why | Without it |
|---|---|---|
| Screen Recording | To capture anything | Nothing works. If macOS doesn't list BloodClot, add it with **+** |
| Accessibility | To scroll for you in a scrolling capture | You scroll yourself, and press Done |

## Shortcuts

These work everywhere, and can be changed in **Settings > Shortcuts**.

| Key | Does |
|---|---|
| ⌃⇧X | Captures an area |
| ⌃⇧F | Captures the full screen |
| ⌃⇧W, ⌃⇧A | Captures a window you pick, or the active one |
| ⌃⇧R | Captures the last area again |
| ⌃⇧D | Captures the full screen after a delay |
| ⌃⇧S | Scrolling capture |
| ⌃⇧T | Reads the text or QR code in an area |
| ⌃⇧V | Opens the picture on the clipboard |

While you select an area, L shows a lens, Z held zooms in, ⌘ slows the pointer, arrows nudge it, ⇧ makes a square and Space picks a window.

In the editor:

| Key | Does |
|---|---|
| ⌘C | Copies and closes. With a selection, copies that and stays |
| ⌘S, ⇧⌘S | Saves, or asks where |
| Drag, ↵ | Selects, and crops |
| A, B, ⌫ | Fits the selection to its content, blurs it, erases it |
| V A T R O L D | Select, arrow, text, rectangle, oval, line, draw |
| M H S C B K | Magnifier, highlighter, spotlight, counter, blur, backdrop |
| 1, 2 | Measures across or down |
| Tab, ⇧Tab | Copies the color under the pointer, or the darkest nearby |
| ⌘0, ⌘1, ⌘2 | 100%, fits the window, fits the selection |
| ⌘Z, ⇧⌘Z | Undoes and redoes |

Rest the pointer on a button to see what it does.

## From the terminal

Switch on **Settings > General > Let the bloodclot command control BloodClot**. That puts `bloodclot` into `~/.local/bin`; if your shell doesn't find it, add that folder to your `PATH`.

```sh
bloodclot capture area                                  # you pick, and it goes where the settings say
bloodclot capture window --app Safari --out page.png    # no picking, and straight into a file
bloodclot draw arrow 400 300 620 180 --color blue       # on the picture just captured
bloodclot draw blur 40 520 300 40
bloodclot save --out page.png
bloodclot read receipt.png                              # prints its text, or what a QR code says
```

`bloodclot help` lists everything. The command starts the app when it isn't running, and works on the same picture as the editor. While it is switched on, any program you run can take screenshots through it, so leave it off if you don't use it.

For AI agents there is a skill that explains the command: `bloodclot skill install` puts [it](skills/bloodclot/SKILL.md) where Claude Code and others look for skills, `bloodclot skill install FOLDER` puts it elsewhere, and `bloodclot skill` prints it.

## Addresses

Scripts, Raycast and Shortcuts can use BloodClot once you allow it in **Settings > General**:

```sh
open "bloodclot://grab/area"
open "bloodclot://grab/fullscreen?then=copy,save"
```

`grab/` takes `area`, `fullscreen`, `window`, `repeat`, `delayed`, `delayed=10`, `scrolling`, `scrolling/reverse` and `append`. There are also `ocr`, `load/clipboard`, `load/file`, `show` and `settings`. `then` takes `copy`, `save`, `edit` and `thumbnail`.

## Working on it

```sh
blood test && blood check && blood lint
```

| File | Holds |
|---|---|
| `main.blood` | The window loop, and everything that touches the system |
| `app.blood`, `edit.blood`, `draw.blood` | State, and how it reacts: the app, the picture, drawing |
| `page.blood`, `marks.blood`, `colors.blood`, `camera.blood` | The picture, what is drawn on it, colors, zoom |
| `settings.blood`, `address.blood` | `~/.config/bloodclot/config.json` and `bloodclot://` |
| `command.blood`, `obey.blood` | The `bloodclot` command: what its words mean, and doing it |
| `view/` | The editor and the settings |
| `native/` | Capturing, painting, reading and stitching, in Objective-C |
| `scripts/make-icon.py` | Draws the icon: `uv run scripts/make-icon.py` |

Set `BLOODCLOT_HOME` to run with a separate data folder.

## License

[MIT](LICENSE). The typeface is [OpenMono](https://github.com/anomalyco/openmono) by Anomaly, the OpenCode team, under the [SIL Open Font License](assets/fonts/OFL.txt).
