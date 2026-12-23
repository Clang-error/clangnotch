import Foundation

@main
struct MobileDraftChecks {
    typealias State = PromptDraft.Outgoing.State
    static let start = Date(timeIntervalSince1970: 1_000_000)

    static func expect(_ condition: Bool, _ message: String) {
        guard condition else { fatalError(message) }
    }

    static func prompts(_ list: [(String, TimeInterval)]) -> [PromptDraft.Prompt] {
        list.map { .init(text: $0.0, at: start + $0.1) }
    }

    static func sent(_ text: String = "계속", _ state: State = .unknown, turn: Bool = true, photos: Int = 0, seen: Int = 0, last: TimeInterval? = nil) -> PromptDraft {
        var draft = PromptDraft()
        send(&draft, "a", text, state, turn: turn, photos: photos, seen: seen, at: 0, last: last)
        return draft
    }

    static func send(_ draft: inout PromptDraft, _ id: String, _ text: String = "계속", _ state: State = .unknown, turn: Bool = true,
                     photos: Int = 0, seen: Int = 0, at time: TimeInterval, last: TimeInterval? = nil) {
        draft.begin(id, text: text, photos: pictures(photos), place: turn ? id : nil, seen: seen, at: start + time, last: last.map { start + $0 })
        draft.end(id, state, at: start + time)
    }

    static func pictures(_ count: Int) -> [PromptDraft.Photo] { (0..<count).map { .init(data: Data([UInt8($0)])) } }

    static func left(_ draft: PromptDraft, _ shown: [(String, TimeInterval)], queued: Int = 0, at time: TimeInterval = 5) -> [String] {
        var draft = draft
        draft.settle(at: start + time, prompts: prompts(shown)) { _ in queued }
        return draft.outgoing.map(\.id)
    }

    static func main() {
        inDoubt()
        ambiguous()
        twins()
        queues()
        takenBack()
        photos()
        print("MobileDraftChecks: all passed")
    }

    static func inDoubt() {
        expect(left(sent(), [("계속", -900), ("작업", -60)]) == ["a"], "An older page with the same words settles nothing")
        expect(left(sent(last: -1), [("계속", -1)]) == ["a"], "Nor the prompt that was the newest then")
        expect(left(sent(seen: 0), [("계속", 1)]).isEmpty, "The older pages dropped, the message there: delivered")
        expect(left(sent(last: -60), [("계속", -60), ("계속", 0)]).isEmpty, "One after it, times without fractions")
        var undated = sent()
        undated.settle(at: start + 5, prompts: [.init(text: "계속", at: nil)]) { _ in 0 }
        expect(undated.outgoing.count == 1, "One without a time tells nothing")
        expect(left(sent(), [("계속해", 1)]) == ["a"], "Other words")
        for state in [State.failed(.offline), .failed(.refused(nil))] {
            expect(left(sent("계속", state), [("계속", 1)]) == ["a"], "\(state): never sent, whatever came")
        }
    }

    static func ambiguous() {
        expect(left(sent(), [("작업", -60), ("계속", 100)], at: 900).isEmpty, "A turn can take the Mac a while")
        expect(left(sent(), [("작업", -60), ("계속", 600)], at: 900) == ["a"], "Written on the Mac long after")
        expect(left(sent(photos: 6), [("계속", 400)], at: 900).isEmpty, "Photos go up first")
        expect(left(sent("계속", .failed(.typed)), [("계속", 600)], at: 900).isEmpty, "In the Mac's box it can be sent any time")

        // To a queue: read whole and not there, so what comes later is another.
        var draft = sent(turn: false)
        draft.settle(at: start + 90, prompts: prompts([("작업", -60), ("다음", 30)])) { _ in 0 }
        expect(left(draft, [("작업", -60), ("다음", 30), ("계속", 600)], at: 900) == ["a"], "It wasn't on its way")
        expect(left(draft, [("작업", -60), ("다음", 30)], queued: 1, at: 900).isEmpty, "Waiting there it is")
        draft = sent(turn: false)
        draft.settle(at: start + 90, prompts: prompts([("다음", 30)])) { _ in 0 }
        expect(left(draft, [("계속", 20), ("다음", 30)], at: 900).isEmpty, "Found on an older page")
        expect(left(draft, [("다음", 30), ("계속", 600)], at: 900).isEmpty, "Not read back to when it was sent: that told nothing")
        expect(left(sent(turn: false), [("작업", -60), ("계속", 600)], at: 900).isEmpty, "The phone was away while it waited")
    }

