# Loki

**Loki (Local Toolkit) is a macOS toolkit that works at your typing caret and runs on your Mac.** Writing help and voice dictation use an on-device model (Gemma via Apple's MLX, or Apple Intelligence). Your text and voice never go to a cloud service.

> **Open source soon.** This repository will hold Loki's full source code. For now it hosts the releases and the update feed.

## What's inside

| Module | What it does |
| :--- | :--- |
| **Writing** *(beta)* | Rewrite or fix the text you're typing, in place, from any app. Tap Right ⌥ for suggestions, double-tap for a quick fix. |
| **Voice** | Dictate at the caret: hold Right ⌘ to talk. Speech recognition runs on your Mac. |
| **Keep Awake** | Stop your Mac from sleeping: for a while, until a time, while an app runs, or while an AI coding agent is working. |
| **Clipboard** | Searchable copy history with ⌥V. |
| **Windows** | Snap and tile windows with ⌥W, shortcuts, or by dragging to a screen edge. |
| **Prompts** | A library of saved prompts, pasted at the caret with ⌥P. |
| **Redact** *(beta)* | Hides API keys and tokens from what Claude Code and Codex send, on your Mac. |

Plus utilities: App Manager, Disk Analyzer, System Stats, Power, and Dev Monitor. Every module has its own switch; off means off.

## Requirements

- Apple Silicon Mac (M1 or later)
- macOS 14 Sonoma or later (macOS 26 for Apple Intelligence)
- 8 GB RAM minimum, 16 GB recommended for the larger local model

## Install

1. Download `Loki-<version>.zip` from the [latest release](https://github.com/uday-a/loki-app/releases/latest) and unzip it.
2. Move `Loki.app` to your Applications folder.
3. This beta isn't notarized by Apple yet, so macOS blocks the first open. Open it once with right-click › **Open**, or go to System Settings › Privacy & Security and choose **Open Anyway**.
4. Allow Accessibility when Loki asks. It needs this to read and replace the text at your caret.

## Updates

Loki checks this repository's latest release for new versions. On the second launch it asks before checking on its own; you can change that or check by hand in Settings › About, or from the menu bar icon. An update check downloads a small file from GitHub and nothing else.

## Privacy

- Writing and Voice run on your Mac. No text, audio or clipboard content is sent anywhere.
- History, clipboard and saved prompts are stored only on your Mac, readable only by your user.
- No accounts, no ads, no analytics.

## Feedback

Open an [issue](https://github.com/uday-a/loki-app/issues) for bugs and ideas.
