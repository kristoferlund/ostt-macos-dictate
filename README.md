# OSTT Dictation for macOS

Hold a key, speak, and [OSTT](https://ostt.ai) transcribes your words with the model you chose, local or cloud, and pastes them into the app you are using. In apps you choose, dictation can also take instructions: an AI agent you already use tidies up your words or writes the reply, optionally looking at a screenshot of the window.

It is the macOS counterpart of the [OSTT dictation plugin for Omarchy](https://github.com/kristoferlund/ostt-omarchy-dictate), and lives in the menu bar.

## Requirements

- macOS 14 or later.
- [OSTT](https://ostt.ai/guide/installation) 0.0.32 or later, from Homebrew (`brew tap kristoferlund/ostt && brew install ostt`). The setup window offers to install it.

## Install

Open the DMG and drag **OSTT Dictation** into Applications, then open it from there. The build is not notarized by Apple, so the first time macOS refuses to open it: go to **System Settings > Privacy & Security** and click **Open Anyway**. A DMG downloaded with `gh` (`gh release download --repo kristoferlund/ostt-macos-dictate`) is not quarantined and opens directly.

## Setup

On first launch a window lists what dictation needs, and ticks each off as it is done:

| Item | Why |
| --- | --- |
| OSTT | The speech-to-text program dictation runs. **Install…** runs Homebrew in Terminal. |
| Transcription model | **Choose…** runs `ostt model` in Terminal. |
| Microphone | To hear you. |
| Accessibility | To notice the hold-to-talk key and paste into the focused app. |
| Screen Recording (optional) | To send a screenshot of the window in the apps you choose. |
| Context-aware dictation (optional) | Adds the Ghostwriter and Text cleanup actions to `~/.config/ostt/ostt.toml`, for the agent and model you pick. **Change…** switches them to another agent or model later; an action you have edited in `ostt.toml` is left as it is. |

**Allow…** shows macOS's own prompt, or opens the right pane of System Settings. The window opens again whenever something required is missing, and from **Setup…** in the menu bar card.

## Dictate

| Key | Action |
| --- | --- |
| Hold Right Option | Record while held, paste on release |
| The start/stop shortcut | Start recording, or stop and paste |
| Esc while dictating | Cancel |

While you speak, a pill at the bottom of the screen shows your level between two buttons: ✕ cancels, and ✓ stops and transcribes. It never takes focus, so the text lands in the app you were typing in.

Right Option also types characters such as `@` and `é`. Typing with it held, or a tap shorter than 0.3 seconds, cancels instead of pasting.

The microphone in the menu bar shows the state: dimmed when idle, red while recording, an hourglass while transcribing, and crossed out for 15 seconds after a failure, with the error in its tooltip and a notification.

## The Menu Bar Card

Click the microphone for the card:

- **Apps** lists the running apps and any already set up. Expand one to choose a processing action for dictation in it, and whether to send a screenshot of its window. Every other app gets plain transcription.
- **Hold to talk** picks the key: Right Option, Right Command, Right Control, Fn (Globe), or off.
- **Start/stop** records a shortcut: click it, then press the keys. Esc stops recording one, Delete clears it.
- **Open at login**, **Setup…** and **Quit**.

Settings are kept in the app's user defaults (`defaults read io.github.kristoferlund.ostt-dictate`), with apps listed by bundle identifier.

## Context-Aware Dictation

Dictation in an app with an action runs `ostt transcribe <recording> --process <action>`, plus `--attach <screenshot>` when the screenshot is on. The agent runs with its tools switched off, so text on screen cannot make it run commands or touch files. The setup offers only agents that read your words from stdin, where other users on the Mac cannot see them. [Agents](https://ostt.ai/reference/agents) describes how each one runs.

If the agent fails, OSTT pastes your words as it heard them, and a notification says why and how to process them again. If an app's action is missing, that dictation falls back to plain transcription; if the screenshot fails, the action runs without it. Both come with a notification. macOS applies a Screen Recording permission when the app next starts, so quit and reopen OSTT Dictation after allowing it.

The screenshot is of the app's frontmost window only, as a JPEG. It and the recording are kept in the per-user temporary folder until the dictation finishes.

## Build

The app is a Swift package with no Xcode project. The Xcode command line tools are enough (`xcode-select --install`); the full Xcode is not needed:

```bash
swift test
scripts/build-app.sh 0.1.0
```

`build/` then holds `OSTT Dictation.app` and the DMG. A local build is signed ad hoc, so macOS asks for its permissions again after each one.

GitHub Actions builds both on every push, and attaches the DMG to a release for each `v*` tag. It signs the app with the self-signed certificate in the `SIGNING_KEY` and `SIGNING_CERT` secrets (PEM), using [rcodesign](https://github.com/indygreg/apple-platform-rs). Every build signed with that certificate meets the same designated requirement, so an update keeps the permissions macOS granted. Without the secrets, CI signs ad hoc too.
