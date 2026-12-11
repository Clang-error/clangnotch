<p align="center">
  <img src="icon.png" width="128" alt="ClangNotch icon">
</p>

> [!NOTE]
> **ClangNotch for Windows has been released.** Check your Claude Code, Codex and Gemini sessions in the same notch on a Windows screen. Try it from [clangnotch-windows](https://github.com/Clang-error/clangnotch-windows/releases/latest)!
>
> <img src="assets/windows-notch.webp" width="100%" alt="ClangNotch for Windows: the open notch with Claude, Codex and Gemini limits, and a Claude session with two subagents">

<h1 align="center">ClangNotch</h1>

<p align="center">
  English · <a href="README.ko.md">한국어</a>
</p>

<p align="center">
  Your coding agents, live in your Mac's notch.
</p>

<p align="center">
  <img src="assets/demo-gemini.webp" width="100%" alt="Claude Code and Gemini working at once: the open notch with both limits and today's tokens, the agents in the wings, then done">
</p>

---

ClangNotch sits in the notch and shows what your coding agents are doing: which tool is running, whether a reply has finished, and whether one is waiting on you. It reads the session files Claude Code and Codex already write, and Gemini reports through a hook ClangNotch adds for it, so there's nothing to set up.


## Install

Download `ClangNotch.dmg` from [Releases](../../releases) and drag it into your Applications folder.

The app is notarized by Apple, so it opens without a warning. From then on it downloads new versions itself and installs one when you click **Restart to Update** (Settings → About). Settings → About also offers the newest beta (**Get Beta**), and a copy that is a beta gets newer betas the same way.

Requires macOS 14.2 or later. On a Mac without a notch, it appears in the same shape at the top of the screen.

## Features

**Agents**

- Live status for Claude Code (CLI, desktop app, VS Code), Codex (CLI, desktop app) and Gemini (Antigravity CLI and app), read from `~/.claude/projects`, `~/.codex/sessions` and `~/.gemini`
- The closed notch shows the tool that's running, then Done with a checkmark when a turn ends
- When a turn ends, the first line of the reply and how long it took drop down, with Open terminal / Open app to jump to the terminal tab or app the session runs in
- Answer permission requests and `AskUserQuestion` questions from the notch. Codex questions show in the notch and are answered in Codex
- A session waiting on you is announced again every 3, 5 or 10 minutes. The done and waiting sounds stay quiet while the screen is locked
- Sessions grouped by folder. Click one for its session view with each step and the file changes, and jump from there to its terminal or app
- Quiet sessions stay listed for a time you set (five minutes by default). Pin a session from its right-click menu and it stays
- Subagents Claude starts show under their session, and as one more Claude icon each in the closed notch. Codex sessions go by their thread names from the Codex app
- A context bar at the top of the session view, with a note when the session is about to compact

<p align="center">
  <img src="assets/demo-both.webp" width="80%" alt="A session's steps and diffs, then a Claude question and a Codex question answered from the notch">
</p>

- 5-hour and weekly limits for Claude, Codex and Gemini, with where each is heading by its reset
- The Agents tab: every agent's limits and sessions on one page, and a page for each agent with its limits, tokens (last day, 30 days, all time) and daily activity
- Tokens by day for every agent on the Sessions card, with the average. Point at a day for its count

<p align="center">
  <img src="assets/demo-agents.webp" width="80%" alt="The Agents tab: all limits, then the Claude and Gemini pages, then pointing at days on the token chart">
</p>

- Claude Code sessions running on an SSH host: hooks over a reverse tunnel on Linux and macOS, the transcripts read on Windows
- Codex sessions running on an SSH host: Linux, macOS or Windows (reads the host's session logs, installs nothing there)

<p align="center">
  <img src="assets/demo-ssh.webp" width="80%" alt="A Claude Code session on an SSH host next to a local one: its question answered from the notch, then done">
</p>

**Tools**

Each one is a tab in the open notch, and each can be turned off in Settings.

<p align="center">
  <img src="assets/demo-tools.webp" width="80%" alt="A copy drops Copied out of the notch, then the Clipboard, per-app volume, batteries, speed test, Sidecar and display arrangement, and key test tabs">
</p>

- Clipboard history: text, images and files (a file is kept by its location, images until the app quits). Items you reuse can be pinned. A copy in another app drops a small "Copied" out of the notch
- Per-app volume
- iPad Sidecar controls
- Quick access to multi-display arrangement
- Battery for your Mac, Bluetooth devices (third-party headsets and keyboards too), iPhone and iPad. Right-click a device to rank it for the closed notch
- A ranked device below 20% (and not charging) shows in the closed notch's wings: the device on the left, its battery on the right. Each one can be turned off
- Speed test (Cloudflare's servers) and network info, and how much data each app used on Wi-Fi and on tethering
- Tethering: while the Mac is on your iPhone's Personal Hotspot at a saved place (home, office), the notch suggests switching to Wi-Fi. Any carrier
- SKT (Korea) subscribers only, off by default: how much of the data your plan lets you share (통합공유 데이터) is left, read from your T world account and shown while you tether
- Keyboard lock and key test

In the open notch, ⌘1–⌘7 switch tabs.

Once enabled, the volume and brightness keys show ClangNotch's own slider instead of the system one.

- The volume keys also turn down outputs macOS can't, such as HDMI and DisplayPort monitor speakers. Apps whose screen share would pick up the sound can be left out
- If MonitorControl, Lunar or BetterDisplay sets your external display's brightness, the brightness keys can be passed through to it

<p align="center">
  <img src="assets/demo-osd.webp" width="60%" alt="Volume and brightness sliders under the notch">
</p>

When music or a video plays, the closed notch shows its artwork on the left and bars that move with the sound on the right. A player dropdown comes down when a track starts, with a scrubber, previous, play and next, and the output picker. Pin it and it stays, wherever you drag it.

<p align="center">
  <img src="assets/demo-media.webp" width="80%" alt="The media dropdown coming down from the notch, artwork and sound bars in the closed notch, then the dropdown pinned and dragged">
</p>

Connect AirPods or a Bluetooth headset and a dropdown comes down from the notch with its battery. AirPods show the moment the case opens, and it folds when the lid shuts. With one bud out of the case each bud gets its own battery, and with one bud in, only the bud you're wearing shows. AirPods Max show when you put them on and fold when you take them off.

<p align="center">
  <img src="assets/demo-airpods.webp" width="60%" alt="AirPods Pro: the case opens, one bud comes out, the lid shuts and the dropdown folds; then the AirPods Max dropdown">
</p>

When your Mac runs low, the same dropdown comes down at 20% and again at 10%, drawn as your Mac's model.

<p align="center">
  <img src="assets/demo-macbattery.webp" width="60%" alt="A MacBook Pro low battery dropdown coming down from the notch at 20%, then at 10%">
</p>

**Notch and settings**

- The closed notch's wings step aside when you point at one: it fades into the menu bar and the click goes to the menu bar under it. A small tab under the notch says where to point to open it
- Pick the display the notch shows on: the main display or another connected one
- Notch colour for each display: follow the wallpaper, auto, light or dark, a colour taken from a wallpaper photo, an eyedropper, or Liquid Glass with its clarity and button style. The notch opens to show a change as you make it
- Reorder or hide tabs in the floating tab bar
- How long to wait before opening, haptics on open and on finish, show over full-screen apps
- Battery saver mode with less glow on battery
- Menu bar icon (session count, keyboard lock, settings)
- Settings search, and Check Now in Settings → About

<p align="center">
  <img src="assets/demo-wings.webp" width="60%" alt="Pointing at a closed wing: it fades to show the menu bar icons under it, and a tab under the notch says where to point to open">
</p>

The app's interface follows your system language: Korean on a Korean system, English on any other. To pick one yourself, use **Settings → General → Display language**.

## ClangNotch Mobile (beta)

Your Mac's sessions, limits and tokens on your iPhone, paired with a QR code over Tailscale. Open a session to read its conversation and answer its question. Needs ClangNotch 2.0.2 or later on the Mac (2.1.0 for conversations).

<p align="center">
  <img src="assets/mobile/en-1-overview.webp" width="30%" alt="The iPhone app's All page: three agents' limits and their sessions">
  <img src="assets/mobile/en-3-gemini.webp" width="30%" alt="The Gemini page: limits, sessions, tokens and activity">
  <img src="assets/mobile/en-7-conversation.webp" width="30%" alt="A session's conversation: prompts, replies and folded tools">
</p>

[Join the TestFlight beta](https://testflight.apple.com/join/sAyxH86z) · [More about the iPhone app](MOBILE.md) · [Privacy Policy](PRIVACY.md)

## Performance

ClangNotch is made to stay in the notch all day without being noticed.

| | CPU, one core | CPU, whole chip | Memory |
|---|---|---|---|
| Nothing running | about 0.9% | about 0.06% | about 35 MB |
| An agent working, notch closed | about 2% | about 0.13% | about 40 MB |

Measured on an M5 Pro, on battery, release build, a one-minute `top` average. While the notch is open its animations cost more; closing it brings it back down.

- Everything that moves (the glow, the wing's tool line, the status dot) is a Core Animation layer: the system draws it at the display's rate and the app does no work per frame
- Session files are watched with file system events and read only when they change
- No third-party libraries, only system frameworks; a 7.8 MB download
- On battery, battery saver mode caps the glow at 30 fps

## Permissions

| Permission | Used for |
|---|---|
| Accessibility | Volume and brightness keys, keyboard lock, moving the system overlay |
| Notifications | Low battery alerts |
| Location | Reading the Wi-Fi name (macOS won't share it without location access) |
| Local Network | Battery of an iPhone or iPad connected over Wi-Fi |
| Audio capture | Per-app volume |
| Automation (Terminal) | Going to a session's tab, only if the session runs in Terminal |

Approving from the notch adds hooks to `~/.claude/settings.json` and `~/.codex/hooks.json`, and backs up the original files first. The hooks post to a socket in `~/Library/Application Support/ClangNotch`, a folder only your account can open. Codex only runs a new hook after you trust it once in `/hooks`. For Gemini, ClangNotch adds one entry to `~/.gemini/config/hooks.json` and takes it out when you turn Gemini off.

## Build

```bash
git clone https://github.com/Clang-error/clangnotch.git
cd clangnotch
xcodebuild -project ClangNotch.xcodeproj -scheme ClangNotch -configuration Release build
```

Before building, set the project's Signing team to your own.

## License

[MIT](LICENSE)
