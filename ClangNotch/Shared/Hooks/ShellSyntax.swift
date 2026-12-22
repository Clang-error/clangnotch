import Foundation

/// A shell command read the way the shell reads it: quotes and escapes taken off each word,
/// variables set earlier in the same command filled in, pipelines and heredoc bodies told apart.
/// The risk patterns match text, so they are run on `spelledOut` next to the command as written:
/// `cu''rl x | s\h` and `c=curl; $c x | sh` then read as what runs. `read` gives nil for text it
/// can't follow (an open quote, an unclosed `$(`), and the caller judges the text as written.
struct ShellSyntax {
    struct Word {
        /// Quotes and escapes off; a `$name` or `$(…)` whose value isn't known stays as written.
        var text: String
        var isOpaque = false
        /// The part after the last `/` holds something unknown, so the program's name is hidden.
        var nameIsOpaque = false
        /// The whole word is one `$(…)` or backtick run.
        var isSubstitution = false
        /// The commands inside its `$(…)` and backticks.
        var inner: [Command] = []
    }

    struct Command {
        let words: [Word]
        let hereString: Word?
        /// Where a `cd` before it in the same shell went; nil when there was none.
        let folder: String?
        /// The word that names the program, past `sudo -u x`, `env A=1`, `nohup` and the like, with
        /// the words after it.
        let program: (word: Word?, args: ArraySlice<Word>)
        /// nil when it is hidden.
        let programName: String?
        let runsAsAdmin: Bool

        init(words: [Word], hereString: Word?, folder: String?) {
            self.words = words
            self.hereString = hereString
            self.folder = folder
            let (wrappers, rest) = Self.unwrapped(words)
            program = (rest.first, rest.dropFirst())
            programName = rest.first.flatMap { $0.nameIsOpaque ? nil : Self.baseName($0.text) }
            runsAsAdmin = wrappers.contains("sudo") || programName == "sudoedit"
        }
    }

    /// One side of a `|`: a command, or every command of a `( … )` or `{ … }` group.
    typealias Stage = [Command]

    /// What reaches a program that runs its input as code.
    enum FedCode: Hashable { case download, decoded, hiddenCommand }

    let spelledOut: String
    let pipelines: [[Stage]]
    /// Every command once, those in groups, `$(…)` and code handed to a shell too.
    let commands: [Command]
    /// The variables filled in came to more than is read: the rest of them stay as written.
    let isCut: Bool
    /// The command as written, with the quoted text a program only prints, searches for or
    /// records (`echo "…"`, `grep "…"`, `git commit -m "…"`) emptied. Only where that text can't
    /// become a command or a file: the output goes to the screen or down a pipe of programs that
    /// only read, and the command stands on its own, outside loops, groups and `$(…)`.
    let withoutQuotedData: String

    static let maxCharacters = 32_768

    static func read(_ source: String) -> ShellSyntax? {
        guard source.utf8.count <= maxCharacters else { return nil }
        let reader = Reader(source, variables: ["SHELL": "/bin/sh", "BASH": "/bin/bash"], folder: nil, filled: Reader.Filled(), depth: 0)
        guard reader.run() else { return nil }
        var kept = ""
        var from = 0
        let characters = Array(source)
        for range in reader.quotedData.sorted(by: { $0.lowerBound < $1.lowerBound }) where range.lowerBound >= from {
            kept += String(characters[from..<range.lowerBound]) + "''"
            from = range.upperBound
        }
        kept += String(characters[from...])
        return ShellSyntax(spelledOut: reader.out, pipelines: reader.pipelines, commands: reader.commands,
                           isCut: reader.filled.isOver, withoutQuotedData: kept)
    }

    /// A path as plain text, from `folder` when it is a relative one, with `//`, `/./` and `/../`
    /// taken out. The file system isn't asked, and a part that isn't known (`$x`) isn't stepped out of.
    static func path(_ path: String, from folder: String? = nil) -> String {
        var whole = path
        if let folder, let first = path.first, !"/~$`".contains(first) { whole = folder + "/" + path }
        let isRooted = whole.hasPrefix("/")
        var parts: [Substring] = []
        for part in whole.split(separator: "/") where part != "." {
            if part != ".." {
                parts.append(part)
            } else if let last = parts.last, last != "..", !last.contains(where: "~$`*?".contains) {
                parts.removeLast()
            } else if !parts.isEmpty || !isRooted {
                parts.append(part)
            }
        }
        if parts.isEmpty { return isRooted ? "/" : "." }
        // `./~` is a file of that name, not the home folder.
        let isNamedLikeHome = !whole.hasPrefix("~") && parts[0].hasPrefix("~")
        return (isRooted ? "/" : isNamedLikeHome ? "./" : "") + parts.joined(separator: "/")
    }

    var fedCode: Set<FedCode> {
        var found: Set<FedCode> = []
        func made(by command: Command) -> Set<FedCode> {
            command.isDownload ? [.download] : command.isDecode ? [.decoded] : []
        }
        for pipeline in pipelines {
            var upstream: Set<FedCode> = []
            for stage in pipeline {
                var output: Set<FedCode> = []
                for command in stage {
                    switch command.stdinRunner {
                    case .no: break
                    case .named: found.formUnion(upstream)
                    case .hiddenName: found.formUnion(upstream.subtracting([.hiddenCommand]))
                    }
                    for word in command.codeWords where word.isSubstitution {
                        word.inner.forEach { found.formUnion(made(by: $0)) }
                    }
                    output.formUnion(made(by: command))
                    if command.program.word?.nameIsOpaque == true { output.insert(.hiddenCommand) }
                }
                upstream.formUnion(output)
            }
        }
        return found
    }
}

