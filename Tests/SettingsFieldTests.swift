import AppKit
import SwiftUI

private final class ScrollbackModel: ObservableObject {
    @Published var limit = 2000
}

private struct EditorFixture: View {
    @ObservedObject var model: ScrollbackModel
    @State private var other = ""

    var body: some View {
        VStack {
            ScrollbackField(limit: $model.limit)
            TextField("Other field", text: $other)
        }
    }
}

@main
struct SettingsFieldTests {
    @MainActor static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let model = ScrollbackModel()
        let host = NSHostingController(rootView: EditorFixture(model: model))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 180),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentViewController = host

        func updateLayout() {
            host.view.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.08))
        }
        func textFields(in view: NSView) -> [NSTextField] {
            if let field = view as? NSTextField { return [field] }
            return view.subviews.flatMap(textFields)
        }

        updateLayout()
        let fields = textFields(in: host.view)
        guard let lines = fields.first(where: { $0.placeholderString == "Lines" }),
              let other = fields.first(where: { $0.placeholderString == "Other field" }) else {
            fatalError("Scrollback input or focus destination is missing")
        }

        // Exercise each keystroke. Assigning the whole string would miss
        // a binding that clamps the first digit while typing a valid number.
        func edit(_ input: String, expected: Int, moveFocus: Bool) {
            guard window.makeFirstResponder(lines), let editor = lines.currentEditor() as? NSTextView else {
                fatalError("Could not edit the scrollback limit")
            }
            updateLayout()
            editor.setSelectedRange(NSRange(location: 0, length: (editor.string as NSString).length))
            for character in input {
                editor.insertText(String(character), replacementRange: editor.selectedRange())
                updateLayout()
            }
            precondition(editor.string == input, "Typing \(input) replaced part of the draft")
            if moveFocus {
                precondition(window.makeFirstResponder(other))
            } else {
                editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            }
            updateLayout()
            precondition(model.limit == expected && lines.stringValue == String(expected),
                         "Committing \(input) left \(model.limit) stored and \(lines.stringValue) displayed")
        }

        edit("235", expected: 235, moveFocus: true)
        edit("45", expected: 100, moveFocus: false)
        edit("32000", expected: 20_000, moveFocus: true)
        edit("hello", expected: 20_000, moveFocus: false)
        edit(2300.formatted(), expected: 2300, moveFocus: true)
        edit("100oops", expected: 2300, moveFocus: false)
        edit("235.8", expected: 2300, moveFocus: true)
        precondition(!window.isVisible)
        print("SettingsFieldTests passed (7 native editor scenarios)")
    }
}
