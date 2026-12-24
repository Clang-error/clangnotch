import SwiftUI
import UniformTypeIdentifiers

/// 다른 세션으로 전달: what of the answer goes, then where. Picking a session only puts it in that
/// session's message box; the person sends it from there.
struct PassSheet: View {
    let link: MacLink
    /// The session whose message box holds it already: only what goes changes.
    let box: String?
    let done: (String) -> Void
    @State private var answer: PassedAnswer
    @State private var searching = false
    /// Whether a session takes messages, once the Mac said.
    @State private var takes: [String: Bool] = [:]
    @State private var replacing: Replacing?
    @Environment(\.dismiss) private var dismiss

    private struct Replacing: Equatable {
        let session: String
    }

    init(link: MacLink, answer: PassedAnswer, box: String?, done: @escaping (String) -> Void) {
        self.link = link
        self.box = box
        self.done = done
        _answer = State(initialValue: answer)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    parts
                    preview
                    if box == nil { targets }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 16)
                .frame(maxWidth: PageLayout.maxWidth)
                .frame(maxWidth: .infinity)
            }
            .background { ScreenWash() }
            .navigationTitle(box == nil ? L("다른 세션으로 전달", "Pass to Another Session") : L("참고 자료", "Reference"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }.accessibilityLabel(L("닫기", "Close"))
                }
                if let box {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            link.pass(answer, to: box)
                            dismiss()
                        } label: { Image(systemName: "checkmark") }
                            .disabled(answer.isBlank)
                            .accessibilityLabel(L("완료", "Done"))
                    }
                }
            }
        }
        .confirmationDialog(ReplacesPassed.title, isPresented: Binding { replacing != nil } set: { if !$0 { replacing = nil } },
                            titleVisibility: .visible, presenting: replacing) { asked in
            Button(L("바꾸기", "Replace")) { pass(to: asked.session) }
            Button(L("취소", "Cancel"), role: .cancel) {}
        }
        .task {
            guard answer.question == nil, !answer.source.item.isEmpty else { return }
            searching = true
            answer.question = await link.question(before: answer.source.item, in: answer.source.session)
            searching = false
        }
        .task {
            guard box == nil else { return }
            await withTaskGroup(of: (String, Bool).self) { group in
                for session in sessions where session.hasTranscript && session.state != .asking {
                    group.addTask {
                        if case .none = await link.promptState(session.id) { return (session.id, false) }
                        return (session.id, true)
                    }
                }
                for await (session, takes) in group { self.takes[session] = takes }
            }
        }
    }

    // MARK: What

    private var parts: some View {
        HStack(spacing: 0) {
            part(.answer, L("답변만", "Answer"))
            part(.both, L("질문과 답변", "Question and answer"))
                .disabled(answer.question == nil)
                .opacity(answer.question == nil ? 0.4 : 1)
                .overlay { if searching { ProgressView().controlSize(.small) } }
            part(.picked, L("직접 선택", "Selection"))
        }
        .choiceTrack()
    }

    private func part(_ part: PassedAnswer.Part, _ name: String) -> some View {
        Button { withAnimation(.smooth(duration: 0.25)) { answer.part = part } } label: {
            Text(name)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, 6)
                .frame(maxWidth: .infinity)
                .frame(height: 34)
                .inkPill(answer.part == part)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(answer.part == part ? .isSelected : [])
    }

    private var preview: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                PassedSource(source: answer.source)
                Spacer(minLength: 8)
                Text(L("\(answer.length)자", "\(answer.length) characters")).supportText().monospacedDigit()
            }
            Hairline()
            if answer.part == .picked {
                SelectableText(text: answer.answer, picked: $answer.picked, tallest: 300)
            } else {
                ViewThatFits(in: .vertical) {
                    PassedText(answer: answer)
                    ScrollView { PassedText(answer: answer) }
                }
                .frame(maxHeight: 300)
            }
        }
        .padding(14)
        .tile()
    }

    // MARK: Where

    private var sessions: [MobileSession] { (link.status?.sessions ?? []).filter { $0.id != answer.source.session } }

    @ViewBuilder
    private var targets: some View {
        if !sessions.isEmpty {
            DesignSection(title: L("전달할 세션", "Pass to")) {
                VStack(spacing: 0) {
                    ForEach(Array(sessions.enumerated()), id: \.element.id) { index, session in
                        if index > 0 { Hairline().padding(.leading, 42) }
                        row(session)
                    }
                }
                .tile()
            }
        }
    }

    private func row(_ session: MobileSession) -> some View {
        let takes = !session.hasTranscript || session.state == .asking ? false : self.takes[session.id]
        let draft = link.draft(session.id)
        return Button {
            if draft.passed == nil { pass(to: session.id) } else { replacing = Replacing(session: session.id) }
        } label: {
            HStack(spacing: 10) {
                AgentMark(agent: session.agent, size: 18)
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.title ?? session.project).font(TextStep.title)
                    Text(detail(session, takes: takes)).supportText()
                }
                Spacer(minLength: 6)
                if !draft.text.isEmpty || draft.passed != nil {
                    Label(L("쓰던 글", "Draft"), systemImage: "pencil").font(TextStep.support).foregroundStyle(.secondary).fixedSize()
                }
                if takes == nil {
                    ProgressView().controlSize(.mini)
                } else if takes == true {
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }
            }
            .lineLimit(1)
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
            .opacity(takes == false ? 0.4 : 1)
        }
        .buttonStyle(.plain)
        .disabled(takes != true || answer.isBlank)
    }

    private func detail(_ session: MobileSession, takes: Bool?) -> String {
        if session.state == .asking { return L("응답 대기 중이라 보낼 수 없음", "Waiting for an answer") }
        if takes == false { return L("메시지를 보낼 수 없음", "Takes no messages") }
        let state = session.state == .working ? L("작업 중", "Working") : L("쉬는 중", "Idle")
        return [session.title == nil ? nil : session.project, state].compactMap { $0 }.joined(separator: ", ")
    }

    private func pass(to session: String) {
        link.pass(answer, to: session)
        done(session)
        dismiss()
    }
}