extension ShellSyntax.Command {
    private static let reserved: Set<String> = ["{", "!", "if", "then", "else", "elif", "do", "while", "until", "time"]
    /// Programs that run the command named after them, with the options of theirs that take a value.
    private static let wrappers: [String: Set<String>] = [
        "sudo": ["-u", "-g", "-C", "-h", "-p", "-U", "-D", "-R", "-T"], "doas": ["-u", "-C"],
        "env": ["-u", "-C", "-S"], "exec": ["-a"], "nohup": [], "command": [], "builtin": [],
        "nice": ["-n"], "timeout": ["-s", "-k"], "caffeinate": ["-t", "-w"], "arch": [], "stdbuf": [],
        "xargs": ["-I", "-n", "-P", "-L", "-d", "-E", "-s", "-J", "-R"],
    ]
    static let shells: Set<String> = ["sh", "bash", "zsh", "dash", "ksh", "fish"]
    private static let codeFlags: [String: Set<Character>] = [
        "python": ["c", "m"], "perl": ["e", "E"], "ruby": ["e"], "node": ["e", "p"],
    ]
    private static let shellValueOptions: Set<String> = ["-o", "+o", "-O", "+O", "--rcfile", "--init-file"]

    private static func baseName(_ text: String) -> String {
        guard text.contains("/") else { return text }
        return String(text.split(separator: "/", omittingEmptySubsequences: true).last ?? "")
    }

    private static func isAssignment(_ text: String) -> Bool {
        guard let eq = text.firstIndex(of: "="), eq > text.startIndex else { return false }
        return text[..<eq].allSatisfy { $0 == "_" || $0.isLetter || $0.isNumber }
    }

    private static func unwrapped(_ words: [ShellSyntax.Word]) -> (wrappers: [String], rest: ArraySlice<ShellSyntax.Word>) {
        var wrappers: [String] = []
        var rest = words[...]
        while let first = rest.first {
            if !first.isOpaque, Self.reserved.contains(first.text) || Self.isAssignment(first.text) {
                rest = rest.dropFirst()
                continue
            }
            guard !first.nameIsOpaque, let valueOptions = Self.wrappers[Self.baseName(first.text)] else { break }
            let wrapper = Self.baseName(first.text)
            rest = rest.dropFirst()
            // `command -v sudo` only looks it up.
            if wrapper == "command", let flag = rest.first?.text, flag == "-v" || flag == "-V" { return (wrappers, words[..<0]) }
            wrappers.append(wrapper)
            var takesDuration = wrapper == "timeout"
            while let next = rest.first {
                if next.text.hasPrefix("-") {
                    rest = rest.dropFirst()
                    if valueOptions.contains(next.text) { rest = rest.dropFirst() }
                } else if wrapper == "env", Self.isAssignment(next.text) {
                    rest = rest.dropFirst()
                } else if takesDuration {
                    takesDuration = false
                    rest = rest.dropFirst()
                } else {
                    break
                }
            }
        }
        return (wrappers, rest)
    }

    var isDownload: Bool {
        programName == "curl" || programName == "wget"
    }

    var isDecode: Bool {
        guard let name = programName, ["base64", "base32", "xxd", "openssl"].contains(name) else { return false }
        let args = program.args.map(\.text)
        func flag(_ letters: Set<Character>) -> Bool {
            args.contains { $0.hasPrefix("-") && !$0.hasPrefix("--") && $0.dropFirst().contains(where: letters.contains) }
        }
        switch name {
        case "base64", "base32": return flag(["d", "D"]) || args.contains("--decode")
        case "xxd": return flag(["r"])
        case "openssl": return args.contains("-d") && (args.contains("enc") || args.contains("base64"))
        default: return false
        }
    }

    enum StdinRunner { case no, named, hiddenName }

    /// Whether the command runs what it reads on standard input: `sh`, `bash -s -- --yes`,
    /// `python3 -`. One given its code or a script file (`sh -c …`, `python3 -m json.tool`,
    /// `bash x.sh`) only reads the pipe as data. A program whose name is hidden counts when its
    /// arguments have that shape.
    var stdinRunner: StdinRunner {
        guard let word = program.word else { return .no }
        let name = word.nameIsOpaque ? nil : Self.baseName(word.text)
        let codeFlags: Set<Character>
        if let name {
            if Self.shells.contains(name) {
                codeFlags = ["c"]
            } else if let flags = Self.codeFlags.first(where: { name == $0.key || name.hasPrefix($0.key + "3") })?.value {
                codeFlags = flags
            } else {
                return .no
            }
        } else {
            codeFlags = ["c", "m", "e", "E", "p"]
        }
        var args = program.args
        while let arg = args.first {
            args = args.dropFirst()
            if arg.text == "-" || arg.text == "--" || arg.text == "-s" { break }
            guard arg.text.hasPrefix("-") || arg.text.hasPrefix("+"), !arg.isOpaque else { return .no }
            if arg.text.hasPrefix("--") {
                if Self.shellValueOptions.contains(arg.text) { args = args.dropFirst() }
                continue
            }
            if arg.text.dropFirst().contains(where: codeFlags.contains) { return .no }
            if Self.shellValueOptions.contains(arg.text) { args = args.dropFirst() }
        }
        return name == nil ? .hiddenName : .named
    }

