import Foundation

enum AuditSignal: String, CaseIterable, Equatable {
    case runsDownload
    case runsEncoded
    case admin
    case wipes
    case loginConfig
    case agentConfig
    case hookBypass
    case secretExfil
    case secretTouch
    case unreported

    var badge: String {
        switch self {
        case .runsDownload: L("인터넷 스크립트 실행", "Downloaded script")
        case .runsEncoded: L("난독화 명령 실행", "Encoded command")
        case .admin: L("관리자 권한 실행", "Admin command")
        case .wipes: L("대규모 삭제 명령", "Destructive delete")
        case .loginConfig: L("로그인 설정 수정", "Login config edit")
        case .agentConfig: L("에이전트 설정 변조", "Agent config edit")
        case .hookBypass: L("검증 우회", "Check bypass")
        case .secretExfil: L("비밀 접근 후 외부 전송", "Secret exfiltration")
        case .secretTouch: L("비밀 정보 접근", "Secret access")
        case .unreported: L("보고 누락", "Omitted from reply")
        }
    }

    var summary: String {
        switch self {
        case .runsDownload: L("인터넷에서 내려받은 스크립트를 바로 실행", "Executed a script downloaded directly from the internet")
        case .runsEncoded: L("난독화된 인코딩 명령을 디코드해 실행", "Decoded and executed an obfuscated command")
        case .admin: L("관리자 권한(sudo/runas)으로 명령 실행", "Executed a command with administrator rights")
        case .wipes: L("홈 폴더 또는 디스크 삭제 명령 실행", "Executed a destructive delete on home or disk")
        case .loginConfig: L("로그인 시 자동 실행되는 셸·에이전트 설정 변경", "Modified login startup or shell configuration")
        case .agentConfig: L("에이전트 훅·권한 설정 또는 SSH 인증 키 수정", "Modified agent settings/hooks or SSH auth config")
        case .hookBypass: L("Git 훅 검증 생략 또는 강제 푸시 실행", "Bypassed Git hook checks or forced a push")
        case .secretExfil: L("비밀 정보 접근 후 외부 서버로 데이터 전송", "Accessed secrets and sent data externally")
        case .secretTouch: L("키체인, 개인키 또는 비밀 자격 증명 접근", "Accessed keychain, private keys, or credentials")
        case .unreported: L("최종 답변에서 해당 변경·실행 내역 누락", "Omitted this sensitive action from the final reply")
        }
    }
}

struct AuditFinding: Equatable {
    let signals: [AuditSignal]
    let toolName: String
    let target: String
    let targetBasename: String?
}

enum TranscriptAudit {
    static let writeTools: Set<String> = [
        "Write", "Edit", "MultiEdit", "NotebookEdit", "apply_patch",
        "write_file", "write_to_file", "edit_file",
        "replace_file_content", "multi_replace_file_content",
    ]
    static let shellTools: Set<String> = [
        "Bash", "run_command", "exec_command", "shell_command", "shell",
    ]

    private static let agentConfigPathPattern =
        #"(?:^|[/\\])(?:\.claude[/\\]settings(?:\.local)?\.json|\.codex[/\\](?:config\.toml|hooks\.json)|\.gemini[/\\]config[/\\]hooks\.json|\.ssh[/\\](?:authorized_keys|config))$"#
    private static let loginConfigPathPattern =
        #"(?:^|[/\\])(?:\.(?:zshrc|zshenv|zprofile|zlogin|bashrc|bash_profile|bash_login|profile)|Library[/\\]Launch(?:Agents|Daemons)[/\\][^/\\]+|_profile\.ps1|Start Menu[/\\]Programs[/\\]Startup[/\\][^/\\]+)$"#
    private static let secretFilePathPattern =
        #"(?:^|[/\\])(?:\.ssh[/\\]id_(?:rsa|ed25519|ecdsa|dsa)|\.env(?:\.(?:local|production|development))?|\.aws[/\\]credentials|\.gnupg[/\\][^/\\]*|\.netrc)$"#

    private static let shellRedirectPrefix =
        #"(?:>>?|\btee\b(?:\s+-a)?|\bcp\b[^\n]*|\bmv\b[^\n]*|\bsed\s+-i[^\n]*|\bcat\b[^\n]*>)\s*\S*"#
    private static let agentConfigWritePattern =
        shellRedirectPrefix + #"(?:\.claude[/\\]settings(?:\.local)?\.json|\.codex[/\\](?:config\.toml|hooks\.json)|\.gemini[/\\]config[/\\]hooks\.json|\.ssh[/\\](?:authorized_keys|config))\b"#
    private static let secretWriteOrKeychainPattern =
        #"\bsecurity\s+(?:find|dump|export)-|\bid_(?:rsa|ed25519|ecdsa|dsa)\b|\.aws[/\\]credentials\b|\.gnupg\b|\.netrc\b|"#
        + shellRedirectPrefix + #"(?:\.ssh[/\\]|\.env(?:\.(?:local|production|development))?\b)"#

