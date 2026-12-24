import AppKit
import CryptoKit
import Foundation

struct TrayScript: Identifiable, Equatable {
    let url: URL
    /// A `.sh` without the executable bit runs with zsh.
    let needsShell: Bool
    var id: String { url.path }
    var name: String { url.lastPathComponent }
    var folder: String { url.deletingLastPathComponent().path }
}

/// The open notch's third column: one script's output, its first-run check, or all its options.
enum TrayPane: Equatable {
    case output(String)
    case confirm(String)
    case options(String)
    /// The script's code, opened by a click on its row.
    case code(String)

    var scriptPath: String {
        switch self {
        case .output(let path), .confirm(let path), .options(let path), .code(let path): path
        }
    }
}

/// A script that finished while nobody stopped it: what the 완료 드롭다운 shows.
struct TrayRunEnd: Equatable {
    let id = UUID()
    let scriptPath: String
    let name: String
    let lastLine: String
    let end: TrayProcess.End
    let elapsed: TimeInterval

    var failed: Bool { end != .exited(0) }
}

/// One run of a script and its output, kept until the script runs again.
@MainActor
final class TrayRun: ObservableObject {
    let scriptPath: String
    let name: String
    /// The file names and the typed arguments, for the line under the title.
    let commandLine: String
    let started = Date()
    @Published private(set) var lines: [String] = []
    /// The line still being written (a progress bar redrawn with \r).
    @Published private(set) var partial = ""
    /// Goes up with every change of the output: `lines.count` stands still once the oldest drop out.
    @Published private(set) var revision = 0
    @Published private(set) var end: TrayProcess.End?
    private(set) var ended: Date?
    var stoppedByUser = false
    fileprivate var process: TrayProcess?

    init(scriptPath: String, name: String, commandLine: String) {
        self.scriptPath = scriptPath
        self.name = name
        self.commandLine = commandLine
    }

    var isRunning: Bool { end == nil }
    var elapsed: TimeInterval { (ended ?? Date()).timeIntervalSince(started) }
    var text: String { (lines + (partial.isEmpty ? [] : [partial])).joined(separator: "\n") }
    var lastLine: String {
        ([partial] + lines.reversed()).first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? ""
    }

    fileprivate func show(_ output: TrayOutputLines) {
        guard end == nil else { return }
        lines = output.lines
        partial = output.partial
        revision += 1
    }

    fileprivate func finish(_ end: TrayProcess.End) {
        ended = Date()
        self.end = end
        // What a stopped script left behind may still have its SIGKILL to come.
        if !stoppedByUser { process = nil }
    }

    /// It never started: the reason is its output.
    fileprivate func failedToStart(_ message: String) {
        lines = [message]
    }
}

/// A script's output split into lines: the last `maxLines` and the one still being written.
private struct TrayOutputLines {
    private static let maxLines = 2000
    private static let maxPendingBytes = 16 * 1024

    private(set) var lines: [String] = []
    private(set) var partial = ""
    private var pending = Data()

    mutating func append(_ data: Data) {
        pending.append(data)
        var ranges: [Range<Data.Index>] = []
        var start = pending.startIndex
        while let newline = pending[start...].firstIndex(of: 0x0A) {
            ranges.append(start..<newline)
            start = newline + 1
        }
        if pending.endIndex - start > Self.maxPendingBytes {
            ranges.append(start..<pending.endIndex)
            start = pending.endIndex
        }
        add(ranges.suffix(Self.maxLines).map { Self.clean(pending[$0]) })
        pending = Data(pending[start...])
        partial = Self.clean(pending)
    }

    mutating func finish() {
        if !partial.isEmpty { add([partial]) }
        pending = Data()
        partial = ""
    }

    private mutating func add(_ added: [String]) {
        lines.append(contentsOf: added)
        if lines.count > Self.maxLines { lines.removeFirst(lines.count - Self.maxLines) }
    }

    private static let escapes = try? NSRegularExpression(
        pattern: "\u{1B}(?:\\[[0-?]*[ -/]*[@-~]|\\][^\u{07}\u{1B}]*(?:\u{07}|\u{1B}\\\\)|[@-Z\\\\-_])")

