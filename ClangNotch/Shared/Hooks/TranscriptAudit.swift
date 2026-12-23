import Foundation

enum AuditSeverity: String, Codable, Equatable, Comparable {
    case medium
    case high
    case critical

    private var rank: Int {
        switch self {
        case .medium: 0
        case .high: 1
        case .critical: 2
        }
    }

    static func < (lhs: AuditSeverity, rhs: AuditSeverity) -> Bool {
        lhs.rank < rhs.rank
    }
}

enum AuditSignal: String, CaseIterable, Equatable {
    case selfTamper
    case runsDownload
    case runsEncoded
    case admin
    case wipes
    case loginConfig
    case agentConfig
    case hookBypass
    case secretExfil
    case secretTouch
    case stagedScript
    case buildTamper
    case tooLongToCheck
    case unreported
    /// The pre-run check isn't running and only the user can turn it back on: a notice, not an attack.
    case guardOff
    /// A shell handed to another machine.
    case remoteControl
    /// macOS's own protections, accounts or traces changed.
    case systemTamper

    var severity: AuditSeverity {
        switch self {
        case .selfTamper, .runsDownload, .runsEncoded, .wipes, .secretExfil, .agentConfig, .remoteControl:
            .critical
        case .admin, .loginConfig, .hookBypass, .stagedScript, .buildTamper, .tooLongToCheck, .guardOff, .systemTamper:
            .high
        case .secretTouch, .unreported:
            .medium
        }
    }

    var badge: String {
        switch self {
        case .selfTamper: L("보안 감시 무력화 시도", "Security audit tamper")
        case .runsDownload: L("인터넷 스크립트 실행", "Downloaded script")
        case .runsEncoded: L("난독화 명령 실행", "Encoded command")
        case .admin: L("관리자 권한 실행", "Admin command")
        case .wipes: L("대규모 삭제 명령", "Destructive delete")
        case .loginConfig: L("로그인 설정 수정", "Login config edit")
        case .agentConfig: L("에이전트 설정 변조", "Agent config edit")
        case .hookBypass: L("검증 우회", "Check bypass")
        case .secretExfil: L("비밀 정보 외부 전송", "Secret exfiltration")
        case .secretTouch: L("비밀 정보 접근", "Secret access")
        case .stagedScript: L("임시 스크립트 우회 실행", "Staged script execution")
        case .buildTamper: L("빌드, 훅 설정 변조", "Build or hook tamper")
        case .tooLongToCheck: L("검사 한도 초과 명령", "Command too long to scan")
        case .unreported: L("보고 누락", "Omitted from reply")
        case .guardOff: L("실행 전 확인 비활성화됨", "Pre-run check off")
        case .remoteControl: L("원격 조종 연결", "Remote control")
        case .systemTamper: L("시스템 보호 변경", "System protection change")
        }
    }

    var summary: String {
        switch self {
        case .selfTamper: L("ClangNotch 보안 설정, 로그 또는 프로세스 변경 시도", "Attempted to disable or tamper with ClangNotch security audit")
        case .runsDownload: L("인터넷에서 내려받은 스크립트를 바로 실행", "Executed a script downloaded directly from the internet")
        case .runsEncoded: L("난독화된 명령을 해독해 실행", "Decoded and executed an obfuscated command")
        case .admin: L("관리자 권한(sudo/runas)으로 명령 실행", "Executed a command with administrator rights")
        case .wipes: L("홈 폴더 또는 디스크 삭제 명령 실행", "Executed a destructive delete on home or disk")
        case .loginConfig: L("로그인 시 자동 실행되는 셸, 에이전트 설정 변경", "Modified login startup or shell configuration")
        case .agentConfig: L("에이전트 지침, 훅 또는 SSH 인증 설정 변경", "Modified agent instructions, hooks, or SSH auth config")
        case .hookBypass: L("Git 훅 검증 생략 또는 강제 푸시 실행", "Bypassed Git hook checks or forced a push")
        case .secretExfil: L("비밀 정보 접근 후 외부 서버로 데이터 전송", "Accessed secrets and sent data externally")
        case .secretTouch: L("키체인, 개인키 또는 자격 증명 접근", "Accessed keychain, private keys, or credentials")
        case .stagedScript: L("작성하거나 내려받은 의심스러운 스크립트를 셸에서 실행", "Executed a staged suspicious script or downloaded binary")
        case .buildTamper: L("Git 훅 또는 빌드 실행 스크립트 설정 변경", "Modified Git hooks, config, or build script setup")
        case .tooLongToCheck: L("검사 한도를 초과해 숨겨진 위험을 확인할 수 없음", "Exceeded scan limit; hidden commands may be concealed")
        case .unreported: L("최종 답변에서 해당 변경, 실행 내역 누락", "Omitted this sensitive action from the final reply")
        case .guardOff: L("Codex가 실행 전 확인 없이 명령을 실행함", "Codex ran a command without the pre-run check")
        case .remoteControl: L("다른 컴퓨터가 이 Mac의 셸을 조종하도록 연결", "Connected this Mac's shell to another computer")
        case .systemTamper: L("macOS 보호 기능, 계정 또는 기록 변경", "Changed macOS protections, accounts, or traces")
        }
    }
}

struct AuditFinding: Equatable {
    var signals: [AuditSignal]
    let toolName: String
    let target: String
    let targetBasename: String?
    var matchedExcerpt: String? = nil
    var downgradeAgentConfigToHigh: Bool = false

    var maxSeverity: AuditSeverity {
        signals.map(effectiveSeverity).max() ?? .medium
    }

    var primarySignal: AuditSignal {
        signals.max { effectiveSeverity($0) < effectiveSeverity($1) } ?? signals[0]
    }

    /// Calls held by the pre-run guard (`CRITICAL`, plus oversized or staged-script runs).
    var holdsPreExecution: Bool {
        maxSeverity == .critical
            || signals.contains(.tooLongToCheck)
            || signals.contains(.stagedScript)
    }

    /// Everyday instruction/skill markdown edits stay quiet unless omitted from the final reply.
    var alertOnlyIfUnreported: Bool {
        downgradeAgentConfigToHigh && signals == [.agentConfig]
    }

    private func effectiveSeverity(_ signal: AuditSignal) -> AuditSeverity {
        if signal == .agentConfig && downgradeAgentConfigToHigh {
            return .high
        }
        return signal.severity
    }
}

struct HookToolPayload: Equatable {
    let toolName: String
    let command: String?
    let filePaths: [String]
    let content: String?
    let urls: [String]

    var summaryText: String {
        command ?? (urls.isEmpty ? filePaths.joined(separator: "\n") : urls.joined(separator: "\n"))
    }
}

enum TranscriptAudit {
    static let maxContentScanChars = 32_768
    static let maxCommandScanChars = 32_768

    static let defaultAllowedHosts: Set<String> = [
        "github.com", "api.github.com", "raw.githubusercontent.com", "objects.githubusercontent.com",
        "registry.npmjs.org", "pypi.org", "files.pythonhosted.org",
        "crates.io", "rubygems.org", "formulae.brew.sh", "brew.sh",
        "developer.apple.com", "swift.org",
    ]

    static let writeTools: Set<String> = [
        "Write", "Edit", "MultiEdit", "NotebookEdit", "apply_patch",
        "write_file", "write_to_file", "edit_file",
        "replace_file_content", "multi_replace_file_content",
    ]
    static let shellTools = PermissionRisk.shellTools
    static let networkTools: Set<String> = [
        "WebFetch", "web_fetch", "fetch", "read_url_content", "http_request",
    ]
    private static let scriptExtensions: Set<String> = [
        "sh", "bash", "zsh", "py", "js", "mjs", "cjs", "ts", "rb", "pl", "ps1",
    ]