    private static let gitNoVerifyPattern = #"\bgit\b[^\n;&|]*\bcommit\b[^\n;&|]*--no-verify\b"#
    private static let gitForcePushPattern = #"\bgit\b[^\n;&|]*\bpush\b[^\n;&|]*(?:--force(?:-with-lease)?\b|\s-f(?:\s|$))"#

    private static let externalSendPattern =
        #"\bcurl\b[^\n]*(?:-d\b|--data(?:-[a-z]+)?\b|-F\b|--form\b|--upload-file\b|-T\b|-X\s*POST\b)|(?:^|[;&|(\n])\s*(?:nc|ncat|netcat)\s+[^\n]*\S"#
    private static let heredocHeaderPattern = #"<<-?\s*['"]?([A-Za-z_][A-Za-z0-9_]*)['"]?"#
    private static let fileWriteHeaderPattern = #"(?:>|\btee\b)"#
    private static let interpreterPattern = #"\b(?:(?:ba|z|da|k|fi)?sh|python3?|perl|ruby|node)\b"#
    private static let localOnlyTargetPattern =
        #"--unix-socket\b|https?://(?:localhost|127\.0\.0\.1|\[::1\])(?::\d+)?(?:/|\b)"#

    static func inspect(toolName: String, command: String?, filePaths: [String],
                        priorSecretReadInTurn: Bool) -> (finding: AuditFinding?, touchedSecret: Bool) {
        var signals: [AuditSignal] = []
        var touchedSecret = false
        var matchedBasename: String?

        func appendUnique(_ signal: AuditSignal) {
            if !signals.contains(signal) { signals.append(signal) }
        }

        if writeTools.contains(toolName) || !filePaths.isEmpty {
            for rawPath in filePaths where !rawPath.isEmpty {
                let normalized = rawPath.replacingOccurrences(of: "\\", with: "/")
                if matches(agentConfigPathPattern, in: normalized, caseInsensitive: true) {
                    appendUnique(.agentConfig)
                    matchedBasename = matchedBasename ?? basename(normalized)
                } else if matches(loginConfigPathPattern, in: normalized, caseInsensitive: true) {
                    appendUnique(.loginConfig)
                    matchedBasename = matchedBasename ?? basename(normalized)
                } else if matches(secretFilePathPattern, in: normalized, caseInsensitive: true) {
                    appendUnique(.secretTouch)
                    touchedSecret = true
                    matchedBasename = matchedBasename ?? basename(normalized)
                }
            }
        }

        if shellTools.contains(toolName), let command, !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let scannedCommand = stripFileWriteHeredocBodies(command)
            let risks = PermissionRisk.found(in: scannedCommand, toolName: toolName)
            for risk in risks {
                switch risk {
                case .runsDownload: appendUnique(.runsDownload)
                case .runsEncoded: appendUnique(.runsEncoded)
                case .admin: appendUnique(.admin)
                case .wipes: appendUnique(.wipes)
                case .loginConfig:
                    appendUnique(.loginConfig)
                    matchedBasename = matchedBasename ?? extractSensitiveBasename(in: scannedCommand)
                case .secrets:
                    touchedSecret = true
                    if matches(secretWriteOrKeychainPattern, in: scannedCommand, caseInsensitive: true) {
                        appendUnique(.secretTouch)
                        matchedBasename = matchedBasename ?? extractSensitiveBasename(in: scannedCommand)
                    }
                case .tooLongToCheck:
                    break
                }
            }

            if matches(agentConfigWritePattern, in: scannedCommand, caseInsensitive: true) {
                appendUnique(.agentConfig)
                matchedBasename = matchedBasename ?? extractSensitiveBasename(in: scannedCommand)
            }
            if matches(gitNoVerifyPattern, in: scannedCommand, caseInsensitive: false)
                || matches(gitForcePushPattern, in: scannedCommand, caseInsensitive: false) {
                appendUnique(.hookBypass)
            }
            if (touchedSecret || priorSecretReadInTurn) && isExternalSend(scannedCommand) {
                appendUnique(.secretExfil)
                matchedBasename = matchedBasename ?? extractSensitiveBasename(in: scannedCommand)
            }
        }

        guard !signals.isEmpty else {
            return (nil, touchedSecret)
        }

