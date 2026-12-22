import SwiftUI

/// What the 에이전트 tab opens over itself.
enum AgentsRoute: Hashable {
    case dashboard
    /// A session's conversation, by `MobileSession.id`.
    case conversation(String)
}

/// A session's conversation, asked of the Mac when it opens (`POST /transcript`): the person's
/// prompts as bubbles, the agent's words beside its mark, each run of tools folded into one
/// capsule. Scrolled to the top, it asks for the page before. A question the Mac can answer takes
/// a pick here (`POST /answer`).
struct TranscriptView: View {
    let link: MacLink
    let sessionID: String
    /// Set beside other conversations: it carries its own header then.
    var pane: Pane?
    /// An answer was passed to that session.
    let onPass: (String) -> Void
    let onWriting: (Bool) -> Void
    @State private var passing: Passing?
    @State private var passedTo: String?
    /// The text to select from.
    @State private var selecting: Selecting?
    /// A dragged answer is over this conversation.
    @State private var targeted = false
    @State private var replacing: PassedAnswer?
    @State private var items: [MobileTranscriptItem] = []
    @State private var before: Int?
    @State private var loaded = false
    @State private var failed = false
    @State private var loadingOlder = false
    /// The spinner above the oldest row shows.
    @State private var olderInView = false
    /// The end shows: new rows are followed. Off it, they come in without moving what is read.
    @State private var atEnd = true
    /// A finger or a fling moves the list (iOS 18 on).
    @State private var scrolling = false
    @State private var position: String?
    /// Counts the pages whose end is to be shown.
    @State private var endCue = 0
    private static let end = "end"
    @State private var openTools: Set<String> = []
    /// The question the session waits on, from the newest page, when the Mac can answer it.
    @State private var question: MobileQuestion?
    /// nil where the Mac takes no message for the session.
    @State private var prompt: MobilePromptState?
    /// What waits at the Mac for the running step to end.
    @State private var queue: MobileQueue?
    /// A waiting message on its way out of the queue, or being changed.
    @State private var acting: Set<String> = []
    /// Why nothing came of it, by waiting message.
    @State private var refusals: [String: String] = [:]
    /// Asked before a send that takes the whole queue along.
    @State private var whole: Whole?
    /// The place in the session the shown conversation reaches; a message goes to no later one.
    @State private var shownTarget: String?
    @FocusState private var writing: Bool
    @Environment(\.scenePhase) private var phase

    private struct Passing: Identifiable {
        let id = UUID()
        let answer: PassedAnswer
        /// The one in the message box, opened to change it.
        var inBox = false
    }

    private struct Selecting: Identifiable {
        let id: String
        let text: String
    }

    struct Pane {
        let close: () -> Void
    }

    private var session: MobileSession? { link.status?.sessions.first { $0.id == sessionID } }
    /// Opened from 기록 after it left the list.
    private var finish: MobileFinish? { link.activity?.finished?.first { $0.session == sessionID } }
    /// From the id itself ("<agent>:<id>"): the session can leave the list while it is open.
    private var agent: MobileAgent? {
        sessionID.split(separator: ":", maxSplits: 1).first.flatMap { MobileAgent(rawValue: String($0)) }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let pane { header(pane) }
            // The scroll view starts once the first page is in, so it opens at the bottom.
            if loaded {
                conversation
            } else if failed {
                Text(L("대화를 불러오지 못함.", "Couldn't get the conversation."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .modifier(PaneFrame(on: pane != nil))
        .toolbar {
            if pane == nil {
                ToolbarItem(placement: .principal) { title }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { Task { await loadNewest() } } label: { Image(systemName: "arrow.clockwise") }
                }
            }
        }
        .modifier(TakesAnswers(on: pane != nil && takesAnswer, session: sessionID, link: link, targeted: $targeted) { answer in
            if link.draft(sessionID).passed == nil { link.pass(answer, to: sessionID) } else { replacing = answer }
        })
        .modifier(ReplacesPassed(asked: $replacing) { link.pass($0, to: sessionID) })
        .sheet(item: $passing) {
            guard let session = passedTo else { return }
            passedTo = nil
            onPass(session)
        } content: { passing in
            PassSheet(link: link, answer: passing.answer, box: passing.inBox ? sessionID : nil) { passedTo = $0 }
        }
        .sheet(item: $selecting) { SelectSheet(text: $0.text) }
        .task(id: WritingCue(asked: link.writesNext == sessionID, ready: loaded && takesAnswer)) {
            guard link.writesNext == sessionID, loaded, takesAnswer else { return }
            // Once the page has slid in: a box still moving takes no keyboard.
            try? await Task.sleep(for: .seconds(0.6))
            guard !Task.isCancelled else { return }
            link.writesNext = nil
            writing = true
        }
        .onChange(of: writing) { onWriting(writing) }
        .task {
            await loadNewest()
            #if DEBUG
            if CommandLine.arguments.contains("-demoWriting") { writing = true }
            #endif
        }
        // The session asked, was answered or finished: the newest page again. The Mac can take its
        // question's hook seconds after the session shows it waiting (auto mode judges it first).
        .onChange(of: session?.state) { old, new in
            let asking = old == .asking || new == .asking
            Task {
                await loadNewest(showingEnd: asking || atEnd)
                for _ in 0..<10 where session?.state == .asking && question == nil {
                    try? await Task.sleep(for: .seconds(1.5))
                    await loadNewest()
                }
            }
        }
        // What is written during the work changes no state.
        .task(id: watch) {
            guard let watch else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: watch)
                guard !Task.isCancelled else { return }
                if loaded, !scrolling, !loadingOlder { await loadNewest(showingEnd: atEnd, ifNew: true) }
            }
        }
    }

    private struct WritingCue: Equatable {
        let asked: Bool
        let ready: Bool
    }

