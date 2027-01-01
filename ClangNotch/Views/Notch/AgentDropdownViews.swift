import AppKit
import SwiftUI

private struct AgentIcon: View {
    let agent: PermissionRequestItem.Agent

    var body: some View {
        Group {
            if agent == .claude {
                Image("ClaudeIcon").resizable()
            } else if agent == .gemini {
                Image("GeminiIcon").resizable()
            } else {
                Image("ChatGPTIcon").resizable().foregroundColor(NotchPalette.ink)
            }
        }
        .frame(width: 13, height: 13)
    }
}

/// 닫기 알약: a dropdown's X. The first click opens it into a capsule with two choices;
/// 창만 닫기 lands where the X was, so clicking twice in place just folds the dropdown.
struct DismissPill: View {
    @Binding var expanded: Bool
    var scale: CGFloat = 1
    /// 창만 닫기: folds the dropdown, the notice stays.
    let onCollapse: () -> Void
    /// 알림도 지우기: drops the notice as well.
    let onClear: () -> Void
    /// In the wing header the capsule can't open leftward (the camera is there): it hangs under the X.
    var dropsDown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if dropsDown { droppingDown } else { openingLeft }
    }

    private var xButton: some View {
        Button {
            withAnimation(reduceMotion ? .easeOut(duration: 0.12) : notchOpenSpring) { expanded.toggle() }
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 10 * scale, weight: .semibold))
                .frame(width: 22, height: 22)
                .notchPiece(Circle(), fill: NotchPalette.ink.opacity(expanded ? 0.14 : 0.08))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(L("닫기", "Dismiss"))
    }

    private var droppingDown: some View {
        xButton
            .overlay(alignment: .topTrailing) {
                if expanded {
                    HStack(spacing: 0) {
                        DismissPillOption(title: L("알림도 지우기", "Clear notice too"), scale: scale, action: onClear)
                        Rectangle()
                            .fill(NotchPalette.ink.opacity(0.14))
                            .frame(width: 1, height: 12 * scale)
                        DismissPillOption(title: L("창만 닫기", "Close only"), scale: scale, action: onCollapse)
                    }
                    .fixedSize()
                    // Opaque over the body text under it.
                    .background(Capsule().fill(NotchPalette.ink.opacity(0.09)).background(Capsule().fill(NotchPalette.inkInverse)))
                    .overlay(Capsule().stroke(NotchPalette.ink.opacity(0.14)))
                    .clipShape(Capsule())
                    // Laid out under the X, not offset there: an offset leaves its hover area over
                    // the X, so moving off the X toward it folds it.
                    .alignmentGuide(.top) { $0[.top] - 26 }
                    .onHover { inside in
                        guard !inside else { return }
                        withAnimation(reduceMotion ? .easeOut(duration: 0.12) : notchCloseAnimation) { expanded = false }
                    }
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.4, anchor: .topTrailing).combined(with: .opacity))
                }
            }
    }

    private var openingLeft: some View {
        ZStack(alignment: .trailing) {
            if expanded {
                HStack(spacing: 0) {
                    DismissPillOption(title: L("알림도 지우기", "Clear notice too"), scale: scale, action: onClear)
                    Rectangle()
                        .fill(NotchPalette.ink.opacity(0.14))
                        .frame(width: 1, height: 12 * scale)
                    DismissPillOption(title: L("창만 닫기", "Close only"), scale: scale, action: onCollapse)
                }
                .notchPiece(Capsule(), fill: NotchPalette.ink.opacity(0.09))
                .clipShape(Capsule())
                .onHover { inside in
                    guard !inside else { return }
                    withAnimation(reduceMotion ? .easeOut(duration: 0.12) : notchCloseAnimation) { expanded = false }
                }
                .transition(reduceMotion ? .opacity : .scale(scale: 0.4, anchor: .trailing).combined(with: .opacity))
            } else {
                Button {
                    withAnimation(reduceMotion ? .easeOut(duration: 0.12) : notchOpenSpring) { expanded = true }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10 * scale))
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(L("닫기", "Dismiss"))
                .transition(.opacity)
            }
        }
    }
}

/// As tall as the X's frame at the usual size, so the header keeps its height.
private struct DismissPillOption: View {
    let title: String
    let scale: CGFloat
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10 * scale, weight: .medium))
                .foregroundColor(NotchPalette.ink.opacity(0.85))
                .fixedSize()
                .padding(.horizontal, 9 * scale)
                .frame(height: 22 * scale)
                .background(NotchPalette.ink.opacity(hovering ? 0.08 : 0))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// Where the bottom of the 권한 드롭다운's opened text sits in its scroll box.
private struct PermissionEndKey: PreferenceKey {
    static let space = "permissionText"
    static let defaultValue: CGFloat = .infinity
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = min(value, nextValue()) }
}

/// 권한 드롭다운: one tool approval at a time, oldest first.
struct PermissionDropdownView: View {
    let item: PermissionRequestItem
    /// Where the agent's own prompt shows: its terminal, or a GUI app.
    var inTerminal = true
    /// 전체 보기 was pressed: 허용 works once the whole text is read to the end.
    var expanded = false
    var onExpand: () -> Void = {}
    let onDecide: (PermissionRequestCenter.Decision, Bool) -> Void
    @State private var timeLeft: CGFloat = 1
    @State private var seenEnd = false
    /// A click meant for the request before this one can land on 허용 right after it is replaced.
    @State private var shownAt = Date()
    static let clickGuard: TimeInterval = 0.5
    @ObservedObject private var settings = AppSettings.shared

    /// Shorter under the risk banner, so the dropdown stays under `maximumPeekHeight`.
    private var expandedHeight: CGFloat { item.hasRisks ? 90 : 150 }
    private var text: PermissionText { item.text }
    private var hasReadToEnd: Bool { expanded && seenEnd }
    private var allowDecision: NotchAllowPolicy.Decision {
        NotchAllowPolicy.evaluate(
            hasRisk: item.hasRisks,
            text: text,
            hasReadToEnd: hasReadToEnd,
            canHandOff: true,
            allowFlagged: settings.permissionAllowFlagged,
            allowUnread: settings.permissionAllowUnread
        )
    }
    private var canAllow: Bool { allowDecision.isAllowed }
    static let warning = NotchPalette.danger

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(item.toolName)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(NotchPalette.ink)
                Text(item.projectName)
                    .font(.system(size: 11))
                    .foregroundColor(NotchPalette.ink.opacity(0.5))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .popIn()

            if item.hasRisks { riskBanner }

