import AppKit
import CoreText

// CoreText grid renderer and keyboard front end for a TerminalSession.
// Draws styled cells (scrollback above the live grid when scrolled back), a
// block cursor, and an exit/failure banner. Key events route through
// TerminalInputEncoder into the session. PTY-driven redraws are coalesced to
// roughly 60 fps with a dirty flag checked by a main-queue timer that only
// runs while a session is attached and the view's window is actually on
// screen. Mouse selection and copy live in TerminalViewSelection.swift;
// input-method composition lives in TerminalViewTextInput.swift.

final class TerminalView: NSView {
    private static let defaultFontSize: CGFloat = 12
    private static let minimumRows = 2
    private static let minimumColumns = 10
    private static let redrawInterval: DispatchTimeInterval = .milliseconds(16)
    /// Minimum gap between AX value-changed announcements while output streams.
    private static let accessibilityPostInterval: TimeInterval = 1.0
    private static let faintAlpha: CGFloat = 0.6
    private static let bannerFontSize: CGFloat = 11
    private static let bannerHeight: CGFloat = 18
    private static let bannerTextInset: CGFloat = 6

    // MARK: - Cell metrics

    /// Font-derived geometry, recomputed when fontSize changes. Cell width is
    /// the advance of "M"; one extra point of height keeps descenders and
    /// underlines from clipping against the next row.
    struct CellMetrics {
        let font: NSFont
        let boldFont: NSFont
        let italicFont: NSFont
        let boldItalicFont: NSFont
        let cellWidth: CGFloat
        let cellHeight: CGFloat
        let ascent: CGFloat
        /// The font's natural glyph advance before rounding the cell to whole
        /// pixels. The gap between this and cellWidth is applied as per-glyph
        /// kerning so text lands on the same integer grid as the cursor and
        /// backgrounds instead of drifting right across the row.
        let kern: CGFloat

        init(fontSize: CGFloat) {
            font = .monospacedSystemFont(ofSize: fontSize, weight: .regular)
            boldFont = .monospacedSystemFont(ofSize: fontSize, weight: .bold)
            italicFont = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
            boldItalicFont = NSFontManager.shared.convert(boldFont, toHaveTrait: .italicFontMask)
            let probe = CTLineCreateWithAttributedString(
                NSAttributedString(string: "M", attributes: [.font: font])
            )
            var probeAscent: CGFloat = 0
            var probeDescent: CGFloat = 0
            var probeLeading: CGFloat = 0
            let advance = CTLineGetTypographicBounds(probe, &probeAscent, &probeDescent, &probeLeading)
            cellWidth = ceil(CGFloat(advance))
            cellHeight = ceil(probeAscent + probeDescent + probeLeading) + 1
            ascent = probeAscent
            kern = cellWidth - CGFloat(advance)
        }

        func font(for style: CellStyle) -> NSFont {
            switch (style.bold, style.italic) {
            case (true, true): boldItalicFont
            case (true, false): boldFont
            case (false, true): italicFont
            case (false, false): font
            }
        }
    }

    // MARK: - State

    var session: TerminalSession? {
        didSet {
            guard session !== oldValue else { return }
            // Only onScreenUpdate belongs to the view; onStatusChange is owned
            // by TerminalPanelController, so the view must never touch it.
            oldValue?.onScreenUpdate = nil
            viewportAnchor = nil
            anchoredScreenGeneration = session?.screenGeneration ?? 0
            clearSelection()
            discardMarkedText()
            // Grid de-duplication is per attached session. Reset it so the new
            // session receives this view's real geometry exactly once.
            lastPushedGrid = (rows: 0, columns: 0)
            hookSessionCallbacks()
            updateRedrawTimer()
            pushGridSizeToSession()
            needsDisplay = true
            NSAccessibility.post(element: self, notification: .valueChanged)
        }
    }

    var fontSize: CGFloat = TerminalView.defaultFontSize {
        didSet {
            guard fontSize != oldValue else { return }
            metrics = CellMetrics(fontSize: fontSize)
            pushGridSizeToSession()
            needsDisplay = true
        }
    }

    private(set) var metrics = CellMetrics(fontSize: TerminalView.defaultFontSize)

