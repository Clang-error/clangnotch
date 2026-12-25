import Foundation

/// Every text the apps put through `L` has a Simplified Chinese entry, or a reason here why not,
/// and every entry places the values its English text has. Missing entries are translated in one
/// batch for a release, so they fail only with `CHINESE_REQUIRED`, which `tools/release.sh` sets.
@main
struct ChineseChecks {
    struct App {
        let name: String
        let folders: [String]
        let table: String
        let strings: [String: String]
    }

    static let apps = [
        App(name: "Mac", folders: ["ClangNotch"], table: "ClangNotch/Shared/SimplifiedChinese.swift",
            strings: SimplifiedChinese.strings),
        App(name: "phone", folders: ["ClangNotchMobile/Sources", "ClangNotchMobile/Shared"],
            table: "ClangNotchMobile/Sources/MobileSimplifiedChinese.swift", strings: MobileSimplifiedChinese.strings),
        App(name: "Live Activity", folders: ["ClangNotchMobile/Widgets", "ClangNotchMobile/Shared"],
            table: "ClangNotchMobile/Widgets/WidgetSimplifiedChinese.swift", strings: WidgetSimplifiedChinese.strings),
    ]

    /// Texts that stay English in Chinese, by key.
    static let staysEnglish: [String: String] = [
        "en": "asks which language is shown",
    ]

    /// Calls whose texts are not literals, by file and English argument.
    static let madeElsewhere: [String: String] = [
        "EnglishText.swift EnglishText(stringLiteral: String(english))": "L itself",
        "SettingsIndex.swift english": "written in W(…), see pairs",
        "AgentSettingsView.swift titles.english": "written in return (…), see pairs",
        "ReleaseNotes.swift part(of: notes, korean: false)": "release notes come in Korean and English",
        "PassedAnswer.swift Self.allNotes[1]": "goes to the agent, and is found again by its Korean or English text",
        "MonthName.swift english.shortMonthSymbols[month - 1]": "see months",
        "StatusView.swift english.shortMonthSymbols[month - 1]": "see months",
        "AgentPages.swift Calendar.current.shortMonthSymbols[month - 1]": "see months",
        "ActivityStatistics.swift calendar.shortMonthSymbols[numbers[$0] - 1]": "see months",
    ]

