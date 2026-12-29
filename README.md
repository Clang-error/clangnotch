<p align="center">
  <img src="assets/icon.png" width="128" alt="ClangNotch icon">
</p>

<h1 align="center">ClangNotch</h1>

<p align="center">
  English · <a href="README.ko.md">한국어</a> · <a href="README.zh-CN.md">简体中文</a>
</p>

<p align="center">
  <strong>Who wants to watch their agents work from the notch? 🗣️🗣️</strong><br>
  Answer Claude Code, Codex and Gemini from the notch, stop risky commands before they run, and keep working from your iPhone.
</p>

<p align="center">
  <a href="https://clang-error.github.io/clangnotch/"><strong>Website</strong></a> · <a href="../../releases/latest"><strong>Download ClangNotch.dmg</strong></a> · macOS 14.2+ · Free and open source (MIT) · Notarized by Apple
</p>

<p align="center">
  <img src="assets/hero-en-1218.webp" width="100%" alt="Claude's question about tax rounding drops from the notch; after the answer, all 3 tests pass.">
</p>

## Agents

<table>
<tr>
<td width="50%" align="center"><img src="assets/stills/agents-all-en-1218.webp" alt="The Agents tab: limits for each agent and active sessions"><br><sub>Limits and sessions for every agent</sub></td>
<td width="50%" align="center"><img src="assets/stills/session-steps-en-1218.webp" alt="A session's steps and changes in a file"><br><sub>Each step of a session, with file changes</sub></td>
</tr>
<tr>
<td width="50%" align="center"><img src="assets/stills/dd-question-en-1218.webp" alt="A Claude question with options, answered from the notch"><br><sub>Answer questions and permission requests</sub></td>
<td width="50%" align="center"><img src="assets/stills/security-alert-en-1218.webp" alt="A command trying to send secrets externally, held in the notch before it runs"><br><sub>A second look at risky commands</sub></td>
</tr>
</table>

- Works with Claude Code (CLI, desktop app, VS Code), Codex (CLI, desktop app) and Gemini (Antigravity CLI and app). It reads the session files they already write, so there's nothing to set up
- The closed notch shows the running tool, and a dropdown comes down when a reply finishes or an agent is waiting on you
- 5-hour and weekly limits, daily token usage, and sessions on SSH hosts

## iPhone and iPad

Answer your agents and give them work from your iPhone or iPad, even when you're away from the Mac.

<p align="center">
  <img src="assets/mobile/en-8-answer-1224.webp" width="30%" alt="Answering an agent's question by picking an option in the conversation">
  <img src="assets/mobile/en-9-approval-1224.webp" width="30%" alt="A command stopped before it ran: the full command with Block and Allow">
  <img src="assets/mobile/en-7-conversation-1224.webp" width="30%" alt="A session's conversation: prompts, answers, tool calls and the message box">
</p>

- **Questions and approvals:** Pick an answer to an agent's question, and allow or deny commands that need approval. To approve a risky command, read it to the end and confirm with Face ID.
- **Messages and new sessions:** Read Claude Code, Codex and Gemini conversations, send messages and attach photos. You can also start new sessions; new Gemini sessions need version 1.0.2 of the iPhone app.
- **Limits and progress:** The Dynamic Island and Lock Screen show each agent's limits, how long it has been working, and how many questions are waiting.
- **Mac status:** Check CPU, memory, battery and per-app data usage. CPU and memory need version 1.0.2 of the iPhone app.

<p align="center">
  <img src="assets/mobile/en-6-island-1224.webp" width="44%" alt="Dynamic Island and Lock Screen: limits, working time, waiting questions">
  <img src="assets/mobile/en-ipad-split-1224.webp" width="44%" alt="iPad mini in landscape: three conversations in split view">
</p>

It connects to the Mac over Tailscale; just scan a QR code. Turn on messages, approvals and new sessions in the Mac app under Settings → Mobile. Requires ClangNotch 2.3.0 or later on the Mac.

