# Draw a sketch

Holding Command and pressing both Shift keys opens a drawing window titled "Drawing". The person draws with a pen, picks a tool and a color, and chooses Save or Copy and Save. Either one saves the sketch as a PNG in `attachments/` and adds a card that shows it. Copy and Save also puts the picture on the clipboard.

## Sub-features

- `draw-open` opens the Drawing window with Command and both Shifts.
- `draw-stroke` draws a pen stroke where the pointer drags on the canvas.
- `draw-tools` switches tools (`#tool-<name>`) and colors (`#color-<name>`).
- `draw-save` writes `attachments/Drawing-<date>-<time>.png` and adds a card `![](attachments/Drawing-….png)`.
- `draw-copy-save` saves and also puts the PNG on the clipboard.
- `draw-cancel` closes the window without a card when nothing was saved.
- `draw-edit-picture` opens a picture in a note in the same window, titled "Edit <name>", with the picture under the canvas and the area outside it shaded. Save writes `attachments/<name>-edited.png` at the picture's pixel size and swaps the note's reference to it as one undo step. The original file is never changed.

## How to get to it (user POV)

- Hold Command and press left and right Shift together, in any app.
- Use the shortcut for a new drawing from inside the panel.
- Right-click a picture tile in a note and choose Edit.

## Driving it with memo-drive

Preconditions:

- Baseline launch and a passing `$V doctor`.

- **Open.** Press Command and both Shifts. Run `$V drive cmd-shifts`. It prints `drawing window: x,y wxh`. `$V drive tree drawing` lists `#drawing-canvas`, `#save`, and `#copy-and-save`.
- **Draw.** Drag across the canvas. Run `$V drive draw` and `$V drive screenshot drawn`. The picture shows one diagonal stroke.
- **Save.** Press Save. Run `$V drive press save`. The window closes, `ls <run>/data/attachments` shows a new `Drawing-*.png`, and `<run>/data/notes.md` ends with a card that references it.
- **See the card.** Run `$V drive show-panel` and `$V drive cards`. The new picture-only card is listed with one tile.
- **Copy and Save.** Open the window again, draw, and run `$V drive press copy-and-save`. `$V drive clipboard` reports PNG types instead of text.
- **Edit a picture.** Right-click a picture tile in a card and choose Edit. Run `$V drive right-click tile 1` and `$V drive press-menu Edit`. `$V drive state` shows the drawing window, and `$V drive tree drawing` names it `Edit <name>`. Run `$V drive draw` and `$V drive press save`. The card's reference becomes `![](attachments/<name>-edited.png)`, the original file's `shasum -a 256` is unchanged, and `$V drive key z cmd` in the panel brings the old reference back.
- **Proof.** After `$V stop`, `<evidence>/final/attachments/` holds the Drawing PNGs. Open one to see the stroke.

## Gotchas

- `cmd-shifts` posts Command too. If the drawing window does not open, check that MEMO's key tap is up (`$V doctor`) before you retry. A stuck Command state in the HID stream turns later clicks into Command-clicks.
- The drawing window floats at the panel's level. The driver tells the panel apart by its notes list, so `state` reports both windows separately.
- `tests/e2e/e2e-panel-helper.swift` (`run-draw`) checks the saved PNG's pixels. This recipe checks only that a file and a card appear.
- This recipe was written from source and the `draw` e2e scenario. It has not been driven through this skill yet.
