import Foundation

/// The user's status line command with ours in front: ours posts the JSON the agent feeds the
/// status line, and the user's gets the same JSON on its stdin.
enum StatuslineWrap {
    static let marker = ": ClangNotch statusline;"

    /// Settings files older versions wrote have the user's command right after it, ungrouped.
    private static let joint = "& printf '%s' \"$input\" | "
    /// The words after the brace tell our group from one a bare-wrapped command starts with.
    private static let open = "{ : ClangNotch command;\n"
    /// After a line break, or a comment ending the user's command would take the brace with it; after
    /// two, or a backslash ending it would.
    private static let close = "\n\n}"

    static func wrap(_ command: String, post: String) -> String {
        "\(marker) input=$(cat); printf '%s' \"$input\" | \(post) >/dev/null 2>&1 \(joint)\(open)\(command)\(close)"
    }

    /// nil: not ours. `.some(nil)`: ours alone. `.some(command)`: ours in front of the user's.
    static func userCommand(in command: String) -> String?? {
        guard command.hasPrefix(marker) else { return nil }
        guard let start = command.range(of: joint)?.upperBound else { return .some(nil) }
        // By bytes: a "\r" ending the user's command is one Character with the newline after it.
        let own = command[start...].utf8
        guard own.starts(with: open.utf8), own.dropFirst(open.utf8.count).suffix(close.utf8.count).elementsEqual(close.utf8) else {
            return .some(String(command[start...]))
        }
        return .some(String(decoding: own.dropFirst(open.utf8.count).dropLast(close.utf8.count), as: UTF8.self))
    }
}