    /// The calendar's names, which no source spells out.
    static let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]

    /// Pairs written as `name("한국어", "English")` that reach `L` through a variable.
    static let pairs = ["SettingsIndex.swift": "W", "AgentSettingsView.swift": "return"]

    static func main() throws {
        checkScanner()
        checkLookup()

        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        var problems: [String] = []
        var usedExceptions: Set<String> = []
        for app in apps {
            var keys: Set<String> = []
            var missing: [String: String] = [:]
            for file in app.folders.flatMap({ swiftFiles(in: root.appendingPathComponent($0)) }) {
                let name = file.lastPathComponent
                for call in Scanner.calls(in: try String(contentsOf: file, encoding: .utf8), pair: pairs[name]) {
                    let place = "\(app.name) \(name):\(call.line)"
                    switch call.english {
                    case .made(let source):
                        if madeElsewhere["\(name) \(source)"] != nil {
                            usedExceptions.insert("\(name) \(source)")
                        } else {
                            problems.append("\(place): L takes \(source), which no entry can be found for. "
                                            + "Write the text as one literal in the call, or add it to madeElsewhere with a reason")
                        }
                    case .texts(let texts):
                        for text in texts {
                            if staysEnglish[text.key] != nil { usedExceptions.insert(text.key); continue }
                            guard text.key.hasWords else { continue }
                            for value in text.values where value.isEnglish && !value.isPluralEnding {
                                problems.append("\(place): the value \(value.source) in \"\(text.key)\" stays English in Chinese. "
                                                + "Put it through L, or write one text for each case")
                            }
                            keys.insert(text.key)
                            if let chinese = app.strings[text.key] {
                                if let wrong = placeholderProblem(text, chinese) { problems.append("\(place): \"\(text.key)\" → \"\(chinese)\" \(wrong)") }
                            } else if missing[text.key] == nil {
                                missing[text.key] = "\(place): \(call.korean) → \"\(text.key.escaped)\" has no entry in \(app.table)"
                            }
                        }
                    }
                }
            }
            if ProcessInfo.processInfo.environment["CHINESE_REQUIRED"] != nil {
                problems += missing.values.sorted()
            } else if !missing.isEmpty {
                print("ChineseChecks: \(missing.count) \(app.name) texts wait for the release's translation")
            }
            if app.name != "Live Activity" {
                problems += months.filter { app.strings[$0] == nil }.map { "\(app.name): the month \"\($0)\" has no entry in \(app.table)" }
            }
            precondition(keys.count > (app.name == "Live Activity" ? 5 : 300), "\(app.name): only \(keys.count) texts found, the scanner misses calls")
            for (key, chinese) in app.strings where chinese.isEmpty { problems.append("\(app.name): \"\(key)\" has an empty entry") }
        }
        for exception in Set(staysEnglish.keys).union(madeElsewhere.keys).subtracting(usedExceptions).sorted() {
            problems.append("The exception \"\(exception)\" matches no text any more")
        }
        guard problems.isEmpty else {
            print(problems.joined(separator: "\n"))
            print("ChineseChecks: \(problems.count) problems")
            exit(1)
        }
        checkCalls()
        print("ChineseChecks: all passed")
    }

    static func swiftFiles(in folder: URL) -> [URL] {
        let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)!
        return files.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }.sorted { $0.path < $1.path }
    }

    /// nil when the entry uses each value of the text, but none of a plural's endings, and the same
    /// printf specifiers.
    static func placeholderProblem(_ text: Scanner.Text, _ chinese: String) -> String? {
        let used = matches("%[0-9]+\\$@", chinese)
        for (index, value) in text.values.enumerated() {
            let placeholder = "%\(index + 1)$@"
            if value.isPluralEnding, used.contains(placeholder) { return "uses \(placeholder), an English plural ending" }
            if !value.isPluralEnding, !used.contains(placeholder) { return "lacks \(placeholder)" }
        }
        if let unknown = used.first(where: { Int($0.dropFirst().dropLast(2))! > text.values.count }) { return "uses \(unknown), which the text lacks" }
        let printf = "%(?:\\.[0-9]+)?(?:l*d|f|@|%)"
        return matches(printf, text.key).sorted() == matches(printf, chinese).sorted() ? nil : "has other format specifiers"
    }

    static func matches(_ pattern: String, _ text: String) -> [String] {
        let range = NSRange(text.startIndex..., in: text)
        return try! NSRegularExpression(pattern: pattern).matches(in: text, range: range).map { String(text[Range($0.range, in: text)!]) }
    }

    static func checkLookup() {
        func english(_ text: EnglishText) -> EnglishText { text }
        func left(_ count: Int, _ name: String?) -> EnglishText { "\(count) left of \(name ?? "")\(count == 1 ? "" : "s")" }
        let name: String? = "a"
        let left = left(3, name)
        precondition(left.text == "3 left of as" && left.key == "%1$@ left of %2$@%3$@", "\(left)")
        let odd: [EnglishText] = ["\(1.0)|\(name as Any)|\([1, 2])|\("x".prefix(1))", "100% \n\t"]
        precondition(odd.map(\.text) == ["\(1.0)|\(name as Any)|\([1, 2])|\("x".prefix(1))", "100% \n\t"], "English as String writes it")
        let table = [left.key: "%2$@ 剩余 %1$@，100%", "%1$@": "%1$@ %2$@ %", "plain": "%1$@"]
        precondition(left.translated(by: table) == "a 剩余 3，100%", left.translated(by: table))
        precondition(english("\("%1$@")").translated(by: table) == "%1$@ %2$@ %", "A value is not filled again")
        precondition(english("plain").translated(by: table) == "%1$@" && english("no \(1)").translated(by: table) == "no 1")
    }

    /// Which of the two `L` a call gets is the compiler's choice.
    static func checkCalls() {
        func spoken(_ language: String, _ count: Int, _ name: String) -> [String] {
            // The registration domain lives in this process only, so no saved setting changes.
            UserDefaults.standard.register(defaults: ["settingsLanguage": language])
            return [L("설정", "Settings"), L("설정", name), L("파일 \(count)개", "\(count) files"),
                    L("\(count)건", count == 1 ? "1 event" : "\(count) events"),
                    L("셸 \(count)개 기다리는 중", "Waiting on \(count) shell\(count == 1 ? "" : "s")"),
                    [count].map { L("버전 \($0)", "Version \($0)") }[0],
                    L("오늘 · 12월", "Today · \(L("12월", "Dec"))"), L("없음", "No such text \(count)")]
        }
        precondition(spoken("ko", 3, "Settings") == ["설정", "설정", "파일 3개", "3건", "셸 3개 기다리는 중", "버전 3", "오늘 · 12월", "없음"])
        precondition(spoken("en", 3, "Settings") == ["Settings", "Settings", "3 files", "3 events", "Waiting on 3 shells", "Version 3",
                                                     "Today · Dec", "No such text 3"])
        let chinese = spoken("zh-Hans", 3, "Settings")
        precondition(chinese == ["设置", "设置", "3 个文件", "3 次活动", "正在等待 3 个 Shell", "版本 3", "今天 · 12月", "No such text 3"], "\(chinese)")
    }

    static func checkScanner() {
        let source = #"""
        // L("주석", "comment") and /* L("a", "b") */
        let a = L("하나", "One \(n) of \(L("둘", "two"))\(n == 1 ? "" : "s")")
        Text(on ? L("켬", "On\n") : model.L("x", "y"))
        L(n > 0 ? "a" : "b", n > 0 ? "Some" : m == "k" ? "Few" : "None") + L("가"
            + "나", "Joined " + "text")
        L("다", String(format: "%d", n)); L("라", "x \(n)" + tail); "\(L("마", "Inside"))"; URL("L(")
        L("바", "Named \(word ?? "unknown") \(on ? "on" : "off") \(n > 1 ? "\(n) lines" : a["b"])")
        L("사", """
            Two \
            lines
              here
            """)
        """#
        var found: [String] = []
        for call in Scanner.calls(in: source, pair: nil) {
            switch call.english {
            case .made(let text): found.append("\(call.line) made \(text)")
            case .texts(let texts): found += texts.map { "\(call.line) \($0.key)" + $0.values.map { $0.isPluralEnding ? "p" : $0.isEnglish ? "e" : "" }.joined() }
            }
        }
        let expected = ["2 two", "2 One %1$@ of %2$@%3$@p", "3 On\n", "4 Some", "4 Few", "4 None", "4 Joined text",
                        "6 made String(format: \"%d\", n)", "6 made \"x \\(n)\" + tail", "6 Inside", "7 Named %1$@ %2$@ %3$@eee",
                        "8 Two lines\n  here"]
        precondition(found == expected, "Scanner found \(found)")
        let text = Scanner.Text(key: "%1$@ file%2$@", values: [.init(source: "n", words: []), .init(source: "n == 1 ? \"\" : \"s\"", words: ["", "s"])])
        precondition(placeholderProblem(text, "%1$@ 个文件") == nil)
        precondition(placeholderProblem(text, "文件") != nil && placeholderProblem(text, "%1$@ 个文件%2$@") != nil
                     && placeholderProblem(text, "%1$@ %3$@") != nil && placeholderProblem(text, "%1$@ %d") != nil)
    }
}

/// Finds the `L("한국어", "English")` calls of a Swift source, inside other strings' values too.
struct Scanner {
    struct Value {
        let source: String
        /// The words of a choice written out in it: `on ? "on" : "off"`, `name ?? "unknown"`.
        let words: [String]
        /// `n == 1 ? "" : "s"` and the like, which Chinese leaves out.
        var isPluralEnding: Bool {
            isEnglish && !words.contains { $0.contains("%1$@") } && source.range(of: "([=!]=|>) ?1 ?\\?", options: .regularExpression) != nil
        }
        var isEnglish: Bool { words.contains(where: \.hasWords) }
    }
    struct Text {
        var key = ""
        var values: [Value] = []
    }
    enum English {
        case texts([Text])
        case made(String)
    }
    struct Call {
        let line: Int
        let korean: String
        let english: English
    }
    private enum Token {
        case text(Text)
        case mark(Character)
        case code
    }

    private let source: [Character]
    private let pair: String?
    private var at = 0
    private var calls: [Call] = []

    static func calls(in source: String, pair: String?) -> [Call] {
        var scanner = Scanner(source: Array(source), pair: pair)
        while scanner.at < scanner.source.count {
            _ = scanner.argument()
            scanner.at += 1
        }
        return scanner.calls
    }

    private init(source: [Character], pair: String?) {
        self.source = source
        self.pair = pair
    }

    private func starts(_ text: String) -> Bool {
        at + text.count <= source.count && zip(source[at...], text).allSatisfy(==)
    }

    /// Reads up to the comma or closing bracket that ends an argument.
    private mutating func argument() -> [Token] {
        var tokens: [Token] = []
        while at < source.count {
            let character = source[at]
            if starts("//") {
                while at < source.count, !source[at].isNewline { at += 1 }
            } else if starts("/*") {
                while at < source.count, !starts("*/") { at += 1 }
                at += 2
            } else if character == "\"" || starts("#\"") || starts("##\"") {
                tokens.append(.text(string()))
            } else if ")]},".contains(character) {
                return tokens
            } else if "([{".contains(character) {
                brackets()
                tokens.append(.code)
            } else if character.isLetter || character == "_" {
                word()
                tokens.append(.code)
            } else if starts("??") {
                at += 2
                tokens.append(.code)
            } else {
                if !character.isWhitespace {
                    // `a?.b` is no choice.
                    let chains = character == "?" && !(at + 1 < source.count && source[at + 1].isWhitespace)
                    tokens.append(chains ? .code : "?:+".contains(character) ? .mark(character) : .code)
                }
                at += 1
            }
        }
        return tokens
    }

    private mutating func brackets() {
        at += 1
        while at < source.count {
            _ = argument()
            guard at < source.count else { return }
            at += 1
            if source[at - 1] != "," { return }
        }
    }

    private mutating func word() {
        let start = at
        while at < source.count, source[at].isLetter || source[at].isNumber || source[at] == "_" { at += 1 }
        let name = String(source[start..<at])
        let member = start > 0 && source[start - 1] == "."
        let declared = start >= 5 && String(source[(start - 5)..<start]) == "func "
        guard name == "L" || name == pair, !member, !declared else { return }
        let line = 1 + source[..<start].reduce(0) { $0 + ($1.isNewline ? 1 : 0) }
        let opening = at
        if name == pair, at < source.count, source[at] == " " { at += 1 }
        guard at < source.count, source[at] == "(" else { at = opening; return }
        at += 1
        let koreanStart = at
        let korean = argument()
        guard at < source.count, source[at] == "," else { at = opening; return }
        let koreanSource = trimmed(koreanStart..<at)
        if name == pair, !korean.contains(where: { if case .text = $0 { true } else { false } }) { return }
        at += 1
        let englishStart = at
        let english = argument()
        let englishSource = trimmed(englishStart..<at)
        while at < source.count, source[at] == "," {
            at += 1
            _ = argument()
        }
        at += 1
        calls.append(Call(line: line, korean: koreanSource, english: Self.texts(english[...]).map(English.texts) ?? .made(englishSource)))
    }

    private func trimmed(_ range: Range<Int>) -> String {
        String(source[range]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The texts an argument can be: one literal, plain literals joined, or a choice between those.
    private static func texts(_ tokens: ArraySlice<Token>) -> [Text]? {
        func position(of wanted: Character, in tokens: ArraySlice<Token>) -> Int? {
            tokens.firstIndex { if case .mark(wanted) = $0 { true } else { false } }
        }
        if let question = position(of: "?", in: tokens) {
            guard let colon = position(of: ":", in: tokens[(question + 1)...]),
                  let first = texts(tokens[(question + 1)..<colon]), let second = texts(tokens[(colon + 1)...]) else { return nil }
            return first + second
        }
        var joined: Text?
        for (offset, token) in tokens.enumerated() {
            switch token {
            case .text(let text) where offset.isMultiple(of: 2):
                guard tokens.count == 1 || text.values.isEmpty else { return nil }
                joined = Text(key: (joined?.key ?? "") + text.key, values: text.values)
            case .mark("+") where !offset.isMultiple(of: 2): continue
            default: return nil
            }
        }
        return joined.map { [$0] }
    }

    private mutating func string() -> Text {
        var hashes = ""
        while source[at] == "#" { hashes += "#"; at += 1 }
        let quotes = starts("\"\"\"") ? "\"\"\"" : "\""
        at += quotes.count
        let escape = "\\" + hashes
        var text = Text()
        while at < source.count, !starts(quotes + hashes) {
            guard starts(escape) else {
                text.key.append(source[at])
                at += 1
                continue
            }
            at += escape.count
            guard at < source.count else { break }
            let escaped = source[at]
            if escaped == "(" {
                at += 1
                let start = at
                var words: [String] = []
                for token in argument() {
                    if case .mark("?") = token { words = [] }
                    if case .text(let text) = token { words.append(text.key) }
                }
                text.values.append(Value(source: trimmed(start..<at), words: words))
                at += 1
                text.key += "%\(text.values.count)$@"
            } else if escaped == "u" {
                let digits = source[(at + 2)...].prefix { $0 != "}" }
                text.key.unicodeScalars.append(Unicode.Scalar(UInt32(String(digits), radix: 16)!)!)
                at = digits.endIndex + 1
            } else if escaped.isNewline {
                text.key += "\u{0}"
                at += 1
            } else {
                text.key.append(["n": "\n", "t": "\t", "r": "\r", "0": "\0"][escaped] ?? escaped)
                at += 1
            }
        }
        at += quotes.count + hashes.count
        if quotes.count == 3 { text.key = Self.unindented(text.key) }
        return text
    }

    /// Takes off the first newline and the closing quotes' line with its indentation; "\0" marks a
    /// line that goes on in the next.
    private static func unindented(_ text: String) -> String {
        let lines = text.replacingOccurrences(of: "\u{0}", with: "\u{0}\n").components(separatedBy: "\n").dropFirst()
        let indentation = lines.last?.count ?? 0
        return lines.dropLast().map { String($0.dropFirst(indentation)) }.joined(separator: "\n").replacingOccurrences(of: "\u{0}\n", with: "")
    }
}

extension String {
    /// Whether anything is left to translate beside the values.
    var hasWords: Bool {
        replacingOccurrences(of: "%(?:[0-9]+\\$@|(?:\\.[0-9]+)?(?:l*d|f|@))", with: "", options: .regularExpression)
            .contains(where: \.isLetter)
    }

    var escaped: String {
        replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"").replacingOccurrences(of: "\n", with: "\\n")
    }
}