            if !text.full.isEmpty {
                VStack(alignment: .leading, spacing: 3) { detailText }
                    .padding(.vertical, 8)
                    .padding(.horizontal, 11)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .notchWell(cornerRadius: 10)
                    .popIn(delay: 0.035)
            }

            HStack(spacing: 6) {
                PeekBarButton(title: inTerminal ? L("터미널에서", "In terminal") : L("앱에서", "In app"),
                              icon: inTerminal ? "terminal" : "macwindow", style: .ghost) { onDecide(.terminal, false) }
                    .help(L("에이전트 승인 창으로 넘기기", "Leave this one to the agent's own approval prompt"))
                PeekBarButton(title: L("거부", "Deny")) { onDecide(.deny, false) }
                allowButton
                    .frame(minWidth: 160)
            }
            .popIn(delay: 0.07)
        }
        .padding(.top, 8)
    }

    private var allowButton: some View {
        Button { if canAllow, Date().timeIntervalSince(shownAt) >= Self.clickGuard { onDecide(.allow, hasReadToEnd) } } label: {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(NotchPalette.ink.opacity(canAllow ? 0.12 : 0.07))
                if canAllow {
                    GeometryReader { geometry in
                        Rectangle().fill(NotchPalette.ink.opacity(0.26)).frame(width: geometry.size.width * timeLeft)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                HStack(spacing: 5) {
                    if !canAllow { Image(systemName: "lock.fill").font(.system(size: 10, weight: .semibold)) }
                    if canAllow {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            let left = Int(max(0, PermissionRequestCenter.waitLimit - context.date.timeIntervalSince(item.receivedAt)).rounded(.up))
                            Text(L("허용 (\(left)초)", "Allow (\(left)s)")).monospacedDigit()
                        }
                    } else if let reason = allowDecision.lockedReason {
                        Text(reason.label)
                    }
                }
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(NotchPalette.ink.opacity(canAllow ? 1 : 0.4))
                .frame(maxWidth: .infinity)
            }
            .frame(height: 32)
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!canAllow)
        .help(allowDecision.lockedReason?.helpText ?? "")
        .onAppear {
            let remaining = max(0, PermissionRequestCenter.waitLimit - Date().timeIntervalSince(item.receivedAt))
            timeLeft = remaining / PermissionRequestCenter.waitLimit
            withAnimation(.linear(duration: remaining)) { timeLeft = 0 }
        }
    }

    private var riskBanner: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(item.riskReasons, id: \.self) { reason in
                Label(reason, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Self.warning)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Self.warning.opacity(0.16), in: Capsule())
            }
        }
        .popIn(delay: 0.02)
    }

    @ViewBuilder
    private var detailText: some View {
        let font = Font.system(size: 11.5, design: .monospaced)
        let ink = NotchPalette.ink.opacity(0.9)
        if text.isWhole {
            // No line limit: nothing of the command may be hidden. Blank runs are folded, so they can't push its end out.
            Text(text.lines.joined(separator: "\n"))
                .font(font)
                .foregroundColor(ink)
                .fixedSize(horizontal: false, vertical: true)
        } else if expanded && !text.isTooLong {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(Array(text.lines.enumerated()), id: \.offset) { number, line in
                        HStack(alignment: .top, spacing: 6) {
                            Text("\(number + 1)")
                                .foregroundColor(NotchPalette.ink.opacity(0.35))
                                .frame(width: 24, alignment: .trailing)
                            Text(line.isEmpty ? " " : line)
                                .foregroundColor(ink)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .font(font)
                    }
                    // Its bottom inside the box means the last line has been seen.
                    Color.clear.frame(height: 1)
                        .background(GeometryReader { proxy in
                            Color.clear.preference(key: PermissionEndKey.self,
                                                   value: proxy.frame(in: .named(PermissionEndKey.space)).maxY)
                        })
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.never)
            .coordinateSpace(name: PermissionEndKey.space)
            .frame(height: expandedHeight)
            .onPreferenceChange(PermissionEndKey.self) { bottom in
                if bottom <= expandedHeight + 1 { seenEnd = true }
            }
            // Kept in place once read, so the dropdown's measured height still fits.
            Text(L("↓ 끝까지 내리면 허용", "↓ Scroll to the end to allow"))
                .font(.system(size: 10.5, weight: .medium))
                .foregroundColor(NotchPalette.ink.opacity(0.5))
                .opacity(seenEnd || settings.permissionAllowUnread ? 0 : 1)
        } else {
            VStack(alignment: .leading, spacing: 1) {
                ForEach(Array(text.preview.enumerated()), id: \.offset) { _, line in
                    Text(line.isEmpty ? " " : line)
                        .font(font)
                        .foregroundColor(ink)
                        .lineLimit(1)
                }
                if text.isTooLong, settings.permissionAllowUnread {
                    EmptyView()
                } else if text.isTooLong {
                    Text(L("… 노치 허용 길이 초과, 터미널에서 확인", "… Too long to allow here (security), check in the terminal"))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(NotchPalette.ink.opacity(0.5))
                        .padding(.top, 2)
                } else {
                    Button(action: onExpand) {
                        Text(showAllTitle(lines: text.lines.count, characters: text.full.count))
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(NotchPalette.ink.opacity(0.7))
                            .padding(.top, 2)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

private func showAllTitle(lines: Int, characters: Int) -> String {
    let size = lines > 1 ? L("\(lines)줄", "\(lines) lines") : L("\(characters)자", "\(characters) chars")
    return L("… \(size) 전체 보기", "… Show all \(size)")
}

/// 다음 단계 드롭다운: the Claude desktop app's next-step box. Its buttons are labels
/// unless `onPick` is set.
struct WrapUpDropdownView: View {
    let request: ClaudeInputRequest
    let projectName: SessionLabel
    let accent: Color
    let openTitle: String
    let onOpen: () -> Void
    /// Set while the session's next-step hook waits on the notch: the pick goes to Claude.
    var onPick: ((AgentInputOption) -> Void)? = nil

    var body: some View {
        let question = request.questions.first
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 6) {
                if let recap = request.recap, !recap.isEmpty {
                    if !projectName.isEmpty { SessionLabelText(label: projectName, size: 11) }
                    Text(recap)
                        .font(.system(size: 11.5))
                        .foregroundColor(NotchPalette.ink.opacity(0.7))
                        .lineSpacing(2)
                        .lineLimit(3)
                }
                Text(question?.question ?? "")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(NotchPalette.ink)
                    .lineLimit(3)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .popIn(delay: 0.035)

            HStack(spacing: 6) {
                ForEach(Array((question?.options ?? []).enumerated()), id: \.offset) { _, option in
                    PeekBarButton(title: option.label, style: onPick == nil ? .locked : .tint(accent)) { onPick?(option) }
                        .disabled(onPick == nil)
                        .help(option.description)
                }
                PeekBarButton(title: openTitle, style: .ghost, action: onOpen)
                    .frame(maxWidth: 96)
            }
            .popIn(delay: 0.07)
        }
        .padding(.top, 8)
        .id(request.id)
    }
}

/// 확인 필요 드롭다운: shown when a turn ends with a question in plain chat without a formal hook.
struct ChatQuestionDropdownView: View {
    let item: ChatQuestionCenter.Item
    let replyKey: String
    let projectName: SessionLabel
    let accent: Color
    let openTitle: String
    let openIcon: String
    let onOpen: () -> Void
    /// 창만 닫기: folds the dropdown, the notice stays.
    let onCollapse: () -> Void
    /// 알림도 지우기: drops the notice as well.
    let onClear: () -> Void
    /// The question 닫기 was pressed for: the open button narrows and the two ways to close take
    /// its place. Another question can come in the same place.
    @State private var confirmingID: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    if !projectName.isEmpty {
                        SessionLabelText(label: projectName, size: 11)
                    }
                    Text(L("채팅으로 질문", "Asked in chat"))
                        .font(.system(size: 10.5))
                        .foregroundColor(NotchPalette.ink.opacity(0.5))
                        .fixedSize()
                }
                Text(item.question)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(NotchPalette.ink)
                    .lineSpacing(2)
                    .lineLimit(4)
                if !item.choices.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(item.choices.enumerated()), id: \.offset) { _, choice in
                            HStack(alignment: .firstTextBaseline, spacing: 5) {
                                Circle()
                                    .fill(NotchPalette.ink.opacity(0.5))
                                    .frame(width: 4, height: 4)
                                Text(choice)
                                    .font(.system(size: 11.5))
                                    .foregroundColor(NotchPalette.ink.opacity(0.8))
                                    .lineLimit(2)
                            }
                        }
                    }
                    .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .popIn()

            ReplyRow(key: replyKey, openTitle: openTitle, openIcon: openIcon, hidesReply: confirmingID == item.id,
                     onOpen: onOpen, onTyping: { _ in }, onSent: onClear) {
                if confirmingID == item.id {
                    HStack(spacing: 8) {
                        PeekBarButton(title: L("알림도 지우기", "Clear notice too"), style: .ghost, height: 34, action: onClear)
                        PeekBarButton(title: L("창만 닫기", "Close only"), style: .ghost, height: 34, action: onCollapse)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    // Folds back to 닫기 when the cursor leaves without a choice, as the 닫기 알약.
                    .onHover { inside in
                        guard !inside else { return }
                        withAnimation(reduceMotion ? .easeOut(duration: 0.12) : notchCloseAnimation) { confirmingID = nil }
                    }
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.6, anchor: .trailing).combined(with: .opacity))
                } else {
                    PeekBarButton(title: L("닫기", "Close"), style: .ghost, height: 34) {
                        withAnimation(reduceMotion ? .easeOut(duration: 0.12) : notchOpenSpring) { confirmingID = item.id }
                    }
                    .frame(minWidth: 96)
                    .fixedSize(horizontal: true, vertical: false)
                    .transition(.opacity)
                }
            }
            .popIn(delay: 0.07)
        }
        .padding(.top, 8)
        .id(item.id)
        .onChange(of: item.id) { confirmingID = nil }
    }
}

