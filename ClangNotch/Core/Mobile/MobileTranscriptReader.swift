import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A page of a session's conversation for ClangNotch Mobile (`POST /transcript`), read from the
/// end of its file back: the person's prompts, the agent's words, its questions, and the tools it
/// ran by name and short argument. Never a tool's output or a whole command.
enum MobileTranscriptReader {
    enum Source: Sendable {
        /// Append-only JSONL: `before` is the offset a line starts at.
        case claude(URL), codex(URL)
        /// `agy` rewrites the whole file at step boundaries, so offsets move: `before` is a step index.
        case gemini(URL)
    }

    /// Prompts, answers and questions per page.
    static let pageMessages = 20
    /// What a page reads at most before it comes back short: tool results and images run to megabytes.
    static let scanLimit = 24 << 20
    /// The page's text, well under the phone's 1 MiB reply.
    static let textLimit = 240_000
    static let itemTextLimit = 8_000
    private static let chunk = 256 << 10

    /// nil when the file can't be read.
    static func page(_ source: Source, before: Int?) -> MobileTranscript? {
        switch source {
        case .claude(let file): offsetPage(file, before: before, parse: claudeItems)
        case .codex(let file): offsetPage(file, before: before, parse: codexItems)
        case .gemini(let file): geminiPage(file, before: before)
        }
    }

    // MARK: Paging

    private struct Taker {
        var items: [MobileTranscriptItem] = []
        var messages = 0
        var text = 0

        /// Takes a line's items unless the page is full; false to stop before this line.
        mutating func take(_ new: [MobileTranscriptItem]) -> Bool {
            let newMessages = new.filter { $0.kind != .tool }.count
            let newText = new.reduce(0) { $0 + $1.text.utf8.count + ($1.detail?.utf8.count ?? 0) }
            if newMessages > 0, messages >= MobileTranscriptReader.pageMessages { return false }
            if !items.isEmpty, text + newText > MobileTranscriptReader.textLimit { return false }
            items.insert(contentsOf: new, at: 0)
            messages += newMessages
            text += newText
            return true
        }
    }

