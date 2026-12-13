# Show the panel

Pressing both Shift keys together shows MEMO's floating panel over any app and focuses its composer. Pressing them again hides it and gives the keyboard back to the app that was in front. The panel lists the notes file's sections and cards, with a search field at the top and the composer at the bottom. A click selects a card, and a double click on it opens the note editor inside the card.

## Sub-features

- `panel-toggle` shows the panel with both Shifts, and the same chord hides it. If the panel is on screen without the keyboard, the chord gives it the keyboard instead.
- `panel-hotkey` toggles it with the panel shortcut set in Settings (Control-Option-M by default).
- `panel-focus` puts the keyboard in the composer when the panel opens.
- `panel-cards` shows one card per note under its section heading, with a done circle on each.
- `card-select` selects a card on click. Command-click and Shift-click add to the selection.
- `card-keys` moves the selection with the up and down arrows while the list has the keyboard. Space toggles done, Return edits, Command-F goes to search, and Escape hides the panel.
- `card-edit` opens the note editor on a double click anywhere on the card. Escape or Return saves the edit and leaves it.
- `card-done` toggles done with the card's circle. The card writes `- [x]` and stays where it is.

## How to get to it (user POV)

- Press left and right Shift together, in any app.
- Press the panel shortcut from Settings.
- Choose Show Panel in MEMO's menu bar icon menu. The menu also holds the capture status, Pause Capture, New Drawing, Ask…, Show Notes File in Finder, Show Attachments in Finder, Settings…, and Quit MEMO.

## Driving it with memo-drive

Preconditions:

- Baseline launch and a passing `$V doctor`.

- **Show.** Press both Shifts. Run `$V drive show-panel`. It prints `panel: shown @x,y wxh; front app: …`. `$V drive state shown` reads `focus: composer ""` and `cards: 4, tiles: 4`.
- **List cards.** Run `$V drive cards`. It prints cards 1 to 4 with their spoken labels, card 4 marked `[done]`.
- **Select.** Click a card. Run `$V drive click card 3` and `$V drive state selected`. The state reads `selected: card 3` and `focus: list`.
- **Arrow keys.** Run `$V drive key down`, then `$V drive state`. The selection moves to the next card.
- **Edit.** Double-click card 1. Run `$V drive double-click card 1`. Its output reads `focus: note editor "Plain text card for verify-memo"`. Run `$V drive key escape` to leave the editor. The focus line then reads `list`.
- **Done circle.** Press card 1's circle. Run `$V drive press circle`, which presses the first card's `#circle`. The notes hash in `$V drive state` changes, and `<run>/data/notes.md` has `- [x] Plain text card for verify-memo` in its old place.
- **Hide.** Press both Shifts again. Run `$V drive hide-panel`. It prints `panel: hidden`, and the front app is the one that was in front before.
- **Proof.** Take `$V drive screenshot shown` while the panel is up, and save `$V drive state` at each step.

## Gotchas

- The panel does not take the front app at once. Right after `show-panel`, `front app` was still the earlier app (Chrome, T3 Code) on 2026-12-09, while the composer was already focused.
- Escape with the list focused hides the panel. Send `key escape` to leave the editor only while `state` shows `note editor`.
- The run uses the owner's settings, saved and restored by `launch` and `stop`. A custom capture modifier, panel shortcut, or `showDone` off changes what this recipe sees. Report that instead of editing settings.
- Card 4 is below the visible list at the owner's panel size, and the driver refuses to click it. Run `$V drive scroll down` first.
- `drive shifts` sends the raw chord whatever the panel's state. `show-panel` and `hide-panel` press it only when needed.
- The menu bar icon and the panel shortcut were not driven on 2026-12-09. memo-drive has no command for the status item, and the shortcut is the owner's setting.