/// NEEDS YOU 카드 view for a chat-detected question in the expanded Agents tab.
struct ChatQuestionCardView: View {
    let item: ChatQuestionCenter.Item
    let projectName: SessionLabel
    let accent: Color
    let openTitle: String
    let openIcon: String
    let onOpen: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if !projectName.isEmpty {
                    SessionLabelText(label: projectName, size: 12, prominent: true)
                }
                Text(L("채팅으로 질문", "Asked in chat"))
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundColor(accent)
                    .padding(.horizontal, 6)
                    .frame(height: 16)
                    .background(accent.opacity(0.14), in: Capsule())
                    .fixedSize()
            }
            Text(item.question)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundColor(NotchPalette.ink.opacity(0.92))
                .lineLimit(3)
            if !item.choices.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(item.choices.prefix(3).enumerated()), id: \.offset) { _, choice in
                        Text(choice)
                            .font(.system(size: 11.5))
                            .foregroundColor(NotchPalette.ink.opacity(0.7))
                            .lineLimit(1)
                    }
                }
            }
            Button(action: onOpen) {
                Label(openTitle, systemImage: openIcon)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(accent)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
            }
            .buttonStyle(NotchHoverButtonStyle())
        }
    }
}

/// Crimson wing header for executed security & concealment alerts.
struct SecurityAlertPeekHeader: View {
    let alert: SecurityAuditCenter.Alert
    let position: Int
    let total: Int
    let accent: Color
    let side: CGFloat
    @Binding var dismissOpen: Bool
    let onDismiss: () -> Void
    let onClear: () -> Void

    var body: some View {
        WingHeader(side: side) {
            Image(systemName: "exclamationmark.shield.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(accent)
            AgentIcon(agent: alert.agent)
            Text(L("보안 경고", "Security alert"))
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(accent)
            if total > 1 {
                Text("\(position)/\(total)")
                    .font(.system(size: 11, weight: .medium))
                    .monospacedDigit()
                    .foregroundColor(NotchPalette.ink.opacity(0.5))
            }
        } right: {
            DismissPill(expanded: $dismissOpen, onCollapse: onDismiss, onClear: onClear, dropsDown: true)
                .foregroundColor(NotchPalette.ink.opacity(0.7))
        }
        .popIn()
    }
}

/// How far below its scroll box the end of expanded `SecurityEvidenceBox` text is.
private struct SecurityEndKey: PreferenceKey {
    static let space = "securityEvidenceText"
    static let defaultValue: CGFloat = .infinity
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = min(value, nextValue()) }
}

/// Shared expandable monospace evidence box for security alerts (dropdown + SECURITY ALERT card).
private struct SecurityEvidenceBox: View {
    let text: PermissionText
    let copyText: String
    let accent: Color
    let railWidth: CGFloat
    let fontSize: CGFloat
    let collapsedLines: Int
    let expandedMaxHeight: CGFloat
    let expanded: Bool
    var isTooLong: Bool = false
    var trackScrollEnd: Bool = false
    var showScrollHint: Bool = false
    var onReachEnd: (() -> Void)? = nil
    let onToggle: () -> Void
    @State private var copied = false