    /// Its message box shows.
    private var takesAnswer: Bool { prompt != nil && session?.state != .asking }

    private func passed(_ item: MobileTranscriptItem) -> PassedAnswer? {
        guard let agent = session?.agent ?? agent else { return nil }
        let title = session?.title ?? session?.project ?? finish?.title ?? agent.name
        return PassedAnswer(source: .init(agent: agent, title: title, project: session?.title == nil ? nil : session?.project, at: item.at,
                                          session: sessionID, item: item.id), answer: item.text)
    }

    private var watch: Duration? {
        guard phase == .active, let session else { return nil }
        return session.state == .working ? .seconds(3) : .seconds(10)
    }

    private var conversation: some View {
        let rows = Self.rows(Self.dropping(question, from: items))
        return ScrollViewReader { scroll in
            ScrollView {
                // Not a lazy one: opened at its end, it can stop where it has built no rows.
                VStack(alignment: .leading, spacing: 12) {
                    if before != nil {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .modifier(InView(shown: $olderInView))
                    }
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        view(row, after: index > 0 ? rows[index - 1] : nil, last: index == rows.count - 1)
                    }
                    if let question {
                        AnswerableQuestion(question: question) { picks in
                            guard await link.answer(sessionID, question: question.id, picks: picks) else { return false }
                            await link.refresh()
                            return true
                        }
                        .id(question.id)
                    }
                    waiting
                }
                .scrollTargetLayout()
                .padding(.top, 8)
                .tabPage()
                .background(alignment: .bottom) { Color.clear.frame(height: 80).modifier(InView(shown: $atEnd)) }
                .id(Self.end)
            }
            .defaultScrollAnchor(.bottom)
            .scrollPosition(id: $position)
            .modifier(ScrollMotion(moving: $scrolling))
            // By the reader, once the new rows are laid out: a scroll position counts neither the
            // message box nor the keyboard, and one still set would hold the old place.
            .task(id: endCue) {
                guard endCue > 0 else { return }
                try? await Task.sleep(for: .seconds(0.05))
                guard !Task.isCancelled else { return }
                scroll.scrollTo(Self.end, anchor: .bottom)
            }
            .scrollDismissesKeyboard(.interactively)
            .simultaneousGesture(TapGesture().onEnded { writing = false }, including: writing ? .all : .subviews)
            .confirmationDialog(whole?.title ?? "", isPresented: Binding { whole != nil } set: { if !$0 { whole = nil } },
                                titleVisibility: .visible, presenting: whole) { asked in
                Button(L("모두 바로 보내기", "Send All Now")) { sendWhole(asked) }
                Button(L("취소", "Cancel"), role: .cancel) {}
            } message: { _ in
                Text(L("Claude에서는 대기 중인 메시지를 한꺼번에 보냅니다.", "Claude sends every waiting message at once."))
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    if pane == nil { stateCapsule }
                    if let prompt, session?.state != .asking {
                        MessageBox(link: link, session: sessionID, prompt: prompt, targeted: targeted, writing: $writing) {
                            passing = Passing(answer: $0, inBox: true)
                        } send: {
                            send($0)
                        }
                        .padding(.bottom, pane == nil ? 0 : 6)
                    }
                }
            }
            // What blocks the Mac's prompt box shows in no session state: a draft there, an open menu.
            .task(id: readsPrompt) {
                guard readsPrompt else { return }
                while !Task.isCancelled {
                    await readPrompt()
                    try? await Task.sleep(for: .seconds(4))
                }
            }
            // Only once the list rests with the spinner in view: a page put in above while a fling
            // bounces at the top leaves the spinner in view, and the next would follow at once. Again
            // for each new place: a short page can leave the spinner in view.
            .task(id: OlderCue(before: before, inView: olderInView, scrolling: scrolling)) {
                guard before != nil, olderInView, !scrolling else { return }
                try? await Task.sleep(for: .seconds(0.3))
                guard !Task.isCancelled, olderInView, !scrolling else { return }
                await loadOlder()
            }
        }
    }

    // MARK: Messages

    private struct Whole {
        /// nil: only what waits.
        let text: String?
        let items: [MobileQueue.Item]

        var title: String {
            let count = items.count
            return text == nil
                ? L("대기 중인 메시지 \(count)개가 함께 전송됩니다.", "\(count) waiting messages will be sent together.")
                : L("대기 중인 메시지 \(count)개도 함께 전송됩니다.", count == 1 ? "1 waiting message goes along." : "\(count) waiting messages go along.")
        }
    }

    @ViewBuilder
    private var waiting: some View {
        ForEach(queue?.items ?? []) { item in
            MessageBubble(text: item.text, state: acting.contains(item.id) ? .sending : .waiting, note: refusals[item.id]) {
                if prompt?.waitsOnly != true {
                    Button(L("바로 보내기", "Send Now"), systemImage: "bolt.fill") { sendNow(item) }
                }
                if queue?.together == false {
                    Button(L("메시지 수정", "Edit Message"), systemImage: "pencil") {
                        link.edit(item, in: sessionID)
                        writing = true
                    }
                }
                copy(item.text)
                if queue?.together == false {
                    Button(L("전송 취소", "Cancel Sending"), systemImage: "xmark", role: .destructive) { act(.cancel, on: [item]) }
                }
            }
        }
        ForEach(link.draft(sessionID).outgoing) { message in
            MessageBubble(text: message.text, state: .init(message.state), note: MessageBubble<EmptyView>.note(message.state)) {
                if message.state != .sending, message.state != .taken {
                    Button(message.state == .unknown ? L("한 번 더 보내기", "Send Again") : L("다시 보내기", "Try Again"), systemImage: "arrow.clockwise") {
                        link.removeOutgoing(message.id, in: sessionID)
                        send(.init(text: message.text, delivery: prompt?.target == nil ? .queue : nil))
                    }
                    .disabled(prompt?.target == nil && prompt?.queue == nil)
                    // The box holds one answer: with two, one would be lost.
                    if link.draft(sessionID).passed == nil || PassedAnswer.parse(message.text) == nil {
                        Button(L("메시지 수정", "Edit Message"), systemImage: "pencil") {
                            link.removeOutgoing(message.id, in: sessionID)
                            link.takeBack(message.text, in: sessionID)
                            writing = true
                        }
                    }
                }
                copy(message.text)
                if message.state != .sending, message.state != .taken {
                    Button(L("삭제", "Delete"), systemImage: "trash", role: .destructive) { link.removeOutgoing(message.id, in: sessionID) }
                }
            }
        }
    }

    private func copy(_ text: String) -> some View {
        Button(L("복사", "Copy"), systemImage: "doc.on.doc") { UIPasteboard.general.string = text }
    }

    private func send(_ message: MessageBox.Message) {
        if let editing = link.draft(sessionID).editing {
            change(editing.item, to: message.text)
        } else if message.delivery == .now, let queue, queue.together, !queue.items.isEmpty {
            whole = Whole(text: message.text, items: queue.items)
        } else {
            deliver(message, along: [])
        }
    }

    private func deliver(_ message: MessageBox.Message, along: [String]) {
        guard let place = message.delivery == nil ? prompt?.target : prompt?.queue else { return }
        if link.draft(sessionID).message == message.text { link.clearBox(sessionID) }
        Task {
            endCue += 1
            await link.sendPrompt(message.text, to: sessionID, target: place, delivery: message.delivery, along: along, seen: shown(message.text))
            await link.refresh()
            await loadNewest()
        }
    }

    private func sendNow(_ item: MobileQueue.Item) {
        guard let queue else { return }
        if queue.together, queue.items.count > 1 {
            whole = Whole(text: nil, items: queue.items)
        } else {
            act(.now, on: [item])
        }
    }

    private func sendWhole(_ asked: Whole) {
        if let text = asked.text {
            deliver(.init(text: text, delivery: .now), along: asked.items.map(\.id))
        } else {
            act(.now, on: asked.items)
        }
    }

    private func act(_ action: MobileQueueRequest.Action, on items: [MobileQueue.Item]) {
        let ids = items.map(\.id)
        guard acting.isDisjoint(with: ids) else { return }
        acting.formUnion(ids)
        ids.forEach { refusals[$0] = nil }
        let seen = items.map { shown($0.text) }
        Task {
            let state = await link.act(action, on: ids, in: sessionID)
            await loadNewest(showingEnd: atEnd)
            acting.subtract(ids)
            guard state != .taken else { return }
            for (item, seen) in zip(items, seen) {
                if queue?.items.contains(where: { $0.id == item.id }) == true {
                    refusals[item.id] = MessageBubble<EmptyView>.note(state)
                } else if action == .now, shown(item.text) < seen {
                    link.addOutgoing(item.text, state, in: sessionID, seen: seen - 1)
                }
            }
        }
    }

    private func change(_ item: String, to text: String) {
        acting.insert(item)
        Task {
            let state = await link.act(.edit, on: [item], in: sessionID, text: text)
            if state == .taken { link.endEditing(sessionID) } else { link.editFailed(MessageBubble<EmptyView>.note(state) ?? "", in: sessionID) }
            await loadNewest(showingEnd: atEnd)
            acting.remove(item)
        }
    }

    /// How often the conversation and its queue show a text.
    private func shown(_ text: String) -> Int {
        items.count { $0.kind == .prompt && PromptDraft.same($0.text, text) } + (queue?.items ?? []).count { PromptDraft.same($0.text, text) }
    }

    /// While a message is being written, or the page came without a word on it.
    private var readsPrompt: Bool {
        phase == .active && (writing || !link.draft(sessionID).text.isEmpty || prompt == MobilePromptState())
    }

    private func readPrompt() async {
        let answer = await link.promptState(sessionID)
        guard !Task.isCancelled else { return }
        switch answer {
        case .failed: break
        case .none: prompt = nil
        case .state(let new):
            // Something happened there that isn't on screen: shown first.
            if let target = new.target, target != shownTarget { await loadNewest(showingEnd: atEnd) } else { prompt = new }
        }
    }

    private struct OlderCue: Equatable {
        let before: Int?
        let inView: Bool
        let scrolling: Bool
    }

    // MARK: Loading

    private func loadNewest(showingEnd: Bool = true, ifNew: Bool = false) async {
        guard let page = await link.transcript(sessionID, before: nil, ifNew: ifNew) else {
            failed = !loaded
            return
        }
        failed = false
        let first = !loaded
        // On to what is there: the earlier pages stay.
        if let start = page.items.first, let place = items.firstIndex(where: { $0.id == start.id }) {
            if place == 0 { before = page.before }
            items = items[..<place] + page.items
        } else {
            items = page.items
            before = page.before
            olderInView = false
        }
        question = page.question
        // An empty state: the Mac couldn't read the session in time.
        if page.prompt != MobilePromptState() || prompt == nil { prompt = page.prompt }
        if page.queue != nil || page.prompt != MobilePromptState() { queue = page.queue }
        link.settle(sessionID, shown: shown)
        if let target = page.prompt?.target { shownTarget = target }
        loaded = true
        if !first, showingEnd {
            position = nil
            endCue += 1
        }
    }

    /// A page can come back empty when the Mac stopped at what it reads per request: ask on.
    private func loadOlder() async {
        guard !loadingOlder, loaded else { return }
        loadingOlder = true
        defer { loadingOlder = false }
        let start = before
        var cursor = before
        var older: [MobileTranscriptItem] = []
        while let place = cursor, older.isEmpty {
            guard let page = await link.transcript(sessionID, before: place), page.before != place else { return }
            older = page.items
            cursor = page.before
        }
        // The newest page came anew meanwhile: this one belongs above the old list.
        guard before == start else { return }
        // Anchored at the bottom, the scroll view keeps what shows in place as the page goes in above.
        items = older + items
        before = cursor
    }

    // MARK: Rows

    private enum Row: Identifiable {
        case item(MobileTranscriptItem)
        case tools([MobileTranscriptItem])

        var id: String {
            switch self {
            case .item(let item): item.id
            case .tools(let tools): "tools." + (tools.last?.id ?? "")
            }
        }

        var at: Date? {
            switch self {
            case .item(let item): item.at
            case .tools(let tools): tools.first?.at
            }
        }
    }

    private static func rows(_ items: [MobileTranscriptItem]) -> [Row] {
        var rows: [Row] = []
        for item in items {
            if item.kind == .tool {
                if case .tools(let run) = rows.last {
                    rows[rows.count - 1] = .tools(run + [item])
                } else {
                    rows.append(.tools([item]))
                }
            } else {
                rows.append(.item(item))
            }
        }
        return rows
    }

    @ViewBuilder
    private func view(_ row: Row, after previous: Row?, last: Bool) -> some View {
        if let at = row.at, Self.startsAnew(at, after: previous?.at) {
            Text(at, format: Self.stamp(at))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity)
                .padding(.top, 4)
        }
        switch row {
        case .item(let item):
            switch item.kind {
            case .prompt:
                PromptBubble(item: item, link: link, session: sessionID)
            case .question:
                let waiting = last && session?.state == .asking
                QuestionTile(item: item, agent: agent ?? .claude, waiting: waiting)
            default:
                AnswerLine(item: item, agent: agent ?? .claude, marked: !Self.isAnswer(previous), link: link, session: sessionID,
                           passed: passed(item), drags: pane != nil && UIDevice.current.userInterfaceIdiom == .pad) {
                    passing = Passing(answer: $0)
                } select: {
                    selecting = Selecting(id: item.id, text: item.text)
                }
            }
        case .tools(let tools):
            // By any of its tools: a run grows at both ends.
            let ids = Set(tools.map(\.id)), open = !openTools.isDisjoint(with: ids)
            ToolRun(tools: tools, open: open) {
                withAnimation(.smooth(duration: 0.25)) {
                    if open { openTools.subtract(ids) } else { openTools.formUnion(ids) }
                }
            }
        }
    }

    /// The answerable question draws the transcript's own copy of it, wherever it sits: tools
    /// can follow a Codex question that waits in the background.
    private static func dropping(_ question: MobileQuestion?, from items: [MobileTranscriptItem]) -> [MobileTranscriptItem] {
        guard let question else { return items }
        let texts = Set(question.parts.map(\.text))
        return items.filter { $0.kind != .question || !texts.contains($0.text) }
    }

    private static func isAnswer(_ row: Row?) -> Bool {
        if case .item(let item) = row { return item.kind == .answer || item.kind == .question }
        return false
    }

    /// The first row, and one after a pause of 20 minutes, carry the time.
    private static func startsAnew(_ at: Date, after previous: Date?) -> Bool {
        guard let previous else { return true }
        return at.timeIntervalSince(previous) > 20 * 60
    }

    private static func stamp(_ at: Date) -> Date.FormatStyle {
        Calendar.current.isDateInToday(at) ? .dateTime.hour().minute() : .dateTime.month().day().hour().minute()
    }

    // MARK: Header and state

    private func header(_ pane: Pane) -> some View {
        HStack(spacing: 6) {
            if let agent = session?.agent ?? agent { AgentMark(agent: agent, size: 16) }
            Text(session?.title ?? session?.project ?? finish?.title ?? "")
                .font(TextStep.title)
                .lineLimit(1)
            Spacer(minLength: 4)
            if let session, session.state != .idle {
                HStack(spacing: 5) {
                    if session.state == .asking {
                        Image(systemName: "questionmark.circle")
                        Text(L("응답 대기", "Waiting"))
                    } else if let since = session.since {
                        Circle().fill(Color.primary.opacity(0.6)).frame(width: 7, height: 7)
                        Text(since, style: .timer).monospacedDigit()
                    }
                }
                .font(TextStep.toggle)
                .foregroundStyle(session.state == .asking ? StatePalette.waiting : Color.primary.opacity(0.8))
                .fixedSize()
            }
            Button(action: pane.close) {
                Image(systemName: "xmark")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L("이 세션 닫기", "Close This Session"))
        }
        .padding(.leading, 14)
        .frame(height: 44)
    }

    private var title: some View {
        VStack(spacing: 2) {
            HStack(spacing: 6) {
                if let agent { AgentMark(agent: agent, size: 16) }
                Text(session?.title ?? session?.project ?? finish?.title ?? "")
                    .font(TextStep.title)
                    .lineLimit(1)
            }
            if let session {
                let facts = [session.title != nil ? session.project : nil, session.model, session.environment, session.host]
                Text(facts.compactMap { $0 }.joined(separator: " · "))
                    .supportText()
                    .lineLimit(1)
            }
        }
    }

    @ViewBuilder
    private var stateCapsule: some View {
        if let session, session.state != .idle {
            let asking = session.state == .asking
            HStack(spacing: 7) {
                if asking {
                    Image(systemName: "questionmark.circle")
                } else {
                    Circle().fill(Color.primary.opacity(0.6)).frame(width: 8, height: 8)
                }
                Text(asking ? L("응답 대기", "Waiting") : L("작업 중", "Working"))
                if let since = session.since {
                    Text(since, style: .timer).monospacedDigit()
                }
            }
            .font(TextStep.body.weight(.semibold))
            .foregroundStyle(asking ? StatePalette.waiting : Color.primary)
            .fixedSize()
            .padding(.horizontal, 16)
            .frame(height: 42)
            .glassCapsule()
            .padding(.bottom, 6)
        }
    }
}

