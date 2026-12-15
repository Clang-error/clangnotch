import Foundation

/// An option a script takes, read from its text without running it.
struct TrayOption: Equatable, Hashable {
    /// What goes into the field: the long form when the script has one.
    let name: String
    var aliases: [String] = []
    var takesValue = false
    /// " " or "=" between the option and its value.
    var joiner = " "
    var defaultValue: String?
    var help: String?

    /// The text a chip puts into the field.
    /// The default goes in quoted when the shell would split or expand it.
    var insertion: String {
        guard takesValue else { return name }
        guard let value = defaultValue, !value.isEmpty else { return name + joiner }
        let plain = value.allSatisfy { $0.isLetter || $0.isNumber || "-_./:,+@%".contains($0) }
        return name + joiner + (plain ? value : "'" + value.replacingOccurrences(of: "'", with: #"'\''"#) + "'")
    }

    var allNames: [String] { [name] + aliases }
}

struct TrayOptionScan: Equatable {
    var options: [TrayOption] = []
    /// The script's usage forms, one per line.
    var usage: String?
}

/// Reads the options a script declares: argparse, optparse and click calls, `getopts` strings,
/// `case` labels in an argument loop, and usage lines (`# name list`, `usage: name [sub|main] [-x VALUE]`)
/// with their subcommands, choices and brackets, and `#  -x  help` comment lines. Nothing is run;
/// what isn't written in one of these forms isn't found.
enum TrayOptionScanner {
    static let maxBytes = 128 * 1024

    static func scan(file url: URL) -> TrayOptionScan {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return TrayOptionScan() }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: maxBytes), !data.prefix(4096).contains(0) else { return TrayOptionScan() }
        return scan(String(decoding: data, as: UTF8.self), name: url.lastPathComponent)
    }

    /// `name`: the script's file name, for a usage line written as `# name [-x VALUE] …`.
    static func scan(_ text: String, name: String? = nil) -> TrayOptionScan {
        var found: [TrayOption] = []
        // One entry per option: a new one that names two entries (`-q, --quality` after `-q` and
        // `--quality` came apart) joins them.
        func add(_ option: TrayOption) {
            let names = Set(option.allNames)
            let overlapping = found.indices.filter { !names.isDisjoint(with: found[$0].allNames) }
            guard let first = overlapping.first else {
                found.append(option)
                return
            }
            var merged = found[first]
            for other in overlapping.dropFirst().map({ found[$0] }) + [option] {
                merged.takesValue = merged.takesValue || other.takesValue
                if merged.joiner == " " { merged.joiner = other.joiner }
                merged.defaultValue = merged.defaultValue ?? other.defaultValue
                merged.help = merged.help ?? other.help
                for alias in other.allNames where !merged.allNames.contains(alias) { merged.aliases.append(alias) }
            }
            found[first] = merged
            for index in overlapping.dropFirst().reversed() { found.remove(at: index) }
        }
        let forms = usageForms(text, name: name)
        words(forms, text: text).forEach(add)
        pythonCalls(text).forEach(add)
        argvTests(text).forEach(add)
        getopts(text).forEach(add)
        caseLabels(text).forEach(add)
        forms.forEach { bracketed($0.form).forEach(add) }
        commentLines(text).forEach(add)
        let options = found
            .filter { !$0.allNames.contains("-h") && !$0.allNames.contains("--help") }
            .map(preferLong)
        return TrayOptionScan(options: options, usage: forms.isEmpty ? nil : forms.map(\.form).joined(separator: "\n"))
    }

    private static func preferLong(_ option: TrayOption) -> TrayOption {
        guard !option.name.hasPrefix("--"), let long = option.aliases.first(where: { $0.hasPrefix("--") }) else { return option }
        var swapped = option
        swapped.aliases = [option.name] + option.aliases.filter { $0 != long }
        return TrayOption(name: long, aliases: swapped.aliases, takesValue: option.takesValue, joiner: option.joiner,
                          defaultValue: option.defaultValue, help: option.help)
    }

    private static let optionName = #"-{1,2}[A-Za-z0-9][A-Za-z0-9_-]*"#