    private var lines: [String] { text.lines }
    private var canExpand: Bool { !isTooLong && !text.isWhole }

    var body: some View {
        HStack(spacing: 0) {
            Rectangle()
                .fill(accent)
                .frame(width: railWidth)

            VStack(alignment: .leading, spacing: 5) {
                if text.isWhole && !isTooLong {
                    // No line limit: nothing of the command may be hidden. Blank runs are folded, or
                    // they could push the rest past the dropdown's height limit.
                    Text(lines.joined(separator: "\n"))
                        .font(.system(size: fontSize, design: .monospaced))
                        .foregroundColor(NotchPalette.ink.opacity(0.88))
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else if expanded && !isTooLong {
                    ScrollView(.vertical) {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            if lines.count > 1 {
                                ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                                    HStack(alignment: .top, spacing: 6) {
                                        Text("\(index + 1)")
                                            .foregroundColor(NotchPalette.ink.opacity(0.35))
                                            .frame(width: 20, alignment: .trailing)
                                        Text(line.isEmpty ? " " : line)
                                            .foregroundColor(NotchPalette.ink.opacity(0.9))
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    .font(.system(size: fontSize, design: .monospaced))
                                }
                            } else {
                                Text(text.full)
                                    .font(.system(size: fontSize, design: .monospaced))
                                    .foregroundColor(NotchPalette.ink.opacity(0.9))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            if trackScrollEnd {
                                Color.clear.frame(height: 1)
                                    .background(GeometryReader { proxy in
                                        // The box as laid out: the dropdown's height limit can leave
                                        // it less than `expandedMaxHeight`.
                                        let box = proxy.bounds(of: .named(SecurityEndKey.space))
                                        Color.clear.preference(key: SecurityEndKey.self,
                                                               value: box.map { proxy.size.height - $0.maxY } ?? .infinity)
                                    })
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                    }
                    .scrollIndicators(.never)
                    .coordinateSpace(name: SecurityEndKey.space)
                    .frame(maxHeight: expandedMaxHeight)
                    .onPreferenceChange(SecurityEndKey.self) { below in
                        if trackScrollEnd, below <= 1 { onReachEnd?() }
                    }
                } else {
                    Text(lines.prefix(collapsedLines).joined(separator: "\n"))
                        .font(.system(size: fontSize, design: .monospaced))
                        .foregroundColor(NotchPalette.ink.opacity(0.88))
                        .lineLimit(collapsedLines)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if isTooLong {
                        Text(L("… 노치 허용 길이 초과", "… Too long to allow here (security)"))
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(NotchPalette.ink.opacity(0.5))
                    }
                }

                HStack(spacing: 10) {
                    if expanded && showScrollHint {
                        Text(L("↓ 끝까지 내리면 허용", "↓ Scroll to the end to allow"))
                            .font(.system(size: collapsedLines == 2 ? 10 : 10.5, weight: .medium))
                            .foregroundColor(NotchPalette.ink.opacity(collapsedLines == 2 ? 0.55 : 0.5))
                    } else if canExpand {
                        Button(action: onToggle) {
                            Text(expanded
                                 ? L("접기", "Collapse")
                                 : showAllTitle(lines: lines.count, characters: text.full.count))
                                .font(.system(size: collapsedLines == 2 ? 10 : 10.5, weight: .semibold))
                                .foregroundColor(collapsedLines == 2 ? accent : NotchPalette.ink.opacity(0.7))
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer(minLength: 0)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(copyText, forType: .string)
                        copied = true
                        Task {
                            try? await Task.sleep(for: .seconds(1.5))
                            await MainActor.run { copied = false }
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 9, weight: .semibold))
                            Text(copied ? L("복사됨", "Copied") : L("복사", "Copy"))
                                .font(.system(size: collapsedLines == 2 ? 10 : 10.5, weight: .medium))
                        }
                        .foregroundColor(copied && collapsedLines == 2 ? accent : NotchPalette.ink.opacity(collapsedLines == 2 ? 0.55 : 0.5))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, collapsedLines == 2 ? 8 : 10)
            .padding(.vertical, collapsedLines == 2 ? 6 : 8)
            .contentShape(Rectangle())
            .onTapGesture {
                if canExpand && !expanded { onToggle() }
            }
        }
        .background(collapsedLines == 2 ? NotchPalette.ink.opacity(0.05) : NotchPalette.inkInverse.opacity(0.35))
        .clipShape(RoundedRectangle(cornerRadius: collapsedLines == 2 ? 6 : 10, style: .continuous))
    }
}

/// 보안 경고 드롭다운: high-urgency crimson alert for risky, pre-execution blocked, or concealed executions.
struct SecurityAlertDropdownView: View {
    let alert: SecurityAuditCenter.Alert
    let projectName: SessionLabel
    let accent: Color
    let openTitle: String
    let openIcon: String
    var expanded = false
    var onToggleExpand: () -> Void = {}
    let onOpen: () -> Void
    let onClear: () -> Void
    var onInterrupt: (() -> Void)? = nil
    var onBlock: (() -> Void)? = nil
    var onAllowOnce: ((Bool) -> Void)? = nil
    var onHandOffToTerminal: (() -> Void)? = nil
    var onIgnoreForProject: ((Bool) -> Void)? = nil
    @ObservedObject private var settings = AppSettings.shared
    @State private var seenEnd = false
    /// A click meant for the alert before this one can land on this one's buttons.
    @State private var shownAt = Date()
    private var isPastClickGuard: Bool { Date().timeIntervalSince(shownAt) >= PermissionDropdownView.clickGuard }

    private var sortedSignals: [AuditSignal] {
        alert.signals.sorted { $0.severity > $1.severity }
    }

    private var evidenceText: PermissionText { PermissionText(alert.target) }
    private var isTargetTooLong: Bool {
        evidenceText.isTooLong || alert.signals.contains(.tooLongToCheck)
    }
    private var hasReadToEnd: Bool { expanded && seenEnd }
    private var allowDecision: NotchAllowPolicy.Decision {
        NotchAllowPolicy.evaluate(
            hasRisk: true,
            text: evidenceText,
            tooLong: alert.signals.contains(.tooLongToCheck),
            hasReadToEnd: hasReadToEnd,
            canHandOff: alert.canHandOffToTerminal,
            allowFlagged: settings.permissionAllowFlagged,
            allowUnread: settings.permissionAllowUnread
        )
    }
    private var canAllow: Bool { allowDecision.isAllowed }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if !projectName.isEmpty { SessionLabelText(label: projectName, size: 11) }
                    if alert.isSubagent { Text("Subagent") }
                    if alert.isPreExecution { Text(L("실행 전 확인", "Pre-run check")) }
                    if alert.ranWhileOff { Text(L("꺼진 사이 실행", "Ran while off")).foregroundColor(accent) }
                    Spacer(minLength: 4)
                    Text(alert.severity.rawValue.uppercased())
                        .fontWeight(.semibold)
                        .foregroundColor(alert.severity == .critical ? accent : NotchPalette.ink.opacity(0.5))
                    Text(alert.toolName).font(.system(size: 10.5, design: .monospaced))
                }
                .font(.system(size: 10.5))
                .foregroundColor(NotchPalette.ink.opacity(0.5))
                .lineLimit(1)
                Text(alert.primarySignal.summary)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(NotchPalette.ink)
                    .lineLimit(2)

                HStack(spacing: 5) {
                    ForEach(Array(sortedSignals.prefix(3)), id: \.rawValue) { signal in
                        HStack(spacing: 4) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 10, weight: .semibold))
                            Text(signal.badge)
                                .font(.system(size: 11, weight: .semibold))
                                .lineLimit(1)
                        }
                        .foregroundColor(accent)
                        .padding(.horizontal, 8)
                        .frame(height: 20)
                        .background(accent.opacity(0.16), in: Capsule())
                        .fixedSize()
                    }
                    Spacer(minLength: 0)
                    if let onIgnoreForProject {
                        let ignoreLocked = alert.isPreExecution && !canAllow
                        Button { if isPastClickGuard { onIgnoreForProject(hasReadToEnd) } } label: {
                            Text(L("이 프로젝트에서 무시", "Ignore in project"))
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundColor(NotchPalette.ink.opacity(ignoreLocked ? 0.25 : 0.5))
                        }
                        .buttonStyle(.plain)
                        .disabled(ignoreLocked)
                        .help(ignoreLocked ? (allowDecision.lockedReason?.helpText ?? "") : "")
                    }
                }