    static func twins() {
        var draft = sent()
        send(&draft, "b", at: 60)
        expect(left(draft, [("계속", 61)], at: 70) == ["a"] || left(draft, [("계속", 61)], at: 70) == ["b"], "One prompt is one message's")
        expect(left(draft, [("계속", 1)], at: 70) == ["b"], "The first came, the second is still in doubt")
        expect(left(draft, [("계속", 1), ("계속", 61)], at: 70).isEmpty, "Both came")
        draft.settle(at: start + 70, prompts: prompts([("계속", 61)])) { _ in 0 }
        draft.settle(at: start + 73, prompts: prompts([("계속", 61)])) { _ in 0 }
        expect(draft.outgoing.count == 1, "Read again, it is still one message's")
        draft.settle(at: start + 76, prompts: prompts([("계속", 61), ("계속", 62)])) { _ in 0 }
        expect(draft.outgoing.isEmpty, "Its own came too")
    }

    static func queues() {
        expect(left(sent(turn: false, seen: 1), [], queued: 1) == ["a"], "One that waited before")
        expect(left(sent(turn: false, seen: 1), [("계속", 5)], queued: 0) == ["a"], "That one went in")
        expect(left(sent(turn: false, seen: 1), [("계속", 5)], queued: 1).isEmpty, "That one went in, this one waits")
        var draft = sent(turn: false)
        send(&draft, "b", turn: false, at: 3)
        draft.settle(at: start + 5, prompts: []) { _ in 1 }
        draft.settle(at: start + 8, prompts: prompts([("계속", 6)])) { _ in 0 }
        expect(draft.outgoing.map(\.id) == ["b"], "Seen waiting, then delivered: still one message's")
    }

    static func takenBack() {
        func editing() -> PromptDraft {
            var draft = PromptDraft(text: "쓰던 글")
            draft.edit("q", text: "대기")
            draft.takeBack("못 간 글", photos: pictures(2))
            return draft
        }
        var draft = editing()
        expect(draft.text == "대기" && draft.returning == ["못 간 글"] && draft.photos.count == 2, "The waiting one's new text stays its own")
        draft.endEditing()
        expect(draft.text == "쓰던 글\n못 간 글" && draft.photos.count == 2 && draft.returning.isEmpty, "The change dropped: both are back")
        draft = editing()
        draft.takeBack("둘째")
        draft.write("대기 고침")
        draft.editFailed("gone")
        expect(draft.text == "대기 고침\n못 간 글\n둘째" && draft.refusal == "gone" && draft.returning.isEmpty, "The change refused: nothing is lost")
        draft = PromptDraft(text: "쓰던 글")
        draft.takeBack("못 간 글")
        expect(draft.text == "쓰던 글\n못 간 글" && draft.returning.isEmpty, "With no change on, at once")

        let answer = PassedAnswer(source: .init(agent: .claude, title: "t"), answer: "답")
        draft = PromptDraft(text: "a")
        expect(!draft.holdsAnswer, "Room for an answer")
        draft.pass(answer)
        draft.edit("q", text: "대기")
        expect(draft.passed == nil && draft.holdsAnswer, "The box's own comes back after the change")
        draft = PromptDraft()
        draft.edit("q", text: "대기")
        draft.takeBack(PassedAnswer.message("못 간 글", answer.block))
        expect(draft.holdsAnswer, "One is on its way back")
        draft.endEditing()
        expect(draft.text == "못 간 글" && draft.passed?.answer == "답", "With its answer")
    }

    static func photos() {
        let here = pictures(4), old = pictures(4)
        var draft = PromptDraft(text: "새 글")
        draft.add(here)
        draft.takeBack("못 간 글", photos: old)
        expect(draft.photos == here + old && draft.photosOver == 2, "All stay, and how many are too many is told")
        draft.removePhoto(here[0].id)
        draft.removePhoto(old[3].id)
        expect(draft.photosOver == 0 && draft.photos.count == MobilePhoto.most, "The person says which go")
        expect(draft.text == "새 글\n못 간 글", "The words are untouched")
    }
}