    /// The word after a shell's `-c`, wherever the shell stands in the command (`xargs sh -c …`,
    /// `find … -exec bash -c …`).
    var shellCodeIndex: Int? {
        for (index, word) in words.enumerated() where !word.nameIsOpaque && Self.shells.contains(Self.baseName(word.text)) {
            var next = index + 1
            while next < words.count, words[next].text.hasPrefix("-") || words[next].text.hasPrefix("+") {
                let flag = words[next].text
                if !flag.hasPrefix("--"), flag.hasPrefix("-"), flag.dropFirst().contains("c") {
                    return next + 1 < words.count ? next + 1 : nil
                }
                next += Self.shellValueOptions.contains(flag) ? 2 : 1
            }
        }
        return nil
    }

    /// Words the command runs as code: a shell's `-c` argument, `eval`'s, a here-string fed to
    /// a program that runs its input, and the program word itself.
    var codeWords: [ShellSyntax.Word] {
        var found: [ShellSyntax.Word] = []
        if let index = shellCodeIndex { found.append(words[index]) }
        if let name = programName, name == "eval" || name == "source" || name == "." || Self.shells.contains(name) {
            found.append(contentsOf: program.args.filter { name == "eval" || $0.text == "<(…)" })
        }
        if let hereString, stdinRunner != .no { found.append(hereString) }
        if let word = program.word { found.append(word) }
        return found
    }
}

private final class Reader {
    /// What variables put in, over a command and all the code inside it: `x=$x$x` doubles.
    final class Filled {
        private var bytes = 0
        var isOver: Bool { bytes > ShellSyntax.maxCharacters }

        func take(_ value: String?) -> String? {
            guard let value, !isOver else { return nil }
            bytes += value.utf8.count
            return isOver ? nil : value
        }
    }

    private let s: [Character]
    private var i = 0
    private(set) var out = ""
    private var variables: [String: String]
    private(set) var pipelines: [[ShellSyntax.Stage]] = []
    private(set) var commands: [ShellSyntax.Command] = []
    let filled: Filled
    private var folder: String?
    private var failed = false
    private let depth: Int
    private var nesting = 0
    private var pending: [(delimiter: String, stripTabs: Bool, command: Int)] = []
    private var nextCommand = 0
    private var lookahead = 0
    /// The commands that wait for a heredoc.
    private var ended: [Int: (command: ShellSyntax.Command, pipeline: Int)] = [:]
    private(set) var quotedData: [Range<Int>] = []
    private var redirectsOutput = false
    private var openCompounds = 0
    /// Off once `echo` and the like may no longer be what they are called, or print to a file.
    private(set) var showsOnly = true

    private static let printers: Set<String> = ["echo", "printf"]
    private static let searchers: Set<String> = ["grep", "egrep", "fgrep", "rg", "ag", "ack"]
    /// Options of theirs whose next word is a value, not what is searched for.
    private static let searchValueOptions: Set<String> = [
        "-A", "-B", "-C", "-m", "-d", "-D", "--include", "--exclude", "--exclude-dir", "--color", "--colour", "--label",
        "-g", "--glob", "--iglob", "-t", "--type", "-T", "--type-not", "-j", "--threads", "-M", "--max-columns",
        "--max-count", "--max-depth", "--sort", "--sortr", "-r", "--replace", "--context", "--after-context", "--before-context",
    ]
    private static let agents: Set<String> = ["agy", "claude", "codex", "gemini"]
    private static let promptOptions: Set<String> = ["-p", "--prompt", "--print"]
    private static let readers: Set<String> = ["head", "tail", "wc", "sort", "uniq", "cut", "tr", "cat", "less", "more",
                                               "column", "nl", "grep", "egrep", "fgrep", "rg"]

    private static let shown = printers.union(searchers).union(agents).union(readers).union(["git"])

    private static let maxDepth = 6
    private static let maxNesting = 48
    private static let longestPath = 1_024

    init(_ source: String, variables: [String: String], folder: String?, filled: Filled, depth: Int) {
        s = Array(source)
        self.variables = variables
        self.folder = folder
        self.filled = filled
        self.depth = depth
    }

    func run() -> Bool {
        _ = list(.end)
        return !failed
    }

    private enum Closer { case end, paren, brace }

    private struct Parsed {
        var word = ShellSyntax.Word(text: "")
        var raw = ""
        var spelled = ""
        var outRange = 0..<0
        var sourceRange = 0..<0
        /// One quoted string and nothing else, with no `$` or backtick filled in.
        var isQuotedText = false
        var assignment: (name: String, value: String?, appends: Bool)?
        /// One unquoted `$name` whose value is known: the shell splits it into words.
        var splits = false
    }

    private func peek(_ offset: Int = 0) -> Character? {
        i + offset < s.count ? s[i + offset] : nil
    }

    private func copy(_ count: Int = 1) {
        let end = min(i + count, s.count)
        out.append(contentsOf: s[i..<end])
        i = end
    }

    private func copyBlanks() {
        while let c = peek(), c == " " || c == "\t" { copy() }
    }

    private static func isBreak(_ c: Character) -> Bool {
        c == " " || c == "\t" || c == "\n" || c == ";" || c == "&" || c == "|" || c == "<" || c == ">" || c == "(" || c == ")"
    }

