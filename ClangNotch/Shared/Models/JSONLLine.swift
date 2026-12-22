import Foundation

enum JSONLLine {
    /// A transcript line's JSON object. Text cut inside an emoji leaves half a surrogate pair,
    /// which JSON.stringify writes as an escape and JSONSerialization refuses with the whole line:
    /// such a half is read as U+FFFD.
    static func object(_ line: Data) -> [String: Any]? {
        if let json = try? JSONSerialization.jsonObject(with: line) { return json as? [String: Any] }
        guard let mended = replacingLoneSurrogates(in: line) else { return nil }
        return (try? JSONSerialization.jsonObject(with: mended)) as? [String: Any]
    }

    /// nil when there is none.
    private static func replacingLoneSurrogates(in line: Data) -> Data? {
        var bytes = [UInt8](line)
        func escape(at index: Int) -> UInt32? {
            guard index + 6 <= bytes.count, bytes[index] == UInt8(ascii: "\\"), bytes[index + 1] == UInt8(ascii: "u") else { return nil }
            return UInt32(String(decoding: bytes[(index + 2)..<(index + 6)], as: UTF8.self), radix: 16)
        }
        var found = false
        var index = 0
        while index < bytes.count {
            guard bytes[index] == UInt8(ascii: "\\") else { index += 1; continue }
            guard let unit = escape(at: index), (0xD800...0xDFFF).contains(unit) else {
                // An escaped backslash is passed with what it escapes: "\\ud83d" is text.
                index += 2
                continue
            }
            if unit < 0xDC00, let low = escape(at: index + 6), (0xDC00...0xDFFF).contains(low) {
                index += 12
                continue
            }
            bytes.replaceSubrange((index + 2)..<(index + 6), with: Array("fffd".utf8))
            found = true
            index += 6
        }
        return found ? Data(bytes) : nil
    }
}
