# ChatGPT dictation (this fork)

This fork can send dictation to a ChatGPT account. It uses the same endpoints as
Codex, T3 Code's mobile fork, and this fork's Hex iOS. The Mac code is in
[`src/chatgpt.rs`](../src/chatgpt.rs). The iOS code is in
`ios/HEXShared/ChatGPTDictation.swift`.

## Mac

Sign in once from a terminal. Hex doesn't need to be running.

```sh
/Applications/Hex.app/Contents/MacOS/hex chatgpt login    # prints a code and opens auth.openai.com/codex/device
/Applications/Hex.app/Contents/MacOS/hex chatgpt status
/Applications/Hex.app/Contents/MacOS/hex chatgpt logout   # local models only again
```

If the code page refuses the code, turn on device code sign-in for Codex in
ChatGPT's security settings. The sign-in is saved in
`~/Library/Application Support/hex/chatgpt.json` with mode 0600 (`hex-test` for
a Hex Test build). Hex refreshes the tokens on its own. They belong to Hex and
are separate from Codex's.

While signed in:

```text
Release the shortcut
  ├── the local model transcribes as usual
  └── the same clip goes to chatgpt.com/backend-api/transcribe (16 kHz WAV)
        └── both heard speech -> ChatGPT's words, else the local words
  -> corrections, vocabulary, Clean up what I say
  -> Labs › Clean up with Apple Intelligence on, and the mode has no OpenCode rewrite
        └── one pass through codex/responses (gpt-5.6-luna, low reasoning, T3 Code's
            instructions), with Labs › Rewrite reads nearby text's text as context
  -> Dictation style -> Transformations -> Paste
```

Turning "Clean up with Apple Intelligence" off turns off the ChatGPT cleanup and
keeps ChatGPT transcription. Signing out turns off both.

Failures keep the dictation moving. A failed or refused transcription pastes the
local words. A cleanup that fails, takes longer than 15 s, or comes back much
longer than the transcript pastes the corrected words. History then shows
"Clean up with ChatGPT" with the reason. Dictations over 4,000 characters skip
the cleanup. A 401 refreshes the sign-in once, then asks for `hex chatgpt login`.

Only the macOS listener sends audio. Linux and Windows have the command but keep
transcribing locally.

## iOS

Settings › Dictation › Model has a ChatGPT entry with its own sign-in. ChatGPT
transcribes, and "Clean up what I say" decides whether ChatGPT also cleans up.

The fork signs Hex Mobile with Sam's team (`582X6VKHT4`) as
`com.samjandris.hex.mobile`, with its keyboard, widgets, and App Group
`group.com.samjandris.hex.mobile`, so it installs beside the App Store Hex.
Send feedback is off because its key files reports into Hex's own Bellhop
workspace. When an upstream merge adds a new `anomaly.hex.mobile` string under
`ios/` or in `scripts/audit-ios-privacy.py`, rename it the same way.
