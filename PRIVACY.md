<p align="center">
  English · <a href="PRIVACY.ko.md">한국어</a>
</p>

# ClangNotch Privacy Policy

Effective: December 29, 2026

This policy covers ClangNotch (the Mac app) and ClangNotch Mobile (the iPhone app), made by the developer behind the GitHub account [Clang-error](https://github.com/Clang-error) ("the developer"). It follows Korea's Personal Information Protection Act.

## 1. In short

- The developer receives no account, name, email, location or usage history.
- The only thing that passes through the developer's server is the **push relay**, and what it gets is deleted as soon as it goes to Apple.
- Everything else the app shows and sends, such as sessions, conversations, documents and the Mac's status, goes straight between your Mac and your iPhone over Tailscale, through no server.

## 2. What is processed, and why

| | Items | Purpose |
|---|---|---|
| Push relay | The iPhone's push token, the Mac's name, counts of sessions at work and waiting, when the work began, counts of shells and subagents, each agent's limit usage (%) and usage forecast, which agent's limit reset and which limit it was (with limit reset alerts on), the Mac's battery level and whether it is charging, whether it is being kept awake, which agent just finished, how many tasks finished today, today's total working time, when the last task finished, the language of the alerts | Updating the iPhone's Lock Screen, Dynamic Island and alerts while the app is closed |

No folder or session names, questions or answers, code or file contents pass through the relay.

Between your Mac and your iPhone, with no server in between:

- While the app is in use, the Mac sends the session list and history: folder and session names, state, model, the app, terminal or SSH host a session runs in, titles of background shells and subagents, open terminals, limits, and tokens by day and project. Each entry in the history can hold one line of a prompt, a question or a result (up to 120 characters).
- When you open a session in the app, the Mac sends that conversation's prompts and replies to the iPhone, with the tools used, the start of each command (up to 300 characters) and the start of what an edit changed in each file (up to 60 lines). Tool output is not part of it. There is no setting to turn this off; the conversation itself is not sent for a session you don't open. Pictures and videos in the conversation go to the iPhone only when they show on its screen, and a video only when you tap it.
- When you open a background shell, the Mac sends its command (up to 4,000 characters) and the end of its output (up to 120 lines). When you open a Markdown or HTML document that a conversation names, the Mac sends that file (up to 2 MB). There is no setting to turn these off; neither is sent unless you open it.
- When a question waits, the Mac sends its text and options with the session list, and the iPhone can send back one of them. With command approval on, the Mac also sends commands waiting for approval and held security alerts (the command, its folder and the reasons), and the iPhone sends back allow or deny.
- With messages on, what you type in a session's message box and the photos you attach go to the Mac, which passes the message to that session. The iPhone can also ask the Mac to stop a session's work or a background shell. Photos are kept on the Mac for a day so the agent can read them, and are deleted after that when another photo arrives, ClangNotch starts, or the mobile app is turned off. When the last device is unpaired, they are deleted about a day later. Messages waiting on the Mac for Gemini are deleted when the device that sent them is unpaired. Messages sent to Claude Code and Codex wait in the agent's own queue and are not deleted. If you installed ClangNotch Bridge, a message to a resting Antigravity app conversation goes through it, and Antigravity may keep that message in its own logs on the Mac.
- With new sessions on, the Mac sends the names and paths of your recent projects, the models it can start and the terminal apps installed, and the iPhone sends back the project, the terminal, the options and the first message.
- In the System tab, the Mac sends its processor, memory, disk, heat, power and network readings, the names of the processes using the most processor time and memory, and the names of the apps keeping it awake. There is no setting to turn this off. With Mac controls on, the iPhone sends what to change: keeping the Mac awake, its energy mode, its display brightness, a process to end, or a background shell to stop.
- In the Scripts and Volume tabs, the iPhone sends the Mac what you do there: a script to run, with the arguments you type, or to stop, a volume to set, and playback commands. The Mac sends back its Tray scripts with their text and output, its volume levels and the track that is playing, and, for the network and battery screens, its data usage (with the SKT data left, when that is on) and battery levels. While connected, it also sends whether it is being kept awake, regardless of which tab is open.
- The Mac keeps the history lines above, for up to the last 30 days, in a file only your account can read, and deletes it when the mobile app is turned off or the last device is unpaired. The iPhone keeps the last session list and history it read, and deletes them when you unpair.
- This goes only to the paired Mac, over your Tailscale network, with the token made at pairing. The developer receives none of it.

The push token and the Mac's name (for example "Jane's MacBook Pro") can identify a person when combined with other information, so they are treated as personal information. The other items are numbers that identify no one.

## 3. How, and consent

- The push relay is used by every Mac except one that holds the developer's signing key (the developer's own).
- When an iPhone is first paired, the Mac shows the items, the purpose, how long they are kept and your right to refuse, and asks for consent.
- **You can refuse.** Without consent the mobile app can't be paired. The Mac app's other features are not affected.

