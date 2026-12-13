# Drag bench: how reliably a card drag reaches a page

A person drags a card (pictures, a sketch, long text, several selected cards) onto a chat box in a browser, and the drop has to land once, every time, at the speed they move. The bench measures that from the receiving side: it plays timed drags with real mouse events onto `tests/probes/drop-record.html` in a throwaway Chrome, reads what the page received, and lines that up with MEMO's drag signposts (`Diagnostics.drag`) on one clock. A control source that is not MEMO plays the same drags with the same files, so a failure the control shares belongs to the harness, the path or Chrome, not to MEMO.

## Sub-features

- `bench-memo` drags a case's grabbed card out of the panel onto the page's drop zone, N times per speed profile.
- `bench-control` drags the same files and text from a small nonactivating panel of the bench's own process (Finder's shape: one pasteboard item per file URL, the first with the text), placed over the same card, along the same path. Like MEMO's `DragGesture(minimumDistance: 4)`, it marks the gesture at the first move 4 pt from the press, so down→gesture is the pointer's start and gesture→session the source's own time.
- `bench-replay` replays a recorded human drag (mouselog JSONL) with its own timing and shape, turned and scaled to run from the card to the zone.
- `bench-classes` gives every trial exactly one class from the page's record and the signposts (below), and prints the tables.

## How to get to it (user POV)

- Run `$V launch --drag-fixtures`, then `$V drag-bench` with options, then `$V stop`. Each `drag-bench` call is one run with its own evidence folder.
- Record your own drags with `$V mouselog build/mouse/me.jsonl` (drag cards the way you do, then Control-C), check them with `python3 .claude/skills/verify-memo/scripts/drag-bench.py speeds build/mouse/me.jsonl`, and replay them with `$V drag-bench --mouselog build/mouse/me.jsonl`.

## Driving it with memo-drive

Preconditions:

- Hands off the keyboard and mouse for the whole run. The bench watches for a person's input with a listen-only event tap (a person's events carry source pid 0, the bench's its own pid). Before each trial it waits until nobody has touched the mouse or keyboard for `--hands-off` seconds (default 2) and prints `waiting:` while it does. A trial during which a person's event arrived, or whose pointer left its path, is marked invalid and replaced, up to N extra trials per block.
- `$V launch --drag-fixtures` (five notes) or `$V launch --drag-board` (80 notes, 50 of them Retina screenshots, the cases' cards in the middle of the list) printed `READY`. It built the fixtures into `build/verify-memo/drag-fixtures/` or `build/verify-memo/drag-board/` once (`drag-fixtures.swift`, compiled with MemoCore, so every expected file and text is `Board.dragContent`'s), and started MEMO on a copy of them with `MEMO_DRAG_DIR` set to the run's own folder, so drag copies and their sweep never touch the temporary folder the owner's MEMO uses.
- The owner's Chrome may stay open. The bench's Chrome has its own profile in the run folder and its own CDP port (9346), and is quit by its pid or profile folder, never by name.

Steps:

- **Run the control and MEMO.** `$V drag-bench --n 20` runs every case, every profile in `scripts/drag-speeds.json`, and both sources, block by block (case, then profile, then control and MEMO). It prints one line per trial with what the page got, and `==` lines with the page's drop count per block.
- **Narrow it.** `--cases picture,all`, `--sources control`, `--only-profiles normal,flick`, `--n 3`. `--frames` also records the drag image on screen for the check under Responsiveness. `--front target` starts each drag with the page's Chrome in front, raised through accessibility, instead of the source app (the default: the panel just opened with both Shifts). It leaves MEMO's panel key after the first trial, so it rarely shows a press on a panel that is not key. `--front click-target` plays a person who clicks into the chat box to type and then grabs a card: before each drag it clicks the page's text box (`#box`, below the zone) with a real click and types nothing, so every press meets a panel that is on screen but not key. Both fronts select the case's cards with clicks before the first drag, and a drag selects its card, so every press meets the keyboard on the list and the grabbed card selected: the state a drag start leaves alone (a warm grab, `--grab warm`, the default). `--grab cold` plays the common flow instead, a person who types in a chat, opens the panel with both Shifts and grabs a card that is not selected: before each drag it hides the panel with both Shifts, clicks the page's chat box, and shows the panel again with both Shifts, so the press meets MEMO in front, the panel key and the keyboard in the composer (`PanelController.show`). A case that drags one card has the next note selected instead (the one before, for the last note), clicked again whenever a drag left its own card selected; a case that drags several cards needs them selected, so it keeps the case's selection. Since 2026-12-12 a drag start changes nothing on screen: the grabbed card is selected and the keyboard goes to the list only when the session ends (`PanelModel.endDrag`), so the cold press still meets the composer and an unselected card. `--grab cold` sets its own front, so `--front` does not apply. `--rest-ms` (default 1000) is how long the pointer rests on the card before the press, `--settle-ms` (default 1200) how long the bench waits after the release before reading the page, `--hands-off` (default 2) how many seconds without a person's input the bench waits for before each trial.
- **Read the result.** The last lines are the tables (also `table.md`) and `bench evidence: <folder>`. The folder holds `README.md` (this file as it stood when the run began, so the classes were fixed before any trial), `meta.txt` (commit, Chrome and macOS versions, load before and after, options), `run.json` (geometry, clocks, profiles), `trials.jsonl` (every posted event and the page's record), `log-stream.ndjson` (`log stream --signpost` for MEMO's and the bench's subsystems, kept as the run goes, since the memory buffer `log show` reads lost the first 241 trials' signposts of a 45 minute run), `log.ndjson` (`log show --signpost` afterwards; the analysis takes each signpost once from either), `timeline.jsonl` (each trial's steps in ms from its press, its class and why), `driver.log`, and `log-stream.err` and `log-show.err` (the two `log` commands' stderr). With `--frames` it also holds `frames.jsonl` and `frames-check.jsonl`. `table.md` starts with a `Grab: …; front: …` line.

### What one trial does

1. Waits for hands off, then checks the state and repairs it if needed: the panel shown, the case's cards selected (by a person's clicks: a plain click, Shift-click, or Command-A), the grabbed card in view, the right app in front, the start point owned by the source and the target by the page's Chrome. A window over the page brings the page's Chrome forward again; anything else is waited out, with a `waiting:` line. A trial that cannot get there within 5 minutes is invalid, not a failure.
2. Clears the page's record (`window.clearDrops()` over CDP).
3. Moves the pointer onto the card, rests `--rest-ms`, and reads through accessibility where MEMO's keyboard is (`list`, `search`, `composer` or `note editor`, as memo-drive reads it) and which of the case's notes are selected. Only pointer moves follow before the press, and they change neither, so this is the state the press meets; it is read before the nudges so that MEMO has answered those calls 0.4 s before the press. Then it nudges the pointer 4 pt left and right, as the dragout e2e does, and records whether MEMO's panel is the key window and which app is in front. All of it is `atPress` in `trials.jsonl` (`focus`, `selected`, `grabSelected`, `panelKey`, `front`); the reliability table counts the trials whose press met a key panel, the keyboard's place, and the trials whose grabbed card was already selected.
4. Reads the wall clock and mach_continuous_time together, then posts the profile's events on schedule with `mach_wait_until`, recording each one's time.
5. Waits `--settle-ms`, then reads the page's `window.drags` and `window.drops`, waiting while a drop's files are still being read.

The start point is the middle of the grabbed card's visible part; the target is the middle of the page's drop zone. The control's panel (120 x 80 pt) is centred on the same start point, one level above MEMO's floating panel, so it stays over the card when both Shifts bring MEMO's panel forward (`--grab cold`; at the same level, MEMO's panel covered it).

### Speed profiles (stand-ins)

`scripts/drag-speeds.json` holds graded synthetic profiles. They are stand-ins until the owner's own mouselog recordings exist, not measurements of a person. Each presses, rests `holdMs`, moves along a straight minimum-jerk path in `moveMs` at `hz` events a second, rests `dwellMs` over the target with one-point jitter, and releases one event later.

| profile | holdMs | moveMs | dwellMs | hz |
| --- | --- | --- | --- | --- |
| slow | 150 | 1200 | 300 | 120 |
| normal | 80 | 600 | 120 | 120 |
| fast | 40 | 350 | 50 | 120 |
| flick | 15 | 180 | 0 | 120 |

