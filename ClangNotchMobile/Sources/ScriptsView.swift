import LocalAuthentication
import SwiftUI
import UIKit

/// The Mac's Tray scripts, folder by folder; a script opens to its arguments and its output, on a
/// wide screen in a panel beside the list, as the Tray opens sideways.
struct ScriptsView: View {
    let link: MacLink
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var path: [ScriptRoute] = Self.firstRoute
    @State private var query = ""
    @State private var width: CGFloat = 0
    @State private var opened: String?

    private var wide: Bool { width >= TwoColumns.width }

    var body: some View {
        NavigationStack(path: $path) {
            HStack(alignment: .top, spacing: 0) {
                VStack(spacing: 0) {
                    if ownSearch { SearchField(text: $query) }
                    ScrollView {
                        list.underLostCard(link).tabPage()
                    }
                }
                .frame(width: opened == nil ? nil : 440)
                if let opened {
                    Rectangle()
                        .fill(Color.primary.opacity(0.08))
                        .frame(width: 1)
                        .ignoresSafeArea(edges: .bottom)
                    ScriptView(link: link, path: opened) { withAnimation(.smooth) { self.opened = nil } }
                        .id(opened)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .background { ScreenWash() }
            .navigationTitle(L("스크립트", "Scripts"))
            .navigationBarTitleDisplayMode(.inline)
            .modifier(DrawerSearch(text: $query, on: !ownSearch))
            .tabToolbar(link: link)
            .navigationDestination(for: ScriptRoute.self) { ScriptView(link: link, path: $0.path) }
            .refreshable { await link.refreshScripts() }
            // Turned sideways the pushed script becomes the panel, and back.
            .onChange(of: wide) {
                if wide, let last = path.last {
                    opened = last.path
                    path = []
                } else if !wide, let opened {
                    path = [ScriptRoute(path: opened)]
                    self.opened = nil
                }
            }
        }
        // Read outside the stack: a pushed script leaves the list unlaid.
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }

    private var ownSearch: Bool { sizeClass == .regular }

    private var list: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let all = link.scripts?.scripts {
                let scripts = Self.matching(all, query)
                if scripts.isEmpty {
                    Text(all.isEmpty ? L("스크립트 없음", "No scripts") : L("찾은 스크립트 없음", "No matching scripts"))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                }
                ForEach(Self.folders(scripts), id: \.path) { folder in
                    DesignSection(title: folder.name) {
                        VStack(spacing: 0) {
                            ForEach(Array(folder.scripts.enumerated()), id: \.element.id) { index, script in
                                if index > 0 { Hairline().padding(.leading, 46) }
                                ScriptRow(script: script, picked: opened == script.id) {
                                    open(script.id)
                                } stop: {
                                    Task { await link.stopScript(script.id) }
                                }
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .tile()
                    }
                }
            }
            FetchedLine(link: link, fetchedAt: \.scriptsFetchedAt)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.top, 4)
        }
    }

    private func open(_ script: String) {
        if wide {
            withAnimation(.smooth) { opened = opened == script ? nil : script }
        } else {
            path.append(ScriptRoute(path: script))
        }
    }

    /// `-demoScript backup-photos.sh` opens a demo script, in a DEBUG build.
    private static var firstRoute: [ScriptRoute] {
        #if DEBUG
        let arguments = CommandLine.arguments
        if let index = arguments.firstIndex(of: "-demoScript"), index + 1 < arguments.count {
            return [ScriptRoute(path: "/Users/demo/scripts/" + arguments[index + 1])]
        }
        #endif
        return []
    }

    /// By name, as the Mac's Tray searches.
    private static func matching(_ scripts: [MobileScript], _ query: String) -> [MobileScript] {
        let text = query.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? scripts : scripts.filter { $0.name.localizedCaseInsensitiveContains(text) }
    }

    /// In the Mac's order, one section a folder.
    private static func folders(_ scripts: [MobileScript]) -> [(path: String, name: String, scripts: [MobileScript])] {
        var folders: [(path: String, name: String, scripts: [MobileScript])] = []
        for script in scripts {
            let path = (script.id as NSString).deletingLastPathComponent
            if let index = folders.firstIndex(where: { $0.path == path }) {
                folders[index].scripts.append(script)
            } else {
                folders.append((path, script.folder, [script]))
            }
        }
        return folders
    }
}

private let searchPrompt = L("스크립트 검색", "Search scripts")

/// The system's search under the title; on an iPad it would span more than the list.
private struct DrawerSearch: ViewModifier {
    @Binding var text: String
    let on: Bool

