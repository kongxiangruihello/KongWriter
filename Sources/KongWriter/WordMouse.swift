import AppKit
import NaturalLanguage

@MainActor
final class WordMouse {
    enum Mode { case line, word, paragraph, transfer }
    let mode: Mode
    let origin: NSPoint
    let anchor: NSRange
    var dragged = false
    var scrolling: Task<Void, Never>?
    let indicator = NSView()
    init(_ mode: Mode, origin: NSPoint, anchor: NSRange) {
        self.mode = mode
        self.origin = origin
        self.anchor = anchor
    }
}

extension WordBodyTextView {
    func wordSpan(at index: Int) -> NSRange {
        let source = string as NSString
        guard source.length > 0 else { return NSRange(location: 0, length: 0) }
        let at = min(max(0, index), source.length - 1)
        let glyph = source.rangeOfComposedCharacterSequence(at: at)
        let paragraph = source.paragraphRange(for: glyph)
        let line = source.substring(with: paragraph)
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = line
        let position = String.Index(utf16Offset: glyph.location - paragraph.location, in: line)
        let token = tokenizer.tokenRange(at: position)
        guard token.contains(position) else { return glyph }
        let local = NSRange(token, in: line)
        return NSRange(location: paragraph.location + local.location, length: local.length)
    }

    // Use the actual TextKit 2 line, including soft wraps. A paragraph can
    // contain several hundred lines and span multiple sheets.
    func visualLine(at index: Int) -> NSRange {
        let length = textStorage?.length ?? 0
        guard length > 0 else { return NSRange(location: 0, length: 0) }
        let at = min(max(0, index), length - 1)
        if let manager = textLayoutManager,
           let location = manager.location(manager.documentRange.location, offsetBy: at),
           let fragment = manager.textLayoutFragment(for: location),
           let elementRange = fragment.textElement?.elementRange {
            let base = manager.offset(from: manager.documentRange.location, to: elementRange.location)
            for line in fragment.textLineFragments {
                let local = line.characterRange
                let range = NSRange(location: base + local.location, length: local.length)
                if NSLocationInRange(at, range) {
                    return NSIntersectionRange(range, NSRange(location: 0, length: length))
                }
            }
        }
        return (string as NSString).lineRange(for: NSRange(location: at, length: 0))
    }

    private func span(_ mode: WordMouse.Mode, at point: NSPoint) -> NSRange {
        let source = string as NSString
        let index = min(source.length, characterIndexForInsertion(at: point))
        switch mode {
        case .line: return visualLine(at: index)
        case .paragraph: return source.paragraphRange(for: NSRange(location: index, length: 0))
        case .word:
            let glyph = window.map { characterIndex(for: $0.convertPoint(toScreen: convert(point, to: nil))) }
            return wordSpan(at: glyph.flatMap { $0 < source.length ? $0 : nil } ?? index)
        case .transfer: return NSRange(location: index, length: 0)
        }
    }

    func beginSelection(_ event: NSEvent) -> Bool {
        guard isEditable, !hasMarkedText(), let window, (textStorage?.length ?? 0) > 0,
              event.modifierFlags.intersection([.command, .control, .shift]).isEmpty else { return false }
        let point = convert(event.locationInWindow, from: nil)
        let x = textContainerOrigin.x
        let mode: WordMouse.Mode
        if point.x < x && point.x >= (paper?.sheetOrigin(bounds.width) ?? 0) {
            if let paper {
                let y = (point.y - paper.gap).truncatingRemainder(dividingBy: paper.stride)
                guard y >= paper.top && y < paper.height - paper.bottom else { return false }
            }
            mode = event.clickCount > 1 ? .paragraph : .line
        } else if event.clickCount >= 3 {
            mode = .paragraph
        } else if event.clickCount == 2 {
            mode = .word
        } else {
            let selected = selectedRange()
            let hit = characterIndex(for: window.convertPoint(toScreen: event.locationInWindow))
            guard selected.length > 0, NSLocationInRange(hit, selected), brush.sample == nil,
                  firstRect(forCharacterRange: (string as NSString).rangeOfComposedCharacterSequence(at: hit),
                            actualRange: nil).standardized.insetBy(dx: -2, dy: -2)
                    .contains(window.convertPoint(toScreen: event.locationInWindow)) else { return false }
            mode = .transfer
        }
        window.makeFirstResponder(self)
        let anchor = mode == .transfer ? selectedRange() : span(mode, at: point)
        mouseSession = WordMouse(mode, origin: point, anchor: anchor)
        if mode != .transfer { setSelectedRange(anchor) }
        return true
    }

