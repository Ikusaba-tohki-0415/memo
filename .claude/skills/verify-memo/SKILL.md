---
name: verify-memo
description: Drive the real MEMO app (the macOS floating notes panel in this repo) the way a person does, with Shift and Command chords, clicks, context menus, keys, and paste, and capture screenshots, accessibility state, and notes-file side effects as proof. Use it to confirm that a change to the panel, cards, attachment tiles, capture, drawing, drag, or the Ask panel works on screen, or to reproduce a UI bug. It covers macOS only and needs a signed build/MEMO.app with its own Accessibility grant.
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
$V launch --drag-fixtures # the drag bench's notes instead of the four-card seed
$V launch --drag-board    # the drag bench's 80-note board, the size of a real one
```

In order, `launch` does the following.

1. It refuses while another test MEMO runs, meaning one started with `MEMO_NOTES_PATH`.
2. It quits the owner's MEMO, the one started without `MEMO_NOTES_PATH`, with SIGTERM so that it saves. It writes that app's path to `build/verify-memo/run/owner-apps` so `stop` can reopen it.
3. It keeps MEMO's settings (`memo_settings_save` in `scripts/launch-memo.sh`) and every item of the clipboard.
4. It seeds `build/verify-memo/run/data/notes.md` with four cards and four attachments, which `features/README.md` lists.
5. It starts the app through LaunchServices (`memo_launch`), so the app runs on its own Accessibility grant and not the terminal's.
6. It waits for the key tap line (`memo_require_own_trust`) and for MEMO to answer accessibility.

A card drag's file copies go to `build/verify-memo/run/drag-tmp` (`MEMO_DRAG_DIR`), not to the temporary folder the owner's MEMO sweeps.

`memo_launch` starts MEMO under `env -i` (`memo_open`), so MEMO never gets the shell's environment, only its own variables: `MEMO_NOTES_PATH`, `MEMO_DRAG_DIR`, and `MEMO_GEMINI_URL` and `MEMO_GEMINI_KEY` when they are set in front of `$V launch`, which point Ask at a fake Gemini ([features/ask.md](features/ask.md)). Without them, MEMO gets a blank key and never reads the owner's. A `MEMO_GEMINI_KEYCHAIN_SERVICE` set in the shell replaces `MEMO_GEMINI_KEY`, so unset it for a run.

Ready means the last lines read `READY: MEMO <pid> from <app>`, `notes: …`, and `evidence: …`, with exit 0. Any failure undoes everything: it stops the run's MEMO, puts settings and the clipboard back, and reopens the owner's MEMO.

## Doctor

```sh
$V doctor
```

Doctor is read only and exits 1 if any line is `FAIL`. With a run active, it checks the following. The pid is this run's MEMO on this run's notes file. LaunchServices started it. It runs the expected app. Its key tap is under its own grant. No other MEMO runs. The build is not older than `Sources`. Secure input is off. It answers accessibility. The evidence folder exists. With no run active, it runs `scripts/doctor.sh`, which answers whether a run can start on this Mac (signing, grant history, rival MEMOs, secure input, screen lock, and keyboard layout). Run it first, and again whenever a drive step fails oddly. Before a launch it lists the owner's MEMO, the one started without `MEMO_NOTES_PATH`, as `FAIL no MEMO is running (pid …)`. `launch` quits that one itself, so only a test MEMO left running blocks a launch.

## Drive

`$V drive <command>` runs one command of the compiled driver `scripts/memo-drive.swift`, built to `build/verify-memo/memo-drive` on first use. Each call is independent. The run's state (MEMO pid, notes path, evidence folder, and the clipboard's change count) comes from `build/verify-memo/run/state.env` and files beside it, so calls compose across shells. Cards and tiles are numbered from 1, top to bottom.

| Command | What it does |
| --- | --- |
| `drive show-panel` / `drive hide-panel` | Press both Shifts unless the panel is already in that state, then print its frame. A panel on screen without the keyboard (after a capture or a drawing saved over another app) takes the keyboard on the first chord, so `hide-panel` presses twice there |
| `drive shifts` / `drive cmd-shifts` / `drive shift-double` / `drive cmd-double` | Send the raw chords: both Shifts, Command with both Shifts (drawing), a Shift double tap (capture), and a Command double tap (Ask) |
| `drive cards` | List each card: `[selected]`, `[done]`, tile count, frame, and spoken label |
| `drive tiles` | List each attachment tile (`#attachment`): its card, or the composer, plus frame and label |
| `drive tree [NAME]` | Dump MEMO's windows and any open menu (role, `#identifier`, label, `[selected]`, `[focused]`, and frame) |
| `drive state [NAME]` | Print the front app, panel, drawing window, Ask window, focus (`list`, `search`, `composer "…"`, `note editor "…"`, or `ask composer "…"`), selected cards, open menu, clipboard, and notes file lines and hash |
| `drive click\|right-click\|double-click TARGET` | Use the real pointer on `card N` (near its right edge at half height), `tile N` (its middle), `composer`, or `X,Y`. Only the part of a card or tile that shows in the list is used. A point MEMO does not own is refused |
| `drive scroll up\|down [LINES]` | Scroll the notes list, 20 lines (about 200 pt) by default, and print the cards |
| `drive menu` | List the open context menu's items. A disabled item shows in parentheses |
| `drive press-menu TITLE` / `drive close-menu` | Press an open menu item by title (`press-menu Copy Full Path`), or dismiss the menu |
| `drive press ID` | Press any element by accessibility identifier, such as `save` or `copy-and-save` in the drawing window |
| `drive key NAME [cmd] [shift] [opt] [ctrl]` | Send a key to MEMO only: `return`, `escape`, `delete`, `tab`, `space`, the arrows, or one character (`key a cmd`) |
| `drive type TEXT` / `drive paste [TEXT]` | Type into MEMO's focused field, or press Command-V. A TEXT argument replaces the clipboard first |
| `drive drag card N X,Y` | Press on card N and drag it to a screen point, inside or outside the panel |
| `drive draw` | Draw one stroke across the open drawing canvas (`#drawing-canvas`) |
| `drive screenshot NAME [--full]` | Save the bounding box of MEMO's windows, or the whole screen, to `<evidence>/shots/NN-NAME.png` |
| `drive clipboard` | Print the clipboard's text, or its types when it holds no text |

