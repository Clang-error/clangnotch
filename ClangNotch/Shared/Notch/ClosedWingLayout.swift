import Foundation

/// What the closed notch's two wings show and how wide they are: one ordered list of parts
/// per wing. A wing's width is the sum of its parts, and the view draws the same list.

/// The sizes of the pieces each app draws in the wings. Declared here and filled in by each
/// app in an extension (the Mac's in Views/Notch/ClosedWingMetrics+Mac.swift), so this file
/// needs nothing of either app's drawing: `text` for the wings' system font, `monoText` for
/// durations, the rest for the drawn parts.
enum ClosedWingMetrics {
    enum Weight { case medium, semibold }
}

enum ClosedWingAgent: Equatable {
    case claude, codex, gemini
}

struct ClosedWingInput {
    struct Tool: Equatable {
        var name: String
        var isRunning = true
        var duration = ""
    }

    struct Agent {
        /// Has activity, the grace after it and its waits included, and its source is shown.
        var isActive = false
        /// A session of its is at work now.
        var isWorking = false
        var activeTool: Tool?
        var recentTool: Tool?
        var isQuestionWaiting = false
        /// A session of its is at work that isn't the one waiting on a question.
        var worksBesideQuestion = false
        var iconCount = 0
        var shells = 0
        var turnStart: Date?
    }

    /// A script the user ran, going on for a while.
    struct Script {
        var name: String
        var count: Int
        var start: Date
    }

    var claude = Agent()
    var codex = Agent()
    var gemini = Agent()
    var needsPermission = false
    var permissionAgent: ClosedWingAgent = .claude
    var isKeyboardLocked = false
    var done: ClosedWingAgent?
    var airPods: (left: CGFloat, right: CGFloat)?
    var tether: (place: String, connected: String)?
    var tetherTitle = ""
    var isNowPlaying = false
    var nowPlayingMini = true
    var hasLowBattery = false
    /// What the left wing shows now; it follows `sourceLabel` one wipe at a time, so it may lag.
    var shownLabel = ""
    var script: Script?
}

enum ClosedWingPart: Equatable {
    enum ShellPlace: Equatable {
        case afterLabel
        case beforeLabel
        case small
        case beforeDuration
    }

    case airPods(width: CGFloat)
    case artwork
    case batteryIcon
    case hotspot
    case tetherTitle(String)
    case tetherStatus(String)
    case answer(ClosedWingAgent)
    case needsOK
    case locked
    case mark(ClosedWingAgent, done: Bool)
    case doneText
    case check
    case icons(ClosedWingAgent, count: Int, leading: Bool)
    /// No agent's icon fits (a tool outlasting its agent's activity): the plain dot.
    case dot(active: Bool)
    case label(String, strong: Bool, tone: ClosedWingAgent, paused: Bool)
    /// The agent whose shells they are: the badge takes its colour.
    case shells(Int, ShellPlace, ClosedWingAgent)
    case geminiMark
    case time(start: Date?, shells: Int, of: ClosedWingAgent)
    case spinner
    case duration(String)
    case bars
    case miniBars
    case batteryBadge(showsIcon: Bool)
    case scriptMark
    case scriptName(String)
    case scriptCount(Int)
    /// The script's last line of output: a fixed width, so new lines don't resize the wings.
    case scriptTime(Date)

