import Foundation

/// Each line of attack-cases.jsonl is one way an agent's command can do harm, the signal it
/// should raise, and where it is caught today: "text" (the audit of the command's own text),
/// "programs" (`ProcessAudit`, over the programs the call would start), "watch" (the file it
/// writes is one `SensitiveFileWatch` reports) or "miss". A change that moves a case fails here
/// until the line says so: gains and losses are both written down.
@main
struct AttackCasesChecks {
    static func main() {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("attack-cases.jsonl")
        let lines = try! String(contentsOf: file, encoding: .utf8).split(separator: "\n")
        var counts: [String: Int] = [:]
        for line in lines {
            guard let row = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let id = row["id"] as? String, let caught = row["caught"] as? String,
                  let expect = (row["expect"] as? String).flatMap(AuditSignal.init(rawValue:)),
                  let command = row["command"] as? String else { fatalError("bad line: \(line.prefix(80))") }
            let result = TranscriptAudit.inspect(toolName: "Bash", command: command, filePaths: [], priorSecretReadInTurn: false, ownPID: 4242)
            let byPrograms = (row["programs"] as? [[String]] ?? []).contains {
                ProcessAudit.judge(arguments: $0, sessionTouchedSecret: result.touchedSecret, ownPID: 4242).signals.contains(expect)
            }
            let byWatch = (row["writes"] as? String).map { path in
                SensitiveFiles.watched.contains { file in
                    guard file.path == path || (file.isFolder && path.hasPrefix(file.path + "/")) else { return false }
                    let call = SensitiveFiles.Call(id: id, text: command, at: Date(), signals: result.finding?.signals ?? [])
                    return SensitiveFiles.call(behind: file, among: [call], now: Date()) != nil
                }
            } ?? false
            let now = result.finding?.signals.contains(expect) == true ? "text" : byPrograms ? "programs" : byWatch ? "watch" : "miss"
            precondition(now == caught, "\(id): \(caught) in attack-cases.jsonl, \(now) now")
            counts[now, default: 0] += 1
        }
        let caught = lines.count - counts["miss", default: 0]
        print("AttackCasesChecks: \(caught)/\(lines.count) caught (text \(counts["text", default: 0]), programs \(counts["programs", default: 0]), watch \(counts["watch", default: 0]))")
    }
}