## 4. Retention and deletion

- The relay stores nothing: what it gets is dropped from memory as soon as it goes to Apple's push service.
- The relay's log keeps only each request's kind (start, update, end, limit alert) and result (success, or the reason it failed), deleted automatically after 3 days. It holds no push token, Mac name or IP address.

## 5. Transfers abroad and processors

To deliver push notifications, personal information is transferred as follows.

| Recipient | Country | Items | Purpose | When and how | Kept |
|---|---|---|---|---|---|
| Cloudflare, Inc. | United States (handled at the nearest Cloudflare data center) | All items in section 2 | Running the relay | Each time there is a notification, over an encrypted connection (HTTPS) | Deleted once passed on |
| Apple Inc. | United States | All items in section 2 | Delivering push notifications to the iPhone (APNs) | Each time there is a notification, over an encrypted connection (HTTPS) | As Apple's privacy policy says |

The developer gives personal information to no other third party.

## 6. What goes straight from your device

These connections go from your Mac straight to each company; the developer receives none of it.

- GitHub: checking for and downloading new versions
- Anthropic: with Claude usage turned on, reading your usage with your Claude sign-in
- OpenAI and Google: with Codex or Gemini usage turned on, reading your usage through the `codex` or `agy` program on your Mac, with its own sign-in
- Cloudflare: when you open the Network tab or the network changes while it is open (one empty request, to show the test server), and when you run a speed test
- Apple (Shazam): when you use the song finder, an audio signature made from the sound is sent to identify the song, and its cover image is downloaded
- SK Telecom T world: with SKT data turned on, reading your data balance with your T world sign-in
- Tailscale: the connection between your Mac and iPhone (under Tailscale's privacy policy)
- Sites an HTML document loads from: only after you allow the network for that document in the iPhone app

In the TestFlight beta, Apple may collect crash reports and usage information under its own policy.

## 7. Your rights

- The relay keeps no personal information, so there is nothing left to see, correct or delete.
- You can withdraw consent at any time: turn off the mobile app or remove the device in the Mac app's Settings → Mobile, and after one last push that takes the Live Activity off the iPhone, nothing more goes to the relay.

## 8. Security

- Everything travels over encrypted connections (HTTPS).
- The relay stores nothing.
- The push signing key is kept only as the relay's secret; it is in neither the apps nor the repository.
- The relay takes only fixed number fields and builds each notification itself, so no one can use it to put text of their own on your iPhone.
- Requests are rate-limited per device and per address.

## 9. Contact

- Person responsible: the developer (GitHub account Clang-error)
- Contact: [GitHub issues](https://github.com/Clang-error/clangnotch/issues)

In Korea you can also report or seek advice on a privacy issue at the Personal Information Infringement Report Center (privacy.kisa.or.kr, 118) or the Personal Information Dispute Mediation Committee (www.kopico.go.kr, 1833-6972).

## 10. Changes

When this policy changes, this document is updated with a new effective date and the change is noted in the GitHub release notes.