Stable handles: done circles `#circle` and `#checkmark.circle.fill`, which the driver uses to find cards; tiles `#attachment`; the composer's `#attach-files` button; drawing `#drawing-window`, `#drawing-canvas`, `#save`, `#copy-and-save`, `#tool-<name>`, `#undo`, `#redo`, and `#color-dot`, which opens the popover that holds `#color-<name>`; Ask `#ask-panel`, `#ask-composer`, `#ask-quote`, `#ask-new`, `#ask-close`, `#ask-retry`, and `#ask-open-settings`. `drive press circle` presses the first card's done circle. Menu items are matched by title. Prefer these over coordinates. When you need a point (a card's text, a done circle), read it from `drive tree` in the same state.

Feature recipes live in [features/README.md](features/README.md). Start there, then open the feature's file.

## Drag bench

```sh
$V launch --drag-fixtures
$V drag-bench --n 20                       # every case, profile and source; options in features/drag-bench.md
$V drag-bench --sources control --n 20     # the control alone
$V drag-bench --n 3 --frames               # also record the drag image on screen, to check R1 and R2
$V mouselog build/mouse/me.jsonl           # record your drags, Control-C to end
$V drag-bench --mouselog build/mouse/me.jsonl --only-profiles mouselog   # replay only them
$V stop
```

`drag-bench` plays timed card drags with real mouse events onto `tests/probes/drop-record.html` in a throwaway Chrome beside the panel, from MEMO and from a control source that is not MEMO, and classes every trial from the page's record and MEMO's drag signposts on one clock. It also times how soon the drag image comes up (R1) and how closely it follows the pointer (R2). [features/drag-bench.md](features/drag-bench.md) holds the recipe, the speed profiles, the clock alignment and the classes. Run it with `run_in_background: true`, like every on-screen call. It waits while a person uses the mouse or keyboard and replaces any trial they touched. Its evidence is a `bench-<time>/` folder inside the run's evidence folder.

## Evidence

Everything lands in `build/verify-memo/evidence/<YYYYmmdd-HHMMSS>/`, and `build/verify-memo/last` links to the newest run. `$V evidence` prints the folder.

- `run.txt` records the app and its signer, the commit, the pid, and the notes path. `seed-notes.md` is the notes file as seeded.
- `drive.log` holds every drive command with its time, exit code, and output, which is the record of each action.
- `NN-state-NAME.txt`, `NN-tree-NAME.txt`, and `shots/NN-NAME.png` come from `state NAME`, `tree NAME`, and `screenshot NAME`, numbered in the order they were made.
- `final/notes.md`, `final/attachments/`, and `memo.log` are copied by `stop`: the notes file and attachments as MEMO left them, and MEMO's stderr.
- `final/logs/` holds MEMO's [event log](../memo-events/SKILL.md). During a run, read `build/verify-memo/run/data/logs`.

A proof drives the real user path: synthetic Shift chords, real pointer clicks, and real menu items. It never uses MEMO's internal setters or `--selfcheck`. Capture the state before and after each action, not only the last screen. Check side effects alongside the pixels: notes file lines and hash in `state`, `final/notes.md` against `seed-notes.md`, and the clipboard line. A screenshot covers MEMO's windows only, and `--full` shows the whole screen, so look at a `--full` shot before sharing it.

## Cleanup

```sh
$V stop
```

To check the saved events after `stop`, run these commands from the repository root.

```sh
logs="$($V evidence)/final/logs"
scripts/memo-events.py --dir "$logs" sessions
scripts/memo-events.py --dir "$logs" check
scripts/memo-events.py --dir "$logs" sql "SELECT seq, event, outcome, reason, error_type, trace_id FROM events WHERE event LIKE 'memo.ask.%' OR event IN ('memo.capture', 'memo.selection.copy') ORDER BY seq"
```

Look for an `ended` session with no lost events. The `check` command reports failed operations even if a later attempt succeeded. When a recipe induces failures, inspect them first, then run `check --allow-failures` on the same directory to check log integrity.

`stop` works in this order.

1. It copies the final notes, attachments, and log into the evidence folder.
2. It stops only the run's pid, after checking that pid still carries this run's `MEMO_NOTES_PATH`. It uses SIGTERM, then SIGKILL after 5 s. It copies the event log again to include `session.end` when MEMO quits normally.
3. It puts MEMO's settings back exactly.
4. It puts the clipboard back, unless the clipboard changed outside the run after the last drive command. Then it leaves the newer clipboard alone and says so.
5. It reopens the owner's MEMO and deletes `build/verify-memo/run/`.

It never deletes the evidence. If anything was not put back, it keeps `run/` and names what to do. It is idempotent: with no run, it says `nothing to stop`. Run it after every failed attempt too. A later `launch` refuses while `run/` exists.

## Helpers

- `scripts/verify.sh` handles `launch [--drag-fixtures|--drag-board] [APP]`, `doctor`, `drive CMD …`, `drag-bench …`, `mouselog FILE`, `stop`, and `evidence`. Its header lists the same.
- `scripts/drag-bench.swift`, `scripts/drag-bench.py`, `scripts/drag-fixtures.swift`, `scripts/drag-speeds.json` and `scripts/mouselog.swift` are the drag bench's driver and control source, analysis, notes, speed profiles and recorder. `verify.sh` builds the Swift ones into `build/verify-memo/`.
- `scripts/memo-drive.swift` is the driver. `swiftc -O` builds it, and `verify.sh` does that for you. `build/verify-memo/memo-drive --help` prints its commands. Two commands run without a MEMO, and `launch` and `stop` use them: `memo-drive seed DIR` and `memo-drive clipboard save|restore FILE`.
- The repo's own on-screen suites, `tests/e2e/e2e-panel.sh` and `tests/e2e/e2e-capture.sh`, assert scripted scenarios. This skill is for exploring and proving one change by hand. Use those suites for regression.

## Known limits

- The run shares the Mac's keyboard and pointer with whoever is using it. A key held or typed during a chord cancels it: on 2026-12-07 one proving run's both-Shifts chord never reached MEMO's tap while the Mac was in use. `show-panel` retries once. Each chord MEMO takes shows as `gesture bothShifts` in `log show --predicate 'subsystem == "io.github.ikusaba-tohki-0415.memo"'`. Ask for hands off the keyboard while a run drives it, and stop the journey at the first `FAIL`.
- One MEMO at a time. Every MEMO's key tap hears the synthetic Shift chords, so `launch` quits the owner's copy and refuses to start beside another test run.
- The run uses the owner's settings (capture modifier, panel shortcut, and `showDone`) and restores them afterwards. A setting that changes a recipe is reported, not edited.
- The notes list builds its rows lazily. A card scrolled far out of view is missing from `drive cards`, `drive tiles`, and `drive tree`, and a click on a card scrolled out of view is refused. Run `drive scroll up` or `drive scroll down` first.
- Escape with the list focused hides the panel, and later steps then fail with `the panel is not on screen`. Leave a note editor with Escape only after `drive state` shows `note editor`.
- `drive type` goes through the active input method. With a Japanese input source on, it may compose instead of typing, so use `drive paste TEXT` for text.
- Proven on 2026-12-13 on the owner's Mac (macOS 26, signed build, own grant): every feature file was driven through this skill, adding multi-card drags, Copy and Save, the discard question, and Ask's failure rows and no-key path to the 2026-12-09 run. The menu bar icon, the panel shortcut, Open, Show in Finder, and drops into Finder or into the panel were not driven. Each feature file says which of its steps were.

To keep the feature map honest as the app changes, use `/pstack:maintain-verification-skill`.
