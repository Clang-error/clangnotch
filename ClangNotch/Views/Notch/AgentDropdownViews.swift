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

struct DropdownButton: View {
    let title: String
    let tint: Color
    var filled = false
    var scale: CGFloat = 1
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11 * scale, weight: .semibold))
                .foregroundColor(filled ? .black : tint)
                .padding(.horizontal, 12 * scale)
                .padding(.vertical, 5 * scale)
                .notchPiece(Capsule(), fill: filled ? tint.opacity(hovering ? 1 : 0.9) : NotchPalette.ink.opacity(hovering ? 0.16 : 0.09))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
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
    let position: Int
    let total: Int
    let accent: Color
    /// Where the agent's own prompt shows: its terminal, or a GUI app.
    var inTerminal = true
    /// 전체 보기 was pressed: 허용 works once the whole text is read to the end.
    var expanded = false
    var onExpand: () -> Void = {}
    let onDecide: (PermissionRequestCenter.Decision) -> Void
    @State private var timeLeft: CGFloat = 1
    @State private var seenEnd = false
    /// A click meant for the request before this one can land on 허용 right after it is replaced.
    @State private var shownAt = Date()
    static let clickGuard: TimeInterval = 0.5
    @ObservedObject private var settings = AppSettings.shared

    /// Shorter under the risk banner, so the dropdown stays under `maximumPeekHeight`.
    private var expandedHeight: CGFloat { item.risks.isEmpty ? 150 : 90 }
    private var text: PermissionText { item.text }
    private var blockedByRisk: Bool { !item.risks.isEmpty && !settings.permissionAllowFlagged }
    private var canAllow: Bool {
        !blockedByRisk && (text.isWhole || settings.permissionAllowUnread || (expanded && seenEnd && !text.isTooLong))
    }
    static let warning = Color(red: 1, green: 0.42, blue: 0.36)
    static let allowBlue = Color(red: 0.04, green: 0.52, blue: 1.0)

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(item.toolName)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundColor(NotchPalette.ink)
                Text(item.projectName)
                    .font(.system(size: 12))
                    .foregroundColor(NotchPalette.ink.opacity(0.5))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .popIn()

            if !item.risks.isEmpty { riskBanner }

            if !text.full.isEmpty {
                VStack(alignment: .leading, spacing: 3) { detailText }
                    .padding(.vertical, 8)
                    .padding(.horizontal, 11)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(NotchPalette.ink.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .popIn(delay: 0.035)
            }

            HStack(spacing: 6) {
                PeekBarButton(title: inTerminal ? L("터미널에서", "In terminal") : L("앱에서", "In app"),
                              icon: inTerminal ? "terminal" : "macwindow", style: .ghost) { onDecide(.terminal) }
                    .help(L("에이전트 승인 창으로 넘기기", "Leave this one to the agent's own approval prompt"))
                PeekBarButton(title: L("거부", "Deny")) { onDecide(.deny) }
                allowButton
                    .frame(minWidth: 160)
            }
            .popIn(delay: 0.07)
        }
        .padding(.top, 6)
    }

    private var allowButton: some View {
        Button { if canAllow, Date().timeIntervalSince(shownAt) >= Self.clickGuard { onDecide(.allow) } } label: {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(canAllow ? Self.allowBlue.opacity(0.35) : NotchPalette.ink.opacity(0.07))
                if canAllow {
                    GeometryReader { geometry in
                        Rectangle().fill(Self.allowBlue).frame(width: geometry.size.width * timeLeft)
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
                    } else {
                        Text(lockReason)
                    }
                }
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundColor(canAllow ? .white : NotchPalette.ink.opacity(0.4))
                .frame(maxWidth: .infinity)
            }
            .frame(height: 32)
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!canAllow)
        .help(canAllow ? "" : blockedByRisk
              ? L("터미널에서 확인", "Check it in the terminal")
              : text.isTooLong
              ? L("긴 명령은 노치에서 허용 불가", "Too long to allow from the notch (security)")
              : L("전체 보기 확인 후 허용", "Show all of it before allowing"))
        .onAppear {
            let remaining = max(0, PermissionRequestCenter.waitLimit - Date().timeIntervalSince(item.receivedAt))
            timeLeft = remaining / PermissionRequestCenter.waitLimit
            withAnimation(.linear(duration: remaining)) { timeLeft = 0 }
        }
    }

    private var lockReason: String {
        if blockedByRisk { return L("터미널에서 확인", "Check in terminal") }
        if text.isTooLong { return L("길이 초과", "Too long") }
        return L("끝까지 확인 후 허용", "Read it all first")
    }

    private var riskBanner: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(item.risks, id: \.self) { risk in
                Label(risk.reason, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(Self.warning)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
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
            // No line limit: nothing of the command may be hidden.
            Text(text.full)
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
                .font(.system(size: 10, weight: .medium))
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
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(NotchPalette.ink.opacity(0.5))
                        .padding(.top, 2)
                } else {
                    Button(action: onExpand) {
                        Text(L("… \(text.lines.count > 1 ? "\(text.lines.count)줄" : "\(text.full.count)자") 전체 보기",
                               "… Show all \(text.lines.count > 1 ? "\(text.lines.count) lines" : "\(text.full.count) chars")"))
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(accent)
                            .padding(.top, 2)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

/// 다음 단계 드롭다운: the Claude desktop app's next-step box. Its buttons are labels
/// unless `onPick` is set.
struct WrapUpDropdownView: View {
    let request: ClaudeInputRequest
    let projectName: SessionLabel
    let accent: Color
    let openTitle: String
    let onOpen: () -> Void
    @Binding var dismissOpen: Bool
    let onDismiss: () -> Void
    let onClear: () -> Void
    /// Set while the session's next-step hook waits on the notch: the pick goes to Claude.
    var onPick: ((AgentInputOption) -> Void)? = nil

    var body: some View {
        let question = request.questions.first
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 6) {
                if let recap = request.recap, !recap.isEmpty {
                    if !projectName.isEmpty { SessionLabelText(label: projectName, size: 11) }
                    Text(recap)
                        .font(.system(size: 12.5))
                        .foregroundColor(NotchPalette.ink.opacity(0.55))
                        .lineSpacing(2)
                        .lineLimit(3)
                }
                Text(question?.question ?? "")
                    .font(.system(size: 14.5, weight: .semibold))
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
        .padding(.top, 6)
        .id(request.id)
    }
}

/// 확인 필요 드롭다운: shown when a turn ends with a question in plain chat without a formal hook.
struct ChatQuestionDropdownView: View {
    let item: ChatQuestionCenter.Item
    let projectName: SessionLabel
    let accent: Color
    let openTitle: String
    let openIcon: String
    let onOpen: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    if !projectName.isEmpty {
                        SessionLabelText(label: projectName, size: 15, prominent: true)
                    }
                    Text(L("채팅으로 질문", "Asked in chat"))
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(accent)
                        .padding(.horizontal, 7)
                        .frame(height: 18)
                        .background(accent.opacity(0.14), in: Capsule())
                        .fixedSize()
                }
                Text(item.question)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundColor(NotchPalette.ink)
                    .lineSpacing(2)
                    .lineLimit(4)
                if !item.choices.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(item.choices.enumerated()), id: \.offset) { _, choice in
                            HStack(alignment: .firstTextBaseline, spacing: 5) {
                                Circle()
                                    .fill(accent.opacity(0.7))
                                    .frame(width: 4, height: 4)
                                Text(choice)
                                    .font(.system(size: 12))
                                    .foregroundColor(NotchPalette.ink.opacity(0.75))
                                    .lineLimit(2)
                            }
                        }
                    }
                    .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .popIn()

            PeekBarButton(title: openTitle, icon: openIcon, glass: true, action: onOpen)
                .newHighlight(cornerRadius: 10, delay: 0.25)
                .popIn(delay: 0.07)
        }
        .padding(.top, 8)
        .id(item.id)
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