    func body(content: Content) -> some View {
        if on {
            content.searchable(text: $text, placement: .navigationBarDrawer(displayMode: .always), prompt: searchPrompt)
        } else {
            content
        }
    }
}

/// The list's own search on an iPad, above the rows.
private struct SearchField: View {
    @Binding var text: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.primary.opacity(0.7))
            TextField(searchPrompt, text: $text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Color.primary.opacity(0.5))
                        .touchArea()
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("지우기", "Clear"))
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 42)
        .glassCapsule()
        .padding(.horizontal, 16)
        .frame(maxWidth: PageLayout.maxWidth)
        .padding(.vertical, 8)
    }
}

struct ScriptRoute: Hashable {
    let path: String
}

/// The name and how its last run went, opening the script; 중지 beside it while it runs.
private struct ScriptRow: View {
    let script: MobileScript
    let picked: Bool
    let open: () -> Void
    let stop: () -> Void

    var body: some View {
        let running = script.run?.running == true
        HStack(spacing: 0) {
            Button(action: open) {
                HStack(spacing: 12) {
                    Image(systemName: "applescript")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Color.primary.opacity(0.7))
                        .frame(width: 22)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(script.name).font(TextStep.title).lineLimit(1)
                        RunState(run: script.run, lastRun: script.lastRun)
                            .font(TextStep.support)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 6)
                    if !running {
                        Image(systemName: "chevron.right")
                            .font(TextStep.support.weight(.semibold))
                            .foregroundStyle(Color.primary.opacity(0.35))
                    }
                }
                .tilePadding()
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if running {
                Button(action: stop) {
                    Image(systemName: "stop.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(StatePalette.danger)
                        .frame(width: 34, height: 34)
                        .glassCapsule()
                        .touchArea()
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L("중지", "Stop"))
                .padding(.trailing, 14)
            }
        }
        .background { if picked { Color.primary.opacity(0.08) } }
    }
}

/// 실행 중 and the time, 완료, 실패 with the code, 중지됨; before any run, when it last ran.
private struct RunState: View {
    let run: MobileScriptRun?
    let lastRun: Date?