                SecurityEvidenceBox(
                    text: evidenceText,
                    copyText: alert.target,
                    accent: accent,
                    railWidth: 3,
                    fontSize: 11.5,
                    collapsedLines: 3,
                    expandedMaxHeight: 130,
                    expanded: expanded,
                    isTooLong: isTargetTooLong,
                    trackScrollEnd: alert.isPreExecution,
                    showScrollHint: alert.isPreExecution && allowDecision == .locked(.unread),
                    onReachEnd: { seenEnd = true },
                    onToggle: onToggleExpand
                )

                if let excerpt = alert.matchedExcerpt {
                    Text(L("끝부분 탐지: ", "Tail match: ") + excerpt)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundColor(accent.opacity(0.9))
                        .lineLimit(2)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(accent.opacity(0.1), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
            }
            .padding(11)
            .background(NotchPalette.ink.opacity(0.05), in: shape)
            .popIn()

            HStack(spacing: 6) {
                if alert.isPreExecution, let onBlock, let onAllowOnce {
                    PeekBarButton(title: L("차단", "Block"), icon: "xmark.shield.fill",
                                  style: .tint(accent), glass: true, action: onBlock)
                        .newHighlight(delay: 0.25)
                    if canAllow {
                        PeekBarButton(title: L("이번만 허용", "Allow once"), style: .ghost) {
                            if isPastClickGuard { onAllowOnce(hasReadToEnd) }
                        }
                        .fixedSize(horizontal: true, vertical: false)
                    } else if let reason = allowDecision.lockedReason {
                        Button {} label: {
                            HStack(spacing: 5) {
                                Image(systemName: "lock.fill")
                                    .font(.system(size: 10, weight: .semibold))
                                Text(reason.label)
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .lineLimit(1)
                            }
                            .foregroundColor(NotchPalette.ink.opacity(0.4))
                            .padding(.horizontal, 10)
                            .frame(height: 32)
                            .background(NotchPalette.ink.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(true)
                        .help(reason.helpText)
                        .fixedSize(horizontal: true, vertical: false)
                    }
                    if alert.canHandOffToTerminal, let onHandOffToTerminal {
                        PeekBarButton(title: L("터미널에서", "In terminal"), icon: "terminal",
                                      style: .ghost, action: onHandOffToTerminal)
                            .help(L("에이전트 승인 창으로 넘기기", "Leave this one to the agent's own approval prompt"))
                    } else {
                        PeekBarButton(title: openTitle, icon: openIcon, style: .ghost, action: onOpen)
                    }
                } else if let onInterrupt {
                    PeekBarButton(title: L("세션 중단", "Stop session"), icon: "stop.circle.fill",
                                  style: .tint(accent), glass: true, action: onInterrupt)
                        .newHighlight(delay: 0.25)
                    PeekBarButton(title: openTitle, icon: openIcon, style: .ghost, action: onOpen)
                    PeekBarButton(title: L("확인함", "Ack"), style: .ghost, action: onClear)
                        .fixedSize(horizontal: true, vertical: false)
                } else {
                    PeekBarButton(title: openTitle, icon: openIcon, style: .tint(accent), glass: true, action: onOpen)
                        .newHighlight(delay: 0.25)
                    PeekBarButton(title: L("확인함", "Acknowledge"), style: .ghost, action: onClear)
                        .frame(minWidth: 96)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .popIn(delay: 0.07)
        }
        .padding(.top, 8)
    }
}

/// SECURITY ALERT card view in the expanded Agents tab.
struct SecurityAlertCardView: View {
    let alert: SecurityAuditCenter.Alert
    let projectName: SessionLabel
    let accent: Color
    let openTitle: String
    let openIcon: String
    let onOpen: () -> Void
    var onInterrupt: (() -> Void)? = nil
    var onBlock: (() -> Void)? = nil
    var onAllowOnce: ((Bool) -> Void)? = nil
    var onHandOffToTerminal: (() -> Void)? = nil
    var onIgnoreForProject: ((Bool) -> Void)? = nil
    @ObservedObject private var settings = AppSettings.shared
    @State private var expanded = false
    @State private var seenEnd = false
    /// A click meant for the alert before this one can land on this one's buttons.
    @State private var shownAt = Date()
    private var isPastClickGuard: Bool { Date().timeIntervalSince(shownAt) >= PermissionDropdownView.clickGuard }

    private var sortedSignals: [AuditSignal] {
        alert.signals.sorted { $0.severity > $1.severity }
    }

    private var evidenceText: PermissionText { PermissionText(alert.target) }
    private var isTargetTooLong: Bool {
        evidenceText.isTooLong || alert.signals.contains(.tooLongToCheck)
    }
    private var hasReadToEnd: Bool { expanded && seenEnd }
    private var allowDecision: NotchAllowPolicy.Decision {
        NotchAllowPolicy.evaluate(
            hasRisk: true,
            text: evidenceText,
            tooLong: alert.signals.contains(.tooLongToCheck),
            hasReadToEnd: hasReadToEnd,
            canHandOff: alert.canHandOffToTerminal,
            allowFlagged: settings.permissionAllowFlagged,
            allowUnread: settings.permissionAllowUnread
        )
    }
    private var canAllow: Bool { allowDecision.isAllowed }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if !projectName.isEmpty {
                    SessionLabelText(label: projectName, size: 12, prominent: true)
                }
                if alert.isSubagent {
                    Text("Subagent")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundColor(NotchPalette.ink.opacity(0.8))
                        .padding(.horizontal, 5)
                        .frame(height: 16)
                        .background(NotchPalette.ink.opacity(0.12), in: Capsule())
                        .fixedSize()
                }
                if alert.isPreExecution {
                    Text(L("실행 전 확인", "Pre-run check"))
                        .font(.system(size: 9, weight: .bold))
                        .foregroundColor(accent)
                        .padding(.horizontal, 5)
                        .frame(height: 16)
                        .background(accent.opacity(0.2), in: Capsule())
                        .fixedSize()
                }
                if alert.ranWhileOff {
                    Text(L("꺼진 사이 실행", "Ran while off"))
                        .font(.system(size: 9, weight: .bold))
                        .foregroundColor(accent)
                        .padding(.horizontal, 5)
                        .frame(height: 16)
                        .background(accent.opacity(0.2), in: Capsule())
                        .fixedSize()
                }
                Spacer(minLength: 4)
                Text(alert.severity.rawValue.uppercased())
                    .font(.system(size: 9, weight: .bold))
                    .foregroundColor(alert.severity == .critical ? accent : NotchPalette.ink.opacity(0.75))
                    .padding(.horizontal, 5)
                    .frame(height: 16)
                    .background((alert.severity == .critical ? accent : NotchPalette.ink).opacity(0.15), in: Capsule())
                    .fixedSize()
            }

            HStack(spacing: 5) {
                ForEach(Array(sortedSignals.prefix(3)), id: \.rawValue) { signal in
                    Text(signal.badge)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundColor(accent)
                        .padding(.horizontal, 6)
                        .frame(height: 16)
                        .background(accent.opacity(0.18), in: Capsule())
                        .fixedSize()
                }
                Spacer(minLength: 0)
                if let onIgnoreForProject {
                    let ignoreLocked = alert.isPreExecution && !canAllow
                    Button { if isPastClickGuard { onIgnoreForProject(hasReadToEnd) } } label: {
                        Text(L("무시", "Ignore"))
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundColor(NotchPalette.ink.opacity(ignoreLocked ? 0.25 : 0.5))
                    }
                    .buttonStyle(.plain)
                    .disabled(ignoreLocked)
                    .help(ignoreLocked ? (allowDecision.lockedReason?.helpText ?? "") : "")
                }
            }

            Text(alert.primarySignal.summary)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(NotchPalette.ink.opacity(0.85))
                .lineLimit(2)

            SecurityEvidenceBox(
                text: evidenceText,
                copyText: alert.target,
                accent: accent,
                railWidth: 2.5,
                fontSize: 11,
                collapsedLines: 2,
                expandedMaxHeight: 180,
                expanded: expanded,
                isTooLong: isTargetTooLong,
                trackScrollEnd: alert.isPreExecution,
                showScrollHint: alert.isPreExecution && allowDecision == .locked(.unread),
                onReachEnd: { seenEnd = true },
                onToggle: {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        expanded.toggle()
                    }
                }
            )

            HStack(spacing: 6) {
                if alert.isPreExecution, let onBlock, let onAllowOnce {
                    Button(action: onBlock) {
                        Label(L("차단", "Block"), systemImage: "xmark.shield.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(accent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(accent.opacity(0.18), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(NotchHoverButtonStyle())

                    if canAllow {
                        Button { if isPastClickGuard { onAllowOnce(hasReadToEnd) } } label: {
                            Text(L("이번만 허용", "Allow once"))
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(NotchPalette.ink.opacity(0.85))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(NotchHoverButtonStyle())
                    } else if let reason = allowDecision.lockedReason {
                        Button {} label: {
                            HStack(spacing: 4) {
                                Image(systemName: "lock.fill")
                                    .font(.system(size: 9.5, weight: .semibold))
                                Text(reason.label)
                                    .font(.system(size: 11, weight: .medium))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(NotchPalette.ink.opacity(0.4))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                        }
                        .buttonStyle(.plain)
                        .disabled(true)
                        .help(reason.helpText)
                    }

                    Spacer(minLength: 0)

                    if alert.canHandOffToTerminal, let onHandOffToTerminal {
                        Button(action: onHandOffToTerminal) {
                            Image(systemName: "terminal")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(accent)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(NotchHoverButtonStyle())
                        .help(L("에이전트 승인 창으로 넘기기", "Leave this one to the agent's own approval prompt"))
                    } else {
                        Button(action: onOpen) {
                            Image(systemName: openIcon)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(accent)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(NotchHoverButtonStyle())
                    }
                } else {
                    Button(action: onOpen) {
                        Label(openTitle, systemImage: openIcon)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(accent)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(NotchHoverButtonStyle())

                    if let onInterrupt {
                        Button(action: onInterrupt) {
                            Label(L("세션 중단", "Stop"), systemImage: "stop.circle.fill")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(accent)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                                .background(accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        }
                        .buttonStyle(NotchHoverButtonStyle())
                    }
                }
            }
        }
    }
}

/// 전송 드롭다운: the picked answer, from the pick until Codex has it.
struct AnswerDeliveryDropdownView: View {
    let delivery: CodexAnswerDelivery
    let session: SessionLabel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SessionLabelText(label: session, size: 11)
            HStack(spacing: 8) {
                Group {
                    if delivery.arrived {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundColor(NotchPalette.done)
                    } else {
                        ProgressView().controlSize(.mini)
                    }
                }
                .frame(width: 14, height: 14)
                Text(delivery.answer)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(NotchPalette.ink)
                    .lineLimit(1)
                    .layoutPriority(1)
                Text(delivery.question)
                    .font(.system(size: 11))
                    .foregroundColor(NotchPalette.ink.opacity(0.5))
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 8)
        .popIn()
    }
}

/// 완료 드롭다운: what a turn ended with, and the way back to its terminal or app.
struct DoneDropdownView: View {
    let projectName: SessionLabel
    let turn: CompletedTurn
    let accent: Color
    var openTitle = L("터미널 열기", "Open terminal")
    var openIcon = "terminal"
    /// 셸 실패 드롭다운: a failed background shell rides this dropdown.
    var failure: ShellFailure? = nil
    /// 오류로 멈춤: a turn its agent's service failed.
    var stop: TurnFailure? = nil
    /// nil where no reply goes.
    var replyKey: String? = nil
    var onTyping: (Bool) -> Void = { _ in }
    var onSent: () -> Void = {}
    /// 닫기: folds the dropdown without opening anything; nil when opening only acknowledges.
    var onDismiss: (() -> Void)? = nil
    let onOpen: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                if failure != nil || stop != nil {
                    Image(systemName: stop == nil ? "xmark.octagon.fill" : "exclamationmark.octagon.fill")
                        .font(.system(size: 30))
                        .foregroundColor(accent)
                        .frame(width: 34, height: 34)
                } else {
                    DoneCheckmarkView(color: accent, size: 34)
                }
                VStack(alignment: .leading, spacing: 3) {
                    SessionLabelText(label: projectName, size: 13, prominent: true)
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(failure.map { failure in
                            failure.count > 1 ? L("\(failure.title) 외 \(failure.count - 1)개", "\(failure.title) and \(failure.count - 1) more")
                                : failure.title
                        } ?? stop?.text ?? turn.headline ?? L("작업 완료", "Finished"))
                            .font(.system(size: 11.5))
                            .foregroundColor(NotchPalette.ink.opacity(0.8))
                            .lineLimit(2)
                        if let code = failure?.exitCode {
                            Text(L("종료 코드 \(code)", "Exit code \(code)"))
                                .font(.system(size: 10.5))
                                .foregroundColor(NotchPalette.ink.opacity(0.5))
                                .fixedSize()
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .popIn()
            Group {
                if let replyKey {
                    ReplyRow(key: replyKey, openTitle: openTitle, openIcon: openIcon, retries: stop != nil,
                             hidesReply: stop?.canRetry == false, onOpen: onOpen, onTyping: onTyping, onSent: onSent) { close }
                } else {
                    HStack(spacing: 8) {
                        PeekBarButton(title: openTitle, icon: openIcon, height: 34, glass: true, action: onOpen)
                            .newHighlight(delay: 0.25)
                        close
                    }
                }
            }
            .popIn(delay: 0.07)
        }
        .padding(.top, 10)
        .id(turn.id)
    }

    @ViewBuilder
    private var close: some View {
        if let onDismiss {
            PeekBarButton(title: L("닫기", "Close"), style: .ghost, height: 34, action: onDismiss)
                .frame(minWidth: 96)
                .fixedSize(horizontal: true, vertical: false)
        }
    }
}


/// 같은 파일 드롭다운: two sessions changed one file within `FileEditWatch.window`.
struct FileOverlapDropdownView: View {
    struct Side {
        let agent: MobileAgent
        let name: String
        let at: Date
        let openTitle: String
        let openIcon: String
        /// nil where the session leads nowhere.
        let onOpen: (() -> Void)?
    }

    let overlap: FileOverlap
    let sides: [Side]
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: "doc.on.doc.fill")
                    .font(.system(size: 28))
                    .foregroundColor(NotchPalette.waiting)
                    .frame(width: 34, height: 34)
                VStack(alignment: .leading, spacing: 4) {
                    Text(URL(fileURLWithPath: overlap.file).lastPathComponent)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(NotchPalette.ink)
                        .lineLimit(1)
                        .help(overlap.file)
                    ForEach(sides.indices, id: \.self) { index in
                        HStack(spacing: 6) {
                            AgentMark(agent: sides[index].agent)
                            Text(sides[index].name)
                                .foregroundColor(NotchPalette.ink.opacity(0.86))
                            Text(edited(sides[index].at))
                                .foregroundColor(NotchPalette.ink.opacity(0.5))
                                .fixedSize()
                        }
                        .font(.system(size: 11.5))
                        .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .popIn()
            HStack(spacing: 8) {
                ForEach(sides.indices, id: \.self) { index in
                    if let onOpen = sides[index].onOpen {
                        PeekBarButton(title: sides[index].openTitle, icon: sides[index].openIcon, height: 34, glass: true, action: onOpen)
                    }
                }
                PeekBarButton(title: L("닫기", "Close"), style: .ghost, height: 34, action: onDismiss)
                    .frame(minWidth: 96)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .popIn(delay: 0.07)
        }
        .padding(.top, 10)
        .id(overlap.id)
    }

    private func edited(_ at: Date) -> String {
        let minutes = Int(overlap.latest.at.timeIntervalSince(at) / 60)
        return minutes < 1 ? L("방금 수정", "Edited just now") : L("\(minutes)분 전 수정", "Edited \(minutes)m ago")
    }
}

// MARK: - Wing header layout (2026-11-18, the user's pick: Claude draft 1, Done from Gemini draft 3)

/// A dropdown's first row: `left` and `right` sit either side of the physical notch, each
/// `side` wide. Nothing goes over the housing.
struct WingHeader<Left: View, Right: View>: View {
    let side: CGFloat
    @ViewBuilder let left: Left
    @ViewBuilder let right: Right

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 6) { left }
                .frame(width: max(0, side), alignment: .leading)
            Spacer(minLength: 0)
            HStack(spacing: 6) { right }
                .frame(width: max(0, side), alignment: .trailing)
        }
        .lineLimit(1)
    }
}

/// A session's title strong and its folder dim, side by side instead of joined by a dot.
struct SessionLabelText: View {
    let label: SessionLabel
    var size: CGFloat = 12
    /// The dropdown's title: the session's first name at full ink, the folder beside it less dim.
    var prominent = false

    var body: some View {
        let hasTitle = !(label.title ?? "").isEmpty
        HStack(spacing: 6) {
            if let title = label.title, hasTitle {
                Text(title).fontWeight(.semibold).foregroundColor(NotchPalette.ink.opacity(prominent ? 1 : 0.7))
            }
            if !label.folder.isEmpty {
                Text(label.folder)
                    .fontWeight(prominent && !hasTitle ? .semibold : .regular)
                    .foregroundColor(NotchPalette.ink.opacity(prominent ? (hasTitle ? 0.5 : 1) : 0.5))
            }
        }
        .font(.system(size: size))
        .lineLimit(1)
    }
}

/// 새 세션 드롭다운: a Claude app session's offer to start a new session (`SessionOffer`).
/// Its answers are the permission queue's decisions: 여기서 하기 `.deny`, 새 세션 `.allow`,
/// 앱에서 고르기 `.terminal`, which allows the tool so the app draws its own card.
struct SessionOfferDropdownView: View {
    let title: String
    let sessionLabel: SessionLabel
    let accent: Color
    let onDecide: (PermissionRequestCenter.Decision) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                if !sessionLabel.isEmpty {
                    SessionLabelText(label: sessionLabel, size: 11)
                }
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(NotchPalette.ink)
                    .lineLimit(3)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .popIn()

            HStack(spacing: 6) {
                PeekBarButton(title: L("여기서 하기", "Do it here")) { onDecide(.deny) }
                PeekBarButton(title: L("새 세션", "New session"), style: .tint(accent)) { onDecide(.allow) }
                PeekBarButton(title: L("앱에서 고르기", "Choose in app"), icon: "macwindow", style: .ghost) { onDecide(.terminal) }
                    .help(L("Claude 앱 카드에서 워크트리와 모델 선택", "Pick in the Claude app's card, with its worktree and model"))
            }
            .popIn(delay: 0.07)
        }
        .padding(.top, 6)
    }
}

struct PermissionPeekHeader: View {
    let item: PermissionRequestItem
    let position: Int
    let total: Int
    let accent: Color
    let side: CGFloat
    /// The X: no answer from the notch, the agent asks in its own prompt.
    let onClose: () -> Void