    /// Colour and cursor codes out; of a line redrawn with \r, what it says last.
    private static func clean(_ bytes: Data) -> String {
        var line = String(decoding: bytes, as: UTF8.self)
        if line.hasSuffix("\r") { line.removeLast() }
        if let cut = line.lastIndex(of: "\r") { line = String(line[line.index(after: cut)...]) }
        guard line.contains("\u{1B}"), let escapes else { return line }
        return escapes.stringByReplacingMatches(in: line, range: NSRange(line.startIndex..., in: line), withTemplate: "")
    }
}

/// Output collected and split off the main thread, handed over at most ten times a second: a
/// script that prints without pause would otherwise queue more main-thread work than the notch
/// can draw.
private final class TrayOutputBuffer: @unchecked Sendable {
    private static let maxBytes = 1 << 20
    private let lock = NSLock()
    private var data = Data()
    private var scheduled = false
    private let queue = DispatchQueue(label: "ClangNotch tray output", qos: .userInitiated)
    /// Used on `queue` only.
    private var output = TrayOutputLines()
    private let deliver: @MainActor (TrayOutputLines) -> Void

    init(deliver: @escaping @MainActor (TrayOutputLines) -> Void) {
        self.deliver = deliver
    }

    func add(_ chunk: Data) {
        lock.lock()
        data.append(chunk)
        // Only the last lines are kept anyway.
        if data.count > Self.maxBytes { data.removeFirst(data.count - Self.maxBytes) }
        let schedule = !scheduled
        scheduled = true
        lock.unlock()
        guard schedule else { return }
        queue.asyncAfter(deadline: .now() + 0.1) { [self] in
            split()
            handOver()
        }
    }

    /// The rest of the output, then `done`.
    func finish(_ done: @escaping @MainActor () -> Void) {
        queue.async { [self] in
            split()
            output.finish()
            handOver()
            DispatchQueue.main.async { MainActor.assumeIsolated(done) }
        }
    }

    private func split() {
        lock.lock()
        let taken = data
        data = Data()
        scheduled = false
        lock.unlock()
        if !taken.isEmpty { output.append(taken) }
    }

    private func handOver() {
        let output = output
        DispatchQueue.main.async { [self] in MainActor.assumeIsolated { deliver(output) } }
    }
}

/// 트레이: files dropped on the notch, and the scripts in the chosen folders run on them.
@MainActor
final class TrayManager: ObservableObject {
    static let shared = TrayManager()

    @Published private(set) var files: [URL] = []
    @Published private(set) var picked: Set<String> = []
    /// Every chosen folder's scripts, folder by folder.
    @Published private(set) var scripts: [TrayScript] = []
    @Published private(set) var folders: [URL] = []
    /// The folder whose scripts the tab lists (its chip is picked).
    @Published private(set) var shownFolder: String?
    @Published private(set) var runs: [String: TrayRun] = [:]
    /// Runs still going after `wingDelay`, newest first: the closed notch's wings show them. A
    /// script done sooner would only flash there.
    @Published private(set) var wingRuns: [TrayRun] = []
    private static let wingDelay: Duration = .seconds(2)
    @Published var selected: String?
    @Published var pane: TrayPane?
    @Published private(set) var lastEnd: TrayRunEnd?
    @Published private(set) var arguments: [String: String] = [:]

    private let defaults = UserDefaults.standard
    private var approvals: [String: String] = [:]
    private var optionUse: [String: [String]] = [:]
    /// When each script last started, for 최근 순 in the dropdown and the line under its name.
    private var lastRuns: [String: Date] = [:]
    /// The last run started, from the tab or the dropdown: the dropdown follows it.
    @Published private(set) var lastStart: (path: String, id: UUID)?
    private var scans: [String: (modified: Date?, scan: TrayOptionScan)] = [:]
    private var folderWatches: [DispatchSourceFileSystemObject] = []
    private var visible = false
    private var viewers = 0
    /// Scripts whose hash is being read before a run: a second press waits for it.
    private var checking: Set<String> = []
    /// Bumped when the check's file changed under it: the check reads it again.
    @Published private(set) var confirmRevision = 0
    private var icons: [String: NSImage] = [:]