    /// Absolute line pinned to the top row while the user is scrolled back;
    /// nil means the view follows live output at the bottom.
    private var viewportAnchor: Int?

    /// The screen generation the current anchors belong to. See
    /// `dropAnchorsIfScreenReplaced()`.
    private var anchoredScreenGeneration = 0

    /// Lines scrolled up into the scrollback; 0 means the live grid.
    ///
    /// Derived from `viewportAnchor` rather than stored. A stored offset counts
    /// from the bottom, so each new line of output slid whatever the user had
    /// scrolled back to read one row further up until it left the view; pinning
    /// the top line instead keeps it still while output streams underneath.
    var scrollbackOffset: Int {
        // The alternate screen owns its whole viewport and has no scrollback to
        // show; wheel events there are translated into arrow keys instead, so a
        // non-zero offset would paint scrollback over the TUI with no way to
        // scroll back out.
        guard let viewportAnchor, let screen = session?.screen,
              !screen.usingAlternateScreen else { return 0 }
        return TerminalViewport.offset(
            forAnchor: viewportAnchor,
            scrollbackBase: screen.scrollbackBase,
            scrollbackCount: screen.scrollbackCount
        )
    }

    // Selection anchors use absolute line numbers so trimming scrollback does
    // not move them onto unrelated text; the companion file handles the mouse.
    var selectionAnchor: TerminalSelectionPoint?
    var selectionHead: TerminalSelectionPoint?
    var hasActiveSelection = false

    /// Uncommitted input-method text, drawn over the cursor and managed by
    /// the NSTextInputClient methods in TerminalViewTextInput.swift.
    var markedText = TerminalMarkedText()
    /// The event interpretKeyEvents is processing, so a key the input method
    /// hands back through doCommand(by:) keeps its terminal encoding.
    private var interpretingKeyEvent: NSEvent?
    /// Array key bindings (^O, Option-Up) call doCommand(by:) once per
    /// selector; the handed-back key is still sent only once.
    private var interpretedKeyWasHandedBack = false

    private var screenDirty = false
    private var redrawTimer: DispatchSourceTimer?
    private var lastAccessibilityPost = Date.distantPast
    private var windowVisibilityObserver: NSObjectProtocol?
    private var scrollAccumulator: CGFloat = 0
    private var lastPushedGrid = (rows: 0, columns: 0)
    /// The popover's custom resize grip does not participate in AppKit's window
    /// live-resize lifecycle, so it explicitly defers grid/PTY updates here.
    private var isDeferringGridResize = false

