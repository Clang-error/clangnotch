<p align="center">
  <img src="icon.png" width="128" alt="ClangNotch icon">
</p>

<h1 align="center">ClangNotch</h1>

<p align="center">
  English · <a href="README.ko.md">한국어</a>
</p>

<p align="center">
  <strong>Who wants to watch their agents work from the notch? 🗣️🗣️</strong><br>
  Answer Claude Code, Codex and Gemini from the notch, stop risky commands before they run, and follow along on your iPhone's Dynamic Island.
</p>

<p align="center">
  <a href="../../releases/latest"><strong>Download ClangNotch.dmg</strong></a> · macOS 14.2+ · Free and open source (MIT) · Notarized by Apple
</p>

<p align="center">
  <img src="assets/hero.webp" width="100%" alt="Claude Code, Codex and Gemini at work in the wings, a Codex question answered from the notch, the open notch with every agent's limits and a session's steps, then Done">
</p>

## Agents

<table>
<tr>
<td width="50%" align="center"><img src="assets/stills/agents-all-1213.webp" alt="The Agents tab: limits for each agent and the sessions at work"><br><sub>Limits and sessions for every agent</sub></td>
<td width="50%" align="center"><img src="assets/stills/session-steps-1213.webp" alt="A session's steps and the change in a file"><br><sub>Each step of a session, with the changes</sub></td>
</tr>
<tr>
<td width="50%" align="center"><img src="assets/stills/dd-question-1213.webp" alt="A Codex question with its choices, answered from the notch"><br><sub>Answer questions and permission requests</sub></td>
<td width="50%" align="center"><img src="assets/stills/security-alert-1213.webp" alt="A command that sends secrets out, held in the notch before it runs"><br><sub>A second look at risky commands</sub></td>
</tr>
</table>

- Works with Claude Code (CLI, desktop app, VS Code), Codex (CLI, desktop app) and Gemini (Antigravity CLI and app). It reads the session files they already write, so there's nothing to set up
- The closed notch shows the tool that's running, and a dropdown comes down when a reply is done or an agent is waiting on you
- 5-hour and weekly limits, tokens by day, and sessions on SSH hosts
- On your iPhone too, with ClangNotch Mobile (beta)

## More in the notch

Tabs you can turn off one by one in Settings.

<table>
<tr>
<td width="33%" align="center"><img src="assets/stills/tool-clipboard-1213.webp" alt="Clipboard history"><br><sub>Clipboard history</sub></td>
<td width="33%" align="center"><img src="assets/stills/tool-volume-1213.webp" alt="Volume for each app"><br><sub>Volume for each app</sub></td>
<td width="33%" align="center"><img src="assets/stills/tool-battery-1213.webp" alt="Battery for the Mac, iPhone, iPad and headphones"><br><sub>Every battery</sub></td>
</tr>
<tr>
<td width="33%" align="center"><img src="assets/stills/tool-speed-1213.webp" alt="Speed test and data used by each app"><br><sub>Speed test and data by app</sub></td>
<td width="33%" align="center"><img src="assets/stills/tool-sidecar-1213.webp" alt="iPad Sidecar controls and display arrangement"><br><sub>Sidecar and displays</sub></td>
<td width="33%" align="center"><img src="assets/stills/tool-keyboard-1213.webp" alt="Keyboard lock and key test"><br><sub>Keyboard lock and key test</sub></td>
</tr>
</table>

<table>
<tr>
<td width="50%" align="center"><img src="assets/stills/dd-media.webp" alt="The player dropdown under the notch"><br><sub>Now playing, with the output picker</sub></td>
<td width="50%" align="center"><img src="assets/stills/dd-airpods.webp" alt="The AirPods dropdown with each bud's battery and the case"><br><sub>AirPods and headsets as they connect</sub></td>
</tr>
</table>

<details>
<summary><strong>All features</strong></summary>

**Agents**

- Live status for Claude Code (CLI, desktop app, VS Code), Codex (CLI, desktop app) and Gemini (Antigravity CLI and app), read from `~/.claude/projects`, `~/.codex/sessions` and `~/.gemini`
- The closed notch shows the tool that's running, then Done with a checkmark when a turn ends
- When a turn ends, the first line of the reply and how long it took drop down, with Open terminal / Open app to jump to the terminal tab or app the session runs in
- Answer permission requests, `AskUserQuestion` questions and questions at the end of an agent's reply from the notch (Gemini included). Codex questions show in the notch and are answered in Codex
- Risky commands from Claude Code and Codex wait for a second look in the notch before they run, even with permissions skipped. Commands that already ran are checked too, and a reply that leaves one out is flagged
- A session waiting on you is announced again every 3, 5 or 10 minutes. The done and waiting sounds stay quiet while the screen is locked
- Sessions grouped by folder. Click one for its session view with each step and the file changes, and jump from there to its terminal or app
- Quiet sessions stay listed for a time you set (five minutes by default). Pin a session from its right-click menu and it stays
- Subagents Claude starts show under their session, and as one more Claude icon each in the closed notch. Codex sessions go by their thread names from the Codex app
- A context bar at the top of the session view, with a note when the session is about to compact

