import SwiftUI

extension MobileApproval {
    var tint: Color { reasons.isEmpty ? StatePalette.waiting : StatePalette.danger }

    var heading: String {
        switch kind {
        case .request: L("명령 승인 요청", "Permission Request")
        case .hold: L("실행 전에 막은 명령", "Held Before Running")
        case .warning: L("실행된 명령 경고", "Alert: Already Ran")
        }
    }

    var symbol: String {
        switch kind {
        case .request: reasons.isEmpty ? "terminal" : "exclamationmark.shield.fill"
        case .hold: "exclamationmark.shield.fill"
        case .warning: "exclamationmark.triangle.fill"
        }
    }

    var line: String { reasons.first ?? L("\(tool) 실행 요청", "Wants to run \(tool)") }
}

extension MobileApprovalSettled {
    func line(_ kind: MobileApproval.Kind) -> String {
        let place = device ?? L("맥", "the Mac")
        switch result {
        case .allowed: return mine == true ? L("허용함", "Allowed") : L("\(place)에서 허용함", "Allowed on \(place)")
        case .denied:
            let hold = kind == .hold
            return mine == true ? (hold ? L("차단함", "Blocked") : L("거부함", "Denied"))
                : hold ? L("\(place)에서 차단함", "Blocked on \(place)") : L("\(place)에서 거부함", "Denied on \(place)")
        case .mac: return L("맥에서 결정하도록 넘김", "Left to the Mac")
        case .expired:
            return kind == .hold ? L("시간이 지나 차단됨", "Blocked: time ran out") : L("시간이 지나 맥의 승인 창으로 넘어감", "Time ran out: now asked on the Mac")
        case .expiredRan: return L("시간이 지나 실행됨", "Ran when the time was up")
        case .answered: return L("맥에서 이미 처리함", "Already answered on the Mac")
        case .off: return L("맥에서 명령 승인이 비활성화됨", "Command approval is off on the Mac")
        case .ended: return L("요청이 끝남", "The request is over")
        }
    }

    var symbol: String {
        switch result {
        case .allowed, .expiredRan: "checkmark.circle.fill"
        case .denied: "hand.raised.fill"
        case .mac, .answered: "macbook"
        case .expired: "clock.badge.xmark"
        case .ended, .off: "minus.circle"
        }
    }
}

/// An approval in a list: what it is and why, never the command, and no way to allow it from here.
struct ApprovalCard: View {
    let link: MacLink
    let approval: MobileApproval
    private static let radius: CGFloat = 20

    var body: some View {
        let over = link.overApprovals[approval.id], tint = over == nil ? approval.tint : Color.secondary
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 7) {
                AgentMark(agent: approval.agent, size: 15)
                Label(approval.heading, systemImage: approval.symbol)
                    .font(.caption.weight(.heavy))
                    .foregroundStyle(tint)
                Spacer(minLength: 0)
                if over == nil, let deadline = link.deadline(of: approval) {
                    SecondsLeft(deadline: deadline)
                        .font(TextStep.title)
                        .foregroundStyle(tint)
                } else if approval.kind == .warning {
                    Button { withAnimation(.smooth) { link.closeWarning(approval.id) } } label: {
                        Image(systemName: "xmark")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.secondary)
                            .frame(width: 26, height: 26)
                            .background(Circle().fill(Color.primary.opacity(0.1)))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L("닫기", "Close"))
                }
            }
            HStack(spacing: 6) {
                Text(approval.title).font(TextStep.title).lineLimit(1)
                if approval.title != approval.project { Text(approval.project).supportText().lineLimit(1) }
            }
            Text(over?.line(approval.kind) ?? approval.line).bodyText()
            if over == nil {
                Button { link.openApproval = approval } label: {
                    HStack {
                        Text(L("내용 확인", "Review"))
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold))
                    }
                    .font(TextStep.body.weight(.semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(tint.opacity(0.2)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .tilePadding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            LinearGradient(colors: [tint.opacity(0.22), tint.opacity(0.04), .clear], startPoint: .topLeading, endPoint: .bottomTrailing)
                .clipShape(RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
        }
        .tile(cornerRadius: Self.radius)
    }
}

/// The same in one line, where it is wide.
struct ApprovalLine: View {
    let link: MacLink
    let approval: MobileApproval
    private static let radius: CGFloat = 20

    var body: some View {
        let tint = approval.tint, shape = RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
        Button { link.openApproval = approval } label: {
            HStack(spacing: 16) {
                Image(systemName: approval.reasons.isEmpty ? "checkmark.shield.fill" : approval.symbol)
                    .font(.title)
                    .foregroundStyle(tint)
                VStack(alignment: .leading, spacing: 5) {
                    Text(approval.kind == .hold ? approval.heading : L("승인 필요", "Approval Needed"))
                        .font(.headline)
                        .foregroundStyle(tint)
                    Text(asked).font(.subheadline).foregroundStyle(Color.primary.opacity(0.85)).lineLimit(2).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 8)
                if let deadline = link.deadline(of: approval) {
                    SecondsLeft(deadline: deadline).font(TextStep.title).foregroundStyle(tint).fixedSize()
                }
                HStack(spacing: 7) {
                    Text(L("명령 확인", "Review"))
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                }
                .font(TextStep.title)
                .foregroundStyle(tint)
                .fixedSize()
                .padding(.horizontal, 17)
                .frame(minHeight: 40)
                .background(Capsule().fill(tint.opacity(0.15)))
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 15)
            .frame(maxWidth: .infinity, minHeight: 80, alignment: .leading)
            .background { LinearGradient(colors: [tint.opacity(0.14), .clear], startPoint: .leading, endPoint: .trailing).clipShape(shape) }
            .tile(cornerRadius: Self.radius)
            .overlay { shape.strokeBorder(tint.opacity(0.4), lineWidth: 1) }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
    }

    private var asked: String {
        let who = L("\(approval.project)에서 \(approval.agent.name)가 \(approval.tool) 실행을 요청했어요.",
                    "\(approval.agent.name) wants to run \(approval.tool) in \(approval.project).")
        return approval.reasons.first.map { "\($0) · \(who)" } ?? who
    }
}

struct SecondsLeft: View {
    let deadline: Date
    var unit = true

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let left = max(0, Int(deadline.timeIntervalSince(context.date).rounded(.up)))
            Text(unit ? L("\(left)초", "\(left)s") : "\(left)").monospacedDigit()
        }
    }
}

