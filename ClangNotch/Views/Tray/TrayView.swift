import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// 트레이: the files on the left, the scripts in the middle, and while one is open, a script's
/// output, first-run check or options on the right (the notch widens for it).
struct TrayView: View {
    @ObservedObject var manager: TrayManager
    @Environment(\.notchTabCompact) private var compact
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dropTargeted = false

    var body: some View {
        HStack(spacing: 10) {
            if manager.pane == nil || !compact {
                let wide = manager.pane == nil && !compact
                TrayFileGrid(manager: manager, dropTargeted: dropTargeted, columns: wide ? 3 : 2)
                    .frame(width: wide ? 290 : 214)
            }
            TrayScriptList(manager: manager)
                .frame(width: manager.pane == nil ? nil : (compact ? 260 : 300))
            if let pane = manager.pane {
                TrayPaneView(manager: manager, pane: pane)
                    .transition(.opacity)
            }
        }
        // The notch resizes with this spring as the column comes and goes; the files and the list
        // move with it instead of jumping to their new places first.
        .animation(reduceMotion ? nil : notchOpenSpring, value: manager.pane == nil)
        .padding(.horizontal, 1)
        .padding(.top, 4)
        .padding(.bottom, compact ? 8 : 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
            Self.load(providers) { manager.add($0, pick: true) }
            return true
        }
        .onAppear { manager.setVisible(true) }
        .onDisappear { manager.setVisible(false) }
    }

    static func load(_ providers: [NSItemProvider], into add: @escaping @MainActor ([URL]) -> Void) {
        for provider in providers {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url, url.isFileURL else { return }
                DispatchQueue.main.async { MainActor.assumeIsolated { add([url]) } }
            }
        }
    }
}

// MARK: - Files

private struct TrayFileGrid: View {
    @ObservedObject var manager: TrayManager
    let dropTargeted: Bool
    let columns: Int

    var body: some View {
        VStack(spacing: 0) {
            NotchTileHeader(title: L("트레이", "Tray"), detail: manager.files.isEmpty ? nil : "\(manager.files.count)") {
                if !manager.files.isEmpty {
                    Button { withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { manager.clear() } } label: {
                        Text(L("비우기", "Clear"))
                            .font(.system(size: 10.5))
                            .foregroundColor(NotchPalette.ink.opacity(0.5))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.trailing, 7)
                }
            }
            .padding(.top, 7)
            .padding(.bottom, 4)
            Rectangle().fill(NotchPalette.ink.opacity(0.1)).frame(height: 0.5)
            if manager.files.isEmpty {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(NotchPalette.ink.opacity(0.18), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    .overlay {
                        Image(systemName: "tray.and.arrow.down")
                            .font(.system(size: 20, weight: .light))
                            .foregroundColor(NotchPalette.ink.opacity(0.35))
                    }
                    .padding(8)
            } else {
                ScrollView(.vertical) {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: columns), spacing: 6) {
                        ForEach(manager.files, id: \.self) { url in
                            TrayFileCell(url: url, picked: manager.picked.contains(url.path), manager: manager)
                        }
                    }
                    .padding(6)
                    .animation(.spring(response: 0.3, dampingFraction: 0.85), value: manager.files)
                }
                .scrollIndicators(.never)
                .notchTabScroll()
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .overlay { if dropTargeted { TrayDropHighlight() } }
        .notchTile()
    }
}

private struct TrayFileCell: View {
    let url: URL
    let picked: Bool
    let manager: TrayManager
    @State private var hovering = false

    var body: some View {
        Button { manager.togglePicked(url) } label: {
            VStack(spacing: 5) {
                Image(nsImage: manager.icon(for: url))
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 40, height: 40)
                Text(url.lastPathComponent)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(NotchPalette.ink.opacity(0.86))
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .multilineTextAlignment(.center)
                    .frame(height: 28, alignment: .top)
            }
            .padding(.top, 10)
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity)
            .background(picked ? NotchPalette.ink.opacity(0.13) : NotchPalette.ink.opacity(hovering ? 0.06 : 0),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(NotchPressButtonStyle())
        .overlay(alignment: .topTrailing) {
            if picked {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 13))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(NotchPalette.inkInverse, NotchPalette.ink.opacity(0.92))
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .topLeading) {
            if hovering {
                Button { withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) { manager.remove(url) } } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundColor(NotchPalette.ink.opacity(0.8))
                        .frame(width: 16, height: 16)
                        .background(Circle().fill(NotchPalette.ink.opacity(0.16)))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .padding(5)
                .help(L("트레이에서 빼기", "Remove from tray"))
            }
        }
        .onHover { hovering = $0 }
        .onDrag { NSItemProvider(contentsOf: url) ?? NSItemProvider() }
        .contextMenu {
            Button(L("Finder에서 보기", "Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            Button(L("트레이에서 빼기", "Remove from tray")) { manager.remove(url) }
        }
    }
}

private struct TrayDropHighlight: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(NotchPalette.ink.opacity(0.08))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(NotchPalette.ink.opacity(0.7), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
            .overlay(alignment: .bottom) {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.down").font(.system(size: 10.5, weight: .semibold))
                    Text(L("놓기", "Drop")).font(.system(size: 11.5, weight: .semibold))
                }
                .foregroundColor(NotchChoiceStyle.pickedText)
                .padding(.horizontal, 12)
                .frame(height: 26)
                .background(Capsule().fill(NotchChoiceStyle.picked))
                .padding(.bottom, 10)
            }
            .allowsHitTesting(false)
    }
}