    private func startsWord(_ text: String) -> Bool {
        let chars = Array(text)
        guard i + chars.count <= s.count, Array(s[i..<i + chars.count]) == chars else { return false }
        guard let after = peek(chars.count) else { return true }
        return Self.isBreak(after)
    }

    // MARK: Lists, pipelines, commands

    private func list(_ closer: Closer) -> [ShellSyntax.Command] {
        nesting += 1
        defer { nesting -= 1 }
        guard nesting <= Self.maxNesting else {
            failed = true
            return []
        }
        var all: [ShellSyntax.Command] = []
        var stages: [ShellSyntax.Stage] = []
        var stageCommands: [[Int]] = []
        var words: [Parsed] = []
        var group: [ShellSyntax.Command]?
        var hereString: ShellSyntax.Word?
        var commandID = nextCommand
        nextCommand += 1
        /// Per stage: the quoted data of a command that only shows it, and whether the stage
        /// only reads what comes down the pipe.
        var stageData: [(data: [Range<Int>], reads: Bool)] = []
        /// Where in `all` each loop, `if` and `case` still open began.
        var compounds: [Int] = []
        let outerRedirect = redirectsOutput
        redirectsOutput = false
        defer { redirectsOutput = outerRedirect }

        func endCommand() {
            defer {
                words = []
                group = nil
                hereString = nil
                commandID = nextCommand
                nextCommand += 1
                redirectsOutput = false
            }
            if let group {
                stages.append(group)
                stageCommands.append([])
                stageData.append(([], false))
                return
            }
            guard !words.isEmpty || hereString != nil else { return }
            noteRedefinition(words)
            stageData.append(shownData(of: words))
            let command = ShellSyntax.Command(words: words.flatMap { parsed in
                parsed.splits ? parsed.word.text.split(whereSeparator: \.isWhitespace).map { ShellSyntax.Word(text: String($0)) } : [parsed.word]
            }, hereString: hereString, folder: folder)
            remember(words, of: command)
            respell(words, of: command)
            changeFolder(command)
            commands.append(command)
            for word in command.words {
                if Self.openers.contains(word.text) { compounds.append(all.count) }
                guard Self.openers.contains(word.text) || Self.betweens.contains(word.text) else { break }
            }
            if let first = command.words.first, !first.isOpaque, ["done", "fi", "esac"].contains(first.text),
               let start = compounds.popLast(), compounds.count < Self.maxNesting {
                stages.append(Array(all[start...]))
            } else {
                stages.append([command])
            }
            stageCommands.append([commandID])
            all.append(command)
            if pending.last(where: { $0.command <= commandID })?.command == commandID { ended[commandID] = (command, pipelines.count) }
        }

        func endPipeline() {
            endCommand()
            for stage in stageData.reversed() {
                quotedData.append(contentsOf: stage.data)
                if !stage.reads { break }
            }
            stageData = []
            if !stages.isEmpty {
                if !ended.isEmpty {
                    for id in stageCommands.joined() { ended[id]?.pipeline = pipelines.count }
                }
                pipelines.append(stages)
            }
            stages = []
            stageCommands = []
        }

        while i < s.count, !failed {
            let c = s[i]
            switch c {
            case " ", "\t":
                copy()
            case "\\" where peek(1) == "\n":
                i += 2
            case "\n":
                endPipeline()
                copy()
                if !pending.isEmpty { heredocBodies() }
                ended.removeAll(keepingCapacity: true)
            case "#":
                while let next = peek(), next != "\n" { copy() }
            case ";":
                endPipeline()
                copy()
            case "&":
                if peek(1) == ">" {
                    copy(peek(2) == ">" ? 3 : 2)
                    copyBlanks()
                    let target = word()
                    out += target.spelled
                    if target.raw != "/dev/null" { redirectsOutput = true }
                } else {
                    endPipeline()
                    copy(peek(1) == "&" ? 2 : 1)
                }
            case "|":
                if peek(1) == "|" {
                    endPipeline()
                    copy(2)
                } else {
                    endCommand()
                    copy(peek(1) == "&" ? 2 : 1)
                }
            case "(":
                if words.isEmpty, group == nil, peek(1) == "(", let close = arithmeticEnd(from: i + 2) {
                    copy(close - i)
                    words.append(Parsed(word: ShellSyntax.Word(text: "((")))
                } else if words.isEmpty, group == nil {
                    copy()
                    let outerFolder = folder
                    let inner = list(.paren)
                    folder = outerFolder
                    guard peek() == ")" else {
                        failed = true
                        break
                    }
                    copy()
                    group = inner
                    all.append(contentsOf: inner)
                } else {
                    if words.count == 1, Self.shown.contains(words[0].word.text) { showsOnly = false }
                    endPipeline()
                    copy()
                }
            case ")":
                if closer == .paren {
                    endPipeline()
                    return all
                }
                endPipeline()
                copy()
            case "<", ">":
                redirect(&words, &hereString, commandID)
            default:
                if c == "}", closer == .brace, words.isEmpty, startsWord("}") {
                    endPipeline()
                    return all
                }
                if c == "{", words.isEmpty, group == nil, startsWord("{"), peek(1) != nil {
                    copy()
                    let inner = list(.brace)
                    guard peek() == "}" else {
                        failed = true
                        break
                    }
                    copy()
                    group = inner
                    all.append(contentsOf: inner)
                } else if words.isEmpty, startsWord("[[") {
                    words.append(Parsed(word: ShellSyntax.Word(text: "[[")))
                    while i < s.count, s[i] != "\n", !(s[i] == "]" && peek(1) == "]") { copy() }
                    if peek() == "]" { copy(2) }
                } else {
                    let start = i
                    var parsed = word()
                    if i == start {
                        copy()
                        break
                    }
                    parsed.sourceRange = start..<i
                    let from = out.utf8.count
                    out += parsed.spelled
                    parsed.outRange = from..<out.utf8.count
                    let isDescriptor = !parsed.raw.isEmpty && parsed.raw.allSatisfy(\.isNumber)
                        && (peek() == "<" || peek() == ">")
                    if !isDescriptor { words.append(parsed) }
                }
            }
        }
        endPipeline()
        if closer != .end { failed = true }
        return all
    }

