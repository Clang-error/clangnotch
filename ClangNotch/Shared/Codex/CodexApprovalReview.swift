import Foundation

enum CodexApprovalReview {
    /// The hook carries the turn ID but not its reviewer. Only use the matching turn's
    /// context, since the user can switch modes between turns in the same session.
    static func isAutoReview(turnID: String, in transcript: URL) -> Bool {
        guard !turnID.isEmpty, let handle = try? FileHandle(forReadingFrom: transcript) else { return false }
        defer { try? handle.close() }

        let maxBytes = 1 << 20
        guard let size = try? handle.seekToEnd() else { return false }
        let offset = size > UInt64(maxBytes) ? size - UInt64(maxBytes) : 0
        guard (try? handle.seek(toOffset: offset)) != nil,
              let bytes = try? handle.read(upToCount: maxBytes) else { return false }

        let lines = bytes.split(separator: 0x0A)
        for line in lines.dropFirst(offset == 0 ? 0 : 1).reversed() {
            guard let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  json["type"] as? String == "turn_context",
                  let payload = json["payload"] as? [String: Any],
                  payload["turn_id"] as? String == turnID else { continue }
            let reviewer = payload["approvals_reviewer"] as? String
            return reviewer == "auto_review" || reviewer == "guardian_subagent"
        }
        return false
    }
}