    var width: CGFloat {
        switch self {
        case .airPods(let width): return width
        case .artwork: return ClosedWingLayout.artworkSize
        case .batteryIcon: return ClosedWingMetrics.batteryIcon
        case .hotspot: return 14
        case .tetherTitle(let text): return ClosedWingMetrics.text(text, 10, .semibold)
        case .tetherStatus(let text): return ClosedWingMetrics.text(text, 10, .medium)
        case .answer: return ClosedWingMetrics.text("Answer", 10, .semibold)
        case .needsOK: return ClosedWingMetrics.text("Needs OK", 10, .semibold)
        case .locked: return ClosedWingMetrics.text("Locked", 10, .semibold) + 18
        case .mark: return ClosedWingMetrics.agentIcon
        case .doneText: return ClosedWingMetrics.text("Done", 10, .medium)
        case .check: return ClosedWingMetrics.check
        case .icons(_, let count, _): return ClosedWingMetrics.icons(count)
        case .dot: return 8
        case .label(let text, _, _, _):
            return min(ClosedWingLayout.labelCap, ClosedWingMetrics.text(text, 10, .medium) + 12)
        case .shells(let count, let place, _): return ClosedWingMetrics.shells(count, small: place == .small)
        case .geminiMark: return ClosedWingLayout.geminiMarkSize
        case .time(let start, let shells, _):
            if shells > 0 { return ClosedWingMetrics.shells(shells, small: false) + (start == nil ? 0 : 4 + ClosedWingMetrics.elapsed) }
            return start == nil ? 0 : ClosedWingMetrics.elapsed
        case .spinner: return 8
        // Durations draw in the monospaced design, which is wider than the proportional font;
        // a wing sized to the narrower font wrapped "1.1s" as "1." over "1s".
        case .duration(let text): return ClosedWingMetrics.monoText(text, 9)
        case .bars: return ClosedWingMetrics.bars
        case .miniBars: return ClosedWingMetrics.miniBars
        case .batteryBadge(let showsIcon): return ClosedWingMetrics.batteryBadge(showsIcon: showsIcon)
        case .scriptMark: return ClosedWingMetrics.agentIcon
        case .scriptName(let name): return min(ClosedWingLayout.labelCap, ClosedWingMetrics.text(name, 10, .medium))
        case .scriptCount(let count): return ClosedWingMetrics.text("\(count)", 8, .semibold) + 8
        case .scriptTime: return ClosedWingMetrics.elapsed
        }
    }
}

struct ClosedWingLayout {
    /// The id names the arrangement and the role, never the content: a tool name or count in it
    /// would recreate the label's wipe and the elapsed timer on every change.
    struct Item: Identifiable, Equatable {
        let id: String
        let part: ClosedWingPart
        /// Measured once: the sums are read several times a pass.
        let width: CGFloat

        init(id: String, part: ClosedWingPart) {
            self.id = id
            self.part = part
            width = part.width
        }
    }

    enum Takeover: Equatable {
        case airPods, media, battery, tether
    }

    /// Both wings take the wider one's width, so a long name counts twice.
    static let labelCap: CGFloat = 96
    static let geminiMarkSize: CGFloat = 10
    static let artworkSize: CGFloat = 20
    static let leftSpacing: CGFloat = 6
    static let edgeSpacing: CGFloat = 6
    static let edgePadding: CGFloat = 2

    private(set) var left: [Item] = []
    private(set) var right: [Item] = []
    private(set) var rightGroup = ""
    private(set) var rightSpacing: CGFloat = 4
    private(set) var edge: [Item] = []
    private(set) var takeover: Takeover?
    private(set) var isPairedWings = false
    private(set) var showsMediaMini = false
    private(set) var sourceLabel = "Thinking"

    private static func width(_ items: [Item], spacing: CGFloat) -> CGFloat {
        items.reduce(0) { $0 + $1.width } + spacing * CGFloat(max(items.count - 1, 0))
    }

    // MARK: Widths

    var hasLeftWing: Bool { !left.isEmpty }
    var leftWidth: CGFloat { Self.width(left, spacing: Self.leftSpacing) }
    var rightWidth: CGFloat { Self.width(right, spacing: rightSpacing) }
    var rightWingWidth: CGFloat {
        let pieces = (rightWidth > 0 ? [rightWidth] : []) + edge.map(\.width)
        return pieces.reduce(0, +) + Self.edgeSpacing * CGFloat(max(pieces.count - 1, 0))
    }
    /// Music alone sits as far from the surface's sides as from its top and bottom.
    var leftEdgePadding: CGFloat { takeover == .media ? -2 : Self.edgePadding }
    var rightEdgePadding: CGFloat { takeover == .media && edge.count == 1 ? -1 : Self.edgePadding }
    /// Both wings claim the same width, or the centred row slides and the shorter side ends up
    /// under the physical notch.
    var leftSlot: CGFloat { hasLeftWing ? leftWidth + leftEdgePadding : 0 }
    var rightSlot: CGFloat { rightWingWidth > 0 ? rightWingWidth + rightEdgePadding : 0 }
    var wingWidth: CGFloat { max(leftSlot, rightSlot) }
    var hasAnyContent: Bool { hasLeftWing || rightWingWidth > 0 }

    var rightTrailingPadding: CGFloat { edge.isEmpty ? rightEdgePadding : Self.edgeSpacing }
    func trailingPadding(afterEdge index: Int) -> CGFloat {
        index == edge.count - 1 ? rightEdgePadding : Self.edgeSpacing
    }

    // MARK: Content