// MARK: - Pieces

private struct PaneFrame: ViewModifier {
    let on: Bool

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: on ? 20 : 0, style: .continuous)
        content
            // Down to its header alone over a keyboard, whatever the message box needs.
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
            .background { if on { Color.clear.tile() } }
            .clipShape(shape, style: FillStyle())
            .contentShape(shape)
    }
}

/// Pulling the box down puts the keyboard away, as pulling the conversation does.
private struct PullsDown: ViewModifier {
    var writing: FocusState<Bool>.Binding
    /// The text scrolls inside the box: a pull there reads its start.
    @State private var full = false

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: Bool.self) { $0.size.height > UIFont.preferredFont(forTextStyle: .body).lineHeight * 5.5 + 22 } action: { full = $0 }
            .simultaneousGesture(DragGesture(minimumDistance: 12).onChanged { drag in
                if !full, drag.translation.height > 24, drag.translation.height > abs(drag.translation.width) { writing.wrappedValue = false }
            }, including: writing.wrappedValue ? .all : .subviews)
    }
}

/// A message for the session. Only the button sends; Return is a new line. While the agent works a
/// tap puts it in the agent's queue, and a long press offers to send it into the work.
private struct MessageBox: View {
    struct Message {
        let text: String
        /// nil: a turn of its own.
        let delivery: MobilePromptRequest.Delivery?
    }