    func dragSelection(_ event: NSEvent) {
        guard let session = mouseSession else { return }
        let point = convert(event.locationInWindow, from: nil)
        if !session.dragged && hypot(point.x - session.origin.x, point.y - session.origin.y) < 4 { return }
        session.dragged = true
        updateSelection(at: point)
        if session.scrolling == nil {
            session.scrolling = Task { @MainActor [weak self, weak session] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(35)) } catch { return }
                    guard let self, let session, self.mouseSession === session, let window = self.window,
                          NSEvent.pressedMouseButtons & 1 != 0 else { return }
                    let location = window.mouseLocationOutsideOfEventStream
                    let point = convert(location, from: nil)
                    let visible = visibleRect
                    let distance = point.y < visible.minY + 16 ? point.y - visible.minY - 16 :
                        max(0, point.y - visible.maxY + 16)
                    guard distance != 0 else { continue }
                    let y = max(0, min(bounds.height - visible.height, visible.minY + max(-50, min(50, distance))))
                    scroll(NSPoint(x: visible.minX, y: y))
                    updateSelection(at: convert(location, from: nil))
                }
            }
        }
    }

    private func updateSelection(at point: NSPoint) {
        guard let session = mouseSession else { return }
        let target = span(session.mode, at: point)
        if session.mode != .transfer {
            setSelectedRange(NSUnionRange(session.anchor, target))
        } else if let window {
            let caret = firstRect(forCharacterRange: target, actualRange: nil)
            let rect = convert(window.convertFromScreen(caret), from: nil)
            let indicator = session.indicator
            indicator.wantsLayer = true
            indicator.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
            indicator.frame = NSRect(x: rect.minX, y: rect.minY, width: 2, height: max(12, rect.height))
            if indicator.superview == nil { addSubview(indicator) }
        }
    }

    func stopTrackingSelection() {
        mouseSession?.scrolling?.cancel()
        mouseSession?.indicator.removeFromSuperview()
        mouseSession = nil
    }

    func endSelection(_ event: NSEvent) {
        guard let session = mouseSession else { return }
        stopTrackingSelection()
        guard session.mode == .transfer, session.anchor == selectedRange() else { return }
        let point = convert(event.locationInWindow, from: nil)
        let destination = span(.transfer, at: point)
        guard session.dragged else { setSelectedRange(destination); return }
        guard visibleRect.insetBy(dx: -1, dy: -1).contains(point),
              !(session.anchor.location...NSMaxRange(session.anchor)).contains(destination.location) else { return }
        transferCommand?(.init(source: .selection(session.anchor, copy: event.modifierFlags.contains(.option)),
                               destination: destination))
    }

    func hideSelectionBar() {
        selectionBar?.removeFromSuperview()
        selectionBar = nil
    }

    func showSelectionBar() {
        hideSelectionBar()
        let range = selectedRange()
        guard isEditable, !hasMarkedText(), range.length > 0, brush.sample == nil,
              let window, let storage = textStorage, NSMaxRange(range) <= storage.length else { return }
        let rect = convert(window.convertFromScreen(firstRect(forCharacterRange: range, actualRange: nil)), from: nil)
        let area = visibleRect.insetBy(dx: 5, dy: 5)
        guard area.width >= 198, area.height >= 72 else { return }
        let bar = NSVisualEffectView(frame: NSRect(x: min(max(area.minX, rect.minX), area.maxX - 198),
            y: min(area.maxY - 34, max(area.minY, rect.minY - 40 < area.minY ? rect.maxY + 6 : rect.minY - 40)),
            width: 198, height: 34))
        bar.blendingMode = .withinWindow
        bar.material = .popover
        bar.wantsLayer = true
        bar.layer?.cornerRadius = 9
        bar.layer?.borderWidth = 0.6
        bar.layer?.borderColor = NSColor.separatorColor.cgColor
        let attrs = storage.attributes(at: range.location, effectiveRange: nil)
        let items: [(String, String, WordTextStyle?)] = [
            ("bold", "粗体", .bold), ("italic", "斜体", .italic), ("underline", "下划线", .underline),
            ("strikethrough", "删除线", .strike), ("highlighter", "黄色高亮", nil), ("eraser", "清除格式", nil)]
        for (i, item) in items.enumerated() {
            guard let image = NSImage(systemSymbolName: item.0, accessibilityDescription: item.1) else { continue }
            let button = NSButton(image: image, target: self, action: #selector(selectionTool(_:)))
            button.tag = i
            button.frame = NSRect(x: CGFloat(3 + 32 * i), y: 2, width: 32, height: 30)
            button.isBordered = false
            button.toolTip = item.1
            if item.2?.active(attrs) ?? (i == 4 && attrs[.wordHighlight] as? String == "yellow") {
                button.contentTintColor = .controlAccentColor
            }
            bar.addSubview(button)
        }
        addSubview(bar)
        selectionBar = bar
    }

    @objc private func selectionTool(_ button: NSButton) {
        let range = selectedRange()
        guard range.length > 0, let storage = textStorage, isEditable, !hasMarkedText(),
              range.location < storage.length else { return }
        let attrs = storage.attributes(at: range.location, effectiveRange: nil)
        hideSelectionBar()
        let styles: [WordTextStyle] = [.bold, .italic, .underline, .strike]
        if styles.indices.contains(button.tag) { formatCommand?(styles[button.tag].toggled(attrs)) }
        else if button.tag == 4 { formatCommand?(.highlight(attrs[.wordHighlight] as? String == "yellow" ? "none" : "yellow")) }
        else { formatCommand?(.clear) }
    }

    func pasteSourceFormat() {
        guard isEditable, !hasMarkedText() else { return }
        guard let value = WordSelectionTransfer.richText(from: .general) else { paste(nil); return }
        brush.cancel()
        hideSelectionBar()
        transferCommand?(.init(source: .paste(value), destination: selectedRange()))
    }
}
