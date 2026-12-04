# VoiceAssistant

Push-to-talk dictation for macOS. Hold a key, speak, release, and the text is typed wherever your cursor is: any app, any text field. Speech recognition runs entirely on your Mac with [WhisperKit](https://github.com/argmaxinc/WhisperKit) (Whisper large-v3-turbo); no audio leaves the computer.

Made for an MRI group: it handles mixed-language speech (e.g. Chinese or French with English terms) and ships a shared MRI glossary, so terms like *UTE*, *Dixon*, *water-fat separation* or *T2\* mapping* come out right.

**Requirements:** a Mac with Apple Silicon (M1 or newer), macOS 14 or later, about 2 GB of free disk space.

## Install

1. Get `VoiceAssistant-<version>.zip` from the maintainer, unzip it, and move **VoiceAssistant.app** to **Applications**.
2. Open it. macOS will refuse the first time, because the app is not notarized by Apple (it is signed with the group's own certificate). Click **Done**, then go to **System Settings → Privacy & Security**, scroll down, click **Open Anyway** next to the VoiceAssistant message, and confirm.
   *(Alternative, in Terminal: `xattr -dr com.apple.quarantine /Applications/VoiceAssistant.app`, then open it normally.)*
3. Allow **Microphone** access when asked.
4. Allow **Accessibility**: in **System Settings → Privacy & Security → Accessibility**, switch on **VoiceAssistant**. It needs this to see the hotkey and to paste the text. The app notices the change by itself; no restart needed.
5. Wait for the speech model to download (about 1.6 GB, only once). The progress is shown in the menu of the microphone icon in the menu bar; you get a "Voice input is ready" message when it is done. After that the app starts in a few seconds and works offline.

Optional: in the menu bar icon's menu, tick **Launch at Login**.

## Use

- **Hold the right ⌥ (Option) key, speak, release.** While you talk, a small window at the bottom of the screen shows what has been recognized so far. When you release, the final text is pasted into the focused field, usually within a second or two.
- Long dictation is fine: the app finalizes the earlier parts at your pauses while you are still talking, so releasing after two minutes is as fast as after ten seconds.
- If you press another key while holding right ⌥ (for example to type a special character), it counts as a normal shortcut and nothing is recorded.
- Password fields block automatic typing (a macOS security rule). The text is then left on the clipboard for you to paste.
- Your clipboard is restored after pasting.

## Settings

Choose **Open Settings File** in the menu bar icon's menu, edit, save, then choose **Reload Settings**. The file is `~/Library/Application Support/VoiceAssistant/config.json`.

| Setting | Meaning | Default |
|---|---|---|
| `languages` | Languages you speak, as Whisper codes (`en`, `fr`, `de`, `it`, `zh`, ...). Each utterance is recognized as one of them; a language not in the list is only used for longer stretches (8 s+) that Whisper is very sure about, so **add every language you actually speak**. You can switch language at a pause within one dictation. A single entry is used for everything (fastest); `[]` lets Whisper choose freely. | your macOS language + `en` |
| `hotkey` | `rightOption`, `rightCommand` or `fn` | `rightOption` |
| `mode` | `hold` (hold to talk) or `toggle` (press to start, press again to stop) | `hold` |
| `uiLanguage` | Menu language: `auto`, `en` or `zh` | `auto` |
| `prompts` | Your own example sentence per language, replacing the shared one, e.g. `{"fr": "..."}`. Put your most frequent terms in it, in your speaking style. Keep it short: every word adds a little delay. | `{}` |
| `replacements` | Your own fixes for words that are recognized wrongly, e.g. `{"Fenton": "phantom"}`. Case-insensitive; English keys only match whole words. Added on top of the shared glossary. | `{}` |
| `simplifiedChinese` | Convert Traditional Chinese output to Simplified | `true` |
| `restoreClipboard` | Put the previous clipboard back after pasting | `true` |
| `saveRecordings` | Keep a WAV file of every utterance in `~/Library/Application Support/VoiceAssistant/recordings/` (stays on your Mac). Useful to report recognition problems. | `false` |
| `model` | WhisperKit model name | `large-v3-v20240930_turbo` |
| `encoderCompute` | Where the audio encoder runs: `ane` (Neural Engine) or `gpu` | `ane` |

## Shared MRI glossary

`glossary/mri.json` is built into the app and shared by everyone:

- `prompts`: one short example sentence per language (zh, en, fr, de, it) full of MRI terms. Whisper uses it to spell terms correctly.
- `replacements`: corrections for words Whisper keeps getting wrong.

If a term is consistently misrecognized for you, add it to your own `replacements` first. If it would help everyone, send it to the maintainer (or open a merge request) so it goes into the next version of the glossary.

## Troubleshooting

- **Nothing happens when I hold the key:** check that Accessibility is on for VoiceAssistant (menu → **Check Permissions**). After installing a new version, macOS sometimes needs the switch turned off and on again.
- **The text appears in the wrong language:** set `languages` to only the languages you actually speak.
- **A term is always wrong:** add a replacement (see above).
- **Something else:** menu → **Open Log**. Every utterance is logged with its timing and text; send the relevant lines to the maintainer.

---

## For the maintainer

Building needs only the Xcode command line tools (`xcode-select --install`), not the full Xcode.

```bash
scripts/create-signing-cert.sh   # once: local signing certificate "VoiceAssistant Dev"
scripts/build-app.sh             # build/VoiceAssistant.app
scripts/package.sh               # dist/VoiceAssistant-<version>.zip for the group
```

- **Signing:** builds are signed with the self-signed "VoiceAssistant Dev" certificate from your login keychain. macOS ties permissions to that certificate, so colleagues keep their Microphone and Accessibility permissions when they install a new version built by the same person. Do not recreate the certificate, or everyone has to grant the permissions again.
- **Releasing:** bump `VERSION`, run `scripts/package.sh`, share the zip.
- **Testing without the hotkey or permissions:**

  ```bash
  swift build -c release
  .build/release/VoiceAssistant --transcribe a.wav b.m4a        # transcribe files with the current settings
  .build/release/VoiceAssistant --simulate long.wav              # replay a file in real time through the live pipeline
  VA_DEBUG=1 .build/release/VoiceAssistant --transcribe a.wav   # also print Whisper's per-segment details
  ```

- **Code map** (`Sources/VoiceAssistant/`): `AppDelegate` (menu bar, permissions, flow), `DictationSession` (live preview, commits at pauses, final text), `Transcriber` (WhisperKit, language detection, text cleanup), `AudioRecorder`, `HotkeyMonitor`, `TextInserter` (clipboard + ⌘V), `Overlay`, `Config` (settings and glossary).

## Roadmap

- [x] Hold to talk → local Whisper → paste at the cursor
- [x] Live preview while speaking; long dictation finalized at pauses
- [x] Per-utterance language detection among your languages
- [x] Shared MRI glossary + personal additions
- [ ] Optional local LLM post-processing (context-aware term fixes, filler words)
