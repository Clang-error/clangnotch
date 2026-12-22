import SwiftUI

struct TranscriptRoute: Hashable {
    let session: String
}

/// A session's conversation, asked of the Mac when it opens (`POST /transcript`): the person's
/// prompts as bubbles, the agent's words beside its mark, each run of tools folded into one
/// capsule. Scrolled to the top, it asks for the page before. A question the Mac can answer takes
/// a pick here (`POST /answer`).
struct TranscriptView: View {
    let link: MacLink
    let sessionID: String
    @Environment(\.hidesTabBar) private var hidesTabBar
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
    /// The place in the session the shown conversation reaches; a message goes to no later one.
    @State private var shownTarget: String?
    @FocusState private var writing: Bool
    @Environment(\.scenePhase) private var phase

    private var session: MobileSession? { link.status?.sessions.first { $0.id == sessionID } }
    /// Opened from 기록 after it left the list.
    private var finish: MobileFinish? { link.activity?.finished?.first { $0.session == sessionID } }
    /// From the id itself ("<agent>:<id>"): the session can leave the list while it is open.
    private var agent: MobileAgent? {
        sessionID.split(separator: ":", maxSplits: 1).first.flatMap { MobileAgent(rawValue: String($0)) }
    }

    var body: some View {
        Group {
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
        .background { ScreenWash() }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) { title }
            ToolbarItem(placement: .topBarTrailing) {
                Button { Task { await loadNewest() } } label: { Image(systemName: "arrow.clockwise") }
            }
        }
        .toolbar(.hidden, for: .tabBar)
        .onAppear { hidesTabBar.wrappedValue = true }
        .onDisappear { hidesTabBar.wrappedValue = false }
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
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    stateCapsule
                    if let prompt, session != nil, session?.state != .asking {
                        MessageBox(link: link, session: sessionID, prompt: prompt, resting: session?.state == .idle, writing: $writing) { target in
                            await link.sendPrompt(sessionID, target: target)
                            await link.refresh()
                            await loadNewest()
                        }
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
        prompt = page.prompt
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
                AnswerLine(item: item, agent: agent ?? .claude, marked: !Self.isAnswer(previous), link: link, session: sessionID)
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
                Text(asking ? L("답 대기", "Waiting") : L("작업 중", "Working"))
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

/// A message for the session's next turn. Only the button sends; Return is a new line. The text
/// stays until the Mac says it went in.
private struct MessageBox: View {
    let link: MacLink
    let session: String
    let prompt: MobilePromptState
    /// The session is listed as at rest.
    let resting: Bool
    var writing: FocusState<Bool>.Binding
    let send: (String) async -> Void

    private var draft: PromptDraft { link.draft(session) }
    private var blank: Bool { draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var fits: Bool { MacLink.fits(draft.text, session: session) }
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
            HStack(alignment: .bottom, spacing: 4) {
                TextField(L("메시지", "Message"), text: Binding { draft.text } set: { link.write($0, for: session) }, axis: .vertical)
                    .lineLimit(1...6)
                    .focused(writing)
                    .padding(.leading, 16)
                    .padding(.vertical, 11)
                Button {
                    guard let target = prompt.target else { return }
                    Task { await send(target) }
                } label: {
                    Group {
                        if draft.sending {
                            ProgressView().tint(Color(.systemBackground))
                        } else {
                            Image(systemName: "arrow.up").font(.body.weight(.bold))
                        }
                    }
                    .foregroundStyle(Color(.systemBackground))
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Color.primary.opacity(ready || draft.sending ? 0.92 : 0.25)))
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .disabled(!ready)
                .accessibilityLabel(L("보내기", "Send"))
                .padding(5)
            }
            .glassRounded(22)
        }
        .padding(.horizontal, 16)
        .frame(maxWidth: 680)
        .padding(.bottom, 6)
    }

    private var ready: Bool { prompt.target != nil && prompt.target != draft.spent && !blank && fits && !draft.sending && !offline }

