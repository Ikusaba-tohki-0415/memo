---
name: memo-events
description: Ask MEMO's own event log what the app did, what failed, how often and how long it took, with scripts/memo-events.py. Use it to find the cause of a reported MEMO bug, to look for errors or crashes over the last days, or to confirm during a verify-memo run that the operations you drove were recorded and none failed.
---

# Read MEMO's event log

MEMO writes one line for each operation it finishes: ok, skipped with a reason, or failed with an error type. The names are the enums in `Sources/MemoEvents/Event.swift`. The log holds no text the user wrote, no file name, no path and no other app's name. MEMO sends it nowhere, and neither does the script.

```sh
E=scripts/memo-events.py      # from the repository root; every answer is JSON on stdout
$E check --since 24h
```

| Command | Answer |
| --- | --- |
| `summary` | Per event: total, ok, skipped, failed, failure rate (failed / total), p50, p95 and max of the duration, first and last time |
| `errors` | Failures by event, error type, domain and code, with their sessions and revisions |
| `sessions` | Each run of MEMO: `ended`, `running`, `unclean`, or `stepped_aside` for a second MEMO that found the notes file in use and quit. Also the event numbers each lost, and how many it has twice or out of order |
| `check` | `problems`: `invalid_lines`, `unknown_name`, `missing_events`, `duplicate_events`, `out_of_order`, `unclean_session`, `failed`, `no_events`. `--allow-failures` leaves out `failed` |
| `coverage` | The operations, faults and skip reasons the log has seen and has not |
| `crashes` | macOS's crash reports for MEMO, each with MEMO's functions on the crashed thread and the session it ended |
| `sql "SELECT …"` | Any read-only query over the table `events` |
| `tail [N]` | The last N events, 20 by default |

Every command takes `--since 90m`, `24h`, `7d` or an ISO time in UTC, and `--dir FOLDER`. Without `--dir` it reads `MEMO_LOG_DIR`, then `~/Library/Logs/MEMO`. Exit 0 is an answer, 1 means `check` found a problem, 2 is bad use or no log, with the reason on stderr.

The columns of `events` are `time` (ISO, UTC), `ts` (seconds), `session`, `seq`, `event`, `outcome`, `reason` (why it was skipped), `error_type`, `error_domain`, `error_code`, `duration_ms`, `count`, `version`, `revision` (the commit of the build, `-dirty` when its sources differed), `os`, `pid`, `trace_id` and `span_id`. The last two are random, are never sent, and are null except on the events of one question to Gemini, which share them.

## From a symptom to the source line

1. `$E check --since 24h` says whether anything is wrong. For an `unclean_session`, run `$E crashes` next. After `duplicate_events`, `out_of_order` or an `unknown_name`, do not trust the counts: MEMO writes each number once, in order, so something else changed the file. This shows the repeated ones:

   ```sh
   $E sql "SELECT session, seq, count(*) AS n FROM events GROUP BY 1, 2 HAVING n > 1"
   ```

2. `$E errors --since 24h` gives the event, `error_type` and `error_code`. Domain `posix` is an errno, so 28 is a full disk.
3. See what came before it in the same session:

   ```sh
   $E sql "SELECT seq, time, event, outcome, reason, error_type, duration_ms FROM events WHERE session = '…' AND seq BETWEEN 40 AND 60 ORDER BY seq"
   ```

4. Find the case with that name in `Sources/MemoEvents/Event.swift` (`memo.notes.save` is `notesSave`), then the place that records it: `grep -rn '\.notesSave' Sources/Memo Sources/MemoCore`. Read that code at the event's `revision`.

## Did a question to Gemini recover?

`memo.ask.request` is one request over the network, and `memo.ask.answer` is the result of the question once MEMO stops asking. One question has one `trace_id`, so a failed request followed by an `ok` answer is a recovery. An `ok` answer reached the Ask panel unless the user had begun another conversation by then, which the log does not say. `errors` and `check` count both kinds, so ask by question:

