import SwiftUI
import AppKit

/// The header's left side (2026-12-06, draft C, like the dock's picked tab): at rest an
/// outlined capsule with a grey dot and 대기 중; at work a capsule filled with the ink, the
/// working agents' icons and 작업 중 N; then each agent's icon and session count, bare; answers
/// and approvals waiting, an amber capsule.
struct AgentOverview: View {
    let compact: Bool
    /// In the wings' order.
    let workingAgents: [MobileAgent]
    let statusText: String
    let sessionCounts: [(agent: MobileAgent, count: Int)]
    /// Answers and approvals waiting.
    let attentionCount: Int
    let showAsking: () -> Void

    /// Laid out by hand: the header picks its place before it is drawn.
    var width: CGFloat {
        func text(_ string: String) -> CGFloat {
            ceil((string as NSString).size(withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold)]).width)
        }
        // The dot at rest; at work the working agents' icons, 12 pt with 2 between.
        let working = workingAgents.count
        let lead = working == 0 ? StatusDot.side : CGFloat(working) * 12 + CGFloat(working - 1) * 2
        var parts: [CGFloat] = [compact ? 6 + lead + 6 : 10 + lead + 6 + text(statusText) + 10]
        for (_, count) in sessionCounts { parts.append(12 + 4 + text("\(count)")) }
        // The bubble's symbol is about 15 pt wide at this size.
        if attentionCount > 0 { parts.append(10 + 15 + 6 + text(compact ? "\(attentionCount)" : askingText) + 10) }
        return parts.reduce(0, +) + CGFloat(parts.count - 1) * 8
    }

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                if workingAgents.isEmpty {
                    StatusDot()
                } else {
                    HStack(spacing: 2) {
                        ForEach(workingAgents, id: \.self) { agent in
                            agentIcon(agent, onFill: true).frame(width: 12, height: 12)
                        }
                    }
                }
                if !compact {
                    Text(statusText)
                        .foregroundStyle(workingAgents.isEmpty ? NotchPalette.ink.opacity(0.6) : NotchPalette.inkInverse)
                }
            }
            .padding(.horizontal, compact ? 6 : 10)
            .frame(height: HeaderChipMetrics.height)
            .background { if !workingAgents.isEmpty { Capsule().fill(NotchPalette.ink.opacity(0.92)) } }
            .overlay { if workingAgents.isEmpty { Capsule().strokeBorder(NotchPalette.ink.opacity(0.18), lineWidth: 1) } }
            // Compact, the words are only here.
            .help(statusText)
            ForEach(sessionCounts, id: \.agent) { agent, count in
                HStack(spacing: 4) {
                    agentIcon(agent, onFill: false).frame(width: 12, height: 12)
                    Text("\(count)")
                }
                .help(L("\(agent.rawValue.capitalized) 세션 \(count)", "\(agent.rawValue.capitalized) sessions: \(count)"))
            }
            if attentionCount > 0 {
                Button { showAsking() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "bubble.left.fill")
                            .font(.system(size: 11, weight: .semibold))
                        Text(compact ? "\(attentionCount)" : askingText)
                    }
                    .foregroundStyle(.black)
                    .padding(.horizontal, 10)
                    .frame(height: HeaderChipMetrics.height)
                    .background(Capsule().fill(NotchPalette.waiting.opacity(0.85)))
                    .contentShape(Capsule())
                }
                .buttonStyle(NotchPressButtonStyle())
                .modifier(Breathing(active: true))
                .help(L("응답 대기", "Waiting for your response"))
            }
        }
        .font(.system(size: 12, weight: .semibold))
        .monospacedDigit()
        .lineLimit(1)
        .fixedSize()
        .accessibilityElement(children: attentionCount > 0 ? .contain : .combine)
    }

    private var askingText: String { L("응답 대기 \(attentionCount)", "\(attentionCount) waiting") }

    /// `onFill`: on the ink-filled capsule, where Codex's template icon takes the inverse ink.
    @ViewBuilder
    private func agentIcon(_ agent: MobileAgent, onFill: Bool) -> some View {
        switch agent {
        case .claude: Image("ClaudeIcon").resizable()
        case .codex: Image("ChatGPTIcon").resizable().foregroundColor(onFill ? NotchPalette.inkInverse : NotchPalette.ink)
        case .gemini: Image("GeminiIcon").resizable()
        }
    }
}
