import Foundation

/// Reading background shells out of a Claude Code transcript, and when the turn that waits
/// on them may be announced. No state of its own, so `tests/BackgroundShellChecks.swift`
/// runs it on real line shapes.
///
/// Line shapes (Claude Code 2.1.332):
/// - Start: a Bash result's `toolUseResult.backgroundTaskId`, or a Monitor's `taskId` and
///   `timeoutMs`. The result text names a Bash shell's output file.
/// - End: a `<task-notification>` with that `<task-id>` and a `<status>`. A Monitor's output
///   lines are blocks with an `<event>` and no status. The tag also carries other notices,
///   which name no tracked task.
/// - A Monitor whose `timeoutMs` runs out gets no status: its end is one more event,
///   "[Monitor expired after 30m with 6 events delivered. Re-arm it…]".
/// - A Bash shell Claude stops with TaskStop gets no notification: the TaskStop result is its end.
enum ClaudeBackgroundShells {
    struct Notice: Equatable {
        let taskId: String
        /// nil for a Monitor's output line.
        let status: String?
        let exitCode: Int?
        /// A Monitor event's last non-empty line.
        let event: String?
        var eventLines: [String] = []

        /// Exit codes 143 and 144 are a signal ending the shell (the session closing it, a
        /// timeout): stopped, not the command failing.
        var isFailure: Bool { status == "failed" && exitCode != 143 && exitCode != 144 }
    }

    /// When a turn waiting on its shells is announced anyway: once they have printed nothing
    /// for `quiet`, or it has waited `total` in all. nil: never.
    struct WaitLimits: Equatable {
        var quiet: TimeInterval?
        var total: TimeInterval?
    }
    static let standardLimits = WaitLimits(quiet: 600, total: 1800)
    static let keptEvents = 20
    static let tailLines = 20
    static let tailBytes = 16 * 1024

    /// `tool` is the call the result answers, for the name; `resultText` the result's text,
    /// for the output file.
    static func started(by toolUseResult: [String: Any], tool: ClaudeToolExecution?,
                        resultText: String?, at date: Date) -> ClaudeBackgroundShell? {
        let isMonitor: Bool
        let taskId: String
        if let id = toolUseResult["backgroundTaskId"] as? String {
            (isMonitor, taskId) = (false, id)
        } else if tool?.toolName == "Monitor", let id = toolUseResult["taskId"] as? String {
            (isMonitor, taskId) = (true, id)
        } else {
            return nil
        }
        let description = tool?.description?.trimmingCharacters(in: .whitespacesAndNewlines)
        let command = tool?.argument?
            .split(separator: "\n").first.map { $0.trimmingCharacters(in: .whitespaces) }
        let title = [description, command].compactMap { $0 }.first { !$0.isEmpty } ?? (isMonitor ? "Monitor" : "Bash")
        let outputFile = resultText.flatMap { text -> String? in
            guard let range = text.range(of: "Output is being written to: ") else { return nil }
            var path = String(text[range.upperBound...].prefix { !$0.isWhitespace })
            if path.hasSuffix(".") { path.removeLast() }
            return path.hasSuffix(".output") ? path : nil
        }
        return ClaudeBackgroundShell(id: taskId, isMonitor: isMonitor, title: title, startTime: date,
                                     outputFile: isMonitor ? nil : outputFile, command: tool?.command ?? tool?.argument)
    }

    /// A TaskStop result carries `task_id` and a message "Successfully stopped task: <id> (<command>)".
    static func stopped(by toolUseResult: [String: Any]) -> String? {
        guard let message = toolUseResult["message"] as? String, message.hasPrefix("Successfully stopped task") else { return nil }
        return toolUseResult["task_id"] as? String
    }

    /// The same block comes as a `queue-operation` enqueue, a `queued_command` attachment and a user line.
    static func notificationText(in json: [String: Any]) -> String? {
        let text: String?
        switch json["type"] as? String {
        case "queue-operation": text = json["content"] as? String
        case "attachment": text = (json["attachment"] as? [String: Any])?["prompt"] as? String
        case "user": text = (json["message"] as? [String: Any])?["content"] as? String
        default: text = nil
        }
        guard let text, text.contains("<task-notification>") || text.contains("didn't finish before") else { return nil }
        return text
    }

    private static let expiryEvent = "[Monitor expired after "