    private static func matches(_ pattern: String, in text: String, options: NSRegularExpression.Options = []) -> [[String?]] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { match in
            (0..<match.numberOfRanges).map { index in
                let range = match.range(at: index)
                return range.location == NSNotFound ? nil : ns.substring(with: range)
            }
        }
    }

    // MARK: Python

    private static func pythonCalls(_ text: String) -> [TrayOption] {
        var options: [TrayOption] = []
        let ns = text as NSString
        guard let regex = try? NSRegularExpression(pattern: #"\b(add_argument|add_option|option)\s*\("#) else { return [] }
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let start = match.range.location + match.range.length
            guard let body = callBody(ns, from: start) else { continue }
            let names = leadingStrings(body).filter { $0.range(of: "^\(optionName)$", options: .regularExpression) != nil }
            guard let first = names.first else { continue }
            let flag = !matches(#"action\s*=\s*['"](store_true|store_false|store_const|count|help|version)['"]|is_flag\s*=\s*True|nargs\s*=\s*0\b"#, in: body).isEmpty
            var option = TrayOption(name: first, aliases: Array(names.dropFirst()), takesValue: !flag)
            if !flag, let value = matches(#"\bdefault\s*=\s*([^,\n)]+)"#, in: body).first?[1] {
                let trimmed = value.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
                if !trimmed.isEmpty, trimmed != "None" { option.defaultValue = trimmed }
            }
            if let help = matches(#"\bhelp\s*=\s*(['"])(.*?)\1"#, in: body).first?[2] {
                option.help = help.replacingOccurrences(of: #"\s*\(?default:?\s*%\(default\)s\)?"#, with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespaces)
            }
            options.append(option)
        }
        return options
    }

    /// `"--all" in sys.argv[1:]`, `dry = "--dry" in args`, `sys.argv[1] == "--check"`.
    private static func argvTests(_ text: String) -> [TrayOption] {
        let pattern = #"['"](\#(optionName))['"]\s+(?:not\s+)?in\s+(?:sys\.argv|argv|args)\b|\b(?:sys\.argv|argv|args)\[\d+\]\s*==\s*['"](\#(optionName))['"]"#
        return matches(pattern, in: text).compactMap { match in (match[1] ?? match[2]).map { TrayOption(name: $0) } }
    }

    /// The call's text up to its closing parenthesis, skipping parentheses inside strings.
    private static func callBody(_ ns: NSString, from start: Int) -> String? {
        var depth = 1
        var quote: unichar?
        var index = start
        let limit = min(ns.length, start + 2000)
        while index < limit {
            let c = ns.character(at: index)
            if let q = quote {
                if c == 92 { index += 1 } else if c == q { quote = nil }
            } else if c == 39 || c == 34 {
                quote = c
            } else if c == 40 {
                depth += 1
            } else if c == 41 {
                depth -= 1
                if depth == 0 { return ns.substring(with: NSRange(location: start, length: index - start)) }
            }
            index += 1
        }
        return nil
    }

    private static func leadingStrings(_ body: String) -> [String] {
        var result: [String] = []
        var rest = Substring(body)
        while true {
            rest = rest.drop(while: { $0 == " " || $0 == "\n" || $0 == "\t" })
            guard let q = rest.first, q == "'" || q == "\"" else { break }
            let inner = rest.dropFirst()
            guard let end = inner.firstIndex(of: q) else { break }
            result.append(String(inner[..<end]))
            rest = inner[inner.index(after: end)...].drop(while: { $0 == " " })
            guard rest.first == "," else { break }
            rest = rest.dropFirst()
        }
        return result
    }

    // MARK: Shell

    private static func getopts(_ text: String) -> [TrayOption] {
        var options: [TrayOption] = []
        for match in matches(#"\bgetopts\s+(['"]?):?([A-Za-z0-9:]+)\1"#, in: text) {
            guard let spec = match[2] else { continue }
            let chars = Array(spec)
            for (index, c) in chars.enumerated() where c != ":" {
                options.append(TrayOption(name: "-\(c)", takesValue: index + 1 < chars.count && chars[index + 1] == ":"))
            }
        }
        return options
    }

    /// `-q|--quality) QUALITY=$2; shift 2 ;;` and `--quality=*)` in a `case` over the arguments.
    private static func caseLabels(_ text: String) -> [TrayOption] {
        guard text.range(of: #"\bcase\b[^\n]*\bin\b"#, options: .regularExpression) != nil else { return [] }
        let lines = text.replacingOccurrences(of: ";;", with: ";;\n").components(separatedBy: "\n")
        let label = #"^\s*\(?\s*((?:\#(optionName)(?:=\*)?)(?:\s*\|\s*\#(optionName)(?:=\*)?)*)\s*\)(.*)$"#
        guard let regex = try? NSRegularExpression(pattern: label) else { return [] }
        var options: [TrayOption] = []
        for (index, line) in lines.enumerated() {
            let ns = line as NSString
            guard let match = regex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { continue }
            let pattern = ns.substring(with: match.range(at: 1))
            let parts = pattern.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
            let equals = parts.contains { $0.hasSuffix("=*") }
            let names = parts.map { $0.hasSuffix("=*") ? String($0.dropLast(2)) : $0 }
            var bodyLines = [ns.substring(with: match.range(at: 2))]
            var next = index + 1
            while !(bodyLines.last ?? "").contains(";;"), next < lines.count, next < index + 12 {
                bodyLines.append(lines[next])
                next += 1
            }
            let body = bodyLines.joined(separator: "\n")
            let usesNext = body.range(of: #"shift\s+2|\$\{?2\b"#, options: .regularExpression) != nil
            var unique: [String] = []
            for name in names where !unique.contains(name) { unique.append(name) }
            let takesValue = equals || usesNext
            let joiner = equals && !usesNext ? "=" : " "
            // `-n|--count)` is one option by two names; `--en|--ja|--zh)` or `--language|--jobs)` are
            // options handled by one branch.
            let longs = unique.filter { $0.hasPrefix("--") }
            if longs.count > 1 {
                options += longs.map { TrayOption(name: $0, takesValue: takesValue, joiner: joiner) }
            } else if let first = unique.first {
                options.append(TrayOption(name: first, aliases: Array(unique.dropFirst()), takesValue: takesValue, joiner: joiner))
            }
        }
        return options
    }

    // MARK: Usage and comments

    /// `#   alarm list   예약된 알람 보기` and `usage: $name [host] [sub|main|all]`: what follows the
    /// script's name, and the description after two spaces.
    private static func usageForms(_ text: String, name: String?) -> [(form: String, help: String?)] {
        let head = text.components(separatedBy: "\n").prefix(80)
        var forms: [String] = []
        if let name {
            let start = #"^\s*#\s+"# + NSRegularExpression.escapedPattern(for: name) + #"(?:\s+|$)"#
            for line in head {
                guard let range = line.range(of: start, options: .regularExpression) else { continue }
                forms.append(String(line[range.upperBound...]))
            }
        }
        if forms.isEmpty {
            for line in head {
                guard let range = line.range(of: #"(?i)\busage:\s*"#, options: .regularExpression) else { continue }
                var rest = String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                rest = rest.trimmingCharacters(in: CharacterSet(charactersIn: "\"'`"))
                rest = rest.replacingOccurrences(of: #"^(?:\$\{?0##\*/\}?|\$\(basename "?\$0"?\)|\$\{?[A-Za-z_]+\}?|%\(prog\)s|"# +
                                                 NSRegularExpression.escapedPattern(for: name ?? "\u{0}") + #")(?=\s|$)"#,
                                                 with: "", options: .regularExpression)
                rest = rest.replacingOccurrences(of: #"["'`]?\s*(>&2|1>&2)?\s*;?\s*(exit\b.*)?$"#, with: "", options: .regularExpression)
                if !rest.trimmingCharacters(in: .whitespaces).isEmpty { forms.append(rest) }
            }
        }
        var seen: Set<String> = []
        return forms.compactMap { line in
            let parts = line.trimmingCharacters(in: .whitespaces).components(separatedBy: "  ")
            var form = parts[0].trimmingCharacters(in: .whitespaces)
            var help = parts.dropFirst().joined(separator: " ").trimmingCharacters(in: .whitespaces)
            // `status: estimated %, Wh drawn` names a subcommand, then says what it does.
            if let label = form.range(of: #"^[a-z][a-z0-9_-]*:(?=\s|$)"#, options: .regularExpression) {
                help = String(form[label.upperBound...]).trimmingCharacters(in: .whitespaces)
                form = String(form[..<form.index(before: label.upperBound)])
            }
            help = help.replacingOccurrences(of: #"^#\s*"#, with: "", options: .regularExpression)
            guard !form.isEmpty, isArguments(form), seen.insert(form).inserted else { return nil }
            return (form, help.isEmpty ? nil : help)
        }
    }

    /// A form, not a sentence: `# name — what it does`, `# name 녹화 시작` and
    /// `# name sessions whose network error is …` describe the script.
    private static func isArguments(_ form: String) -> Bool {
        guard let first = form.first, !"—–#(".contains(first), !form.hasPrefix("- ") else { return false }
        let bare = matches(#"\[[^\]]*\]|<[^>]*>|\S+"#, in: form).compactMap { $0[0] }
            .filter { !$0.hasPrefix("[") && !$0.hasPrefix("<") && !$0.hasPrefix("-") }
        if bare.contains(where: { $0.unicodeScalars.contains { $0.value > 0x7F } }) { return false }
        return bare.filter { $0.range(of: word, options: .regularExpression) != nil }.count <= 2
    }

    private static let word = #"^[a-z][a-z0-9_-]*$"#

    /// Words a usage form takes as they are: a subcommand (`list`, `cancel`) and the lowercase
    /// choices in `[sub|main|all]` or `<ID|all>`. A lone `[host]` or `<file>` names a value, not a word.
    private static func words(_ forms: [(form: String, help: String?)], text: String) -> [TrayOption] {
        var options: [TrayOption] = []
        for (form, help) in forms {
            var leading = true
            let tokens = matches(#"\[[^\]]*\]|<[^>]*>|\S+"#, in: form).compactMap { $0[0] }
            for (index, token) in tokens.enumerated() {
                if token.hasPrefix("[") || token.hasPrefix("<") {
                    leading = false
                    let inner = token.dropFirst().dropLast()
                    let choices = inner.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
                    // `[--source-language ja|en]` is an option and its values, read by `bracketed`.
                    guard choices.count > 1, !choices.contains(where: { $0.hasPrefix("-") && $0.contains(" ") }) else { continue }
                    for choice in choices {
                        if choice.range(of: "^\(optionName)$", options: .regularExpression) != nil {
                            options.append(TrayOption(name: choice))
                        } else if choice.range(of: word, options: .regularExpression) != nil {
                            options.append(TrayOption(name: choice))
                        }
                    }
                } else if token.range(of: word, options: .regularExpression) != nil {
                    // The description belongs to the form's first word (`alarm cancel <ID>  취소`).
                    options.append(TrayOption(name: token, help: leading ? help : nil))
                    leading = false
                } else if token.range(of: "^\(optionName)$", options: .regularExpression) != nil {
                    // `--no-build [분]`, `start --new [PCT]`: an option written outside brackets;
                    // `--need <name>` or `--wait SEC` take a value.
                    let next = index + 1 < tokens.count ? tokens[index + 1] : ""
                    let value = next.hasPrefix("<") || next.range(of: #"^[A-Z][A-Z0-9_]*$"#, options: .regularExpression) != nil
                    options.append(TrayOption(name: token, takesValue: value, help: leading ? help : nil))
                    leading = false
                } else {
                    leading = false
                }
            }
        }
        // `#   sub     secondary monitor` describes a choice.
        let head = text.components(separatedBy: "\n").prefix(60)
        return options.map { option in
            guard option.help == nil else { return option }
            var described = option
            let pattern = #"^\s*#\s+"# + NSRegularExpression.escapedPattern(for: option.name) + #"\s{2,}(\S.*)$"#
            if let line = head.first(where: { $0.range(of: pattern, options: .regularExpression) != nil }) {
                described.help = matches(pattern, in: line).first?[1]?.trimmingCharacters(in: .whitespaces)
            }
            return described
        }
    }

    private static func bracketed(_ usage: String) -> [TrayOption] {
        matches(#"\[\s*(\#(optionName))(?:(\s|=)([^\]\s|-][^\]]*?))?\s*\]"#, in: usage).compactMap { match in
            guard let name = match[1] else { return nil }
            return TrayOption(name: name, takesValue: match[3] != nil, joiner: match[2] == "=" ? "=" : " ")
        }
    }

    /// `#   -a  the .app to run` and `#   -q, --quality N  JPEG quality` at the top of the file.
    private static func commentLines(_ text: String) -> [TrayOption] {
        let head = text.components(separatedBy: "\n").prefix(60).joined(separator: "\n")
        let pattern = #"(?m)^\s*#\s+(\#(optionName))(?:,\s*(\#(optionName)))?((?:[ =][A-Z][A-Z0-9_]*|\s<[^>]+>)?)\s{2,}(\S.*)$"#
        return matches(pattern, in: head).compactMap { match in
            guard let first = match[1] else { return nil }
            let value = (match[3] ?? "").trimmingCharacters(in: .whitespaces)
            return TrayOption(name: first, aliases: match[2].map { [$0] } ?? [], takesValue: !value.isEmpty,
                              joiner: value.hasPrefix("=") ? "=" : " ",
                              help: match[4]?.trimmingCharacters(in: .whitespaces))
        }
    }
}