```sql
SELECT trace_id, min(time) AS asked,
  sum(event = 'memo.ask.request') AS requests,
  sum(event = 'memo.ask.request' AND outcome = 'failed') AS failed_requests,
  group_concat(CASE WHEN event = 'memo.ask.request' THEN error_type END) AS request_errors,
  max(CASE WHEN event = 'memo.ask.answer' THEN error_type END) AS answer_error,
  CASE
    WHEN min(session) NOT IN (SELECT session FROM events WHERE seq = 1)
      AND max(CASE WHEN event = 'memo.ask.answer' THEN ts - duration_ms / 1000 END) < (SELECT min(ts) FROM events) THEN 'history cut'
    WHEN sum(event = 'memo.ask.answer') = 0 THEN 'no answer recorded'
    WHEN sum(event = 'memo.ask.answer' AND outcome = 'failed') THEN 'failed'
    WHEN sum(event = 'memo.ask.answer' AND outcome = 'skipped') THEN 'cancelled'
    WHEN sum(event = 'memo.ask.request' AND outcome = 'failed') THEN 'recovered'
    ELSE 'answered'
  END AS result
FROM events WHERE trace_id IS NOT NULL GROUP BY trace_id ORDER BY asked
```

`no answer recorded` is a question still open, or one MEMO quit or crashed during. `history cut` is a question that began before the oldest event read, which `--since` or the 10 MB cap cut off, so its first requests may be missing. It goes by the clock, so a clock set forward during such a question can hide the cut. The Retry button asks a new question, with a `trace_id` of its own. Lines an older MEMO wrote have no ids and are not in this answer. To read one question step by step:

```sh
$E sql "SELECT seq, time, event, outcome, error_type, error_domain, error_code, duration_ms FROM events WHERE trace_id = '…' ORDER BY seq"
```

In code, `Events.withTrace { … }` makes the ids, and `Events.record` inside it needs no argument for them.

## Failures behind another result

Three events say what macOS refused while the user saw something else:

- `memo.api_key.read` comes before a `memo.ask.answer` that failed with `no_key`, under the same `trace_id`. `skipped` with `not_set` means there is no saved key. `failed` with `keychain` means macOS refused it, and `error_code` is its OSStatus: -25293 is a denied read, -25308 a locked keychain, -128 a prompt the user declined. A key from `MEMO_GEMINI_KEY` leaves no such event, since the keychain is not asked.
- `memo.clipboard.restore` is the user's own clipboard going back after a selection was read, and `memo.selection.copy` stays `ok` when it fails. `clipboard_refused` means none of it went back. `clipboard_incomplete` means `count` of its types did not. There is no event when nothing on the clipboard could be kept, such as a password.
- `memo.input.open_accessibility` and `memo.input.open_input_monitoring` failed with `open_failed` when System Settings did not open, from the menu or the welcome window.

## Why did Ask open with no quote?

`memo.ask.open` is `ok` whenever the panel opened. `memo.ask.quote` says whether it had the selection, and when it had not, for the same reason as the `memo.selection.copy` before it:

- `nothing_selected`: the app reported an empty selection, or reported none and copied nothing.
- `copy_mismatched`: something was copied, and it was not the selection the app reported. The app may copy other text than it shows.
- `copy_timed_out`: the app reported a selection and nothing was copied within 2.5 s.
- `user_moved_on` or `cancelled`: a click, a Command shortcut, another app or a second double tap ended the wait. A run of these often follows a copy that never counted, so select the same text again and wait 3 s.

A build before 2026-12-28 recorded every one of these quotes as `nothing_selected`; read `memo.selection.copy` instead, where a mismatch is a `copy_timed_out`.

## With a verify-memo run

A MEMO started with `MEMO_NOTES_PATH` logs into `logs` beside that notes file and not into the user's log.

```sh
$E check --dir build/verify-memo/run/data/logs       # while the run is on
$E coverage --dir <evidence>/final/logs              # after `verify.sh stop`
```

`coverage` shows which operations the run did not reach. `verify.sh stop` copies the log to `final` once MEMO has quit, so `check` on that copy shows whether it quit cleanly.

## What the log cannot show

- **A hang, or an operation cut off midway.** An event is written when an operation ends, so there is none. Look at the last events before the silence.
- **Why MEMO crashed, without a report.** `crashes` needs macOS's `.ips` file. A kill or a power loss leaves only an unclean session.
- **A wrong result that raised no error.** It is recorded as `ok`. Check it on screen with verify-memo.
- **Events lost while the disk was full or the folder could not be written.** Only the gap in `seq` shows, once a later event is written.
- **Anything older than about 10 MB of events.** The session that rotation cut into is `truncated`, and its dropped events do not count as missing. The `session` id begins with the time the session began, so a session younger than the oldest line is never excused. When someone deletes the log while MEMO runs, that session's earlier numbers do count as missing.