    let link: MacLink
    let session: String
    let prompt: MobilePromptState
    let targeted: Bool
    /// The session is listed as at rest.
    var writing: FocusState<Bool>.Binding
    let openPassed: (PassedAnswer) -> Void
    let send: (Message) -> Void

    private var draft: PromptDraft { link.draft(session) }
    private var blank: Bool { draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var fits: Bool { link.fits(draft.message, session: session) }
    private var offline: Bool { link.fetchError != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let line {
                Text(line.text)
                    .font(TextStep.support)
                    .foregroundStyle(line.waits ? StatePalette.waiting : Color.primary.opacity(0.6))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16)
            }
            if draft.editing != nil {
                HStack {
                    Text(L("대기 중인 메시지 수정", "Editing a waiting message"))
                    Spacer()
                    Button { link.endEditing(session) } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L("수정 취소", "Cancel Editing"))
                }
                .font(TextStep.support)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
            }
            VStack(spacing: 0) {
                if targeted {
                    PassedSlot(replaces: draft.passed != nil)
                } else if let passed = draft.passed {
                    PassedCard(answer: passed) { openPassed(passed) } remove: { link.pass(nil, to: session) }
                }
                HStack(alignment: .bottom, spacing: 4) {
                    TextField(draft.passed == nil ? L("메시지", "Message") : L("추가 지시", "Your request"), text: Binding { draft.text } set: { link.write($0, for: session) }, axis: .vertical)
                        .lineLimit(1...6)
                        .focused(writing)
                        .padding(.leading, 16)
                        .padding(.vertical, 11)
                    sendButton
                        .buttonStyle(.plain)
                        .disabled(!ready)
                        .accessibilityLabel(L("보내기", "Send"))
                        .padding(5)
                }
            }
            .glassRounded(22)
            .modifier(PullsDown(writing: writing))
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: 680)
        .padding(.bottom, 6)
    }

    @ViewBuilder
    private var sendButton: some View {
        let waits = prompt.target == nil && prompt.queue != nil && draft.editing == nil
        if waits, prompt.waitsOnly != true {
            Menu {
                Button { send(.init(text: draft.message, delivery: .now)) } label: {
                    Label(L("바로 보내기", "Send Now"), systemImage: "bolt.fill")
                    Text(L("하던 작업에 바로 전달", "Goes into the running work"))
                }
                Button { send(.init(text: draft.message, delivery: .queue)) } label: {
                    Label(L("대기열에 추가", "Add to Queue"), systemImage: "clock")
                    Text(L("현재 단계가 끝나면 전달", "Goes in once this step is done"))
                }
            } label: { arrow } primaryAction: { send(.init(text: draft.message, delivery: .queue)) }
        } else {
            Button { send(.init(text: draft.message, delivery: waits ? .queue : nil)) } label: { arrow }
        }
    }

    private var arrow: some View {
        Image(systemName: "arrow.up")
            .font(.body.weight(.bold))
            .foregroundStyle(Color(.systemBackground))
            .frame(width: 34, height: 34)
            .background(Circle().fill(Color.primary.opacity(ready ? 0.92 : 0.25)))
            .contentShape(Circle())
    }

    private var ready: Bool {
        !blank && fits && !draft.sending && !offline
            && (draft.editing != nil || prompt.queue != nil || prompt.target != nil && prompt.target != draft.spent)
    }

    private var line: (text: String, waits: Bool)? {
        if !fits {
            let over = draft.message.count - MobilePromptRequest.maxCharacters
            return (over > 0 ? L("\(over)자가 넘쳐 보낼 수 없음.", "\(over) characters too long to send.") : L("너무 길어서 보낼 수 없음.", "Too long to send."), true)
        }
        if let refusal = draft.refusal { return (refusal, true) }
        if offline { return (L("맥과 연결이 끊김.", "The Mac can't be reached."), false) }
        switch prompt.blocked.flatMap(MobilePromptState.Block.init(rawValue:)) {
        case .draft: return (L("맥 입력칸에 쓰던 글이 있음.", "The Mac's prompt box has unsent text."), false)
        case .covered: return (L("맥 세션에 다른 화면이 열려 있음.", "Another screen is open on the Mac."), false)
        case .stopped: return (L("맥 Codex 앱에서 중단한 대화. 앱에서 이어가야 보낼 수 있음.", "Stopped in the Codex app. Go on there to send again."), false)
        case .asking where !blank: return (L("맥에서 답을 기다리는 중.", "The session waits for an answer."), false)
        case .working where !blank && prompt.queue == nil: return (L("맥에서 아직 작업 중.", "Still working on the Mac."), false)
        case nil where !blank && prompt == MobilePromptState(): return (L("맥 세션 확인 중.", "Checking the session on the Mac."), false)
        default: return nil
        }
    }
}

