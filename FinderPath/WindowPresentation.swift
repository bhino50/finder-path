import AppKit

@MainActor
enum WindowPresentation {
    static func present(_ controller: NSWindowController) {
        guard let window = controller.window else { return }

        if let screen = activeScreen(),
           !(window.isVisible && window.screen == screen && screen.visibleFrame.contains(window.frame)) {
            let frame = presentationFrame(for: window.frame, on: screen.visibleFrame,
                                          resizable: window.styleMask.contains(.resizable))
            window.setFrame(frame, display: false)
        }

        controller.showWindow(nil)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    /// A window enlarged on another display should fit when reopened on a
    /// laptop. Keep the title bar reachable even for a fixed-size window.
    static func presentationFrame(for frame: NSRect, on visible: NSRect, resizable: Bool) -> NSRect {
        let width = resizable ? min(frame.width, visible.width) : frame.width
        let height = resizable ? min(frame.height, visible.height) : frame.height
        return NSRect(x: max(visible.minX, visible.midX - width / 2),
                      y: min(visible.maxY - height, visible.midY - height / 2),
                      width: width, height: height)
    }

    private static func activeScreen() -> NSScreen? {
        let mouseLocation = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }
}