/// 완료 드롭다운: what a turn ended with, and the way back to its terminal or app.
struct DoneDropdownView: View {
    let agent: PermissionRequestItem.Agent
    let projectName: SessionLabel
    let turn: CompletedTurn
    let accent: Color
    var openTitle = L("터미널 열기", "Open terminal")
    var openIcon = "terminal"
    /// 셸 실패 드롭다운: a failed background shell rides this dropdown.
    var failure: ShellFailure? = nil
    let onOpen: () -> Void


    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                if failure != nil {
                    Image(systemName: "xmark.octagon.fill")
                        .font(.system(size: 30))
                        .foregroundColor(accent)
                        .frame(width: 34, height: 34)
                } else {
                    DoneCheckmarkView(color: accent, size: 34)
                }
                VStack(alignment: .leading, spacing: 3) {
                    SessionLabelText(label: projectName, size: 15, prominent: true)
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(failure.map { failure in
                            failure.count > 1 ? L("\(failure.title) 외 \(failure.count - 1)개", "\(failure.title) and \(failure.count - 1) more")
                                : failure.title
                        } ?? turn.headline ?? L("작업 완료", "Finished"))
                            .font(.system(size: 12.5))
                            .foregroundColor(NotchPalette.ink.opacity(0.8))
                            .lineLimit(2)
                        if let code = failure?.exitCode {
                            Text(L("종료 코드 \(code)", "Exit code \(code)"))
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(accent)
                                .padding(.horizontal, 6)
                                .frame(height: 16)
                                .background(accent.opacity(0.15), in: Capsule())
                                .fixedSize()
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .popIn()
            PeekBarButton(title: openTitle, icon: openIcon, glass: true, action: onOpen)
                .newHighlight(cornerRadius: 10, delay: 0.25)
                .popIn(delay: 0.07)
        }
        .padding(.top, 14)
        .id(turn.id)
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
                Text(title).fontWeight(.semibold).foregroundColor(NotchPalette.ink.opacity(prominent ? 1 : 0.75))
            }
            if !label.folder.isEmpty {
                Text(label.folder)
                    .fontWeight(prominent && !hasTitle ? .semibold : .regular)
                    .foregroundColor(NotchPalette.ink.opacity(prominent ? (hasTitle ? 0.7 : 1) : 0.45))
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
                    SessionLabelText(label: sessionLabel)
                }
                Text(title)
                    .font(.system(size: 14.5, weight: .semibold))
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
            if !item.risks.isEmpty {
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
    let agent: PermissionRequestItem.Agent
    let elapsed: TimeInterval?
    let accent: Color
    let side: CGFloat
    var label = L("완료", "Done")
    let onClose: () -> Void

    var body: some View {
        WingHeader(side: side) {
            AgentIcon(agent: agent)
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
                if let icon { Image(systemName: icon).font(.system(size: 11, weight: .semibold)) }
                Text(title).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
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