    var body: some View {
        WingHeader(side: side) {
            AgentIcon(agent: item.agent)
            Text(item.offerTitle == nil ? L("권한", "Permission") : L("새 세션 제안", "New session?"))
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(accent)
            if total > 1 {
                Text("\(position)/\(total)")
                    .font(.system(size: 11, weight: .medium))
                    .monospacedDigit()
                    .foregroundColor(NotchPalette.ink.opacity(0.5))
            }
        } right: {
            if item.hasRisks {
                HStack(spacing: 4) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10, weight: .semibold))
                    Text(L("위험한 명령", "Risky"))
                        .font(.system(size: 12, weight: .semibold))
                }
                .foregroundColor(PermissionDropdownView.warning)
            }
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(NotchPalette.ink.opacity(0.7))
                    .frame(width: 22, height: 22)
                    .notchPiece(Circle(), fill: NotchPalette.ink.opacity(0.08))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(L("에이전트 승인 창으로 넘기기", "Leave this one to the agent's own approval prompt"))
        }
        .popIn()
    }
}

/// The question and next-step dropdowns' wing header.
struct AskPeekHeader: View {
    let agent: PermissionRequestItem.Agent
    let title: String
    let accent: Color
    let side: CGFloat
    @Binding var dismissOpen: Bool
    var scale: CGFloat = 1
    let onDismiss: () -> Void
    let onClear: () -> Void

