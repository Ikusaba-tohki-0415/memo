# Drag a card out

A person can drag a card out of the panel into another app. A picture card drops as its PNG file, a text card as its text, and a card with both carries both. Inside the panel, the same drag moves the card to a new place.

## Sub-features

- `drag-picture` drops a picture-only card into a web page as one PNG with the picture's bytes.
- `drag-text` drops a text card as plain text.
- `drag-mixed` drops a card with text and files as the text plus every file.
- `drag-multi` drags every selected card at once, in note order.
- `drag-reorder` moves a card within the panel, which rewrites the notes file's order.
- `drag-finder` drops a picture card into Finder as a copy, and the card stays.

## How to get to it (user POV)

- Press on a card and drag it out of the panel, onto a chat box, a web page, or a Finder window.
- Select several cards with Command-click or Shift-click first to drag them together.

## Driving it with memo-drive

Preconditions:

- Baseline launch and a passing `$V doctor`.
- A drop target this run owns: a throwaway Chrome on `tests/probes/drop-record.html`, started as `tests/e2e/e2e-panel.sh` does with `--user-data-dir=<run>/chrome --remote-debugging-port=9339` and placed beside the panel. The page records every drop in `window.drops`, and `node tests/probes/cdp.mjs 9339 eval drop-record.html 'JSON.stringify(window.drops)'` reads it back.

- **Find the zone.** Put the Chrome window left of the panel. Run `node tests/probes/cdp.mjs 9339 window drop-record.html` for where the page's viewport starts on screen. The zone is the dashed box 12 px into the page and 260 px tall.
- **Drag a picture card.** Run `$V drive drag card 2 X,Y`, with X,Y inside the zone. It prints `dragged card 2 to X,Y`.
- **Read the drop.** Run the `cdp.mjs` eval above. The last drop lists one file of type `image/png`, 240x240 pixels, named `verify-red-square.png`.
- **Drag a mixed card.** Run `$V drive drag card 3 X,Y`. The drop lists three files and the text `Two pictures and a file under this text`.
- **Reorder.** Drag card 1 below card 3 inside the panel. Run `$V drive drag card 1 X,Y`, with X,Y at card 3's lower edge from `drive cards`. `<run>/data/notes.md` now lists the plain text card after the two-picture card.
- **Proof.** Before each drop, run `$V drive screenshot drag-before --full`, and save the cdp output to the evidence folder. After `$V stop`, the attachments under `<evidence>/final/` are unchanged.

## Gotchas

- A drag right after another one may not start. The driver rests and moves over the card first, as `tests/e2e/e2e-panel-helper.swift` learned on 2026-11-19.
- The driver presses on the card's bottom-left padding. On a picture-only card that is the card, not the tile, and both start the same drag.
- A full-screen screenshot shows everything on screen. Close private windows first, or crop.
- Quit the throwaway Chrome by its pid, never by name. The owner's Chrome must stay untouched.
- This recipe was written from source and the `dragout` e2e scenario. It has not been driven through this skill yet.