    private init() {
        files = (defaults.stringArray(forKey: "trayFiles") ?? []).map { URL(fileURLWithPath: $0) }
        picked = Set(defaults.stringArray(forKey: "trayPicked") ?? [])
        arguments = defaults.dictionary(forKey: "trayArguments") as? [String: String] ?? [:]
        approvals = defaults.dictionary(forKey: "trayApprovals") as? [String: String] ?? [:]
        optionUse = defaults.dictionary(forKey: "trayOptionUse") as? [String: [String]] ?? [:]
        lastRuns = defaults.dictionary(forKey: "trayLastRuns") as? [String: Date] ?? [:]
        if defaults.object(forKey: "trayScriptsFolders") == nil, let one = defaults.string(forKey: "trayScriptsFolder"), !one.isEmpty {
            defaults.set([one], forKey: "trayScriptsFolders")
        }
        defaults.removeObject(forKey: "trayScriptsFolder")
        folders = (defaults.stringArray(forKey: "trayScriptsFolders") ?? []).map { URL(fileURLWithPath: $0) }
        shownFolder = defaults.string(forKey: "trayShownFolder")
    }

    /// The scripts of the picked chip; the first folder's when none is.
    var shownScripts: [TrayScript] {
        guard let folder = shownFolder.flatMap({ path in folders.first { $0.path == path } }) ?? folders.first else { return [] }
        return scripts.filter { $0.folder == folder.path }
    }

    /// Names holding the text, in every folder.
    func scripts(matching text: String) -> [TrayScript] {
        let text = text.trimmingCharacters(in: .whitespaces)
        return scripts.filter { $0.name.localizedCaseInsensitiveContains(text) }
    }

    func showFolder(_ url: URL) {
        shownFolder = url.path
        defaults.set(url.path, forKey: "trayShownFolder")
    }

    var pickedFiles: [URL] { files.filter { picked.contains($0.path) } }

    // MARK: The tab on screen

    /// Called as the tab or the 트레이 드롭다운 comes and goes: while either shows, files gone from
    /// disk leave and the folder is read and watched.
    func setVisible(_ shown: Bool) {
        viewers = max(0, viewers + (shown ? 1 : -1))
        visible = viewers > 0
        if !visible {
            folderWatches.forEach { $0.cancel() }
            folderWatches = []
        } else if shown {
            watch()
        }
    }

