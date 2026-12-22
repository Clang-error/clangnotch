import Foundation

/// A request with one can't be allowed from the 권한 드롭다운, only in the agent's own prompt. The
/// list is short on purpose: an everyday command must never trip it.
enum PermissionRisk: CaseIterable, Equatable {
    case runsDownload, runsEncoded, admin, secrets, wipes, loginConfig
    /// Past `PermissionText.maxCharacters` nothing is scanned, so it counts as flagged: without
    /// this, padding a `curl | sh` past the limit got it through the flagged lock.
    case tooLongToCheck

    var reason: String {
        switch self {
        case .runsDownload: L("인터넷에서 받은 스크립트를 바로 실행합니다", "Runs a script straight from the internet")
        case .runsEncoded: L("알아볼 수 없게 감춘 명령을 디코드하여 실행합니다", "Decodes a hidden command and runs it")
        case .admin: L("관리자 권한으로 실행합니다", "Runs with administrator rights")
        case .secrets: L("SSH 키나 비밀번호 같은 비밀 정보에 접근합니다", "Touches secrets such as SSH keys or passwords")
        case .wipes: L("홈 폴더나 디스크 전체를 지웁니다", "Deletes the home folder or the whole disk")
        case .loginConfig: L("로그인할 때마다 실행되는 설정을 바꿉니다", "Changes what runs every time you log in")
        case .tooLongToCheck: L("너무 길어서 위험한 부분이 숨어 있는지 확인할 수 없습니다", "Too long to check for anything dangerous hidden in it")
        }
    }

    /// `keyword` and what follows it, up to the next one: a match past the next would start there as
    /// well, so a row of keywords is read once and not once for each. `any` ends at the command's end.
    static func from(_ keyword: String, _ any: String = #"[^\n;&|]"#) -> String {
        keyword + "(?:(?!" + keyword + ")" + any + ")*?"
    }