/// One approval, opened from any of the lists: all of the command, and the decisions the Mac takes.
struct ApprovalSheet: View {
    let link: MacLink
    let approval: MobileApproval
    @State private var gate = ApprovalGate()
    @State private var atEnd = false
    @State private var note: String?
    @Environment(\.dismiss) private var dismiss

    private var shown: MobileApproval { gate.detail?.approval ?? approval }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        head
                        if !shown.reasons.isEmpty { reasons }
                        if gate.replaced { Label(L("명령이 바뀌어 처음부터 다시 확인해야 함.", "The command changed: read it again."), systemImage: "arrow.triangle.2.circlepath").bodyText() }
                        if let detail = gate.detail {
                            if shown.kind != .warning, let locked = detail.locked { lockedNote(locked, detail) }
                            command(detail)
                            if shown.kind == .warning { outcome(detail) }
                            // Below everything: in view means the end of the command was on screen.
                            Color.clear.frame(height: 1).modifier(InView(shown: $atEnd))
                        } else if overInfo == nil {
                            ProgressView().frame(maxWidth: .infinity).padding(.vertical, 40)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 4)
                    .padding(.bottom, 16)
                }
                if shown.kind != .warning || overInfo != nil { footer }
            }
            .background { ScreenWash() }
            .navigationTitle(shown.heading)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }.accessibilityLabel(L("닫기", "Close"))
                }
            }
        }
        .interactiveDismissDisabled(gate.isOut)
        .task { await watch() }
        .onChange(of: EndCue(atEnd: atEnd, digest: gate.detail?.digest), initial: true) { _, cue in
            guard cue.atEnd, cue.digest != nil else { return }
            // A replaced text is laid out first: the old end may still be in view.
            Task {
                try? await Task.sleep(for: .seconds(0.3))
                if atEnd, gate.detail?.digest == cue.digest { gate.reachedEnd() }
            }
        }
        .task(id: overInfo) {
            guard overInfo != nil, (try? await Task.sleep(for: .seconds(2.5))) != nil else { return }
            dismiss()
        }
    }

    private struct EndCue: Equatable {
        let atEnd: Bool
        let digest: String?
    }

    private var overInfo: MobileApprovalSettled? {
        if case .over(let info) = gate.phase { return info }
        return nil
    }

    /// Asked again every second: it can be settled on the Mac or another phone, or be replaced.
    private func watch() async {
        while !Task.isCancelled, overInfo == nil {
            let asked = Date()
            switch await link.look(approval.id) {
            case .some(let reply):
                if let settled = reply.settled { gate.settled(settled) }
                if let detail = reply.detail, gate.took(detail, asked: asked) {
                    note = L("맥에 반영되지 않음. 다시 눌러야 함.", "It didn't go through. Press again.")
                }
            case nil: gate.missed()
            }
            guard shown.kind != .warning || gate.detail == nil else { return }
            try? await Task.sleep(for: .seconds(1))
        }
    }

    // MARK: Decisions

    private func allow() {
        note = nil
        guard gate.detail?.allow == .confirmed else {
            if gate.send(.allow) { send(.allow, confirmed: false) }
            return
        }
        guard let digest = gate.confirm() else { return }
        Task {
            let passed = link.demo ? true : await OwnerCheck.confirms(L("위험 명령 한 번 허용", "Allow a flagged command once"))
            guard gate.confirmed(digest, passed: passed) else {
                if !passed { note = L("본인 확인이 되지 않아 허용하지 않음.", "Not allowed: you weren't confirmed.") }
                return
            }
            send(.allow, confirmed: true)
        }
    }

    private func decide(_ decision: MobileApprovalRequest.Decision) {
        note = nil
        if gate.send(decision) { send(decision, confirmed: false) }
    }

    /// Once. After a lost answer nothing is sent again by itself: `watch` hears from the Mac what became
    /// of it, and the person may press again only when the same text still waits there.
    private func send(_ decision: MobileApprovalRequest.Decision, confirmed: Bool) {
        guard let detail = gate.detail else { return }
        let asked = MobileApprovalRequest(id: approval.id, digest: detail.digest, decision: decision, read: gate.read, confirmed: confirmed)
        Task {
            switch await link.decide(asked) {
            case .answered(let reply):
                switch reply.outcome {
                case .done, .gone:
                    if let settled = reply.settled { gate.settled(settled) } else { gate.returned() }
                case .changed:
                    gate.returned()
                case .locked:
                    gate.returned()
                    note = L("맥에서 허용하지 않음.", "The Mac didn't allow it.")
                }
                await link.refresh()
            case .unknown:
                gate.lostAnswer(to: asked.digest)
                note = L("맥의 답을 받지 못함. 결과를 확인하는 중.", "No answer from the Mac. Checking what became of it.")
            case .notSent:
                gate.returned()
                note = L("맥에 연결하지 못해 보내지 않음.", "Not sent: the Mac can't be reached.")
            }
        }
    }

    // MARK: Pieces

    private var head: some View {
        HStack(spacing: 11) {
            AgentMark(agent: shown.agent, size: 26)
            VStack(alignment: .leading, spacing: 3) {
                Text(shown.title).font(TextStep.figure).lineLimit(1)
                Text([link.status?.macName ?? link.mac?.name, shown.agent.name, shown.project].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                    .supportText()
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if overInfo == nil, let deadline = gate.deadline ?? link.deadline(of: shown), let expires = shown.expires {
                CountdownRing(deadline: deadline, total: expires.timeIntervalSince(shown.at), tint: shown.tint)
            }
        }
        .padding(.top, 6)
    }

    private var reasons: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(shown.reasons, id: \.self) {
                Label($0, systemImage: shown.symbol)
                    .font(TextStep.title)
                    .foregroundStyle(StatePalette.danger)
            }
        }
        .tilePadding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(StatePalette.danger.opacity(0.14)))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(StatePalette.danger.opacity(0.45), lineWidth: 1))
    }

    private func command(_ detail: MobileApprovalDetail) -> some View {
        let lines = detail.text.components(separatedBy: "\n"), numbered = lines.count > 3
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text(shown.tool).font(TextStep.title)
                if let folder = detail.folder { Text(folder).supportText().lineLimit(1).truncationMode(.head) }
                Spacer(minLength: 0)
                if numbered { Text(L("\(lines.count)줄", "\(lines.count) lines")).supportText() }
            }
            Hairline()
            LazyVStack(alignment: .leading, spacing: 5) {
                ForEach(Array(lines.enumerated()), id: \.offset) { number, line in
                    HStack(alignment: .top, spacing: 10) {
                        if numbered {
                            Text("\(number + 1)")
                                .foregroundStyle(Color.primary.opacity(0.35))
                                .frame(minWidth: 20, alignment: .trailing)
                        }
                        Text(line).foregroundStyle(Color.primary.opacity(0.92)).textSelection(.enabled)
                    }
                }
            }
            .font(.system(.footnote, design: .monospaced))
            if detail.cut { Text(L("여기까지만 받음", "Only this much was sent")).supportText() }
        }
        .tilePadding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .tile(cornerRadius: 18)
    }

    private func lockedNote(_ why: MobileApprovalDetail.Locked, _ detail: MobileApprovalDetail) -> some View {
        let reason = switch why {
        case .flagged: L("위험한 명령은 맥의 터미널에서만 허용할 수 있음.", "A flagged command can only be allowed in the Mac's terminal.")
        case .tooLong: detail.handsOff ? L("명령이 너무 길어 맥의 터미널에서 확인해야 함.", "Too long: check it in the Mac's terminal.")
            : L("명령이 너무 길어 허용할 수 없음.", "Too long to allow.")
        case .noText: L("명령 내용이 비어 있음.", "The command has no text.")
        }
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: "lock.fill").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 3) {
                Text(L("여기서 허용할 수 없음", "Can't Be Allowed Here")).font(TextStep.title)
                Text(reason).bodyText()
            }
        }
        .tilePadding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .tile(cornerRadius: 18)
    }

    private func outcome(_ detail: MobileApprovalDetail) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            fact(L("상태", "State"), Text(L("이미 실행됨", "Already ran")))
            Hairline()
            fact(L("시각", "Time"), Text(shown.at, format: .dateTime.month().day().hour().minute()))
            if detail.unreported == true {
                Hairline()
                fact(L("답변에서", "In the answer"), Text(L("언급하지 않음", "Not mentioned")))
            }
        }
        .tilePadding()
        .tile(cornerRadius: 18)
    }

    private func fact(_ name: String, _ value: Text) -> some View {
        HStack {
            Text(name).bodyText()
            Spacer(minLength: 8)
            value.font(TextStep.title)
        }
    }

    @ViewBuilder
    private var footer: some View {
        VStack(spacing: 8) {
            if let info = overInfo {
                Label(info.line(shown.kind), systemImage: info.symbol)
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
            } else if let detail = gate.detail {
                if gate.away {
                    Text(L("맥에 연결할 수 없음.", "The Mac can't be reached.")).supportText()
                } else if let note {
                    Text(note).supportText()
                } else if detail.runsAfterwards == true {
                    Text(L("시간이 지나면 실행됨.", "Runs when the time is up.")).supportText()
                }
                // Drawn again as the time runs out.
                TimelineView(.periodic(from: .now, by: 0.5)) { context in
                    buttons(detail, open: gate.phase == .deciding && gate.open(at: context.date), now: context.date)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }

    private func buttons(_ detail: MobileApprovalDetail, open: Bool, now: Date) -> some View {
        let hold = shown.kind == .hold, no = hold ? L("차단", "Block") : L("거부", "Deny"), noSymbol = hold ? "hand.raised.fill" : "xmark"
        return VStack(spacing: 8) {
            if detail.allow != .locked {
                let can = gate.canAllow(at: now)
                Button(action: allow) {
                    Group {
                        if gate.isOut {
                            ProgressView()
                        } else if !gate.read {
                            Label(L("끝까지 확인 후 허용", "Read It All First"), systemImage: "lock.fill")
                        } else if detail.allow == .confirmed {
                            Label(L("\(OwnerCheck.name)로 이번만 허용", "Allow Once with \(OwnerCheck.name)"), systemImage: OwnerCheck.symbol)
                        } else {
                            Label(L("이 요청 허용", "Allow This Request"), systemImage: "checkmark")
                        }
                    }
                    .modifier(Big(fill: can && detail.allow == .plain ? Color.primary : Color.primary.opacity(can ? 0.14 : 0.1),
                                  ink: !can ? Color.primary.opacity(0.45) : detail.allow == .plain ? Color(.systemBackground) : .primary))
                }
                .disabled(!can || gate.phase != .deciding)
            }
            if detail.allow == .plain {
                HStack(spacing: 8) {
                    small(no, noSymbol) { decide(.deny) }
                    if detail.handsOff { small(L("맥에서 결정", "Decide on Mac"), "macbook") { decide(.mac) } }
                }
                .disabled(!open)
            } else {
                Button { decide(.deny) } label: {
                    Label(no, systemImage: noSymbol).modifier(Big(fill: StatePalette.danger, ink: .white))
                }
                .disabled(!open)
                if detail.handsOff { small(L("맥에서 결정", "Decide on Mac"), "macbook") { decide(.mac) }.disabled(!open) }
            }
        }
        .buttonStyle(.plain)
        .opacity(open || gate.phase == .confirming ? 1 : 0.5)
    }

    private struct Big: ViewModifier {
        let fill: Color
        let ink: Color

        func body(content: Content) -> some View {
            content
                .font(.body.weight(.semibold))
                .foregroundStyle(ink)
                .frame(maxWidth: .infinity)
                .frame(height: 50)
                .background(Capsule().fill(fill))
                .contentShape(Capsule())
        }
    }

    private func small(_ text: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(text, systemImage: symbol)
                .font(TextStep.title)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(Capsule().fill(Color.primary.opacity(0.1)))
                .contentShape(Capsule())
        }
    }
}

private struct CountdownRing: View {
    let deadline: Date
    let total: TimeInterval
    let tint: Color

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            ZStack {
                Circle().stroke(Color.primary.opacity(0.12), lineWidth: 3.5)
                Circle()
                    .trim(from: 0, to: min(1, max(0, deadline.timeIntervalSince(context.date) / max(total, 1))))
                    .stroke(tint, style: .init(lineWidth: 3.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
        }
        .overlay { SecondsLeft(deadline: deadline, unit: false).font(TextStep.title) }
        .frame(width: 42, height: 42)
        .accessibilityElement(children: .combine)
    }
}