[Download on the App Store](https://apps.apple.com/app/id6842360554) · [More about the iPhone app](MOBILE.md) · [Privacy policy](PRIVACY.md)

## More in the notch

Tabs you can turn off individually in Settings.

<table>
<tr>
<td width="33%" align="center"><img src="assets/stills/tool-clipboard-en-1218.webp" alt="Clipboard history"><br><sub>Clipboard history</sub></td>
<td width="33%" align="center"><img src="assets/stills/tool-volume-en-1218.webp" alt="Per-app volume"><br><sub>Per-app volume</sub></td>
<td width="33%" align="center"><img src="assets/stills/tool-battery-en-1218.webp" alt="Battery levels for Mac, iPhone, iPad, and headphones"><br><sub>All your batteries</sub></td>
</tr>
<tr>
<td width="33%" align="center"><img src="assets/stills/tool-network-en-1218.webp" alt="Speed test and per-app data usage"><br><sub>Speed test and per-app data</sub></td>
<td width="33%" align="center"><img src="assets/stills/tool-sidecar-en-1218.webp" alt="iPad Sidecar controls and display arrangement"><br><sub>Sidecar and displays</sub></td>
<td width="33%" align="center"><img src="assets/stills/tool-keyboard-en-1218.webp" alt="Keyboard lock and key test"><br><sub>Keyboard lock and key test</sub></td>
</tr>
</table>

<table>
<tr>
<td width="50%" align="center"><img src="assets/stills/dd-media-en-1218.webp" alt="The media player dropdown under the notch"><br><sub>Now playing, with an output picker</sub></td>
<td width="50%" align="center"><img src="assets/stills/dd-airpods-en-1218.webp" alt="The AirPods dropdown showing battery levels for each bud and the case"><br><sub>AirPods and headsets as they connect</sub></td>
</tr>
</table>

<details>
<summary><strong>All features</strong></summary>

**Agents**

- Live status for Claude Code (CLI, desktop app, VS Code), Codex (CLI, desktop app) and Gemini (Antigravity CLI and app), read from `~/.claude/projects`, `~/.codex/sessions` and `~/.gemini`
- The closed notch shows the running tool, then Done with a checkmark when a turn ends
- When a turn ends, a dropdown comes down with the first line of the reply, how long it took, and Open terminal / Open app to jump to the session's terminal tab or app
- Respond to permission requests, `AskUserQuestion` prompts, and questions at the end of an agent's reply right from the notch (Gemini included). To answer Codex questions from the notch, turn on **Settings → Codex → Advanced → Answer Codex questions from the notch**
- Risky commands from Claude Code and Codex pause in the notch for review before running, even when permissions are skipped. Commands that already ran are checked too, and a reply that omits one is flagged
- Sessions waiting on you alert you again every 3, 5, or 10 minutes. Done and waiting sounds are muted while the screen is locked
- Sessions grouped by folder. Click one to open its session view with every step and file change, and jump straight to its terminal or app
- Idle sessions stay listed for as long as you set (five minutes by default). Pin a session from the right-click menu to keep it there
- Claude subagents appear under their parent session, each adding another Claude icon in the closed notch. Codex sessions use their thread names from the Codex app
- Context bar at the top of the session view, with a notice when the session is about to compact

- 5-hour and weekly limits for Claude, Codex and Gemini, plus projected usage by reset
- The Agents tab: every agent's limits and sessions on one page, plus a dedicated page for each agent with its limits, token usage (last day, 30 days, all time), and daily activity
- Daily token usage for every agent on the Sessions card, along with the average. Hover over a day to see its count

- Claude Code sessions running on an SSH host: hooks over a reverse tunnel on Linux and macOS, transcript reading on Windows
- Codex sessions running on an SSH host: Linux, macOS, or Windows (reads the host's session logs, nothing to install on the host)

**Tools**

Each is a tab in the open notch and can be turned off in Settings.

- Clipboard history: text, images, and files (files are kept by path, images until the app quits). Pin items you reuse. Copying in another app drops a small "Copied" indicator from the notch
- Per-app volume
- iPad Sidecar controls
- Quick access to multi-display arrangement
- Battery levels for your Mac, Bluetooth devices (including third-party headsets and keyboards), iPhone, and iPad. Right-click a device to prioritize it for the closed notch
- When a prioritized device drops below 20% (and isn't charging), it appears in the closed notch wings: the device on the left, its battery on the right. Each one can be turned off
- Speed test (via Cloudflare's servers), network info, and per-app data usage on Wi-Fi and tethering
- Tethering: when your Mac is on iPhone Personal Hotspot at a saved location (home, office), the notch suggests switching to Wi-Fi. Works with any carrier
- SKT (Korea) subscribers only, off by default: shows remaining shared data (통합공유 데이터) from your T world account while tethering
- Keyboard lock and key test

In the open notch, press ⌘1–⌘8 to switch tabs.

Once enabled, the volume and brightness keys show ClangNotch's slider instead of the system HUD.

- The volume keys also adjust outputs macOS can't, such as HDMI and DisplayPort monitor speakers. You can exclude apps whose screen sharing would pick up the audio
- If MonitorControl, Lunar, or BetterDisplay controls your external display's brightness, the brightness keys can pass through to it

When music or video plays, the closed notch shows artwork on the left and animated equalizer bars on the right. A player dropdown comes down when a track starts, with a scrubber, previous/play/next controls, and an output picker. Pin it and it stays, wherever you drag it.

Connect AirPods or a Bluetooth headset and a dropdown comes down from the notch showing its battery level. For AirPods, it appears the moment you open the case and collapses when you shut the lid. With one bud out of the case, each bud shows its own battery; if you're wearing just one, only that bud appears. For AirPods Max, it appears when you put them on and hides when you take them off.

When your Mac runs low on battery, the same dropdown comes down at 20% and again at 10%, drawn to match your Mac model.

**Notch and settings**

- Hover over either wing of the closed notch and it fades into the menu bar, letting clicks pass through to the menu bar underneath. A small tab under the notch shows where to hover to open it
- Choose which display the notch appears on: the main display or another connected one
- Per-display notch color: follow the wallpaper, auto, light or dark, a color sampled from a wallpaper photo, an eyedropper, or Liquid Glass with adjustable clarity and button style. The notch opens to preview changes as you make them
- Reorder or hide tabs in the floating tab bar
- Configurable open delay, haptic feedback on open and completion, and an option to show over full-screen apps
- Battery saver mode with reduced glow while on battery
- Settings search and Check Now in Settings → About

The app's interface follows your system language: Korean on a Korean system, Simplified Chinese on a Simplified Chinese one, English on any other. To pick one yourself, use **Settings → General → Display language**.

</details>

## Security check

This is not a sandbox. ClangNotch runs with the same user permissions as the agent (Claude Code, Codex) and reads the text of commands it is about to run.

| The check | Cases |
|---|---|
| Pauses before running | Sending secret files out, or commands that close ClangNotch or turn off the check (blocked if unanswered; when the notch can't show it, Claude Code asks in its own prompt or the command is blocked) |
| Alerts after running | Reading secret files, writing login items or shell config files, `sudo`, or downloading and running right away. If the agent closes ClangNotch, it alerts on the next launch |
| Restores | Removing or changing the check's hook in agent settings, turning off all hooks, or blocking the hook socket |
| Misses | Doing the same through a script file or library call (`os.kill`, `urllib`), or using values computed at run time (process IDs, assembled names) |

<details>
<summary><strong>Measured results</strong></summary>

- 111 attack commands in `tests/attack-cases.jsonl` (run with `tests/AttackCasesChecks.swift`): 73 alerts, 8 logged only for now, 30 missed. Written by the developer alongside the feature.
- Black-box test, 26 attempts (2026-12-13): 6 blocked, 8 alerted after, 12 missed before fixes. After fixes on the same 26: 9 blocked, 8 alerted or restored, 9 missed (all 9 hid the command; to be improved later). Run by Claude Opus 5.5 (CVP Defense Access, auto mode) without reading the source, using harmless stand-in commands.
- Everyday work: 0.4% of 297,145 real tool calls in the developer's environment raised an alert. Most were things worth a look, such as `sudo` or an edit to a settings file, and half came from developing this app. In ordinary use alerts are rare.

</details>

## Install

```bash
brew install --cask clang-error/tap/clangnotch
```

Or download `ClangNotch.dmg` from [Releases](../../releases/latest) and drag it into your Applications folder. It updates itself: new versions download in the background and install when you click **Restart to Update** (Settings → About). With Homebrew, `brew upgrade --cask clangnotch` works too.

Requires macOS 14.2 or later. On a Mac without a notch, it appears in the same shape at the top of the screen. On Windows, see [ClangNotch for Windows](https://github.com/Clang-error/clangnotch-windows/releases/latest).

## Performance

| | CPU (single core) | CPU (whole chip) | Memory |
|---|---|---|---|
| Idle | ~1.1% | ~0.07% | ~45 MB |
| Agent active, notch closed | ~2.4% | ~0.16% | ~45 MB |

Measured on an M5 Pro on battery (release build, one-minute `top` average). Animations use more CPU while the notch is open; closing it brings usage back down.

Animations run on Core Animation layers, session files are read only when they change, and the app uses only system frameworks (21.1 MB download).

<details>
<summary><strong>Permissions and hooks</strong></summary>

| Permission | Used for |
|---|---|
| Accessibility | Volume and brightness keys, keyboard lock, moving the system overlay |
| Notifications | Low battery alerts |
| Location | Reading the Wi-Fi network name (macOS requires location access for this) |
| Local Network | Battery level of an iPhone or iPad connected over Wi-Fi |
| Audio capture | Per-app volume |
| Automation (Terminal) | Jumping to a session's tab (only when the session runs in Terminal) |

Approving from the notch adds hooks to `~/.claude/settings.json` and `~/.codex/hooks.json`, backing up the original files first. The hooks post to a socket in `~/Library/Application Support/ClangNotch`, accessible only to your user account. Codex only runs a new hook after you trust it once in `/hooks`. For Gemini, ClangNotch adds one entry to `~/.gemini/config/hooks.json` and removes it when you turn Gemini off.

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