    var body: some View {
        WingHeader(side: side) {
            AgentIcon(agent: agent)
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(accent)
        } right: {
            DismissPill(expanded: $dismissOpen, scale: scale, onCollapse: onDismiss, onClear: onClear, dropsDown: true)
                .foregroundColor(NotchPalette.ink.opacity(0.7))
        }
        .popIn()
    }
}

struct DonePeekHeader: View {
    /// nil: under `icon`.
    let agent: PermissionRequestItem.Agent?
    var icon = "tray.fill"
    let elapsed: TimeInterval?
    let accent: Color
    let side: CGFloat
    var label = L("완료", "Done")
    let onClose: () -> Void

    var body: some View {
        WingHeader(side: side) {
            if let agent {
                AgentIcon(agent: agent)
            } else {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(NotchPalette.ink.opacity(0.8))
            }
            Text(label)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(accent)
        } right: {
            if let elapsed, elapsed >= 1 {
                let seconds = Int(elapsed.rounded())
                Text(seconds < 60 ? L("\(seconds)초", "\(seconds)s") : L("\(seconds / 60)분 \(seconds % 60)초", "\(seconds / 60)m \(seconds % 60)s"))
                    .font(.system(size: 11, weight: .medium))
                    .monospacedDigit()
                    .foregroundColor(NotchPalette.ink.opacity(0.55))
            }
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(NotchPalette.ink.opacity(0.7))
                    .frame(width: 22, height: 22)
                    .notchPiece(Circle(), fill: NotchPalette.ink.opacity(0.08))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(L("닫기", "Dismiss"))
        }
        .popIn()
    }
}