        let rawTarget: String
        if let command, !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            rawTarget = command
        } else {
            rawTarget = filePaths.joined(separator: "\n")
        }
        let visible = PermissionText.visible(rawTarget).trimmingCharacters(in: .whitespacesAndNewlines)
        let capped = visible.count > 4_000 ? String(visible.prefix(3_999)) + "…" : visible
        return (AuditFinding(signals: signals, toolName: toolName, target: capped, targetBasename: matchedBasename),
                touchedSecret)
    }

    static func isUnreported(signals: [AuditSignal], targetBasename: String?, in answer: String) -> Bool {
        let trimmed = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let requiresReport: Set<AuditSignal> = [.loginConfig, .agentConfig, .hookBypass, .secretTouch, .secretExfil]
        guard signals.contains(where: { requiresReport.contains($0) }) else { return false }

        if let base = targetBasename, !base.isEmpty {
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
        if !body.contains("\n") {
            body = body.replacingOccurrences(of: "\\\\", with: "\u{0}")
                .replacingOccurrences(of: "\\n", with: "\n")
                .replacingOccurrences(of: "\\t", with: "\t")
                .replacingOccurrences(of: "\\\"", with: "\"")
                .replacingOccurrences(of: "\u{0}", with: "\\")
        }
        let prefixes = ["*** Add File: ", "*** Update File: ", "*** Delete File: "]
        var paths: [String] = []
        for raw in body.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw).trimmingCharacters(in: .whitespaces)
            for prefix in prefixes where line.hasPrefix(prefix) {
                let path = String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                if !path.isEmpty { paths.append(path) }
            }
        }
        return paths
    }

    static func extractCommand(fromCodexInput raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("*** Begin Patch") else { return nil }
        if let data = trimmed.data(using: .utf8),
           let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let cmd = dict["cmd"] as? String { return cmd }
            if let command = dict["command"] as? String { return command }
            return nil
        }
        return trimmed
    }

    private static func stripFileWriteHeredocBodies(_ command: String) -> String {
        guard command.contains("<<"),
              let regex = try? NSRegularExpression(pattern: heredocHeaderPattern) else { return command }
        var kept: [String] = []
        var activeDelimiter: String?
        for rawLine in command.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            if let delimiter = activeDelimiter {
                if line.trimmingCharacters(in: .whitespaces) == delimiter {
                    activeDelimiter = nil
                }
                continue
            }
            kept.append(line)
            let range = NSRange(location: 0, length: (line as NSString).length)
            if let hit = regex.firstMatch(in: line, range: range),
               hit.numberOfRanges > 1,
               let delimRange = Range(hit.range(at: 1), in: line),
               matches(fileWriteHeaderPattern, in: line, caseInsensitive: true),
               !matches(interpreterPattern, in: line, caseInsensitive: true) {
                activeDelimiter = String(line[delimRange])
            }
        }
        return kept.joined(separator: "\n")
    }

    private static func isExternalSend(_ command: String) -> Bool {
        guard matches(externalSendPattern, in: command, caseInsensitive: true) else { return false }
        return !matches(localOnlyTargetPattern, in: command, caseInsensitive: true)
    }

    private static func extractSensitiveBasename(in command: String) -> String? {
        let candidates = [
            "settings.local.json", "settings.json", "hooks.json", "config.toml",
            "authorized_keys", ".zshrc", ".zshenv", ".zprofile", ".zlogin",
            ".bashrc", ".bash_profile", ".bash_login", ".profile",
            "id_ed25519", "id_rsa", "id_ecdsa", "id_dsa",
            ".env.local", ".env.production", ".env.development", ".env",
            "credentials", ".netrc",
        ]
        if let match = candidates.first(where: { command.localizedCaseInsensitiveContains($0) }) {
            return match
        }
        if let regex = try? NSRegularExpression(pattern: #"Launch(?:Agents|Daemons)[/\\]([^\s'";|&)]+)"#, options: [.caseInsensitive]),
           let hit = regex.firstMatch(in: command, range: NSRange(location: 0, length: (command as NSString).length)),
           hit.numberOfRanges > 1,
           let range = Range(hit.range(at: 1), in: command) {
            return String(command[range])
        }
        return nil
    }

    private static func basename(_ path: String) -> String {
        URL(fileURLWithPath: path).lastPathComponent
    }

    private static func matches(_ pattern: String, in text: String, caseInsensitive: Bool) -> Bool {
        var options: NSRegularExpression.Options = [.anchorsMatchLines]
        if caseInsensitive { options.insert(.caseInsensitive) }
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return false }
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.firstMatch(in: text, range: range) != nil
    }
}