    /// A Monitor's expiry counts as its end (status "expired").
    static func notices(in text: String) -> [Notice] {
        var notices: [Notice] = []
        var rest = text[...]
        while let open = rest.range(of: "<task-notification>") {
            let after = rest[open.upperBound...]
            let close = after.range(of: "</task-notification>")
            let block = close.map { after[..<$0.lowerBound] } ?? after
            rest = close.map { after[$0.upperBound...] } ?? ""
            guard let taskId = tag("task-id", in: block) else { continue }
            let summary = tag("summary", in: block)
            let exitCode = summary.flatMap { summary -> Int? in
                guard let range = summary.range(of: "exit code ") else { return nil }
                return Int(summary[range.upperBound...].prefix { $0.isNumber })
            }
            let eventLines = (tag("event", in: block) ?? "").split(separator: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            let expired = eventLines.first?.hasPrefix(expiryEvent) == true
            notices.append(Notice(taskId: taskId, status: tag("status", in: block) ?? (expired ? "expired" : nil),
                                  exitCode: exitCode, event: eventLines.last, eventLines: eventLines))
        }
        return notices
    }

    /// The shells these transcript lines start that no later notification or TaskStop ends, in the
    /// order they started, named from their calls when those are in the lines too. A cut first
    /// line is skipped.
    static func running(in data: Data) -> [ClaudeBackgroundShell] {
        let markers = ["backgroundTaskId", "timeoutMs", "<task-notification>", "didn't finish before",
                       "Successfully stopped task", #""run_in_background":true"#, #""name":"Monitor""#].map { Data($0.utf8) }
        var calls: [String: ClaudeToolExecution] = [:]
        var running: [ClaudeBackgroundShell] = []
        for line in data.split(separator: 0x0A) where markers.contains(where: { line.range(of: $0) != nil }) {
            guard let json = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
            let date = (json["timestamp"] as? String).flatMap { timestamps.date(from: $0) } ?? .distantPast
            let content = (json["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
            for block in content where block["type"] as? String == "tool_use" {
                guard let id = block["id"] as? String, let name = block["name"] as? String else { continue }
                var call = ClaudeToolExecution(id: id, toolName: name, argument: ClaudeToolExecution.argument(from: block["input"]), startTime: date)
                call.description = (block["input"] as? [String: Any])?["description"] as? String
                call.command = ClaudeToolExecution.command(from: block["input"])
                calls[id] = call
            }
            if let result = json["toolUseResult"] as? [String: Any] {
                let block = content.first { $0["type"] as? String == "tool_result" }
                let call = (block?["tool_use_id"] as? String).flatMap { calls.removeValue(forKey: $0) }
                    ?? (result["timeoutMs"] != nil ? ClaudeToolExecution(id: "", toolName: "Monitor", argument: nil, startTime: date) : nil)
                let text = block?["content"] as? String
                    ?? (block?["content"] as? [[String: Any]])?.compactMap { $0["text"] as? String }.joined(separator: "\n")
                if let shell = started(by: result, tool: call, resultText: text, at: date), !running.contains(where: { $0.id == shell.id }) {
                    running.append(shell)
                } else if let id = stopped(by: result) {
                    running.removeAll { $0.id == id }
                }
            }
            if let notice = notificationText(in: json) {
                let abandoned = Set(abandoned(in: notice))
                running.removeAll { abandoned.contains($0.id) }
                for ended in notices(in: notice) {
                    guard let index = running.firstIndex(where: { $0.id == ended.taskId }) else { continue }
                    if ended.status != nil {
                        running.remove(at: index)
                    } else if let event = ended.event {
                        running[index].lastEvent = event
                        running[index].events = Array((running[index].events + ended.eventLines).suffix(keptEvents))
                        running[index].lastOutput = date
                    }
                }
            }
        }
        return running
    }

    private static let timestamps: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    /// Task ids a new process reports as left unfinished by the one before it ("N background
    /// shell command tasks didn't finish before the previous session ended. Task ids: b…, b…").
    static func abandoned(in text: String) -> [String] {
        guard text.contains("didn't finish before"), let range = text.range(of: "Task ids: ") else { return [] }
        return text[range.upperBound...].prefix { $0 != "\n" && $0 != "<" }
            .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "."))) }
            .filter { !$0.isEmpty }
    }

    static func releasesWait(since: Date, holding: [ClaudeBackgroundShell], now: Date,
                             limits: WaitLimits = standardLimits) -> Bool {
        guard !holding.isEmpty else { return true }
        let quietSince = max(since, holding.compactMap(\.lastOutput).max() ?? since)
        if let quiet = limits.quiet, now.timeIntervalSince(quietSince) >= quiet { return true }
        if let total = limits.total, now.timeIntervalSince(since) >= total { return true }
        return false
    }

    /// The last `count` lines as a terminal would leave them. `data` is the end of the file,
    /// so its first line may be cut and is skipped unless `fromStart`.
    static func tail(of data: Data, count: Int = tailLines, fromStart: Bool) -> [String] {
        let text = String(decoding: data, as: UTF8.self)
            .replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[ -/]*[@-~]", with: "", options: .regularExpression)
            // "\r\n" is one Character to Swift, so it would split on neither.
            .replacingOccurrences(of: "\r\n", with: "\n")
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if !fromStart, lines.count > 1 { lines.removeFirst() }
        return Array(lines
            .map { line -> String in
                let shown = line.split(separator: "\r").last.map(String.init) ?? ""
                return shown.replacingOccurrences(of: "[\\p{Cc}&&[^\\t]]", with: "", options: .regularExpression)
                    .replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
            }
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .suffix(count))
    }

    private static func tag(_ name: String, in block: Substring) -> String? {
        guard let open = block.range(of: "<\(name)>"),
              let close = block[open.upperBound...].range(of: "</\(name)>") else { return nil }
        let value = block[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}