struct PeekBarButton: View {
    enum Style { case ghost, grey, tint(Color), locked }
    let title: String
    var icon: String? = nil
    var style: Style = .grey
    var height: CGFloat = 32
    /// Glass tinted with the button's fill on a glass surface.
    var glass = false
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.notchGlass) private var surfaceIsGlass
    @Environment(\.notchGlassMaterial) private var material

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        Button(action: action) {
            let label = HStack(spacing: 5) {
                if let icon { Image(systemName: icon).font(.system(size: 10.5, weight: .semibold)) }
                Text(title).font(.system(size: 11.5, weight: .semibold)).lineLimit(1)
            }
            .foregroundColor(foreground)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            Group {
                // An outline only, so no glass under it.
                if case .ghost = style {
                    label
                        .background(shape.fill(fill))
                        .overlay(shape.stroke(NotchPalette.ink.opacity(0.22)))
                } else if glass, surfaceIsGlass, #available(macOS 26, *) {
                    label
                        .background(shape.fill(fill))
                        .glassEffect(material.glass(tint: fill), in: shape)
                } else {
                    label.notchPiece(shape, fill: fill)
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }

    private var foreground: Color {
        switch style {
        case .ghost: NotchPalette.ink.opacity(0.75)
        case .grey: NotchPalette.ink
        case .tint(let color): color
        case .locked: NotchPalette.ink.opacity(0.38)
        }
    }

    private var fill: Color {
        switch style {
        case .ghost: NotchPalette.ink.opacity(hovering ? 0.06 : 0)
        case .grey: NotchPalette.ink.opacity(hovering ? 0.18 : 0.12)
        case .tint(let color): color.opacity(hovering ? 0.28 : 0.2)
        case .locked: NotchPalette.ink.opacity(0.07)
        }
    }
}
