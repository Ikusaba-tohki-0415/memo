# Capture a selection

A Shift double tap with text selected in another app saves that selection as a new card, with its formatting kept as Markdown. MEMO restores the clipboard it borrowed for the copy and leaves the keyboard focus in the source app. A double tap with nothing selected shows a "nothing selected" notice and saves nothing.

## Sub-features

- `capture-save` appends the selection as a new card in the notes file.
- `capture-markdown` keeps bold, italic, code, links, lists, and code blocks as Markdown.
- `capture-clipboard` puts the clipboard back as it was before the double tap.
- `capture-focus` leaves the source app in front with its selection intact.
- `capture-empty` shows a notice and writes nothing when nothing is selected.
- `capture-secure` refuses while secure input is on, for example while a password field is focused.

## How to get to it (user POV)

- Select text in any app (a browser, an editor, or Mail) and tap Shift twice quickly.
- Choose another capture modifier in Settings, and double-tap that key instead.

## Driving it with memo-drive

Preconditions:

- Baseline launch and a passing `$V doctor`.
- A source app with a selection, owned by this run. Use a throwaway Chrome profile on `tests/probes/fixture.html`, the way `tests/e2e/e2e-capture.sh` does: `open -na "Google Chrome" --args --user-data-dir=<run>/chrome --no-first-run --new-window "file://$PWD/tests/probes/fixture.html"`. Select the page with Command-A in that window. memo-drive sends keys only to MEMO, so select by hand or through Chrome's DevTools port (`tests/probes/cdp.mjs`).

- **Capture.** With the fixture window in front and its text selected, tap Shift twice. Run `$V drive shift-double`. Its output prints the notes file line with more lines than the seed's 12 lines.
- **Markdown kept.** Read `<run>/data/notes.md`. The new card holds `**Bold part.**`, `*Italic part.*`, `` `config resolve --print` ``, and the fenced `tool.toml` block.
- **Clipboard kept.** Run `$V drive clipboard` before and after the double tap. Both print the same text.
- **Focus kept.** Run `$V drive state capture`. The front app is Google Chrome, not MEMO.
- **Nothing selected.** Click an empty part of the page, then run `$V drive shift-double`. The notes hash in `$V drive state` does not change.
- **Proof.** Run `$V drive state captured` and `$V drive screenshot captured --full`. A full-screen capture shows other windows, so look at it before you share it. After `$V stop`, compare `<evidence>/final/notes.md` with `seed-notes.md`.
- **Cleanup.** Quit the throwaway Chrome by its pid (`pgrep -f -- "--user-data-dir=<run>/chrome"`), never by name.

## Gotchas

- Never run the double tap over the owner's own windows. The selection would be saved into the run's notes file, and the evidence would hold private text.
- The double tap has to be quick: each tap under 0.25 s and a gap under 0.35 s (`Sources/MemoCore/DoubleTap.swift`). `shift-double` taps 40 ms down and 80 ms apart.
- The owner's settings may set the capture modifier to another key. Read `captureModifier` with `defaults read`, and report a mismatch rather than changing it.
- Secure input (`$V doctor` checks it) blocks capture silently from the user's side. Fix that before you blame MEMO.
- This recipe was written from source and `tests/e2e/e2e-capture.sh`. It has not been driven through this skill yet.
