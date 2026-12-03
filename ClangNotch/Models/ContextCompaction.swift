import Foundation

/// Claude Code compacts about 33k short of its auto-compact window (measured: 967k of 1M, 366k of
/// 400k); Codex compacted at 89 and 95% of its window. The note starts a little before either.
enum ContextCompaction {
    enum Agent { case claude, codex }

    static func isNear(_ agent: Agent, used: Int, limit: Int) -> Bool {
        guard limit > 0, used > 0 else { return false }
        switch agent {
        case .claude: return Double(used) >= Double(max(limit - 33_000, 0)) * 0.9
        case .codex: return Double(used) >= Double(limit) * 0.85
        }
    }

    static func percent(used: Int, limit: Int) -> Int {
        limit > 0 ? min(100, Int((Double(used) / Double(limit) * 100).rounded())) : 0
    }

    static func note(used: Int, limit: Int) -> String {
        let p = percent(used: used, limit: limit)
        return L("컨텍스트 \(p)% · 곧 압축될 수 있음", "Context \(p)% · may compact soon")
    }
}
