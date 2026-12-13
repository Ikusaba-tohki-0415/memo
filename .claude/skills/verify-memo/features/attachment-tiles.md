# Attachment tiles

A note's pictures and files show as tiles above its text. A click or a double click on a tile only selects its card and never opens the file. The tile's right-click menu holds the file actions. On a picture in a note, Edit opens it in MEMO's drawing window to draw on, and Open opens it in its default app. On a file, or a picture still in the composer, Edit opens it in its default app. Copy Full Path puts the file's path on the clipboard with a "Copied path" notice, and Show in Finder reveals it.

## Sub-features

- `tile-show` shows a picture as a 72 pt thumbnail, or whole at the card's width for a card that holds one picture and no text. A file shows as its icon and name, a folder too, and a missing file as a warning triangle with "Missing".
- `tile-click` selects the tile's card and leaves the notes file unchanged.
- `tile-double-click` selects the card and opens no note editor and no other app.
- `tile-menu` offers Edit, Open, Copy Full Path, and Show in Finder on a picture in a note, and Edit, Copy Full Path, and Show in Finder on a file.
- `tile-copy-path` puts the attachment's absolute path on the clipboard.
- `tile-edit` opens a picture in a note in the drawing window (see [Draw a sketch](./drawing.md), `draw-edit-picture`), and a file in its default app.
- `tile-open` opens a picture in its default app (Preview for a PNG).
- `tile-finder` opens a Finder window with the file selected.
- `tile-composer` shows a picture or file attached to the draft in the composer, with a remove button (`#remove-attachment`). Its menu is Edit, Copy Full Path, Show in Finder, and Remove, and Edit opens it in its default app.

## How to get to it (user POV)

- Show the panel with both Shifts and find a card that holds a picture or a file.
- Click or double-click the tile.
- Right-click the tile, or Control-click it, and choose a menu item.

## Driving it with memo-drive

Preconditions:

- Baseline launch and a passing `$V doctor`. The seed gives tile 1 (picture-only card 2, `verify-red-square.png`), tiles 2 and 3 (pictures on card 3), and tile 4 (`verify-readme.txt` on card 3).

- **Show the tiles.** Press both Shifts. Run `$V drive show-panel`, `$V drive tiles`, `$V drive state 1-start`, and `$V drive screenshot 1-panel`. `tiles` lists 4 tiles on cards 2 and 3. The state shows `selected: none` and the seed's notes hash.
- **Open the tile menu.** Right-click tile 1. Run `$V drive right-click tile 1` and `$V drive screenshot 2-tile-menu`. The output reads `menu: Edit | Open | Copy Full Path | Show in Finder | ()`. The `()` is a disabled separator. On tile 4, the text file, there is no Open.
- **Copy Full Path.** Choose the item. Run `$V drive press-menu Copy Full Path`, `$V drive screenshot 3-copied-path`, and `$V drive state 3-path-on-clipboard`. The screenshot shows the "Copied path" notice over the panel's lower half. The state's clipboard line is `clipboard: text "<run>/data/attachments/verify-red-square.png"` and `menu: none open`.
- **Prove the copied path.** Paste it into the composer. Run `$V drive click composer`, `$V drive paste`, `$V drive screenshot 4-path-pasted`, and `$V drive state 4-path-in-composer`. The focus line is `composer "<the same path>"`. Clear the draft with `$V drive key a cmd` and `$V drive key delete`. The focus line then reads `composer ""`.
- **Click a tile.** Click tile 2. Run `$V drive click tile 2`, `$V drive state 5-after-click`, and `$V drive screenshot 5-after-click`. The state reads `selected: card 3` and `focus: list`, and the notes hash is unchanged.
- **Double-click a tile.** Double-click tile 2. Run `$V drive double-click tile 2`, `$V drive state 6-after-double-click`, and `$V drive screenshot 6-after-double-click`. The state still reads `selected: card 3` and `focus: list`, not `note editor`. The front app is still MEMO, and no Preview window opened.
- **Edit.** Right-click tile 1 and run `$V drive press-menu Edit`. `$V drive tree` shows `AXWindow #drawing-window "Edit verify-red-square.png"`. Close it with `$V drive key escape`, which closes a drawing with nothing drawn at once: `state` then shows `drawing window: none` and the seed's hash. `stop` would save a drawing left open. The rest is in [Draw a sketch](./drawing.md).
- **Open and Show in Finder.** Right-click a tile, then run `$V drive press-menu Open` or `$V drive press-menu Show in Finder`. The state's front app line changes to Preview or Finder. Close that window yourself afterwards, because `stop` does not.
- **Proof.** Run `$V drive tree tiles-final`, then `$V stop`. `<evidence>/final/notes.md` equals `<evidence>/seed-notes.md`, because no tile action changes notes.

## Gotchas

- A SwiftUI context menu runs the item's action only after the menu fades out. `press-menu` waits for that, so the "Copied path" notice, which lasts about 0.9 s, is on screen for the next `screenshot`. The clipboard line of `state` is the proof, and the notice only illustrates it.
- `press-menu` takes the title as typed in the menu, with spaces, and with no quoting needed: `press-menu Copy Full Path`.
- The pasted path is long and wraps the composer, and that moves card frames. Run `drive tiles` again before using coordinates.
- A click on a tile selects its card, and the list may scroll to show it. The driver re-reads frames on every call, so use indices, not coordinates from an earlier listing.
- The picture on a picture-only card is fit to its shape and at most 220 pt tall, so it may not reach the card's right edge. `drive click card 2` and `drive double-click card 2` press near that edge, on the card and not the picture: on 2026-12-13 `double-click card 2` opened the note editor, while `double-click tile 1` did not. Use `tile N` for tile steps.
- Open is in the menu only once a picture's thumbnail has been decoded. Before that, and for a picture the system cannot decode, the tile shows like a file, and Edit opens the default app. A missing file's menu is empty on a card.
- Edit while a drawing window is open brings that window forward with "Finish the open drawing first" instead.
- Before this behavior, a double click opened the file in Preview. A double-click step that leaves Preview in front is that regression.
- Never run `drive paste` with no TEXT before the clipboard holds what the step needs. If Copy Full Path did not run, it pastes the owner's own clipboard into the run's composer and into `drive.log`.
- A tile partly scrolled out of the list is pressed in its visible part. A tile entirely out of view is refused; run `drive scroll up` or `drive scroll down`.
- Open and Show in Finder hand off to other apps that the run does not own or close. The proving runs on 2026-12-07, 2026-12-09, and 2026-12-13 did not drive them. Composer tiles, missing files, and folder tiles were written from source (`Sources/Memo/AttachmentViews.swift`) and were not driven either.