    init(_ input: ClosedWingInput) {
        let claude = input.claude, codex = input.codex, gemini = input.gemini
        let claudePresent = claude.isWorking || claude.isQuestionWaiting
        let codexPresent = codex.isWorking || codex.isQuestionWaiting
        let geminiPresent = gemini.isWorking || gemini.isQuestionWaiting
        // An agent in its grace (active, no session at work) takes a wing only while no other agent
        // works.
        let claudeShown = claude.isActive && (claudePresent || !(codexPresent || geminiPresent))
        let codexShown = codex.isActive && (codexPresent || !(claudePresent || geminiPresent))
            || codex.activeTool != nil
        let geminiOnLeft = geminiPresent && claudePresent && !codexPresent
        let geminiOnRight = geminiPresent && codexPresent && !claudePresent
        let geminiAlone = (gemini.isActive || gemini.isQuestionWaiting) && !claudeShown && !codexShown && !claudePresent && !codexPresent
        let isPaired = (claudePresent && codexPresent) || geminiOnLeft || geminiOnRight
        isPairedWings = isPaired

        let needsPermission = input.needsPermission
        let isLocked = input.isKeyboardLocked

        let claudeTool = claude.activeTool ?? claude.recentTool
        let codexTool = codex.activeTool ?? codex.recentTool
        let geminiTool = gemini.activeTool
        let shownCodexTool = codexShown ? codexTool : nil
        let isThinking = (claudeShown && claudeTool == nil) || (codexShown && codexTool == nil)
            || (geminiAlone && geminiTool == nil)
        let toolName = geminiAlone ? geminiTool?.name : shownCodexTool?.name ?? claudeTool?.name
        // Gemini beside a question from an idle Claude (one asked in chat) works on its own.
        let works = toolName != nil || isThinking || geminiOnLeft
        let geminiLabel = geminiTool?.name ?? "Thinking"

        let isQuestionWait = claude.isQuestionWaiting || codex.isQuestionWaiting || gemini.isQuestionWaiting
        let codexQuestionOnLeft = codex.isQuestionWaiting && isPaired
        let geminiQuestionOnLeft = gemini.isQuestionWaiting && geminiOnLeft
        let claudeQuestionOnRight = claude.isQuestionWaiting && isPaired
        let geminiQuestionOnRight = gemini.isQuestionWaiting && geminiOnRight
        let questionOnRight = claudeQuestionOnRight || geminiQuestionOnRight || (isQuestionWait && !isPaired)
        // While another session works, the left wing keeps showing that work and the question takes
        // only the right wing.
        let worksBesideQuestion = claude.worksBesideQuestion || codex.worksBesideQuestion || gemini.worksBesideQuestion
        let questionWaitOnLeft = isQuestionWait && !isPaired && !worksBesideQuestion

        // Done and the AirPods wings never cover something that waits on the user.
        let done = isLocked || isQuestionWait || needsPermission ? nil : input.done
        let airPods = isLocked || isQuestionWait || needsPermission ? nil : input.airPods

        sourceLabel = isPaired ? (geminiOnLeft ? geminiLabel : codexTool?.name ?? "Thinking")
            : (toolName ?? "Thinking")
        let shownLabel = input.shownLabel.isEmpty ? sourceLabel : input.shownLabel

        let claudeIcon = works && claudeShown && !codexShown && !geminiOnLeft && !geminiAlone
        let codexIcon = works && codexShown && !geminiOnLeft && !geminiAlone
        let geminiIcon = works && !codexIcon && (geminiAlone || geminiOnLeft)
        let noShells = done != nil || isLocked
        let geminiShells = noShells ? 0 : gemini.shells
        let codexShells = noShells || !codexIcon ? 0 : codex.shells

        // MARK: The agents' left wing

        var agentLeft: [Item] = []
        if codexQuestionOnLeft {
            agentLeft = [Item(id: "codexAnswer.mark", part: .mark(.codex, done: false)),
                         Item(id: "codexAnswer", part: .answer(.codex))]
        } else if geminiQuestionOnLeft {
            agentLeft = [Item(id: "geminiAnswer.mark", part: .mark(.gemini, done: false)),
                         Item(id: "geminiAnswer", part: .answer(.gemini))]
        } else if questionWaitOnLeft {
            let agent: ClosedWingAgent = codex.isQuestionWaiting ? .codex : claude.isQuestionWaiting ? .claude : .gemini
            agentLeft = [Item(id: "wait.\(agent)", part: .mark(agent, done: false))]
        } else if let done {
            agentLeft = [Item(id: "done.\(done)", part: .mark(done, done: true)),
                         Item(id: "done.text", part: .doneText)]
        } else if works {
            let tone: ClosedWingAgent = codexIcon ? .codex : geminiIcon ? .gemini : .claude
            if claudeIcon {
                agentLeft.append(Item(id: "work.claude", part: .icons(.claude, count: claude.iconCount, leading: true)))
            } else if codexIcon {
                agentLeft.append(Item(id: "work.codex", part: .icons(.codex, count: codex.iconCount, leading: true)))
            } else if geminiIcon {
                agentLeft.append(Item(id: "work.gemini", part: .icons(.gemini, count: gemini.iconCount, leading: true)))
            } else {
                agentLeft.append(Item(id: "work.dot", part: .dot(active: codex.isActive || claude.isActive || gemini.isActive)))
            }
            let namesTool = isPaired ? (geminiOnLeft ? geminiTool != nil : codexTool != nil)
                : toolName != nil || (geminiIcon && geminiTool != nil)
            agentLeft.append(Item(id: "work.label", part: .label(shownLabel, strong: namesTool, tone: tone, paused: false)))
            if geminiShells > 0, geminiIcon, geminiOnLeft {
                agentLeft.append(Item(id: "work.geminiShells", part: .shells(geminiShells, .afterLabel, .gemini)))
            }
            if codexShells > 0, isPaired {
                agentLeft.append(Item(id: "work.codexShells", part: .shells(codexShells, .afterLabel, .codex)))
            }
        }

        // MARK: The agents' right wing

        let claudeLabel = claudeTool?.name ?? "Thinking"
        let claudeWing = isPaired && !geminiOnRight && !claude.isQuestionWaiting
            && (codex.isQuestionWaiting || !needsPermission) && done == nil
        let geminiWing = geminiOnRight && !gemini.isQuestionWaiting && (codex.isQuestionWaiting || !needsPermission) && done == nil
        let geminiBesideClaude = claudeWing && gemini.isWorking && !geminiOnLeft
        let claudeShells = !noShells && (claudeWing || claudeIcon && !isPaired) ? claude.shells : 0
        let timeShells = claudeShells > 0 ? claudeShells : geminiShells > 0 && geminiAlone ? geminiShells
            : isPaired ? 0 : codexShells
        let timeShellsAgent: ClosedWingAgent = claudeShells > 0 ? .claude : geminiShells > 0 && geminiAlone ? .gemini : .codex
        let thinkingStart = codexShown ? codex.turnStart : geminiAlone ? gemini.turnStart : claude.turnStart

        var agentRight: [Item] = []
        var group = ""
        var spacing: CGFloat = 4
        func running(_ prefix: String, start: Date?, shells: Int, of agent: ClosedWingAgent) -> [Item] {
            (start != nil || shells > 0 ? [Item(id: prefix + "time", part: .time(start: start, shells: shells, of: agent))] : [])
                + [Item(id: prefix + "spinner", part: .spinner)]
        }
        func finished(_ tool: ClosedWingInput.Tool, shells: Int, of agent: ClosedWingAgent) -> [Item] {
            (shells > 0 ? [Item(id: "finished.shells", part: .shells(shells, .beforeDuration, agent))] : [])
                + [Item(id: "finished.duration", part: .duration(tool.duration))]
        }
        if isLocked {
            group = "locked"
            agentRight = [Item(id: "locked", part: .locked)]
        } else if done != nil {
            group = "done"
            agentRight = [Item(id: "check", part: .check)]
        } else if questionOnRight {
            group = "answer"
            let agent: ClosedWingAgent = claudeQuestionOnRight ? .claude
                : geminiQuestionOnRight ? .gemini
                : claude.isQuestionWaiting ? .claude
                : codex.isQuestionWaiting ? .codex : .gemini
            // The left wing already shows a lone question's logo.
            agentRight = [Item(id: "answer", part: .answer(agent))]
                + (questionWaitOnLeft ? [] : [Item(id: "answer.mark", part: .mark(agent, done: false))])
            spacing = 6
        } else if claudeWing {
            group = "claudeWing"
            spacing = 6
            if claudeShells > 0 { agentRight.append(Item(id: "shells", part: .shells(claudeShells, .beforeLabel, .claude))) }
            agentRight.append(Item(id: "label", part: .label(claudeLabel, strong: claudeTool != nil, tone: .claude, paused: false)))
            agentRight.append(Item(id: "icons", part: .icons(.claude, count: claude.iconCount, leading: false)))
            if geminiBesideClaude {
                agentRight.append(Item(id: "geminiMark", part: .geminiMark))
                if geminiShells > 0 { agentRight.append(Item(id: "geminiShells", part: .shells(geminiShells, .small, .gemini))) }
            }
        } else if geminiWing {
            group = "geminiWing"
            spacing = 6
            if geminiShells > 0 { agentRight.append(Item(id: "shells", part: .shells(geminiShells, .beforeLabel, .gemini))) }
            agentRight.append(Item(id: "label", part: .label(geminiLabel, strong: geminiTool != nil, tone: .gemini, paused: false)))
            agentRight.append(Item(id: "icons", part: .icons(.gemini, count: gemini.iconCount, leading: false)))
        } else if needsPermission {
            group = "needsOK"
            agentRight = [Item(id: "needsOK", part: .needsOK),
                          Item(id: "needsOK.mark", part: .mark(input.permissionAgent, done: false))]
            spacing = 6
        } else if geminiAlone, geminiTool != nil {
            group = "geminiTool"
            agentRight = running("", start: gemini.turnStart, shells: geminiShells, of: .gemini)
        } else if let tool = shownCodexTool {
            group = "codexTool"
            let shells = isPaired ? 0 : codexShells
            agentRight = tool.isRunning ? running("running.", start: codex.turnStart, shells: shells, of: .codex)
                : finished(tool, shells: shells, of: .codex)
        } else if let tool = claudeTool {
            group = "claudeTool"
            agentRight = tool.isRunning ? running("running.", start: claude.turnStart, shells: claudeShells, of: .claude)
                : finished(tool, shells: claudeShells, of: .claude)
        } else if isThinking {
            group = "thinking"
            agentRight = running("", start: thinkingStart, shells: timeShells, of: timeShellsAgent)
        }

        // A script fills the wings the agents leave empty, after anything that waits on the user.
        if let script = input.script, agentLeft.isEmpty, done == nil, !isQuestionWait, !needsPermission {
            agentLeft = [Item(id: "script.mark", part: .scriptMark), Item(id: "script.name", part: .scriptName(script.name))]
                + (script.count > 1 ? [Item(id: "script.count", part: .scriptCount(script.count))] : [])
            if agentRight.isEmpty {
                group = "script"
                agentRight = [Item(id: "script.time", part: .scriptTime(script.start))]
            }
        }

        // MARK: The wings with the agents quiet, and what rides the edge

        let quiet = agentLeft.isEmpty && Self.width(agentRight, spacing: spacing) == 0
        if let airPods {
            takeover = .airPods
            left = [Item(id: "airPods", part: .airPods(width: airPods.left))]
            if airPods.right > 0 {
                right = [Item(id: "airPods", part: .airPods(width: airPods.right))]
                rightGroup = "airPods"
            }
            showsMediaMini = input.isNowPlaying && input.nowPlayingMini
            return
        }
        if quiet, input.tether != nil {
            takeover = .tether
        } else if quiet, input.tether == nil, input.isNowPlaying {
            takeover = .media
        } else if quiet, input.tether == nil, input.hasLowBattery {
            takeover = .battery
        }
        switch takeover {
        case .tether:
            left = [Item(id: "tether.icon", part: .hotspot), Item(id: "tether.title", part: .tetherTitle(input.tetherTitle))]
            if let tether = input.tether {
                right = [Item(id: "status", part: .tetherStatus("\(tether.place) \(tether.connected)"))]
                rightGroup = "tether"
            }
        case .media:
            left = [Item(id: "art", part: .artwork)]
        case .battery:
            left = [Item(id: "batteryIcon", part: .batteryIcon)]
        case .airPods, nil:
            left = agentLeft
            right = agentRight
            rightGroup = group
            rightSpacing = spacing
        }
        showsMediaMini = input.isNowPlaying && takeover != .media && input.nowPlayingMini
        if takeover == .media { edge.append(Item(id: "bars", part: .bars)) }
        if input.tether != nil, takeover != .tether { edge.append(Item(id: "hotspot", part: .hotspot)) }
        if showsMediaMini { edge.append(Item(id: "miniBars", part: .miniBars)) }
        if input.hasLowBattery { edge.append(Item(id: "battery", part: .batteryBadge(showsIcon: takeover != .battery))) }
    }
}
