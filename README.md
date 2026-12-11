<p align="center">
  <img src="Resources/AppIcon-1024.png" width="120" alt="Loki icon">
</p>

<h1 align="center">Loki</h1>

<p align="center">
  <b>A local toolkit for your Mac.</b><br>
  Writing help, voice dictation, clipboard history, window snapping and more, at your typing caret.<br>
  Your text and voice stay on your Mac.
</p>

<p align="center">
  <a href="https://github.com/uday-a/loki-app/releases/latest"><img src="https://img.shields.io/github/v/release/uday-a/loki-app?label=download&color=2ea44f" alt="Download the latest release"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B%20·%20Apple%20Silicon-black" alt="macOS 14 or later, Apple Silicon">
  <a href="LICENSE"><img src="https://img.shields.io/github/license/uday-a/loki-app" alt="MIT licence"></a>
  <a href="https://github.com/sponsors/uday-a"><img src="https://img.shields.io/badge/sponsor-%E2%99%A5-ea4aaa?logo=githubsponsors&logoColor=white" alt="Support Loki"></a>
</p>

<p align="center">
  <a href="https://lokiapp.app">Website</a> ·
  <a href="https://github.com/uday-a/loki-app/releases/latest">Download</a> ·
  <a href="#build-from-source">Build from source</a> ·
  <a href="https://github.com/uday-a/loki-app/issues">Report a problem</a>
</p>

<p align="center">
  <img src=".github/assets/dashboard.png" width="880" alt="Loki's dashboard">
</p>

## What's inside

| Module | What it does | Shortcut |
| :--- | :--- | :--- |
| **Writing** *(beta)* | Rewrite or fix the text you're typing, in place, from any app. | Tap `Right ⌥` for suggestions, double-tap for a quick fix |
| **Voice** | Dictate at the caret. Speech recognition runs on your Mac. | Hold `Right ⌘` to talk, double-tap for hands-free |
| **Keep Awake** | Stop your Mac from sleeping: for a while, until a time, while an app runs, or while an AI coding agent is working. | `⌥K` *(opt-in)* |
| **Clipboard** | Searchable copy history for text, images, files and colours. | `⌥V` |
| **Windows** | Snap and tile windows from a picker, shortcuts, or by dragging to a screen edge. | `⌥W` |
| **Prompts** | A library of saved prompts, pasted at the caret. | `⌥P` |
| **Redact** *(beta)* | Hides API keys and tokens from what Claude Code and Codex send. | |

Plus utilities: App Manager, Disk Analyzer, System Stats, Power and Dev Monitor.

Every module has its own switch, and off means off: its timers, key listeners and memory go away. Every shortcut can be changed in Settings.

## Why Loki