    /// Looking ahead for a closing mark is bounded, so a command made of open ones stays quick.
    private func mayLookAhead(from start: Int) -> Bool {
        lookahead += s.count - start
        return lookahead <= 8 * s.count + 4_096
    }

    private func arithmeticEnd(from start: Int) -> Int? {
        guard mayLookAhead(from: start) else { return nil }
        var level = 0
        var index = start
        while index + 1 < s.count, s[index] != "\n" {
            if s[index] == "(" { level += 1 }
            if s[index] == ")" {
                if level == 0 { return s[index + 1] == ")" ? index + 2 : nil }
                level -= 1
            }
            index += 1
        }
        return nil
    }

    private static let openers: Set<String> = ["if", "while", "until", "for", "case", "select"]
    private static let betweens: Set<String> = ["do", "then", "else", "elif", "{", "!", "time"]

    /// `echo() { …; }`, `alias echo=…` and a bare `exec > file` make what follows more than shown.
    private func noteRedefinition(_ words: [Parsed]) {
        switch words.first?.word.text {
        case "function":
            if words.count > 1, Self.shown.contains(words[1].word.text) { showsOnly = false }
        case "alias":
            if words.contains(where: { Self.shown.contains(String($0.word.text.prefix { $0 != "=" })) }) { showsOnly = false }
        case "exec", "builtin", "command":
            if redirectsOutput, words.contains(where: { $0.word.text == "exec" }) { showsOnly = false }
        default:
            break
        }
    }

    private func changeFolder(_ command: ShellSyntax.Command) {
        switch command.programName {
        case "cd", "pushd":
            let target = command.program.args.map(\.text).first { !$0.hasPrefix("-") || $0 == "-" } ?? "~"
            let path = ShellSyntax.path(target, from: folder)
            folder = target == "-" || path.utf8.count > Self.longestPath ? nil : path
        case "popd":
            folder = nil
        default:
            break
        }
    }

    /// What a command at the top of the list holds as quoted data, and whether it only reads.
    private func shownData(of words: [Parsed]) -> (data: [Range<Int>], reads: Bool) {
        guard let first = words.first, !first.word.isOpaque, first.raw == first.word.text else { return ([], false) }
        let name = first.word.text
        if Self.openers.contains(name) { openCompounds += 1 }
        if ["fi", "done", "esac"].contains(name) { openCompounds = max(0, openCompounds - 1) }
        guard depth == 0, nesting == 1, openCompounds == 0, showsOnly, Self.shown.contains(name) else { return ([], false) }
        let args = Array(words.dropFirst())
        let raws = args.map(\.raw)
        if Self.agents.contains(name), name != "codex" || ["exec", "e"].contains(raws.first) {
            // The prompt handed to another agent: what that agent then runs goes through its own hooks.
            let prompts = args.indices.filter { index in
                index == 0 ? !raws[0].hasPrefix("-") : (!raws[index - 1].hasPrefix("-") || Self.promptOptions.contains(raws[index - 1]))
            }
            return (prompts.map { args[$0] }.filter(\.isQuotedText).map(\.sourceRange), false)
        }
        guard !redirectsOutput else { return ([], false) }
        var reads = Self.readers.contains(name)
        // `sort -o file` and `uniq in out` write a file.
        if name == "sort", raws.contains(where: { $0.hasPrefix("-o") || $0.hasPrefix("--output") }) { reads = false }
        if name == "uniq", raws.filter({ !$0.hasPrefix("-") || $0 == "-" }).count > 1 { reads = false }

        var data: [Parsed] = []
        if name == "echo" || (name == "printf" && !raws.contains(where: { $0.hasPrefix("-v") })) {
            data = args
        } else if Self.searchers.contains(name), !raws.contains(where: { $0.hasPrefix("-f") || $0.hasPrefix("--file") }) {
            // Only what is searched for: `-e`'s values, or else the first word that is no option.
            let named = args.indices.filter { $0 > 0 && (raws[$0 - 1] == "-e" || raws[$0 - 1] == "--regexp") }
            if !named.isEmpty {
                data = named.map { args[$0] }
            } else if let pattern = args.indices.first(where: { index in
                !raws[index].hasPrefix("-") && !(index > 0 && Self.searchValueOptions.contains(raws[index - 1]))
            }) {
                data = [args[pattern]]
            }
        } else if name == "git", raws.first == "commit" {
            data = args.indices.filter { index in
                index > 0 && (raws[index - 1] == "--message" || raws[index - 1].range(of: "^-[A-Za-z]*m$", options: .regularExpression) != nil)
            }.map { args[$0] }
        }
        return (data.filter(\.isQuotedText).map(\.sourceRange), reads)
    }

