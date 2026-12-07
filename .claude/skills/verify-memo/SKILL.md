---
name: verify-memo
description: Drive the real MEMO app (the macOS floating notes panel in this repo) the way a person does, with Shift chords, clicks, context menus, keys, and paste, and capture screenshots, accessibility state, and notes-file side effects as proof. Use it to confirm that a change to the panel, cards, attachment tiles, capture, drawing, or drag works on screen, or to reproduce a UI bug. It covers macOS only and needs a signed build/MEMO.app with its own Accessibility grant.
---

# Verify MEMO on screen

MEMO is an accessory app (no Dock icon) that shows a floating panel when both Shift keys go down together. This skill starts one throwaway MEMO on a seeded notes file, drives it through accessibility and synthetic input, and keeps the proof in an evidence folder that outlives the run. Every step is a call to one script from the repository root.

```sh
V=.claude/skills/verify-memo/scripts/verify.sh
```

In Claude Code in this repo, run every `$V` call that starts MEMO or sends input (`launch`, `drive`, `stop`) with `run_in_background: true` and wait for it, as the repo hook asks of on-screen scripts. Chain several `drive` steps in one call to save round trips. Never `pkill` or `killall` MEMO, because the owner's copy has the same name.

## Launch

```sh
$V launch                 # build/MEMO.app; rebuilt with scripts/bundle.sh when Sources is newer
$V launch path/to/MEMO.app
```

In order, `launch` does the following.

1. It refuses while another test MEMO runs, meaning one started with `MEMO_NOTES_PATH`.
2. It quits the owner's MEMO, the one started without `MEMO_NOTES_PATH`, with SIGTERM so that it saves. It writes that app's path to `build/verify-memo/run/owner-apps` so `stop` can reopen it.
3. It keeps MEMO's settings (`memo_settings_save` in `scripts/launch-memo.sh`) and every item of the clipboard.
4. It seeds `build/verify-memo/run/data/notes.md` with four cards and four attachments, which `features/README.md` lists.
5. It starts the app through LaunchServices (`memo_launch`), so the app runs on its own Accessibility grant and not the terminal's.
6. It waits for the key tap line (`memo_require_own_trust`) and for MEMO to answer accessibility.

Ready means the last lines read `READY: MEMO <pid> from <app>`, `notes: …`, and `evidence: …`, with exit 0. Any failure undoes everything: it stops the run's MEMO, puts settings and the clipboard back, and reopens the owner's MEMO.

## Doctor

```sh
$V doctor
```

Doctor is read only and exits 1 if any line is `FAIL`. With a run active, it checks the following. The pid is this run's MEMO on this run's notes file. LaunchServices started it. It runs the expected app. Its key tap is under its own grant. No other MEMO runs. The build is not older than `Sources`. Secure input is off. It answers accessibility. The evidence folder exists. With no run active, it runs `scripts/doctor.sh`, which answers whether a run can start on this Mac (signing, grant history, rival MEMOs, secure input, screen lock, and keyboard layout). Run it first, and again whenever a drive step fails oddly.

## Drive

`$V drive <command>` runs one command of the compiled driver `scripts/memo-drive.swift`, built to `build/verify-memo/memo-drive` on first use. Each call is independent. The run's state (MEMO pid, notes path, evidence folder, and the clipboard's change count) comes from `build/verify-memo/run/state.env` and files beside it, so calls compose across shells. Cards and tiles are numbered from 1, top to bottom.

| Command | What it does |
| --- | --- |
| `drive show-panel` / `drive hide-panel` | Press both Shifts unless the panel is already in that state, then print its frame |
| `drive shifts` / `drive cmd-shifts` / `drive shift-double` | Send the raw chords: both Shifts, Command with both Shifts (drawing), and a Shift double tap (capture) |
| `drive cards` | List each card: `[selected]`, `[done]`, tile count, frame, and spoken label |
| `drive tiles` | List each attachment tile (`#attachment`): its card, or the composer, plus frame and label |
| `drive tree [NAME]` | Dump MEMO's windows and any open menu (role, `#identifier`, label, `[selected]`, `[focused]`, and frame) |
| `drive state [NAME]` | Print the front app, panel, drawing window, focus (`list`, `search`, `composer "…"`, or `note editor "…"`), selected cards, open menu, clipboard, and notes file lines and hash |
| `drive click\|right-click\|double-click TARGET` | Use the real pointer on `card N`, `tile N`, `composer`, or `X,Y`. A point MEMO does not own is refused |
| `drive menu` | List the open context menu's items. A disabled item shows in parentheses |
| `drive press-menu TITLE` / `drive close-menu` | Press an open menu item by title (`press-menu Copy Full Path`), or dismiss the menu |
| `drive press ID` | Press any element by accessibility identifier, such as `save` or `copy-and-save` in the drawing window |
| `drive key NAME [cmd] [shift] [opt] [ctrl]` | Send a key to MEMO only: `return`, `escape`, `delete`, `tab`, `space`, the arrows, or one character (`key a cmd`) |
| `drive type TEXT` / `drive paste [TEXT]` | Type into MEMO's focused field, or press Command-V. A TEXT argument replaces the clipboard first |
| `drive drag card N X,Y` | Press on card N and drag it to a screen point, inside or outside the panel |
| `drive draw` | Draw one stroke across the open drawing canvas (`#drawing-canvas`) |
| `drive screenshot NAME [--full]` | Save the bounding box of MEMO's windows, or the whole screen, to `<evidence>/shots/NN-NAME.png` |
| `drive clipboard` | Print the clipboard's text, or its types when it holds no text |

