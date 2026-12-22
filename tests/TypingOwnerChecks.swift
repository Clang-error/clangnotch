import Foundation

@main
struct TypingOwnerChecks {
    static func main() {
        var owner = TypingOwner()
        let search = UUID(), arguments = UUID()
        owner.claim(search)
        owner.claim(arguments)
        precondition(!owner.release(search), "The field left behind doesn't take the keyboard from the new one")
        precondition(owner.release(arguments), "The field that has it gives it back")
        precondition(!owner.release(arguments), "Given back once")
        owner.claim(search)
        precondition(owner.release(search), "A field that comes back can take it again")
        print("TypingOwnerChecks: all passed")
    }
}
