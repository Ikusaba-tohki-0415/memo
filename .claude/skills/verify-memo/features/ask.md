# Ask Gemini

A Command double tap opens the Ask panel, a floating window titled "Ask" that holds one conversation with Gemini. With text selected in another app, it starts a new conversation that quotes the selection. From inside MEMO, it shows the current conversation. The person types a question in the composer and presses Return, and the answer shows as Markdown. Closing the panel gives the keyboard back to the notes panel when Ask was opened from there, otherwise to the app it was opened over. MEMO makes no network request until Ask sends one, and without a key it asks for one.

## Sub-features

- `ask-open` opens the Ask panel (`#ask-panel`) with a Command double tap, or with Ask… in the menu bar icon menu.
- `ask-quote` quotes another app's selection at the top of a new conversation (`#ask-quote`, `<App> · Selection, <text>`).
- `ask-send` sends the composer's question (`#ask-composer`) on Return and shows Gemini's answer.
- `ask-new` starts over with New Conversation (`#ask-new`).
- `ask-close` closes the panel with `#ask-close` and gives the keyboard back.
- `ask-nokey` shows "Add a Gemini API key in Settings, then retry." with Open Settings (`#ask-open-settings`) and Retry (`#ask-retry`) when no key is saved, and sends nothing.
- `ask-failure` shows a failure row (`#ask-failure`). A busy or dropped request gets Retry (`#ask-retry`), a refused key gets Open Settings and Retry, and a used-up quota ("The free quota is used up for now. Try again later.") or a blocked answer gets no button.
- `ask-keys` sends on Return, adds a line on Shift-Return, and closes on Escape. An empty question sends "これを説明して". While the answer is on its way, "Thinking…" (`#ask-thinking`) shows and the composer is off.

## How to get to it (user POV)

- Select text in any app and tap Command twice quickly.
- Tap Command twice while MEMO's panel is in front, to come back to the conversation.
- Choose Ask… in MEMO's menu bar icon menu.

## Driving it with memo-drive

Preconditions:

- A fake Gemini the run owns, never the owner's key: run `mkdir -p <scratch>/gemini`, then `python3 -I tests/e2e/fake-gemini.py <scratch>/gemini` with `run_in_background: true`. The script does not make the folder and exits with `FileNotFoundError` without it. It writes its port to `<scratch>/gemini/port` and every request to `requests.jsonl`, and answers `Three points:` with a three-item list.
- Launch on it: `MEMO_GEMINI_URL="http://127.0.0.1:$(cat <scratch>/gemini/port)" MEMO_GEMINI_KEY=verify-key $V launch`, then a passing `$V doctor`. A plain `$V launch`, with `MEMO_GEMINI_KEYCHAIN_SERVICE` unset, gives MEMO a blank key, which drives the no-key path instead.
- For a quote, the throwaway Chrome of [Capture a selection](./capture.md), in front with its page selected.

- **Open from the panel.** Run `$V drive show-panel`, then `$V drive cmd-double`. It prints `double-tapped Command; ask window: x,y wxh; front app: …`, 340x560 unless the owner resized Ask. `$V drive state ask` reads `focus: ask composer ""`, though once on 2026-12-13 a `state` straight after `cmd-double` still read `focus: list` and the paste that followed reached the Ask composer. Right after `show-panel` the front app may still be another app, the owner's included; the panel holds the keyboard, so the double tap shows the conversation and quotes nothing.
- **Ask.** Run `$V drive paste 'What does this say?'`, quoted because zsh reads an unquoted `?` as a pattern, then `$V drive key return`. Within a few seconds `$V drive tree answer` shows the question and `Three points:` with `first point`, `second point`, and `third point` under `#ask-panel`. `<scratch>/gemini/requests.jsonl` holds one request with `"key": "verify-key"` and the question's text.
- **Failure and Retry.** Run `touch <scratch>/gemini/busy-once`, paste a second question, and press Return. `$V drive tree` shows `#ask-failure` with "Gemini is busy." and `#ask-retry`. `$V drive press ask-retry` brings the answer, and `requests.jsonl` has three lines. With `quota-once` instead, the row reads "The free quota is used up for now. Try again later." with no button.
- **New Conversation and close.** Run `$V drive press ask-new`, then `$V drive press ask-close`. `$V drive state` shows `ask window: none` and `focus: composer ""`, because Ask was opened from the panel.
- **Quote a selection.** With the throwaway Chrome in front and its page selected, run `$V drive cmd-double`. `$V drive tree quote` shows `#ask-quote "Google Chrome · Selection, **Three things worth locking down** …"`. Run `$V drive press ask-close`. The front app is Google Chrome again.
- **No key.** `$V stop`, then a plain `$V launch`. Run `$V drive show-panel`, `$V drive cmd-double`, paste a question, and press Return. `$V drive tree` shows `#ask-failure` with "Add a Gemini API key in Settings, then retry.", `#ask-open-settings`, and `#ask-retry`, and `requests.jsonl` gains no line.
- **Proof.** Save `$V drive tree` and `$V drive screenshot` at each step, and copy `requests.jsonl` into the evidence folder. Stop the fake Gemini after `$V stop`.

## Gotchas

- A Command double tap with another app in front reads that app's selection and puts it in the conversation, and a send would carry it to the fake Gemini. Never send it over the owner's windows: send it while MEMO's panel is in front, or over the throwaway Chrome.
- `paste TEXT` and `key` reach whichever MEMO window has the keyboard. Check that `state` shows `ask composer` before typing a question.
- `tests/e2e/fake-gemini.py` fails the next request once when a file named `busy-once`, `quota-once`, `badkey-once`, `blocked-once`, or `drop-once` sits in its folder. Use that to drive `ask-failure`. `busy-once` and `drop-once` give Retry, `badkey-once` Open Settings and Retry, and `quota-once` and `blocked-once` no button.
- `tests/e2e/e2e-panel.sh` (`E2E_ONLY=ask`) covers the failure rows, the no-key path, and a key saved from Settings in a keychain item of its own. This recipe was driven on 2026-12-09 for open, ask, new, close, and quote, and on 2026-12-13 for open, ask, the busy and quota rows, Retry, new, close, and the no-key path. The menu bar item was not driven, and the quote was not driven on 2026-12-13.