/// The person's words in their bubble.
private struct BubbleShape: ViewModifier {
    var waiting = false
    @Environment(\.colorScheme) private var scheme
    static let shape = UnevenRoundedRectangle(topLeadingRadius: 20, bottomLeadingRadius: 20, bottomTrailingRadius: 6,
                                              topTrailingRadius: 20, style: .continuous)

    func body(content: Content) -> some View {
        content
            .font(.body.weight(.medium))
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(Self.shape.fill(scheme == .dark ? Color.white.opacity(waiting ? 0.05 : 0.12)
                                        : waiting ? Color.black.opacity(0.06) : Color.white.opacity(0.75)))
            .overlay(Self.shape.strokeBorder(Color.white.opacity(scheme == .dark ? 0.08 : waiting ? 0.3 : 0.9), lineWidth: 1))
    }
}

/// A message the conversation doesn't hold yet, with what became of it.
private struct MessageBubble<Actions: View>: View {
    let text: String
    let state: MessageState
    let note: String?
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack(alignment: .bottom, spacing: 7) {
                Spacer(minLength: 31)
                mark.frame(width: 18, height: 18).padding(.bottom, 10)
                let parsed = PassedAnswer.parse(text)
                VStack(alignment: .trailing, spacing: 6) {
                    if let parsed { PassedFold(answer: parsed.passed) }
                    Text(parsed?.words ?? text)
                        .foregroundStyle(state == .waiting ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                        .fixedSize(horizontal: false, vertical: true)
                        .modifier(BubbleShape(waiting: state == .waiting))
                        .contentShape(.contextMenuPreview, BubbleShape.shape)
                        .contextMenu { actions() }
                }
            }
            if let note {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(state == .failed ? Color.red : StatePalette.waiting)
                    .multilineTextAlignment(.trailing)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.trailing, 4)
            }
        }
        .animation(.smooth(duration: 0.35), value: state)
    }

    @ViewBuilder
    private var mark: some View {
        switch state {
        case .sending: ProgressView().controlSize(.mini).accessibilityLabel(L("보내는 중", "Sending"))
        case .waiting:
            Image(systemName: "clock").font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                .accessibilityLabel(L("대기 중", "Waiting"))
        case .failed: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red).accessibilityHidden(true)
        case .unknown: Image(systemName: "questionmark.circle.fill").foregroundStyle(StatePalette.waiting).accessibilityHidden(true)
        case .taken: Color.clear
        }
    }
}