    // MARK: - Lifecycle

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        // Redraw the terminal contents during a live resize instead of letting
        // the layer stretch or drop its cached bitmap — otherwise the text
        // blanks while the window is being resized.
        layerContentsRedrawPolicy = .duringViewResize
        setAccessibilityElement(true)
        setAccessibilityRole(.textArea)
        setAccessibilityLabel("FinderPath Terminal")
        setAccessibilityHelp("Interactive terminal. Type commands or select text to copy it.")
    }

    required init?(coder: NSCoder) {
        nil
    }

    deinit {
        redrawTimer?.cancel()
        if let windowVisibilityObserver {
            NotificationCenter.default.removeObserver(windowVisibilityObserver)
        }
    }

    override var wantsUpdateLayer: Bool { false }
    override var isFlipped: Bool { true }

    func focusTerminal() {
        window?.makeFirstResponder(self)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observeWindowVisibility()
        updateRedrawTimer()
        pushGridSizeToSession()
    }

    private func hookSessionCallbacks() {
        // The view claims only onScreenUpdate. onStatusChange belongs to
        // TerminalPanelController, which repaints the view on status changes;
        // taking it here would clobber the controller's exit/Restart handling.
        session?.onScreenUpdate = { [weak self] in
            guard let self else { return }
            // Restarts, resets, and buffer switches notify before any redraw,
            // so anchors from the old screen cannot select unrelated text.
            self.dropAnchorsIfScreenReplaced()
            self.screenDirty = true
            // A view can attach before its window is shown, and AppKit does
            // not always deliver a later occlusion notification to arm the
            // timer. Output is another authoritative chance to observe the
            // now-visible window, so its first frame cannot stay stale.
            self.updateRedrawTimer()
        }
    }

    /// The coalescing timer runs only while a session is attached and the
    /// view's window is actually on screen; it flushes the dirty flag into
    /// needsDisplay.
    ///
    /// The gate used to be `window != nil`, which never went false: hiding the
    /// panel calls orderOut, and that leaves the view in its window. So once a
    /// terminal had been opened, this timer woke the main thread ~62 times a
    /// second for the rest of the app's life. In a menu-bar app expected to sit
    /// idle all day that measured as ~3% of a CPU core, indefinitely.
    func updateRedrawTimer() {
        let shouldRun = session != nil && isWindowOnScreen
        if shouldRun && redrawTimer == nil {
            let timer = DispatchSource.makeTimerSource(queue: .main)
            timer.schedule(deadline: .now() + Self.redrawInterval, repeating: Self.redrawInterval)
            timer.setEventHandler { [weak self] in
                guard let self, self.screenDirty else { return }
                self.screenDirty = false
                self.needsDisplay = true
                self.postAccessibilityValueChangeIfDue()
            }
            timer.resume()
            redrawTimer = timer
            // Output may have arrived while the timer was stopped.
            needsDisplay = true
        } else if !shouldRun, let timer = redrawTimer {
            timer.cancel()
            redrawTimer = nil
        }
    }

    private var isWindowOnScreen: Bool {
        guard let window else { return false }
        return window.isVisible && window.occlusionState.contains(.visible)
    }

    /// VoiceOver re-reads the whole terminal on every value change, and
    /// accessibilityValue() returns the entire visible screen. Posting this at
    /// the 60 Hz redraw rate made streaming output unusable with VoiceOver on,
    /// so announcements are throttled to a readable cadence.
    private func postAccessibilityValueChangeIfDue() {
        let now = Date()
        guard now.timeIntervalSince(lastAccessibilityPost) >= Self.accessibilityPostInterval else {
            return
        }
        lastAccessibilityPost = now
        NSAccessibility.post(element: self, notification: .valueChanged)
    }

    /// Re-evaluates the render gate when the hosting window is shown, hidden,
    /// or fully covered by another window.
    private func observeWindowVisibility() {
        if let windowVisibilityObserver {
            NotificationCenter.default.removeObserver(windowVisibilityObserver)
            self.windowVisibilityObserver = nil
        }
        guard let window else { return }
        windowVisibilityObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateRedrawTimer() }
        }
    }

    // MARK: - Sizing

    override func layout() {
        super.layout()
        pushGridSizeToSession()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        pushGridSizeToSession()
        // The redraw pipeline only reacts to PTY output, so a resize with no new
        // output would otherwise leave the view blank at its new size.
        needsDisplay = true
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        // Reconcile to the final grid once. If the pixel size changed without
        // crossing a row/column boundary, do not send a no-op SIGWINCH that
        // makes interactive shells redraw their prompt for no reason.
        pushGridSizeToSession()
        needsDisplay = true
    }

    /// Called by the popover resize grip. Keeping the existing terminal grid
    /// visible during the drag avoids repeatedly clearing alternate-screen apps.
    func beginInteractiveResize() {
        isDeferringGridResize = true
    }

    /// Sends one final size after the custom popover drag completes. Unlike a
    /// forced session attach, an unchanged grid does not need another SIGWINCH.
    func endInteractiveResize() {
        guard isDeferringGridResize else { return }
        isDeferringGridResize = false
        pushGridSizeToSession()
        needsDisplay = true
    }

    private func gridSize() -> (rows: Int, columns: Int)? {
        // During panel/popover reparenting AppKit temporarily lays the view out
        // at zero size. Do not turn that transient geometry into a real 2x10
        // terminal resize; the shell would redraw at the bogus width and leave
        // stale prompt/history cells behind when the final size arrives.
        guard bounds.width >= metrics.cellWidth * CGFloat(Self.minimumColumns),
              bounds.height >= metrics.cellHeight * CGFloat(Self.minimumRows) else {
            return nil
        }
        let rows = max(Int(bounds.height / metrics.cellHeight), Self.minimumRows)
        let columns = max(Int(bounds.width / metrics.cellWidth), Self.minimumColumns)
        return (rows, columns)
    }

    private func pushGridSizeToSession() {
        guard let session else { return }
        // Debounce during a live drag: resizing the grid/PTY on every
        // intermediate frame floods the child with SIGWINCH and, for a
        // full-screen (alternate-screen) app, reblanks the buffer each frame so
        // the view stays empty for the whole drag ("resizing loses all text").
        // The view keeps redrawing the existing grid during the drag;
        // viewDidEndLiveResize reconciles to the final cell grid once.
        if inLiveResize || isDeferringGridResize { return }
        guard let size = gridSize() else { return }
        guard size != lastPushedGrid else { return }
        lastPushedGrid = size
        session.resize(rows: size.rows, columns: size.columns)
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        bounds.fill()

        guard let session, let context = NSGraphicsContext.current?.cgContext else { return }
        let screen = session.screen
        let offset = min(scrollbackOffset, screen.scrollbackCount)

        for displayRow in 0..<screen.rows {
            let rowTop = CGFloat(displayRow) * metrics.cellHeight
            guard rowTop < bounds.height else { break }
            let contentLine = screen.scrollbackCount - offset + displayRow
            let rowCells = cells(forContentLine: contentLine, screen: screen)
            drawRowBackgrounds(rowCells, contentLine: contentLine, rowTop: rowTop)
            drawRowText(rowCells, rowTop: rowTop, context: context)
        }

        drawCursorIfNeeded(screen: screen, offset: offset, context: context)
        drawMarkedTextIfNeeded(screen: screen, offset: offset, context: context)
        drawStatusBannerIfNeeded(status: session.status)
    }

    override func accessibilityValue() -> Any? {
        guard let session else { return "" }
        let screen = session.screen
        let offset = min(scrollbackOffset, screen.scrollbackCount)
        let rows = (0..<screen.rows).map { displayRow in
            let contentLine = screen.scrollbackCount - offset + displayRow
            let continues = screen.isLineWrapped(contentLine: contentLine)
            let text = TerminalRowText.string(
                from: cells(forContentLine: contentLine, screen: screen),
                trimmingTrailingSpaces: !continues
            )
            return TerminalTextJoiner.Row(
                text: text,
                continuesToNextRow: continues
            )
        }
        return TerminalTextJoiner.join(rows)
    }

    /// Cells for a content line: scrollback lines are padded or truncated to
    /// the current column count so old, differently sized lines render sanely.
    func cells(forContentLine line: Int, screen: TerminalScreen) -> [TerminalCell] {
        if line < screen.scrollbackCount {
            var lineCells = screen.scrollbackLine(line)
            if lineCells.count < screen.columns {
                lineCells += Array(repeating: .blank, count: screen.columns - lineCells.count)
            } else if lineCells.count > screen.columns {
                lineCells = Array(lineCells.prefix(screen.columns))
            }
            return lineCells
        }
        let row = line - screen.scrollbackCount
        return (0..<screen.columns).map { screen.cell(atRow: row, column: $0) }
    }

    /// Background fills happen before any text so glyph antialiasing blends
    /// against the correct color. Equal-colored runs collapse into one rect.
    private func drawRowBackgrounds(_ rowCells: [TerminalCell], contentLine: Int, rowTop: CGFloat) {
        var column = 0
        while column < rowCells.count {
            guard let fill = backgroundColor(
                for: rowCells[column].style,
                selected: isSelected(contentLine: contentLine, column: column, rowCells: rowCells)
            ) else {
                column += 1
                continue
            }
            var runEnd = column + 1
            while runEnd < rowCells.count,
                  backgroundColor(
                      for: rowCells[runEnd].style,
                      selected: isSelected(contentLine: contentLine, column: runEnd, rowCells: rowCells)
                  ) == fill {
                runEnd += 1
            }
            fill.setFill()
            NSRect(
                x: CGFloat(column) * metrics.cellWidth,
                y: rowTop,
                width: CGFloat(runEnd - column) * metrics.cellWidth,
                height: metrics.cellHeight
            ).fill()
            column = runEnd
        }
    }

    private func backgroundColor(for style: CellStyle, selected: Bool) -> NSColor? {
        if selected { return .selectedTextBackgroundColor }
        let source = style.inverse ? style.foreground : style.background
        if source == .defaultBackground { return nil }
        return TerminalPalette.color(source)
    }

    private func drawRowText(_ rowCells: [TerminalCell], rowTop: CGFloat, context: CGContext) {
        // Draw each same-style run at its exact grid column so glyph advances
        // can never accumulate drift across a long or multi-color line (e.g. a
        // recalled command or a syntax-highlighted prompt). Kerning keeps
        // glyphs on the grid within a run; the per-run origin resets it between.
        var column = 0
        while column < rowCells.count {
            if rowCells[column].isContinuation {
                column += 1
                continue
            }
            let style = rowCells[column].style
            let startColumn = column
            var text = String(rowCells[column].character)
            var next = column + 1
            while next < rowCells.count,
                  !rowCells[next].isContinuation,
                  rowCells[next].style == style {
                text.append(rowCells[next].character)
                next += 1
            }
            let run = NSAttributedString(string: text, attributes: textAttributes(for: style))
            // Concealed (SGR 8) runs keep their background but draw no glyphs.
            if !style.concealed {
                drawLine(run, atX: CGFloat(startColumn) * metrics.cellWidth, rowTop: rowTop, context: context)
            }
            column = next
        }
    }

    /// CTLineDraw in a flipped view needs a mirrored text matrix; the text
    /// position is the baseline measured from the row's top edge.
    func drawLine(_ attributed: NSAttributedString, atX x: CGFloat, rowTop: CGFloat, context: CGContext) {
        let line = CTLineCreateWithAttributedString(attributed)
        context.saveGState()
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.textPosition = CGPoint(x: x, y: rowTop + metrics.ascent)
        CTLineDraw(line, context)
        context.restoreGState()
    }

    /// CoreText ignores AppKit's color/underline attribute keys, so the
    /// CT-prefixed keys carry the resolved style into CTLineDraw.
    private func textAttributes(for style: CellStyle) -> [NSAttributedString.Key: Any] {
        var foreground = TerminalPalette.color(style.inverse ? style.background : style.foreground)
        if style.faint {
            foreground = foreground.withAlphaComponent(Self.faintAlpha)
        }
        var attributes: [NSAttributedString.Key: Any] = [
            .font: metrics.font(for: style),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): foreground.cgColor,
            // Pin every glyph to the integer cell grid so text stays aligned
            // with the cursor and backgrounds across the whole row.
            NSAttributedString.Key(kCTKernAttributeName as String): metrics.kern,
        ]
        if style.underline {
            attributes[NSAttributedString.Key(kCTUnderlineStyleAttributeName as String)] =
                CTUnderlineStyle.single.rawValue
        }
        return attributes
    }

    /// Block cursor: the cell inverted (textColor fill, glyph redrawn in the
    /// background color). Hidden while scrolled back or unfocused so stale
    /// cursors never mislead, and while composing, where the marked text
    /// overlay draws its own caret.
    private func drawCursorIfNeeded(screen: TerminalScreen, offset: Int, context: CGContext) {
        guard offset == 0, screen.cursorVisible, !markedText.isActive,
              window?.firstResponder === self else { return }
        let rect = cursorCellRect(screen: screen)
        NSColor.textColor.setFill()
        rect.fill()

        let cell = screen.cell(atRow: screen.cursorRow, column: screen.cursorColumn)
        guard !cell.style.concealed else { return }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: metrics.font(for: cell.style),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String):
                NSColor.textBackgroundColor.cgColor,
        ]
        let glyph = NSAttributedString(string: String(cell.character), attributes: attributes)
        drawLine(glyph, atX: rect.minX, rowTop: rect.minY, context: context)
    }

    /// The live grid's cursor cell in view coordinates.
    func cursorCellRect(screen: TerminalScreen) -> NSRect {
        NSRect(
            x: CGFloat(screen.cursorColumn) * metrics.cellWidth,
            y: CGFloat(screen.cursorRow) * metrics.cellHeight,
            width: metrics.cellWidth,
            height: metrics.cellHeight
        )
    }

    private func drawStatusBannerIfNeeded(status: TerminalSession.Status) {
        let message: String
        switch status {
        case .exited(let code):
            message = "process exited (code \(code)) - press Restart in the toolbar"
        case .failed(let failure):
            message = failure
        case .starting:
            message = "checking working folder…"
        case .notStarted, .running:
            return
        }

        let barRect = NSRect(
            x: 0,
            y: bounds.height - Self.bannerHeight,
            width: bounds.width,
            height: Self.bannerHeight
        )
        NSColor.secondaryLabelColor.setFill()
        barRect.fill()

        let text = NSAttributedString(string: message, attributes: [
            .font: NSFont.systemFont(ofSize: Self.bannerFontSize),
            .foregroundColor: NSColor.textBackgroundColor,
        ])
        let textSize = text.size()
        text.draw(at: NSPoint(
            x: Self.bannerTextInset,
            y: barRect.minY + (Self.bannerHeight - textSize.height) / 2
        ))
    }

    // MARK: - Scrollback

    override func scrollWheel(with event: NSEvent) {
        guard let session else { return }
        if event.hasPreciseScrollingDeltas {
            scrollAccumulator += event.scrollingDeltaY / metrics.cellHeight
        } else {
            scrollAccumulator += event.scrollingDeltaY
        }
        let wholeLines = Int(scrollAccumulator.rounded(.towardZero))
        guard wholeLines != 0 else { return }
        scrollAccumulator -= CGFloat(wholeLines)

        // Alternate-screen apps (agent TUIs, pagers) have no scrollback to
        // offset into; forward the wheel as arrow keys so they scroll their
        // own viewport, matching Terminal.app's alternateScroll behavior.
        if session.screen.usingAlternateScreen {
            if let presses = TerminalInputEncoder.alternateScrollKeyPresses(wheelLines: wholeLines) {
                for _ in 0..<presses.count {
                    session.send(special: presses.key)
                }
            }
            return
        }

        let screen = session.screen
        let current = scrollbackOffset
        let updated = min(max(current + wholeLines, 0), screen.scrollbackCount)
        guard updated != current else { return }
        // Re-pin to whatever line the new offset lands on, so subsequent output
        // moves the offset instead of the text under the reader.
        viewportAnchor = updated == 0
            ? nil
            : TerminalViewport.anchor(
                forOffset: updated,
                scrollbackBase: screen.scrollbackBase,
                scrollbackCount: screen.scrollbackCount
            )
        needsDisplay = true
    }

    /// Discards anchors after a restart, reset, or primary/alternate switch.
    /// These reuse the session object, so `session` didSet cannot retire a
    /// selection or viewport that now names unrelated text in another buffer.
    private func dropAnchorsIfScreenReplaced() {
        guard let session, session.screenGeneration != anchoredScreenGeneration else { return }
        anchoredScreenGeneration = session.screenGeneration
        viewportAnchor = nil
        clearSelection()
        discardMarkedText()
    }

    func snapToLiveGrid() {
        guard viewportAnchor != nil else { return }
        viewportAnchor = nil
        needsDisplay = true
    }

    // MARK: - Keyboard

    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        needsDisplay = true // cursor is drawn only while focused
        return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        needsDisplay = true
        return super.resignFirstResponder()
    }

    /// Keys with a terminal encoding (Return, arrows, Control and Meta
    /// combinations) are sent directly. Plain text and dead keys go through
    /// the input method so accents, CJK composition, the emoji picker, and
    /// dictation work; while a composition is open it receives every key.
    override func keyDown(with event: NSEvent) {
        guard session != nil else {
            super.keyDown(with: event)
            return
        }
        let route = TerminalInputEncoder.route(
            Self.keyPress(for: event),
            optionAsMeta: FinderPathPreferences.terminalOptionAsMeta,
            isComposing: markedText.isActive
        )
        perform(route, for: event)
    }

    /// The input method hands back keys it does not compose, such as Return
    /// after a dead key or an arrow. Each keeps exactly the encoding it has
    /// without an input method, so no key is swallowed.
    override func doCommand(by selector: Selector) {
        guard let event = interpretingKeyEvent else {
            NSSound.beep()
            return
        }
        guard !interpretedKeyWasHandedBack else { return }
        interpretedKeyWasHandedBack = true
        let route = TerminalInputEncoder.directRoute(
            Self.keyPress(for: event),
            optionAsMeta: FinderPathPreferences.terminalOptionAsMeta
        )
        perform(route, for: event)
    }

    private func perform(_ route: TerminalInputEncoder.KeyRoute, for event: NSEvent) {
        // Typing while scrolled back always snaps to the live grid.
        if route != .commandShortcut {
            snapToLiveGrid()
        }
        switch route {
        case .inputMethod:
            let outerEvent = interpretingKeyEvent
            let outerHandedBack = interpretedKeyWasHandedBack
            interpretingKeyEvent = event
            interpretedKeyWasHandedBack = false
            defer {
                interpretingKeyEvent = outerEvent
                interpretedKeyWasHandedBack = outerHandedBack
            }
            interpretKeyEvents([event])
        case .commandShortcut:
            performCommandShortcut(event)
        case .special(let key, let modifiers):
            session?.send(special: key, modifiers: modifiers)
        case .bytes(let bytes):
            session?.send(bytes: bytes)
        case .text(let text, let meta):
            session?.send(text: text, meta: meta)
        case .unhandled:
            super.keyDown(with: event)
        }
    }

    private func performCommandShortcut(_ event: NSEvent) {
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "a":
            selectAll(nil)
        case "c":
            copySelection()
        case "v":
            snapToLiveGrid()
            pasteFromGeneralPasteboard()
        default:
            super.keyDown(with: event)
        }
    }

    private static func keyPress(for event: NSEvent) -> TerminalInputEncoder.KeyPress {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        return TerminalInputEncoder.KeyPress(
            specialKey: TerminalInputEncoder.specialKey(forKeyCode: event.keyCode),
            characters: event.characters,
            charactersIgnoringModifiers: event.charactersIgnoringModifiers,
            shift: modifiers.contains(.shift),
            option: modifiers.contains(.option),
            control: modifiers.contains(.control),
            command: modifiers.contains(.command),
            isRepeat: event.isARepeat
        )
    }

    private func pasteFromGeneralPasteboard() {
        guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else { return }
        session?.paste(text)
    }
}

