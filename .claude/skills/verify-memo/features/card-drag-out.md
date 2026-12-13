# Drag a card out

A person can drag a card out of the panel into another app. A picture card drops as its PNG file, a text card as its text, and a card with both carries the text and every file. Inside the panel, the same drag moves the card to a new place.

## Sub-features

- `drag-picture` drops a picture-only card into a web page as one PNG with the picture's bytes, and no text.
- `drag-text` drops a text card as plain text only.
- `drag-mixed` drops a card with text and files as the text, with every link to a file the drag carries removed, plus every file in note order.
- `drag-multi` drags every selected card at once, in display order. Dragging a card that is not selected drags only that card.
- `drag-select` leaves nothing changed on screen while the drag runs. When it ends, inside the panel or out, the grabbed card is selected (alone, unless it was part of the selection) and the keyboard is on the list, as a click leaves them.
- `drag-reorder` moves a card within the panel and rewrites the notes file's order. A drop on a card's upper half goes before it, on its lower half after it, and on a section heading at the end of that section, across sections too.
- `drag-finder` drops a picture card into Finder as a copy, and the card stays.

## How to get to it (user POV)

- Press on a card and drag it out of the panel, onto a chat box, a web page, or a Finder window.
- Select several cards with Command-click, Shift-click, or Shift with the arrows first to drag them together.

## Driving it with memo-drive

Preconditions:

- Baseline launch, a passing `$V doctor`, and `$V drive show-panel`. `drag card` fails with `the panel is not on screen` otherwise.
- A drop target this run owns: a throwaway Chrome with `--remote-debugging-port=9339`, started as in [Capture a selection](./capture.md) at `--window-position=0,40 --window-size=720,640`. Open the drop page in it with `node tests/probes/cdp.mjs 9339 newwindow "file://$PWD/tests/probes/drop-record.html" 0 40 720 640`. The page records every drop in `window.drops`.

- **Find the zone.** Run `node tests/probes/cdp.mjs 9339 window drop-record.html` for where the viewport starts on screen, and `node tests/probes/cdp.mjs 9339 eval drop-record.html "JSON.stringify(document.getElementById('zone').getBoundingClientRect())"` for the zone inside it. On 2026-12-09 the viewport started at 0,127 and the zone was 12,12 696x266, so the zone ran from 12,139 to 708,405 on screen. Aim left of the panel, which sits over the window's right half: 100,250.
- **Drag a picture card.** Run `$V drive drag card 2 100,250`. It prints `dragged card 2 to 100,250`. `$V drive state` then shows `selected: card 2` and `focus: list`, and `ls build/verify-memo/run/drag-tmp/MEMO-drag-*/` lists the dropped copy `verify-red-square.png`. Check it before `stop`, which deletes `run/`.
- **Read the drop.** Run `node tests/probes/cdp.mjs 9339 eval drop-record.html 'JSON.stringify(window.drops.at(-1))'`. It lists one file, `verify-red-square.png`, type `image/png`, pixels `240x240`, and empty `strings`.
- **Drag a text card.** Run `$V drive drag card 1 100,250`. The drop has only `strings["text/plain"]` = `Plain text card for verify-memo` and no files.
- **Drag a mixed card.** Run `$V drive drag card 3 100,250`. The drop lists three files and the text `Two pictures and a file under this text`.
- **Reorder.** Drag card 1 onto the lower half of card 2, well inside the list. Run `$V drive cards`, then `$V drive drag card 1 X,Y`, with Y in card 2's lower half and at least 40 pt above the list's bottom edge. `<run>/data/notes.md` now lists the red square card first, then the plain text card, then the two-picture card, and the notes hash changes. `drive cards` shows card 2, the plain text card, `[selected]`.
- **Drag several.** Run `$V drive click card 1` and `$V drive key down shift`. `state` shows `selected: card 1, card 2`. Run `$V drive drag card 1 100,250`. After the reorder, the drop has one file, `verify-red-square.png`, and `strings["text/plain"]` = `Plain text card for verify-memo`. Both cards stay selected, and the notes file is unchanged.
- **Proof.** Save each cdp output to the evidence folder, for example by appending it to `<evidence>/drops.txt`. Run `$V drive screenshot drag-before --full` before a drop if you need the picture. After `$V stop`, the attachments under `<evidence>/final/` are unchanged.

## Gotchas

- A drop within about 10 pt of the list's bottom edge scrolls the list while the drag waits there. On 2026-12-09 such a drop moved the card to the end of `## Done` instead of below the card under the point.
- A card moved far out of view is missing from `drive cards`, because the list builds rows lazily. Scroll it back with `drive scroll up` or `drive scroll down`.
- A capture or a move can leave the list scrolled, and the driver refuses a card out of view. Run `drive scroll up` first.
- The driver presses near the card's right edge at half height. On the picture-only card 2 that is right of the picture, on the card itself, which starts the same drag.
- A drag leaves its card selected. A later drag of a card in that selection carries the whole selection, so check `drive state` before a step that expects one card.
- On 2026-12-09 the first drag of a run, made while Chrome was in front, delivered nothing, and the same drag worked when repeated. On 2026-12-13 it delivered the first time. Check `window.drops.length` after each drag, and retry once before you call it a failure.
- A full-screen screenshot shows everything on screen. Close private windows first, or crop.
- Quit the throwaway Chrome by its pid, never by name. The owner's Chrome must stay untouched.
- Driven on 2026-12-13: picture, text, mixed, reorder, the selection a drag leaves, and a two-card drag. Drops into Finder were not driven.