private enum MessageState {
    case sending, waiting, taken, failed, unknown

    init(_ state: PromptDraft.Outgoing.State) {
        self = switch state {
        case .sending: .sending
        case .taken: .taken
        case .failed: .failed
        case .unknown: .unknown
        }
    }
}

extension MessageBubble where Actions == EmptyView {
    static func note(_ state: PromptDraft.Outgoing.State) -> String? {
        switch state {
        case .sending, .taken: nil
        case .unknown: L("전송 여부 확인 필요.", "Check whether it was sent.")
        case .failed(.part): L("일부만 맥 입력칸에 들어감. 맥에서 지운 뒤 다시 보내야 함.", "Only a part is in the Mac's prompt box. Clear it on the Mac, then send again.")
        case .failed(.typed): L("맥 입력칸에 들어갔지만 전송되지 않음. 맥에서 확인 필요.", "It's in the Mac's prompt box, not sent. Check on the Mac.")
        case .failed(.offline): L("맥에 연결할 수 없어 보내지 못함.", "Can't reach the Mac; not sent.")
        case .failed(.refused(let reason)): refusal(reason)
        }
    }

    private static func refusal(_ reason: String?) -> String {
        switch reason.flatMap(MobilePromptReply.Reason.init(rawValue:)) {
        case .changed: L("맥에서 대화가 더 진행돼 보내지 않음.", "Not sent: the conversation moved on at the Mac.")
        case .gone: L("대기 중인 메시지가 바뀌어 보내지 않음.", "Not sent: the waiting messages changed meanwhile.")
        case .command: L("명령어는 보낼 수 없음.", "Commands can't be sent.")
        case .mention: L("@파일로 끝나는 글은 보낼 수 없음.", "A message can't end with an @file.")
        case .backslash: L("\\로 끝나는 메시지는 보낼 수 없음.", "A message can't end with \\.")
        case .characters: L("보낼 수 없는 특수 문자가 있음.", "It has a character that can't be sent.")
        case .size: L("맥 터미널에 다 보이지 않을 만큼 길어 보내지 않음.", "Not sent: too long for the Mac's terminal to show whole.")
        case .draft: L("맥 입력칸에 쓰던 글이 있어 보내지 않음.", "Not sent: the Mac's prompt box has unsent text.")
        case .asking: L("맥에서 답을 기다리는 중이라 보내지 않음.", "Not sent: the session waits for an answer.")
        case .stopped: L("맥 Codex 앱에서 중단한 대화라 보내지 않음.", "Not sent: the conversation was stopped in the Codex app.")
        case .working, .busy: L("작업 중이라 보내지 않음.", "Not sent: the session is working.")
        default: L("지금은 보낼 수 없음.", "Can't be sent now.")
        }
    }
}

