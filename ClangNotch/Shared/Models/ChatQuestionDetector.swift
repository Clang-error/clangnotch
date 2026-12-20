import Foundation

/// A question or decision request detected at the end of an agent's final chat reply
/// when no formal question hook or next-step box was emitted.
struct DetectedChatQuestion: Identifiable, Equatable {
    /// Deterministic id (`"\(sessionId)#\(fnv1a64Hex)"`) so dismiss state survives reloads.
    let id: String
    /// Extracted question sentence(s) from the original answer (markdown cleaned, up to ~220 chars).
    let question: String
    /// Up to 4 trailing choice items listed after the question (markdown cleaned).
    let choices: [String]
}

enum ChatQuestionDetector {
    /// A fence left open runs to the end.
    private static let fencedCodeRegex = try! NSRegularExpression(pattern: #"```[\s\S]*?(?:```|\z)"#)
    private static let inlineCodeRegex = try! NSRegularExpression(pattern: #"`[^`\n]*`"#)
    private static let urlRegex = try! NSRegularExpression(pattern: #"(?:https?|file)://\S+"#, options: [.caseInsensitive])
    private static let quoteRegex = try! NSRegularExpression(pattern: #""[^"\n]*"|“[^”\n]*”|'[^'\n]*'|‘[^’\n]*’"#)
    private static let leadingMarkdownRegex = try! NSRegularExpression(pattern: #"^[\s>#*\-•]+"#)
    private static let sentenceSplitRegex = try! NSRegularExpression(pattern: #"(?<=[.!?？])\s+"#)
    private static let trailingQuestionMarkRegex = try! NSRegularExpression(pattern: #"[?？]\s*$"#)
    private static let choiceLineRegex = try! NSRegularExpression(pattern: #"^(?:\d+[.)]\s+|[-•*]\s+|\(?[a-dA-D가-라]\)\s+|[①②③④⑤]\s+)"#)
    /// A sentence that answers the question before it ("왜 중요할까요? 캐시가 비면 … 때문입니다.").
    private static let answerRegex = try! NSRegularExpression(
        pattern: #"때문(?:입니다|이에요|이야|이다|이죠|예요)|^because\b"#, options: [.caseInsensitive]
    )
    private static let numberedQuestionPrefixRegex = try! NSRegularExpression(pattern: #"^\d+[.)]\s+"#)
    private static let trailingNoteRegex = try! NSRegularExpression(
        pattern: #"^(?:커밋|아키텍처|용어집|참고|규칙\s*문서|빌드|오늘\s*고친|지금\s*커밋|문서와\s*코드|런타임|Note:|Commit)"#,
        options: [.caseInsensitive]
    )
    private static let optionalClosingRegex = try! NSRegularExpression(
        pattern: #"(?:더|추가로|다른|이상한|다르게|고칠|바꿀|수정할|확인할|필요한|궁금한)\s*.{0,20}(?:있으면|있으시면|보이면|생기면|필요하시면|원하시면).{0,20}(?:말씀|알려|얘기|물어|연락)|(?:싶으시면|원하시면|필요하시면|괜찮으시면|편할\s*때|편하게)\s*.{0,15}(?:말씀|알려|올려|얘기)|끝나면\s*(?:말씀|알려)|적용할\s*때\s*알려|let me know if (?:you )?(?:need|want|have|notice|see)|anything else|feel free to ask|if you'?d like me to|happy to help"#,
        options: [.caseInsensitive]
    )
    private static let koreanDecisionRegex = try! NSRegularExpression(
        pattern: #"(?:할지|갈지|바꿀지|올릴지|넣을지|맞출지|옮길지|쓸지|둘지|어느\s*쪽|어떤\s*(?:작업|시안|방식|방향|것|걸|옵션)|질문\s*\S*)\s*.{0,25}(?:알려\s*주세요|말씀해\s*주세요|정해\s*주세요|골라\s*주세요|선택해\s*주세요|답해\s*주세요|답해주세요|알려\s*줘|말해\s*줘|골라\s*줘)\.?$"#
    )
    private static let englishDecisionRegex = try! NSRegularExpression(
        pattern: #"(?:please (?:confirm|choose|specify|let me know which)|which (?:one|option|approach) (?:do you|would you)|let me know (?:which|how you(?:'d| would) like))"#,
        options: [.caseInsensitive]
    )

    static func detect(in answer: String, sessionId: String) -> DetectedChatQuestion? {
        guard !answer.isEmpty else { return nil }

        // 1. Preprocess: strip fenced code and URLs, and hide inline code behind markers so syntax `?`
        // never triggers; the markers turn back into the code's text in what is shown.
        var preprocessed = replacing(fencedCodeRegex, in: answer, with: "\n")
        var codeSpans: [String] = []
        preprocessed = maskingInlineCode(in: preprocessed, into: &codeSpans)
        preprocessed = replacing(urlRegex, in: preprocessed, with: "")

        // A table is data, never the question: each run of its rows stands as one "|" line.
        let rawLines = preprocessed
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .reduce(into: [String]()) { lines, line in
                guard line.hasPrefix("|") else { lines.append(line); return }
                if lines.last != "|" { lines.append("|") }
            }
        guard !rawLines.isEmpty else { return nil }

        let tailLines = Array(rawLines.suffix(16))

        // 2. Walk backwards from the end: choices, up to two notes or a table, then the question.
        var seenChoicesAfter: [String] = []
        var notesSkipped = 0
        var tableSkipped = false
        var nonChoiceSteps = 0
        var idx = tailLines.count - 1
        var visited = 0

        while idx >= 0 && visited < 14 {
            let line = tailLines[idx]
            // A blockquote quotes someone else's words.
            if line.hasPrefix(">") { break }
            if line == "|" {
                guard !tableSkipped else { break }
                tableSkipped = true
                nonChoiceSteps += 1
                idx -= 1
                visited += 1
                continue
            }
            let cleaned = cleanMarkdown(line)
            let cleanedNoQuote = cleanMarkdown(stripQuotes(line))

            if let question = matchQuestion(cleaned: cleaned,
                                            cleanedNoQuote: cleanedNoQuote,
                                            allowNonQuestionMark: nonChoiceSteps <= 1) {
                if matches(choiceLineRegex, in: line),
                   let above = questionAboveChoices(endingAt: idx, in: tailLines, choicesAfter: seenChoicesAfter) {
                    return found(above.question, at: above.idx, in: tailLines, choices: above.choices,
                                 codeSpans: codeSpans, answer: answer, sessionId: sessionId)
                }
                return found(question, at: idx, in: tailLines, choices: seenChoicesAfter, codeSpans: codeSpans,
                             answer: answer, sessionId: sessionId)
            }

            if matches(choiceLineRegex, in: line), seenChoicesAfter.count < 12 {
                seenChoicesAfter.insert(cleaned, at: 0)
                idx -= 1
                visited += 1
                continue
            }

            if matches(trailingNoteRegex, in: cleaned), notesSkipped < 2 {
                notesSkipped += 1
                nonChoiceSteps += 1
                idx -= 1
                visited += 1
                continue
            }

            break
        }

        return nil
    }

    /// Choices written as questions ("- 지금 할까요?") under a question line belong to that question.
    private static func questionAboveChoices(endingAt idx: Int, in tailLines: [String],
                                             choicesAfter: [String]) -> (question: String, idx: Int, choices: [String])? {
        var choices = choicesAfter
        var i = idx
        while i >= 0, matches(choiceLineRegex, in: tailLines[i]) {
            let cleaned = cleanMarkdown(tailLines[i])
            guard matchQuestion(cleaned: cleaned, cleanedNoQuote: cleanMarkdown(stripQuotes(tailLines[i])),
                                allowNonQuestionMark: false) != nil else { return nil }
            choices.insert(cleaned, at: 0)
            i -= 1
        }
        guard i >= 0, choices.count - choicesAfter.count >= 2,
              !tailLines[i].hasPrefix(">"), !tailLines[i].hasPrefix("|"),
              let question = matchQuestion(cleaned: cleanMarkdown(tailLines[i]),
                                           cleanedNoQuote: cleanMarkdown(stripQuotes(tailLines[i])),
                                           allowNonQuestionMark: false) else { return nil }
        return (question, i, choices)
    }

    private static func found(_ question: String, at idx: Int, in tailLines: [String], choices seenChoicesAfter: [String],
                              codeSpans: [String], answer: String, sessionId: String) -> DetectedChatQuestion {
        let line = tailLines[idx]
        var finalQuestion = question
        // Join up to two short consecutive numbered questions (e.g. "1. ...?\n2. ...?").
        if idx > 0, matches(numberedQuestionPrefixRegex, in: line) {
            let prevLine = tailLines[idx - 1]
            if matches(numberedQuestionPrefixRegex, in: prevLine),
               let prevQuestion = matchQuestion(cleaned: cleanMarkdown(prevLine),
                                                cleanedNoQuote: cleanMarkdown(stripQuotes(prevLine)),
                                                allowNonQuestionMark: false) {
                let combined = "\(prevQuestion)\n\(finalQuestion)"
                if unmasking(combined, codeSpans).count <= 200 {
                    finalQuestion = combined
                }
            }
        }
        return DetectedChatQuestion(
            id: "\(sessionId)#\(fnv1a64Hex(answer))",
            question: truncate(unmasking(finalQuestion, codeSpans), limit: 220),
            choices: seenChoicesAfter.prefix(4).map { unmasking($0, codeSpans) }
        )
    }

    private static func matchQuestion(cleaned: String, cleanedNoQuote: String, allowNonQuestionMark: Bool) -> String? {
        let origSents = splitSentences(cleaned)
        let nqSents = splitSentences(cleanedNoQuote)

        if origSents.count == nqSents.count && !nqSents.isEmpty {
            for (i, (nq, orig)) in zip(nqSents, origSents).enumerated().reversed() {
                guard !nqSents[(i + 1)...].contains(where: { matches(answerRegex, in: $0) }) else { continue }
                if isDirectQuestion(nq) {
                    return orig
                }
            }
            if allowNonQuestionMark,
               let lastNQ = nqSents.last,
               let lastOrig = origSents.last,
               isNonQuestionMarkDecisionRequest(lastNQ) {
                return lastOrig
            }
        } else {
            // Counts diverged (for example a period or question mark inside quotes): evaluate whole line.
            if isDirectQuestion(cleanedNoQuote) {
                return cleaned
            }
            if allowNonQuestionMark, isNonQuestionMarkDecisionRequest(cleanedNoQuote) {
                return cleaned
            }
        }
        return nil
    }

    private static func isDirectQuestion(_ sentenceNoQuote: String) -> Bool {
        guard matches(trailingQuestionMarkRegex, in: sentenceNoQuote) else { return false }
        let nonPunct = sentenceNoQuote.unicodeScalars.filter {
            !CharacterSet.punctuationCharacters.contains($0) && !CharacterSet.whitespacesAndNewlines.contains($0)
        }.count
        guard nonPunct >= 2 else { return false }
        return !matches(optionalClosingRegex, in: sentenceNoQuote)
    }

    private static func isNonQuestionMarkDecisionRequest(_ sentenceNoQuote: String) -> Bool {
        guard !matches(optionalClosingRegex, in: sentenceNoQuote) else { return false }
        return matches(koreanDecisionRegex, in: sentenceNoQuote) || matches(englishDecisionRegex, in: sentenceNoQuote)
    }

    private static let codeMarkerBase: UInt32 = 0xE000

    private static func maskingInlineCode(in text: String, into spans: inout [String]) -> String {
        let ns = text as NSString
        var result = ""
        var start = 0
        for m in inlineCodeRegex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            guard spans.count < 0x1900, let marker = Unicode.Scalar(codeMarkerBase + UInt32(spans.count)) else { break }
            result += ns.substring(with: NSRange(location: start, length: m.range.location - start))
            spans.append(ns.substring(with: NSRange(location: m.range.location + 1, length: m.range.length - 2)))
            result.unicodeScalars.append(marker)
            start = m.range.location + m.range.length
        }
        return result + ns.substring(from: start)
    }

    private static func unmasking(_ text: String, _ spans: [String]) -> String {
        guard !spans.isEmpty else { return text }
        var result = ""
        for scalar in text.unicodeScalars {
            let index = Int(scalar.value) - Int(codeMarkerBase)
            if index >= 0, index < spans.count { result += spans[index] } else { result.unicodeScalars.append(scalar) }
        }
        return result
    }

    private static func stripQuotes(_ s: String) -> String {
        replacing(quoteRegex, in: s, with: " ")
    }

    private static func cleanMarkdown(_ s: String) -> String {
        var result = replacing(leadingMarkdownRegex, in: s, with: "")
        result = result.replacingOccurrences(of: "**", with: "")
        result = result.replacingOccurrences(of: "__", with: "")
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func splitSentences(_ s: String) -> [String] {
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let ns = trimmed as NSString
        let range = NSRange(location: 0, length: ns.length)
        let matches = sentenceSplitRegex.matches(in: trimmed, range: range)
        var parts: [String] = []
        var start = 0
        for m in matches {
            let sub = ns.substring(with: NSRange(location: start, length: m.range.location - start))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !sub.isEmpty { parts.append(sub) }
            start = m.range.location + m.range.length
        }
        let tail = ns.substring(from: start).trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty { parts.append(tail) }
        return parts
    }

    private static func replacing(_ regex: NSRegularExpression, in text: String, with template: String) -> String {
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: template)
    }

    private static func matches(_ regex: NSRegularExpression, in text: String) -> Bool {
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.firstMatch(in: text, range: range) != nil
    }

    private static func truncate(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        let idx = text.index(text.startIndex, offsetBy: limit - 1)
        return String(text[..<idx]).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
    }

    private static func fnv1a64Hex(_ text: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x100000001b3
        }
        return String(format: "%016llx", hash)
    }
}
