# AGENTS.md

MEMO is a macOS floating notes panel: both Shift keys show it, a Shift double tap saves the selected text as Markdown into one notes file, and Command with both Shifts draws a sketch saved as a PNG note. Swift 6 with SwiftPM and the Command Line Tools only; no Xcode, no XCTest; macOS 14.

`scripts/gate.sh` runs every check that needs no screen; every push and PR must pass it.

To diagnose a bug, follow [memo-events](.claude/skills/memo-events/SKILL.md). Start with
`scripts/memo-events.py check --since 24h` on the Mac that ran MEMO, or use `--dir` on an exported log folder.
For Gemini, group attempts by `trace_id` to see which questions recovered.