// MARK: - Scripts

private struct TrayScriptList: View {
    @ObservedObject var manager: TrayManager
    @State private var query = ""

    private var searching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            NotchTileHeader(title: L("스크립트", "Scripts"), detail: manager.scripts.isEmpty ? nil : "\(manager.scripts.count)") {
                EmptyView()
            }
            .padding(.top, 7)
            .padding(.bottom, 4)
            if manager.folders.isEmpty {
                Spacer(minLength: 0)
                Button { manager.addFolder() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "folder.badge.plus").font(.system(size: 11, weight: .semibold))
                        Text(L("스크립트 폴더 고르기", "Choose scripts folder")).font(.system(size: 11.5, weight: .semibold))
                    }
                    .padding(.horizontal, 16)
                    .frame(height: 30)
                    .notchActionPill(prominent: false)
                }
                .buttonStyle(NotchPressButtonStyle())
                Spacer(minLength: 0)
            } else {
                Rectangle().fill(NotchPalette.ink.opacity(0.1)).frame(height: 0.5)
                TrayFolderChips(manager: manager, dimmed: searching)
                    .padding(.horizontal, 8)
                    .padding(.top, 8)
                ScrollViewReader { reader in
                    TraySearchField(query: $query, onStep: { step in
                        guard let id = select(step) else { return }
                        withAnimation(.easeOut(duration: 0.15)) { reader.scrollTo(id) }
                    }, onSubmit: {
                        guard let id = manager.selected, listed.contains(where: { $0.id == id }) else { return }
                        NotificationCenter.default.post(name: .trayEditArguments, object: nil, userInfo: ["id": id])
                    })
                    .padding(.horizontal, 8)
                    .padding(.top, 6)
                    .padding(.bottom, 2)
                    ScrollView(.vertical) {
                        VStack(spacing: 3) {
                            ForEach(listed) { script in
                                TrayScriptRow(manager: manager, script: script, run: manager.runs[script.id],
                                              selected: manager.selected == script.id,
                                              showsFolder: searching && manager.folders.count > 1)
                                    .id(script.id)
                            }
                        }
                        .padding(5)
                    }
                    .scrollIndicators(.never)
                    .notchTabScroll()
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .notchTile()
    }

    private var listed: [TrayScript] { searching ? manager.scripts(matching: query) : manager.shownScripts + manager.strayRuns }

    /// The row `step` away from the selected one, its code shown as a click would; the first or last with none.
    private func select(_ step: Int) -> TrayScript.ID? {
        let scripts = listed
        guard !scripts.isEmpty else { return nil }
        let index = scripts.firstIndex { $0.id == manager.selected }
            .map { min(max($0 + step, 0), scripts.count - 1) } ?? (step > 0 ? 0 : scripts.count - 1)
        let id = scripts[index].id
        guard id != manager.selected || manager.pane != .code(id) else { return id }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
            manager.selected = id
            manager.pane = .code(id)
        }
        return id
    }
}

/// One chip per scripts folder, the shown one filled; "+" adds folders.
private struct TrayFolderChips: View {
    @ObservedObject var manager: TrayManager
    /// While a search lists every folder, no chip is the list.
    let dimmed: Bool

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 5) {
                let shown = manager.shownFolder ?? manager.folders.first?.path
                ForEach(manager.folders, id: \.path) { folder in
                    TrayOptionChip(title: (folder.path as NSString).abbreviatingWithTildeInPath,
                                   picked: !dimmed && folder.path == shown) {
                        manager.showFolder(folder)
                    }
                    .help(folder.path)
                    .contextMenu {
                        Button(L("Finder에서 보기", "Show in Finder")) { NSWorkspace.shared.open(folder) }
                        Button(L("목록에서 빼기", "Remove from list")) { manager.removeFolder(folder) }
                    }
                }
                TrayOptionChip(title: "+", picked: false) { manager.addFolder() }
                    .help(L("스크립트 폴더 추가", "Add scripts folder"))
            }
        }
        .scrollIndicators(.never)
    }
}

extension Notification.Name {
    /// userInfo["id"]: the script whose arguments field takes the keyboard.
    static let trayEditArguments = Notification.Name("trayEditArguments")
}

