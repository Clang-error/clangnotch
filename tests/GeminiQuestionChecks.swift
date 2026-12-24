import Foundation

@main
struct GeminiQuestionChecks {
    static func expect(_ condition: Bool, _ message: String, line: Int = #line) {
        if !condition { fatalError("line \(line): \(message)") }
    }

    final class Hook {
        var replies: [String] = []
        var isOpen = true
        func send(_ body: Data) -> Bool {
            let json = try! JSONSerialization.jsonObject(with: body) as! [String: Any]
            replies.append(json["decision"] as! String)
            return isOpen
        }
    }

    static func request(_ id: String) -> GeminiInputRequest {
        GeminiInputRequest(hook: ["conversationId": "A", "toolCall": ["id": id, "name": "ask_question", "args": ["questions": [
            ["question": "Which?", "options": ["one", "two"]],
        ]]]], at: Date(timeIntervalSince1970: 0))!
    }

    static let picked: [String: Any] = ["Which?": "one"]

    static func main() {
        everyEnd()
        replaced()
        typing()
        print("GeminiQuestionChecks: all passed")
    }

    /// Whatever ends a held question, its hook gets one reply and every later end gives none.
    static func everyEnd() {
        typealias End = (inout GeminiQuestions, Int) -> Void
        // What the manager does when a timeout or a closed connection comes in.
        let lapse: End = { questions, hold in if questions.isHeld(hold, in: "A") { questions.release("A") } }
        let ends: [(String, isOpen: Bool, reply: String, End)] = [
            ("answered", true, "deny", { questions, _ in expect(questions.answer(request("q"), in: "A", with: picked) == .replied, "taken") }),
            ("answered too late", false, "deny", { questions, _ in expect(questions.answer(request("q"), in: "A", with: picked) == .nothing, "not taken") }),
            ("timed out", true, "allow", lapse),
            ("connection closed", false, "allow", lapse),
            ("session hidden", true, "allow", { questions, _ in questions.release("A") }),
            ("question over", true, "allow", { questions, _ in expect(questions.keep(asked: ["B": "other"]), "it goes") }),
            ("another question open", true, "allow", { questions, _ in expect(questions.keep(asked: ["A": "next"]), "it goes") }),
            ("tracking off", true, "allow", { questions, _ in expect(questions.keep(asked: [:]), "it goes") }),
        ]
        for (name, isOpen, reply, end) in ends {
            let hook = Hook()
            hook.isOpen = isOpen
            var questions = GeminiQuestions()
            let hold = questions.hold("q", in: "A", send: hook.send)
            expect(!questions.keep(asked: ["A": "q"]) && hook.replies.isEmpty && questions.isHeld("q"), "\(name): held while it is open")
            end(&questions, hold)
            expect(hook.replies == [reply], "\(name): \(hook.replies)")
            expect(!questions.isHeld("q") && !questions.isHolding("A") && !questions.canAnswer("q", in: "A"), "\(name): nothing is held")
            lapse(&questions, hold)
            questions.release("A")
            expect(questions.answer(request("q"), in: "A", with: picked) == .nothing && !questions.keep(asked: [:]), "\(name): nothing is left")
            expect(hook.replies.count == 1, "\(name): replied to again")
        }

        let hook = Hook()
        var questions = GeminiQuestions()
        _ = questions.hold("q", in: "A", send: hook.send)
        expect(questions.answer(request("q"), in: "A", with: [:]) == .nothing && questions.isHeld("q") && hook.replies.isEmpty, "an answer to nothing leaves it open")
        expect(questions.answer(request("old"), in: "A", with: picked) == .nothing && hook.replies.isEmpty, "an answer to another question doesn't go to this one")
        expect(questions.answer(request("q"), in: "B", with: picked) == .nothing && hook.replies.isEmpty, "nor one for another conversation")
    }

    static func replaced() {
        let (first, second, other) = (Hook(), Hook(), Hook())
        var questions = GeminiQuestions()
        let old = questions.hold("q", in: "A", send: first.send)
        _ = questions.hold("b", in: "B", send: other.send)
        // The same question asked again keeps its id.
        let new = questions.hold("q", in: "A", send: second.send)
        expect(first.replies == ["allow"] && second.replies.isEmpty && other.replies.isEmpty, "the one before is let go")
        expect(!questions.isHeld(old, in: "A") && questions.isHeld(new, in: "A"), "its late timeout doesn't end the new one")
        expect(questions.answer(request("q"), in: "A", with: picked) == .replied, "the new one is answered")
        expect(first.replies.count == 1 && second.replies == ["deny"] && other.replies.isEmpty, "each by itself")
    }

    static func typing() {
        var questions = GeminiQuestions()
        expect(!questions.canAnswer("q", in: "A") && questions.answer(request("q"), in: "A", with: picked) == .nothing, "no terminal known")
        questions.canType("q")
        expect(questions.canAnswer("q", in: "A") && questions.answer(request("q"), in: "A", with: picked) == .type, "typed")
        expect(questions.isAnswered("q") && questions.answer(request("q"), in: "A", with: picked) == .nothing, "once")
        questions.typingFailed("q")
        expect(!questions.isAnswered("q") && questions.answer(request("q"), in: "A", with: picked) == .nothing, "what is left of it is the person's")
        expect(!questions.keep(asked: ["A": "q"]) && questions.keep(asked: [:]) && questions.typable.isEmpty, "gone with its question")
        questions.typingFailed("q")
        expect(!questions.keep(asked: [:]), "a failure told after that leaves nothing behind")
    }
}
