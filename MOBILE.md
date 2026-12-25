<p align="center">
  English · <a href="MOBILE.ko.md">한국어</a>
</p>

# ClangNotch Mobile (beta)

The iPhone and iPad app for ClangNotch: what your Mac's Claude Code, Codex and Gemini sessions are doing, their limits and your tokens, and a way to keep them moving while you're away.

[Join the TestFlight beta](https://testflight.apple.com/join/sAyxH86z)

Needs ClangNotch 2.0.2 or later on the Mac, and [Tailscale](https://tailscale.com) on both the Mac and the iPhone. There is no account and no server: the iPhone talks to your Mac over your own Tailscale network.

## Pairing

On the Mac, open ClangNotch's **Settings → Mobile → Mobile app → Add device**. A QR code shows; scan it with the iPhone app, or paste its link.

<p align="center">
  <img src="assets/mobile/en-0-pairing-1224.webp" width="30%" alt="The iPhone app's pairing screen">
</p>

## Agents

**All** puts every agent's limits on one page, with the 5-hour or weekly window, and lists the sessions at work: the ones waiting on you first, then each with its model, where it runs, its subagents and background shells.

Each agent has its own page with its limits and where they're heading by the reset, its sessions, its tokens (last day, 30 days, all time) and its activity by day or week.

<p align="center">
  <img src="assets/mobile/en-1-overview-1224.webp" width="30%" alt="Sessions: three agents' limits, needs-you card, and active sessions">
  <img src="assets/mobile/en-2-history-1224.webp" width="30%" alt="History: work grouped by session and day">
  <img src="assets/mobile/en-3-stats-1224.webp" width="30%" alt="Stats: daily summary, token trend, and agent share">
</p>

The last reading stays on the iPhone, so the app shows it at once when it opens and updates as the Mac answers.

## Conversations

Tap a session to read its conversation: your prompts, the agent's replies, and each run of tools folded into one capsule you can open, with the files it changed. The Mac sends it only when you open the session; scroll to the top for earlier messages. Claude, Codex and Gemini sessions open this way, except Claude sessions over SSH. Needs ClangNotch 2.1.0 or later on the Mac.

When a session waits on a question that the notch could answer, pick an option on the iPhone. Codex questions need **Answer Codex questions from the notch** on in the Mac's Settings → Codex.

<p align="center">
  <img src="assets/mobile/en-7-conversation-1224.webp" width="30%" alt="A session's conversation: prompts, replies, folded tools, and message box">
  <img src="assets/mobile/en-8-answer-1224.webp" width="30%" alt="A waiting question with changed files and options to pick">
</p>

## Documents, shells and terminals

Open the Markdown and HTML files a conversation names, as a preview or as source. An HTML file can't use the network until you allow it. Tap a background shell to read the end of its output, or to stop it. Terminals open on the Mac with an agent at rest are listed too. Needs ClangNotch 2.3.0 or later on the Mac.

## Messages

Type in a session's message box to send it to Claude Code, Codex or Gemini on the Mac, with up to 6 photos. A long message goes in whole. While the agent works, the message waits and goes in when it stops; **Send Now** puts it in at once. If a Gemini session closes or moves on to other work meanwhile, the message stays **On Hold** until you tap Send Now. Turn on **Messages from the mobile app** in the Mac's Settings → Mobile, which adds one line to `~/.zshrc`: Claude Code and Gemini CLI started in a new zsh tab after that take messages in any terminal, but not over SSH or inside tmux. Codex takes them in any terminal, tmux included, and in the Codex app. With messages on, you can also stop what a Claude Code or Gemini CLI session is doing. Needs ClangNotch 2.3.0 or later on the Mac.

On the iPad, you can split the screen into up to 4 conversations.

<p align="center">
  <img src="assets/mobile/en-ipad-sessions-1224.webp" width="48%" alt="iPad mini: sessions, limits, and active agents">
  <img src="assets/mobile/en-ipad-stats-1224.webp" width="48%" alt="iPad mini: daily summary, token trend, agent share, and heatmap">
</p>

<p align="center">
  <img src="assets/mobile/en-ipad-split-1224.webp" width="68%" alt="iPad mini: split view with three conversations side by side">
</p>

## New sessions

Pick a project, a terminal, a model and options, write the first message, and Claude Code, Codex or Gemini CLI starts in the Mac's terminal. Turn on **New sessions from the mobile app** in the Mac's Settings → Mobile; it's off by default. Needs ClangNotch 2.3.0 or later on the Mac.

## Approvals

Commands waiting for approval and held security alerts show on the iPhone too, to allow or deny. A risky command opens in full first and asks for Face ID once. Turn on **Command approval in the mobile app** in the Mac's Settings → Mobile; it's off by default. Needs ClangNotch 2.3.0 or later on the Mac.

<p align="center">
  <img src="assets/mobile/en-9-approval-1224.webp" width="30%" alt="A risky command held before running, with full command view and block/allow controls">
</p>

## Sessions and history

The Sessions tab lists sessions by what they need, past sessions by day, and statistics. History shows each session's work in order: tasks started and finished, questions, approvals, and build and test results.

## Support by agent

| Client | Conversation | Questions | Messages | Approvals |
|---|---|---|---|---|
| Claude Code CLI | ✓ | ✓ | ✓ | ✓ |
| Claude Code app | ✓ | ✓ | – | ✓ |
| Codex CLI | ✓ | ✓ | ✓ | ✓ |
| Codex app | ✓ | ✓ | ✓ | ✓ |
| Gemini CLI (agy) | ✓ | ✓ | ✓ | – |
| Antigravity app | ✓ | ✓ | ✓ | – |
| Claude Code (SSH) | – | ✓ | – | – |
| Codex (SSH) | ✓ | – | – | – |

Claude Code and Gemini CLI (1.6.4 or later) take messages once started in a new zsh tab, except inside tmux. The Antigravity app takes messages while working, and while idle once **ClangNotch Bridge** is installed from Settings → Mobile and enabled in Antigravity's **Automations**.

## System

**System** shows the Mac's processor, memory, disk, heat and power, battery levels, and the processes using the most. With **Mac controls from the mobile app** on in the Mac's Settings → Mobile (off by default), you can keep the Mac awake, change its energy mode and display brightness, and end a process after Face ID or your passcode. Unpairing the last device ends the keep-awake and the dimming. Needs ClangNotch 2.3.0 or later on the Mac.

## Network, Battery, Volume and Scripts

**Network** shows how much data each app on the Mac used, on Wi-Fi and on tethering, for today, 7 days or 30 days (when per-app data is on in ClangNotch). **Battery** shows the Mac and the devices ClangNotch sees: AirPods, iPad, keyboards; with the System tab, it is there instead of in a tab of its own. **Volume** sets each app's volume on the Mac and controls the Mac's media player. **Scripts** runs the Mac's Tray scripts.

<p align="center">
  <img src="assets/mobile/en-4-network-1224.webp" width="30%" alt="Network: data by app on Wi-Fi">
  <img src="assets/mobile/en-5-battery-1224.webp" width="30%" alt="Battery: the Mac and other devices">
</p>

## Dynamic Island and Lock Screen

At rest the island shows each agent's limit; at work, who's working and for how long; and a count when questions wait for you. The Lock Screen shows the same with the Mac's battery.

<p align="center">
  <img src="assets/mobile/en-6-island-1224.webp" width="90%" alt="The Dynamic Island at rest, at work and waiting, and the Lock Screen at work and finished today">
</p>

When a session finishes, the island shows that agent and a check. The island, the Lock Screen and limit reset alerts keep up with the app closed too: the pushes pass through a relay that stores nothing, which the Mac asks you to allow when you add the device.

[Privacy Policy](PRIVACY.md)