    private static func offsetPage(_ file: URL, before: Int?,
                                   parse: (Data, String) -> [MobileTranscriptItem]) -> MobileTranscript? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        let end = before.map { UInt64(max(0, $0)) }.map { min($0, size) } ?? size
        var taker = Taker()
        var earliest = end
        let whole = lines(handle, before: end) { line, start in
            guard taker.take(parse(line, String(start))) else { return false }
            earliest = start
            return true
        }
        return MobileTranscript(items: taker.items, before: whole ? nil : Int(earliest))
    }

    private static func geminiPage(_ file: URL, before: Int?) -> MobileTranscript? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        var taker = Taker()
        var earliest: Int?
        // No read limit: lines at or past `before` are passed over, and stopping among them
        // would hand back the same place.
        let whole = lines(handle, before: size, limit: .max) { line, _ in
            guard let step = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let index = step["step_index"] as? Int else { return true }
            if let before, index >= before { return true }
            guard taker.take(geminiItems(step, index: index)) else { return false }
            earliest = index
            return true
        }
        let start = whole || earliest == 0
        return MobileTranscript(items: taker.items, before: start ? nil : earliest ?? before)
    }

    /// Hands `body` the file's lines before `end`, newest first, with the offset each starts at,
    /// until it says stop or `limit` bytes are read. True once the first line was handed and taken.
    private static func lines(_ handle: FileHandle, before end: UInt64, limit: Int = scanLimit,
                              _ body: (Data, UInt64) -> Bool) -> Bool {
        var position = end
        var pending = Data()
        var scanned = 0
        var handed = false
        while position > 0 {
            if handed, scanned >= limit { return false }
            // Growing with an unfinished line, so a long one isn't copied over and over.
            let size = min(UInt64(max(chunk, pending.count)), position)
            position -= size
            guard (try? handle.seek(toOffset: position)) != nil,
                  let piece = try? handle.read(upToCount: Int(size)), piece.count == Int(size) else { return false }
            scanned += piece.count
            pending = piece + pending
            var lineEnd = pending.endIndex
            while let newline = pending[pending.startIndex..<lineEnd].lastIndex(of: UInt8(ascii: "\n")) {
                let line = pending[pending.index(after: newline)..<lineEnd]
                if !line.isEmpty {
                    guard body(Data(line), position + UInt64(pending.distance(from: pending.startIndex, to: newline) + 1)) else {
                        return false
                    }
                    handed = true
                }
                lineEnd = newline
            }
            pending = Data(pending[pending.startIndex..<lineEnd])
        }
        return pending.isEmpty || body(pending, 0)
    }

    // MARK: Lines

    private static func clipped(_ text: String) -> String {
        text.count > itemTextLimit ? String(text.prefix(itemTextLimit)) + "…" : text
    }

    private static func item(_ id: String, _ kind: MobileTranscriptItem.Kind, _ text: String,
                             detail: String? = nil, options: [MobileTranscriptItem.Option]? = nil, at: Date?) -> MobileTranscriptItem {
        MobileTranscriptItem(id: id, kind: kind, text: clipped(text), detail: detail, options: options, at: at)
    }

    private static func answer(_ id: String, _ text: String, cwd: String?, at: Date?) -> MobileTranscriptItem {
        var answer = item(id, .answer, text, at: at)
        answer.images = imagePaths(in: text, cwd: cwd)
        return answer
    }

    // MARK: Images

    static let imageExtensions = "png|jpe?g|gif|webp|heic"
    static let imagesPerAnswer = 6
    /// Inline code first, which may hold spaces; then a bare path, up to where its extension ends.
    private static let codeSpan = try! NSRegularExpression(
        pattern: "`([^`\\n]+\\.(?:\(imageExtensions)))`", options: .caseInsensitive)
    private static let barePath = try! NSRegularExpression(
        pattern: "[^\\s`'\"()<>\\[\\]{}|,]+?\\.(?:\(imageExtensions))(?![A-Za-z0-9_])", options: .caseInsensitive)

    /// The image files an answer names that are on this Mac; a relative path counts from `cwd`.
    static func imagePaths(in text: String, cwd: String?) -> [String]? {
        let whole = NSRange(text.startIndex..., in: text)
        let named = codeSpan.matches(in: text, range: whole).compactMap { Range($0.range(at: 1), in: text) }
            + barePath.matches(in: text, range: whole).compactMap { Range($0.range, in: text) }
        var found: [String] = []
        for range in named {
            var path = String(text[range])
            if path.hasPrefix("file://") { path = URL(string: path)?.path ?? path }
            if path.hasPrefix("~") {
                path = (path as NSString).expandingTildeInPath
            } else if !path.hasPrefix("/") {
                guard let cwd else { continue }
                path = (cwd as NSString).appendingPathComponent(path)
            }
            path = (path as NSString).standardizingPath
            var folder: ObjCBool = false
            guard !found.contains(path), FileManager.default.fileExists(atPath: path, isDirectory: &folder), !folder.boolValue
            else { continue }
            found.append(path)
            if found.count == imagesPerAnswer { break }
        }
        return found.isEmpty ? nil : found
    }

    /// Under the phone's 1 MiB reply with room for the headers.
    static let imageReplyLimit = 900_000

    /// A JPEG of an image file, scaled for a phone; nil for anything that isn't a readable image.
    static func jpeg(_ path: String) -> Data? {
        let file = URL(fileURLWithPath: path)
        guard file.pathExtension.range(of: "^(\(imageExtensions))$", options: [.regularExpression, .caseInsensitive]) != nil,
              let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, (values.fileSize ?? .max) <= 64 << 20,
              let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
        for (side, quality) in [(1600, 0.75), (1100, 0.6), (700, 0.5)] {
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                            kCGImageSourceCreateThumbnailWithTransform: true,
                                            kCGImageSourceThumbnailMaxPixelSize: side]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).flatMap(opaque) else { return nil }
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { return nil }
            if data.length <= imageReplyLimit { return data as Data }
        }
        return nil
    }

    /// JPEG has no alpha: a transparent image goes on white rather than black.
    private static func opaque(_ image: CGImage) -> CGImage? {
        guard ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo) else { return image }
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(rect)
        context.draw(image, in: rect)
        return context.makeImage()
    }

    private static func questions(_ list: [AgentInputQuestion], id: String, at: Date?) -> [MobileTranscriptItem] {
        list.enumerated().map { index, question in
            item("\(id).q\(index)", .question, question.question, options: question.options.map {
                MobileTranscriptItem.Option(label: $0.label, detail: $0.description.isEmpty ? nil : $0.description)
            }, at: at)
        }
    }

    private static func claudeItems(_ line: Data, id: String) -> [MobileTranscriptItem] {
        guard let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              json["isSidechain"] as? Bool != true, json["isCompactSummary"] as? Bool != true else { return [] }
        let at = (json["timestamp"] as? String).flatMap(ClaudeLine.date)
        if json["type"] as? String == "attachment" {
            return midTurnPrompt(json["attachment"] as? [String: Any]).map { [item(id, .prompt, $0, at: at)] } ?? []
        }
        guard let message = json["message"] as? [String: Any] else { return [] }
        switch json["type"] as? String {
        case "user":
            if let answer = questionAnswer(json["toolUseResult"]) { return [item(id, .prompt, answer, at: at)] }
            guard ClaudeUserLineSource(line: json) == .person else { return [] }
            let content = message["content"]
            let blocks = content as? [[String: Any]] ?? []
            guard !blocks.contains(where: { $0["type"] as? String == "tool_result" }) else { return [] }
            let text = content as? String
                ?? blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
            return ClaudeTurnReader.shownPrompt(text).map { [item(id, .prompt, $0, at: at)] } ?? []
        case "assistant":
            let blocks = message["content"] as? [[String: Any]] ?? []
            return blocks.enumerated().flatMap { index, block -> [MobileTranscriptItem] in
                let blockID = "\(id).\(index)"
                switch block["type"] as? String {
                case "text":
                    let text = (block["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty, !text.contains("[Request interrupted") else { return [] }
                    return [answer(blockID, text, cwd: json["cwd"] as? String, at: at)]
                case "tool_use":
                    guard let name = block["name"] as? String else { return [] }
                    if name == ClaudeTurnReader.questionTool {
                        return questions(ClaudeInputRequest(id: blockID, input: block["input"]).questions, id: blockID, at: at)
                    }
                    let tool = ClaudeToolExecution(id: blockID, toolName: name, argument: nil, startTime: .distantPast)
                    return [item(blockID, .tool, tool.displayName,
                                 detail: ClaudeToolExecution.argument(from: block["input"]), at: at)]
                default:
                    return []
                }
            }
        default:
            return []
        }
    }

    /// A prompt typed while the agent worked: Claude Code keeps it as a `queued_command`
    /// attachment, with no user line of its own.
    private static func midTurnPrompt(_ attachment: [String: Any]?) -> String? {
        guard let attachment, attachment["type"] as? String == "queued_command",
              (attachment["origin"] as? [String: Any])?["kind"] as? String == "human" else { return nil }
        let prompt = attachment["prompt"]
        let text = prompt as? String
            ?? (prompt as? [[String: Any]] ?? []).compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
                .joined(separator: "\n")
        return ClaudeTurnReader.shownPrompt(text)
    }

    /// An answered AskUserQuestion's picks, said as the person's own bubble: one line per
    /// question, in the order asked.
    private static func questionAnswer(_ result: Any?) -> String? {
        guard let result = result as? [String: Any], let answers = result["answers"] as? [String: Any],
              let asked = result["questions"] as? [[String: Any]] else { return nil }
        let lines = asked.compactMap { question -> String? in
            guard let text = question["question"] as? String else { return nil }
            switch answers[text] {
            case let label as String: return label
            case let labels as [String]: return labels.joined(separator: ", ")
            default: return nil
            }
        }.filter { !$0.isEmpty }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    private static func codexItems(_ line: Data, id: String) -> [MobileTranscriptItem] {
        guard let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              json["type"] as? String == "response_item",
              let payload = json["payload"] as? [String: Any] else { return [] }
        let at = (json["timestamp"] as? String).flatMap(ClaudeLine.date)
        switch payload["type"] as? String {
        case "message":
            let parts = payload["content"] as? [[String: Any]] ?? []
            switch payload["role"] as? String {
            case "user":
                let text = parts.compactMap { $0["text"] as? String }.joined()
                if let answer = codexAnswer(text) { return [item(id, .prompt, answer, at: at)] }
                return CodexTurnReader.shownPrompt(text).map { [item(id, .prompt, $0, at: at)] } ?? []
            case "assistant":
                let text = parts.compactMap { ["output_text", "text"].contains($0["type"] as? String) ? $0["text"] as? String : nil }
                    .joined().trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty ? [] : [answer(id, text, cwd: nil, at: at)]
            default:
                return []
            }
        case "function_call", "custom_tool_call":
            guard let name = payload["name"] as? String else { return [] }
            let input = payload["arguments"] as? String ?? payload["input"] as? String ?? ""
            if name == "request_user_input" || name == "request_user_input_async" {
                let request = CodexInputRequest(id: id, input: input, isAsync: name == "request_user_input_async")
                return questions(request?.questions ?? [], id: id, at: at)
            }
            return [item(id, .tool, name, detail: CodexTurnReader.argument(of: input), at: at)]
        case "function_call_output", "custom_tool_call_output":
            // An answer sent from the notch rides the hook's refusal of the next tool call.
            guard let output = payload["output"] as? String, let answer = codexAnswer(output) else { return [] }
            return [item(id, .prompt, answer, at: at)]
        default:
            return []
        }
    }

    /// The picks in a `request_user_input_async` reply, which the Codex app and the notch both
    /// send as this tag around a JSON list, one line per question.
    private static func codexAnswer(_ text: String) -> String? {
        guard let open = text.range(of: "<send_user_message_question_reply>"),
              let close = text.range(of: "</send_user_message_question_reply>", range: open.upperBound..<text.endIndex),
              let list = try? JSONSerialization.jsonObject(with: Data(text[open.upperBound..<close.lowerBound].utf8)) as? [[String: Any]]
        else { return nil }
        let lines = list.compactMap { $0["answer"] as? String }.filter { !$0.isEmpty }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    private static func geminiItems(_ step: [String: Any], index: Int) -> [MobileTranscriptItem] {
        let id = "s\(index)"
        let at = (step["created_at"] as? String).flatMap(GeminiTranscript.date)
        let content = (step["content"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        switch step["type"] as? String {
        case "USER_INPUT":
            let prompt = GeminiTranscript.userRequest(content)
            return prompt.isEmpty ? [] : [item(id, .prompt, prompt, at: at)]
        case "PLANNER_RESPONSE":
            var items = content.isEmpty ? [] : [answer(id, content, cwd: nil, at: at)]
            let calls = step["tool_calls"] as? [[String: Any]] ?? []
            for (number, call) in calls.enumerated() {
                guard let name = call["name"] as? String else { continue }
                items.append(item("\(id).\(number)", .tool, name,
                                  detail: GeminiTranscript.argument(of: call["args"] as? [String: Any] ?? [:]), at: at))
            }
            return items
        default:
            return []
        }
    }
}