/// 글자 선택: the answer's text, to take a part of it.
struct SelectSheet: View {
    let text: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            SelectableText(text: text, picked: .constant(""), tallest: nil)
                .padding(.horizontal, 16)
                .background { ScreenWash() }
                .navigationTitle(L("글자 선택", "Select Text"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button { dismiss() } label: { Image(systemName: "xmark") }.accessibilityLabel(L("닫기", "Close"))
                    }
                }
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: - Pieces

private struct PassedSource: View {
    let source: PassedAnswer.Source

    var body: some View {
        HStack(spacing: 8) {
            AgentMark(agent: source.agent, size: 17)
            VStack(alignment: .leading, spacing: 1) {
                Text(source.title).font(TextStep.title)
                Text([source.agent.name, source.project, source.at?.formatted(date: .omitted, time: .shortened)]
                    .compactMap { $0 }.joined(separator: ", ")).supportText()
            }
        }
        .lineLimit(1)
    }
}

private struct PassedText: View {
    let answer: PassedAnswer

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if answer.part == .both, let question = answer.question {
                Text(question)
                    .font(.footnote.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.primary.opacity(0.07)))
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            MarkdownText(text: answer.answer, small: true)
        }
    }
}

/// Over the text in the message box, inside its glass.
struct PassedCard: View {
    let answer: PassedAnswer
    let open: () -> Void
    let remove: () -> Void

    private var title: String {
        let name = answer.source.title
        return switch answer.part {
        case .answer: L("\(name)의 답변", "Answer from \(name)")
        case .both: L("\(name)의 질문과 답변", "Question and answer from \(name)")
        case .picked: L("\(name)의 답변 일부", "Part of an answer from \(name)")
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            Button(action: open) {
                HStack(spacing: 8) {
                    Capsule().fill(Color.primary.opacity(0.35)).frame(width: 3)
                    AgentMark(agent: answer.source.agent, size: 16)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title).font(TextStep.toggle)
                        Text(answer.glance)
                            .font(TextStep.support)
                            .foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .accessibilityHint(L("참고 자료 확인", "Look at the reference"))
            Button(action: remove) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(Color.primary.opacity(0.4))
                    .frame(width: 36, height: 36)
                    .touchArea()
            }
            .accessibilityLabel(L("참고 자료 빼기", "Remove Reference"))
        }
        .buttonStyle(.plain)
        .padding(.vertical, 8)
        .padding(.leading, 8)
        .fixedSize(horizontal: false, vertical: true)
        .background(RoundedRectangle(cornerRadius: 15, style: .continuous).fill(Color.primary.opacity(0.06)))
        .padding([.horizontal, .top], 7)
    }
}

/// Where a dragged answer lands.
struct PassedSlot: View {
    let replaces: Bool

    var body: some View {
        Label(replaces ? L("참고 자료 바꾸기", "Replace reference") : L("참고 자료로 추가", "Add as reference"), systemImage: "plus")
            .font(TextStep.toggle)
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.4), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
            .padding([.horizontal, .top], 7)
    }
}

