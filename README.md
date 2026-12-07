# OSTT Dictation for macOS

Hold a key, speak, and [OSTT](https://ostt.ai) transcribes your words with the model you chose, local or cloud, and pastes them into the app you are using. In apps you choose, dictation can also take instructions: an AI agent you already use tidies up your words or writes the reply, optionally looking at a screenshot of the window.

It is the macOS counterpart of the [OSTT dictation plugin for Omarchy](https://github.com/kristoferlund/ostt-omarchy-dictate), and lives in the menu bar.

## Requirements

- macOS 15 or later, on Apple Silicon or Intel.
- [OSTT](https://ostt.ai) CLI 0.0.32 or later. Setup can install it for you. The menu-bar app uses your CLI's models, credentials, and configuration.

## Install

Open the DMG, drag **OSTT Dictation** into Applications, and open it. Setup looks for `~/.local/bin/ostt` (the standard install location), then your login shell's PATH and common Homebrew locations. If OSTT is missing or too old, click **Install OSTT…** or **Update OSTT…** to run the official Bash installer in macOS Terminal. Setup detects the installed CLI without restarting. Nothing is installed automatically.

CI produces a test DMG **without Apple Developer credentials**, including for tagged prereleases. Download it from the workflow's **OSTT-Dictation** artifact, or from the tagged prerelease. Without Apple credentials it uses the existing self-signed identity when available, otherwise ad-hoc signing, and is **not notarized**. If macOS blocks the first launch, go to **System Settings > Privacy & Security > Open Anyway**. These builds are for testing, not friction-free public onboarding yet.

## Setup

The setup window starts with **Get started**: the four things dictation needs, each with a check mark once it is in place.

| Item | Why |
| --- | --- |
| OSTT command-line app | Does the recording, transcription and processing. **Install OSTT…** or **Update OSTT…** runs the official installer in Terminal. |
| Transcription model | On first setup, **Choose Model…** offers Parakeet Ultra, Whisper Small, and Whisper Base. Setup downloads and selects your choice. **Other Model…** opens the full OSTT picker in Terminal. If a model is already selected, Setup shows its name and a **Select Model…** button. |
| Microphone | To hear you. |
| Accessibility | To notice the hold-to-talk key and paste into the focused app. |

Below it are the settings:

- **Dictation keys:** **Hold to talk** picks the key (Right Option, Right Command, Right Control, Fn (Globe), or off). **Start/stop** records a shortcut: click it, then press the keys. Esc stops recording one, Delete clears it.
- **Typing:** **Live typing** types words as you speak with streaming models (on by default; apps with a processing action still stream in the background and paste the processed result on stop).
- **Context-aware dictation:** the Ghostwriter and Text cleanup actions and the agent they run on, and Screen Recording for sending a screenshot of the window. Neither an AI agent nor screenshot permission is needed for plain dictation. Actions you edited in `ostt.toml` are preserved.
- **General:** **Start at login** starts the menu-bar app when you sign in to your Mac.

**Allow…** shows macOS's own prompt, or opens the right pane of System Settings. The window opens again whenever something required is missing, and from the gear button in the menu bar card.

Signing and notarization do not pre-grant privacy permissions. Microphone access uses a standard consent prompt. Accessibility requires turning on OSTT Dictation in System Settings; setup opens the relevant pane and detects the change. Screen Recording is requested only from optional screenshot settings. A stable signing identity helps retain permissions across updates. Notification permission is deferred until the app first needs to send a notification.

The picker runs your installed `ostt model` in Terminal. You can also run that command yourself. Setup refreshes the selected model when it changes.

## Dictate

| Key | Action |
| --- | --- |
| Hold Right Option | Record while held, paste on release |
| The start/stop shortcut | Start recording, or stop and paste |
| Esc while dictating | Cancel |

While you speak, a pill at the bottom of the screen shows your level between two buttons: ✕ cancels, and ✓ stops and transcribes. It never takes focus, so the text lands in the app you were typing in.

When using a local streaming model (such as Parakeet v3, Parakeet Ultra, or Pianissimo) with plain dictation and **Live typing** enabled, committed words appear in the active window as you speak without touching your clipboard. If you switch to another window while speaking, live typing pauses automatically and catches up live if you return to the original window before stopping. If you finish in a different window — or if the active window cannot be positively verified — OSTT Dictation never auto-pastes into the wrong app; it copies the transcript to the clipboard and notifies you instead.

When a local model is selected, OSTT Dictation starts `ostt daemon` if needed and stops the daemon it started when you quit. If you have installed your own `launchd` service with `ostt daemon install`, the app leaves it running.

Right Option also types characters such as `@` and `é`. Typing with it held, or a tap shorter than 0.3 seconds, cancels instead of pasting.

The microphone in the menu bar shows the state: dimmed when idle, red while recording, an hourglass while transcribing, and crossed out for 15 seconds after a failure, with the error in its tooltip and a notification.

## The Menu Bar Card

Click the microphone for the card:

- **Apps** lists the running apps and any already set up. Expand one to choose a processing action for dictation in it, and whether to send a screenshot of its window. Every other app gets plain transcription.
- The buttons at the bottom open the OSTT docs (**?**), the setup window with all settings (gear), and quit the app.

Settings are kept in the app's user defaults (`defaults read io.github.kristoferlund.ostt-dictate`), with apps listed by bundle identifier.

## Context-Aware Dictation

Dictation in an app with an action runs `ostt transcribe <recording> --process <action>`, plus `--attach <screenshot>` when the screenshot is on. The agent runs with its tools switched off, so text on screen cannot make it run commands or touch files. The setup offers only agents that read your words from stdin, where other users on the Mac cannot see them. [Agents](https://ostt.ai/reference/agents) describes how each one runs.

If the agent fails, OSTT pastes your words as it heard them. A recording whose transcription or processing failed is kept in `~/Library/Application Support/OSTT Dictation/Recordings` for a week. If an app's action is missing, that dictation falls back to plain transcription; if the screenshot fails, the action runs without it. Both come with a notification. macOS applies a Screen Recording permission when the app next starts, so quit and reopen OSTT Dictation after allowing it.

The screenshot is of the app's frontmost window only, as a JPEG. Each dictation has its own private directory under `~/Library/Application Support/OSTT Dictation/Recordings/`, so cancelled screenshot work cannot overwrite another recording's context. Successful dictations are removed. Failed recordings and their context remain local until successful retry or explicit discard.

## Build

The app is a Swift package with no Xcode project. The Xcode command line tools are enough (`xcode-select --install`); the full Xcode is not needed:

```bash
swift test
scripts/build-app.sh 0.1.0
```

`build/` holds the universal `OSTT Dictation.app` and the DMG. Neither OSTT nor FFmpeg is bundled. The build checks both app architectures, system libraries, and the macOS 15.0 deployment target. CI smoke-tests the app on Apple Silicon and Intel.

Setup uses the official installer with `--no-deps`. OSTT releases before [native audio support](https://github.com/kristoferlund/ostt/pull/154) can still need FFmpeg for some transcription paths, including Berget realtime.

Local builds without a certificate are signed ad hoc, so macOS asks for permissions again after each one. Existing `SIGNING_KEY` and `SIGNING_CERT` PEM files still enable the self-signed development identity via `rcodesign`; that is **not** Apple Developer ID signing or notarization.

### Developer ID signing and notarization

This is optional for test builds. To enable notarization later, an active Apple Developer Program membership is required. Create/export a **Developer ID Application** certificate and private key as a password-protected `.p12`, then add these repository Actions secrets:

| Secret | Value |
| --- | --- |
| `DEVELOPER_ID_CERTIFICATE_P12` | Base64-encoded `.p12` containing the certificate and private key |
| `DEVELOPER_ID_CERTIFICATE_PASSWORD` | Password protecting the `.p12` |
| `APPLE_ID` | Apple account email for notarization |
| `APPLE_TEAM_ID` | Developer team ID |
| `APPLE_APP_PASSWORD` | App-specific password for that Apple account |

When configured, CI imports these into a temporary keychain, signs the app with hardened runtime and a secure timestamp, notarizes and staples the app, then signs, notarizes and staples the DMG. Signing credentials are removed after the build. Pull requests never import signing credentials. Missing credentials do not block CI or tagged prereleases; release notes explicitly identify unnotarized test builds. If configured signing/notarization fails, CI still fails rather than silently downgrading the build.

Switching from the old self-signed identity to Developer ID may require granting permissions once again.

To use a certificate already installed on a developer Mac:

```bash
xcrun notarytool store-credentials ostt-notary --apple-id you@example.com --team-id TEAMID
DEVELOPER_ID_APPLICATION='Developer ID Application: Your Name (TEAMID)' \
  NOTARY_KEYCHAIN_PROFILE=ostt-notary NOTARIZE=1 scripts/build-app.sh 0.1.0
```

### UI direction

Keep the native Swift/AppKit/SwiftUI app for now and improve onboarding incrementally. Retain OSTT's information-rich model picker instead of building a limited duplicate catalog. [Rune](https://github.com/anomalyco/rune) remains a possible future direction, not a prerequisite for a smooth installation.

GitHub Actions builds on every push and publishes a prerelease DMG for each `v*` tag only after both Apple Silicon and Intel runtime checks pass.
