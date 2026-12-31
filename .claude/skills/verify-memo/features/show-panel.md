# Show the panel

Pressing both Shift keys together shows MEMO's floating panel over any app and focuses its composer. Pressing them again hides it and gives the keyboard back to the app that was in front. The panel lists the notes file's sections and cards, with a search field at the top and the composer at the bottom. A click selects a card, and a double click on it opens the note editor inside the card.

## Sub-features

- `panel-toggle` shows the panel with both Shifts, and the same chord hides it. If the panel is on screen without the keyboard, the chord gives it the keyboard instead.
- `panel-hotkey` toggles it with the panel shortcut set in Settings (Control-Option-M by default).
- `panel-focus` puts the keyboard in the composer when the panel opens.
- `panel-cards` shows one card per note under its section heading, with a done circle on each.
- `card-select` selects a card on click. Command-click adds a card to the selection or takes it out, and Shift-click selects the range from the last click. Shift with the up and down arrows extends the selection too.
- `card-keys` moves the selection with the up and down arrows while the list has the keyboard. Space toggles done, Return edits, Command-F goes to search, and Escape hides the panel. Escape in the composer or in search moves the keyboard to the list instead.
- `card-edit` opens the note editor on a double click anywhere on the card except an attachment tile, which takes the double click and opens nothing. Escape or Return saves the edit and leaves it.
- `card-done` toggles done with the card's circle. The card writes `- [x]` and stays where it is.
- `panel-display-hop` moves the panel to the next display with Control-Command-M, in any focus, at the same distances from the same corner. Displays count left to right and wrap. With one display the panel stays and the HUD says "No other display".

## How to get to it (user POV)

- Press left and right Shift together, in any app.
- Press the panel shortcut from Settings.
- Open MEMO.app again while it runs, which shows the panel. Command-W hides it.
- Choose Show Panel in MEMO's menu bar icon menu. The menu also holds the capture status, Pause Capture, New Drawing, Ask…, Show Notes File in Finder, Show Attachments in Finder, Settings…, and Quit MEMO.

## Driving it with memo-drive

Preconditions:

- Baseline launch and a passing `$V doctor`.

- **Show.** Press both Shifts. Run `$V drive show-panel`. It prints `panel: shown @x,y wxh; front app: …`. `$V drive state shown` reads `focus: composer ""` and `cards: 4, tiles: 4`.
- **List cards.** Run `$V drive cards`. It prints cards 1 to 4 with their spoken labels, card 4 marked `[done]`.
- **Select.** Click a card. Run `$V drive click card 3` and `$V drive state selected`. The state reads `selected: card 3` and `focus: list`.
- **Arrow keys.** Run `$V drive key up`, then `$V drive state`. The selection moves to card 2. `key down` from card 3 would select card 4 and scroll the list, so that card 1 could be out of view for the next step.
- **Edit.** Double-click card 1. Run `$V drive double-click card 1`. Its output reads `focus: note editor "Plain text card for verify-memo"`. Run `$V drive key escape` to leave the editor. The focus line then reads `list`.
- **Done circle.** Press card 1's circle. Run `$V drive press circle`, which presses the first card's `#circle`. The notes hash in `$V drive state` changes, and `<run>/data/notes.md` has `- [x] Plain text card for verify-memo` in its old place.
- **Next display.** Press Control-Command-M. Run `$V drive key m cmd ctrl`, then `$V drive state`, and compare its `panel: shown @…` line with the one before. With two displays the panel is on the other one, at the same distances from the same corner. With one, the line is unchanged and the HUD shows `No other display`.
- **Hide.** Press both Shifts again. Run `$V drive hide-panel`. It prints `panel: hidden`, and the front app is the one that was in front before.
- **Proof.** Take `$V drive screenshot shown` while the panel is up, and save `$V drive state` at each step.

## Gotchas

- The panel does not take the front app at once. Right after `show-panel`, `front app` was still the earlier app (Chrome, T3 Code) on 2026-12-09, while the composer was already focused.
- Escape with the list focused hides the panel. Send `key escape` to leave the editor only while `state` shows `note editor`. Right after `show-panel` the keyboard is in the composer, so the first Escape moves it to the list and only the second hides the panel.
- The run uses the owner's settings, saved and restored by `launch` and `stop`. A custom capture modifier, panel shortcut, or `showDone` off changes what this recipe sees. Report that instead of editing settings.
- Card 4 is below the visible list at the owner's panel size, and the driver refuses to click it. Run `$V drive scroll down` first.
- After a capture, or after a drawing saved over another app, the panel is on screen without the keyboard: `state` shows `focus: none` and the other app in front. A click on a card there selected it on 2026-12-13 but left `focus: none`. The first both-Shifts chord gives the panel the keyboard, and only the second hides it; `hide-panel` presses twice and says so.
- `drive shifts` sends the raw chord whatever the panel's state. `show-panel` and `hide-panel` press it only when needed.
- Driven on 2026-12-13: show, list, select, arrow keys, edit, Space and the done circle, both Escapes, and hide. memo-drive clicks carry no modifiers, so Command-click and Shift-click were not driven. The menu bar icon and the panel shortcut were not driven either: memo-drive has no command for the status item, and the shortcut is the owner's setting.
- memo-drive cannot add a display. On a Mac with one display only the `No other display` path can be driven; the move itself needs a second display, or `MEMO --selfcheck`, which gives the panel made-up displays.