/// In the conversation, over the person's own words: folded until tapped.
struct PassedFold: View {
    let answer: PassedAnswer
    @State private var open = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        HStack(spacing: 0) {
            Spacer(minLength: 24)
            VStack(alignment: .leading, spacing: 10) {
                Button { withAnimation(.smooth(duration: 0.25)) { open.toggle() } } label: {
                    HStack(spacing: 8) {
                        AgentMark(agent: answer.source.agent, size: 15)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(answer.source.title).font(TextStep.toggle)
                            Text(L("참고 자료, \(answer.length)자", "Reference, \(answer.length) characters")).supportText()
                        }
                        .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(open ? 180 : 0))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if open { PassedText(answer: answer) }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .overlay(shape.strokeBorder(Color.primary.opacity(0.14), lineWidth: 1))
        }
    }
}

/// Text of its own to select from, with the system's handles and menu.
private struct SelectableText: UIViewRepresentable {
    let text: String
    @Binding var picked: String
    /// Past it the text scrolls; nil fills what there is.
    let tallest: CGFloat?

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.backgroundColor = .clear
        view.font = .preferredFont(forTextStyle: tallest == nil ? .body : .footnote)
        view.adjustsFontForContentSizeCategory = true
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.text = text
        view.delegate = context.coordinator
        if !picked.isEmpty {
            view.selectedRange = (text as NSString).range(of: picked)
            DispatchQueue.main.async { view.becomeFirstResponder() }
        }
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) { context.coordinator.parent = self }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let tallest, let width = proposal.width, width.isFinite else { return nil }
        return CGSize(width: width, height: min(tallest, uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height))
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: SelectableText

        init(_ parent: SelectableText) { self.parent = parent }

        func textViewDidChangeSelection(_ view: UITextView) {
            let new = (view.text as NSString).substring(with: view.selectedRange)
            // Tapping a session's row must not clear what was picked for it.
            if view.isFirstResponder, new != parent.picked { parent.picked = new }
        }
    }
}

// MARK: - Drag and drop

extension UTType {
    /// Only this app's own: text dragged in from elsewhere stays text for the box.
    static let passedAnswer = UTType(exportedAs: "com.clangerror.ClangNotchMobile.answer")
}

struct DragsAnswer: ViewModifier {
    let answer: PassedAnswer?
    let link: MacLink

    func body(content: Content) -> some View {
        if let answer {
            content.onDrag {
                link.dragged = answer
                let provider = NSItemProvider()
                provider.registerDataRepresentation(forTypeIdentifier: UTType.passedAnswer.identifier, visibility: .ownProcess) { done in
                    done(Data(), nil)
                    return nil
                }
                return provider
            } preview: {
                VStack(alignment: .leading, spacing: 8) {
                    PassedSource(source: answer.source)
                    Text(answer.glance).font(.footnote).lineLimit(4)
                }
                .padding(14)
                .frame(width: 290, alignment: .leading)
                .background(Color(.systemBackground))
            }
        } else {
            content
        }
    }
}

struct TakesAnswers: ViewModifier {
    let on: Bool
    let session: String
    let link: MacLink
    @Binding var targeted: Bool
    let take: (PassedAnswer) -> Void

    func body(content: Content) -> some View {
        content
            .overlay {
                if targeted {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.85), lineWidth: 2.5)
                        .allowsHitTesting(false)
                }
            }
            .animation(.smooth(duration: 0.2), value: targeted)
            .onDrop(of: [.passedAnswer], delegate: Landing(on: on, session: session, link: link, targeted: $targeted, take: take))
    }

    private struct Landing: DropDelegate {
        let on: Bool
        let session: String
        let link: MacLink
        @Binding var targeted: Bool
        let take: (PassedAnswer) -> Void

        private var answer: PassedAnswer? {
            guard on, let answer = link.dragged, answer.source.session != session else { return nil }
            return answer
        }

        func validateDrop(info: DropInfo) -> Bool { answer != nil }
        func dropEntered(info: DropInfo) { targeted = answer != nil }
        func dropExited(info: DropInfo) { targeted = false }
        func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: answer == nil ? .forbidden : .copy) }

        func performDrop(info: DropInfo) -> Bool {
            targeted = false
            guard let answer else { return false }
            take(answer)
            return true
        }
    }
}

/// A message takes one reference: a second asks first.
struct ReplacesPassed: ViewModifier {
    @Binding var asked: PassedAnswer?
    let replace: (PassedAnswer) -> Void

    static var title: String { L("이미 붙은 참고 자료를 바꿀까요?", "Replace the reference already there?") }

    func body(content: Content) -> some View {
        content.confirmationDialog(Self.title, isPresented: Binding { asked != nil } set: { if !$0 { asked = nil } },
                                   titleVisibility: .visible, presenting: asked) { answer in
            Button(L("바꾸기", "Replace")) { replace(answer) }
            Button(L("취소", "Cancel"), role: .cancel) {}
        }
    }
}
