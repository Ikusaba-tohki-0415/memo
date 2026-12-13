# Draw a sketch

Holding Command and pressing both Shift keys opens a drawing window titled "Drawing". The person draws with a pen or a shape tool, picks a color, and chooses Save or Copy and Save. Either one saves the sketch as a PNG in `attachments/` and adds a card that shows it, at the end of the section the panel aims at. Copy and Save also puts the picture on the clipboard. A picture in a note opens in the same window from its tile's Edit, to draw on it.

## Sub-features

- `draw-open` opens the Drawing window (`#drawing-window`) with Command and both Shifts, Command-D in the panel, or New Drawing in the menu bar icon menu.
- `draw-stroke` draws a pen stroke where the pointer drags on the canvas.
- `draw-tools` switches tools with `#tool-select`, `#tool-pen`, `#tool-text`, `#tool-rectangle`, `#tool-ellipse`, `#tool-arrow`, and `#tool-line` (keys V, P, T, R, E, A, L), and offers `#undo` and `#redo`. `#color-dot` opens a popover with `#color-black`, `#color-red`, `#color-orange`, `#color-green`, `#color-blue`, and `#color-purple`.
- `draw-save` writes `attachments/Drawing-YYYY-MM-DD-HHMMSS.png` and adds a card `- [ ] ![](attachments/Drawing-….png)` at the end of the target section: the selected card's section, or the last section. Save is off while the canvas is empty. Command-S saves too.
- `draw-copy-save` saves and also puts only the PNG on the clipboard. Shift-Command-S does the same.
- `draw-cancel` closes an empty window at once. With something drawn, Escape, the close button, or Command-W asks "Discard this drawing?" with Keep Drawing and Discard.
- `draw-edit-picture` opens a picture in a note in the same window, titled "Edit <name>", with the picture under the canvas and the area outside it shaded. Save writes `attachments/<name>-edited.png` at the picture's pixel size, or `-edited-2.png` when that name is taken, and swaps the note's reference to it as one undo step. The original file is never changed.

## How to get to it (user POV)

- Hold Command and press left and right Shift together, in any app.
- Press Command-D in the panel, or choose New Drawing in the menu bar icon menu.
- Right-click a picture tile in a note and choose Edit.

## Driving it with memo-drive

Preconditions:

- Baseline launch and a passing `$V doctor`.

- **Open.** Press Command and both Shifts. Run `$V drive cmd-shifts`. It prints `drawing window: x,y wxh`. `$V drive tree drawing` shows `AXWindow #drawing-window "Drawing"` with `#drawing-canvas`, `#save`, `#copy-and-save`, and the `#tool-…` buttons, `#tool-pen` `[selected]`.
- **Draw.** Drag across the canvas. Run `$V drive draw` and `$V drive screenshot drawn`. The picture shows one diagonal stroke.
- **Save.** Press Save. Run `$V drive press save`, then `$V drive state saved`. The drawing window line reads `none`, `ls <run>/data/attachments` shows a new `Drawing-*.png`, and `<run>/data/notes.md` has the new card at the end of the target section. With card 3 selected on 2026-12-09, that was the end of `## Verify`.
- **See the card.** Run `$V drive cards`. The new picture-only card is listed with one tile.
- **Copy and Save.** Open the window again, draw, and run `$V drive press copy-and-save`. `$V drive clipboard` reports PNG types instead of text.
- **Edit a picture.** Note `shasum -a 256 <run>/data/attachments/verify-red-square.png`. Right-click the picture tile and choose Edit: run `$V drive right-click tile 1` and `$V drive press-menu Edit`. `$V drive tree` shows `AXWindow #drawing-window "Edit verify-red-square.png"`. Run `$V drive draw` and `$V drive press save`. Card 2's line becomes `- [ ] ![](attachments/verify-red-square-edited.png)`, `sips -g pixelWidth -g pixelHeight` gives 240x240 for the new file, and the original's hash is unchanged.
- **Undo the swap.** Click a card so that the list has the keyboard, then press Command-Z: run `$V drive click card 3` and `$V drive key z cmd`. The line is back to `verify-red-square.png`, and the notes hash is the one from before the edit. The `-edited.png` file stays in `attachments/`.
- **Proof.** After `$V stop`, `<evidence>/final/attachments/` holds the Drawing and edited PNGs. Open one to see the stroke.

## Gotchas

- `cmd-shifts` posts Command too. If the drawing window does not open, check that MEMO's key tap is up (`$V doctor`) before you retry. A stuck Command state in the HID stream turns later clicks into Command-clicks.
- The drawing window floats at the panel's level. The driver tells it apart by `#drawing-window`, so `state` reports the panel and the drawing window separately.
- After Save the panel takes the keyboard in its composer. Command-Z there undoes text, not the swap, so click a card first.
- A saved drawing does not always land at the end of the notes file. It goes to the target section, which a selected card decides.
- `tests/e2e/e2e-panel-helper.swift` (`run-draw`) checks the saved PNG's pixels. This recipe checks only that a file and a card appear.
- Driven on 2026-12-09: open, draw, Save, edit a picture, and undo. Copy and Save, the color popover, and the discard question were written from source (`Sources/Memo/DrawingView.swift`, `Sources/Memo/DrawingController.swift`).