// MARK: - Color palette

/// Maps TerminalColor to concrete NSColors: system dynamic colors for the
/// defaults (so light and dark mode both work), the standard xterm table for
/// ANSI 0-15, the 6x6x6 cube plus grayscale ramp for 16-255, and sRGB for
/// truecolor.
private enum TerminalPalette {
    static func color(_ terminalColor: TerminalColor) -> NSColor {
        switch terminalColor {
        case .defaultForeground:
            return .textColor
        case .defaultBackground:
            return .textBackgroundColor
        case .ansi(let index):
            return ansiTable[Int(min(index, 15))]
        case .palette(let index):
            return extendedColor(index)
        case .rgb(let red, let green, let blue):
            return srgb(Int(red), Int(green), Int(blue))
        }
    }

    private static func extendedColor(_ index: UInt8) -> NSColor {
        if index < 16 {
            return ansiTable[Int(index)]
        }
        if index >= 232 {
            let level = 8 + 10 * (Int(index) - 232)
            return srgb(level, level, level)
        }
        let cubeIndex = Int(index) - 16
        return srgb(
            cubeSteps[cubeIndex / 36],
            cubeSteps[(cubeIndex / 6) % 6],
            cubeSteps[cubeIndex % 6]
        )
    }

    /// xterm's color cube component values for levels 0-5.
    private static let cubeSteps = [0, 95, 135, 175, 215, 255]

    /// Standard xterm colors 0-7 and bright variants 8-15.
    private static let ansiTable: [NSColor] = [
        srgb(0, 0, 0), srgb(205, 0, 0), srgb(0, 205, 0), srgb(205, 205, 0),
        srgb(0, 0, 238), srgb(205, 0, 205), srgb(0, 205, 205), srgb(229, 229, 229),
        srgb(127, 127, 127), srgb(255, 0, 0), srgb(0, 255, 0), srgb(255, 255, 0),
        srgb(92, 92, 255), srgb(255, 0, 255), srgb(0, 255, 255), srgb(255, 255, 255),
    ]

    private static func srgb(_ red: Int, _ green: Int, _ blue: Int) -> NSColor {
        NSColor(
            srgbRed: CGFloat(red) / 255,
            green: CGFloat(green) / 255,
            blue: CGFloat(blue) / 255,
            alpha: 1
        )
    }
}
