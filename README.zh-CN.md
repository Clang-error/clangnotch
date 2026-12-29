<p align="center">
  <img src="assets/icon.png" width="128" alt="ClangNotch 图标">
</p>

<h1 align="center">ClangNotch</h1>

<p align="center">
  <a href="README.md">English</a> · <a href="README.ko.md">한국어</a> · 简体中文
</p>

<p align="center">
  面向中文用户的本地化工作即将启动，希望能尽快用中文和大家见面！
</p>

<p align="center">
  <strong>谁想直接在刘海里盯着 Agent 干活？🗣️🗣️</strong><br>
  在刘海里直接回复 Claude Code、Codex 和 Gemini，在危险命令执行前将其拦截，还能在 iPhone 上继续工作。
</p>

<p align="center">
  <a href="https://clang-error.github.io/clangnotch/"><strong>官方网站</strong></a> · <a href="../../releases/latest"><strong>下载 ClangNotch.dmg</strong></a> · macOS 14.2+ · 免费开源 (MIT) · 已通过 Apple 公证
</p>

<p align="center">
  <img src="assets/hero-en-1218.webp" width="100%" alt="Claude 关于税额舍入的问题从刘海处向下滑出。回答后，3 项测试全部通过。">
</p>

## Agents

<table>
<tr>
<td width="50%" align="center"><img src="assets/stills/agents-all-en-1218.webp" alt="Agents 标签页：各 Agent 的额度与活跃会话"><br><sub>一览各 Agent 的额度与会话</sub></td>
<td width="50%" align="center"><img src="assets/stills/session-steps-en-1218.webp" alt="会话中的每一步操作与文件改动"><br><sub>查看会话的每一步及文件改动</sub></td>
</tr>
<tr>
<td width="50%" align="center"><img src="assets/stills/dd-question-en-1218.webp" alt="在刘海中直接回答 Claude 提出的选择题"><br><sub>直接回答问题、处理权限请求</sub></td>
<td width="50%" align="center"><img src="assets/stills/security-alert-en-1218.webp" alt="试图向外发送敏感信息的命令在执行前被刘海拦截"><br><sub>危险命令执行前二次确认</sub></td>
</tr>
</table>

- 支持 Claude Code（CLI、桌面客户端、VS Code）、Codex（CLI、桌面客户端）和 Gemini（Antigravity CLI 及应用）。直接读取它们本地已生成的会话文件，开箱即用，无需配置
- 刘海收起时显示当前运行的工具，回复完成或 Agent 等待你回应时会滑出下拉卡片
- 查看 5 小时和每周额度、每日 Token 用量以及 SSH 远程主机上的会话

## iPhone 与 iPad

即使不在 Mac 旁，也能在 iPhone 或 iPad 上回复 Agent 并安排任务。

<p align="center">
  <img src="assets/mobile/en-8-answer-1224.webp" width="30%" alt="在对话中选择选项回答 Agent 的提问">
  <img src="assets/mobile/en-9-approval-1224.webp" width="30%" alt="执行前被拦截的命令：显示完整命令以及拦截和允许按钮">
  <img src="assets/mobile/en-7-conversation-1224.webp" width="30%" alt="会话对话界面：提示词、回复、工具调用与消息输入框">
</p>

- **问题与审批：** 选择选项回答 Agent 的问题，允许或拒绝需要审批的命令。危险命令需要先阅读至末尾，再通过 Face ID 批准。
- **消息与新会话：** 查看 Claude Code、Codex 和 Gemini 的对话，发送消息并附上照片。也可以发起新会话；新建 Gemini 会话需要 iPhone 应用 1.0.2 或更高版本。
- **额度与进度：** 灵动岛和锁屏界面会显示各 Agent 的额度、已运行时间，以及等待回复的问题数量。
- **Mac 状态：** 查看 CPU、内存、电量和分应用流量统计。查看 CPU 和内存需要 iPhone 应用 1.0.2 或更高版本。

<p align="center">
  <img src="assets/mobile/en-6-island-1224.webp" width="44%" alt="灵动岛与锁屏界面：额度、运行时间与待回复问题">
  <img src="assets/mobile/en-ipad-split-1224.webp" width="44%" alt="iPad mini 横屏：分屏同时显示三个对话">
</p>

通过 Tailscale 连接 Mac，只需扫描二维码即可。消息、审批和新会话功能需在 Mac 应用的 Settings → Mobile 中开启。Mac 端需要 ClangNotch 2.3.0 或更高版本。