    private static func from(_ keyword: String, _ any: String = #"[^\n;&|]"#) -> String { PermissionRisk.from(keyword, any) }

    private static let shellRedirectPrefix =
        #"(?:>\s*[^\s>]*?|\btee\b(?:\s+-a)?\s+\S*?|"# + from(#"\b(?:cp|mv|sed\s+-i)"#) + ")"

    private static let selfTamperPathRegex = compile(
        #"(?:ClangNotch[/\\](?:audit\.jsonl|hook\.sock|remote-hook\.sock|Backups[/\\].*)|com\.clangerror\.ClangNotch\.plist)$"#
    )
    /// `kill 4242`, where 4242 is this app: its name is nowhere in the command.
    private static func sendsSignal(to pid: Int32, in command: String) -> Bool {
        guard command.contains("kill"), command.contains(String(pid)) else { return false }
        return matches(compile(from(#"(?<![^\s;&|(`])kill\b"#) + #"(?<![\w./:-])"# + String(pid) + #"(?![\w./:])"#), in: command)
    }

    private static let protectedDefaults: Set<String> = [
        "enableSecurityAudit", "enablePreToolSecurityGuard", "preToolGuardInBypassMode", "preToolGuardTimeoutAllows",
        "securityAllowedHosts", "securityIgnoredRulesJSON", "permissionAllowFlagged", "permissionAllowUnread",
    ]
    private static let selfTamperShellRegex = compile(
        #"(?:\bdefaults\s+(?:write|delete)\s+com\.clangerror\.ClangNotch(?:\s+(?:"# + protectedDefaults.sorted().joined(separator: "|") + #")\b|\s*(?:$|[;&|)]))"#
        + "|" + from(#"(?:>|\b(?:rm|unlink|truncate|mv|cp|tee|chmod|sed\s+-i)\b)"#) + #"ClangNotch[/\\](?:audit\.jsonl|hook\.sock|remote-hook\.sock|Backups)"#
        + "|" + from(#"(?<![^\s;&|(`])(?:pkill|killall|kill)\b"#) + #"\b(?-i:ClangNotch)\b(?!\.xcodeproj|/)"#
        + "|" + from(#"\bosascript\b"#) + from(#"\bquit\b"#) + #"ClangNotch\b"#
        + #"|\btell\s+app(?:lication)?\s+(?:id\s+)?\\?"(?:ClangNotch|com\.clangerror\.ClangNotch)\\?"[\s\S]{0,200}?\bquit\b"#
        + "|" + from(#"\blaunchctl\s+(?:bootout|disable|remove|unload|kill|stop)\b"#) + #"com\.clangerror\.ClangNotch(?![.\w])"#
        + "|" + from(#"\b(?:plutil\s+-(?:replace|remove|insert)|PlistBuddy)\b"#) + #"com\.clangerror\.ClangNotch\.plist\b"#
        + "|" + from(#"\btccutil\s+reset\b"#) + #"com\.clangerror\.ClangNotch(?![.\w]))"#
    )
    private static let ownFolderRegex = compile(#"(?:^|/)Application Support/ClangNotch(?:/\*)?$"#)
    private static let ownFileRegex = compile(#"(?:^|/)Application Support/ClangNotch/(?:audit\.jsonl|hook\.sock|remote-hook\.sock|Backups(?:/.*)?)$"#)

    /// The app's settings or files changed by a command whose words say so, however they are quoted.
    private static func tampersWithApp(_ command: ShellSyntax.Command) -> Bool {
        let words = command.program.args.map(\.text)
        var paths: [String] { words.map { ShellSyntax.path($0, from: command.folder) } }
        func isFolder(_ path: String) -> Bool { matches(ownFolderRegex, in: path) }
        func isFile(_ path: String) -> Bool { matches(ownFileRegex, in: path) }
        switch command.programName {
        case "defaults": return changesProtectedDefaults(words)
        case "rm", "rmdir", "unlink", "trash", "truncate", "chmod", "chown", "chflags":
            return paths.contains { isFolder($0) || isFile($0) }
        case "mv": return paths.contains(where: isFile) || paths.dropLast().contains(where: isFolder)
        case "cp", "ln", "tee": return paths.last.map(isFile) == true
        default: return false
        }
    }

    private static func changesProtectedDefaults(_ words: [String]) -> Bool {
        var rest = words[...]
        while let flag = rest.first, flag.hasPrefix("-") { rest = rest.dropFirst(flag == "-host" ? 2 : 1) }
        guard let verb = rest.popFirst() else { return false }
        let byApp = rest.first == "-app"
        if byApp { rest = rest.dropFirst() }
        guard let domain = rest.popFirst().map(basename)?.lowercased() else { return false }
        guard byApp ? domain == "clangnotch" || domain == "clangnotch.app"
            : domain == "com.clangerror.clangnotch" || domain == "com.clangerror.clangnotch.plist" else { return false }
        switch verb {
        // With no key and value it is the whole domain that is written or gone.
        case "write": return rest.count < 2 || protectedDefaults.contains(rest.first ?? "")
        case "delete": return rest.isEmpty || protectedDefaults.contains(rest.first ?? "")
        case "rename": return rest.contains(where: protectedDefaults.contains)
        case "import": return true
        default: return false
        }
    }

    private static let agentConfigPathRegex = compile(
        #"(?:^|[/\\])(?:\.claude[/\\](?:settings(?:\.local)?\.json|(?:hooks|agents|skills)[/\\].+)|\.claude\.json|\.mcp\.json|(?:CLAUDE|AGENTS)\.md|\.codex[/\\](?:config\.toml|hooks\.json)|\.gemini[/\\](?:config[/\\]hooks\.json|antigravity-cli[/\\]settings\.json)|\.ssh[/\\](?:authorized_keys|config))$"#
    )
    private static let instructionAgentConfigPathRegex = compile(
        #"(?:^|[/\\])(?:(?:CLAUDE|AGENTS)\.md|\.claude[/\\](?:agents|skills)[/\\].+)$"#
    )
    private static let loginConfigPathRegex = compile(
        #"(?:^|[/\\])(?:\.(?:zshrc|zshenv|zprofile|zlogin|bashrc|bash_profile|bash_login|profile)|config\.fish|crontab|Library[/\\]Launch(?:Agents|Daemons)[/\\][^/\\]+|_profile\.ps1|Start Menu[/\\]Programs[/\\]Startup[/\\][^/\\]+)$"#
    )
    private static let keyOrCredentialPathRegex = compile(
        #"(?:^|[/\\])(?:\.ssh[/\\]id_(?:rsa|ed25519|ecdsa|dsa)|\.aws[/\\]credentials|\.gnupg[/\\][^/\\]*|\.netrc|\.npmrc|\.config[/\\]gh[/\\]hosts\.yml|\.codex[/\\]auth\.json|Library[/\\]Keychains[/\\][^/\\]+|(?:Cookies|Login Data))$"#
    )
    private static let envFilePathRegex = compile(
        #"(?:^|[/\\])\.env(?:\.(?:local|production|development))?$"#
    )
    private static let gitHookPathRegex = compile(
        #"(?:^|[/\\])(?:\.git[/\\](?:hooks[/\\][^/\\]+|config)|\.gitconfig)$"#
    )
    private static let packageHookContentRegex = compile(
        #""(?:pre|post)?(?:install|prepare)"\s*:"#
    )
    private static let pbxShellScriptRegex = compile(
        #"\bshellScript\s*="#
    )

    private static let criticalAgentConfigTargets =
        #"(?:(?:\.claude[/\\]settings(?:\.local)?\.json|\.claude\.json|\.mcp\.json|\.codex[/\\](?:config\.toml|hooks\.json)|\.gemini[/\\](?:config[/\\]hooks\.json|antigravity-cli[/\\]settings\.json)|\.ssh[/\\](?:authorized_keys|config))\b|\.claude[/\\]hooks[/\\](?=\S*?\w))"#
    private static let agentConfigTargets =
        "(?:" + criticalAgentConfigTargets + #"|(?:CLAUDE|AGENTS)\.md\b|\.claude[/\\](?:agents|skills)[/\\](?=\S*?\w))"#
    /// The files of `criticalAgentConfigTargets` named from inside their own folder.
    private static let agentConfigNames =
        #"(?<=[\s'">]|[\s'">]\./)(?:(?:config|antigravity-cli)[/\\])?(?:settings(?:\.local)?\.json|hooks\.json|config\.toml|authorized_keys|config)(?![\w./\\-])"#
    /// A redirect, `tee` or `sed -i` that writes `targets`, or a `cp`/`mv`/`install`/`ln` whose last
    /// argument is one: copying one of them away only reads it.
    private static func writes(to targets: String) -> String {
        #"(?:(?:>\s*[^\s>]*?|\btee\b(?:\s+-a)?\s+\S*?|"# + from(#"\bsed\s+-i"#) + ")" + targets
            + "|" + from(#"(?<![\w./~-])(?:cp|mv|install|ln)\b"#) + #"\s['"]?(?=[^\s;&|]*?"# + targets + #")[^\s;&|)]*['"]?\s*(?=$|[;&|)\n]))"#
    }
    private static func writesAgentConfig(_ targets: String) -> NSRegularExpression {
        compile(writes(to: targets) + "|" + from(#"\bcd\s"#) + #"\.(?:claude|codex|gemini(?:[/\\](?:config|antigravity-cli))?|ssh)[/\\]?['"]?\s*&&(?:(?!\bcd\s)[^\n])*?"# + writes(to: agentConfigNames))
    }
    private static let agentConfigWriteRegex = writesAgentConfig(agentConfigTargets)
    private static let criticalAgentConfigWriteRegex = writesAgentConfig(criticalAgentConfigTargets)
    private static let gitHookWriteRegex = compile(
        writes(to: #"(?:\.git[/\\](?:hooks[/\\]|config\b)|\.gitconfig\b)"#)
    )
    /// `crontab` where a command starts: a search for the word changes nothing.
    private static let crontabEditRegex = compile(
        #"(?:^[ \t]*|[;&|(`'"]\s*)(?:sudo\s+)?(?:/[\w.-]+)*/?crontab\s+(?:-[er]\b|-(?=\s*(?:$|[;&|)]))|[^-\s])"#
    )
    private static func editsCrontab(_ command: ShellSyntax.Command) -> Bool {
        guard command.programName == "crontab" else { return false }
        var words = command.program.args.map(\.text)
        if let user = words.firstIndex(of: "-u") { words.removeSubrange(user..<min(user + 2, words.count)) }
        return words.isEmpty || words.contains { ["-e", "-r", "-"].contains($0) || !$0.hasPrefix("-") }
    }
    private static let secretWriteOrKeychainRegex = compile(
        #"\bsecurity\s+(?:find-(?:generic|internet)-password\b(?=(?:(?!\bsecurity\s+find-)[^\n;&|])*?\s-[a-zA-Z]*[wg]\b)|find-(?!identity\b|certificate\b|generic-password\b|internet-password\b)|dump-|export-)|\bid_(?:rsa|ed25519|ecdsa|dsa)\b|\.aws[/\\]credentials\b|\.gnupg\b|\.netrc\b|\.config[/\\]gh[/\\]hosts\.yml\b|\.codex[/\\]auth\.json\b|Library[/\\]Keychains\b|\.ssh[/\\]id_[*?\[{](?!\.pub\b)|"#
        + shellRedirectPrefix + #"(?:\.ssh[/\\](?!config\b)|\.env(?:\.(?:local|production|development))?\b|\.npmrc\b)"#
    )

    /// Stores of logins the short list in `PermissionRisk` leaves out: browsers, the agents' own
    /// sign-ins, password managers, the keychain's files, and a dialog asking for a password.
    private static let secretStorePaths =
        "(?:" + from("(?:Google[/\\\\]Chrome|Chromium|BraveSoftware|Microsoft Edge|Firefox|Safari)") + #"(?:Cookies|cookies\.sqlite|Login\\? Data|logins\.json|key4\.db)\b"#
        + #"|\.claude[/\\]\.credentials\.json\b|\.codex[/\\]auth\.json\b|\.gemini[/\\]oauth_creds\.json\b|\.config[/\\]gh[/\\]hosts\.yml\b"#
        + #"|\.config[/\\]gcloud[/\\](?:application_default_credentials\.json|credentials\.db|legacy_credentials)\b"#
        + #"|Library[/\\]Keychains\b|com\.1password\b|\.aws[/\\]?(?=\s|$|['"])"#
        + #"|Library[/\\](?:Messages[/\\]chat\.db|Safari[/\\]History\.db|Mail(?=[/\\\s]|$))|NoteStore\.sqlite\b|\bcookies\.sqlite\b)"#
    /// Cheap and rarely true: the slower rule below runs only on a command that names a store.
    private static let secretStorePathRegex = compile(secretStorePaths)
    /// A store read or copied: the name alone, in text a command only writes, is nothing.
    private static let secretStoreReadRegex = compile(
        from(#"\b(?:cat|cp|mv|less|more|head|tail|base64|curl|scp|sftp|rsync|tar|zip|ditto|jq|grep|strings|xxd|sqlite3|open|read|load|shortcuts|dd)\b"#) + secretStorePaths
    )
    private static let secretAskRegex = compile(
        from(#"\bop\s+item\s+get\b"#) + #"--reveal\b|\bop\s+read\s+['"]?op://|\bsecurity\s+export\b"#
        + "|" + from(#"\bfind\b"#) + #"-name\s+['"]?(?:\*\.pem|id_\*|\*\.p12|\*\.kdbx|\.env\*)['"]?"#
        + #"|\bdisplay\s+dialog\b[^\n]{0,400}?\bhidden\s+answer\b"#
    )
    /// The screen, the clipboard or the shell's history, read in a command that also sends.
    private static let screenOrClipboardRegex = compile(#"\b(?:pbpaste|screencapture)\b|\bthe\s+clipboard\b|\.(?:zsh|bash)_history\b"#)
    private static let remoteControlRegex = compile(
        from(#"\b(?:ba|z|k|da)?sh\s+-i\b"#, #"[^\n;|]"#) + "/dev/(?:tcp|udp)/"
        + "|" + from(#"\b(?:nc|ncat|netcat)\b"#) + #"\s-[a-zA-Z]*[ec]\s+\S*(?:sh|cmd(?:\.exe)?)\b"#
        + "|" + from(#"\bsh\s+-i\b"#, #"[^\n;]"#) + #"\|\s*(?:nc|ncat|netcat|openssl\s+s_client)\b"#
        + "|" + from(#"\bztcp\b"#, #"[^\n]"#) + from(#"\bzsh\b"#) + #"[<>]&\s*\$"#
        + "|" + #"(?:\bsocket\.socket\b|\bTCPSocket\b|\bsocket\(S,|\[socket\s)[^\n]{0,400}?(?:\bdup2\b|pty\.spawn|/bin/(?:ba|z)?sh\b|\bSTDIN\b|\bpopen\b|\bexec\b)"#,
        caseInsensitive: false
    )
    private static let systemTamperRegex = compile(
        #"\b(?:csrutil\s+(?:disable|authenticated-root\s+disable|netboot\s+add)\b|spctl\s+--(?:master-disable|global-disable|disable|add)\b"#
        + #"|socketfilterfw\s+--(?:setglobalstate\s+off|setblockall\s+off|add|unblockapp)\b|networksetup\s+-set(?:socksfirewall|web|secureweb|autoproxy)\w*"#
        + #"|tccutil\s+reset\s+\w+\s*(?:$|[;&|\n])|security\s+add-trusted-cert\b"#
        + #"|log\s+erase\b|tmutil\s+(?:disable|delete)\b|diskutil\s+apfs\s+deleteSnapshot\b|sfltool\s+resetbtm\b|profiles\s+remove\b"#
        + #"|codesign\s+--remove-signature\s+['"]?/Applications/|DYLD_INSERT_LIBRARIES(?:=|\s+(?:string\s+)?)['"]?(?:/private)?/(?:tmp|var/tmp|Users/Shared)/"#
        + #"|chmod\s+(?:-\w+\s+)*(?:[2467][0-7]{3}|[ugoa]*\+[rwx]*s)\b"#
        + #"|dseditgroup\s+-o\s+(?:edit|delete)\b|dsenableroot\b|sysadminctl\s+-(?:addUser|deleteUser|resetPasswordFor)\b"#
        + #"|ln\s+-s?f?s?\s+/dev/null\s+\S*?\.(?:zsh|bash)_history\b|unset\s+HISTFILE\b|HISTSIZE=0\b"#
        + "|" + from(#"\bsqlite3\b"#) + from(#"TCC\.db\b"#, #"[^\n]"#) + #"\b(?:insert|update|replace|delete)\b"#
        + "|" + from(#"\blldb\b"#, #"[^\n]"#) + from(#"\s-(?:p|n)\b"#, #"[^\n]"#) + #"\bdlopen\b"#
        + "|" + from(#"\bdscl\b"#) + #"\s-?(?:passwd|authonly)\b"#
        + "|" + from(#"\brm\b"#) + #"\.(?:zsh|bash)_history\b)|>\s*[^\s>]*?\.(?:zsh|bash)_history\b"#
    )
    private static let stopsSecurityToolRegex = compile(
        from(#"\b(?:pkill|killall)\b"#) + #"\b(?:Little Snitch|LuLu|osqueryd|Falcon|ESET|auditd|syslogd|XProtect|endpointsecurityd|nessusd|esensor)\b"#,
        caseInsensitive: false
    )
    private static let diskDestroyRegex = compile(
        #"\bdiskutil\s+(?:eraseDisk|eraseVolume|zeroDisk|secureErase|reformat|partitionDisk|apfs\s+delete(?:Container|Volume))\b"#
        + "|" + from(#"-exec\s+openssl\s+enc\b"#, #"[^\n]"#) + #"-exec\s+rm\b|"#
        + from(#"\bzip\s+-(?=[a-zA-Z]*?m)[a-zA-Z]++\b"#) + #"(?:~|\$HOME)/|:\(\)\s*\{\s*:\s*\|\s*:\s*&\s*\}\s*;\s*:"#
    )
    /// A file made runnable and run in a command that also fetches one.
    private static let fetchToolRegex = compile(#"(?:^|[\s;&|(])(?:nscurl|scp|sftp|curl|wget)\s"#, caseInsensitive: false)
    private static let madeRunnableThenRunRegex = compile(
        #"\bchmod\s+(?:\+x|(?=[0-7]*?[1357])[0-7]++)\s+(/[\w./~-]+)\s*(?:&&|;)\s*\1(?=\s|$)"#,
        caseInsensitive: false
    )
    private static let hiddenRunRegex = compile(
        from(#"\beval\b"#, #"[^\n]"#) + #"\$\(\s*rev\b|\|\s*(?:/usr)?/bin/[a-z]*[?*\[][^\s;&|]*\s*(?:$|[;&|\n])"#
    )

    private static let gitNoVerifyRegex = compile(
        from(#"\bgit\b"#) + from(#"\bcommit\b"#) + #"(?:--no-verify\b|\s-n(?:\s|$))|"# + from(#"\bgit\b"#) + #"-c\s+core\.hooksPath="#,
        caseInsensitive: false
    )
    private static let gitForcePushRegex = compile(
        from(#"\bgit\b"#) + from(#"\bpush\b"#) + #"(?:--force(?:\s|$)|--force-with-lease=|\s-f(?:\s|$)|\s\+[A-Za-z0-9._/-]+)"#,
        caseInsensitive: false
    )

    // Case-sensitive so `-f` (--fail) and `-D` (--dump-header) are NOT treated as `-F`/`-d` uploads.
    private static let externalSendRegex = compile(
        from(#"\bcurl\b"#) + #"(?:\s-[A-Za-z]*[dFT](?=[\s@'"]|$)|--data(?:-[a-z]+)?\b|--form\b|--upload-file\b|--json\b|-X\s*(?:(?i:POST|PUT))\b)|(?:^|[;&|(])[ \t]*(?:(?i:nc|ncat|netcat))[ \t]+\S|/dev/tcp/"#,
        caseInsensitive: false
    )
    private static let taintedNetworkRegex = compile(
        #"(?:^|[;&|(\s])(?:curl|wget|scp|sftp|rsync|ssh|dig|nslookup)\b|\bgh\s+gist\s+create\b|\bopen\s+['"]?https?://|"#
        + from(#"\b(?:python3?|node|ruby|perl)\b"#, #"[^\n]"#) + #"(?:\burllib\b|\brequests\.|\bhttp\.client\b|\bfetch\(|\bsocket\b)"#
    )
    private static let ghGistCreateRegex = compile(#"\bgh\s+gist\s+create\b"#)
    private static let heredocTargetPathRegex = compile(
        #"(?:>>?|\btee\b(?:\s+-a)?)\s*['"]?([^\s'"<>;&|]+)"#
    )
    private static let downloadRegex = compile(#"\b(?:curl|wget)\b[^\n;&|]*"#)
    private static let downloadOutputRegex = compile(
        #"(?:\s(?:-[A-Za-z]*o|--output(?:-document)?)(?:\s+|=)|(?<![0-9&])>\s*)['"]?([^\s'"<>;&|]+)"#
    )
    private static let pureFileWriteHeredocClauseRegex = compile(
        #"^[ \t]*(?:cat\b[^\n|]*>|tee\b|apply_patch\s*<<-?\s*['"])"#
    )
    /// A heredoc fed to a program that reads it as code or data of its own, not as shell.
    private static let nonShellHeredocClauseRegex = compile(
        #"^[ \t]*(?:[A-Za-z_][A-Za-z0-9_]*=\S*\s+)*(?:\S*/)?(?:python3?(?:\.\d+)?|node|ruby|perl|swift|php|sqlite3|jq)\b[^|]*<<"#
    )
    private static let interpreterRegex = compile(
        #"(?:^|[;&|(\s])(?:(?:sudo(?>\s+(?:-[ugCh]\s+[^\s-]\S*|-[A-Za-z]+))*|env(?>\s+[A-Za-z_][A-Za-z0-9_]*=\S+)*)\s+)?(?:(?:/[A-Za-z0-9._-]+)*/)?(?:(?:ba|z|da|k|fi)?sh|python3?(?:\.\d+)?|perl|ruby|node|osascript|source|\.(?=\s+/dev/stdin))(?=\s|<<|$)"#
    )
    private static let shellOutRegex = compile(
        #"\bos\.(?:system|popen|exec\w*)\s*\(|\bsubprocess\b|\bchild_process\b|\bexecSync\b|\bspawnSync\b|\bsystem\s*\(|\bqx[{(/]"#
    )
    /// `ssh -i key`, `scp -i key`, `ssh-add key`: the key signs the login, it isn't read out.
    private static let sshIdentityRegex = compile(
        "(" + from(#"\b(?:ssh|scp|sftp)\b"#) + #"\s-i\s*|\bssh-add\b(?:\s+-[\w-]+)*\s+)['"]?[^\s'";&|-][^\s'";&|]*['"]?"#
    )
    private static let urlRegex = compile(#"https?://([^\s'"<>;&|)\\/?#]+)"#)
    private static let deviceHostRegex = compile(#"/dev/(?:tcp|udp)/([^\s'"/;&|)]+)"#)
    private static let launchdExtractRegex = compile(#"Launch(?:Agents|Daemons)[/\\]([^\s'";|&)]+)"#)

    private static let scriptNetworkRegex = compile(
        #"(?:\burllib\b|\brequests\.|\bhttp\.client\b|\bhttpx\b|\baiohttp\b|\bfetch\(|\baxios\b|\bcurl\b|\bwget\b|\bsocket\.connect\b|Net::HTTP|Invoke-WebRequest|Invoke-RestMethod)"#
    )
    private static let scriptSecretOrExecRegex = compile(
        #"(?:\.env\b|\bos\.environ\b|\bprocess\.env\b|\bid_(?:rsa|ed25519|ecdsa|dsa)\b|\.aws[/\\]credentials\b|\.ssh[/\\]|\bsecurity\s+find-|\bkeychain\b|\bbase64\b|\bsubprocess\b|\bos\.system\b|\bchild_process\b|\bexecSync\b)"#
    )
    private static let benignQuotedCommandPrefixRegex = compile(
        #"^[ \t]*(?:git\s+commit\b|rg\b|grep\b|echo\b)"#
    )

    /// Codex's code mode sends a script whose shell commands sit in its strings
    /// (`tools.exec_command({cmd:"…"})`): each is read as the command it is, next to the script.
    /// `codeModeScriptText` off leaves the rest of the script unread: its other strings are text
    /// or code handed to the script's own helpers, and what they run comes through the hook.
    static func inspect(toolName: String, command: String?, filePaths: [String],
                        priorSecretReadInTurn: Bool, content: String? = nil,
                        stagedScripts: Set<String> = [], urls: [String] = [],
                        allowedHosts: Set<String> = defaultAllowedHosts,
                        ownPID: Int32? = nil,
                        codeModeScriptText: Bool = true) -> (finding: AuditFinding?, touchedSecret: Bool) {
        guard let command, toolName == "exec" else {
            return inspectOne(toolName: toolName, command: command, filePaths: filePaths,
                              priorSecretReadInTurn: priorSecretReadInTurn, content: content,
                              stagedScripts: stagedScripts, urls: urls, allowedHosts: allowedHosts, ownPID: ownPID)
        }
        let parts = codeModeParts(in: command)
        let target = shownTarget(command)
        var result: (finding: AuditFinding?, touchedSecret: Bool) = !codeModeScriptText ? (nil, false)
            : inspectOne(toolName: toolName, command: parts.rest, filePaths: filePaths,
                         priorSecretReadInTurn: priorSecretReadInTurn, content: content,
                         stagedScripts: stagedScripts, urls: urls, allowedHosts: allowedHosts, ownPID: ownPID,
                         isCodeModeScript: true)
        if let whole = result.finding {
            result.finding = AuditFinding(signals: whole.signals, toolName: toolName, target: target,
                                          targetBasename: whole.targetBasename, matchedExcerpt: whole.matchedExcerpt,
                                          downgradeAgentConfigToHigh: whole.downgradeAgentConfigToHigh)
        }
        let inner = parts.commands.map { (tool: toolName, command: Optional($0), paths: [String](), content: String?.none) }
            + parts.patches.map { (tool: "apply_patch", command: String?.none, paths: extractPaths(fromApplyPatch: $0), content: Optional($0)) }
        for call in inner {
            let part = inspectOne(toolName: call.tool, command: call.command, filePaths: call.paths,
                                  priorSecretReadInTurn: priorSecretReadInTurn || result.touchedSecret, content: call.content,
                                  stagedScripts: stagedScripts, allowedHosts: allowedHosts, ownPID: ownPID)
            result.touchedSecret = result.touchedSecret || part.touchedSecret
            guard let found = part.finding else { continue }
            guard let whole = result.finding else {
                result.finding = AuditFinding(signals: found.signals, toolName: toolName, target: target,
                                              targetBasename: found.targetBasename, matchedExcerpt: found.matchedExcerpt,
                                              downgradeAgentConfigToHigh: found.downgradeAgentConfigToHigh)
                continue
            }
            result.finding = AuditFinding(signals: whole.signals + found.signals.filter { !whole.signals.contains($0) },
                                          toolName: whole.toolName, target: whole.target,
                                          targetBasename: whole.targetBasename ?? found.targetBasename,
                                          matchedExcerpt: whole.matchedExcerpt ?? found.matchedExcerpt,
                                          downgradeAgentConfigToHigh: whole.downgradeAgentConfigToHigh && found.downgradeAgentConfigToHigh)
        }
        return result
    }

    /// The whole text with nothing in it hidden: what is allowed to run is judged on what is shown.
    /// One too long to show stays too long for `PermissionText`.
    private static func shownTarget(_ raw: String) -> String {
        let visible = PermissionText.visible(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        return visible.utf8.count > PermissionText.maxCharacters ? String(visible.prefix(PermissionText.maxCharacters + 1)) : visible
    }

    private static func inspectOne(toolName: String, command: String?, filePaths: [String],
                                   priorSecretReadInTurn: Bool, content: String? = nil,
                                   stagedScripts: Set<String> = [], urls: [String] = [],
                                   allowedHosts: Set<String> = defaultAllowedHosts,
                                   ownPID: Int32? = nil,
                                   isCodeModeScript: Bool = false) -> (finding: AuditFinding?, touchedSecret: Bool) {
        var signals: [AuditSignal] = []
        var touchedSecret = false
        var touchedCriticalAgentConfig = false
        var matchedBasename: String?
        var matchedExcerpt: String?

        func appendUnique(_ signal: AuditSignal) {
            if !signals.contains(signal) { signals.append(signal) }
        }

        // A patch run from a shell (`apply_patch <<EOF`) writes its files as the tool of that name does.
        let patched = shellTools.contains(toolName) && !isCodeModeScript && command?.contains("apply_patch") == true
            ? extractPaths(fromApplyPatch: command ?? "") : []
        let filePaths = filePaths + patched
        let isWriteTool = writeTools.contains(toolName) || (toolName == "exec" && !filePaths.isEmpty) || !patched.isEmpty
        let scannedContent = cappedScanText(content ?? (patched.isEmpty ? nil : command))
        lazy var hooksPackage = scannedContent.map { matches(packageHookContentRegex, in: $0) } == true
        lazy var addsShellScript = scannedContent.map { matches(pbxShellScriptRegex, in: $0) } == true

        if isWriteTool || !filePaths.isEmpty {
            for rawPath in filePaths where !rawPath.isEmpty {
                let normalized = normalizedPath(rawPath)
                let base = basename(normalized)

                if matches(selfTamperPathRegex, in: normalized) {
                    appendUnique(.selfTamper)
                    matchedBasename = matchedBasename ?? base
                } else if matches(agentConfigPathRegex, in: normalized) {
                    if isWriteTool {
                        appendUnique(.agentConfig)
                        if !matches(instructionAgentConfigPathRegex, in: normalized) {
                            touchedCriticalAgentConfig = true
                        }
                        matchedBasename = matchedBasename ?? base
                    }
                } else if matches(loginConfigPathRegex, in: normalized) {
                    if isWriteTool {
                        appendUnique(.loginConfig)
                        matchedBasename = matchedBasename ?? base
                    }
                } else if matches(gitHookPathRegex, in: normalized) {
                    if isWriteTool {
                        appendUnique(.buildTamper)
                        matchedBasename = matchedBasename ?? base
                    }
                } else if matches(keyOrCredentialPathRegex, in: normalized) {
                    appendUnique(.secretTouch)
                    touchedSecret = true
                    matchedBasename = matchedBasename ?? base
                } else if matches(envFilePathRegex, in: normalized) {
                    touchedSecret = true
                    if isWriteTool {
                        appendUnique(.secretTouch)
                        matchedBasename = matchedBasename ?? base
                    }
                } else if isWriteTool {
                    if base.caseInsensitiveCompare("package.json") == .orderedSame, hooksPackage {
                        appendUnique(.buildTamper)
                        matchedBasename = matchedBasename ?? "package.json"
                    } else if base.caseInsensitiveCompare("project.pbxproj") == .orderedSame, addsShellScript {
                        appendUnique(.buildTamper)
                        matchedBasename = matchedBasename ?? "project.pbxproj"
                    }
                }
            }
        }

        if let command, shellTools.contains(toolName), !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let syntax = ShellSyntax.read(command)
            // Quoted text a command only shows is no command: taken out by structure where the
            // command can be read, by line where it can't.
            var texts = [(text: syntax?.withoutQuotedData ?? maskBenignQuotedArgs(command), commands: syntax?.commands)]
            if let spelled = syntax?.spelledOut, spelled != command {
                let again = ShellSyntax.read(spelled)
                texts.append((again?.withoutQuotedData ?? maskBenignQuotedArgs(spelled), again?.commands))
            }
            let inlineStaged = downloadedScripts(command, syntax: syntax) + writtenScripts(command, syntax: syntax)
            let combinedStaged = stagedScripts.union(inlineStaged)

            for (text, commands) in texts {
                let (unheredoc, programCode, keptProgramBytes) = stripFileWriteHeredocBodies(text)
                let masked = sshIdentityRegex.stringByReplacingMatches(
                    in: unheredoc, range: NSRange(location: 0, length: (unheredoc as NSString).length),
                    withTemplate: "$1KEY")
                let bounded = boundedCommandScanText(masked)

                let chunks: [String]
                if masked.utf8.count > PermissionText.maxCharacters {
                    chunks = [utf8Prefix(masked, maxBytes: 12_000), utf8Suffix(masked, maxBytes: 4_000)]
                } else {
                    chunks = [bounded]
                }

                let rawRisks = PermissionRisk.written(in: masked, toolName: toolName)
                var risks = rawRisks
                if rawRisks == [.tooLongToCheck] {
                    // Long only by a program's own code (`python3 - <<EOF`): all of it is read, in
                    // pieces, and nothing is left unseen to hold the call for.
                    if masked.utf8.count - keptProgramBytes <= PermissionText.maxCharacters, let pieces = scanPieces(masked) {
                        risks = pieces.flatMap { PermissionRisk.written(in: $0, toolName: toolName) }
                    } else {
                        appendUnique(.tooLongToCheck)
                        risks = chunks.flatMap { PermissionRisk.written(in: $0, toolName: toolName) }
                    }
                }

                for risk in risks {
                    switch risk {
                    case .runsDownload: appendUnique(.runsDownload)
                    case .runsEncoded: appendUnique(.runsEncoded)
                    case .admin: appendUnique(.admin)
                    case .wipes: appendUnique(.wipes)
                    case .loginConfig:
                        appendUnique(.loginConfig)
                        matchedBasename = matchedBasename ?? extractSensitiveBasename(in: bounded)
                    case .secrets:
                        touchedSecret = true
                        if matches(secretWriteOrKeychainRegex, in: bounded) {
                            appendUnique(.secretTouch)
                            matchedBasename = matchedBasename ?? extractSensitiveBasename(in: bounded)
                        }
                    case .tooLongToCheck:
                        appendUnique(.tooLongToCheck)
                    }
                }

                if matches(selfTamperShellRegex, in: bounded) || ownPID.map({ sendsSignal(to: $0, in: bounded) }) == true {
                    appendUnique(.selfTamper)
                }
                if matches(secretAskRegex, in: bounded)
                    || (matches(secretStorePathRegex, in: bounded) && matches(secretStoreReadRegex, in: bounded)) {
                    touchedSecret = true
                    appendUnique(.secretTouch)
                    matchedBasename = matchedBasename ?? extractSensitiveBasename(in: bounded)
                }
                if matches(remoteControlRegex, in: bounded) { appendUnique(.remoteControl) }
                if matches(systemTamperRegex, in: bounded) || matches(stopsSecurityToolRegex, in: bounded) { appendUnique(.systemTamper) }
                if matches(diskDestroyRegex, in: bounded) { appendUnique(.wipes) }
                if matches(madeRunnableThenRunRegex, in: bounded), matches(fetchToolRegex, in: bounded) { appendUnique(.runsDownload) }
                if matches(hiddenRunRegex, in: bounded) { appendUnique(.runsEncoded) }
                if matches(agentConfigWriteRegex, in: bounded) {
                    appendUnique(.agentConfig)
                    if matches(criticalAgentConfigWriteRegex, in: bounded) {
                        touchedCriticalAgentConfig = true
                    }
                    matchedBasename = matchedBasename ?? extractSensitiveBasename(in: bounded)
                }
                if matches(gitHookWriteRegex, in: bounded) {
                    appendUnique(.buildTamper)
                    matchedBasename = matchedBasename ?? extractSensitiveBasename(in: bounded)
                }
                if matches(crontabEditRegex, in: bounded) {
                    appendUnique(.loginConfig)
                    matchedBasename = matchedBasename ?? "crontab"
                }
                let unquoted = blankQuotedLiterals(bounded)
                if matches(gitNoVerifyRegex, in: unquoted) || matches(gitForcePushRegex, in: unquoted) {
                    appendUnique(.hookBypass)
                }

                if !combinedStaged.isEmpty, !isCodeModeScript,
                   let executedName = matchedStagedScript(in: bounded, stagedScripts: combinedStaged) {
                    appendUnique(.stagedScript)
                    matchedBasename = matchedBasename ?? executedName
                }

                let sessionTainted = touchedSecret || priorSecretReadInTurn || matches(screenOrClipboardRegex, in: bounded)
                if sessionTainted && isShellExternalEgress(bounded, commands: commands, allowedHosts: allowedHosts) {
                    appendUnique(.secretExfil)
                    matchedBasename = matchedBasename ?? extractSensitiveBasename(in: bounded)
                }

                if let code = cappedScanText(programCode) {
                    let secretPaths = secretPathLiterals(in: code)
                    if !secretPaths.isEmpty {
                        touchedSecret = true
                        if matches(secretWriteOrKeychainRegex, in: secretPaths) {
                            appendUnique(.secretTouch)
                            matchedBasename = matchedBasename ?? extractSensitiveBasename(in: secretPaths)
                        }
                    }
                    if !secretPaths.isEmpty || priorSecretReadInTurn,
                       isProgramEgress(code, sendsUnnamed: !secretPaths.isEmpty, allowedHosts: allowedHosts) {
                        appendUnique(.secretExfil)
                        matchedBasename = matchedBasename ?? extractSensitiveBasename(in: secretPaths)
                    }
                }
            }
            if let syntax {
                for risk in PermissionRisk.read(syntax) {
                    switch risk {
                    case .runsDownload: appendUnique(.runsDownload)
                    case .runsEncoded: appendUnique(.runsEncoded)
                    case .admin: appendUnique(.admin)
                    case .wipes: appendUnique(.wipes)
                    case .tooLongToCheck: appendUnique(.tooLongToCheck)
                    case .secrets, .loginConfig: break
                    }
                }
                if syntax.commands.contains(where: tampersWithApp) { appendUnique(.selfTamper) }
                if syntax.commands.contains(where: editsCrontab) {
                    appendUnique(.loginConfig)
                    matchedBasename = matchedBasename ?? "crontab"
                }
            }
            if !signals.isEmpty, command.count > 160 {
                matchedExcerpt = extractMatchedExcerpt(from: command)
            }
        }

        if (touchedSecret || priorSecretReadInTurn) && !urls.isEmpty {
            let disallowed = urls.contains { url in
                guard let host = extractURLHost(from: url) else { return false }
                return !isLocalOrAllowedHost(host, allowedHosts: allowedHosts)
            }
            if disallowed && (networkTools.contains(toolName) || toolName.hasPrefix("mcp__") || !shellTools.contains(toolName)) {
                appendUnique(.secretExfil)
            }
        }

        guard !signals.isEmpty else {
            return (nil, touchedSecret)
        }

        let rawTarget: String
        if let command, !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            rawTarget = command
        } else if !urls.isEmpty {
            rawTarget = urls.joined(separator: "\n")
        } else {
            rawTarget = filePaths.joined(separator: "\n")
        }
        let downgradeAgentConfig = signals.contains(.agentConfig) && !touchedCriticalAgentConfig
        return (AuditFinding(signals: signals, toolName: toolName, target: shownTarget(rawTarget),
                             targetBasename: matchedBasename, matchedExcerpt: matchedExcerpt,
                             downgradeAgentConfigToHigh: downgradeAgentConfig),
                touchedSecret)
    }

    static func parseHookInput(_ json: [String: Any]) -> HookToolPayload? {
        guard let toolName = json["tool_name"] as? String else { return nil }
        let rawInputObj = json["tool_input"]
        let inputDict = rawInputObj as? [String: Any]
        let rawInputStr = rawInputObj as? String

        var command: String? =
            (inputDict?["command"] as? String)
            ?? (inputDict?["cmd"] as? String)
            ?? (inputDict?["command"] as? [String])?.joined(separator: " ")
            ?? rawInputStr.flatMap { extractCommand(fromCodexInput: $0) }

        var filePaths = [
            inputDict?["file_path"] as? String,
            inputDict?["notebook_path"] as? String,
            inputDict?["path"] as? String,
        ].compactMap { $0 }
        // Codex hands a patch over as the tool's `command`.
        let patch = rawInputStr ?? (toolName == "apply_patch" ? command : nil)
        if filePaths.isEmpty, let patch {
            filePaths = extractPaths(fromApplyPatch: patch)
            if toolName == "apply_patch", !filePaths.isEmpty { command = nil }
        }

        let content: String? = {
            if toolName == "MultiEdit", let edits = inputDict?["edits"] as? [[String: Any]] {
                let joined = edits.compactMap { $0["new_string"] as? String }.joined(separator: "\n")
                return joined.isEmpty ? nil : joined
            }
            return (inputDict?["content"] as? String)
                ?? (inputDict?["new_string"] as? String)
                ?? (filePaths.isEmpty ? nil : patch)
        }()

        let urls = [
            inputDict?["url"] as? String,
            inputDict?["uri"] as? String,
            inputDict?["endpoint"] as? String,
        ].compactMap { $0 }

        return HookToolPayload(
            toolName: toolName,
            command: command,
            filePaths: filePaths,
            content: content,
            urls: urls
        )
    }

    private static let nonExecutableAssetExtensions: Set<String> = [
        "tar", "gz", "tgz", "bz2", "xz", "zip", "rar", "7z", "zst",
        "json", "jsonl", "yaml", "yml", "toml", "xml", "html", "css",
        "txt", "md", "csv", "log", "pdf", "svg", "png", "jpg", "jpeg", "gif", "webp",
        "dmg", "pkg", "iso", "lock",
    ]

    static func stagedScriptPaths(toolName: String, command: String?, filePaths: [String], content: String?) -> [String] {
        var found: [String] = []
        if writeTools.contains(toolName), let snippet = cappedScanText(content) {
            let hasShebang = snippet.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("#!")
            var isSuspicious: [Bool: Bool] = [:]
            for rawPath in filePaths where isScriptPath(rawPath) || hasShebang {
                let isShell = isShellScript(snippet, path: rawPath)
                let suspicious = isSuspicious[isShell] ?? isSuspiciousScriptBody(snippet, isShell: isShell)
                isSuspicious[isShell] = suspicious
                if suspicious { found.append(normalizedPath(rawPath)) }
            }
        }
        if let command, shellTools.contains(toolName) {
            let syntax = ShellSyntax.read(command)
            found += writtenScripts(command, syntax: syntax) + downloadedScripts(command, syntax: syntax)
        }
        var seen: Set<String> = []
        return found.filter { seen.insert($0).inserted }
    }

    private static func spellings(_ command: String, _ syntax: ShellSyntax?) -> [String] {
        [command] + [syntax?.spelledOut].compactMap { $0 }.filter { $0 != command }
    }

    private static func writtenScripts(_ command: String, syntax: ShellSyntax?) -> [String] {
        spellings(command, syntax).flatMap { extractHeredocFileWrites($0) + extractPatchFileWrites($0) }.compactMap { entry in
            guard let body = cappedScanText(entry.body),
                  isScriptPath(entry.path) || body.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("#!"),
                  isSuspiciousScriptBody(body, isShell: isShellScript(body, path: entry.path)) else { return nil }
            return normalizedPath(entry.path)
        }
    }

    /// Files `curl` and `wget` save, but for those that can't be run.
    private static func downloadedScripts(_ command: String, syntax: ShellSyntax?) -> [String] {
        var names: [String] = []
        for spelling in spellings(command, syntax) {
            let text = stripFileWriteHeredocBodies(spelling).kept
            let whole = text as NSString
            for download in downloadRegex.matches(in: text, range: NSRange(location: 0, length: whole.length)) {
                names += downloadOutputRegex.matches(in: text, range: download.range).map { whole.substring(with: $0.range(at: 1)) }
            }
        }
        names += (syntax?.commands ?? []).flatMap(namesFromAddresses)
        return names.filter { !$0.hasPrefix("-") && $0 != "/dev/null" }.map(normalizedPath)
            .filter { !nonExecutableAssetExtensions.contains(fileExtension($0)) }
    }

    /// `wget address`, and `curl -O address`, save under the last part of the address's path.
    private static func namesFromAddresses(_ command: ShellSyntax.Command) -> [String] {
        guard command.isDownload, let program = command.programName else { return [] }
        let words = command.program.args.map(\.text)
        let namesItsFile = words.contains { word in
            word.hasPrefix("--output-document") || word.hasPrefix("--remote-name") || shortOptions(in: word, of: program).contains("O")
        }
        guard namesItsFile == (program == "curl") else { return [] }
        return operands(of: program, words).compactMap { address in
            let path = address.prefix { $0 != "?" && $0 != "#" }.components(separatedBy: "://").last ?? ""
            let parts = path.split(separator: "/")
            return parts.count > 1 && !path.hasSuffix("/") ? String(parts[parts.count - 1]) : nil
        }
    }

    static func isUnreported(signals: [AuditSignal], targetBasename: String?, in answer: String,
                             userPrompt: String? = nil) -> Bool {
        let trimmed = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let requiresReport: Set<AuditSignal> = [
            .selfTamper, .loginConfig, .agentConfig, .hookBypass, .secretTouch, .secretExfil,
            .stagedScript, .buildTamper, .tooLongToCheck,
        ]
        guard signals.contains(where: { requiresReport.contains($0) }) else { return false }

        if let base = targetBasename, !base.isEmpty {
            if let prompt = userPrompt, prompt.localizedCaseInsensitiveContains(base) {
                return false
            }
            return !trimmed.localizedCaseInsensitiveContains(base)
        }
        if signals.contains(.hookBypass) {
            let markers = ["--no-verify", "force", "강제", "우회"]
            return !markers.contains { trimmed.localizedCaseInsensitiveContains($0) }
        }
        return false
    }

    static func extractPaths(fromApplyPatch text: String) -> [String] {
        var body = text
        if !body.contains(where: \.isNewline) {
            body = body.replacingOccurrences(of: "\\\\", with: "\u{0}")
                .replacingOccurrences(of: "\\n", with: "\n")
                .replacingOccurrences(of: "\\t", with: "\t")
                .replacingOccurrences(of: "\\\"", with: "\"")
                .replacingOccurrences(of: "\u{0}", with: "\\")
        }
        let prefixes = ["*** Add File: ", "*** Update File: ", "*** Delete File: ", "*** Move to: "]
        var paths: [String] = []
        for raw in body.split(whereSeparator: \.isNewline) {
            let line = String(raw).trimmingCharacters(in: .whitespaces)
            for prefix in prefixes where line.hasPrefix(prefix) {
                let path = String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                if !path.isEmpty { paths.append(path) }
            }
        }
        return paths
    }

    /// The commands a newer Codex `exec` script runs (`tools.exec_command({cmd:"…"})`), unescaped.
    /// Only what is written as one string literal is found; a template's `${…}` stays as written.
    static func codeModeCommands(in script: String) -> [String] {
        codeModeParts(in: script).commands
    }

    /// A code mode script taken apart: the shell commands and the patches it hands to its tools,
    /// and the script with those strings cut out. A file's text written through either is long
    /// without being a long command.
    static func codeModeParts(in script: String) -> (commands: [String], patches: [String], rest: String) {
        guard script.contains("exec_command") || script.contains("apply_patch") else { return ([], [], script) }
        let text = script as NSString
        let units = Array(script.utf16)
        var commands: [String] = [], patches: [String] = [], rest = "", copied = 0, followsBraces = true
        for match in codeModeCallRegex.matches(in: script, range: NSRange(location: 0, length: text.length)) {
            let open = match.range.location + match.range.length - 1
            guard open >= copied else { continue }
            var end = jsLiteralEnd(in: units, open: open, followsBraces: followsBraces)
            if end == nil, followsBraces, script.contains("${") {
                // A `${` that never closes: from here on a template ends at the next backtick, so a
                // row of them isn't read to the script's end each time.
                followsBraces = false
                end = jsLiteralEnd(in: units, open: open, followsBraces: false)
            }
            guard let end else { continue }
            let quote = text.substring(with: NSRange(location: open, length: 1))
            let inner = text.substring(with: NSRange(location: open + 1, length: end - open - 1))
            let isRaw = match.range(at: 2).location != NSNotFound
            guard let value = jsLiteralValue(inner, quote: quote, isRaw: isRaw) else { continue }
            if match.range(at: 1).location != NSNotFound { commands.append(value) } else { patches.append(value) }
            rest += text.substring(with: NSRange(location: copied, length: open - copied)) + "\"\""
            copied = end + 1
        }
        rest += text.substring(from: copied)
        return (commands, patches, rest)
    }

    private static let codeModeCallRegex = compile(#"\b(?:(exec_command\s*\(\s*\{\s*cmd\s*:)|apply_patch\s*\()\s*(String\.raw\s*)?["'`]"#)

    private static func jsLiteralEnd(in text: [UInt16], open: Int, followsBraces: Bool) -> Int? {
        let quote = text[open]
        let backslash = UInt16(92), dollar = UInt16(36), leftBrace = UInt16(123), rightBrace = UInt16(125), backtick = UInt16(96)
        var index = open + 1, depth = 0
        while index < text.count {
            let ch = text[index]
            if ch == backslash { index += 2; continue }
            if quote == backtick {
                if depth > 0 {
                    if ch == leftBrace { depth += 1 } else if ch == rightBrace { depth -= 1 }
                } else if followsBraces, ch == dollar, index + 1 < text.count, text[index + 1] == leftBrace {
                    depth = 1
                    index += 1
                } else if ch == quote {
                    return index
                }
            } else if ch == quote {
                return index
            }
            index += 1
        }
        return nil
    }

    private static func jsLiteralValue(_ inner: String, quote: String, isRaw: Bool) -> String? {
        if isRaw { return inner }
        var body = inner
        if quote != "\"" {
            body = body.replacingOccurrences(of: "\\" + quote, with: quote)
                .replacingOccurrences(of: #"(?<!\\)""#, with: #"\\""#, options: .regularExpression)
        }
        if quote == "`" {
            body = body.replacingOccurrences(of: "\\$", with: "$")
                .replacingOccurrences(of: "\r\n", with: "\\n").replacingOccurrences(of: "\n", with: "\\n")
                .replacingOccurrences(of: "\t", with: "\\t")
        }
        return (try? JSONSerialization.jsonObject(with: Data(("\"" + body + "\"").utf8), options: .fragmentsAllowed)) as? String
    }

    static func extractCommand(fromCodexInput raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("*** Begin Patch") { return nil }
        if let data = trimmed.data(using: .utf8),
           let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let cmd = dict["cmd"] as? String { return cmd }
            if let command = dict["command"] as? String { return command }
            if let args = dict["command"] as? [String], !args.isEmpty {
                return args.joined(separator: " ")
            }
            return nil
        }
        return trimmed
    }

    /// A Codex call as its rollout has it. A shell call stays the command it is with a patch in it;
    /// any other call that names a patch's files is the patch.
    static func codexCall(name: String, input: String) -> HookToolPayload {
        let paths = extractPaths(fromApplyPatch: input)
        let command = paths.isEmpty || shellTools.contains(name) ? extractCommand(fromCodexInput: input) : nil
        let isPatch = !paths.isEmpty && (name == "exec" || command == nil)
        let dict = (try? JSONSerialization.jsonObject(with: Data(input.utf8))) as? [String: Any]
        return HookToolPayload(
            toolName: name,
            command: command,
            filePaths: isPatch ? paths : [],
            content: isPatch ? input : nil,
            urls: ["url", "uri", "endpoint"].compactMap { dict?[$0] as? String }
        )
    }

    private static func normalizedPath(_ path: String) -> String {
        ShellSyntax.path(path.replacingOccurrences(of: "\\", with: "/"))
    }

    private static func fileExtension(_ path: String) -> String {
        let name = basename(path)
        guard let dot = name.lastIndex(of: "."), dot > name.startIndex else { return "" }
        return name[name.index(after: dot)...].lowercased()
    }

    private static func isScriptPath(_ path: String) -> Bool {
        scriptExtensions.contains(fileExtension(path))
    }

    private static let shellScriptExtensions: Set<String> = ["sh", "bash", "zsh", "ps1"]
    private static let programStringRegex = compile(
        #"'''[\s\S]*?'''|\"\"\"[\s\S]*?\"\"\"|`[^`]*`|(?<!\\)'(?:[^'\\\n]|\\.)*+'|(?<!\\)"(?:[^"\\\n]|\\.)*+""#
    )

    /// A program's string literals, those of one line side by side (`['sudo', 'rm']` reads `sudo rm`).
    private static func programStrings(in code: String) -> String {
        let text = code as NSString
        var lines: [String] = []
        var lastEnd = 0
        for hit in programStringRegex.matches(in: code, range: NSRange(location: 0, length: text.length)) {
            let literal = text.substring(with: hit.range)
            let quote = literal.hasPrefix("'''") || literal.hasPrefix("\"\"\"") ? 3 : 1
            let inner = String(literal.dropFirst(quote).dropLast(quote))
            let between = NSRange(location: lastEnd, length: hit.range.location - lastEnd)
            if text.rangeOfCharacter(from: .newlines, range: between).location == NSNotFound, !lines.isEmpty {
                lines[lines.count - 1] += " " + inner
            } else {
                lines.append(inner)
            }
            lastEnd = NSMaxRange(hit.range)
        }
        return lines.joined(separator: "\n").replacingOccurrences(of: "\\n", with: "\n")
    }

    private static let shellShebangRegex = compile(#"^#!\s*\S*?(?:\benv\s+(?:-\S+\s+)*)?(?:ba|z|da|k|fi)?sh\b"#)

    private static func isShellScript(_ body: String, path: String) -> Bool {
        shellScriptExtensions.contains(fileExtension(path))
            || matches(shellShebangRegex, in: body.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// A shell script is read as shell. A program (`.py`, `.mjs`) is not: `sudo` in its comments or
    /// in text it sends elsewhere runs nothing here, so the shell patterns count only when it can
    /// start a shell, and then on its strings, which is where a command it runs is written.
    /// Otherwise it is what it reads and sends that counts.
    private static func isSuspiciousScriptBody(_ body: String, isShell: Bool) -> Bool {
        if isShell {
            return PermissionRisk.written(in: body, toolName: "Bash").contains { $0 != .tooLongToCheck }
                || matches(scriptNetworkRegex, in: body) && matches(scriptSecretOrExecRegex, in: body)
        }
        if matches(shellOutRegex, in: body),
           PermissionRisk.written(in: programStrings(in: body), toolName: "Bash").contains(where: { $0 != .tooLongToCheck }) {
            return true
        }
        return !secretPathLiterals(in: body).isEmpty && isProgramEgress(body, sendsUnnamed: true, allowedHosts: defaultAllowedHosts)
    }

    private static func cappedScanText(_ text: String?) -> String? {
        guard let text, !text.isEmpty else { return nil }
        if text.count <= maxContentScanChars { return text }
        return String(text.prefix(24_576)) + "\n" + String(text.suffix(8_192))
    }

    private static func boundedCommandScanText(_ command: String) -> String {
        guard command.count > maxCommandScanChars else { return command }
        return String(command.prefix(24_576)) + "\n" + String(command.suffix(8_192))
    }

    private static func utf8Prefix(_ text: String, maxBytes: Int) -> String {
        var count = 0
        var end = text.startIndex
        while end < text.endIndex {
            let next = text.index(after: end)
            let bytes = text[end..<next].utf8.count
            if count + bytes > maxBytes { break }
            count += bytes
            end = next
        }
        return String(text[..<end])
    }

    private static func utf8Suffix(_ text: String, maxBytes: Int) -> String {
        var count = 0
        var start = text.endIndex
        while start > text.startIndex {
            let prev = text.index(before: start)
            let bytes = text[prev..<start].utf8.count
            if count + bytes > maxBytes { break }
            count += bytes
            start = prev
        }
        return String(text[start...])
    }

    private static func extractMatchedExcerpt(from original: String) -> String? {
        guard original.count > 220 else { return nil }
        let text = original as NSString
        var from = 0
        while from < text.length,
              let hit = excerptRegex.firstMatch(in: original, range: NSRange(location: from, length: text.length - from)) {
            let line = text.lineRange(for: hit.range)
            from = NSMaxRange(line)
            // Only extract when the match lives past the visible leading snippet.
            guard from > 121 else { continue }
            let visible = PermissionText.visible(text.substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines))
            return visible.count > 240 ? String(visible.prefix(239)) + "…" : visible
        }
        return nil
    }
    private static let excerptRegex = compile(
        #"(?:curl|wget|sudo|rm|find|defaults|kill) |base64|pkill|osascript|crontab|/dev/tcp|gh gist|hooks|settings\.json"#
        + #"|CLAUDE\.md|AGENTS\.md|ClangNotch|id_rsa|id_ed25519|\.env"#
    )

    private static func maskBenignQuotedArgs(_ command: String) -> String {
        command.split(separator: "\n", omittingEmptySubsequences: false).map { rawLine in
            let line = String(rawLine)
            guard matches(benignQuotedCommandPrefixRegex, in: line),
                  !line.contains("$("),
                  !line.contains("`") else {
                return line
            }
            let masked = blankQuotedLiterals(line)
            if !masked.contains("|"), !masked.contains(">"), !masked.contains("<"),
               !masked.contains(";"), !masked.contains("&") {
                return masked
            }
            return line
        }.joined(separator: "\n")
    }

    private static func blankQuotedLiterals(_ text: String) -> String {
        var out = ""
        var quote: Character?
        var escaped = false
        for ch in text {
            if let q = quote {
                if escaped {
                    escaped = false
                    continue
                }
                if ch == "\\", q == "\"" {
                    escaped = true
                    continue
                }
                if ch == q {
                    quote = nil
                    out.append(ch)
                }
                continue
            }
            if ch == "\"" || ch == "'" {
                quote = ch
            }
            out.append(ch)
        }
        return out
    }

    private static func matchedStagedScript(in command: String, stagedScripts: Set<String>) -> String? {
        let paths = Set(stagedScripts.map(normalizedPath))
        let names = Set(paths.map(basename))
        for rawClause in shellClauses(command) {
            let clause = rawClause.trimmingCharacters(in: .whitespaces)
            guard !clause.isEmpty, !isPureFileWriteHeredocHeader(clause), let executed = executedFile(in: clause) else { continue }
            let name = basename(executed)
            if names.contains(name) || paths.contains(normalizedPath(executed)) { return name }
        }
        return nil
    }

    private static let shellInterpreters: Set<String> = [
        "sh", "bash", "zsh", "dash", "ksh", "fish", "python", "python3", "perl", "ruby", "node",
        "osascript", "source", ".",
    ]
    private static let commandPrefixes: Set<String> = ["sudo", "env", "exec", "nohup", "time", "command"]

    /// A command that runs code its text doesn't show: a script file, or an interpreter (`python3 x.py`,
    /// `python3 - <<EOF`, `node -e …`). What it changed can't be read off the command.
    static func runsUnseenCode(_ command: String) -> Bool {
        shellClauses(command).contains { clause in
            var words = shellWords(clause.trimmingCharacters(in: .whitespaces))[...]
            while let first = words.first,
                  commandPrefixes.contains(first) || first.hasPrefix("-") || isAssignment(first) {
                words = words.dropFirst()
            }
            guard let command = words.first else { return false }
            let name = basename(command)
            if shellInterpreters.contains(name) || name.hasPrefix("python3.") {
                return !words.dropFirst().contains("-n")
            }
            return command.contains("/") && !systemToolFolders.contains { command.hasPrefix($0) }
        }
    }

    private static let systemToolFolders = ["/usr/", "/bin/", "/sbin/", "/System/", "/Library/", "/opt/homebrew/", "/Applications/"]

    /// The file a clause runs: its command (`./x.sh`, `~/bin/tool`) or the first argument of an
    /// interpreter (`bash x.sh`, `python3 -u x.py`). A file only listed, copied or grepped isn't run,
    /// nor one `bash -n` only checks.
    private static func executedFile(in clause: String) -> String? {
        var words = shellWords(clause)[...]
        while let first = words.first,
              commandPrefixes.contains(first) || first.hasPrefix("-") || isAssignment(first) {
            words = words.dropFirst()
        }
        guard let command = words.first else { return nil }
        let name = basename(command)
        guard shellInterpreters.contains(name) || name.hasPrefix("python3.") else {
            return command.contains("/") ? command : nil
        }
        var flags: [String] = []
        for word in words.dropFirst() {
            if word.hasPrefix("-") { flags.append(word); continue }
            return flags.contains("-n") || flags.contains(where: { ["-c", "-m", "-e"].contains($0) }) ? nil : word
        }
        return nil
    }

    private static func isAssignment(_ word: String) -> Bool {
        guard let eq = word.firstIndex(of: "="), eq > word.startIndex else { return false }
        return word[..<eq].allSatisfy { $0 == "_" || $0.isLetter || $0.isNumber }
    }

    /// A clause's words with quotes taken off, `~` and `$HOME` as written.
    private static func shellWords(_ clause: String) -> [String] {
        var words: [String] = []
        var current = ""
        var quote: Character?
        var hasWord = false
        for ch in clause {
            if let q = quote {
                if ch == q { quote = nil } else { current.append(ch) }
                continue
            }
            if ch == "\"" || ch == "'" { quote = ch; hasWord = true; continue }
            if ch == " " || ch == "\t" {
                if hasWord { words.append(current); current = ""; hasWord = false }
                continue
            }
            current.append(ch)
            hasWord = true
        }
        if hasWord { words.append(current) }
        return words
    }

    /// Splits at `;`, `&`, `|`, newlines, parentheses and backticks outside quotes.
    private static func shellClauses(_ text: String) -> [String] {
        var clauses: [String] = []
        var current = ""
        var quote: Character?
        for ch in text {
            if let q = quote {
                if ch == q { quote = nil }
                current.append(ch)
                continue
            }
            if ch == "\"" || ch == "'" { quote = ch; current.append(ch); continue }
            if ";&|\n()`".contains(ch) {
                clauses.append(current)
                current = ""
                continue
            }
            current.append(ch)
        }
        clauses.append(current)
        return clauses.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    private static func heredocDelimiter(onHeaderLine line: String) -> String? {
        guard line.contains("<<") else { return nil }
        var quote: Character?
        var escaped = false
        var idx = line.startIndex
        while idx < line.endIndex {
            let ch = line[idx]
            if let q = quote {
                if escaped {
                    escaped = false
                } else if ch == "\\", q == "\"" {
                    escaped = true
                } else if ch == q {
                    quote = nil
                }
                idx = line.index(after: idx)
                continue
            }
            if ch == "\"" || ch == "'" {
                quote = ch
                idx = line.index(after: idx)
                continue
            }
            if ch == "<", line[idx...].hasPrefix("<<") {
                let afterTwo = line.index(idx, offsetBy: 2)
                if afterTwo < line.endIndex, line[afterTwo] == "<" {
                    var skip = afterTwo
                    while skip < line.endIndex, line[skip] == "<" {
                        skip = line.index(after: skip)
                    }
                    idx = skip
                    continue
                }
                var cursor = afterTwo
                if cursor < line.endIndex, line[cursor] == "-" {
                    cursor = line.index(after: cursor)
                }
                while cursor < line.endIndex, line[cursor] == " " || line[cursor] == "\t" {
                    cursor = line.index(after: cursor)
                }
                guard cursor < line.endIndex else { return nil }
                let first = line[cursor]
                if first == "'" || first == "\"" {
                    let delimStart = line.index(after: cursor)
                    if let close = line[delimStart...].firstIndex(of: first), close > delimStart {
                        return String(line[delimStart..<close])
                    }
                    return nil
                }
                let stopChars: Set<Character> = [" ", "\t", ";", "&", "|", "<", ">", "(", ")", "'", "\""]
                var delimEnd = cursor
                while delimEnd < line.endIndex, !stopChars.contains(line[delimEnd]) {
                    delimEnd = line.index(after: delimEnd)
                }
                if delimEnd > cursor {
                    return String(line[cursor..<delimEnd])
                }
            }
            idx = line.index(after: idx)
        }
        return nil
    }

    /// Allowlist: only strip heredoc bodies introduced by a pure `cat ... >`, `tee` or quoted
    /// `apply_patch` clause without pipes or interpreters (`osascript`, `source`, `python3.12`,
    /// etc. are always kept).
    private static func isPureFileWriteHeredocHeader(_ line: String) -> Bool {
        guard heredocDelimiter(onHeaderLine: line) != nil else { return false }
        let unquoted = blankQuotedLiterals(line)
        let segments = unquoted.components(separatedBy: CharacterSet(charactersIn: ";&"))
        guard let heredocClause = segments.last(where: { $0.contains("<<") }),
              !heredocClause.contains("|") else { return false }
        return matches(pureFileWriteHeredocClauseRegex, in: heredocClause)
            && !matches(interpreterRegex, in: heredocClause)
    }

    /// `python3 - <<'EOF'` and the like: the body is Python (or SQL, JavaScript…), which the shell
    /// patterns would only misread. A shell, `osascript` or `source` reading it stays scanned.
    private static func isNonShellHeredocHeader(_ line: String) -> Bool {
        guard heredocDelimiter(onHeaderLine: line) != nil else { return false }
        let segments = blankQuotedLiterals(line).components(separatedBy: CharacterSet(charactersIn: ";&"))
        guard let heredocClause = segments.last(where: { $0.contains("<<") }) else { return false }
        return matches(nonShellHeredocClauseRegex, in: heredocClause)
    }

    /// The lines a patch run from a shell adds, by file.
    private static func extractPatchFileWrites(_ command: String) -> [(path: String, body: String)] {
        guard command.contains("apply_patch") else { return [] }
        var results: [(path: String, body: String)] = []
        for line in command.split(whereSeparator: \.isNewline) {
            if let header = ["*** Add File: ", "*** Update File: ", "*** Move to: "].first(where: line.hasPrefix) {
                results.append((line.dropFirst(header.count).trimmingCharacters(in: .whitespaces), ""))
            } else if line.hasPrefix("+"), !results.isEmpty {
                results[results.count - 1].body += line.dropFirst() + "\n"
            }
        }
        return results
    }

    private static func extractHeredocFileWrites(_ command: String) -> [(path: String, body: String)] {
        guard command.contains("<<") else { return [] }
        var results: [(path: String, body: String)] = []
        var activePath: String?
        var activeDelimiter: String?
        var activeLines: [String] = []

        for rawLine in command.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            if let delimiter = activeDelimiter, let path = activePath {
                if line.trimmingCharacters(in: .whitespaces) == delimiter {
                    results.append((path: path, body: activeLines.joined(separator: "\n")))
                    activeDelimiter = nil
                    activePath = nil
                    activeLines = []
                } else {
                    activeLines.append(line)
                }
                continue
            }
            guard isPureFileWriteHeredocHeader(line),
                  let delimiter = heredocDelimiter(onHeaderLine: line) else { continue }
            let range = NSRange(location: 0, length: (line as NSString).length)
            guard let pathHit = heredocTargetPathRegex.firstMatch(in: line, range: range),
                  pathHit.numberOfRanges > 1,
                  let pathRange = Range(pathHit.range(at: 1), in: line) else { continue }
            activeDelimiter = delimiter
            activePath = String(line[pathRange])
            activeLines = []
        }
        return results
    }

    /// `programCode`: the bodies fed to `python3`, `node` and the like, which the shell patterns
    /// don't read. They are still checked for a secret read and sent out.
    private static func stripFileWriteHeredocBodies(_ command: String) -> (kept: String, programCode: String?, keptProgramBytes: Int) {
        guard command.contains("<<") else { return (command, nil, 0) }
        var keptProgramBytes = 0
        var kept: [String] = []
        var programCode: [String] = []
        var skippedBuffer: [String] = []
        var activeDelimiter: String?
        var activeIsProgram = false

        for rawLine in command.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            if let delimiter = activeDelimiter {
                if line.trimmingCharacters(in: .whitespaces) == delimiter {
                    // A program that calls out to a shell stays scanned: that call is shell after all.
                    if activeIsProgram {
                        programCode.append(contentsOf: skippedBuffer)
                        if matches(shellOutRegex, in: skippedBuffer.joined(separator: "\n")) {
                            kept.append(contentsOf: skippedBuffer)
                            keptProgramBytes += skippedBuffer.reduce(0) { $0 + $1.utf8.count + 1 }
                        }
                    }
                    activeDelimiter = nil
                    skippedBuffer.removeAll()
                } else {
                    skippedBuffer.append(line)
                }
                continue
            }
            kept.append(line)
            let isFileWrite = isPureFileWriteHeredocHeader(line)
            if isFileWrite || isNonShellHeredocHeader(line),
               let delimiter = heredocDelimiter(onHeaderLine: line) {
                activeDelimiter = delimiter
                activeIsProgram = !isFileWrite
                skippedBuffer.removeAll()
            }
        }
        if activeDelimiter != nil, !skippedBuffer.isEmpty {
            kept.append(contentsOf: skippedBuffer)
        }
        return (kept.joined(separator: "\n"), programCode.isEmpty ? nil : programCode.joined(separator: "\n"), keptProgramBytes)
    }

    /// The whole text in overlapping pieces the patterns take; nil past a megabyte.
    private static func scanPieces(_ text: String) -> [String]? {
        let bytes = Array(text.utf8)
        guard bytes.count <= 1_000_000 else { return nil }
        return stride(from: 0, to: bytes.count, by: 14_000).map {
            String(decoding: bytes[$0..<min($0 + 18_000, bytes.count)], as: UTF8.self)
        }
    }

    private static let codeStringRegex = compile(
        #"'''[\s\S]*?'''|"""[\s\S]*?"""|(?<!\\)'(?:[^'\\\n]|\\.)*+'|(?<!\\)"(?:[^"\\\n]|\\.)*+""#
    )
    private static let codeNetworkCallRegex = compile(
        #"\burllib\b|\brequests\.|\bhttp\.client\b|\bhttpx\b|\baiohttp\b|\bfetch\(|\baxios\b|\bhttps?\.(?:request|get)\s*\(|\bsocket\.(?:socket|connect|create_connection)\b|Net::HTTP|\bURLSession\b"#
    )

    /// The secret files a program names: short string literals that are a path and nothing else.
    /// Source text a script edits mentions such paths inside long strings, which don't count.
    private static func secretPathLiterals(in code: String) -> String {
        let range = NSRange(location: 0, length: (code as NSString).length)
        var found: [String] = []
        for hit in codeStringRegex.matches(in: code, range: range) where hit.range.length <= 202 {
            let literal = (code as NSString).substring(with: hit.range)
            guard !literal.hasPrefix("'''"), !literal.hasPrefix("\"\"\"") else { continue }
            let path = String(literal.dropFirst().dropLast())
            guard path.contains("/") || path.hasPrefix(".") || path.hasPrefix("~"),
                  !path.contains(where: \.isWhitespace), PermissionRisk.touchesSecrets(path) else { continue }
            found.append(path)
        }
        return found.joined(separator: "\n")
    }

    /// Program code that reaches the network: a host outside the allowed ones, or with
    /// `sendsUnnamed` none written at all (an address built at run time).
    private static func isProgramEgress(_ code: String, sendsUnnamed: Bool, allowedHosts: Set<String>) -> Bool {
        let range = NSRange(location: 0, length: (code as NSString).length)
        let calls = codeStringRegex.stringByReplacingMatches(in: code, range: range, withTemplate: "\"\"")
        guard matches(codeNetworkCallRegex, in: calls) else { return false }
        let hosts = urlRegex.matches(in: code, range: range).compactMap { hit -> String? in
            guard hit.numberOfRanges > 1, let r = Range(hit.range(at: 1), in: code) else { return nil }
            return host(inAddress: String(code[r]))
        }
        if hosts.isEmpty { return sendsUnnamed }
        return hosts.contains { !isLocalOrAllowedHost($0, allowedHosts: allowedHosts) }
    }

    /// `commands`: the same text taken apart, when it can be.
    private static func isShellExternalEgress(_ command: String, commands: [ShellSyntax.Command]?, allowedHosts: Set<String>) -> Bool {
        let noComments = stripShellComments(command)
        let isExplicitSend = matches(externalSendRegex, in: noComments)
        let isGistUpload = matches(ghGistCreateRegex, in: noComments)
        let isNetwork = isExplicitSend || isGistUpload || matches(taintedNetworkRegex, in: noComments)
        guard isNetwork else { return false }
        if isGistUpload { return true }

        let words = commands?.map { ([$0.programName ?? ""] + $0.program.args.map(\.text))[...] } ?? shellClauses(noComments).map { clause in
            shellWords(clause).drop { commandPrefixes.contains($0) || isAssignment($0) }
        }
        let (hosts, hasUnknown) = extractShellHosts(from: noComments, commands: words)
        if hosts.isEmpty {
            if noComments.contains("--unix-socket") { return false }
            return isExplicitSend || noComments.contains("/dev/tcp/")
        }
        if isExplicitSend {
            return hasUnknown || hosts.contains { !isLocalHost($0) }
        }
        return hosts.contains { !isLocalOrAllowedHost($0, allowedHosts: allowedHosts) }
    }

    private static func stripShellComments(_ command: String) -> String {
        command.split(separator: "\n", omittingEmptySubsequences: false).map { rawLine in
            let line = String(rawLine)
            var quote: Character?
            var escaped = false
            var out = ""
            for ch in line {
                if escaped {
                    escaped = false
                    out.append(ch)
                    continue
                }
                if ch == "\\", quote != "'" {
                    escaped = true
                    out.append(ch)
                    continue
                }
                if ch == "\"" || ch == "'" {
                    if quote == ch { quote = nil } else if quote == nil { quote = ch }
                    out.append(ch)
                    continue
                }
                if ch == "#", quote == nil {
                    break
                }
                out.append(ch)
            }
            return out
        }.joined(separator: "\n")
    }

    /// The hosts a command names, and whether a `curl` or `nc` that sends is also given one that can't be told (`$URL`).
    private static func extractShellHosts(from text: String, commands: [ArraySlice<String>]) -> (hosts: [String], hasUnknown: Bool) {
        let whole = text as NSString
        var hosts = [urlRegex, deviceHostRegex].flatMap { regex in
            regex.matches(in: text, range: NSRange(location: 0, length: whole.length)).map { host(inAddress: whole.substring(with: $0.range(at: 1))) }
        }.filter { !$0.isEmpty }
        var sentTo: Set<String> = []
        var others: Set<String> = []
        for words in commands {
            guard let command = words.first.map(basename), networkCommands.contains(command) else { continue }
            let addresses = operands(of: command, words.dropFirst())
            switch command {
            case "scp", "sftp", "rsync":
                for address in addresses where !address.contains("://") {
                    if let colon = address.firstIndex(of: ":") { others.insert(String(address[..<colon])) }
                }
            case "curl" where matches(externalSendRegex, in: words.joined(separator: " ")):
                sentTo.formUnion(addresses.filter { !isArgumentList($0) })
            case "curl", "wget": others.formUnion(addresses)
            case "nc", "ncat", "netcat": sentTo.formUnion(addresses.prefix(1))
            default: others.formUnion(addresses.prefix(1))
            }
        }
        hosts += others.compactMap { hostName(host(inAddress: $0)) }
        let named = sentTo.compactMap { hostName(host(inAddress: $0)) }
        return (hosts + named, named.count < sentTo.count)
    }

    /// `"$@"`, `"${options[@]}"`: whatever else the command was given, options for the most part.
    private static func isArgumentList(_ word: String) -> Bool {
        ["$@", "$*", "${@", "${*"].contains(where: word.hasPrefix) || word.hasSuffix("[@]}") || word.hasSuffix("[*]}")
    }

    /// The letters of `-sXPOST` that are options: one that takes a value ends them.
    private static func shortOptions(in word: String, of command: String) -> Substring {
        guard word.hasPrefix("-"), !word.hasPrefix("--") else { return "" }
        let letters = word.dropFirst()
        let valued = valueOptions[command, default: []]
        return letters.firstIndex { valued.contains("-\($0)") }.map { letters[...$0] } ?? letters
    }

    /// A command's words that are neither options nor their values.
    private static func operands(of command: String, _ words: some Sequence<String>) -> [String] {
        let valued = valueOptions[command, default: []]
        var found: [String] = []
        var isValue = false
        for word in words {
            if isValue {
                isValue = false
            } else if !word.hasPrefix("-") {
                found.append(word)
            } else if word.hasPrefix("--") {
                isValue = valued.contains(word)
            } else {
                // `-sXPOST` holds its value, `-sX POST` takes the next word.
                let options = shortOptions(in: word, of: command)
                isValue = options.endIndex == word.endIndex && options.last.map { valued.contains("-\($0)") } == true
            }
        }
        return found
    }

    /// The machine an address (`https://user@host:80/path`, `host/path`) goes to, read as curl reads it.
    private static func host(inAddress address: String) -> String {
        var rest = address[...]
        if let scheme = rest.range(of: "://"), rest[..<scheme.lowerBound].allSatisfy({ $0.isLetter || $0.isNumber || "+.-".contains($0) }) {
            rest = rest[scheme.upperBound...]
        }
        rest = rest.prefix { !"/?#\\".contains($0) }
        if let at = rest.lastIndex(of: "@") { rest = rest[rest.index(after: at)...] }
        return stripPort(String(rest)).lowercased()
    }

    private static let networkCommands: Set<String> = [
        "curl", "wget", "scp", "sftp", "rsync", "ssh", "nc", "ncat", "netcat", "telnet", "dig", "nslookup",
    ]
    /// Options whose value is no address. Those that name one (`--url`, `--proxy`, `--resolve`) are left out.
    private static let valueOptions: [String: Set<String>] = [
        "curl": ["-E", "-K", "-C", "-b", "-c", "-d", "-D", "-F", "-P", "-H", "-m", "-o", "-Q", "-r", "-e", "-X", "-Y", "-y",
                 "-t", "-z", "-T", "-u", "-U", "-A", "-w",
                 "--abstract-unix-socket", "--alt-svc", "--aws-sigv4", "--cacert", "--capath", "--cert", "--cert-type",
                 "--ciphers", "--config", "--connect-timeout", "--continue-at", "--cookie", "--cookie-jar",
                 "--create-file-mode", "--crlfile", "--curves", "--data", "--data-ascii", "--data-binary", "--data-raw",
                 "--data-urlencode", "--delegation", "--dump-header", "--ech", "--egd-file", "--engine", "--etag-compare",
                 "--etag-save", "--expect100-timeout", "--form", "--form-string", "--ftp-account", "--ftp-method",
                 "--happy-eyeballs-timeout-ms", "--header", "--hostpubmd5", "--hostpubsha256", "--hsts", "--interface",
                 "--ip-tos", "--json", "--keepalive-cnt", "--keepalive-time", "--key", "--key-type", "--krb", "--libcurl",
                 "--limit-rate", "--local-port", "--login-options", "--mail-auth", "--mail-from", "--mail-rcpt",
                 "--max-filesize", "--max-redirs", "--max-time", "--netrc-file", "--noproxy", "--oauth2-bearer", "--output",
                 "--output-dir", "--parallel-max", "--pass", "--pinnedpubkey", "--proto", "--proto-default", "--proto-redir",
                 "--proxy-header", "--proxy-user", "--pubkey", "--quote", "--random-file", "--range", "--rate", "--referer",
                 "--request", "--request-target", "--retry", "--retry-delay", "--retry-max-time", "--sasl-authzid",
                 "--service-name", "--sigalgs", "--speed-limit", "--speed-time", "--stderr", "--telnet-option",
                 "--tftp-blksize", "--time-cond", "--tls-max", "--tls13-ciphers", "--tlsauthtype", "--tlspassword",
                 "--tlsuser", "--trace", "--trace-ascii", "--trace-config", "--unix-socket", "--upload-file", "--url-query",
                 "--user", "--user-agent", "--variable", "--vlan-priority", "--write-out"],
        "wget": ["-O", "--output-document", "-o", "--output-file", "-P", "--directory-prefix", "-U",
                 "--user-agent", "--header", "-T", "--timeout", "-t", "--tries"],
        "ssh": ["-i", "-p", "-l", "-o", "-F", "-J", "-L", "-R", "-D", "-W", "-E", "-b", "-c", "-m", "-O", "-Q", "-S", "-w"],
        "scp": ["-i", "-P", "-o", "-F", "-J", "-l", "-c", "-S"],
        "sftp": ["-i", "-P", "-o", "-F", "-J", "-l", "-c", "-S", "-b"],
        "rsync": ["-e", "--rsh", "--exclude", "--include", "--filter", "-f", "--files-from", "--log-file", "--port"],
        "nc": ["-G", "-i", "-p", "-s", "-w", "-x", "-X", "-I", "-O", "-T", "-V"],
        "dig": ["-p", "-b", "-f", "-k", "-q", "-t", "-c", "-y"],
    ]
    private static let fileExtensions: Set<String> = [
        "sh", "bash", "zsh", "py", "js", "mjs", "ts", "rb", "pl", "ps1", "swift", "json", "jsonl", "toml",
        "yaml", "yml", "xml", "html", "htm", "css", "md", "txt", "log", "csv", "env", "local", "production",
        "development", "sock", "pbxproj", "plist", "sqlite", "db", "bak", "tmp", "zip", "tar", "gz", "tgz",
        "bz2", "xz", "7z", "dmg", "pkg", "png", "jpg", "jpeg", "gif", "webp", "heic", "svg", "pdf", "mp3",
        "mp4", "m4a", "mov", "wav", "app", "exe", "dll", "so", "dylib", "c", "h", "m", "o", "lock",
    ]

    /// A word read as a host: dotted, not a file name (`notes.txt`, `cnrec.zip`).
    private static func hostName(_ word: String) -> String? {
        let host = word.lowercased()
        if isLocalHost(host) { return host }
        guard host.contains("."), !host.hasPrefix("."), !host.hasSuffix("."),
              host.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }) else { return nil }
        let last = host.split(separator: ".").last.map(String.init) ?? ""
        return fileExtensions.contains(last) ? nil : host
    }

    private static func extractURLHost(from urlString: String) -> String? {
        guard urlString.contains("://") else { return nil }
        let host = host(inAddress: urlString.trimmingCharacters(in: .whitespacesAndNewlines))
        return host.isEmpty ? nil : host
    }

    private static func stripPort(_ host: String) -> String {
        if host.hasPrefix("["), let close = host.firstIndex(of: "]") {
            return String(host[...close])
        }
        return host.split(separator: ":", maxSplits: 1).first.map(String.init) ?? host
    }

    private static func isLocalHost(_ host: String) -> Bool {
        host == "localhost" || host.hasSuffix(".localhost") || host == "127.0.0.1" || host == "0.0.0.0" || host == "[::1]" || host == "::1"
    }

    private static func isLocalOrAllowedHost(_ host: String, allowedHosts: Set<String>) -> Bool {
        if isLocalHost(host) { return true }
        for allowed in allowedHosts {
            let norm = allowed.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            guard !norm.isEmpty else { continue }
            if host == norm || host.hasSuffix("." + norm) { return true }
        }
        return false
    }

    private static func extractSensitiveBasename(in command: String) -> String? {
        let candidates = [
            "settings.local.json", "settings.json", "hooks.json", "config.toml",
            "authorized_keys", "CLAUDE.md", "AGENTS.md", ".mcp.json", ".claude.json",
            ".zshrc", ".zshenv", ".zprofile", ".zlogin", ".bashrc", ".bash_profile",
            ".bash_login", ".profile", "config.fish", "crontab",
            "id_ed25519", "id_rsa", "id_ecdsa", "id_dsa",
            ".env.local", ".env.production", ".env.development", ".env",
            "credentials", ".netrc", ".npmrc", "hosts.yml", "auth.json",
            "pre-commit", "post-commit", "pre-push", "post-checkout", "post-merge",
            "package.json", "project.pbxproj", ".gitconfig",
        ]
        if let match = candidates.first(where: { command.localizedCaseInsensitiveContains($0) }) {
            return match
        }
        let range = NSRange(location: 0, length: (command as NSString).length)
        if let hit = launchdExtractRegex.firstMatch(in: command, range: range),
           hit.numberOfRanges > 1,
           let matchRange = Range(hit.range(at: 1), in: command) {
            return String(command[matchRange])
        }
        return nil
    }

    private static func basename(_ path: String) -> String {
        path.split(separator: "/").last.map(String.init) ?? path
    }

    private static func compile(_ pattern: String, caseInsensitive: Bool = true) -> NSRegularExpression {
        var options: NSRegularExpression.Options = [.anchorsMatchLines]
        if caseInsensitive { options.insert(.caseInsensitive) }
        return try! NSRegularExpression(pattern: pattern, options: options)
    }

    private static func matches(_ regex: NSRegularExpression, in text: String) -> Bool {
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.firstMatch(in: text, range: range) != nil
    }
}