    var body: some View {
        if let run, run.running {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                HStack(spacing: 5) {
                    ProgressView().controlSize(.mini)
                    Text(L("실행 중", "Running")) + Text(" " + Self.elapsed(context.date.timeIntervalSince(run.started))).monospacedDigit()
                    if !run.lastLine.isEmpty {
                        Text(run.lastLine).foregroundStyle(Color.support)
                    }
                }
                .foregroundStyle(Color.primary.opacity(0.8))
            }
        } else if let run, let ended = run.ended {
            HStack(spacing: 5) {
                if run.stopped {
                    Text(L("중지됨", "Stopped")).foregroundStyle(Color.support)
                } else if let code = run.exitCode, code != 0 {
                    Text(L("실패, 코드 \(code)", "Failed, code \(code)")).foregroundStyle(StateInk.danger)
                } else if run.exitCode == nil {
                    Text(L("실패", "Failed")).foregroundStyle(StateInk.danger)
                } else {
                    Text(L("완료", "Done")).foregroundStyle(StateInk.done)
                }
                Text(ended.formatted(.relative(presentation: .named))).foregroundStyle(Color.support)
            }
        } else if let lastRun {
            Text(lastRun.formatted(.relative(presentation: .named))).foregroundStyle(Color.support)
        } else {
            Text(L("처음", "Never run")).foregroundStyle(Color.support)
        }
    }

    static func elapsed(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        return total >= 3600
            ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
            : String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// One script: its arguments with the options it declares, 실행 behind Face ID, and its output.
struct ScriptView: View {
    let link: MacLink
    let path: String
    /// Set in the side panel, which has its own name row and 닫기.
    var close: (() -> Void)?
    @State private var detail: MobileScriptDetail?
    @State private var arguments = ""
    @State private var edited = false
    @State private var starting = false
    @State private var refused = false

    private var script: MobileScript? { link.scripts?.scripts.first { $0.id == path } }
    private var name: String { script?.name ?? (path as NSString).lastPathComponent }
    private var run: MobileScriptRun? { script?.run ?? detail?.run }
    private var running: Bool { run?.running == true }

    /// Level with the list's search field.
    private func panelHeader(_ close: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Text(name).font(TextStep.title).lineLimit(1)
            Spacer(minLength: 8)
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 34, height: 34)
                    .glassCapsule()
                    .touchArea()
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L("닫기", "Close"))
        }
        .frame(height: 42)
        .padding(.horizontal, 20)
        .frame(maxWidth: PageLayout.maxWidth)
        .padding(.vertical, 8)
    }

    var body: some View {
        VStack(spacing: 0) {
            if let close { panelHeader(close) }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    DesignSection(title: L("인자", "Arguments")) {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(spacing: 8) {
                                Text("$")
                                    .font(.system(.subheadline, design: .monospaced).weight(.semibold))
                                    .foregroundStyle(Color.primary.opacity(0.4))
                                PlainTextField(placeholder: L("인자 입력", "Arguments"), text: $arguments) { edited = true }
                                    .frame(height: 22)
                            }
                            .padding(.horizontal, 12)
                            .frame(height: 46)
                            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.black.opacity(0.28)))
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.14), lineWidth: 1))
                            if let options = detail?.options, !options.isEmpty {
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 6) {
                                        ForEach(options, id: \.self) { option in
                                            Button { toggle(option) } label: {
                                                Text(option.name)
                                                    .font(.system(.caption, design: .monospaced).weight(.semibold))
                                                    .padding(.horizontal, 10)
                                                    .frame(height: 28)
                                                    .inkPill(holds(option))
                                                    .overlay(Capsule().strokeBorder(Color.primary.opacity(holds(option) ? 0 : 0.15), lineWidth: 1))
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }
                                }
                                .scrollClipDisabled()
                            }
                        }
                        .tilePadding()
                        .tile()
                    }
                    runButton
                    if let run {
                        DesignSection(title: L("출력", "Output")) {
                            OutputTile(run: run, lines: detail?.lines ?? [])
                        }
                    }
                    if let source = detail?.source, !source.isEmpty {
                        DesignSection(title: L("스크립트", "Script")) {
                            SourceTile(source: source)
                        }
                    }
                }
                .tabPage()
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background { if close == nil { ScreenWash() } }
        .navigationTitle(close == nil ? name : L("스크립트", "Scripts"))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: RunKey(started: run?.started, running: running)) {
            while !Task.isCancelled {
                if let new = await link.scriptDetail(path) {
                    detail = new
                    if !edited { arguments = new.arguments }
                }
                guard running else { return }
                try? await Task.sleep(for: .seconds(1))
                await link.refreshScripts()
            }
        }
    }

    private var runButton: some View {
        Button {
            if running {
                Task { await link.stopScript(path) }
            } else {
                start()
            }
        } label: {
            HStack(spacing: 8) {
                if starting {
                    ProgressView()
                } else {
                    Image(systemName: running ? "stop.fill" : OwnerCheck.symbol)
                }
                Text(running ? L("중지", "Stop") : L("실행", "Run"))
            }
            .font(.body.weight(.semibold))
            .foregroundStyle(running ? StateInk.danger : Color(.systemBackground))
            .frame(maxWidth: .infinity)
            .frame(height: 50)
            .background { if !running { Capsule().fill(Color.primary.opacity(0.92)) } }
            .glassCapsule()
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(starting)
        .alert(L("실행하지 못함", "Couldn't run"), isPresented: $refused) {
            Button(L("확인", "OK"), role: .cancel) {}
        } message: {
            Text(L("이미 실행 중이거나 맥에서 사라진 스크립트.", "It's running already, or gone from the Mac."))
        }
    }

    private func start() {
        starting = true
        Task {
            defer { starting = false }
            let name = (path as NSString).lastPathComponent
            if !link.demo { guard await OwnerCheck.passes(L("\(name) 실행", "Run \(name)")) else { return } }
            let before = detail?.lines
            detail?.lines = []
            if !(await link.runScript(path, arguments: arguments)) {
                detail?.lines = before ?? []
                refused = true
            }
        }
    }

    /// A new run, or the run ending: the output is read again.
    private struct RunKey: Equatable {
        let started: Date?
        let running: Bool
    }

    private static func words(_ text: String) -> [String] {
        text.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    private func holds(_ option: MobileScriptDetail.Option) -> Bool {
        Self.words(arguments).contains { $0 == option.name || $0.hasPrefix(option.name + "=") }
    }

    /// As the Tray's chips: adds the option with its default value, or takes it out with the value after it.
    private func toggle(_ option: MobileScriptDetail.Option) {
        edited = true
        var words = Self.words(arguments)
        if let index = words.firstIndex(where: { $0 == option.name || $0.hasPrefix(option.name + "=") }) {
            let joined = words[index].contains("=")
            words.remove(at: index)
            if option.insertion != option.name, !joined, index < words.count, !words[index].hasPrefix("-") { words.remove(at: index) }
            arguments = words.joined(separator: " ")
        } else {
            let trimmed = arguments.trimmingCharacters(in: .whitespaces)
            arguments = trimmed.isEmpty ? option.insertion : trimmed + " " + option.insertion
        }
    }
}

/// The run's state and time, the arguments it got, and its last lines in a sunken box.
private struct OutputTile: View {
    let run: MobileScriptRun
    let lines: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                RunState(run: run, lastRun: nil)
                    .font(TextStep.body.weight(.semibold))
                Spacer(minLength: 6)
                if !run.running, let ended = run.ended {
                    Text(RunState.elapsed(ended.timeIntervalSince(run.started)))
                        .supportText()
                        .monospacedDigit()
                }
            }
            if !run.arguments.isEmpty {
                Text(run.arguments)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(Color.support)
                    .lineLimit(2)
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                            Text(line.isEmpty ? " " : line)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(Color.primary.opacity(0.85))
                    .textSelection(.enabled)
                    .padding(12)
                }
                .frame(minHeight: 120, maxHeight: 380)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.black.opacity(0.28)))
                .onAppear { proxy.scrollTo("end", anchor: .bottom) }
                .onChange(of: lines) { proxy.scrollTo("end", anchor: .bottom) }
            }
            if !lines.isEmpty {
                Button {
                    UIPasteboard.general.string = lines.joined(separator: "\n")
                } label: {
                    Label(L("출력 복사", "Copy output"), systemImage: "doc.on.doc")
                        .font(TextStep.support.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .tilePadding()
        .tile()
    }
}

/// The script's text as written: long lines run on sideways rather than wrap, in a box that
/// scrolls both ways.
private struct SourceTile: View {
    let source: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollView([.vertical, .horizontal]) {
                Text(source)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(Color.primary.opacity(0.85))
                    .fixedSize()
                    .textSelection(.enabled)
                    .padding(12)
            }
            .frame(maxWidth: .infinity, minHeight: 120, maxHeight: 380, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.black.opacity(0.28)))
            Button {
                UIPasteboard.general.string = source
            } label: {
                Label(L("스크립트 복사", "Copy script"), systemImage: "doc.on.doc")
                    .font(TextStep.support.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .tilePadding()
        .tile()
    }
}

/// A text field that leaves what is typed as typed: no capitals, corrections, smart quotes or
/// dashes, so `--flag "a b"` reaches the shell as it reads.
private struct PlainTextField: UIViewRepresentable {
    let placeholder: String
    @Binding var text: String
    let edited: () -> Void

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.placeholder = placeholder
        field.font = .monospacedSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .subheadline).pointSize, weight: .regular)
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.smartQuotesType = .no
        field.smartDashesType = .no
        field.smartInsertDeleteType = .no
        field.keyboardType = .asciiCapable
        field.returnKeyType = .done
        field.clearButtonMode = .whileEditing
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        context.coordinator.parent = self
        if field.text != text { field.text = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: PlainTextField

        init(_ parent: PlainTextField) { self.parent = parent }

        @objc func changed(_ field: UITextField) {
            parent.text = field.text ?? ""
            parent.edited()
        }

        func textFieldShouldReturn(_ field: UITextField) -> Bool {
            field.resignFirstResponder()
            return true
        }
    }
}

/// Face ID, Touch ID or the passcode before a script runs. A phone with no passcode has nothing to
/// ask, and runs.
enum OwnerCheck {
    /// Face ID, Touch ID or Optic ID as the device has it; a lock with only the passcode.
    static let symbol: String = {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        switch context.biometryType {
        case .faceID: return "faceid"
        case .touchID: return "touchid"
        case .opticID: return "opticid"
        default: return "lock.fill"
        }
    }()

    static let name: String = {
        switch symbol {
        case "faceid": "Face ID"
        case "touchid": "Touch ID"
        case "opticid": "Optic ID"
        default: L("암호", "Passcode")
        }
    }()

    /// Without a passcode nobody can be confirmed.
    static func confirms(_ reason: String) async -> Bool {
        (try? await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
    }

    static func passes(_ reason: String) async -> Bool {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            return error?.code == LAError.passcodeNotSet.rawValue
        }
        return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
    }
}
