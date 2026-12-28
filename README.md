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
- A network connection for the first build, which fetches OpenTelemetry's Swift SDK and the one package it depends on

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

Check the quote before sending. Some editors report an empty selection while text is highlighted.
MEMO checks what the app copies. A slow copy can fill in the quote while you type, up to the first send.
Changing conversations discards a pending quote. A double tap alone never submits a question.

If Gemini is busy or the connection drops, MEMO can send the same question again, up to five attempts in
all. It waits 1, 2, 4 and 8 seconds between attempts and respects longer waits requested by the server
within 62 seconds of the first attempt. Starting a new conversation cancels pending retries. If the certificate
is rejected, the key is invalid or the daily quota is exhausted, MEMO shows the failure.

## Contributing

Every PR must pass `scripts/gate.sh`, which builds MEMO and runs `memo-check`, the checks that need no screen. Run
`scripts/install-hooks.sh` once to run it before each push.

## License

[MIT](LICENSE)