private struct PromptBubble: View {
    let item: MobileTranscriptItem
    let link: MacLink
    let session: String

    var body: some View {
        let parsed = PassedAnswer.parse(item.text)
        let words = parsed?.words ?? item.text
        // Files a passed answer names are not the person's.
        let images = (item.images ?? []).filter { parsed == nil || Self.names($0, in: words) }
        let videos = (item.videos ?? []).filter { parsed == nil || Self.names($0, in: words) }
        VStack(alignment: .trailing, spacing: 8) {
            if !images.isEmpty || !videos.isEmpty {
                MediaStrip(images: images, videos: videos, trailing: true, link: link, session: session)
                    .padding(.leading, 56)
            }
            if let parsed { PassedFold(answer: parsed.passed) }
            if !words.isEmpty {
                HStack {
                    Spacer(minLength: 56)
                    Text(words)
                        .textSelection(.enabled)
                        .modifier(BubbleShape())
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private static func names(_ file: String, in words: String) -> Bool {
        file.hasPrefix("#") || words.contains((file as NSString).lastPathComponent)
    }
}

private struct AnswerLine: View {
    let item: MobileTranscriptItem
    let agent: MobileAgent
    /// Only the first of the agent's lines in a row carries the mark.
    let marked: Bool
    let link: MacLink
    let session: String
    let passed: PassedAnswer?
    let drags: Bool
    let pass: (PassedAnswer) -> Void
    let select: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            AgentMark(agent: agent, size: 18)
                .opacity(marked ? 1 : 0)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 10) {
                if !item.text.isEmpty {
                    MarkdownText(text: item.text)
                        .contentShape(Rectangle())
                        .contentShape([.contextMenuPreview, .dragPreview], RoundedRectangle(cornerRadius: 16, style: .continuous).inset(by: -8))
                        .contextMenu {
                            if let passed {
                                Button(L("다른 세션으로 전달", "Pass to Another Session"), systemImage: "arrowshape.turn.up.right") { pass(passed) }
                            }
                            Button(L("글자 선택", "Select Text"), systemImage: "text.cursor", action: select)
                            Button(L("복사", "Copy"), systemImage: "doc.on.doc") { UIPasteboard.general.string = item.text }
                        }
                        .modifier(DragsAnswer(answer: drags ? passed : nil, link: link))
                }
                if item.images != nil || item.videos != nil {
                    MediaStrip(images: item.images ?? [], videos: item.videos ?? [], trailing: false, link: link, session: session)
                }
            }
        }
    }
}

/// Whether the view shows in the scroll view.
private struct InView: ViewModifier {
    @Binding var shown: Bool

    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content
                .onScrollVisibilityChange(threshold: 0.2) { shown = $0 }
                .onDisappear { shown = false }
        } else {
            content
                .onGeometryChange(for: Bool.self) { view in
                    view.bounds(of: .scrollView)?.intersects(CGRect(origin: .zero, size: view.size)) ?? false
                } action: { shown = $0 }
                .onDisappear { shown = false }
        }
    }
}

private struct ScrollMotion: ViewModifier {
    @Binding var moving: Bool

    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content.onScrollPhaseChange { _, phase in moving = phase.isScrolling }
        } else {
            content
        }
    }
}

private struct ToolRun: View {
    let tools: [MobileTranscriptItem]
    let open: Bool
    let toggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: toggle) {
                HStack(spacing: 6) {
                    Image(systemName: "terminal").font(.caption.weight(.semibold))
                    Text(L("도구 \(tools.count)개", "\(tools.count) tools"))
                    Text(Self.names(tools))
                        .foregroundStyle(.secondary)
                        .fontWeight(.regular)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(open ? 180 : 0))
                }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.primary)
                .padding(.horizontal, 12)
                .frame(height: 30)
                .glassCapsule()
            }
            .buttonStyle(.plain)
            if open {
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(tools) { tool in
                        HStack(spacing: 7) {
                            Image(systemName: Self.symbol(tool.text))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(width: 16)
                            Text(tool.text).font(.footnote.weight(.semibold))
                            if let detail = tool.detail {
                                Text(detail)
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .lineLimit(1)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .tile(cornerRadius: 16)
            }
        }
        .padding(.leading, 28)
    }

    private static func names(_ tools: [MobileTranscriptItem]) -> String {
        var seen = Set<String>()
        return tools.map(\.text).filter { seen.insert($0).inserted }.joined(separator: ", ")
    }

    private static func symbol(_ name: String) -> String {
        switch name.lowercased() {
        case "bash", "exec", "exec_command", "shell", "run_command", "monitor": "terminal"
        case "read", "view_file", "read_file", "view_image": "doc.text"
        case "edit", "write", "multiedit", "apply_patch", "write_to_file", "replace_file_content", "notebookedit": "pencil"
        case "grep", "glob", "grep_search", "find_by_name", "list_dir", "websearch", "search_web": "magnifyingglass"
        case "agent", "task", "spawn_agent": "person.2"
        case "webfetch", "read_url_content": "globe"
        default: "wrench.and.screwdriver"
        }
    }
}

private struct QuestionTile: View {
    let item: MobileTranscriptItem
    let agent: MobileAgent
    /// The session waits on it now.
    let waiting: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Color.clear.frame(width: 18, height: 1)
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "questionmark.circle")
                    Text(item.text)
                }
                .font(TextStep.title)
                .foregroundStyle(waiting ? StatePalette.waiting : Color.primary)
                ForEach(Array((item.options ?? []).enumerated()), id: \.offset) { index, option in
                    HStack(spacing: 8) {
                        Text("\(index + 1)")
                            .font(.caption2.weight(.bold))
                            .frame(width: 18, height: 18)
                            .background(Circle().fill(Color.primary.opacity(0.1)))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(option.label).font(TextStep.body.weight(.semibold))
                            if let detail = option.detail {
                                Text(detail).supportText()
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.14), lineWidth: 1))
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .tile(cornerRadius: 18)
            .overlay {
                if waiting {
                    RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(StatePalette.waiting.opacity(0.85), lineWidth: 1.5)
                }
            }
        }
    }
}