- 5-hour and weekly limits for Claude, Codex and Gemini, with where each is heading by its reset
- The Agents tab: every agent's limits and sessions on one page, and a page for each agent with its limits, tokens (last day, 30 days, all time) and daily activity
- Tokens by day for every agent on the Sessions card, with the average. Point at a day for its count

- Claude Code sessions running on an SSH host: hooks over a reverse tunnel on Linux and macOS, the transcripts read on Windows
- Codex sessions running on an SSH host: Linux, macOS or Windows (reads the host's session logs, installs nothing there)

**Tools**

Each one is a tab in the open notch, and each can be turned off in Settings.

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

When music or a video plays, the closed notch shows its artwork on the left and bars that move with the sound on the right. A player dropdown comes down when a track starts, with a scrubber, previous, play and next, and the output picker. Pin it and it stays, wherever you drag it.

Connect AirPods or a Bluetooth headset and a dropdown comes down from the notch with its battery. AirPods show the moment the case opens, and it folds when the lid shuts. With one bud out of the case each bud gets its own battery, and with one bud in, only the bud you're wearing shows. AirPods Max show when you put them on and fold when you take them off.

When your Mac runs low, the same dropdown comes down at 20% and again at 10%, drawn as your Mac's model.

**Notch and settings**

- The closed notch's wings step aside when you point at one: it fades into the menu bar and the click goes to the menu bar under it. A small tab under the notch says where to point to open it
- Pick the display the notch shows on: the main display or another connected one
- Notch colour for each display: follow the wallpaper, auto, light or dark, a colour taken from a wallpaper photo, an eyedropper, or Liquid Glass with its clarity and button style. The notch opens to show a change as you make it
- Reorder or hide tabs in the floating tab bar
- How long to wait before opening, haptics on open and on finish, show over full-screen apps
- Battery saver mode with less glow on battery
- Menu bar icon (session count, keyboard lock, settings)
- Settings search, and Check Now in Settings → About

The app's interface follows your system language: Korean on a Korean system, English on any other. To pick one yourself, use **Settings → General → Display language**.

</details>

## ClangNotch Mobile (beta)

Your Mac's sessions, limits and tokens on your iPhone, paired with a QR code over Tailscale. Open a session to read its conversation and answer its question. Needs ClangNotch 2.0.2 or later on the Mac (2.1.0 for conversations).

<p align="center">
  <img src="assets/mobile/en-1-overview-1213.webp" width="30%" alt="The iPhone app's All page: three agents' limits and their sessions">
  <img src="assets/mobile/en-3-gemini-1213.webp" width="30%" alt="The Gemini page: limits, sessions, tokens and activity">
  <img src="assets/mobile/en-7-conversation-1213.webp" width="30%" alt="A session's conversation: prompts, replies and folded tools">
</p>

[Join the TestFlight beta](https://testflight.apple.com/join/sAyxH86z) · [More about the iPhone app](MOBILE.md) · [Privacy Policy](PRIVACY.md)

## Install

```bash
brew install --cask clang-error/tap/clangnotch
```

Or download `ClangNotch.dmg` from [Releases](../../releases/latest) and drag it into your Applications folder. It updates itself: new versions download in the background and install when you click **Restart to Update** (Settings → About). With Homebrew, `brew upgrade --cask clangnotch` works too.

Requires macOS 14.2 or later. On a Mac without a notch, it appears in the same shape at the top of the screen. On Windows, see [ClangNotch for Windows](https://github.com/Clang-error/clangnotch-windows/releases/latest).

## Performance

| | CPU, one core | CPU, whole chip | Memory |
|---|---|---|---|
| Nothing running | about 1.1% | about 0.07% | about 45 MB |
| An agent working, notch closed | about 2.4% | about 0.16% | about 45 MB |

Measured on an M5 Pro, on battery, release build, a one-minute `top` average. While the notch is open its animations cost more; closing it brings it back down.

Moving parts are Core Animation layers, session files are read only when they change, and the app uses system frameworks only (a 14.7 MB download).

<details>
<summary><strong>Permissions and hooks</strong></summary>

| Permission | Used for |
|---|---|
| Accessibility | Volume and brightness keys, keyboard lock, moving the system overlay |
| Notifications | Low battery alerts |
| Location | Reading the Wi-Fi name (macOS won't share it without location access) |
| Local Network | Battery of an iPhone or iPad connected over Wi-Fi |
| Audio capture | Per-app volume |
| Automation (Terminal) | Going to a session's tab, only if the session runs in Terminal |

Approving from the notch adds hooks to `~/.claude/settings.json` and `~/.codex/hooks.json`, and backs up the original files first. The hooks post to a socket in `~/Library/Application Support/ClangNotch`, a folder only your account can open. Codex only runs a new hook after you trust it once in `/hooks`. For Gemini, ClangNotch adds one entry to `~/.gemini/config/hooks.json` and takes it out when you turn Gemini off.

</details>

## Build

```bash
git clone https://github.com/Clang-error/clangnotch.git
cd clangnotch
xcodebuild -project ClangNotch.xcodeproj -scheme ClangNotch -configuration Release build
```

Before building, set the project's Signing team to your own.

## License

[MIT](LICENSE)
