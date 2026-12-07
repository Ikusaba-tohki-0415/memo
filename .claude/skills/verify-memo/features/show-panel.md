# Show the panel

Pressing both Shift keys together shows MEMO's floating panel over any app and focuses its composer. Pressing them again hides it. The panel lists the notes file's sections and cards, with a search field at the top and the composer at the bottom. A click selects a card, and a double click on its text opens the note editor.

## Sub-features

- `panel-toggle` shows the panel with both Shifts, and the same chord hides it.
- `panel-hotkey` toggles it with the panel shortcut set in Settings (Control-Option-M by default).
- `panel-focus` puts the keyboard in the composer when the panel opens.
- `panel-cards` shows one card per note under its section heading, with a done circle on each.
- `card-select` selects a card on click.
- `card-edit` opens the note editor on a double click of the card's text.
- `card-done` toggles done with the card's circle.

## How to get to it (user POV)

- Press left and right Shift together, in any app.
- Press the panel shortcut from Settings.
- Choose MEMO's menu bar icon. Its menu shows capture status and settings, and does not open the panel.

## Driving it with memo-drive

Preconditions:

- Baseline launch and a passing `$V doctor`.

- **Show.** Press both Shifts. Run `$V drive show-panel`. It prints `panel: shown @x,y wxh`. `$V drive state shown` reads `focus: composer ""` and `cards: 4`.
- **List cards.** Run `$V drive cards`. It prints cards 1 to 4 with their spoken labels, card 4 marked `[done]`.
- **Select.** Click a card. Run `$V drive click card 1` and `$V drive state selected`. The state reads `selected: card 1` and `focus: list`.
- **Edit.** Double-click card 1's text, at the point `$V drive tree` gives for its `AXStaticText`. Run `$V drive double-click X,Y`. The focus line reads `note editor "Plain text card for verify-memo"`. Press `$V drive key escape` to leave the editor.
- **Done circle.** Click card 1's `#circle` at the point from `drive tree`. Run `$V drive click X,Y`. After a moment, `<run>/data/notes.md` has `- [x] Plain text card for verify-memo`.
- **Hide.** Press both Shifts again. Run `$V drive hide-panel`. It prints `panel: hidden`, and the front app is the one that was in front before.
- **Proof.** Take `$V drive screenshot shown` while the panel is up, and save `$V drive state` at each step.

## Gotchas

- The panel does not take the front app until it is used. Right after `show-panel`, `front app` can still be the terminal while the composer is focused.
- The run uses the owner's settings, saved and restored by `launch` and `stop`. A custom capture modifier, panel shortcut, or `showDone` off changes what this recipe sees. Report that instead of editing settings.
- Card 4 is below the visible list on a 500 pt panel, and the driver refuses to click it. Scroll the list, or resize the panel by hand, before driving it.
- `drive shifts` sends the raw chord whatever the panel's state. `show-panel` and `hide-panel` press it only when needed.
