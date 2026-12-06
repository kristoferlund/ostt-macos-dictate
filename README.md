# OSTT Dictation for macOS

Hold a key, speak, and [OSTT](https://ostt.ai) transcribes your words with the model you chose, local or cloud, and pastes them into the app you are using. In apps you choose, dictation can also take instructions: an AI agent you already use tidies up your words or writes the reply, optionally looking at a screenshot of the window.

It is the macOS counterpart of the [OSTT dictation plugin for Omarchy](https://github.com/kristoferlund/ostt-omarchy-dictate), and lives in the menu bar.

## Requirements

- macOS 15 or later, on Apple Silicon or Intel.
- The app includes [OSTT](https://ostt.ai) and its audio converter. No Homebrew, developer tools, or separate CLI installation is needed.

## Install

Open the DMG and drag **OSTT Dictation** into Applications, then open it from there. Grant microphone and Accessibility permissions and choose a transcription model. The engine is already included.

CI produces a test DMG **without Apple Developer credentials**, including for tagged prereleases. Download it from the workflow's **OSTT-Dictation** artifact, or from the tagged prerelease. Without Apple credentials it uses the existing self-signed identity when available, otherwise ad-hoc signing, and is **not notarized**. If macOS blocks the first launch, go to **System Settings > Privacy & Security > Open Anyway**. These builds are for testing, not friction-free public onboarding yet.

## Setup

Basic setup has just three items. The engine is bundled, so there is no separate installation step:

| Item | Why |
| --- | --- |
| Transcription model | Shows the selected model. **Choose Model…** / **Change…** opens the informative OSTT picker in its own Terminal window: ↑ ↓ to browse, Enter to activate, Esc to return. The profile is configured to close the window on a clean exit and leave errors visible. **Add Cloud API Key…** opens the bundled authentication flow. |
| Microphone | To hear you. |
| Accessibility | To notice the hold-to-talk key and paste into the focused app. |

After setup, click the **Try dictation** box and use your dictation key to test recording, transcription, and paste without leaving the window. **More options** contains optional Screen Recording and the Ghostwriter/Text cleanup actions. Neither an AI agent nor screenshot permission is needed for plain dictation. Actions you edited in `ostt.toml` are preserved.

**Allow…** shows macOS's own prompt, or opens the right pane of System Settings. The window opens again whenever something required is missing, and from **Setup…** in the menu bar card.

Signing and notarization do not pre-grant privacy permissions. Microphone access uses a standard consent prompt. Accessibility requires turning on OSTT Dictation in System Settings; setup opens the relevant pane and detects the change. Screen Recording is requested only from optional screenshot settings. A stable signing identity helps retain permissions across updates. Notification permission is deferred until the app first needs to send a notification.

The picker uses an app-specific Terminal profile, not Apple Events or another terminal installation. It does not change the default Terminal profile or close other windows. If a picker window was closed before it could report completion, **Already closed the picker? Reset** makes the choice available again. Configuration errors are shown in setup with **Show Configuration**, rather than hidden behind a green check.

## Dictate

| Key | Action |
| --- | --- |
| Hold Right Option | Record while held, paste on release |
| The start/stop shortcut | Start recording, or stop and paste |
| Esc while dictating | Cancel |

While you speak, a pill at the bottom of the screen shows your level between two buttons: ✕ cancels, and ✓ stops and transcribes. It never takes focus, so the text lands in the app you were typing in.

When using a local streaming model (such as Parakeet v3, Parakeet Ultra, or Pianissimo) with plain dictation and **Live typing** enabled, committed words appear in the active window as you speak without touching your clipboard. If you switch to another window while speaking, live typing pauses automatically and catches up live if you return to the original window before stopping. If you finish in a different window — or if the active window cannot be positively verified — OSTT Dictation never auto-pastes into the wrong app; it copies the transcript to the clipboard and notifies you instead.

When a local model is selected and you are not already managing your own `launchd` service (`ostt daemon install`), OSTT Dictation keeps the bundled `ostt daemon` warm in the background for sub-millisecond startup and stops it cleanly when you quit the app.

Right Option also types characters such as `@` and `é`. Typing with it held, or a tap shorter than 0.3 seconds, cancels instead of pasting.

The microphone in the menu bar shows the state: dimmed when idle, red while recording, an hourglass while transcribing, and crossed out for 15 seconds after a failure, with the error in its tooltip and a notification.

## The Menu Bar Card

Click the microphone for the card:

- **Apps** lists the running apps and any already set up. Expand one to choose a processing action for dictation in it, and whether to send a screenshot of its window. Every other app gets plain transcription.
- **Hold to talk** picks the key: Right Option, Right Command, Right Control, Fn (Globe), or off.
- **Start/stop** records a shortcut: click it, then press the keys. Esc stops recording one, Delete clears it.
- **Live typing** turns live word-by-word typing on or off for streaming models (on by default; apps with a processing action still stream in the background and paste the processed result on stop).
- **Open at login**, **Setup…** and **Quit**.
- **Saved dictations** appears after a failure. **Retry and Copy** retries the oldest saved recording with the bundled engine and copies the result, so it cannot paste into the wrong app. **Discard…** asks for confirmation. Recordings survive app restarts and starting another dictation.

Settings are kept in the app's user defaults (`defaults read io.github.kristoferlund.ostt-dictate`), with apps listed by bundle identifier.

## Context-Aware Dictation

Dictation in an app with an action runs `ostt transcribe <recording> --process <action>`, plus `--attach <screenshot>` when the screenshot is on. The agent runs with its tools switched off, so text on screen cannot make it run commands or touch files. The setup offers only agents that read your words from stdin, where other users on the Mac cannot see them. [Agents](https://ostt.ai/reference/agents) describes how each one runs.

If the agent fails, OSTT pastes your words as it heard them and saves the recording for an explicit retry from the microphone menu. Retrying may invoke the transcription provider again. If an app's action is missing, that dictation falls back to plain transcription; if the screenshot fails, the action runs without it. Both come with a notification. macOS applies a Screen Recording permission when the app next starts, so quit and reopen OSTT Dictation after allowing it.

The screenshot is of the app's frontmost window only, as a JPEG. Each dictation has its own private directory under `~/Library/Application Support/OSTT Dictation/Recordings/`, so cancelled screenshot work cannot overwrite another recording's context. Successful dictations are removed. Failed recordings and their context remain local until successful retry or explicit discard.

## Build

The app is a Swift package with no Xcode project. The Xcode command line tools are enough (`xcode-select --install`); the full Xcode is not needed:

```bash
swift test
scripts/build-app.sh 0.1.0
```

The build downloads checksum-pinned OSTT binaries for both architectures and compiles a small, LGPL FFmpeg audio converter on the **build machine**, not the user's Mac. The first build requires internet access and takes longer. Pins are in `scripts/runtime-versions.env`; caches are in `.runtime/`. The converter handles dictation WAV/PCM, not arbitrary media files or MP3 encoding. Its corresponding source, license, and exact build recipe are included under the app's `Contents/Resources/ThirdParty/FFmpeg/`.

`build/` then holds `OSTT Dictation.app` and the DMG. The build rejects missing architectures, non-system dynamic libraries, and deployment targets newer than macOS 15.0, and tests WAV-to-PCM conversion with no Homebrew on PATH. CI also runs the bundled tools natively on Intel. A clean-Mac microphone/paste test is still needed before shipping.

Known integration limitation: OSTT 0.0.35 searches standard system FFmpeg locations before PATH. On Macs with Homebrew already installed, it may prefer that FFmpeg over the bundled copy. A future CLI release needs an explicit bundled-converter override; the current packaging smoke test checks the converter directly, not that upstream lookup behavior.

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

When configured, CI imports these into a temporary keychain, signs the helpers and app with hardened runtime and a secure timestamp, notarizes and staples the app, then signs, notarizes and staples the DMG. Signing credentials are removed after the build. Pull requests never import signing credentials. Missing credentials do not block CI or tagged prereleases; release notes explicitly identify unnotarized test builds. If configured signing/notarization fails, CI still fails rather than silently downgrading the build.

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