Stable handles: done circles `#circle` and `#checkmark.circle.fill`, which the driver uses to find cards; tiles `#attachment`; the composer's `#attach-files` button; drawing `#drawing-canvas`, `#save`, `#copy-and-save`, `#tool-<name>`, and `#color-<name>`. Menu items are matched by title. Prefer these over coordinates. When you need a point (a card's text, a done circle), read it from `drive tree` in the same state.

Feature recipes live in [features/README.md](features/README.md). Start there, then open the feature's file.

## Evidence

Everything lands in `build/verify-memo/evidence/<YYYYmmdd-HHMMSS>/`, and `build/verify-memo/last` links to the newest run. `$V evidence` prints the folder.

- `run.txt` records the app and its signer, the commit, the pid, and the notes path. `seed-notes.md` is the notes file as seeded.
- `drive.log` holds every drive command with its time, exit code, and output, which is the record of each action.
- `NN-state-NAME.txt`, `NN-tree-NAME.txt`, and `shots/NN-NAME.png` come from `state NAME`, `tree NAME`, and `screenshot NAME`, numbered in the order they were made.
- `final/notes.md`, `final/attachments/`, and `memo.log` are copied by `stop`: the notes file and attachments as MEMO left them, and MEMO's stderr.

A proof drives the real user path: synthetic Shift chords, real pointer clicks, and real menu items. It never uses MEMO's internal setters or `--selfcheck`. Capture the state before and after each action, not only the last screen. Check side effects alongside the pixels: notes file lines and hash in `state`, `final/notes.md` against `seed-notes.md`, and the clipboard line. A screenshot covers MEMO's windows only, and `--full` shows the whole screen, so look at a `--full` shot before sharing it.

## Cleanup

```sh
$V stop
```

`stop` works in this order.

1. It copies the final notes, attachments, and log into the evidence folder.
2. It stops only the run's pid, after checking that pid still carries this run's `MEMO_NOTES_PATH`. It uses SIGTERM, then SIGKILL after 5 s.
3. It puts MEMO's settings back exactly.
4. It puts the clipboard back, unless the clipboard changed outside the run after the last drive command. Then it leaves the newer clipboard alone and says so.
5. It reopens the owner's MEMO and deletes `build/verify-memo/run/`.

It never deletes the evidence. If anything was not put back, it keeps `run/` and names what to do. It is idempotent: with no run, it says `nothing to stop`. Run it after every failed attempt too. A later `launch` refuses while `run/` exists.

## Helpers

- `scripts/verify.sh` handles `launch [APP]`, `doctor`, `drive CMD …`, `stop`, and `evidence`. Its header lists the same.
- `scripts/memo-drive.swift` is the driver. `swiftc -O` builds it, and `verify.sh` does that for you. `build/verify-memo/memo-drive --help` prints its commands. Two commands run without a MEMO, and `launch` and `stop` use them: `memo-drive seed DIR` and `memo-drive clipboard save|restore FILE`.
- The repo's own on-screen suites, `tests/e2e/e2e-panel.sh` and `tests/e2e/e2e-capture.sh`, assert scripted scenarios. This skill is for exploring and proving one change by hand. Use those suites for regression.

## Known limits

- The run shares the Mac's keyboard and pointer with whoever is using it. A key held or typed during a chord cancels it: on 2026-12-07 one proving run's both-Shifts chord never reached MEMO's tap while the Mac was in use. `show-panel` retries once. Each chord MEMO takes shows as `gesture bothShifts` in `log show --predicate 'subsystem == "io.github.ikusaba-tohki-0415.memo"'`. Ask for hands off the keyboard while a run drives it, and stop the journey at the first `FAIL`.
- One MEMO at a time. Every MEMO's key tap hears the synthetic Shift chords, so `launch` quits the owner's copy and refuses to start beside another test run.
- The run uses the owner's settings (capture modifier, panel shortcut, and `showDone`) and restores them afterwards. A setting that changes a recipe is reported, not edited.
- `drive type` goes through the active input method. With a Japanese input source on, it may compose instead of typing, so use `drive paste TEXT` for text.
- Proven on 2026-12-07 on the owner's Mac (macOS 26, signed build, own grant) by the attachment-tiles recipe. The other feature files were written from source and the e2e suites, and have not been driven through this skill yet.

To keep the feature map honest as the app changes, use `/pstack:maintain-verification-skill`.
