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

    private static let shell = #"(?:sudo\s+)?(?:(?:ba|z|da|k|fi)?sh|python3?|perl|ruby|node)\b"#
    private static let loginFiles = #"\.(zshrc|zshenv|zprofile|zlogin|bashrc|bash_profile|bash_login|profile)\b|Library/LaunchAgents|Library/LaunchDaemons"#
        + #"|(?i:\$profile\b|_profile\.ps1\b|[\\/]start menu[\\/]programs[\\/]startup\b|shell:startup\b)"#
    /// PowerShell's ways to fetch, and to run a string; its names and switches ignore case.
    private static let fetch = #"iwr|irm|invoke-webrequest|invoke-restmethod|curl(\.exe)?|wget|downloadstring"#
    private static let runString = #"iex|invoke-expression"#

    private var patterns: [String] {
        switch self {
        case .runsDownload:
            [#"\b(curl|wget)\b[^|;&\n]*\|\s*"# + Self.shell,
             #"\$\(\s*(curl|wget)\b"#, #"<\(\s*(curl|wget)\b"#, #"`\s*(curl|wget)\b"#,
             #"(?i)\b("# + Self.fetch + #")\b[^;\n]*\|\s*("# + Self.runString + #"|powershell(\.exe)?|pwsh(\.exe)?)\b"#,
             #"(?i)\b("# + Self.runString + #")\b[^;\n]*\b("# + Self.fetch + #")\b"#]
        case .runsEncoded:
            [#"base64\s+(-d|-D|--decode)\b[^;&\n]*\|\s*"# + Self.shell,
             #"\beval\b[^\n]*base64\s+(-d|-D|--decode)"#,
             #"(?i)\b(powershell|pwsh)(\.exe)?\b[^\n]*\s[-/]e(c|n[a-z]*)?\s+['"]?[A-Za-z0-9+/=]{16,}"#,
             #"(?i)\b("# + Self.runString + #")\b[^\n]*frombase64string"#,
             #"(?i)frombase64string[^;\n]*\|\s*("# + Self.runString + #")\b"#]
        case .admin:
            [#"(^|[\s;&|(`])sudo\s"#,
             #"(?i)\b(start-process|saps|start)\b[^\n]*\s-verb\s+['"]?runas\b"#,
             #"(?i)(^|[\s;&|(])runas(\.exe)?\s+/"#]
        case .secrets:
            [#"(^|[\s'"=/~\\])\.ssh([/\\]|\b)"#, #"\bid_(rsa|ed25519|ecdsa|dsa)\b"#,
             #"\bsecurity\s+(find|dump|export)-"#,
             #"(^|[\s'"/\\])\.env(\.(local|production|development))?($|[\s'";|&)])"#,
             #"\.aws[/\\]credentials|\.gnupg\b|\.netrc\b"#,
             #"(?i)\bcmdkey(\.exe)?\s+/list\b|\bvaultcmd(\.exe)?\b"#]
        case .wipes:
            [#"\brm\s+(-[a-zA-Z]+\s+)*-[a-zA-Z]*[rR][a-zA-Z]*\s+(-[a-zA-Z]+\s+)*(["']?(~|\$HOME|\$\{HOME\})["']?/?\*?|/\*?)(\s|$|;|&)"#,
             #"(?i)\b(remove-item|ri|rm|del|erase|rmdir|rd)\b(?=[^;\n|]*\s(-r|/s\b))[^;\n|]*\s['"]?(~|\$home|\$env:userprofile|[a-z]:)['"]?[\\/]?\*?['"]?(\s|$|;)"#,
             #"(?i)\b(format-volume|clear-disk|initialize-disk)\b|(^|[\s;&|])format(\.com)?\s+[a-z]:"#]
        case .loginConfig:
            [#"(>>?|\btee\b(\s+-a)?|\bcp\b[^\n]*|\bmv\b[^\n]*|\bsed\s+-i[^\n]*)\s*\S*("# + Self.loginFiles + ")",
             #"(?i)\b(add-content|ac|set-content|out-file|copy-item|copy|move-item|move|new-item|ni)\b[^\n]*("# + Self.loginFiles + ")",
             #"(?i)\b(reg(\.exe)?\s+add|new-itemproperty|set-itemproperty|sp)\b[^\n]*\\currentversion\\run(once)?\b"#,
             #"(?i)\bschtasks(\.exe)?\b[^\n]*/sc\s+on(logon|start)\b|\bnew-scheduledtasktrigger\b[^\n]*-at(logon|startup)\b"#]
        case .tooLongToCheck:
            []
        }
    }

    static func found(in text: String, toolName: String) -> [PermissionRisk] {
        guard text.utf8.count <= PermissionText.maxCharacters else { return [.tooLongToCheck] }
        let range = NSRange(text.startIndex..., in: text)
        func matches(_ pattern: String) -> Bool {
            (try? NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines]))?
                .firstMatch(in: text, range: range) != nil
        }
        // Writing a file tool's path to a login file needs no redirect to count.
        let writesFile = ["Write", "Edit", "MultiEdit", "NotebookEdit", "apply_patch"].contains(toolName)
        return allCases.filter { risk in
            if risk == .loginConfig, writesFile, matches(loginFiles) { return true }
            return risk.patterns.contains(where: matches)
        }
    }
}