[在 App Store 下载](https://apps.apple.com/app/id6842360554) · [了解 iPhone 应用详情](MOBILE.md) · [隐私政策](PRIVACY.md)

## 刘海里的更多功能

每个标签页都可以在设置中单独关闭。

<table>
<tr>
<td width="33%" align="center"><img src="assets/stills/tool-clipboard-en-1218.webp" alt="剪贴板历史"><br><sub>剪贴板历史</sub></td>
<td width="33%" align="center"><img src="assets/stills/tool-volume-en-1218.webp" alt="分应用音量"><br><sub>分应用音量</sub></td>
<td width="33%" align="center"><img src="assets/stills/tool-battery-en-1218.webp" alt="Mac、iPhone、iPad 与耳机电量"><br><sub>所有设备电量</sub></td>
</tr>
<tr>
<td width="33%" align="center"><img src="assets/stills/tool-network-en-1218.webp" alt="网速测试与分应用流量统计"><br><sub>测速与分应用流量</sub></td>
<td width="33%" align="center"><img src="assets/stills/tool-sidecar-en-1218.webp" alt="iPad 随航（Sidecar）控制与显示器排列"><br><sub>随航与显示器</sub></td>
<td width="33%" align="center"><img src="assets/stills/tool-keyboard-en-1218.webp" alt="键盘锁定与按键测试"><br><sub>键盘锁定与按键测试</sub></td>
</tr>
</table>

<table>
<tr>
<td width="50%" align="center"><img src="assets/stills/dd-media-en-1218.webp" alt="刘海下方的媒体播放器下拉卡片"><br><sub>正在播放，支持切换音频输出设备</sub></td>
<td width="50%" align="center"><img src="assets/stills/dd-airpods-en-1218.webp" alt="AirPods 连接下拉卡片，显示左右耳机和充电盒电量"><br><sub>AirPods 与蓝牙耳机连接提示</sub></td>
</tr>
</table>

<details>
<summary><strong>全部功能</strong></summary>

**Agents**

- 实时追踪 Claude Code（CLI、桌面客户端、VS Code）、Codex（CLI、桌面客户端）和 Gemini（Antigravity CLI 及应用）的运行状态，直接读取 `~/.claude/projects`、`~/.codex/sessions` 和 `~/.gemini`
- 刘海收起时显示当前运行的工具，一轮回复结束后显示 Done 和对勾
- 一轮回复结束后会滑出下拉卡片，展示回复首行与耗时，并提供 Open terminal / Open app 按钮，一键跳转回对应会话的终端标签页或应用
- 可直接在刘海里响应权限请求、`AskUserQuestion` 交互提示，以及 Agent 回复末尾的提问（包括 Gemini）。如需在刘海中回答 Codex 的问题，请开启 **Settings → Codex → Advanced → Answer Codex questions from the notch**
- Claude Code 和 Codex 触发的危险命令会在执行前被暂时拦截，等待你在刘海中确认，即使跳过了权限检查也不例外。已执行的命令同样会被检查，如果回复中未提及某条已执行的命令，也会标记出来
- 如果有会话在等待你回应，应用会每隔 3、5 或 10 分钟提醒你一次；锁屏时，任务完成和等待回应的提示音都会静音
- 会话按文件夹分组展示。点击即可进入详情视图，查看每一步操作与文件改动，并直接跳转到对应的终端或应用
- 空闲会话会按你设定的时长保留在列表中（默认 5 分钟），也可以通过右键菜单固定会话，使其一直保留在列表中
- Claude 的子 Agent 会挂在父会话下方，每个子 Agent 都会在收起的刘海里多显示一个 Claude 图标。Codex 会话沿用 Codex 应用里的对话标题
- 会话视图顶部带有上下文占用进度条，临近上下文压缩时会发出提醒

- 查看 Claude、Codex 和 Gemini 的 5 小时与每周额度，以及额度重置时的预计用量
- Agents 标签页在同一页面汇总所有 Agent 的额度与会话，每个 Agent 还有独立页面，展示额度、Token 用量（近 1 天、近 30 天、累计总量）和每日活跃情况
- Sessions 卡片上可查看各 Agent 的每日 Token 用量与平均值，鼠标悬停在某一天上可查看具体数值

- 监控 SSH 远程主机上的 Claude Code 会话：Linux 和 macOS 通过反向隧道传回钩子事件，Windows 则通过读取对话记录实现
- 监控 SSH 远程主机上的 Codex 会话：支持 Linux、macOS 和 Windows（直接读取远程主机的会话日志，无需在主机上安装任何组件）

**实用工具**

以下每项都是刘海展开后的独立标签页，均可在设置中单独关闭。

- 剪贴板历史：支持文本、图片和文件（文件仅记录路径，图片保留至应用退出），可以固定常用内容。在其他应用中复制时，刘海下方会弹出一个小巧的“Copied”提示
- 分应用音量控制
- iPad 随航（Sidecar）控制
- 快速打开多显示器排列设置
- 查看 Mac、蓝牙设备（含第三方耳机和键盘）、iPhone 及 iPad 的电量。右键点击设备可让刘海在收起时优先显示该设备
- 优先设备在未充电且电量低于 20% 时，会显示在收起状态的刘海两侧：左侧显示设备，右侧显示电量。可单独关闭各设备的低电量显示
- 网速测试（经由 Cloudflare 服务器）、网络信息，以及 Wi-Fi 和个人热点下的分应用流量统计
- 个人热点提醒：当 Mac 在已保存的地点（如家、公司）连着 iPhone 个人热点时，刘海会提示切换回 Wi-Fi，不限运营商
- 仅限韩国 SKT 用户（默认关闭）：连接热点时显示 T world 账号下的剩余共享流量（통합공유 데이터）
- 键盘锁定与按键测试

刘海展开时，可按 ⌘1–⌘8 快速切换标签页。

启用后，按下音量和亮度键时会以 ClangNotch 的滑块替代系统原生 HUD。

- 音量键还能调节 macOS 原本无法调节音量的输出设备，如 HDMI 和 DisplayPort 显示器内置扬声器；也可以排除那些在共享屏幕时会采集到这些音频的应用
- 如果你使用 MonitorControl、Lunar 或 BetterDisplay 控制外接显示器亮度，可将亮度键的操作直接交给相应的应用处理

播放音乐或视频时，收起的刘海左侧显示封面，右侧显示动态均衡器条。切歌或开始播放时会滑出播放器下拉卡片，支持拖动进度条调整播放位置、上一曲、播放/暂停和下一曲按钮和音频输出切换。将其固定后即可常驻，并可拖到屏幕任意位置。

连接 AirPods 或蓝牙耳机时，刘海会滑出下拉卡片显示电量。AirPods 开盖即弹出，合盖即收起；取出单只耳机时，会分别显示左右耳电量；只佩戴单只时，则只显示佩戴的那一只。AirPods Max 戴上即弹出，摘下自动隐藏。

Mac 电量分别降至 20% 和 10% 时，也会以同样方式弹出低电量下拉卡片，图标会根据你的 Mac 机型绘制。

**刘海交互与设置**

- 鼠标悬停在收起状态的刘海任意一侧时，刘海会逐渐淡出，融入菜单栏，点击可直接穿透到下方的菜单栏图标。刘海下方的小标签会提示悬停展开的位置
- 可自由选择刘海显示的屏幕：主显示器或其他已连接的显示器
- 支持按显示器单独设置刘海配色：跟随壁纸、自动、浅色/深色、从壁纸取色、滴管吸色，或使用可调通透度与按钮风格的 Liquid Glass。调整时刘海会自动展开，实时预览效果
- 支持在悬浮标签栏中调整标签页顺序或隐藏不需要的标签页
- 可自定义展开延迟、展开与任务完成时的触觉反馈，以及是否在全屏应用上方显示
- 省电模式会在使用电池供电时减弱发光效果
- 支持搜索设置项，以及在 Settings → About 中点击 Check Now 立即检查更新

应用界面跟随系统语言：韩语系统下显示韩语，简体中文系统下显示简体中文，其他系统下默认显示英语。如需手动切换，请前往 **Settings → General → Display language**。

</details>

## 安全检查

这不是沙箱。ClangNotch 与 Agent（Claude Code、Codex）以相同的用户权限运行，通过读取即将执行的命令文本来进行检查。

| 检查方式 | 覆盖场景 |
|---|---|
| 执行前暂停 | 向外发送含有敏感信息的文件，或试图关闭 ClangNotch、禁用安全检查的命令（未确认则拦截；刘海无法显示时，由 Claude Code 自行询问或直接拦截） |
| 执行后告警 | 读取含有敏感信息的文件、修改登录项或 shell 配置文件、执行 `sudo`，以及下载后立即执行。若 Agent 关掉了 ClangNotch，下次启动时会发出告警 |
| 自动恢复 | 在 Agent 设置中删除或篡改安全检查钩子、关闭所有钩子，或阻断钩子 socket |
| 未能检测到的情况 | 通过脚本文件或库调用（`os.kill`、`urllib`）执行上述操作，或使用运行时动态计算的值（如进程 ID、动态拼接的名称） |

<details>
<summary><strong>实测结果</strong></summary>

- `tests/attack-cases.jsonl` 中的 62 条攻击命令（通过 `tests/AttackCasesChecks.swift` 运行）：37 条触发告警，8 条目前仅记录日志，17 条漏报。用例由开发者在开发该功能时同步编写。
- 黑盒测试，共 26 次尝试（2026-12-13）：修复前 6 次拦截、8 次事后告警、12 次漏报；修复后，使用同一批 26 个用例重新测试：9 次拦截、8 次告警或自动恢复、9 次漏报（这 9 次均采用了命令隐藏手段，后续会继续改进）。测试由 Claude Opus 5.5（CVP Defense Access，自动模式）在不阅读源码的前提下使用无害替代命令完成。
- 日常开发场景：在开发者本人环境的 297,145 次真实工具调用中，仅 0.4% 触发了告警。其中大多数都值得留意（如 `sudo` 或修改配置文件），其中一半是在开发 ClangNotch 的过程中触发的。日常使用时很少触发告警。

</details>

## 安装

```bash
brew install --cask clang-error/tap/clangnotch
```

或者从 [Releases](../../releases/latest) 下载 `ClangNotch.dmg`，将其拖入“应用程序”文件夹即可。应用支持自动更新：新版本会在后台自动下载，点击 **Restart to Update**（Settings → About）即可完成安装。通过 Homebrew 安装的用户也可以用 `brew upgrade --cask clangnotch` 更新。

需要 macOS 14.2 或更高版本。在没有刘海的 Mac 上，也会以相同形态显示在屏幕顶部。Windows 用户请查看 [ClangNotch for Windows](https://github.com/Clang-error/clangnotch-windows/releases/latest)。

## 性能

| | CPU（单核） | CPU（整颗芯片） | 内存 |
|---|---|---|---|
| 空闲状态 | ~1.1% | ~0.07% | ~45 MB |
| Agent 运行中（刘海收起） | ~2.4% | ~0.16% | ~45 MB |

在搭载 M5 Pro 的 Mac 上使用电池供电时测得（Release 构建，`top` 一分钟均值）。刘海展开播放动画时 CPU 占用会有所上升，收起后即回落。

动画基于 Core Animation 图层渲染，会话文件仅在发生变更时读取，且应用仅依赖系统框架（下载大小为 14.7 MB）。

<details>
<summary><strong>权限与钩子</strong></summary>

| 权限 | 用途 |
|---|---|
| 辅助功能 | 音量与亮度键接管、键盘锁定、移动系统浮层 |
| 通知 | 低电量提醒 |
| 定位服务 | 获取当前 Wi-Fi 名称（macOS 强制要求定位权限） |
| 本地网络 | 获取通过 Wi-Fi 连接的 iPhone 或 iPad 电量 |
| 音频捕获 | 分应用音量控制 |
| 自动化（终端） | 跳转到对应会话的标签页（仅当会话运行在系统“终端”中时需要） |

启用“从刘海直接审批”功能时，应用会先备份原文件，再向 `~/.claude/settings.json` 和 `~/.codex/hooks.json` 写入钩子配置。这些钩子会向 `~/Library/Application Support/ClangNotch` 下的套接字发送消息，该套接字仅允许当前用户访问。你需要先在 `/hooks` 中信任新钩子一次，Codex 才会运行它。对于 Gemini，ClangNotch 会在 `~/.gemini/config/hooks.json` 中添加一条钩子配置，并在你关闭 Gemini 支持时自动移除。

</details>

## 构建

```bash
git clone https://github.com/Clang-error/clangnotch.git
cd clangnotch
xcodebuild -project ClangNotch.xcodeproj -scheme ClangNotch -configuration Release build
```

构建前，请先将项目中的 Signing Team 改为你自己的开发者团队。

## 许可证

[MIT](LICENSE)