    /// An interpreter that runs what is piped into it: `| sh`, `| sudo -E bash -s -- --yes`, `| python3`.
    /// One given `-c`, `-m`, `-e` or a script file only reads the pipe as data (`| python3 -m json.tool`).
    /// The flag groups are atomic so a flag's value is never read again as the next flag.
    private static let shell =
        #"(?:(?:sudo(?>\s+(?:-[ugCh]\s+[^\s-]\S*|-[A-Za-z]+))*|env(?>\s+[A-Za-z_][A-Za-z0-9_]*=\S+)*)\s+)?(?:(?:/[A-Za-z0-9._-]+)*/)?(?:(?:ba|z|da|k|fi)?sh|python3?(?:\.\d+)?|perl|ruby|node)\b"#
        + #"(?>(?:\s+-(?![A-Za-z]*[cmeE])[A-Za-z]+)*)(?:\s+--?(?=\s|$)[^;&|\n#'"`]*)?(?:\s*(?=$|[;&|)\n#])|(?=['"`]))"#
    /// Where a `$(…)` or backtick's output is run: a shell's or `eval`'s argument, or the command
    /// itself. `x=$(curl …)` only keeps the output.
    private static let runsOutput =
        #"(?:\b(?:(?:ba|z|da|k|fi)?sh|eval|source)\b(?:\s+-[A-Za-z]+)*\s+|^[ \t]*|[;&|(]\s*)["']?"#
    /// From `curl`/`wget` through one or more pipes, never past another download, so a long row of
    /// them is read once.
    private static let downloadPipe = #"\b(curl|wget)\b(?:(?:(?!\b(?:curl|wget)\b)[^;&\n|])*+\|\s*+)+?"#
    private static let findsHome = #"\bfind\s+["']?(?:(?:~|\$HOME|\$\{HOME\}|/Users/[^/\s'"]+)/?|/)["']?(?=\s|$)"#
    private static let loginFiles = #"\.(zshrc|zshenv|zprofile|zlogin|bashrc|bash_profile|bash_login|profile)(?![\w.])|Library/LaunchAgents|Library/LaunchDaemons"#
        + #"|(?i:\$profile\b|_profile\.ps1\b|[\\/]start menu[\\/]programs[\\/]startup\b|shell:startup\b)"#
    /// `curl -o i.sh …` (or `wget -O`): the command, and the files it writes.
    private static let downloadRegex = compile(#"\b(?:curl|wget)\b[^\n;&|]*"#)
    private static let savedFileRegex = compile(#"\s(?:-o|-O|--output|--output-document)(?:\s+|=)['"]?([^\s'";&|()<>`]+)"#)
    /// A file run by a shell or as `./i.sh`.
    private static let runFileRegex = compile(
        #"\b(?:(?:ba|z|da|k|fi)?sh|source|python3?|perl|ruby|node)\s+(?:-[A-Za-z]+\s+)*(?=['"]?([^\s'";&|()<>`]+))"#
        + #"|(?:^[ \t]*|[;&|(]\s*|\.\s+)(?=['"]?(\./[^\s'";&|()<>`]+))"#)
    /// PowerShell's ways to fetch, and to run a string; its names and switches ignore case.
    private static let fetch = #"iwr|irm|invoke-webrequest|invoke-restmethod|curl(\.exe)?|wget|downloadstring"#
    private static let runString = #"iex|invoke-expression"#
    private static let decodes = #"base64\s+(?:-(?=[A-Za-z]*?[dD])[A-Za-z]++|--decode)\b"#
    /// A program running a string it built: Python's `exec(`, `os.system(`, Node's `execSync(`.
    private static let runsBuilt = #"\b(?:exec|eval|os\.system|os\.popen|subprocess\.\w+|execSync|spawnSync|system)\s*\("#

    private static let loginFilesRegex = compile(loginFiles)
    private static let sedRegex = compile(#"\bsed\s+-i\b"# + oneCommand)
    /// Quoted text from its first blank on: `sed -i 's|a ~/.zshrc|b|' x` writes no login file.
    private static let quotedRestRegex = compile(#"'([^'\s]*)(?:\s[^'\n]*)?'|"([^"\s]*)(?:\s[^"\n]*)?""#)
    /// `cp` and `mv` write only their last argument: `cp ~/.zshrc ~/.zshrc.bak` reads the file.
    private static let copyRegex = compile(#"\b(?:cp|mv)\b"# + oneCommand)
    private static let copiesOverLoginFileRegex = compile(#"\s['"]?(?=\S*?(?:"# + loginFiles + #"))[^\s;&|]*?['"]?\s*(?:\z|\))"#)
    private static let deleteRegex = compile(#"(?i)\b(?:remove-item|ri|rm|del|erase|rmdir|rd)\b[^;&\n|]*"#)
    private static let deletesFoldersRegex = compile(#"(?i)\s(?:-r|/s\b)"#)
    private static let homeOrDriveRegex = compile(#"(?i)\s['"]?(?:~|\$home|\$env:userprofile|[a-z]:)['"]?[\\/]?\*?['"]?(?:\s|\z)"#)
    /// `/`, the home folder, all homes or one of a home's main folders, or everything in one.
    private static let wholeHomeRegex = compile(
        #"\A(?:/|(?:(?:~|\$HOME|\$\{HOME\}|/Users(?:/[^/]+)?)(?:/(?:Documents|Desktop|Downloads|Library|Pictures|Movies|Music))?)?(?:/(?:\.?\*|\{(?:[^/}]*,)?\.?\*(?:,[^/}]*)?\}))?)\z"#)

    private static let compiledByRisk: [PermissionRisk: [NSRegularExpression]] = {
        var map: [PermissionRisk: [NSRegularExpression]] = [:]
        for risk in PermissionRisk.allCases {
            map[risk] = risk.patterns.map { compile($0) }
        }
        return map
    }()

    private static func compile(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines])
    }

    private var patterns: [String] {
        switch self {
        case .runsDownload:
            [Self.downloadPipe + Self.shell,
             Self.runsOutput + #"(?:\$\(|`)\s*(curl|wget)\b"#,
             #"(?:\b(?:(?:ba|z|da|k|fi)?sh|source)\b|(?<![\w./])\.)(?:\s+-[A-Za-z]+)*\s+<\(\s*(curl|wget)\b"#,
             #"(?i)\b("# + Self.fetch + #")\b(?:(?:(?!\b(?:"# + Self.fetch + #")\b)[^;\n|])*+\|\s*+)+?("# + Self.runString + #"|powershell(\.exe)?|pwsh(\.exe)?)\b"#,
             "(?i)" + Self.from(#"\b(?:"# + Self.runString + #")\b"#, #"[^;\n]"#) + #"\b("# + Self.fetch + #")\b"#,
             Self.from(Self.runsBuilt, #"[^\n]"#) + #"\b(?:urlopen|urlretrieve|requests\.(?:get|post)|https?\.get|fetch)\s*\("#]
        case .runsEncoded:
            [Self.decodes + "(?:(?:(?!" + Self.decodes + #")[^;&\n|])*+\|\s*+)+?"# + Self.shell,
             Self.from(#"\beval\b"#, #"[^\n]"#) + #"base64\s+(-d|-D|--decode)"#,
             "(?i)" + Self.from(#"\b(?:powershell|pwsh)(?:\.exe)?\b"#, #"[^\n]"#) + #"\s[-/]e(c|n[a-z]*)?\s+['"]?[A-Za-z0-9+/=]{16,}"#,
             "(?i)" + Self.from(#"\b(?:"# + Self.runString + #")\b"#, #"[^\n]"#) + "frombase64string",
             "(?i)" + Self.from("frombase64string", #"[^;\n]"#) + #"\|\s*("# + Self.runString + #")\b"#,
             Self.from(Self.runsBuilt, #"[^\n]"#) + #"\b(?:b64decode|b32decode|a85decode|decodebytes|fromhex|atob)\s*\("#]
        case .admin:
            [#"(^|[\s;&|(`"'])sudo(?:edit)?\s"#,
             #"(?:^[ \t]*|[;&|(`]\s*)(?:/[\w.-]+)+/sudo(?:edit)?\s"#,
             #"(?i)\bdo\s+shell\s+script\b(?:(?!\bdo\s+shell\s+script\b)[\s\S]){0,4000}?\bwith\s+administrator\s+privileges\b"#,
             "(?i)" + Self.from(#"\b(?:start-process|saps|start)\b"#, #"[^\n]"#) + #"\s-verb\s+['"]?runas\b"#,
             #"(?i)(^|[\s;&|(])runas(\.exe)?\s+/"#]
        case .secrets:
            [#"(^|[\s'"=/~\\])\.ssh(?:[/\\](?!known_hosts\b|authorized_keys\b|config\b|[^\s'"/\\]*\.pub\b)|\b(?![/\\]))"#,
             #"\bid_(rsa|ed25519|ecdsa|dsa)\b(?!\.pub\b)"#,
             #"\bsecurity\s+(?:find-(?:generic|internet)-password\b(?=(?:(?!\bsecurity\s+find-)[^\n;&|])*?\s-[a-zA-Z]*[wg]\b)|find-(?!identity\b|certificate\b|generic-password\b|internet-password\b)|dump-|export-)"#,
             #"(^|[\s'"@/\\])\.env(?:\.(?!(?:example|sample|template|dist)(?![\w-]))[\w-]+)*($|[\s'";|&)])"#,
             #"\.aws[/\\]credentials|\.gnupg\b|\.netrc\b"#,
             #"(?i)\bcmdkey(\.exe)?\s+/list\b|\bvaultcmd(\.exe)?\b"#]
        case .wipes:
            [#"\brm\s+(?=(?:-[a-zA-Z-]+\s+)*?(?:-(?=[a-zA-Z]*?[rR])[a-zA-Z]++|--recursive)\s)(?:-[a-zA-Z-]+\s+)++(["']?(~|\$HOME|\$\{HOME\}|/Users/[^/\s'"]+)(?:/(Documents|Desktop|Downloads|Library|Pictures|Movies|Music))?["']?/?\*?|/\*?)(\s|$|;|&)"#,
             Self.findsHome + "(?!(?:(?!" + Self.findsHome + #")[^\n;|&])*?(?<=\s)-i?(?:name|path)\s+['"]?+(?!\*['"]?(?:\s|$))\S)(?:(?!"# + Self.findsHome + #")[^\n;|&])*?\s-delete\b"#,
             #"(?i)\b(format-volume|clear-disk|initialize-disk)\b|(^|[\s;&|])format(\.com)?\s+[a-z]:"#]
        case .loginConfig:
            [#"(?:>\s*[^\s>]*?|\btee\b(?:\s+-a)?\s+\S*?)(?:"# + Self.loginFiles + ")",
             "(?i)" + Self.from(#"\b(?:add-content|ac|set-content|out-file|copy-item|copy|move-item|move|new-item|ni)\b"#, #"[^\n]"#) + "(?:" + Self.loginFiles + ")",
             "(?i)" + Self.from(#"\b(?:reg(?:\.exe)?\s+add|new-itemproperty|set-itemproperty|sp)\b"#, #"[^\n]"#) + #"\\currentversion\\run(once)?\b"#,
             "(?i)" + Self.from(#"\bschtasks(?:\.exe)?\b"#, #"[^\n]"#) + #"/sc\s+on(logon|start)\b"#,
             "(?i)" + Self.from(#"\bnew-scheduledtasktrigger\b"#, #"[^\n]"#) + #"-at(logon|startup)\b"#]
        case .tooLongToCheck:
            []
        }
    }

    static let shellTools: Set<String> = [
        "Bash", "run_command", "exec_command", "shell_command", "shell", "exec",
    ]

    /// The rest of one command: up to a `;`, `&` or `|` that isn't inside quotes.
    private static let oneCommand = #"(?:[^\n;&|'"]++|'[^'\n]*'|"[^"\n]*")*+"#

    /// A shell command is judged as written and as the shell reads it (`ShellSyntax`).
    static func found(in text: String, toolName: String) -> [PermissionRisk] {
        var risks = written(in: text, toolName: toolName)
        guard risks != [.tooLongToCheck], shellTools.contains(toolName), let syntax = ShellSyntax.read(text) else { return risks }
        if syntax.spelledOut != text { risks += written(in: syntax.spelledOut, toolName: toolName) }
        risks += read(syntax)
        return allCases.filter(risks.contains)
    }

    /// What only the command's structure shows.
    static func read(_ syntax: ShellSyntax) -> [PermissionRisk] {
        var risks = syntax.fedCode.map { $0 == .download ? PermissionRisk.runsDownload : .runsEncoded }
        if syntax.commands.contains(where: \.runsAsAdmin) { risks.append(.admin) }
        if syntax.commands.contains(where: wipesHome) { risks.append(.wipes) }
        if syntax.isCut { risks.append(.tooLongToCheck) }
        return risks
    }

    private static func wipesHome(_ command: ShellSyntax.Command) -> Bool {
        guard command.programName == "rm" else { return false }
        let words = command.program.args.map(\.text)
        let isRecursive = words.prefix { $0 != "--" }.contains { word in
            word == "--recursive" || word.hasPrefix("-") && !word.hasPrefix("--") && word.contains { $0 == "r" || $0 == "R" }
        }
        return isRecursive && words.contains { matches(wholeHomeRegex, in: ShellSyntax.path($0, from: command.folder)) }
    }

    static func touchesSecrets(_ text: String) -> Bool {
        (compiledByRisk[.secrets] ?? []).contains { matches($0, in: text) }
    }

    /// The patterns alone, on the text as given.
    static func written(in text: String, toolName: String) -> [PermissionRisk] {
        guard text.utf8.count <= PermissionText.maxCharacters else { return [.tooLongToCheck] }
        // Writing a file tool's path to a login file needs no redirect to count.
        let writesFile = ["Write", "Edit", "MultiEdit", "NotebookEdit", "apply_patch"].contains(toolName)
        return allCases.filter { risk in
            if (compiledByRisk[risk] ?? []).contains(where: { matches($0, in: text) }) { return true }
            switch risk {
            case .runsDownload: return runsSavedDownload(text)
            case .wipes: return commands(deleteRegex, in: text).contains { matches(deletesFoldersRegex, in: $0) && matches(homeOrDriveRegex, in: $0) }
            case .loginConfig:
                return writesFile && matches(loginFilesRegex, in: text)
                    || commands(copyRegex, in: text).contains { matches(copiesOverLoginFileRegex, in: $0) }
                    || commands(sedRegex, in: text).contains {
                        let range = NSRange(location: 0, length: ($0 as NSString).length)
                        return matches(loginFilesRegex, in: quotedRestRegex.stringByReplacingMatches(in: $0, range: range, withTemplate: "$1$2 "))
                    }
            default: return false
            }
        }
    }

    private static func matches(_ regex: NSRegularExpression, in text: String) -> Bool {
        regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) != nil
    }

    private static func commands(_ regex: NSRegularExpression, in text: String) -> [String] {
        let whole = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: whole.length)).map { whole.substring(with: $0.range) }
    }

    private static func runsSavedDownload(_ text: String) -> Bool {
        let whole = text as NSString
        let range = NSRange(location: 0, length: whole.length)
        func name(_ range: NSRange) -> String {
            let path = whole.substring(with: range)
            return path.hasPrefix("./") ? String(path.dropFirst(2)) : path
        }
        let saved = downloadRegex.matches(in: text, range: range).flatMap { savedFileRegex.matches(in: text, range: $0.range) }
            .map { (end: NSMaxRange($0.range), name: name($0.range(at: 1))) }
            .filter { $0.name != "-" && !$0.name.hasPrefix("/dev/") }
        guard !saved.isEmpty else { return false }
        var ready: Set<String> = []
        var next = 0
        for run in runFileRegex.matches(in: text, range: range) {
            while next < saved.count, saved[next].end <= run.range.location {
                ready.insert(saved[next].name)
                next += 1
            }
            let file = run.range(at: 1).location == NSNotFound ? run.range(at: 2) : run.range(at: 1)
            if ready.contains(name(file)) { return true }
        }
        return false
    }
}
