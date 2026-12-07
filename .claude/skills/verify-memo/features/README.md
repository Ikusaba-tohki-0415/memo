# MEMO verification map

This directory is the maintained source for verifying what a person does with MEMO, the floating notes panel. Read this index before driving the app, then use the matching feature file as the recipe. Every command below is a `verify.sh` call from the repository root, with `V=.claude/skills/verify-memo/scripts/verify.sh`.

## Baseline preconditions

- `$V launch` printed `READY: MEMO <pid>`. It quit the owner's MEMO, seeded `build/verify-memo/run/data/notes.md`, and started `build/MEMO.app` on that file.
- `$V doctor` prints only `OK` lines.
- The seed holds four cards in this order: card 1 `Plain text card for verify-memo`, card 2 a picture only (`verify-red-square.png`), card 3 text with two pictures and a file (`verify-blue-wide.png`, `verify-green-tall.png`, `verify-readme.txt`), and card 4 `A finished card`, done, under `## Done`.
- On a 500 pt tall panel, card 4 sits below the list's visible area. `drive cards` still lists it. `click card 4` is refused as scrolled out of view.
- Never drive a MEMO this run did not start. `launch` refuses while another test MEMO runs.

## Driving conventions

- Start each recipe from the baseline. After a recipe that changes notes, run `$V stop` and `$V launch` again for a fresh seed.
- Cards and tiles are numbered from 1, top to bottom, as `drive cards` and `drive tiles` print them. List them again after any change that moves cards.
- Find elements by their accessibility handles: done circles `#circle` and `#checkmark.circle.fill`, tiles `#attachment`, the drawing window's `#drawing-canvas`, `#save` and `#copy-and-save`, and menu items by title.
- Keys go to MEMO's process only (`drive key`, `type`, `paste`). Clicks go through the real pointer, so the driver refuses a click on a point MEMO does not own.
- Modifier chords (`shifts`, `cmd-shifts`, `shift-double`) go through the HID stream, the way MEMO's key tap hears a keyboard.

## Proof and skip reporting

- Capture the action and the state after it, with `drive state NAME` and `drive screenshot NAME`. Every drive command and its output also land in the evidence folder's `drive.log`.
- Check side effects in the notes file. `drive state` prints its line count and hash, and `stop` copies the final `notes.md` and `attachments/` to `<evidence>/final/` beside `seed-notes.md`.
- Prove clipboard effects through the clipboard line of `drive state`. `stop` puts the owner's clipboard back.
- Report an entry point you could not reach with the command you ran and the unmet precondition. Do not report it as verified through another path.

## Feature entry contract

Each feature file starts with an H1 title and one paragraph describing what the person sees. It then uses exactly four H2 sections in this order.

1. `Sub-features` lists short IDs with one line for each behavior.
2. `How to get to it (user POV)` lists every user entry point.
3. `Driving it with memo-drive` starts with `Preconditions:` and uses labeled bullets that pair each user action with an exact command and its observable result.
4. `Gotchas` lists traps that can waste or invalidate a run.

## Features

- [Show the panel](./show-panel.md) covers both Shifts, the panel's fields, card selection, and hiding it again.
- [Attachment tiles](./attachment-tiles.md) covers clicking and double-clicking a picture or file tile, and its Edit, Copy Full Path, and Show in Finder menu.
- [Capture a selection](./capture.md) covers the Shift double tap that saves another app's selected text as a Markdown note.
- [Drag a card out](./card-drag-out.md) covers dragging a card's picture or text from the panel into a web page.
- [Drag bench](./drag-bench.md) measures how reliably and how fast card drags reach a page, against a control source, with the classes a lost drag falls into.
- [Draw a sketch](./drawing.md) covers Command with both Shifts, the drawing window, and the PNG note it saves.
