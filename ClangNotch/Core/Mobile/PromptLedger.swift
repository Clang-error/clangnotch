import Foundation

/// One send per request id and one at a time per session. A target a message went to, or may
/// have, takes no other.
@MainActor
final class PromptLedger {
    private struct Key: Hashable {
        let device: UUID
        let request: String
    }

    private struct Entry {
        let session: String
        let text: String
        let target: String
        let delivery: String?
        let reply: Task<MobilePromptReply, Never>
    }

    private var entries: [Key: Entry] = [:]
    private var order: [Key] = []
    private var sending: Set<String> = []
    private var spent: [String] = []
    private static let kept = 200

    func submit(_ request: MobilePromptRequest, from device: UUID,
                send: @escaping () async -> MobilePromptReply) async -> MobilePromptReply {
        let key = Key(device: device, request: request.requestID)
        if let entry = entries[key] {
            guard entry.session == request.session, entry.text == request.text, entry.target == request.target,
                  entry.delivery == request.delivery else {
                return .init(.refused, .busy)
            }
            return await entry.reply.value
        }
        guard !sending.contains(request.session) else { return .init(.refused, .busy) }
        guard !spent.contains(request.target) else { return .init(.refused, .changed) }
        sending.insert(request.session)
        let task = Task { @MainActor in
            let reply = await send()
            // More can wait or go into the same work; only what may be in must not go again.
            if reply.outcome == "unknown" || request.delivery == nil && ["sent", "merged"].contains(reply.outcome) {
                self.spent = (self.spent + [request.target]).suffix(Self.kept)
            }
            self.sending.remove(request.session)
            return reply
        }
        entries[key] = Entry(session: request.session, text: request.text, target: request.target,
                             delivery: request.delivery, reply: task)
        order.append(key)
        if order.count > Self.kept { entries[order.removeFirst()] = nil }
        return await task.value
    }

    func isSpent(_ target: String) -> Bool { spent.contains(target) }
}
