# Security

## Reporting a vulnerability

Report it privately through GitHub: open the [Security tab](https://github.com/Clang-error/clangnotch/security) and choose **Report a vulnerability**. Please don't open a public issue for it.

You will get a reply within two days.

It helps to include:

- the ClangNotch version (Settings → About) and your macOS version
- the steps that lead to the problem
- what someone could do with it

## Supported versions

The latest release and the latest beta. A fix goes into the next release; older versions are not patched.

## What the app touches

For judging whether something is in scope:

- **Local receiver.** ClangNotch takes the hooks Claude Code and Codex post on a Unix socket in `~/Library/Application Support/ClangNotch`, a folder only your account can open (until 1.5.0 it was `127.0.0.1:4318`, which other accounts on the Mac could reach). Any program running as you can still post to it. The notch's approval dropdown spells out invisible characters. Allow stays off for a command with a sign of danger (running a downloaded script, `sudo`, touching SSH keys and the like, or too long to check), and for a command too long to show at once until it has been opened and scrolled to the end; a very long one can only be answered in the agent's own prompt. Settings → Privacy and Security can turn either lock off for someone who accepts the risk; both are on by default. File edits show their paths, not their contents.
- **Agent files.** It reads session files under `~/.claude`, `~/.codex` and `~/.gemini`, the Claude app's session list, Codex's and Antigravity's logs and the environment of the processes the sessions run in (to find their terminal tab). At launch, while an agent is turned on, it adds its hooks to `~/.claude/settings.json` (approvals, questions, notifications, the check before a command runs, and a copy of the status line's input; next steps and new session offers when those settings are on), `~/.codex/hooks.json` (approvals and the check before a command runs; questions when answering them from the notch is on) and `~/.gemini/config/hooks.json` (turn starts, tool ends and stops, questions, and messages from a paired phone; with Gemini usage on, also a status line in `~/.gemini/antigravity-cli/settings.json`), backing up the originals first. For Gemini's limits it starts `agy` on its own every five minutes while no Antigravity CLI window shows them, and stops it once they arrive. Programs that aren't part of macOS (`codex`, `tmux`, a terminal's command line tool) run without ClangNotch's privacy permissions.
- **SSH hosts.** A password or key passphrase you choose to save is kept in the Keychain, together with the host keys it may be sent to. A host with a saved one is reached without reading `~/.ssh/config` (what the config says about it is passed along, and a host behind a proxy can't use a saved password), and the helper that hands the secret to `ssh` answers only an `ssh` that ClangNotch itself started that way, for ssh's own password or passphrase prompt. What a host sends back through its tunnel comes in apart from this Mac's own hooks and can only show that host's sessions and questions, never an approval.
- **Energy mode helper.** Off unless you install it from the Battery tab (click the Mac's row, then the install button) and allow it in System Settings → General → Login Items. It then runs as root to change the Mac's energy mode without a password. It takes only a mode number (automatic, low power or high power) and runs one fixed `pmset` command; it answers only ClangNotch signed by this developer, and a release build also refuses a copy a debugger can attach to. ClangNotch talks only to a helper with the same signature. Remove it from Settings → Devices and Network or from Login Items.
- **Mobile link.** Off until you turn on Settings → Mobile. ClangNotch then answers on this Mac's Tailscale address only (port 47240; plain HTTP inside Tailscale's encrypted tunnel). Pairing takes the QR from Add device: a six-digit code that lasts five minutes and closes after five wrong tries. Each phone gets its own random token; the Mac keeps only its SHA-256 hash, the phone keeps it in its Keychain, and removing the device revokes it. A paired phone can read sessions and their conversations, the Markdown and HTML files a conversation names, the output of background shells, history, usage limits, tokens, batteries, data per app, the Mac's load with its top processes, and the Tray's scripts with their output. It can answer questions, run and stop the Tray's scripts (while the Tray is on), and set volumes and playback. Four more things each need their own switch in Settings → Mobile, off by default: sending messages and stopping a session's work, starting Claude Code and Codex sessions, allowing or denying commands, and controlling the Mac (keep awake, energy mode, display brightness, ending one of your own processes from the list it was shown). Stopping a background shell needs messages or Mac controls on. Unpairing deletes that phone's messages still waiting for Gemini. Unpairing the last one also ends the keep-awake and the dimming, and deletes the saved history at once and the photos sent from phones about a day later. An HTML file opens on the phone with the network blocked until you allow it for that file.
- **Messages from the phone.** Turning them on adds one line to `~/.zshrc` that puts a ClangNotch folder first in the `PATH`. `claude` and `agy` started in a new zsh tab then run through a helper that holds their terminal, so that a message can be typed into it; it takes connections only from ClangNotch. Turning them off removes the line. For the Antigravity app you can also install ClangNotch Bridge, two files in `~/.gemini/config/sidecars/clangnotch-bridge`. Antigravity runs it once you enable it there, and it answers only programs running as you. Remove it from Settings → Mobile.
- **Push relay.** The phone's Lock Screen, Dynamic Island and alerts change with the app closed only through Apple's push service, which needs the developer's key. A Mac without it (every Mac but the developer's) sends those pushes through a relay, a Cloudflare Worker at `clangnotch-push.clangnotch.workers.dev` whose source is in `PushRelay/`, and only after you allow it when adding a device. What passes through: the phone's push token, the Mac's name, counts of sessions, shells and subagents, when the work began, limit percentages and usage forecasts, which limit reset, the Mac's battery, which agent finished, today's finished count and working time, when the last task finished, and the language of the alerts; no folder or session names, questions or code. The Worker builds each push itself from those numbers, so it can't be used to send text of a caller's choosing, stores nothing, keeps the key as a secret, and logs only each request's kind and result for three days. More in [PRIVACY.md](PRIVACY.md).
- **Updates.** A new version is downloaded from this repository's releases over HTTPS and put in place when you click Restart to Update or, with "Install downloaded updates automatically" on (the default), by itself once your agents are idle and the notch is closed. Either way only if its bundle identifier, version, Developer ID signature and notarization check out.
- **Network.** GitHub for update checks and the What's New text. With their features on: Anthropic for Claude usage (with Claude Code's own sign-in, refreshing it when it has expired), OpenAI for Codex usage (through the `codex` command line tool, with its own sign-in), Google for Gemini usage (through `agy`, with its own sign-in), Apple's push service directly or through the push relay for a paired phone, Cloudflare for the speed test, SK Telecom for the T world shared data balance (with the T ID you save), and the SSH hosts you add. Clipboard history and key presses stay on this Mac.

---

## 한국어

취약점은 공개 이슈로 올리지 말고 GitHub의 비공개 제보로 알려 주세요. [Security 탭](https://github.com/Clang-error/clangnotch/security)에서 **Report a vulnerability**를 누르면 됩니다. 2일 안에 답합니다.

ClangNotch 버전(설정 → 정보), macOS 버전, 재현 순서, 그 문제로 무엇을 할 수 있는지를 함께 적어 주시면 도움이 됩니다.

지원하는 버전은 최신 릴리스와 최신 베타입니다. 수정은 다음 릴리스에 들어가고, 예전 버전은 따로 고치지 않습니다.

앱이 무엇을 읽고 어디와 통신하는지는 위 영어 "What the app touches"에 있습니다. 모바일 앱 연결과 푸시 중계가 주고받는 정보는 [개인정보처리방침](PRIVACY.ko.md)에 정리돼 있습니다.