    private func redirect(_ words: inout [Parsed], _ hereString: inout ShellSyntax.Word?, _ commandID: Int) {
        let writes = s[i] == ">"
        if peek(1) == "(" {
            if writes { redirectsOutput = true }
            copy(2)
            let outerFolder = folder
            let inner = list(.paren)
            folder = outerFolder
            guard peek() == ")" else {
                failed = true
                return
            }
            copy()
            words.append(Parsed(word: ShellSyntax.Word(text: "<(…)", isOpaque: true, nameIsOpaque: true, isSubstitution: true, inner: inner)))
            return
        }
        if s[i] == "<", peek(1) == "<", peek(2) == "<" {
            copy(3)
            copyBlanks()
            let parsed = word()
            out += parsed.spelled
            hereString = parsed.word
            return
        }
        if s[i] == "<", peek(1) == "<" {
            let stripTabs = peek(2) == "-"
            copy(stripTabs ? 3 : 2)
            copyBlanks()
            let parsed = word()
            guard !parsed.raw.isEmpty else {
                failed = true
                return
            }
            out += parsed.raw
            pending.append((parsed.word.text, stripTabs, commandID))
            return
        }
        copy()
        var duplicates = false
        if let next = peek(), next == ">" || next == "&" || next == "|" {
            duplicates = next == "&"
            copy()
        }
        copyBlanks()
        let target = word()
        out += target.spelled
        if writes, !duplicates, target.raw != "/dev/null" { redirectsOutput = true }
    }

    /// Variables a command sets to a known value are filled in where later words use them.
    private func remember(_ words: [Parsed], of command: ShellSyntax.Command) {
        func set(_ parsed: Parsed) {
            guard let assignment = parsed.assignment else { return }
            if let value = assignment.value {
                variables[assignment.name] = assignment.appends ? (variables[assignment.name] ?? "") + value : value
            } else {
                variables[assignment.name] = nil
            }
        }
        if words.allSatisfy({ $0.assignment != nil }) {
            words.forEach(set)
            return
        }
        switch command.programName {
        case "export", "local", "readonly", "declare", "typeset":
            words.forEach(set)
        case "for", "select":
            if let name = command.program.args.first?.text { variables[name] = nil }
        case "read", "mapfile", "readarray", "unset", "getopts", "printf":
            for arg in command.program.args { variables[arg.text] = nil }
        default:
            break
        }
    }

    /// A shell's `-c` argument and `eval`'s are commands themselves: read them too.
    private func respell(_ words: [Parsed], of command: ShellSyntax.Command) {
        guard depth < Self.maxDepth, words.count == command.words.count else { return }
        var index = command.shellCodeIndex
        if index == nil, command.programName == "eval", command.program.args.count == 1 {
            index = command.words.count - 1
        }
        guard let index, !command.words[index].isOpaque else { return }
        let code = command.words[index].text
        let inner = Reader(code, variables: variables, folder: folder, filled: filled, depth: depth + 1)
        guard inner.run() else { return }
        pipelines.append(contentsOf: inner.pipelines)
        commands.append(contentsOf: inner.commands)
        if !inner.showsOnly { showsOnly = false }
        guard inner.out != code else { return }
        let range = words[index].outRange
        let utf8 = out.utf8
        guard range.upperBound <= utf8.count,
              let from = utf8.index(utf8.startIndex, offsetBy: range.lowerBound).samePosition(in: out),
              let to = utf8.index(utf8.startIndex, offsetBy: range.upperBound).samePosition(in: out) else { return }
        out.replaceSubrange(from..<to, with: "'" + inner.out.replacingOccurrences(of: "'", with: "'\\''") + "'")
    }

    private func heredocBodies() {
        let waiting = pending
        pending = []
        for heredoc in waiting {
            var body = ""
            var closing: String?
            while i < s.count {
                var end = i
                while end < s.count, s[end] != "\n" { end += 1 }
                let line = String(s[i..<end])
                i = min(end + 1, s.count)
                if line.trimmingCharacters(in: .whitespaces) == heredoc.delimiter {
                    closing = line + (end < s.count ? "\n" : "")
                    break
                }
                body += line + (end < s.count ? "\n" : "")
            }
            if isShellCode(heredoc.command), depth < Self.maxDepth {
                let inner = Reader(body, variables: variables, folder: folder, filled: filled, depth: depth + 1)
                if inner.run() {
                    pipelines.append(contentsOf: inner.pipelines)
                    commands.append(contentsOf: inner.commands)
                    body = inner.out
                }
            }
            out += body + (closing ?? "")
        }
    }

    /// A heredoc a shell reads, or one `cat` passes down a pipe to a shell.
    private func isShellCode(_ commandID: Int) -> Bool {
        guard let entry = ended[commandID] else { return false }
        if entry.command.stdinRunner == .named, ShellSyntax.Command.shells.contains(entry.command.programName ?? "") {
            return true
        }
        guard entry.command.programName == "cat", entry.pipeline < pipelines.count,
              let last = pipelines[entry.pipeline].last else { return false }
        return last.contains { $0.stdinRunner == .named }
    }

    // MARK: Words

