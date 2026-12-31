# MEMO

A floating notes panel for macOS. Your notes live in one Markdown file on your Mac.

![MEMO's panel beside an article](media/hero.png)

- **Both Shift keys** show or hide the panel.
- **Double-tap Shift** with text selected in any app saves it as a note, formatting kept as Markdown.
- **Command with both Shift keys** opens a sketch pad; the drawing is saved as a PNG note.
- **Double-tap Command** asks Gemini about the selected text (optional, with your own API key).

Notes are kept in `~/Library/Application Support/MEMO/notes.md`, a plain Markdown file you can read and edit with any
other tool. Pictures and drawings sit next to it in `attachments/`.

## Requirements

- macOS 14 or later
- Swift 6: the Command Line Tools (`xcode-select --install`) are enough; Xcode is not needed

## Build and run

```sh
git clone https://github.com/Ikusaba-tohki-0415/memo.git
cd memo
scripts/bundle.sh
open build/MEMO.app
```

MEMO watches the Shift keys and copies your selection, so macOS asks you to allow it under System Settings, Privacy &
Security, Accessibility. MEMO shows the way on first launch.

macOS ties that permission to the app's signature. `scripts/bundle.sh` signs ad hoc unless you have a signing identity,
and an ad hoc signature changes with every build, so each rebuild asks for the permission again. Run
`scripts/make-signing-identity.sh` once to make a local certificate; builds signed with it keep the permission.

There is no prebuilt download yet.

## Ask and privacy

MEMO makes no network requests until you use Ask. Ask sends the selected text and your question to Google's Gemini API
with the key you save in Settings (a free key from Google AI Studio works). The key is stored in your login keychain.

## Contributing

Every PR must pass `scripts/gate.sh`, which builds MEMO and runs `memo-check`, the checks that need no screen. Run
`scripts/install-hooks.sh` once to run it before each push.

### Work on MEMO with Boat and T3 Code

Use a public GitHub clone named `memo` with an `origin` remote. On your Mac, install
[T3 Code](https://t3.codes/) and sign in to the [Boat CLI](https://docs.boat.dev/cli-reference).
Set up an agent in Boat. The machine uses your Boat agent logins and hours. Only run code you trust.

1. Run `scripts/boat` on your Mac. You can also import **Boat で開く** from the project's Actions menu.
   The first launch clones the public default branch and installs Swift and T3 Code on a dedicated Linux machine.
2. Select **MEMO · Boat** in T3 Code. Start a **New worktree** for each task. These worktrees share one machine.
   You can close the T3 tab and disconnect the Mac tunnel while the agent runs.
   To reconnect from a browser, run `scripts/boat web`. To pair a phone, run `scripts/boat phone` and scan the
   single-use QR code within five minutes. Keep the link and code private. Paired devices retain access.
   Revoking an old session can also disconnect a newer session on the same Mac. Run `scripts/boat` to reconnect.
   If you removed the environment in the desktop app, run `scripts/boat pair` to register this Mac again.
3. Run `memo-check-cloud` in the Boat terminal. The Boat test action parses all Swift targets and runs
   the portable checks. If an agent skips repository checks, rerun the command in the terminal.
   Building and testing the macOS app requires a Mac.
4. Run `scripts/boat pull` on your Mac and select a branch. The command verifies the commit, index and working files
   in a new worktree under the sibling `memo-boat` directory. Review the changes there and run `scripts/gate.sh`
   on macOS before you push or open a PR. Boat has no GitHub login and disables pushes to origin.
   Even if T3 suggests a push, push from your Mac.

To start from local edits, run `scripts/boat send`. Check the file list and confirm. Select the printed `mac/…`
branch as your starting point in T3. Boat records one commit with your tracked changes since the common base.
Use `git add` to include a new file. Keep secrets out of the changes. The filename check cannot detect secrets in file contents.
Pull includes ordinary untracked files from Boat, so review those too.

#### Use pstack on Boat

Opening Boat syncs the enabled pstack and cursor-team-kit plugins from this Mac for both Codex and Claude Code.
It copies the plugin files and three pstack adapter and model files into the dedicated machine. It keeps a backup
of a different existing rule. The launcher checks the contents on each open and skips unchanged installs.
If the Mac lacks either plugin or its rules, it warns you and leaves the Boat copy alone. If synchronization
fails on Boat, T3 still opens with a warning. Open it again to retry before you rely on a newly added skill.

In a new T3 session, start a Codex prompt with `$pstack:poteto-mode` or a Claude Code prompt with
`/pstack:poteto-mode`. Claude Code expects you to invoke these commands yourself.

#### Save and stop after the last task

Boat saves and stops after **15 minutes of inactivity** across all T3 projects on the machine. You can close your Mac.
Set a different wait when you open it, for example `MEMO_BOAT_IDLE_MINUTES=30 scripts/boat`. Each launch
from the Mac reads this variable. Opening, pairing or sending without it restores the 15-minute default.
Use `scripts/boat status` to see branches and the last observation without resetting the timer.

The monitor checks about every 30 seconds and again before stopping. Running threads, requests for input,
pending background tasks, foreground terminal jobs and transfers keep the machine awake. A new run, a change
to a thread, a failed check or a gap in monitoring starts the wait over. An open tab or an idle shell can stay open.
Detached processes outside T3 may be suspended. Run `scripts/boat stop` to save and stop sooner.
Reopen with `scripts/boat` within 14 days. Bring important changes back to your Mac before the snapshot expires.

The launcher enables two user services on Boat. A cold resume starts T3 and the monitor with the last wait.
Reopen from your Mac to reconnect the local tunnel. The monitor uses an API key restricted to `sandbox.stop`
on this machine. Manual and automatic stops check for work while holding the same lock as transfers.
If the machine's key is missing or revoked, `scripts/boat stop` can still stop it from your Mac.
It holds the lock over SSH and checks for work again before making the request.
T3 can still accept a request between that last check and Boat's stop. Check the saved state if you start a task
at the moment the machine stops.

The launcher removes an old deadline after the first successful observation. The monitor checks T3's thread
list against the local project, thread and run indexes in read-only mode. If it cannot verify them, it keeps
the machine running. Initial setup failures can also leave a machine running. Both consume hours.
If T3 exits after startup, the monitor keeps waiting without restarting T3 or sending a notification.
Check `scripts/boat status` and reopen to restart T3 and repair the monitor. If recovery fails, verify that all
work and transfers have finished before using `boat stop --exact <machine-id>`. This bypasses the checks.

To let agents on this Mac work on Boat, approve a separate T3 environment link. Use the
`http://127.0.0.1:…` address shown by **Boat の状態** on this Mac. The command checks that the tunnel
reaches this project's Boat. The private HTTPS address for browsers requires a Boat session cookie.
If the link request picks that address automatically and fails, open **Settings → Environments → List**
on the Mac. Under **Linked environments**, choose **Link**. Select **Another address…** if T3 shows a
machine picker. Enter the verified Mac address. Use **Settings → Sharing & access → Create link** on
**MEMO · Boat** for a pairing code. Enter it only in T3 and keep it out of chat. Select **Supervised**,
choose **Link** and check for **Reachable**.

Keep the tunnel open while Mac agents use the link. Work already running on Boat can continue without it.
Run **Boat で開く** to restore the tunnel. If you replace the machine, check the new address and link it again.

The Mac test action runs `scripts/gate.sh`. Its `memo-check` runs the Boat tests offline.
To run just those tests, use `python3 tests/boat/test_boat.py`.

## License

[MIT](LICENSE)