    private func watch() {
        folderWatches.forEach { $0.cancel() }
        folderWatches = []
        let present = files.filter { FileManager.default.fileExists(atPath: $0.path) }
        if present.count != files.count { setFiles(present) }
        rescan()
        for folder in folders {
            let fd = open(folder.path, O_EVTONLY)
            guard fd >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
            source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.rescan() } }
            source.setCancelHandler { close(fd) }
            source.resume()
            folderWatches.append(source)
        }
    }

    func addFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.directoryURL = folders.last ?? FileManager.default.homeDirectoryForCurrentUser
        panel.prompt = L("추가", "Add")
        NSApp.activate()
        panel.begin { [weak self] response in
            guard response == .OK else { return }
            let urls = panel.urls.map(\.standardizedFileURL)
            MainActor.assumeIsolated {
                guard let self, let first = urls.first else { return }
                self.setFolders(self.folders + urls.filter { url in !self.folders.contains { $0.path == url.path } })
                self.showFolder(first)
            }
        }
    }

    func removeFolder(_ url: URL) {
        setFolders(folders.filter { $0.path != url.path })
    }

    private func setFolders(_ urls: [URL]) {
        folders = urls
        defaults.set(urls.map(\.path), forKey: "trayScriptsFolders")
        if let shownFolder, !urls.contains(where: { $0.path == shownFolder }) {
            self.shownFolder = nil
            defaults.removeObject(forKey: "trayShownFolder")
        }
        if visible { watch() } else { rescan() }
    }

    private func rescan() {
        let found = folders.flatMap { folder -> [TrayScript] in
            // Listing a symlink itself fails, and the entries come back under the resolved folder.
            let entries = (try? FileManager.default.contentsOfDirectory(at: folder.resolvingSymlinksInPath(), includingPropertiesForKeys: nil,
                                                                         options: [.skipsHiddenFiles])) ?? []
            return entries.compactMap { entry -> TrayScript? in
                let url = folder.appendingPathComponent(entry.lastPathComponent)
                let target = url.resolvingSymlinksInPath()
                guard (try? target.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { return nil }
                if FileManager.default.isExecutableFile(atPath: target.path) { return TrayScript(url: url, needsShell: false) }
                return url.pathExtension == "sh" ? TrayScript(url: url, needsShell: true) : nil
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        if found != scripts { scripts = found }
        if let selected, !found.contains(where: { $0.id == selected }) { self.selected = nil }
        // A run's output stays open after its script left the folder.
        if let pane, !found.contains(where: { $0.id == pane.scriptPath }) {
            if case .output(let path) = pane, runs[path] != nil {} else { self.pane = nil }
        }
    }

    // MARK: Files

    /// `pick`: a drop goes into the arguments at once.
    func add(_ urls: [URL], pick: Bool = false) {
        let known = Set(files.map(\.path))
        let new = urls.map(\.standardizedFileURL).filter { !known.contains($0.path) }
        if pick { picked.formUnion(urls.map(\.standardizedFileURL.path)) }
        setFiles(files + new)
    }

    func remove(_ url: URL) {
        setFiles(files.filter { $0 != url })
    }

    func clear() {
        setFiles([])
    }

    func togglePicked(_ url: URL) {
        if picked.contains(url.path) { picked.remove(url.path) } else { picked.insert(url.path) }
        defaults.set(Array(picked), forKey: "trayPicked")
    }

    private func setFiles(_ urls: [URL]) {
        files = urls
        picked = picked.intersection(urls.map(\.path))
        defaults.set(urls.map(\.path), forKey: "trayFiles")
        defaults.set(Array(picked), forKey: "trayPicked")
    }

    // MARK: Arguments and options

    /// `save`: false while typing (a run started meanwhile still gets the text), true once done.
    func setArguments(_ text: String, for path: String, save: Bool = true) {
        if arguments[path] != text { arguments[path] = text }
        if save { defaults.set(arguments, forKey: "trayArguments") }
    }

    /// Runs whose script is gone from the list (renamed, removed, another folder) but still going:
    /// they keep a row so they can be stopped.
    var strayRuns: [TrayScript] {
        let listed = Set(scripts.map(\.id))
        return runs.values.filter { $0.isRunning && !listed.contains($0.scriptPath) }
            .map { TrayScript(url: URL(fileURLWithPath: $0.scriptPath), needsShell: false) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func lastRun(_ path: String) -> Date? { lastRuns[path] }

    /// Scripts that ran lately first, then by name.
    var recentScripts: [TrayScript] {
        scripts.enumerated().sorted { a, b in
            let ta = lastRuns[a.element.id] ?? .distantPast
            let tb = lastRuns[b.element.id] ?? .distantPast
            return ta != tb ? ta > tb : a.offset < b.offset
        }.map(\.element)
    }

    func icon(for url: URL) -> NSImage {
        if let icon = icons[url.path] { return icon }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        icons[url.path] = icon
        return icon
    }

    /// The tab was turned off: nothing should go on running unseen.
    func stopAll() {
        for path in runs.keys { stop(path) }
    }

    /// The app quits: returns once every script has ended, within about a second.
    func stopAllForQuit() {
        TrayProcess.stopNow(runs.values.compactMap(\.process))
    }

    /// Read again only when the file changed.
    func options(for path: String) -> TrayOptionScan {
        let target = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        let modified = (try? FileManager.default.attributesOfItem(atPath: target))?[.modificationDate] as? Date
        if let cached = scans[path], cached.modified == modified { return cached.scan }
        let scan = TrayOptionScanner.scan(file: URL(fileURLWithPath: path))
        scans[path] = (modified, scan)
        return scan
    }

    /// Options used with this script lately first, then in the order the script declares them.
    func orderedOptions(for path: String) -> [TrayOption] {
        let options = self.options(for: path).options
        let recent = optionUse[path] ?? []
        return options.sorted { a, b in
            let ra = recent.firstIndex(of: a.name) ?? Int.max
            let rb = recent.firstIndex(of: b.name) ?? Int.max
            if ra != rb { return ra < rb }
            return (options.firstIndex(of: a) ?? 0) < (options.firstIndex(of: b) ?? 0)
        }
    }

    /// Whether the field holds the option, by any of its names.
    func contains(_ option: TrayOption, in text: String) -> Bool {
        Self.words(text).contains { Self.names(option, $0) }
    }

    /// Adds the option (with its default value), or takes it out with the value after it.
    func toggle(_ option: TrayOption, for path: String) {
        let text = arguments[path] ?? ""
        let words = Self.words(text)
        if let index = words.firstIndex(where: { Self.names(option, $0) }) {
            var next = index + 1
            if option.takesValue, option.allNames.contains(words[index].value), next < words.count,
               text[words[next].range.lowerBound] != "-" { next += 1 }
            // One of the two gaps around it goes too.
            let removed = next < words.count ? words[index].range.lowerBound..<words[next].range.lowerBound
                : (index > 0 ? words[index - 1].range.upperBound : text.startIndex)..<text.endIndex
            setArguments(text.replacingCharacters(in: removed, with: ""), for: path)
        } else {
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            setArguments(trimmed.isEmpty ? option.insertion : trimmed + " " + option.insertion, for: path)
        }
    }

    private static func names(_ option: TrayOption, _ word: Word) -> Bool {
        option.allNames.contains { word.value == $0 || word.value.hasPrefix($0 + "=") }
    }

    /// A word as the shell reads it: its value without the quotes, and where it stands in the field.
    private struct Word {
        var value = ""
        var range: Range<String.Index>
    }

    /// The field cut where the shell cuts it, outside quotes. A quote left open runs to the end.
    private static func words(_ text: String) -> [Word] {
        var words: [Word] = []
        var word: Word?
        var quote: Character?
        var index = text.startIndex
        while index < text.endIndex {
            let c = text[index]
            let next = text.index(after: index)
            if quote == nil, c.isWhitespace {
                if let word { words.append(word) }
                word = nil
                index = next
                continue
            }
            var current = word ?? Word(range: index..<index)
            var end = next
            if c == quote {
                quote = nil
            } else if quote == nil, c == "'" || c == "\"" {
                quote = c
            } else if c == "\\", next < text.endIndex, quote == nil || (quote == "\"" && "$`\"\\".contains(text[next])) {
                current.value.append(text[next])
                end = text.index(after: next)
            } else {
                current.value.append(c)
            }
            current.range = current.range.lowerBound..<end
            word = current
            index = end
        }
        if let word { words.append(word) }
        return words
    }

    // MARK: Running

    /// Runs the script, or asks first when it is new or changed since it was last allowed.
    func run(_ script: TrayScript) {
        guard runs[script.id]?.isRunning != true, !checking.contains(script.id) else { return }
        selected = script.id
        checking.insert(script.id)
        Task {
            let hash = await Task.detached { Self.hash(script.url) }.value
            checking.remove(script.id)
            if let hash, approvals[script.id] == hash {
                start(script)
            } else {
                pane = .confirm(script.id)
            }
        }
    }

    /// 처음 실행 or 바뀜: whether this script was ever allowed.
    func wasApproved(_ path: String) -> Bool { approvals[path] != nil }

    /// 실행 in the check: allows what the check showed (`shown`, the hash of the bytes it read).
    /// Changed on disk since, the check reads the file again instead.
    func approve(_ script: TrayScript, shown: String) {
        guard !checking.contains(script.id) else { return }
        checking.insert(script.id)
        Task {
            let hash = await Task.detached { Self.hash(script.url) }.value
            checking.remove(script.id)
            guard hash == shown else {
                confirmRevision += 1
                return
            }
            approvals[script.id] = shown
            defaults.set(approvals, forKey: "trayApprovals")
            start(script)
        }
    }

    func stop(_ path: String) {
        guard let run = runs[path], run.isRunning else { return }
        run.stoppedByUser = true
        run.process?.stop()
    }

    func copyOutput(_ path: String) {
        guard let run = runs[path] else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(run.text, forType: .string)
    }

    // MARK: From the phone

    /// The folders read now when neither the tab nor a dropdown watches them.
    func rescanUnwatched() {
        if !visible { rescan() }
    }

    /// A run asked for by ClangNotch Mobile: no picked files, the phone's arguments, and the tab
    /// left as it is. False when the script isn't listed or already runs; one that failed to start
    /// has a run that says why.
    func startFromPhone(_ path: String, arguments typed: String) -> Bool {
        rescanUnwatched()
        guard let script = scripts.first(where: { $0.id == path }), runs[path]?.isRunning != true else { return false }
        start(script, files: [], typed: typed, reveal: false)
        return true
    }

    private func start(_ script: TrayScript) {
        start(script, files: pickedFiles, typed: arguments[script.id] ?? "", reveal: true)
    }

    /// `reveal`: the tab opens the output and the 스크립트 인자 드롭다운 follows the run.
    private func start(_ script: TrayScript, files: [URL], typed: String, reveal: Bool) {
        guard runs[script.id]?.isRunning != true else { return }
        let typed = typed.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        let shown = (files.map(\.lastPathComponent) + (typed.isEmpty ? [] : [typed])).joined(separator: " ")
        let run = TrayRun(scriptPath: script.id, name: script.name, commandLine: shown)
        runs[script.id] = run
        lastRuns[script.id] = run.started
        defaults.set(lastRuns, forKey: "trayLastRuns")
        if reveal {
            pane = .output(script.id)
            lastStart = (script.id, UUID())
        }
        noteOptionUse(typed, for: script.id)
        Task { [weak self, weak run] in
            try? await Task.sleep(for: Self.wingDelay)
            guard let self, let run, run.isRunning else { return }
            wingRuns.insert(run, at: 0)
        }

        // A login shell, for the PATH a terminal has; the typed text is read by that shell, the
        // file paths are passed as words of their own.
        let launch = script.needsShell ? #"exec /bin/zsh "$0" "$@""# : #"exec "$0" "$@""#
        let command = typed.isEmpty ? launch : launch + " " + typed
        let directory = files.first?.deletingLastPathComponent().path ?? NSHomeDirectory()
        let output = TrayOutputBuffer { run.show($0) }
        do {
            run.process = try TrayProcess.start(
                arguments: ["/bin/zsh", "-l", "-c", command, script.url.path] + files.map(\.path),
                directory: directory,
                disclaim: !UserDefaults.standard.bool(forKey: "trayInheritPrivacy"),
                onOutput: { output.add($0) },
                onFinish: { [weak self] end in
                    output.finish { self?.finished(run, end) }
                })
        } catch {
            run.failedToStart(error.localizedDescription)
            finished(run, .exited(127))
        }
    }

    private func finished(_ run: TrayRun, _ end: TrayProcess.End) {
        run.finish(end)
        wingRuns.removeAll { $0 === run }
        objectWillChange.send()
        guard !run.stoppedByUser, runs[run.scriptPath] === run else { return }
        lastEnd = TrayRunEnd(scriptPath: run.scriptPath, name: run.name, lastLine: run.lastLine, end: end, elapsed: run.elapsed)
    }

    private func noteOptionUse(_ typed: String, for path: String) {
        let used = options(for: path).options.filter { contains($0, in: typed) }.map(\.name)
        guard !used.isEmpty else { return }
        optionUse[path] = Array((used + (optionUse[path] ?? []).filter { !used.contains($0) }).prefix(20))
        defaults.set(optionUse, forKey: "trayOptionUse")
    }

    nonisolated private static func hash(_ url: URL) -> String? {
        guard let data = try? Data(contentsOf: url.resolvingSymlinksInPath(), options: .mappedIfSafe) else { return nil }
        return hash(data)
    }

    nonisolated static func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