    private var line: (text: String, waits: Bool)? {
        if !fits { return (L("너무 길어서 보낼 수 없음.", "Too long to send."), true) }
        switch draft.note {
        case .unknown: return (L("전송 여부를 확인할 수 없어요. 대화를 확인해 주세요.", "Couldn't confirm it was sent. Check the conversation."), true)
        case .typed: return (L("맥 입력칸에 들어갔지만 전송되지 않음. 맥에서 확인 필요.", "It's in the Mac's prompt box, not sent. Check on the Mac."), true)
        case .moved: return (L("대화가 더 진행됨. 이미 들어갔는지 확인 필요.", "The conversation moved on. Check whether it's already in."), true)
        case .merged: return (L("맥에서 먼저 시작된 작업에 함께 들어감.", "Added to work the Mac had just started."), false)
        case .offline: return (L("맥에 연결할 수 없어 보내지 못함.", "Can't reach the Mac; not sent."), true)
        case .refused(let reason): return (Self.refusal(reason), true)
        case nil: break
        }
        if offline { return (L("맥과 연결이 끊김.", "The Mac can't be reached."), false) }
        switch prompt.blocked.flatMap(MobilePromptState.Block.init(rawValue:)) {
        case .draft: return (L("맥 입력칸에 쓰던 글이 있음.", "The Mac's prompt box has unsent text."), false)
        case .covered: return (L("맥 세션에 다른 화면이 열려 있음.", "Another screen is open on the Mac."), false)
        case .working where resting && !blank: return (L("맥에서 아직 작업 중.", "Still working on the Mac."), false)
        default: return nil
        }
    }

    private static func refusal(_ reason: String?) -> String {
        switch reason.flatMap(MobilePromptReply.Reason.init(rawValue:)) {
        case .changed: L("맥에서 대화가 더 진행돼 보내지 않음.", "Not sent: the conversation moved on at the Mac.")
        case .command: L("명령어는 보낼 수 없음.", "Commands can't be sent.")
        case .mention: L("@파일로 끝나는 글은 보낼 수 없음.", "A message can't end with an @file.")
        case .backslash: L("\\로 끝나는 메시지는 보낼 수 없음.", "A message can't end with \\.")
        case .characters: L("탭이나 제어 문자가 있어 보낼 수 없음.", "Tabs and special characters can't be sent.")
        case .size: L("맥 터미널에 다 보이지 않을 만큼 길어 보내지 않음.", "Not sent: too long for the Mac's terminal to show whole.")
        case .draft: L("맥 입력칸에 쓰던 글이 있어 보내지 않음.", "Not sent: the Mac's prompt box has unsent text.")
        case .working, .asking, .busy: L("작업 중이라 보내지 않음.", "Not sent: the session is working.")
        default: L("지금은 보낼 수 없음.", "Can't be sent now.")
        }
    }
}

private struct PromptBubble: View {
    let item: MobileTranscriptItem
    let link: MacLink
    let session: String
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius: 20, bottomLeadingRadius: 20, bottomTrailingRadius: 6,
                                           topTrailingRadius: 20, style: .continuous)
        VStack(alignment: .trailing, spacing: 8) {
            if item.images != nil || item.videos != nil {
                MediaStrip(images: item.images ?? [], videos: item.videos ?? [], trailing: true, link: link, session: session)
                    .padding(.leading, 56)
            }
            if !item.text.isEmpty {
                HStack {
                    Spacer(minLength: 56)
                    Text(item.text)
                        .font(.body.weight(.medium))
                        .textSelection(.enabled)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(shape.fill(scheme == .dark ? Color.white.opacity(0.12) : Color.white.opacity(0.75)))
                        .overlay(shape.strokeBorder(scheme == .dark ? Color.white.opacity(0.08) : Color.white.opacity(0.9), lineWidth: 1))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

private struct AnswerLine: View {
    let item: MobileTranscriptItem
    let agent: MobileAgent
    /// Only the first of the agent's lines in a row carries the mark.
    let marked: Bool
    let link: MacLink
    let session: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            AgentMark(agent: agent, size: 18)
                .opacity(marked ? 1 : 0)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 10) {
                if !item.text.isEmpty { MarkdownText(text: item.text) }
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
private struct MarkdownText: View {
    let text: String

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
                        ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                            // Pressed for room, a stack cuts a line short instead of wrapping it.
                            Self.line(line).fixedSize(horizontal: false, vertical: true)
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
                    Self.cards(table)
                }
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private static func cards(_ table: Table) -> some View {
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
    private static func line(_ raw: String) -> some View {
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
    private static func inline(_ text: String) -> Text {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        var styled = (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
        for run in styled.runs where run.inlinePresentationIntent?.contains(.code) == true {
            styled[run.range].font = .system(.subheadline, design: .monospaced)
            styled[run.range].backgroundColor = Color.primary.opacity(0.09)
        }
        return Text(styled)
    }
}
