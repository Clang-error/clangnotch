import AppKit
import SwiftUI

@main
struct NotchTabSwipeChecks {
    /// What is under the middle of `content` in a window that is never shown.
    @MainActor static func middle(of content: some View) -> NSView? {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 60), styleMask: .borderless,
                              backing: .buffered, defer: false)
        let host = NSHostingView(rootView: content.frame(width: 200, height: 60))
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        return host.hitTest(NSPoint(x: 100, y: 30))
    }

    static func chips(_ count: Int) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 5) {
                ForEach(0..<count, id: \.self) { Text("folder \($0)").frame(width: 60, height: 40) }
            }
        }
    }

    @MainActor static func main() {
        precondition(NotchTabSwipe.scrollsSideways(middle(of: chips(20))), "chips past the edge keep the swipe")
        precondition(!NotchTabSwipe.scrollsSideways(middle(of: chips(2))), "chips that fit leave it to the tabs")
        precondition(!NotchTabSwipe.scrollsSideways(middle(of: ScrollView(.vertical) {
            VStack { ForEach(0..<20, id: \.self) { Text("row \($0)") } }
        })), "a list scrolling up and down leaves it to the tabs")
        precondition(!NotchTabSwipe.scrollsSideways(nil), "nothing under the pointer")
        print("PASS: a sideways swipe over a scroller with more to show is the scroller's")
    }
}