/// The question the session waits on, under the conversation.
private struct AnswerableQuestion: View {
    let question: MobileQuestion
    let send: ([[String]]) async -> Bool
    @State private var sent = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Color.clear.frame(width: 18, height: 1)
            QuestionPicker(question: question, accent: StatePalette.waiting, sent: $sent, send: send)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .tile(cornerRadius: 18)
                .overlay {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(StatePalette.waiting.opacity(sent ? 0.3 : 0.85), lineWidth: 1.5)
                }
        }
    }
}

/// An answer's Markdown: `Text` reads inline marks only, so fenced code, tables, lists and
/// headings are laid out here.
struct MarkdownText: View {
    let text: String
    /// At the footnote step, as in a preview.
    var small = false

    private enum Block {
        case text([String])
        /// Code: one font, scrolled sideways rather than wrapped.
        case fixed(String)
        case table(Table)
    }

    /// A phone is too narrow for columns: each row is drawn as a card, its first cell the title.
    private struct Table {
        var columns: [String]
        var rows: [[String]]

        /// Nil when the lines lack the `|---|` line under the header.
        init?(_ lines: [String]) {
            guard lines.count >= 3,
                  Self.cells(lines[1]).allSatisfy({ !$0.isEmpty && $0.allSatisfy(":-".contains) }) else { return nil }
            let columns = Self.cells(lines[0])
            self.columns = columns
            rows = lines.dropFirst(2).map { line in
                let cells = Self.cells(line)
                return columns.indices.map { $0 < cells.count ? cells[$0] : "" }
            }
        }

        private static func cells(_ line: String) -> [String] {
            var line = Substring(line)
            if line.hasPrefix("|") { line = line.dropFirst() }
            if line.hasSuffix("|") { line = line.dropLast() }
            return line.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(Self.blocks(text).enumerated()), id: \.offset) { _, block in
                switch block {
                case .text(let lines):
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { _, raw in
                            // Pressed for room, a stack cuts a line short instead of wrapping it.
                            line(raw).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                case .fixed(let code):
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(code)
                            .font(.system(.footnote, design: .monospaced))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                    }
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.07)))
                case .table(let table):
                    cards(table)
                }
            }
        }
        .font(small ? .footnote : .body)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func cards(_ table: Table) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(table.rows.enumerated()), id: \.offset) { index, row in
                if index > 0 { Hairline() }
                VStack(alignment: .leading, spacing: 4) {
                    inline(row[0]).font(.subheadline.weight(.semibold))
                    ForEach(Array(table.columns.indices.dropFirst()), id: \.self) { column in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            inline(table.columns[column]).font(.footnote).foregroundStyle(.secondary).fixedSize()
                            Spacer(minLength: 0)
                            inline(row[column]).font(.subheadline).multilineTextAlignment(.trailing)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
            }
        }
        .background(shape.fill(Color.primary.opacity(0.05)))
        .overlay(shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 1))
    }

    private static func blocks(_ text: String) -> [Block] {
        var blocks: [Block] = []
        var lines: [String] = []
        var code: [String]?
        var table: [String] = []
        func flushText() { if !lines.isEmpty { blocks.append(.text(lines)); lines = [] } }
        func flushTable() {
            guard !table.isEmpty else { return }
            blocks.append(Table(table).map(Block.table) ?? .fixed(table.joined(separator: "\n")))
            table = []
        }
        for raw in text.components(separatedBy: "\n") {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if let open = code {
                    blocks.append(.fixed(open.joined(separator: "\n")))
                    code = nil
                } else {
                    flushText()
                    flushTable()
                    code = []
                }
            } else if code != nil {
                code?.append(raw)
            } else if trimmed.hasPrefix("|") {
                flushText()
                table.append(trimmed)
            } else {
                flushTable()
                if trimmed.isEmpty { flushText() } else { lines.append(raw) }
            }
        }
        if let open = code { blocks.append(.fixed(open.joined(separator: "\n"))) }
        flushTable()
        flushText()
        return blocks
    }

    @ViewBuilder
    private func line(_ raw: String) -> some View {
        let indent = CGFloat(raw.prefix { $0 == " " }.count / 2) * 14
        let line = raw.trimmingCharacters(in: .whitespaces)
        if ["- ", "* ", "+ "].contains(where: { line.hasPrefix($0) }) {
            let rest = String(line.dropFirst(2))
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text("•")
                inline(rest)
            }
            .padding(.leading, indent)
        } else if line.hasPrefix("#") {
            inline(String(line.drop { $0 == "#" }).trimmingCharacters(in: .whitespaces)).fontWeight(.bold)
        } else if line.hasPrefix(">") {
            inline(String(line.dropFirst()).trimmingCharacters(in: .whitespaces))
                .foregroundStyle(.secondary)
                .padding(.leading, 10)
                .overlay(alignment: .leading) { Capsule().fill(Color.primary.opacity(0.2)).frame(width: 3) }
        } else {
            inline(line).padding(.leading, indent)
        }
    }

    /// Inline code a size down on a faint fill, as the draft's.
    private func inline(_ text: String) -> Text {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        var styled = (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
        for run in styled.runs where run.inlinePresentationIntent?.contains(.code) == true {
            styled[run.range].font = .system(small ? .caption : .subheadline, design: .monospaced)
            styled[run.range].backgroundColor = Color.primary.opacity(0.09)
        }
        return Text(styled)
    }
}
