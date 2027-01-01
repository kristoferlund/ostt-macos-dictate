# OSTT Dictation for macOS

![OSTT Dictation: the card choosing an action per app (plain transcription, Text cleanup or Ghostwriter), with the screenshot switch, above the recording pill. Shown here in the Omarchy plugin; the macOS app has the same card in its menu bar.](preview.png)

Press **⌥Space**, speak, and press **⌥Space** again. When you see **Copied**,
paste with **⌘V** in any app. This needs only microphone access. [OSTT](https://ostt.ai)
transcribes on your Mac or with a cloud model you choose.

In the apps you choose, dictation also takes instructions. Say "reply saying I
can't make it" in Slack, and **Ghostwriter**, running on the AI agent you
already use, reads the window and writes the reply.

It is the macOS counterpart of [OSTT Dictation for Omarchy](https://github.com/kristoferlund/ostt-omarchy-dictate),
and lives in the menu bar.

📖 **[Documentation](https://ostt.ai/guide/plugins/macos)** · [OSTT](https://github.com/kristoferlund/ostt)

## Download

**[⬇ Download OSTT Dictation for macOS](https://github.com/kristoferlund/ostt-macos-dictate/releases/latest/download/OSTT-Dictation.dmg)** (DMG, macOS 15 or later, Apple Silicon and Intel)

Open the DMG, drag **OSTT Dictation** into Applications, and open it. The setup
window walks you through the rest. All versions are on the
[Releases](https://github.com/kristoferlund/ostt-macos-dictate/releases) page.

> Starting with v0.2.9, the app and DMG are signed with Developer ID
> and notarized by Apple. See [Install](#install) for first-time permissions.

## Features

- A global start/stop shortcut, with optional automatic paste and hold-to-talk
- Local transcription with Parakeet, Whisper, Moonshine, or Voxtral, on the GPU through Metal, or any cloud model OSTT supports
- Streaming models transcribe in the background as you speak, with optional live typing into the focused window
- A recording pill with a live level meter, and cancel and finish buttons
- Pauses music and videos while you record, and plays them again when you stop
- A menu bar icon that shows when OSTT is recording or transcribing
- Context-aware dictation per app: a processing action, and optionally a screenshot of the window
- Ghostwriter and Text cleanup actions, running on Claude Code, Codex, OpenCode or another agent CLI, with its tools switched off
- Pastes only into the window you started in, and never into a password field; otherwise the text goes to the clipboard
- Falls back to your words as heard when the agent fails, so nothing is lost

## Requirements

- macOS 15 or later, on Apple Silicon or Intel
- OSTT 0.0.32 or later, and 0.0.38 or later for streaming dictation, and 0.0.41 or later to keep dictations for `ostt retry`; the setup installs or updates OSTT if needed. The app uses your OSTT's models, credentials and configuration
- For context-aware dictation, an agent CLI you are signed in to that reads the prompt from stdin, such as Claude Code, Codex, OpenCode or Gemini CLI. `ostt agent list` shows which agents OSTT detects.

## Install

[Download the DMG](https://github.com/kristoferlund/ostt-macos-dictate/releases/latest/download/OSTT-Dictation.dmg) from the latest release,
drag **OSTT Dictation** into Applications, and open it.

The setup window opens. It starts with **Get started**, the three things
dictation needs, each with a check mark once it is in place:

| Item | Why |
| --- | --- |
| OSTT command-line app | Does the recording, transcription and processing. Setup looks for `~/.local/bin/ostt`, then your login shell's PATH and common Homebrew locations. **Install OSTT…** or **Update OSTT…** runs the official installer in Terminal; nothing is installed without you. |
| Transcription model | **Choose Model…** offers Parakeet Ultra, Whisper Small and Whisper Base, then downloads and selects your choice. **Other Model…** opens the full `ostt model` picker in Terminal. If a model is already selected, Setup shows it with a **Select Model…** button. |
| Microphone | To hear you. |

Click **Done** to start. If **⌥Space** is taken, click **Start/stop** and press another combination.
Each dictation replaces the clipboard. No app control or screen access is required.

### Optional controls

To insert text directly, turn on **Automatic paste** in Setup. This also lets you
choose a hold key and enable live typing. These features require broad control of
your Mac. [Read about the permissions](https://ostt.ai/guide/plugins/macos#permissions).
Turn the switch off to return to copying, even if permission is still granted.
Upgrades with full access keep automatic paste and existing key settings.

On **macOS 27.3 or later**, **Open Settings…** takes you directly to **Privacy & Security > System & App Protection Override**. Click **+** and select **OSTT Dictation** in Applications if it isn't listed. Hold-to-talk and automatic paste use system-wide keyboard events. With **Choose Apps** access only, use the **Start/stop** shortcut and paste the transcription with **⌘V**. See [Apple's guide to app access](https://support.apple.com/en-us/149699).

On macOS 27.0–27.2, look for **Device Control and Data Access**. Earlier versions call it **Accessibility**.

**Upgrading from v0.2.8 or earlier?** The signing identity changed in v0.2.9. If access still isn't recognized after reopening the app, quit it, remove only the old OSTT Dictation entry with **−**, then use **+** to add the copy in Applications.

Below them are the settings:

- **Dictation shortcut:** Click **Start/stop** to record a shortcut. Esc cancels. With a hold key active, Delete clears the shortcut.
- **Optional controls:** With automatic paste and full access, **Hold to talk** picks the key (Right Option, Right Command, Right Control, Fn (Globe), or off). **Tap to start and stop** and **Live typing** are off by default.
- **Recording:** **Pause music and videos**, on by default.
- **Context-aware dictation:** the Ghostwriter and Text cleanup actions and the agent they run on, and Screen Recording for sending a screenshot of the window.
- **General:** **Start at login** starts the app when you sign in to your Mac.

**Allow…** shows macOS's own prompt, or opens the right pane of System
Settings. The window opens again whenever something required is missing, and
from the gear in the menu bar card.

## Use

| Key | Action |
| --- | --- |
| ⌥Space | Start, or stop and copy (paste instead if enabled) |
| ⌘V | Paste the copied text |
| Optional hold key | Record while held, paste on release |
| Esc while dictating | Cancel without pasting |

OSTT records from the default input device; pick it in System Settings > Sound.

Music and videos that are playing pause while you record, and play on when you
stop or cancel; a player you had paused stays paused. Turn this off with
**Pause music and videos** in the setup window. It works with the app macOS
shows in Now Playing, such as Music, Spotify, Podcasts or a browser. macOS has
no public way to do this, so the app uses
[mediaremote-adapter](https://github.com/ungive/mediaremote-adapter)
(BSD-3-Clause), bundled with it. If a macOS update blocks that, pausing stops
working and dictation carries on.

While you dictate, a pill at the bottom of the screen shows a live level meter
between two buttons: ✕ cancels the recording, and ✓ stops it and transcribes.
It never takes keyboard focus and shows **Copied · ⌘V to paste** when the text is ready.

If you choose Right Option for hold-to-talk, it still types characters such as `@` and `é`: the app
watches the key and never takes it from other apps. Typing with it held, or a
tap shorter than 0.3 seconds, cancels instead of pasting.

With **Tap to start and stop** on, a tap shorter than 0.3 seconds starts
dictation and the next tap stops it and pastes. Holding the key longer records
until you release it; recording then starts once the 0.3 seconds have passed.
Another key pressed before that, as in `Option+2` for `@`, leaves dictation
alone.

When a streaming local model is selected in `ostt model`, OSTT streams audio
live as you speak. With **Live typing** turned on (it is off by default), committed words are typed directly
into the focused window. Focus is re-checked before each chunk: if you switch
to another window while speaking, live typing pauses so nothing leaks into the
other app, then catches up automatically when you return to the original window
(or copies the full transcript to the clipboard if you finish in a different
window). Apps with a processing action always stream silently in the background
so your words are processed before pasting.

Before pasting, OSTT Dictation checks that the window you started in is still
focused and that keystrokes are not going to a password field. If either check
fails, the text goes to the clipboard and a notification says why.

When a local model is selected, the app starts `ostt daemon` if needed, so
dictation starts at once, and stops the daemon it started when you quit. A
`launchd` service you installed with `ostt daemon install` keeps running.

OSTT keeps the audio of your dictations, streaming or not, with its own
recordings (`ostt transcribe --save-recording`, OSTT 0.0.41 or later). The ten
most recent recordings are kept, readable only by you. Use `ostt retry` or
`ostt replay` for the latest one, or `ostt retry 2` for the one before. A
dictation you cancel while recording is not kept.

If streaming fails while you speak, the recording stops at once and a
notification says so. If the model turns out not to stream, your words are
transcribed when you stop instead. A dictation shorter than 0.3 seconds is
taken for an accidental tap and ignored.

A failed transcription also keeps the recording in
`~/Library/Application Support/OSTT Dictation/Recordings` for a week. If only
the processing action fails, OSTT copies or pastes your words as heard and the
notification says why.

## Context-Aware Dictation

In apps you choose, dictation sends your words to a processing action, and if
you allow it, a screenshot of the window too. Every other app keeps plain
transcription. No screenshot is taken unless you turn it on for that app.

The setup offers it, and adds two processing actions to OSTT using the agent
and model you pick (`ostt process add`, OSTT 0.0.41 or later). Edit their
prompts in `~/.config/ostt/ostt.toml`:

- **Ghostwriter** (`ghostwriter`) tidies up your words and carries out spoken
  instructions such as "finish this sentence as a haiku" or "reply saying I
  can't make it". With the screenshot on, it also matches names, terms and
  tone on screen.
- **Text cleanup** (`clean`) only fixes misheard words, punctuation and filler.

If you already have an action with one of those ids, the setup keeps it as it
is. The actions run the agent with a 60-second limit (`timeout_secs`), and name
its program by the path the setup found (`tool_binary`).

### Choose the Apps

Click the OSTT waveform in the menu bar. The card lists the running apps, and any
already set up, with their current settings. Expand one to choose one of your
processing actions, and whether to send a screenshot. The choice applies to
every window of that app. Settings are kept in the app's user defaults
(`defaults read io.github.kristoferlund.ostt-dictate`), with apps listed by
bundle identifier. Any processing action works, including your own.

### Agents and Screenshots

The setup offers the agents OSTT knows how to run with their tools switched
off, so text on screen can't make them run commands or touch files, and that
read your words from stdin, where other users on the Mac can't see them: every
built-in agent but GitHub Copilot. [Agents](https://ostt.ai/reference/agents)
describes how each one runs. An action on an agent that takes the prompt as an
argument is never run: apps set to it are dictated without it, with a
notification. The card offers the screenshot only for actions that can use it.
If something is wrong with an app's action, or the screenshot fails, that
dictation falls back to plain transcription or runs without the screenshot,
and a notification says why.

The agent takes a few seconds. Esc cancels a dictation that is taking too long.

The screenshot is of the app's frontmost window only, taken only when that
window is confirmed to be the one you started in. It is kept, readable only by
you, in the dictation's own folder under
`~/Library/Application Support/OSTT Dictation/Recordings` until the dictation
finishes, and after a failure for a week with the recording. macOS applies a
Screen Recording permission when the app next starts, so quit and reopen OSTT
Dictation after allowing it.

## Menu Bar Icon

| State | Icon |
| --- | --- |
| Not set up | OSTT waveform; the card links to Setup |
| Idle | OSTT waveform |
| Recording | Red OSTT waveform |
| Transcribing | Hourglass |
| Failed | Orange warning triangle for 15 seconds; the tooltip has the error |

Click it for the card: the apps with their processing action and screenshot
setting, and buttons that open the OSTT docs (**?**), the setup window with all
settings (gear), and quit the app (power).

## Update

When a new version is available, a dot appears on the OSTT waveform in the menu
bar, and the card offers **Download…**, which opens the release. Replace the app
in Applications with the one in the new DMG. The app checks GitHub's list of
releases a minute after it starts, then every six hours; it sends nothing but
the request.

OSTT itself updates through the way you installed it: run the installer again
(`curl -fsSL https://ostt.ai/install | bash`), or `brew upgrade ostt`. Setup
offers **Update OSTT…** when your OSTT is too old.

## Remove

Turn off **Start at login**, quit the app, and move it to the Trash. Its
settings and saved recordings stay until you remove them:

```bash
defaults delete io.github.kristoferlund.ostt-dictate
rm -rf ~/Library/Application\ Support/OSTT\ Dictation
```

OSTT itself stays installed, and so do the `ghostwriter` and `clean` actions in
`ostt.toml`.

## How It Fits Together

| Part | What it does |
| --- | --- |
| `Sources/OSTTDictation/Dictation.swift` | Records, streams PCM into `ostt transcribe - --stream --format jsonl` for streaming models (or records WAV for batch models), and delivers the text with focus and password-field checks |
| `Recorder.swift`, `Pill.swift` | The microphone recording and the recording pill |
| `Hotkeys.swift`, `Paster.swift` | The dictation keys, and pasting or live typing through synthetic key events |
| `OsttClient.swift`, `Subprocess.swift` | Finding and running the OSTT CLI, each run in its own process group |
| `MenuBar.swift`, `Setup.swift` | The menu bar icon and card, and the setup window |
| `MediaPause.swift` | Pausing and resuming the Now Playing app through the bundled mediaremote-adapter |
| `Updater.swift` | The check for a newer release |
| `ContextSetup.swift`, `Screenshot.swift` | Adding the processing actions to OSTT, and the window screenshot |
| `Sources/DictateCore` | What can be tested without macOS UI: parsing OSTT's output, the action templates, streaming and focus logic, saved recordings |

## Build

The app is a Swift package with no Xcode project. The Xcode command line tools are enough (`xcode-select --install`); the full Xcode is not needed. Building the app also needs CMake (`brew install cmake`), for the bundled mediaremote-adapter framework, which `build-app.sh` downloads at a pinned version and checksum:

```bash
swift test
scripts/build-app.sh 0.1.0
```

`build/` holds the universal `OSTT Dictation.app` and the DMG. Neither OSTT nor FFmpeg is bundled. The build checks both app architectures, system libraries, and the macOS 15.0 deployment target. CI smoke-tests the app on Apple Silicon and Intel.

Setup uses the official installer with `--no-deps`. OSTT releases before [native audio support](https://github.com/kristoferlund/ostt/pull/154) can still need FFmpeg for some transcription paths, including Berget realtime.

Local builds without a certificate are signed ad hoc, so macOS asks for permissions again after each one. Existing `SIGNING_KEY` and `SIGNING_CERT` PEM files still enable the self-signed development identity via `rcodesign`; that is **not** Apple Developer ID signing or notarization.

### Developer ID signing and notarization

Official releases use Apple notarization. This is optional for test builds. To configure it, you need an active Apple Developer Program membership. Export a **Developer ID Application** certificate and private key as a password-protected `.p12`, then add these repository Actions secrets:

| Secret | Value |
| --- | --- |
| `DEVELOPER_ID_CERTIFICATE_P12` | Base64-encoded `.p12` containing the certificate and private key |
| `DEVELOPER_ID_CERTIFICATE_PASSWORD` | Password protecting the `.p12` |
| `APPLE_ID` | Apple account email for notarization |
| `APPLE_TEAM_ID` | Developer team ID |
| `APPLE_APP_PASSWORD` | App-specific password for that Apple account |

When configured, CI imports these into a temporary keychain, signs the app with hardened runtime and a secure timestamp, notarizes and staples the app, then signs, notarizes and staples the DMG. Signing credentials are removed after the build. Pull requests never import signing credentials. Missing credentials do not block CI or tagged releases; release notes explicitly identify unnotarized builds. If configured signing/notarization fails, CI still fails rather than silently downgrading the build.

Switching from the old self-signed identity to Developer ID may require granting permissions once again.

To use a certificate already installed on a developer Mac:

```bash
xcrun notarytool store-credentials ostt-notary --apple-id you@example.com --team-id TEAMID
DEVELOPER_ID_APPLICATION='Developer ID Application: Your Name (TEAMID)' \
  NOTARY_KEYCHAIN_PROFILE=ostt-notary NOTARIZE=1 scripts/build-app.sh 0.1.0
```

### UI direction

Keep the native Swift/AppKit/SwiftUI app for now and improve onboarding incrementally. Retain OSTT's information-rich model picker instead of building a limited duplicate catalog. [Rune](https://github.com/anomalyco/rune) remains a possible future direction, not a prerequisite for a smooth installation.

GitHub Actions builds on every push and publishes a release, marked Latest, with the DMG for each `v*` tag only after both Apple Silicon and Intel runtime checks pass. Each release also carries the DMG as `OSTT-Dictation.dmg`, so `releases/latest/download/OSTT-Dictation.dmg` always gets the newest one.

## Contributing

Contributions are welcome. Open an issue first for anything beyond a small fix, and report security issues privately to the maintainer.

## License

[MIT](LICENSE)