- **It runs on your Mac.** Writing and Voice use a model on your Mac (Gemma through Apple's MLX, or Apple Intelligence). They work offline.
- **It works where you type.** Loki opens at your caret in any app and never takes focus away from what you're writing.
- **It leaves links and code alone.** URLs, emails, @mentions, #channels and code are hidden from the model before a rewrite. If one would be lost, the rewrite is refused.
- **It's light.** A native Swift app, about 31 MB of memory and close to 0% CPU when idle. The model loads when you start typing and unloads after 10 minutes unused.
- **It's free and open.** MIT licence, no account, no subscription.

## Install

1. Download `Loki-<version>.zip` from the [latest release](https://github.com/uday-a/loki-app/releases/latest) and unzip it.
2. Move `Loki.app` to your Applications folder.
3. This beta isn't notarized by Apple yet, so macOS blocks the first open. Open it once with right-click › **Open**, or go to System Settings › Privacy & Security and choose **Open Anyway**.
4. Allow Accessibility when Loki asks. It needs this to read and replace the text at your caret.

**Updates.** Loki checks this repository's latest release for new versions. It checks on its own about once a day and installs a new version when Loki next quits; you can turn either off or check by hand in Settings › About, or from the menu bar icon. An update check downloads a small file from GitHub and nothing else.

## Requirements

| | Minimum | Recommended |
| :--- | :--- | :--- |
| **Mac** | Apple Silicon (M1) | M2 or later |
| **Memory** | 8 GB | 16 GB or more |
| **macOS** | 14 Sonoma | 26 Tahoe (adds Apple Intelligence and the newer speech engine) |
| **Disk** | About 50 MB with Apple Intelligence | About 5.5 GB with both Gemma models |

## Models

Open **Loki › Models** to download, switch or remove a model.

| Model | Download | Memory | Best for |
| :--- | :--- | :--- | :--- |
| **Apple Intelligence** | Built in | Shared with macOS | No download, macOS 26 or later |
| **Gemma 4 E2B (4-bit)** | 3.6 GB | About 2.8 GB | Recommended · fast grammar fixes and tone rewrites |
| **Gemma 4 E4B (4-bit)** | 5.2 GB | About 4.5 GB | Longer passages on Macs with 16 GB or more |

The model starts when you start typing, select text, or dictate with cleanup, and ends after 10 minutes unused, giving back about 2.7 GB. It doesn't start while macOS is short of memory. While it loads, Apple Intelligence answers when your Mac has it. To keep the model loaded all the time, turn off **Free memory when unused** on the Models page.

## Privacy

- **On your Mac.** Writing and Voice run on your Mac. No text, audio or clipboard content is sent anywhere.
- **Crash reports only.** When Loki or its model process crashes, official builds send the crash details, never your text, to Sentry. Turn it off in Settings › About Loki. Builds you make from source send nothing.
- **Passwords are skipped.** Loki never reads password fields, and Clipboard skips copies marked as secret and copies made in password managers.
- **Your data is yours.** History, clipboard and saved prompts live in `~/Library/Application Support/Loki`, readable only by your user and left out of backups.
- **Nothing hidden.** The Permissions page shows what Loki has been granted and why it needs each one. No accounts, no ads, no analytics.

## Build from source

You need a Mac with Apple Silicon, Xcode's command line tools and, for the release bundle, Xcode's Metal Toolchain (`xcodebuild -downloadComponent MetalToolchain`).

```bash
git clone https://github.com/uday-a/loki-app.git
cd loki-app

# Release build → Loki.app. Your own build sends no crash reports.
./scripts/build_app.sh
open Loki.app
```

For development:

```bash
swift build          # debug build, also builds the model process
swift run Loki       # run from source

# Tests (Swift Testing)
swift test -Xswiftc -load-plugin-library -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib
```

The code is one Swift package: the app in `Sources/Loki` (shared pieces in `Core/`, one folder per module in `Modules/`), the model process in `Sources/LokiModel`, the grammar rules in `Sources/LokiGrammar`, and the fan control helper in `Sources/LokiFanHelper`.

## Removing Loki

Dragging Loki to the Trash leaves a few things behind. To remove all of it:

1. In Loki, before quitting: turn **Redact** off (Claude Code and Codex go back to their own settings), and in **Permissions** click **Remove helper…** next to Closed-Lid Mode if you set it up.
2. Quit Loki and move `Loki.app` to the Trash.
3. Remove what is left:

```bash
# Your data: history, clipboard, prompts, settings, saved secrets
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

## Support Loki

Loki is free and stays free. If it saves you time, you can help keep it going:

<a href="https://github.com/sponsors/uday-a"><img src="https://img.shields.io/badge/Sponsor%20Loki-on%20GitHub-ea4aaa?style=for-the-badge&logo=githubsponsors&logoColor=white" alt="Sponsor Loki on GitHub"></a>

A star on this repository, a bug report or an idea in [Issues](https://github.com/uday-a/loki-app/issues) helps just as much.

## Acknowledgements

Loki is built on these open-source projects. The app lists all of them with their licence texts in Settings › About Loki › Open-source licences.

- [MLX Swift](https://github.com/ml-explore/mlx-swift) and [MLX Swift LM](https://github.com/ml-explore/mlx-swift-lm) by Apple · MIT
- [swift-transformers](https://github.com/huggingface/swift-transformers) and [swift-huggingface](https://github.com/huggingface/swift-huggingface) by Hugging Face · Apache 2.0
- [FluidAudio](https://github.com/FluidInference/FluidAudio) · Apache 2.0, [Sparkle](https://github.com/sparkle-project/Sparkle) · MIT, [Sentry](https://github.com/getsentry/sentry-cocoa) · MIT
- [LanguageTool](https://languagetool.org) grammar rules and dictionaries · LGPL 2.1 or later
- Models, downloaded on your Mac when you choose them: [Gemma](https://ai.google.dev/gemma) by Google, 4-bit MLX builds by [mlx-community](https://huggingface.co/mlx-community) · [Gemma Terms of Use](https://ai.google.dev/gemma/terms); [Parakeet Ultra](https://huggingface.co/FluidInference/parakeet-ultra-coreml) (NVIDIA Parakeet TDT v3, post-trained by moondream) · CC BY 4.0

## License

[MIT](LICENSE) © 2026 [Uday](https://github.com/uday-a)

The Loki name and icon are not covered by the MIT licence. Modified versions must use a different name and icon.

If you build on Loki, a credit and a link back are appreciated.
