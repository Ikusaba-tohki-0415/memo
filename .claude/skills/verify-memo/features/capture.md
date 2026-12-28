# Capture a selection

A Shift double tap with text selected in another app saves that selection as a new card, with its formatting kept as Markdown. The card goes at the end of the section the panel aims at: the section of the card or heading clicked last, or the last section until one is clicked. Clearing the selection does not change it. The composer's placeholder names that section, as in `Add a note or a prompt (Verify)`. The panel then comes up without taking the keyboard, with the search cleared and the list scrolled to the new card, and a "Saved to <section>" notice shows at the pointer. MEMO restores the clipboard it borrowed for the copy and leaves the source app in front. A double tap with nothing selected shows a "Nothing selected" notice and saves nothing.

## Sub-features

- `capture-save` appends the selection as a new `- [ ]` card at the end of the target section.
- `capture-markdown` keeps headings (as bold), bold, italic, code, links, lists, and code blocks as Markdown.
- `capture-clipboard` puts the clipboard back as it was before the double tap.
- `capture-focus` leaves the source app in front with its selection intact, and shows the panel without the keyboard.
- `capture-empty` shows "Nothing selected" and writes nothing when nothing is selected.
- `capture-secure` refuses while secure input is on, for example while a password field is focused, with the notice "Capture is off while secure input is on".
- `capture-secret` refuses a copy marked as secret (`Not saved: marked as secret`).
- `capture-excluded` ignores the double tap in an app on Settings' "Never capture in" list. JetBrains IDEs and Android Studio are on it by default.
- `capture-ignored` does nothing, with no notice, while a MEMO window (the panel, the drawing window, or Ask) has the keyboard, or while Pause Capture in the menu bar icon menu is on.
- `capture-unsaved` shows "Kept in MEMO, not saved yet" instead of "Saved to …" when the notes file cannot be written. A selection over 50,000 characters is cut, with a closing *Truncated* line.

## How to get to it (user POV)

- Select text in any app (a browser, an editor, or Mail) and tap Shift twice quickly.
- Choose another capture modifier in Settings (Shift, Option, or Control), and double-tap that key instead.

## Driving it with memo-drive

Preconditions:

- Baseline launch and a passing `$V doctor`.
- A source app with a selection, owned by this run: a throwaway Chrome on `tests/probes/fixture.html` with a DevTools port, started as `start_chrome` in `tests/e2e/e2e-panel.sh` does. Keep its profile outside `build/verify-memo/run/`, which `stop` deletes: `open -na "Google Chrome" --args --user-data-dir=<scratch>/chrome --remote-debugging-port=9339 --no-first-run --no-default-browser-check --window-position=0,40 --window-size=720,640 --new-window "file://$PWD/tests/probes/fixture.html"`. It comes to the front.
- Select the page through DevTools, because memo-drive sends keys only to MEMO: `node tests/probes/cdp.mjs 9339 eval fixture.html "(() => { const s = getSelection(); s.selectAllChildren(document.body); return s.toString().length; })()"` prints the selection's length (217 on 2026-12-09).

- **Clipboard before.** Run `$V drive clipboard`, and note the text.
- **Capture.** With the fixture window in front and its text selected, tap Shift twice. Run `$V drive shift-double`. Its output prints the notes file line with more lines than the seed's 12 (29 on 2026-12-09).
- **Markdown kept.** Read `<run>/data/notes.md`. On a fresh seed, before any card is clicked, the new card is the last one under `## Done`. It holds `**Three things worth locking down**`, `**Bold part.**`, `*Italic part.*`, `` `config resolve --print` ``, a numbered and a bulleted list, and a plain code fence whose first line is `tool.toml`.
- **Focus and clipboard kept.** Run `$V drive state capture`. The front app is Google Chrome, the panel is shown, the focus is `none`, and the clipboard line is the text noted before.
- **Target section.** Show the panel, scroll it up (`$V drive scroll up 100`), click card 1, and hide the panel. Select the page again and run `$V drive shift-double`. The new card is the last one under `## Verify`, just above `## Done`. On 2026-12-13 it went there even though `state` showed `selected: none` after the click, because the click set the target.
- **Nothing selected.** Clear the selection with `node tests/probes/cdp.mjs 9339 eval fixture.html "(() => { getSelection().removeAllRanges(); return getSelection().toString(); })()"`, then run `$V drive shift-double`. The line count and hash do not change.
- **Proof.** Run `$V drive state captured` and `$V drive screenshot captured --full`. A full-screen capture shows other windows, so look at it before you share it. After `$V stop`, compare `<evidence>/final/notes.md` with `seed-notes.md`.
- **Cleanup.** Quit the throwaway Chrome by its pid (`pgrep -f -- "--user-data-dir=<scratch>/chrome"`), never by name.

## Gotchas

- Never run the double tap over the owner's own windows. The selection would be saved into the run's notes file, and the evidence would hold private text.
- The double tap has to be quick: each press under 0.25 s and a gap under 0.35 s (`Sources/MemoCore/DoubleTap.swift`). `shift-double` holds each tap 40 ms and starts the next 120 ms after the release.
- The owner's settings may set the capture modifier to another key. Read `captureModifier` with `defaults read io.github.ikusaba-tohki-0415.memo captureModifier`, and report a mismatch rather than changing it.
- Secure input (`$V doctor` checks it) blocks capture, with only a notice to show for it. Fix that before you blame MEMO.
- After a capture the panel is on screen without the keyboard, and the list is scrolled to the new card. `click card 1` is then refused as out of view until `drive scroll up`, and one 20-line scroll was not enough after three captures on 2026-12-13. `hide-panel` takes two chords there (see [Show the panel](./show-panel.md)).
- Hide the panel before a double tap that should capture. While the panel has the keyboard, the double tap is ignored and the line count does not change, which is not a capture failure.
- The "Nothing selected" notice lasts under a second. Check that the notes hash stayed the same, then read `memo.capture` in the [event log](../SKILL.md#cleanup). An empty selection gives `skipped` with reason `nothing_selected`. A double tap while the panel has the keyboard leaves the same hash and gives `in_memo`.
- Driven on 2026-12-13: capture, Markdown, clipboard, focus, target section, and nothing selected. Secure input, secret copies, and excluded apps were written from source (`Sources/Memo/AppController.swift`, `Sources/MemoCore/CaptureRules.swift`). `tests/probes/concealed-source.swift` copies with the secret marker, for a run that wants to drive `capture-secret`.