/// Narrows the list to the names holding the text, across every folder. Esc clears it, ⌘F opens it,
/// ↑ and ↓ move through the list, Return goes on to the picked script's arguments.
private struct TraySearchField: View {
    @Binding var query: String
    let onStep: (Int) -> Void
    let onSubmit: () -> Void
    @Environment(\.notchTyping) private var notchTyping
    @State private var typingID = UUID()
    @State private var editing = false
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundColor(NotchPalette.ink.opacity(0.4))
            Group {
                if editing {
                    TextField(L("찾기", "Find"), text: $query)
                        .textFieldStyle(.plain)
                        .focused($focused)
                        .onSubmit {
                            stopEditing()
                            onSubmit()
                        }
                        .onExitCommand {
                            query = ""
                            stopEditing()
                        }
                        .onChange(of: focused) { _, now in if !now, editing { stopEditing() } }
                        .onKeyPress(.upArrow) { onStep(-1); return .handled }
                        .onKeyPress(.downArrow) { onStep(1); return .handled }
                } else {
                    Text(query.isEmpty ? L("찾기", "Find") : query)
                        .foregroundColor(NotchPalette.ink.opacity(query.isEmpty ? 0.35 : 0.9))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .font(.system(size: 11))
            .foregroundColor(NotchPalette.ink.opacity(0.9))
            if !query.isEmpty {
                Button {
                    query = ""
                    if editing { stopEditing() }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 10.5))
                        .foregroundColor(NotchPalette.ink.opacity(0.4))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
        .notchWell(cornerRadius: 7)
        .overlay {
            if editing {
                RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(NotchPalette.ink.opacity(0.35), lineWidth: 1)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { startEditing() }
        .onReceive(NotificationCenter.default.publisher(for: .notchFind)) { _ in startEditing() }
        .onAppear { NotchTabShortcuts.shared.findShown = true }
        .onDisappear {
            NotchTabShortcuts.shared.findShown = false
            if editing { stopEditing() }
        }
    }

    private func startEditing() {
        guard !editing else { return }
        editing = true
        notchTyping(true, typingID)
        DispatchQueue.main.async { focused = true }
    }

    private func stopEditing() {
        editing = false
        focused = false
        notchTyping(false, typingID)
    }
}

struct TrayScriptRow: View {
    @ObservedObject var manager: TrayManager
    let script: TrayScript
    let run: TrayRun?
    let selected: Bool
    /// In the 트레이 드롭다운: no output button (the dropdown shows the run), the files sit above the list.
    var inDropdown = false
    /// Its folder in grey under the name, where rows of several folders mix.
    var showsFolder = false
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "terminal")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(NotchPalette.ink.opacity(0.8))
                    .frame(width: 24, height: 24)
                    .background(NotchPalette.ink.opacity(0.1), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                VStack(alignment: .leading, spacing: 1.5) {
                    Text(script.name)
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .foregroundColor(NotchPalette.ink)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if showsFolder {
                        Text((script.folder as NSString).abbreviatingWithTildeInPath)
                            .font(.system(size: 10.5))
                            .foregroundColor(NotchPalette.ink.opacity(0.5))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    if let run {
                        TrayRunStatus(run: run)
                    } else if !manager.wasApproved(script.id) {
                        Text(L("처음", "New"))
                            .font(.system(size: 10.5))
                            .foregroundColor(NotchPalette.waiting)
                    } else if let at = manager.lastRun(script.id) {
                        Text(timeAgo(at))
                            .font(.system(size: 10.5))
                            .foregroundColor(NotchPalette.ink.opacity(0.5))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let run, !inDropdown, manager.pane != .output(script.id) {
                    Button { manager.pane = .output(script.id) } label: {
                        Image(systemName: "text.alignleft")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(NotchPalette.ink.opacity(0.6))
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(L("출력 보기", "Show output"))
                }
                TrayRunButton(running: run?.isRunning == true) {
                    if run?.isRunning == true { manager.stop(script.id) } else { manager.run(script) }
                }
            }
            if selected {
                TrayArgumentsEditor(manager: manager, script: script, inDropdown: inDropdown)
                    .padding(.leading, 32)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .frame(minHeight: 44)
        .background(selected ? NotchPalette.ink.opacity(0.15) : NotchPalette.ink.opacity(hovering ? 0.08 : 0),
                    in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay {
            if selected {
                RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(NotchPalette.ink.opacity(0.22), lineWidth: 0.5)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .onTapGesture {
            if inDropdown {
                guard !selected else { return }
                withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                    manager.selected = script.id
                    if manager.pane != nil { manager.pane = run == nil ? nil : .output(script.id) }
                }
                return
            }
            guard !selected || manager.pane != .code(script.id) else { return }
            withAnimation(.spring(response: 0.3, dampingFraction: 0.85)) {
                manager.selected = script.id
                manager.pane = .code(script.id)
            }
        }
        .onHover { hovering = $0 }
    }
}

/// 실행 중 with its clock, then 완료, 실패 with the code, or 중지됨, and how long ago.
struct TrayRunStatus: View {
    @ObservedObject var run: TrayRun

    var body: some View {
        HStack(spacing: 5) {
            switch run.end {
            case nil:
                Text(L("실행 중", "Running")).foregroundColor(NotchPalette.ink.opacity(0.8))
                ElapsedText(since: run.started, size: 10.5, color: NotchPalette.ink.opacity(0.5))
            case .exited(0)?:
                Text(L("완료", "Done")).foregroundColor(NotchPalette.done)
                ended
            case let end?:
                if run.stoppedByUser {
                    Text(L("중지됨", "Stopped")).foregroundColor(NotchPalette.ink.opacity(0.6))
                } else {
                    Text(L("실패", "Failed")).foregroundColor(NotchPalette.danger)
                    Text(TrayRunStatus.code(end)).foregroundColor(NotchPalette.ink.opacity(0.5))
                }
                ended
            }
        }
        .font(.system(size: 10.5))
        .lineLimit(1)
    }

    @ViewBuilder private var ended: some View {
        if let at = run.ended {
            TimelineView(.periodic(from: at, by: 30)) { _ in
                Text(timeAgo(at)).foregroundColor(NotchPalette.ink.opacity(0.5))
            }
        }
    }

    static func code(_ end: TrayProcess.End) -> String {
        switch end {
        case .exited(let code): L("코드 \(code)", "code \(code)")
        case .signaled(let signal): L("신호 \(signal)", "signal \(signal)")
        }
    }
}

struct TrayRunButton: View {
    let running: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: running ? "stop.fill" : "play.fill")
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(running ? NotchPalette.ink.opacity(0.9) : NotchChoiceStyle.pickedText)
                .frame(width: 26, height: 26)
                .background(Circle().fill(running ? NotchPalette.ink.opacity(0.14) : NotchChoiceStyle.picked))
                .contentShape(Circle())
        }
        .buttonStyle(NotchPressButtonStyle())
        .help(running ? L("중지", "Stop") : L("실행", "Run"))
    }
}

// MARK: - Arguments

/// The picked files that go first, the typed arguments, and the options the script declares.
struct TrayArgumentsEditor: View {
    @ObservedObject var manager: TrayManager
    let script: TrayScript
    /// In the dropdown the files show above the list, and "+N" shows the rest of the chips in place.
    var inDropdown = false
    @State private var allChips = false
    @Environment(\.notchTyping) private var notchTyping
    @State private var typingID = UUID()
    @State private var editing = false
    @State private var draft = ""
    @FocusState private var focused: Bool
    @State private var width: CGFloat = 0

    private var text: String { manager.arguments[script.id] ?? "" }

    /// The script's first usage form (`[host] [sub|main|all] [out.png]`) while the field is empty.
    private var placeholder: String {
        manager.options(for: script.id).usage?.components(separatedBy: "\n").first ?? L("인자", "Arguments")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            let files = inDropdown ? [] : manager.pickedFiles
            if !files.isEmpty {
                TrayChipFlow(spacing: 5) {
                    ForEach(files, id: \.self) { url in
                        HStack(spacing: 4) {
                            Image(nsImage: manager.icon(for: url))
                                .resizable()
                                .frame(width: 13, height: 13)
                            Text(url.lastPathComponent).font(.system(size: 10.5)).lineLimit(1).truncationMode(.middle)
                        }
                        .foregroundColor(NotchPalette.ink.opacity(0.75))
                        .padding(.horizontal, 6)
                        .frame(height: 20)
                        .frame(maxWidth: 180)
                        .background(NotchPalette.ink.opacity(0.08), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }
                }
            }
            field
            options
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onDisappear { if editing { stopEditing() } }
    }

    private var field: some View {
        Group {
            if editing {
                TextField(placeholder, text: $draft)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit {
                        stopEditing()
                        manager.run(script)
                    }
                    .onExitCommand { stopEditing() }
                    .onChange(of: focused) { _, now in if !now, editing { stopEditing() } }
                    .onChange(of: draft) { _, text in
                        manager.setArguments(text.replacingOccurrences(of: "\n", with: " "), for: script.id, save: false)
                    }
            } else {
                Text(text.isEmpty ? placeholder : text)
                    .foregroundColor(NotchPalette.ink.opacity(text.isEmpty ? 0.35 : 0.9))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .font(.system(size: 11, design: .monospaced))
        .foregroundColor(NotchPalette.ink.opacity(0.9))
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
        .notchWell(cornerRadius: 7)
        .overlay {
            if editing {
                RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(NotchPalette.ink.opacity(0.35), lineWidth: 1)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { startEditing() }
        .onReceive(NotificationCenter.default.publisher(for: .trayEditArguments)) { note in
            guard !inDropdown, note.userInfo?["id"] as? TrayScript.ID == script.id else { return }
            startEditing()
        }
    }

    private func startEditing() {
        guard !editing else { return }
        draft = text
        editing = true
        notchTyping(true, typingID)
        DispatchQueue.main.async { focused = true }
    }

    private func stopEditing() {
        manager.setArguments(draft.replacingOccurrences(of: "\n", with: " "), for: script.id)
        editing = false
        focused = false
        notchTyping(false, typingID)
    }

    @ViewBuilder private var options: some View {
        let all = manager.orderedOptions(for: script.id)
        if !all.isEmpty {
            let shown = allChips ? all.count : TrayChipFit.count(all.map(\.name), width: width, rows: 2)
            TrayChipFlow(spacing: 5) {
                ForEach(all.prefix(shown), id: \.name) { option in
                    TrayOptionChip(title: option.name, picked: manager.contains(option, in: editing ? draft : text)) {
                        if editing { stopEditing() }
                        manager.toggle(option, for: script.id)
                    }
                    .help(option.help ?? "")
                }
                if shown < all.count {
                    TrayOptionChip(title: "+\(all.count - shown)", picked: manager.pane == .options(script.id)) {
                        if inDropdown {
                            allChips = true
                        } else {
                            manager.pane = manager.pane == .options(script.id) ? nil : .options(script.id)
                        }
                    }
                }
            }
        }
    }
}

struct TrayOptionChip: View {
    let title: String
    let picked: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(TrayChipFit.swiftUIFont)
                .foregroundColor(picked ? NotchChoiceStyle.pickedText : NotchPalette.ink.opacity(0.8))
                .lineLimit(1)
                .padding(.horizontal, TrayChipFit.padding)
                .frame(height: 20)
                .background(Capsule().fill(picked ? NotchChoiceStyle.picked : NotchPalette.ink.opacity(0.1)))
                .fixedSize()
                .contentShape(Capsule())
        }
        .buttonStyle(NotchPressButtonStyle())
    }
}

/// How many option chips fit in `rows` rows with room left for the "+N" chip.
enum TrayChipFit {
    static let padding: CGFloat = 7
    static let spacing: CGFloat = 5
    static let swiftUIFont = Font.system(size: 10.5, weight: .medium, design: .monospaced)
    private static let font = NSFont.monospacedSystemFont(ofSize: 10.5, weight: .medium)

    static func width(_ title: String) -> CGFloat {
        ceil((title as NSString).size(withAttributes: [.font: font]).width) + padding * 2
    }

    static func count(_ titles: [String], width: CGFloat, rows: Int) -> Int {
        guard width > 0 else { return min(titles.count, 4) }
        if fits(titles.map(Self.width), width: width, rows: rows) { return titles.count }
        var shown = titles.count - 1
        while shown > 0 {
            let widths = titles.prefix(shown).map(Self.width) + [Self.width("+\(titles.count - shown)")]
            if fits(widths, width: width, rows: rows) { return shown }
            shown -= 1
        }
        return 0
    }

    private static func fits(_ widths: [CGFloat], width: CGFloat, rows: Int) -> Bool {
        var row = 1
        var x: CGFloat = 0
        for w in widths {
            if x > 0, x + spacing + w > width {
                row += 1
                x = 0
            }
            x += (x > 0 ? spacing : 0) + w
        }
        return row <= rows
    }
}

/// Chips left to right, wrapping onto new rows.
struct TrayChipFlow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let rows = arrange(subviews, width: width)
        let height = rows.last.map { $0.y + $0.height } ?? 0
        let used = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? used, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for row in arrange(subviews, width: bounds.width) {
            var x = bounds.minX
            for index in row.items {
                let size = subviews[index].sizeThatFits(.unspecified)
                let fitted = CGSize(width: min(size.width, bounds.width), height: size.height)
                subviews[index].place(at: CGPoint(x: x, y: bounds.minY + row.y), proposal: ProposedViewSize(fitted))
                x += fitted.width + spacing
            }
        }
    }

    private struct Row {
        var items: [Int] = []
        var y: CGFloat = 0
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let w = min(size.width, width)
            if !current.items.isEmpty, current.width + spacing + w > width {
                rows.append(current)
                current = Row(y: current.y + current.height + spacing)
            }
            current.width += (current.items.isEmpty ? 0 : spacing) + w
            current.height = max(current.height, size.height)
            current.items.append(index)
        }
        if !current.items.isEmpty { rows.append(current) }
        return rows
    }
}

// MARK: - The third column

private struct TrayPaneView: View {
    @ObservedObject var manager: TrayManager
    let pane: TrayPane

    private var script: TrayScript? { manager.scripts.first { $0.id == pane.scriptPath } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            NotchTileHeader(title: title) {
                Button { manager.pane = nil } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(NotchPalette.ink.opacity(0.5))
                        .frame(width: 22, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.trailing, 7)
                .help(L("닫기", "Close"))
            }
            .padding(.top, 7)
            .padding(.bottom, 4)
            Group {
                switch pane {
                case .output(let path):
                    if let run = manager.runs[path] { TrayOutputPane(manager: manager, run: run) }
                case .confirm:
                    if let script { TrayConfirmPane(manager: manager, script: script) }
                case .code:
                    if let script { TrayConfirmPane(manager: manager, script: script, caution: false) }
                case .options:
                    if let script { TrayOptionsPane(manager: manager, script: script) }
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .notchTile()
    }

    private var title: String {
        switch pane {
        case .output: L("출력", "Output")
        case .confirm(let path): manager.wasApproved(path) ? L("내용 바뀜", "Changed") : L("처음 실행", "First run")
        case .options: L("옵션", "Options")
        case .code: L("코드", "Code")
        }
    }
}

private struct TrayOutputPane: View {
    let manager: TrayManager
    @ObservedObject var run: TrayRun

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(run.name)
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundColor(NotchPalette.ink)
                    .lineLimit(1)
                    .truncationMode(.middle)
                TrayRunStatus(run: run)
                Spacer(minLength: 0)
                if !run.isRunning {
                    Text(Self.duration(run.elapsed))
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundColor(NotchPalette.ink.opacity(0.5))
                }
            }
            if !run.commandLine.isEmpty {
                Text(run.commandLine)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(NotchPalette.ink.opacity(0.5))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            ScrollViewReader { reader in
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(run.lines.enumerated()), id: \.offset) { _, line in
                            Self.line(line)
                        }
                        if !run.partial.isEmpty { Self.line(run.partial) }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollIndicators(.automatic)
                .onChange(of: run.lines.count) { reader.scrollTo("end", anchor: .bottom) }
                .onChange(of: run.partial) { reader.scrollTo("end", anchor: .bottom) }
                .onAppear { reader.scrollTo("end", anchor: .bottom) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .notchWell()
            HStack(spacing: 8) {
                if run.isRunning {
                    PeekBarButton(title: L("중지", "Stop"), icon: "stop.fill", action: { manager.stop(run.scriptPath) })
                } else {
                    PeekBarButton(title: L("다시 실행", "Run again"), icon: "arrow.clockwise") {
                        if let script = manager.scripts.first(where: { $0.id == run.scriptPath }) { manager.run(script) }
                    }
                    PeekBarButton(title: L("출력 복사", "Copy output"), style: .ghost) { manager.copyOutput(run.scriptPath) }
                }
            }
        }
    }

    private static func line(_ text: String) -> some View {
        Text(text.isEmpty ? " " : text)
            .font(.system(size: 11, design: .monospaced))
            .foregroundColor(NotchPalette.ink.opacity(0.86))
            .lineLimit(nil)
            .fixedSize(horizontal: false, vertical: true)
    }

    static func duration(_ seconds: TimeInterval) -> String {
        if seconds < 10 { return L(String(format: "%.1f초", seconds), String(format: "%.1f s", seconds)) }
        let whole = Int(seconds.rounded())
        if whole < 60 { return L("\(whole)초", "\(whole) s") }
        return L("\(whole / 60)분 \(whole % 60)초", "\(whole / 60)m \(whole % 60)s")
    }
}

struct TrayConfirmPane: View {
    @ObservedObject var manager: TrayManager
    let script: TrayScript
    /// In the dropdown: the first lines only, no scrolling; the title is in the dropdown's top row.
    var compact = false
    /// A first or changed run asks in amber; the code a row click opens doesn't.
    var caution = true
    @State private var shown: Shown?

    /// What the check shows, and the hash of the whole file it was read from: 실행 allows that.
    private struct Shown {
        let hash: String
        let lines: [String]
        let more: Bool
        let binarySize: Int?
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(script.name)
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundColor(NotchPalette.ink)
                    .lineLimit(1)
                Text((script.url.path as NSString).abbreviatingWithTildeInPath)
                    .font(.system(size: 10.5))
                    .foregroundColor(NotchPalette.ink.opacity(0.5))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Group {
                if let size = shown?.binarySize {
                    Text(L("실행 파일 \(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))",
                           "Binary \(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))"))
                        .font(.system(size: 11))
                        .foregroundColor(NotchPalette.ink.opacity(0.7))
                        .padding(12)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                } else if let shown {
                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(Array(shown.lines.prefix(compact ? 6 : shown.lines.count).enumerated()), id: \.offset) { index, line in
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text("\(index + 1)")
                                        .foregroundColor(NotchPalette.ink.opacity(0.3))
                                        .frame(width: 22, alignment: .trailing)
                                    Text(line.isEmpty ? " " : line)
                                        .foregroundColor(NotchPalette.ink.opacity(0.86))
                                        .lineLimit(compact ? 1 : nil)
                                        .fixedSize(horizontal: false, vertical: !compact)
                                }
                                .font(.system(size: 10.5, design: .monospaced))
                            }
                            if shown.more || (compact && shown.lines.count > 6) {
                                Text("…")
                                    .font(.system(size: 10.5, design: .monospaced))
                                    .foregroundColor(NotchPalette.ink.opacity(0.5))
                                    .padding(.leading, 30)
                            }
                        }
                        .padding(compact ? 10 : 12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .scrollDisabled(compact)
                } else {
                    Color.clear
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .notchWell()
            HStack(spacing: 8) {
                PeekBarButton(title: L("실행", "Run"), icon: "play.fill", style: caution ? .tint(NotchPalette.waiting) : .grey) {
                    if let shown { manager.approve(script, shown: shown.hash) }
                }
                .disabled(shown == nil)
                PeekBarButton(title: L("취소", "Cancel"), style: .ghost) { manager.pane = nil }
                    .frame(minWidth: 96)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
        .task(id: "\(script.id)#\(manager.confirmRevision)") {
            shown = nil
            let url = script.url
            shown = await Task.detached { Self.read(url) }.value
        }
    }

    nonisolated private static func read(_ url: URL) -> Shown? {
        guard let data = try? Data(contentsOf: url.resolvingSymlinksInPath(), options: .mappedIfSafe) else { return nil }
        let hash = TrayManager.hash(data)
        if data.prefix(4096).contains(0) { return Shown(hash: hash, lines: [], more: false, binarySize: data.count) }
        let head = data.prefix(256 * 1024)
        let lines = String(decoding: head, as: UTF8.self).components(separatedBy: "\n")
        return Shown(hash: hash, lines: Array(lines.prefix(1000)), more: lines.count > 1000 || head.count < data.count, binarySize: nil)
    }
}

private struct TrayOptionsPane: View {
    @ObservedObject var manager: TrayManager
    let script: TrayScript

    var body: some View {
        let scan = manager.options(for: script.id)
        let text = manager.arguments[script.id] ?? ""
        VStack(alignment: .leading, spacing: 10) {
            Text(script.name)
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .foregroundColor(NotchPalette.ink)
                .lineLimit(1)
            if let usage = scan.usage {
                Text(usage)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(NotchPalette.ink.opacity(0.6))
                    .lineLimit(2)
            }
            ScrollView(.vertical) {
                VStack(spacing: 3) {
                    ForEach(manager.orderedOptions(for: script.id), id: \.name) { option in
                        let picked = manager.contains(option, in: text)
                        Button { manager.toggle(option, for: script.id) } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                                        Text(option.takesValue ? option.name + option.joiner + (option.joiner == "=" ? "" : "…") : option.name)
                                            .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                            .foregroundColor(NotchPalette.ink)
                                        if !option.aliases.isEmpty {
                                            Text(option.aliases.joined(separator: " "))
                                                .font(.system(size: 10.5, design: .monospaced))
                                                .foregroundColor(NotchPalette.ink.opacity(0.5))
                                        }
                                    }
                                    if let help = option.help, !help.isEmpty {
                                        Text(help)
                                            .font(.system(size: 10.5))
                                            .foregroundColor(NotchPalette.ink.opacity(0.5))
                                            .lineLimit(2)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                if let value = option.defaultValue {
                                    Text(L("기본 \(value)", "default \(value)"))
                                        .font(.system(size: 10.5))
                                        .foregroundColor(NotchPalette.ink.opacity(0.5))
                                        .lineLimit(1)
                                }
                                Image(systemName: picked ? "checkmark.circle.fill" : "plus.circle")
                                    .font(.system(size: 13))
                                    .foregroundColor(NotchPalette.ink.opacity(picked ? 0.9 : 0.4))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(picked ? NotchPalette.ink.opacity(0.12) : .clear,
                                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(6)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .notchWell()
        }
    }
}

// MARK: - Dropdown

enum TrayDropZone {
    /// Kept in the tray.
    case tray
    /// Kept and picked: the next run gets it.
    case arguments
}

/// Comes down while files are carried near the closed notch: two places to let them go.
struct TrayDropDropdown: View {
    static let height: CGFloat = 78
    let landed: TrayDropZone?
    let onDrop: (TrayDropZone, [NSItemProvider]) -> Void

    var body: some View {
        HStack(spacing: 8) {
            TrayDropTarget(zone: .tray, icon: "tray.and.arrow.down", title: L("트레이", "Tray"),
                           landed: landed == .tray, onDrop: onDrop)
            TrayDropTarget(zone: .arguments, icon: "terminal", title: L("스크립트 인자", "Script argument"),
                           landed: landed == .arguments, onDrop: onDrop)
        }
        .frame(height: Self.height)
        .padding(.top, 6)
        .popIn()
    }
}

private struct TrayDropTarget: View {
    let zone: TrayDropZone
    let icon: String
    let title: String
    let landed: Bool
    let onDrop: (TrayDropZone, [NSItemProvider]) -> Void
    @State private var targeted = false

    var body: some View {
        let lit = targeted || landed
        VStack(spacing: 6) {
            Image(systemName: landed ? "checkmark" : icon)
                .font(.system(size: 17, weight: .medium))
                .contentTransition(.symbolEffect(.replace))
            Text(title)
                .font(.system(size: 11.5, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundColor(lit ? NotchChoiceStyle.pickedText : NotchPalette.ink.opacity(0.75))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(lit ? NotchChoiceStyle.picked : NotchPalette.ink.opacity(0.06)))
        .overlay {
            if !lit {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(NotchPalette.ink.opacity(0.25), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .animation(.spring(response: 0.25, dampingFraction: 0.8), value: lit)
        .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
            onDrop(zone, providers)
            return true
        }
    }
}


/// What the 트레이 드롭다운 shows: the two places to drop, the scripts to run on what went to
/// 스크립트 인자, or the run that started from there.
enum TrayDropStage: Equatable {
    case zones
    case arguments
    case running(String)
}

/// Its top row, beside the camera.
struct TrayDropHeader: View {
    @ObservedObject var manager: TrayManager
    let stage: TrayDropStage
    let side: CGFloat
    let onClose: () -> Void

    var body: some View {
        WingHeader(side: side) {
            switch stage {
            case .zones:
                Image(systemName: "tray.and.arrow.down.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(NotchPalette.ink.opacity(0.8))
                Text(L("트레이", "Tray"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(NotchPalette.ink)
            case .arguments:
                if case .confirm(let path) = manager.pane {
                    Image(systemName: "terminal")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(NotchPalette.waiting)
                    Text(manager.wasApproved(path) ? L("내용 바뀜", "Changed") : L("처음 실행", "First run"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(NotchPalette.waiting)
                } else {
                    Image(systemName: "terminal")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(NotchPalette.ink.opacity(0.8))
                    Text(L("스크립트 인자", "Script argument"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(NotchPalette.ink)
                }
            case .running:
                Image(systemName: "terminal")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(NotchPalette.ink.opacity(0.8))
                Text(L("실행 중", "Running"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(NotchPalette.ink)
            }
        } right: {
            switch stage {
            case .zones:
                EmptyView()
            case .arguments:
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(NotchPalette.ink.opacity(0.7))
                        .frame(width: 22, height: 22)
                        .notchPiece(Circle(), fill: NotchPalette.ink.opacity(0.08))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help(L("닫기", "Close"))
            case .running(let path):
                if let run = manager.runs[path] {
                    ElapsedText(since: run.started, size: 11, color: NotchPalette.ink.opacity(0.55))
                }
            }
        }
    }
}

/// 스크립트 인자, after the drop: the picked files (more can be dropped), and the scripts, lately
/// run first, each opening into its arguments and option chips as in the tab. ▶ runs it here.
struct TrayDropSession: View {
    static let height: CGFloat = 300
    @ObservedObject var manager: TrayManager
    let onDropMore: ([NSItemProvider]) -> Void
    @State private var slotTargeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TrayChipFlow(spacing: 5) {
                ForEach(manager.pickedFiles, id: \.self) { url in
                    HStack(spacing: 4) {
                        Image(nsImage: manager.icon(for: url))
                            .resizable()
                            .frame(width: 13, height: 13)
                        Text(url.lastPathComponent).font(.system(size: 10.5)).lineLimit(1).truncationMode(.middle)
                        Button { manager.togglePicked(url) } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 7.5, weight: .bold))
                                .foregroundColor(NotchPalette.ink.opacity(0.5))
                                .frame(width: 12, height: 12)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(L("인자에서 빼기", "Remove from arguments"))
                    }
                    .foregroundColor(NotchPalette.ink.opacity(0.86))
                    .padding(.leading, 6)
                    .padding(.trailing, 3)
                    .frame(height: 22)
                    .frame(maxWidth: 200)
                    .background(NotchPalette.ink.opacity(0.1), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                HStack(spacing: 4) {
                    Image(systemName: "plus").font(.system(size: 9, weight: .semibold))
                    Text(L("파일 놓기", "Drop a file")).font(.system(size: 10.5))
                }
                .foregroundColor(slotTargeted ? NotchChoiceStyle.pickedText : NotchPalette.ink.opacity(0.5))
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background {
                    if slotTargeted {
                        RoundedRectangle(cornerRadius: 6, style: .continuous).fill(NotchChoiceStyle.picked)
                    } else {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(NotchPalette.ink.opacity(0.3), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                    }
                }
                .onDrop(of: [.fileURL], isTargeted: $slotTargeted) { providers in
                    onDropMore(providers)
                    return true
                }
            }
            if case .confirm(let path) = manager.pane, let script = manager.scripts.first(where: { $0.id == path }) {
                TrayConfirmPane(manager: manager, script: script, compact: true)
            } else if manager.folders.isEmpty {
                Button { manager.addFolder() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "folder.badge.plus").font(.system(size: 11, weight: .semibold))
                        Text(L("스크립트 폴더 고르기", "Choose scripts folder")).font(.system(size: 11.5, weight: .semibold))
                    }
                    .padding(.horizontal, 16)
                    .frame(height: 30)
                    .notchActionPill(prominent: false)
                }
                .buttonStyle(NotchPressButtonStyle())
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { reader in
                    ScrollView(.vertical) {
                        VStack(spacing: 3) {
                            ForEach(manager.recentScripts) { script in
                                TrayScriptRow(manager: manager, script: script, run: manager.runs[script.id],
                                              selected: manager.selected == script.id, inDropdown: true,
                                              showsFolder: manager.folders.count > 1)
                                    .id(script.id)
                            }
                        }
                        .padding(5)
                    }
                    .scrollIndicators(.never)
                    .onAppear { if let selected = manager.selected { reader.scrollTo(selected, anchor: .top) } }
                }
                .notchTile()
            }
        }
        .frame(height: Self.height, alignment: .top)
        .padding(.top, 4)
        .onDisappear { manager.setVisible(false) }
        .onAppear {
            manager.setVisible(true)
            if case .confirm = manager.pane { manager.pane = nil }
            if manager.selected == nil || !manager.scripts.contains(where: { $0.id == manager.selected }) {
                manager.selected = manager.recentScripts.first?.id
            }
        }
        .popIn()
    }
}

/// A run started from the dropdown: its last line as it comes, then the 완료 드롭다운 takes over.
struct TrayDropRunning: View {
    static let height: CGFloat = 128
    @ObservedObject var manager: TrayManager
    let path: String
    let onShow: () -> Void
    let onStopped: () -> Void

    var body: some View {
        if let run = manager.runs[path] {
            TrayDropRunBody(run: run, onStop: { manager.stop(path) }, onShow: onShow, onStopped: onStopped)
        }
    }
}

private struct TrayDropRunBody: View {
    @ObservedObject var run: TrayRun
    let onStop: () -> Void
    let onShow: () -> Void
    let onStopped: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(run.name)
                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                    .foregroundColor(NotchPalette.ink)
                    .lineLimit(1)
                if !run.commandLine.isEmpty {
                    Text(run.commandLine)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundColor(NotchPalette.ink.opacity(0.5))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Text(run.lastLine.isEmpty ? " " : run.lastLine)
                .font(.system(size: 11, design: .monospaced))
                .foregroundColor(NotchPalette.ink.opacity(0.86))
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                .notchWell(cornerRadius: 9)
            HStack(spacing: 8) {
                if run.isRunning {
                    PeekBarButton(title: L("중지", "Stop"), icon: "stop.fill", action: onStop)
                } else if run.stoppedByUser {
                    PeekBarButton(title: L("중지됨", "Stopped"), icon: "stop.fill") {}
                        .disabled(true)
                }
                PeekBarButton(title: L("출력 보기", "Show output"), style: .ghost, action: onShow)
                    .frame(minWidth: 96)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
        .frame(height: TrayDropRunning.height, alignment: .top)
        .padding(.top, 4)
        .onChange(of: run.isRunning) { _, running in
            if !running, run.stoppedByUser { onStopped() }
        }
        .popIn()
    }
}

/// The 완료 드롭다운 for a script that ended while the notch was closed.
struct TrayDoneDropdownView: View {
    let end: TrayRunEnd
    let onShow: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                if end.failed {
                    Image(systemName: "xmark.octagon.fill")
                        .font(.system(size: 30))
                        .foregroundColor(NotchPalette.danger)
                        .frame(width: 34, height: 34)
                } else {
                    DoneCheckmarkView(color: NotchPalette.done, size: 34)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(end.name)
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .foregroundColor(NotchPalette.ink)
                        .lineLimit(1)
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if !end.lastLine.isEmpty {
                            Text(end.lastLine)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundColor(NotchPalette.ink.opacity(0.8))
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        if end.failed {
                            Text(TrayRunStatus.code(end.end))
                                .font(.system(size: 10.5))
                                .foregroundColor(NotchPalette.ink.opacity(0.5))
                                .fixedSize()
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .popIn()
            HStack(spacing: 8) {
                PeekBarButton(title: L("출력 보기", "Show output"), icon: "text.alignleft", glass: true, action: onShow)
                    .newHighlight(delay: 0.25)
                PeekBarButton(title: L("확인", "OK"), style: .ghost, action: onDismiss)
                    .frame(minWidth: 96)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .popIn(delay: 0.07)
        }
        .padding(.top, 10)
        .id(end.id)
    }
}

extension TrayRunEnd {
    var elapsedText: String { TrayOutputPane.duration(elapsed) }
}
