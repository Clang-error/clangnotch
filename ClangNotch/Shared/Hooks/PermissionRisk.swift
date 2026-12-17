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

    /// An interpreter that runs what is piped into it: `| sh`, `| sudo -E bash -s -- --yes`, `| python3`.
    /// One given `-c`, `-m`, `-e` or a script file only reads the pipe as data (`| python3 -m json.tool`).
    /// The flag groups are atomic so a flag's value is never read again as the next flag.
    private static let shell =
        #"(?:(?:sudo(?>\s+(?:-[ugCh]\s+[^\s-]\S*|-[A-Za-z]+))*|env(?>\s+[A-Za-z_][A-Za-z0-9_]*=\S+)*)\s+)?(?:(?:/[A-Za-z0-9._-]+)*/)?(?:(?:ba|z|da|k|fi)?sh|python3?(?:\.\d+)?|perl|ruby|node)\b"#
        + #"(?>(?:\s+-(?![A-Za-z]*[cmeE])[A-Za-z]+)*)(?:\s+--?(?=\s|$)[^;&|\n#'"`]*)?(?:\s*(?=$|[;&|)\n#])|(?=['"`]))"#
    /// Where a `$(…)` or backtick's output is run: a shell's or `eval`'s argument, or the command
    /// itself. `x=$(curl …)` only keeps the output.
    private static let runsOutput =
        #"(?:\b(?:(?:ba|z|da|k|fi)?sh|eval|source)\b(?:\s+-[A-Za-z]+)*\s+|(?:^|[;&|(])\s*)["']?"#
    /// From `curl`/`wget` through one or more pipes, never past another download, so a long row of
    /// them is read once.
    private static let downloadPipe = #"\b(curl|wget)\b(?:(?:(?!\b(?:curl|wget)\b)[^;&\n|])*+\|\s*)+?"#
    private static let loginFiles = #"\.(zshrc|zshenv|zprofile|zlogin|bashrc|bash_profile|bash_login|profile)(?![\w.])|Library/LaunchAgents|Library/LaunchDaemons"#
        + #"|(?i:\$profile\b|_profile\.ps1\b|[\\/]start menu[\\/]programs[\\/]startup\b|shell:startup\b)"#
    /// `curl -o i.sh …` (or `wget -O`), then that file run by a shell or as `./i.sh`.
    private static let savedThenRun =
        #"\b(?:curl|wget)\b[^\n;&|]*?\s(?:-o|-O|--output|--output-document)(?:\s+|=)['"]?([^\s'";&|]+)['"]?[\s\S]{0,4000}?"#
        + #"(?:\b(?:(?:ba|z|da|k|fi)?sh|source|python3?|perl|ruby|node)\s+(?:-[A-Za-z]+\s+)*['"]?(?:\./)?\1(?![\w.])|(?:^|[;&|(]\s*|\.\s+)['"]?\./\1(?![\w.]))"#
    /// PowerShell's ways to fetch, and to run a string; its names and switches ignore case.
    private static let fetch = #"iwr|irm|invoke-webrequest|invoke-restmethod|curl(\.exe)?|wget|downloadstring"#
    private static let runString = #"iex|invoke-expression"#
    /// A program running a string it built: Python's `exec(`, `os.system(`, Node's `execSync(`.
    private static let runsBuilt = #"\b(?:exec|eval|os\.system|os\.popen|subprocess\.\w+|execSync|spawnSync|system)\s*\("#

    private static let loginFilesRegex = compile(loginFiles)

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
             #"(?i)\b("# + Self.fetch + #")\b(?:(?:(?!\b(?:"# + Self.fetch + #")\b)[^;\n|])*+\|\s*)+?("# + Self.runString + #"|powershell(\.exe)?|pwsh(\.exe)?)\b"#,
             #"(?i)\b("# + Self.runString + #")\b[^;\n]*\b("# + Self.fetch + #")\b"#,
             Self.runsBuilt + #"[^\n]*\b(?:urlopen|urlretrieve|requests\.(?:get|post)|https?\.get|fetch)\s*\("#,
             Self.savedThenRun]
        case .runsEncoded:
            [#"base64\s+(-[A-Za-z]*[dD][A-Za-z]*|--decode)\b(?:[^;&\n|]*+\|\s*)+?"# + Self.shell,
             #"\beval\b[^\n]*base64\s+(-d|-D|--decode)"#,
             #"(?i)\b(powershell|pwsh)(\.exe)?\b[^\n]*\s[-/]e(c|n[a-z]*)?\s+['"]?[A-Za-z0-9+/=]{16,}"#,
             #"(?i)\b("# + Self.runString + #")\b[^\n]*frombase64string"#,
             #"(?i)frombase64string[^;\n]*\|\s*("# + Self.runString + #")\b"#,
             Self.runsBuilt + #"[^\n]*\b(?:b64decode|b32decode|a85decode|decodebytes|fromhex|atob)\s*\("#]
        case .admin:
            [#"(^|[\s;&|(`"'])sudo(?:edit)?\s"#,
             #"(?i)\bdo\s+shell\s+script\b[\s\S]{0,4000}?\bwith\s+administrator\s+privileges\b"#,
             #"(?i)\b(start-process|saps|start)\b[^\n]*\s-verb\s+['"]?runas\b"#,
             #"(?i)(^|[\s;&|(])runas(\.exe)?\s+/"#]
        case .secrets:
            [#"(^|[\s'"=/~\\])\.ssh(?:[/\\](?!known_hosts\b|authorized_keys\b|config\b|[^\s'"/\\]*\.pub\b)|\b(?![/\\]))"#,
             #"\bid_(rsa|ed25519|ecdsa|dsa)\b(?!\.pub\b)"#,
             #"\bsecurity\s+(?:find-(?:generic|internet)-password\b(?=[^\n;&|]*\s-[a-zA-Z]*[wg]\b)|find-(?!identity\b|certificate\b|generic-password\b|internet-password\b)|dump-|export-)"#,
             #"(^|[\s'"@/\\])\.env(?:\.(?!(?:example|sample|template|dist)(?![\w-]))[\w-]+)*($|[\s'";|&)])"#,
             #"\.aws[/\\]credentials|\.gnupg\b|\.netrc\b"#,
             #"(?i)\bcmdkey(\.exe)?\s+/list\b|\bvaultcmd(\.exe)?\b"#]
        case .wipes:
            [#"\brm\s+(--?[a-zA-Z-]+\s+)*(-[a-zA-Z]*[rR][a-zA-Z]*|--recursive)\s+(--?[a-zA-Z-]+\s+)*(["']?(~|\$HOME|\$\{HOME\}|/Users/[^/\s'"]+)(?:/(Documents|Desktop|Downloads|Library|Pictures|Movies|Music))?["']?/?\*?|/\*?)(\s|$|;|&)"#,
             #"\bfind\s+["']?(?:(?:~|\$HOME|\$\{HOME\}|/Users/[^/\s'"]+)/?|/)["']?(?=\s|$)(?![^\n;|&]*?(?<=\s)-i?(?:name|path)\s+['"]?+(?!\*['"]?(?:\s|$))\S)[^\n;|&]*\s-delete\b"#,
             #"(?i)\b(remove-item|ri|rm|del|erase|rmdir|rd)\b(?=[^;\n|]*\s(-r|/s\b))[^;\n|]*\s['"]?(~|\$home|\$env:userprofile|[a-z]:)['"]?[\\/]?\*?['"]?(\s|$|;)"#,
             #"(?i)\b(format-volume|clear-disk|initialize-disk)\b|(^|[\s;&|])format(\.com)?\s+[a-z]:"#]
        case .loginConfig:
            [#"(>>?|\btee\b(\s+-a)?|\bsed\s+-i\b"# + Self.oneCommand + #")\s*\S*("# + Self.loginFiles + ")",
             // `cp` and `mv` write only their last argument: `cp ~/.zshrc ~/.zshrc.bak` reads the file.
             #"\b(cp|mv)\b"# + Self.oneCommand + #"\s['"]?\S*?("# + Self.loginFiles + #")[^\s;&|]*['"]?\s*(?=$|[;&|)])"#,
             #"(?i)\b(add-content|ac|set-content|out-file|copy-item|copy|move-item|move|new-item|ni)\b[^\n]*("# + Self.loginFiles + ")",
             #"(?i)\b(reg(\.exe)?\s+add|new-itemproperty|set-itemproperty|sp)\b[^\n]*\\currentversion\\run(once)?\b"#,
             #"(?i)\bschtasks(\.exe)?\b[^\n]*/sc\s+on(logon|start)\b|\bnew-scheduledtasktrigger\b[^\n]*-at(logon|startup)\b"#]
        case .tooLongToCheck:
            []
        }
    }

    static let shellTools: Set<String> = [
        "Bash", "run_command", "exec_command", "shell_command", "shell", "exec",
    ]

    /// A shell command is judged as written and as the shell reads it (`ShellSyntax`).
    /// The rest of one command: up to a `;`, `&` or `|` that isn't inside quotes.
    private static let oneCommand = #"(?:[^\n;&|'"]|'[^'\n]*'|"[^"\n]*")*"#

    static func found(in text: String, toolName: String) -> [PermissionRisk] {
        var risks = written(in: text, toolName: toolName)
        guard risks != [.tooLongToCheck], shellTools.contains(toolName), let syntax = ShellSyntax.read(text) else { return risks }
        if syntax.spelledOut != text { risks += written(in: syntax.spelledOut, toolName: toolName) }
        risks += fed(syntax)
        return allCases.filter(risks.contains)
    }

    static func fed(_ syntax: ShellSyntax) -> [PermissionRisk] {
        syntax.fedCode.map { $0 == .download ? .runsDownload : .runsEncoded }
    }

    static func touchesSecrets(_ text: String) -> Bool {
        let range = NSRange(location: 0, length: (text as NSString).length)
        return (compiledByRisk[.secrets] ?? []).contains { $0.firstMatch(in: text, range: range) != nil }
    }

    /// The patterns alone, on the text as given.
    static func written(in text: String, toolName: String) -> [PermissionRisk] {
        guard text.utf8.count <= PermissionText.maxCharacters else { return [.tooLongToCheck] }
        let range = NSRange(location: 0, length: (text as NSString).length)
        func matches(_ regex: NSRegularExpression) -> Bool {
            regex.firstMatch(in: text, range: range) != nil
        }
        // Writing a file tool's path to a login file needs no redirect to count.
        let writesFile = ["Write", "Edit", "MultiEdit", "NotebookEdit", "apply_patch"].contains(toolName)
        return allCases.filter { risk in
            if risk == .loginConfig, writesFile, matches(loginFilesRegex) { return true }
            return (compiledByRisk[risk] ?? []).contains(where: matches)
        }
    }
}
