# AGENTS.md — TTS

Offline macOS text-to-speech app and CLI (`tts`) using Apple's Siri neural voices via `osascript` + `AVSpeechSynthesizer` + bundled LAME MP3 encoder (`vendor/lame`, the app's Save MP3). No Xcode project; `./build` compiles directly with `swiftc`.

## Architecture

- `tts` (`Contents/Resources/tts`) — standalone JXA (`#!/usr/bin/osascript -l JavaScript`) CLI and `--serve` worker: voice discovery & ranking, 4-stage Russian/Ukrainian number/case/unit normaliser (`ROLE` + `NOUNCASE`), Latin-letter lines read by the English voice, clause pause splitting (`joins`), WAV, AIFF and M4A output, MP3 through `ffmpeg`.
- `pronounce.json` (`Contents/Resources/pronounce.json`, beside `tts`, which finds it by its own resolved path) — the pronunciation dictionary per language (`pre` regex rules before the number step: AM/PM times, GPT-4, USB-C; then whole-word `phrases`, case-sensitive `acronyms`, case-insensitive `words`); only `ru` has entries. A paragraph without a Latin letter skips it. A change is checked with `tts -t` on real text before and after.
- `app.swift`, `window.swift` — AppKit main window (resizable; its minimum is measured from the controls), menu bar, file open/drop.
- `engine.swift`, `speech.swift`, `voices.swift`, `player.swift`, `text.swift`, `mp3.swift` — bridge to `Resources/tts --serve`, live playback, LAME MP3 encoding.
- `nowplaying.swift` — the ⏯ key, headphones and Control Center's Now Playing: play, pause, ±15 seconds.
- `cli.swift` — `tts-cli` (symlink to `Contents/MacOS/TTS`): the window's controls and menu items as commands (`status`, `start`/`stop`, `open FILE|-`, `play`/`pause`, `back`/`forward`, `speed`, `size`, `voices`, `voice`, `sample`, `save FILE.mp3`, `update`), nothing more; settings (its defaults) and `status` work without the app running, `start` and `open` launch it, the rest acts on the running window. Handler: `MainWindow.control` (end of `window.swift`).
- `control.swift` — `0600` Unix socket in the user temp folder, peer checked against the app's designated requirement (`LOCAL_PEERTOKEN`, as Grids); one command line in, answer lines `<state> <text>` out, closed after the last.
- `updates.swift` — Sparkle 2.10.1 updater; its user driver passes everything to Sparkle's standard window, except a check asked by `tts-cli update`, which it answers itself (install) and reports over the socket.
- `icon.swift` — 11-bar waveform icon generator (bar heights measured from a recording).

## Build & Test

- `./build` — `VERSION=0.0 FEED=http://127.0.0.1:PORT/appcast.xml ./build` only for the local update test. Builds ad-hoc signed `TTS.app` (`-target arm64-apple-macos13.0`). Works with Xcode Command Line Tools alone (`iconutil` fallback). Full Xcode is used for `Assets.car` (required when `SIGN_ID` is set).
- Run `tts -t FILE` to verify Russian/Ukrainian text normalisation without synthesizing audio.

## Invariants

- **Why `osascript` for Siri voices**: macOS exposes `com.apple.ttsbundle.siri_*` neural voices only to Apple-signed binaries (`/usr/bin/osascript`), never to third-party compiled binaries or `/usr/bin/say`.
- **Zero network**: offline synthesis; only Sparkle update checks use the network.
- **Customizing locally**: edit `pronounce.json` (how a word is said) or `tts` (normaliser rules, voice ranking, pause lengths) or Swift UI files, run `./build`, replace `/Applications/TTS.app`.
