# Loki (Local Toolkit)

> **Loki ("Local Toolkit") is a 100% on-device macOS toolkit — Writing, Voice Dictation, Keep Awake, Clipboard History, Windows, and Prompts — that operates directly at your typing caret with zero external data processing, zero cloud APIs, and zero telemetry (crash reports aside, which you can turn off).**

---

## Why Loki Instead of Grammarly or Wispr Flow?

| Capability | Grammarly / Wispr Flow | **Loki (Local Toolkit)** |
| :--- | :--- | :--- |
| **Where Your Data Goes** | Streams your keystrokes, documents, and raw microphone voice audio to remote cloud servers | **100% On-Device.** Your text, voice and copies never leave your Mac (only crash reports do, and you can turn them off). Works completely offline (airplane mode, air-gapped networks) |
| **Screen-Context-Aware Dictation + 2-Pass On-Device LLM** | Wispr Flow sends audio + context to cloud LLMs | **Two-Stage On-Device Pipeline:**<br>1. **On-Device Screen Context (`ScreenContext`):** Reads visible vocabulary from the active window on-device (never password fields) so technical jargon, variable names, and teammates' names are recognized accurately.<br>2. **On-Device Speech + Second-Pass On-Device LLM:** Apple's on-device `SpeechAnalyzer` / `SFSpeechRecognizer` transcribes your voice instantly, then (when Cleanup is enabled) passes the raw transcript + screen vocabulary through your **on-device LLM (`Gemma 4` / `Apple Intelligence`)** to strip filler words (`um`, `uh`), fix grammar, and match exact on-screen spelling — guarded by `isFaithfulCleanup` so it never hallucinates or answers questions |
| **Code, Links & Mention Protection** | Often mangles `@mentions`, `#channels`, URLs, or inline code | **Cryptographic-Grade Span Masking (`ProtectedText`):** Before any rewrite, URLs, emails, `@mentions`, `#channels`, inline `` `code` ``, and fenced code blocks are masked as `⟦n⟧` placeholders so the model never sees or alters them. If any placeholder is dropped, the rewrite is refused |
| **Memory & CPU Footprint** | Always-on Electron/background daemons consuming hundreds of MBs of RAM and continuous CPU | **On-Demand Module & Engine Architecture:** Native Swift + AppKit (`~31 MB` RSS, `0.0–0.4%` idle CPU). Disable any module and its timers, event taps, and observers are completely torn down. Turn off Writing and Voice Cleanup and the on-device model process ends (`0 MB` model RAM) |
| **Subscription Cost** | $12–$30 / month per tool | **Free, open, and 100% yours on your Mac** |

---

## System Requirements

| Requirement | **Minimum** | **Recommended (Suggested)** |
| :--- | :--- | :--- |
| **Processor** | Apple Silicon **M1** | Apple Silicon **M2 / M3 / M4** (Pro / Max or base) |
| **Unified Memory (RAM)** | **8 GB** (using built-in *Apple Intelligence* or *Gemma 4 E2B 4-bit*, which uses `~2.8 GB RAM` only while Writing or Voice Cleanup is active) | **16 GB+** (effortlessly keeps *Gemma 4 E2B* `~2.8 GB` or *Gemma 4 E4B* `~4.5 GB` resident in unified memory alongside heavy IDEs) |
| **macOS Version** | **macOS 14.0 (Sonoma)** or later | **macOS 26.0 (Tahoe)** or later (unlocks zero-overhead built-in `FoundationModels` *Apple Intelligence* and `SpeechAnalyzer` on the Apple Neural Engine) |
| **Disk Space** | **~50 MB** (app only, using built-in *Apple Intelligence*) or **~2.3 GB** (with *Gemma 4 E2B 4-bit* cached) | **~5.5 GB** free (to cache both *Gemma 4 E2B 4-bit* and *Gemma 4 E4B 4-bit* in `~/.cache/huggingface/hub`) |

---

## Six On-Device Modules (Enable Only What You Need)

Every module in Loki has an independent master switch. **Off means truly off** — zero background timers, zero event taps, zero memory overhead:

### 1. Writing (`⌥Space`, `Right ⌥` tap / double-tap)
- **Caret-Anchored Rephrase Card (`⌥Space`, `⌥\`, `⌘⇧G`):** Opens a non-activating translucent card right at your typing cursor without stealing window focus.
- **Right ⌥ Gestures:**
  - **Single-tap `Right ⌥`:** Shows one ready rewrite per tone (*Fix & Polish*, *Professional*, *Concise*, *Casual*) at the caret.
  - **Double-tap `Right ⌥`:** Instant in-place grammar & typo quick-fix with verified target-range checking (`verifiedTargetRange`).
- **Floating Field Icon:** Sits just outside your preferred corner of any focused text field (`Bottom-Right`, `Bottom-Left`, `Top-Right`, `Top-Left`, or `Next to Cursor`); automatically ignores read-only views (`Terminal`, `Console`, `<textarea readonly>`) and password fields.

### 2. Voice Dictation (`Right ⌘` hold / double-tap, `⌥D`)
- **Hold `Right ⌘` to talk**, release to insert at the caret; or **double-tap `Right ⌘`** for hands-free dictation.
- **Dedicated Built-In Mic Pipeline (`MicrophoneCapture`):** Binds directly to the Mac's built-in microphone via `AVCaptureSession` on a dedicated serial queue so Bluetooth headphones (AirPods) are never forced into low-quality HFP call audio.
- **Auto-Mute Speaker Playback (`OutputMuter`):** Automatically mutes active speaker audio while dictating so music or videos aren't transcribed, and restores volume on release (with crash-recovery unmute on next launch).
- **Screen-Context Vocabulary + Optional On-Device LLM Second Pass:** Biases speech recognition toward names and terms visible in your active window, then optionally polishes grammar and strips filler words using your on-device model.

### 3. Keep Awake (`⌥K`, `loki://keep-awake/…`)
- **Zero-Process IOKit Power Assertions:** Holds `PreventUserIdleSystemSleep` (`-i`) and `PreventUserIdleDisplaySleep` (`-d`, automatically dropped while the screen is locked so the display can sleep while background jobs keep running).
- **Smart Sessions & Rules:** Keep awake *Indefinitely*, for *15m – 8h*, *Until a clock time*, *While an app runs*, *When an external display is connected*, *On power adapter*, or **While an AI agent is working** (automatically detects active turns in **Claude Code** and **Codex**).
- **Closed-Lid Mode ("Keep awake when lid is closed"):** Optional one-time authorized helper (`/etc/sudoers.d/loki-keepawake`) that keeps background tasks and AI agents running even with the MacBook lid closed, backed by **three automatic safety stops**:
  1. **Thermal Protection:** Stops immediately (`Stopped · Mac running hot`) and restores normal sleep if `ProcessInfo.thermalState` reaches `.serious` or `.critical`.
  2. **Battery Floor & Low Power Mode:** Stops automatically when battery hits your floor (default `10%`) or enters Low Power Mode on battery.
  3. **Quit & Crash Fail-Safe:** Resets `pmset -a disablesleep 0` on app quit and on launch whenever Keep Awake is not holding lid sleep.

### 4. Clipboard History (`⌥V`)
- **Non-Activating Caret Popup (`⌥V`):** Type to search, `↑↓` (`⌃N`/`⌃P`) to select, `Return` to paste (`⇧Return` plain text, `⌥Return` copy only), `⌘1–9` quick-paste, `⌘P` pin, two-step `⌥⌫` delete, and **`⌥1–4` to rewrite any copied text in a tone on-device** before pasting.
- **Rich Formats & Deduplicated Blob Store:** Captures plain text, RTF/HTML, images, files, and hex colors.

### 5. Windows (`⌥W`, `⌃⌥` shortcuts, screen-edge drag)
- **Visual Layout Picker (`⌥W`):** Opens a non-activating floating layout grid where a single key (`←`, `→`, `↑`, `↓`, `↩`, `A`, `C`, `⌫`, `1–9`, `[`, `]`) or click snaps the active window.
- **17 Layouts, Split Gaps & Cycling:** Halves (with 2.5s repeated-press cycling `1/2 → 2/3 → 1/3`), quarters, thirds, two-thirds, maximize, almost maximize, center, restore, and multi-display moves with configurable outer/inner split gaps (`0–16 pt`) and screen-edge drag-to-snap.

### 6. Prompts (`⌥P`)
- **Saved Prompt Library & Caret Popup (`⌥P`):** Save reusable prompts by category (*Coding*, *Review*, *Writing*, *Analysis*, *General*), pin favorites, and press `⌥P` in any app to search and paste directly at your typing caret (`↩` paste, `⌥↩` copy, `⌘1–9` quick-paste, `⌘P` pin, two-step `⌥⌫` delete).

---

## Security & Privacy Architecture

1. **100% On-Device Inference:** All model inference runs on your Mac, in Loki's own model process (Apple Silicon MLX via mlx-swift) or macOS `FoundationModels`. Zero external network requests and zero telemetry, except crash reports: when Loki or its model process crashes, official builds send the crash details (never your text) to Sentry; builds you make from source send nothing. Turn it off in Settings › About Loki.
2. **Password & Secret Exclusion:**
   - `AccessibilityService.isSecureField` strictly blocks reading or decorating any `AXSecureTextField`.
   - `ClipboardCapture` automatically skips concealed/transient pasteboard items (`org.nspasteboard.ConcealedType`, `TransientType`, `AutoGeneratedType`) and copies made inside password managers (**1Password**, **Apple Passwords**, **Keychain Access**, **Bitwarden**, **KeePassXC**, **LastPass**, **Dashlane**, **Enpass**, **NordPass**).
3. **Owner-Only Storage (`0o600` / `0o700`) & Backup Exclusion:**
   - `~/Library/Application Support/Loki/` is created with `0o700` permissions.
   - Both `history.json` and `clipboard.json` (plus `Clipboard/` blobs) are written with `0o600` owner-only permissions and `isExcludedFromBackup = true` so sensitive history is never swept into Time Machine or cloud backups.
4. **Transparent Permissions Page:** A dedicated **Permissions** page in the main window shows live grant status for *Accessibility*, *Microphone*, *Speech Recognition*, and the optional *Closed-Lid Sleep Helper*, explaining both **why each permission is needed** and its **on-device privacy boundary**.

---

## On-Device Models

Open **Loki → Models** to download, switch, or remove models with one click:

| Model | Download Size | Unified Memory | Best For |
| :--- | :--- | :--- | :--- |
| **Apple Intelligence (On-Device)** | Built-in (`0 GB`) | System Shared | Zero-download, zero-RAM-overhead rewrites on macOS 26+ |
| **Gemma 4 E2B Instruct (4-bit)** | `3.6 GB` | `~2.8 GB RAM` | **Recommended** · Fast, accurate grammar fixes and tone rewrites |
| **Gemma 4 E4B Instruct (4-bit)** | `5.2 GB` | `~4.5 GB RAM` | **High Reasoning** · Deeper nuance for longer passages on 16 GB+ Macs |

> **Automatic Memory Management:** Loki's model process starts when you start typing (or select text, dictate with cleanup, or ask for a rewrite) and ends after 10 minutes unused, giving back about 2.7 GB. It doesn't start while macOS is short of memory. While it loads, Apple Intelligence answers (when your Mac has it), so rewrites don't wait; without it, the first rewrite after a break waits a few seconds. Turning off both **Writing** and **Voice Cleanup** stops it right away. To keep it loaded all the time instead, turn off **Free memory when unused** on the Models page.

---

## Install

1. Download `Loki-<version>.zip` from the [latest release](https://github.com/uday-a/loki-app/releases/latest) and unzip it.
2. Move `Loki.app` to your Applications folder.
3. This beta isn't notarized by Apple yet, so macOS blocks the first open. Open it once with right-click › **Open**, or go to System Settings › Privacy & Security and choose **Open Anyway**.
4. Allow Accessibility when Loki asks. It needs this to read and replace the text at your caret.

## Updates

Loki checks this repository's latest release for new versions. On the second launch it asks before checking on its own; you can change that or check by hand in Settings › About, or from the menu bar icon. An update check downloads a small file from GitHub and nothing else.

## Quick Start

```bash
# Build and launch the signed release app bundle (Loki.app).
# Your own build sends no crash reports: it has no Sentry DSN unless you set SENTRY_DSN.
./scripts/build_app.sh
open Loki.app

# Run the full test suite (Swift Testing)
swift test -Xswiftc -load-plugin-library -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib
```

---

## Removing Loki

Dragging Loki to the Trash leaves a few things behind. To remove all of it:

1. In Loki, before quitting: turn **Redact** off (Claude Code and Codex go back to their own settings), and in **Permissions** click **Remove helper…** next to Closed-Lid Mode if you set it up.
2. Quit Loki and move `Loki.app` to the Trash.
3. Remove what is left:

```bash
# Your data: history, clipboard, snippets, settings, saved secrets
rm -rf ~/Library/Application\ Support/Loki ~/.loki
defaults delete com.uday.loki

# Fan control helper, only if you turned fan control on
# (a downloaded build: switch Loki off under System Settings › General › Login Items instead)
sudo launchctl bootout system/com.uday.loki.fan-helper
sudo rm -f /Library/PrivilegedHelperTools/com.uday.loki.fan-helper /Library/LaunchDaemons/com.uday.loki.fan-helper.plist

# Closed-Lid Mode rule, if step 1 was skipped
sudo pmset -a disablesleep 0
sudo rm -f /etc/sudoers.d/loki-keepawake
```

Downloaded models live in `~/.cache/huggingface/hub` (folders starting `models--`). Other apps may use the same folder, so delete only the models you got through Loki.

---

## Default Shortcuts (All Rebindable in Settings)

| Shortcut | Action |
| :--- | :--- |
| **`Right ⌥` tap / double-tap** | Tap: tone suggestions at caret · Double-tap: instant in-place grammar fix |
| **`Right ⌘` hold / double-tap** | Hold: push-to-talk voice dictation · Double-tap: hands-free dictation |
| **`⌥V`** | Open Clipboard History popup at the caret (`⌥1–4` rewrites item in a tone) |
| **`⌥W`** | Open Window Layout Picker HUD (`⌃⌥` direct tiling shortcuts also enabled) |
| **`⌥P`** | Open Saved Prompts popup at the caret (`⌘1–9` quick-paste, `⌘P` pin) |
| **`⌥Space`** *(opt-in)* | Open the Rephrase Card at the caret |
| **`⌥D`** *(opt-in)* | Start / stop voice dictation |
| **`⌥K`** *(opt-in)* | Toggle Keep Awake on / off |


## Acknowledgements

Loki is built on these open-source projects. The app lists all of them with their licence texts in Settings › About Loki › Open-source licences (`Resources/Acknowledgements.txt`, completed with every package's licence at build time).

- [MLX Swift](https://github.com/ml-explore/mlx-swift) and [MLX Swift LM](https://github.com/ml-explore/mlx-swift-lm) by Apple · MIT
- [swift-transformers](https://github.com/huggingface/swift-transformers) and [swift-huggingface](https://github.com/huggingface/swift-huggingface) by Hugging Face · Apache 2.0
- [FluidAudio](https://github.com/FluidInference/FluidAudio) · Apache 2.0, [Sparkle](https://github.com/sparkle-project/Sparkle) · MIT, [Sentry](https://github.com/getsentry/sentry-cocoa) · MIT
- [LanguageTool](https://languagetool.org) grammar rules and dictionaries · LGPL 2.1 or later
- Models, downloaded on your Mac when you choose them: [Gemma](https://ai.google.dev/gemma) by Google, 4-bit MLX builds by [mlx-community](https://huggingface.co/mlx-community) · [Gemma Terms of Use](https://ai.google.dev/gemma/terms); [Parakeet Ultra](https://huggingface.co/FluidInference/parakeet-ultra-coreml) (NVIDIA Parakeet TDT v3, post-trained by moondream) · CC BY 4.0

## License

[MIT](LICENSE) © 2026 [Uday](https://github.com/uday-a)

If you build on Loki, a credit and a link back are appreciated.