    private func word() -> Parsed {
        let start = i
        var text = ""
        var literal = ""
        var pieces: [(text: String, isRaw: Bool)] = []
        var quoted = 0
        var bare = 0
        var escaped = false
        var changed = false
        var substitutions = 0
        var known = 0
        var opaque = false
        var nameOpaque = false
        var inner: [ShellSyntax.Command] = []
        var assignment: (name: String, appends: Bool, textStart: Int, pieceStart: Int, opaque: Bool)?
        var hasEquals = false

        func flush() {
            if !literal.isEmpty {
                pieces.append((literal, false))
                literal = ""
            }
        }
        func add(_ c: Character) {
            literal.append(c)
            text.append(c)
            if c == "/" { nameOpaque = false }
        }
        func addRaw(_ raw: String) {
            flush()
            pieces.append((raw, true))
            text += raw
            opaque = true
            nameOpaque = true
            assignment?.opaque = true
        }
        func expand(inQuotes: Bool) {
            switch expansion(inQuotes: inQuotes) {
            case .literal(let value):
                value.forEach(add)
            case .known(let value):
                value.forEach(add)
                known += 1
                changed = true
            case .raw(let raw, let commands, let wasChanged):
                addRaw(raw)
                inner.append(contentsOf: commands)
                if !commands.isEmpty || raw.hasPrefix("`") { substitutions += 1 }
                if wasChanged { changed = true }
            }
        }

        loop: while i < s.count, !failed {
            let c = s[i]
            if Self.isBreak(c) {
                if c == "(", assignment != nil, text.hasSuffix("="), let close = arrayEnd(from: i) {
                    addRaw(String(s[i..<close]))
                    i = close
                    continue
                }
                break
            }
            switch c {
            case "'":
                guard let close = s[(i + 1)...].firstIndex(of: "'") else {
                    failed = true
                    break loop
                }
                s[(i + 1)..<close].forEach(add)
                i = close + 1
                quoted += 1
            case "\"":
                i += 1
                quoted += 1
                var closed = false
                while i < s.count, !failed {
                    let d = s[i]
                    if d == "\"" {
                        i += 1
                        closed = true
                        break
                    }
                    if d == "\\", let next = peek(1) {
                        if next == "\n" {
                            i += 2
                        } else if next == "$" || next == "`" || next == "\"" || next == "\\" {
                            add(next)
                            i += 2
                        } else {
                            add(d)
                            i += 1
                        }
                    } else if d == "$" || d == "`" {
                        expand(inQuotes: true)
                    } else {
                        add(d)
                        i += 1
                    }
                }
                if !closed { failed = true }
            case "\\":
                if peek(1) == "\n" {
                    i += 2
                } else if let next = peek(1) {
                    add(next)
                    i += 2
                    escaped = true
                } else {
                    add(c)
                    i += 1
                }
            case "$":
                if peek(1) == "'" {
                    if let decoded = ansiString() {
                        decoded.forEach(add)
                        quoted += 1
                        escaped = true
                    } else if let close = ansiEnd() {
                        addRaw(String(s[i..<close]))
                        i = close
                    } else {
                        failed = true
                    }
                } else if peek(1) == "\"" {
                    i += 1
                } else {
                    expand(inQuotes: false)
                }
            case "`":
                expand(inQuotes: false)
            default:
                if c == "=", !hasEquals, quoted == 0, !opaque, !escaped, pieces.isEmpty {
                    hasEquals = true
                    let appends = literal.hasSuffix("+")
                    let name = appends ? String(literal.dropLast()) : literal
                    if let first = name.first, first == "_" || first.isLetter,
                       name.allSatisfy({ $0 == "_" || $0.isLetter || $0.isNumber }) {
                        add(c)
                        flush()
                        assignment = (name, appends, text.count, pieces.count, false)
                        bare = 0
                        i += 1
                        continue
                    }
                }
                if c == "*" || c == "?" || (c == "[" && !startsWord("[")) {
                    opaque = true
                    nameOpaque = true
                }
                add(c)
                bare += 1
                i += 1
            }
        }
        flush()

        var parsed = Parsed()
        parsed.raw = String(s[start..<i])
        let isOneSubstitution = substitutions == 1 && pieces.count == 1 && pieces[0].isRaw
        parsed.word = ShellSyntax.Word(text: text, isOpaque: opaque, nameIsOpaque: nameOpaque,
                                       isSubstitution: isOneSubstitution, inner: inner)
        if let assignment {
            let value = assignment.opaque ? nil : String(text.dropFirst(assignment.textStart))
            parsed.assignment = (assignment.name, value, assignment.appends)
        }
        parsed.splits = known == 1 && quoted == 0 && bare == 0 && !escaped && pieces.count == 1 && assignment == nil
        parsed.isQuotedText = quoted == 1 && bare == 0 && !escaped && known == 0 && !opaque && assignment == nil

        let spliced = escaped || (quoted > 0 && (bare > 0 || quoted > 1))
        guard spliced || changed else {
            parsed.spelled = parsed.raw
            return parsed
        }
        if parsed.splits {
            parsed.spelled = text
            return parsed
        }
        let head = pieces[..<(assignment?.pieceStart ?? 0)].map(\.text).joined()
        let body = pieces[(assignment?.pieceStart ?? 0)...]
        let plain = body.allSatisfy { piece in
            piece.isRaw || piece.text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "_@%+=:,./~^-".contains($0)) }
        }
        if plain, !body.isEmpty {
            parsed.spelled = head + body.map(\.text).joined()
        } else {
            parsed.spelled = head + "\"" + body.map { piece in
                piece.isRaw ? piece.text : piece.text.reduce(into: "") { result, c in
                    if c == "\\" || c == "\"" || c == "$" || c == "`" { result.append("\\") }
                    result.append(c)
                }
            }.joined() + "\""
        }
        return parsed
    }

    private func arrayEnd(from start: Int) -> Int? {
        guard mayLookAhead(from: start) else { return nil }
        var level = 0
        var index = start
        while index < s.count {
            if s[index] == "(" { level += 1 }
            if s[index] == ")" {
                level -= 1
                if level == 0 { return index + 1 }
            }
            index += 1
        }
        return nil
    }

    private enum Expansion {
        case literal(String)
        case known(String)
        case raw(String, commands: [ShellSyntax.Command], changed: Bool)
    }

    private func expansion(inQuotes: Bool) -> Expansion {
        let start = i
        if s[i] == "`" {
            var index = i + 1
            var code = ""
            while index < s.count, s[index] != "`" {
                if s[index] == "\\", index + 1 < s.count, "`\\$".contains(s[index + 1]) { index += 1 }
                code.append(s[index])
                index += 1
            }
            guard index < s.count else {
                failed = true
                return .literal("")
            }
            i = index + 1
            let raw = String(s[start..<i])
            guard depth < Self.maxDepth else { return .raw(raw, commands: [], changed: false) }
            let inner = Reader(code, variables: variables, folder: folder, filled: filled, depth: depth + 1)
            guard inner.run() else { return .raw(raw, commands: [], changed: false) }
            pipelines.append(contentsOf: inner.pipelines)
            commands.append(contentsOf: inner.commands)
            return inner.out == code
                ? .raw(raw, commands: inner.commands, changed: false)
                : .raw("$(" + inner.out + ")", commands: inner.commands, changed: true)
        }
        guard let next = peek(1) else {
            i += 1
            return .literal("$")
        }
        if next == "(" {
            if peek(2) == "(", let close = arithmeticEnd(from: i + 3) {
                i = close
                return .raw(String(s[start..<i]), commands: [], changed: false)
            }
            i += 2
            let saved = out
            let outerFolder = folder
            out = ""
            let commands = list(.paren)
            folder = outerFolder
            let spelled = out
            out = saved
            guard !failed, peek() == ")" else {
                failed = true
                return .literal("")
            }
            let written = String(s[(start + 2)..<i])
            i += 1
            return .raw("$(" + spelled + ")", commands: commands, changed: spelled != written)
        }
        if next == "{" {
            var level = 0
            var index = i + 1
            while index < s.count {
                if s[index] == "{" { level += 1 }
                if s[index] == "}" {
                    level -= 1
                    if level == 0 { break }
                }
                index += 1
            }
            guard index < s.count else {
                failed = true
                return .literal("")
            }
            let name = String(s[(i + 2)..<index])
            i = index + 1
            if let value = filled.take(variables[name]) { return .known(value) }
            return .raw(String(s[start..<i]), commands: [], changed: false)
        }
        if next == "_" || next.isLetter {
            var index = i + 1
            while index < s.count, s[index] == "_" || (s[index].isASCII && (s[index].isLetter || s[index].isNumber)) { index += 1 }
            let name = String(s[(i + 1)..<index])
            i = index
            if let value = filled.take(variables[name]) { return .known(value) }
            return .raw("$" + name, commands: [], changed: false)
        }
        if next.isNumber || "@*#?$!-".contains(next) {
            i += 2
            return .raw(String(s[start..<i]), commands: [], changed: false)
        }
        i += 1
        return .literal("$")
    }

    private func ansiEnd() -> Int? {
        var index = i + 2
        while index < s.count, s[index] != "'" { index += s[index] == "\\" ? 2 : 1 }
        return index < s.count ? index + 1 : nil
    }

    /// `$'…'` with its escapes decoded, when what it spells is plain visible ASCII. One holding
    /// a newline or tab (`IFS=$'\n'`) is left as written.
    private func ansiString() -> String? {
        var index = i + 2
        var decoded = ""
        func hex(_ maxDigits: Int) -> UInt32? {
            var value: UInt32 = 0
            var digits = 0
            while digits < maxDigits, index < s.count, let digit = s[index].hexDigitValue {
                value = value * 16 + UInt32(digit)
                index += 1
                digits += 1
            }
            return digits > 0 ? value : nil
        }
        while index < s.count, s[index] != "'" {
            guard s[index] == "\\", index + 1 < s.count else {
                decoded.append(s[index])
                index += 1
                continue
            }
            let c = s[index + 1]
            index += 2
            switch c {
            case "x":
                guard let value = hex(2), let scalar = UnicodeScalar(value) else { return nil }
                decoded.append(Character(scalar))
            case "u", "U":
                guard let value = hex(c == "u" ? 4 : 8), let scalar = UnicodeScalar(value) else { return nil }
                decoded.append(Character(scalar))
            case "0"..."7":
                var value = UInt32(c.wholeNumberValue ?? 0)
                var digits = 1
                while digits < 3, index < s.count, let digit = s[index].wholeNumberValue, digit < 8 {
                    value = value * 8 + UInt32(digit)
                    index += 1
                    digits += 1
                }
                guard let scalar = UnicodeScalar(value) else { return nil }
                decoded.append(Character(scalar))
            case "\\", "'", "\"", "?":
                decoded.append(c)
            default:
                return nil
            }
        }
        guard index < s.count,
              decoded.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value < 0x7F }) else { return nil }
        i = index + 1
        return decoded
    }
}