A `--mouselog` profile replays recorded drags in turn (trial i plays drag i mod count). It skips a recorded press that moved under 40 pt, while `drag-bench.py speeds` skips only presses under 4 pt, so `speeds` can list more drags than a replay plays. Each keeps its event times exactly; its points are turned and scaled about the press so the press lands on the card and the release on the zone. The scale changes the speed by the same factor, so each trial keeps `replay.scale`; a scale far from 1 is a different drag.

### One clock

- Reference: mach_continuous_time in ns. The driver stamps every posted event with it, and `log show` gives every signpost its `machTimestamp` on the same counter, so driver and source share one clock with no conversion error.
- The page stamps events with `Date.now()` (`t`, wall clock, 1 ms steps) and `performance.timeOrigin + performance.now()` (`hr`, finer). The analysis uses `hr` unless it strays more than 2 ms from `t` (it does in long runs: `hr` follows a monotonic clock and the wall clock is slewed, 62 ms apart after 45 minutes), and maps it with the pair of clocks read just before the press: `cont = pair.cont + (wall - pair.wall)`. The pair is read within a few µs.
- Expected error: under 1 µs between driver and signposts; about 1 ms for page times (`Date.now()` resolution, and Chrome's 0.1 ms coarsening of `performance.now()`). Wall-clock slewing between the pair and the event (a few seconds) adds well under 1 ms.
- Check: every step must come after its cause (a gesture after the press, a dragenter after the pointer reached the zone, a drop after the release), beyond 2 ms. The tables' last section counts violations; any is a clock or pairing bug to fix before reading numbers.

### Classes, decided before any run

Each valid trial gets exactly one class, the first of these that holds. The page's record decides what arrived; the signposts decide where a lost drag stopped. Success is counted from the page only.

1. **success**: the page got exactly one drop with the case's files (count, order, names, sizes, SHA-256) and text (SHA-256), and nothing was late.
2. **slow**: a success with a late step: gesture to session began over 100 ms, release to drop over 300 ms, or the session began only after the pointer had reached the zone. Counted as a success, reported apart from lost drags.
3. **wrong-content**: a drop whose files or text differ, with what differed.
4. **no-drop**: the page saw dragenter on the zone but no drop: dropEffect none, the drag left, or the drop never came. The detail gives the zone's dropEffect, the session's ending operation and its dragover count.
5. **no-dragenter**: the session began before the release but the page never saw it enter the zone.
6. **began-after-up**: the session began after the release.
7. **no-session**: the source called beginDraggingSession but AppKit never reported the session beginning.
8. **refused**: the gesture fired but every call returned early, with the guard (`editing`, `dragging`, `noEvent`, `eventType`, `noView`).
9. **no-gesture**: no gesture signpost between the press and the next trial.

**invalid** trials (pre-state not reached, a person's mouse or keyboard event during the trial, or the pointer left its path) are listed apart and excluded from N; the bench plays another in their place. A trial whose page saw the drag but whose source logged no session counts as a log gap in the data checks; the system log can drop lines.

### Responsiveness, decided before any run (2026-12-09)

Whether a drop lands is one question; whether the drag feels right is another: the drag image has to come up as soon as the pointer moves, and stay under it. Two numbers, both on the one clock, from signposts that MEMO and the control both emit (`moved` is each `draggingSession(_:movedTo:)`, with the point).

- **R1, start**: the press → the first `moved` after `sessionBegan`, the first frame in which the drag loop puts the drag image where the pointer is. It splits into down→gesture (the pointer's own 4 pt, the same for both sources), gesture→session (the source's work and whatever runs before the session begins) and session→first move. The path table prints the first two; session→first move is in no table, so read it from `timeline.jsonl` as `firstMoved` less `sessionBegan`.
- **R2, follow**: for each drag event posted after the session began, the time until a `moved` showed it or a later event (the move's point names the newest posted event there). Per cell, p50 / p95 / max over every event.
- **gaps > 16 ms**: AppKit's drag loop moves the image once per display frame, 16.7 ms at 60 Hz, to the newest pointer position, so a healthy loop's moves are 16.7 ms apart and R2 runs from 0 to 16.7 ms. A gap is a wait between two moves of more than 25 ms (one and a half frames) during which a posted event waited more than a frame: the image stood still for at least one frame while the pointer went on. A move that comes a few ms late (22 ms after the last, seen for the control too) still makes its frame and is not a gap. The table counts gaps, the drags with one, and the frames dropped (each gap's length in frames, less one). Its column says "gaps > 16 ms", but the threshold is the 25 ms above (`GAP_MS` in `drag-bench.py`).
- **unshown**: events posted after the session began that no move showed before the release.

Why these are what the eye sees (a probe drag source, 2026-12-09; its code and recordings are kept outside the repo, with this change's evidence):

- The drag image is drawn in a full-screen window of the source's own process at the dragging level (500); the window list never shows it move. The source's main thread moves the image inside it: a 250 ms stall of a probe source's main thread, 600 ms into a drag, held the image still on screen for 250 ms (ScreenCaptureKit frames), and its `movedTo` calls stopped for the same 250 ms. A stall on the source's main thread is a stall of the drag image.
- `movedTo` comes once per display frame, 16.7 ms apart, with the newest posted point to full precision.
- With an idle source the screen shows the image 35 to 45 ms behind the posted event, about 30 ms after the `moved` that put it there: the display pipeline, the same for every source.
- `--frames` checks this on the bench's own trials: it records, with ScreenCaptureKit, only the source's windows that appear during the trial (the drag image), and the table "The screen against the signposts" sets each trial's R1 against the first frame that shows the image and R2 against the image's lag behind the pointer on screen. Recording loads the machine, so a run with `--frames` checks the metric and is not reported. On the 80-note board, `--front click-target`, 3 drags per cell (2026-12-09): the screen showed the image 39 to 47 ms behind the pointer (p50) wherever R2's p50 was 9 to 13 ms, the display pipeline's 30 ms on top. The control's image first showed one frame (16.6 ms) after its first `moved`. MEMO's showed 0 to 9 ms before its first `moved`, and then stood still until it: MEMO's main thread was busy at the session's start, so AppKit put the image up where the press began and moved it late. The column "frames the image stood still" counts those frames. So R1 is when the image starts to follow the pointer; the frame column is when it appears.

### Tables

`drag-bench.py analyze` prints, per source, case and profile: intact drops k/N with a Wilson 95% interval, slow count and failures by class; p50 / p95 of down→gesture, gesture→session, session→dragenter, in zone→dragenter, up→drop and down→up; p50 / p95 of each source step (begin, beginDrag, dragContent, sweep, copy, encode, dragItems, cacheDisplay, beginDraggingSession; copy summed over a drag's files; only steps on the thread that ran begin count, so since the sweep moved to a queue of its own (2026-12-07) its column is empty `–`, and a sweep in it means the sweep is back on the drag path); R1, R2, gaps and dropped frames (Responsiveness); with `--frames`, the screen against the signposts; and the clock and data checks. The control has only begin, dragItems and beginDraggingSession.

## Gotchas

- The operator's bar: no MEMO number is reported unless the control reached 19 of 20 at every profile, on the same launch and layout as the MEMO trials.
- `--only-profiles` keeps profiles already named, so it goes after `--mouselog` to keep only the recording.
- The bench runs the owner's MEMO settings (panel frame, shortcut), restored at `stop`. Chrome goes beside the panel, on the side with room.
- The drag folder is filled with as many empty files as the temporary folder had entries when the run began, so the sweep lists as much as it would for the owner. `meta.txt` gives both counts.
- The lazy list makes only the cards near the view; the bench finds cards by a piece of their label (`notes` in `cases.json`) and scrolls with the wheel to reach them.
- A key held down repeats into whichever app is in front. A Command-W held from a hardware source (2026-12-07, about 12 repeats a second for some minutes) closed every window that came forward, the page's Chrome window among them. The event tap sees the repeats as a person's input, so the bench waits them out.
- The system's idle time (`HIDIdleTime`) cannot tell a person from the bench: a posted event sometimes resets it (probe, 2026-12-07). The event tap's source pid can, so the bench uses that.
- A card's accessibility frame takes in the 6 pt gap below the card, where a click selects nothing; the bench clicks 12 pt inside the card's bottom-left corner, and `drive click card N` and `drive drag card N` press near its right edge at half height.
- A Chrome window that was never in front took no drag from another app (2026-12-07), so the bench brings it forward once before the first trial.
- A run takes about 4 s a trial: 5 cases x 4 profiles x 2 sources x 20 is about 55 minutes.
