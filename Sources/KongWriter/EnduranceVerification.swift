import AppKit

/// Exercises real TextKit editors without showing windows or opening user files.
@MainActor
enum EnduranceVerification {
    private final class Probe {
        weak var editor: WriterTextView?
        init(_ editor: WriterTextView) { self.editor = editor }
    }

    static func run(seconds: Int) throws {
        NSApp.finishLaunching()
        let clock = ContinuousClock()
        let finish = clock.now.advanced(by: .seconds(seconds))
        var cycles = 0
        repeat {
            let probes = try autoreleasepool { try exercise() }
            // A CLI test has no NSApplication.run() event cycle. Drain AppKit events,
            // transactions and their autorelease pools before checking weak probes.
            let deadline = clock.now.advanced(by: .seconds(5))
            repeat {
                autoreleasepool {
                    if let event = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(0.05),
                                                   inMode: .default, dequeue: true) { NSApp.sendEvent(event) }
                    NSApp.updateWindows()
                    RunLoop.current.run(until: Date().addingTimeInterval(0.02))
                }
            } while probes.contains(where: { $0.editor != nil }) && clock.now < deadline
            let retained = probes.filter { $0.editor != nil }.count
            guard retained == 0 else {
                throw WordTransferError.incompatible("关闭后仍有 \(retained) 个编辑器未释放。")
            }
            cycles += 1
            if cycles == 1 || cycles.isMultiple(of: 100) {
                print("Window test: \(cycles) cycles, 50 TextKit editors per cycle, 0 retained.")
            }
            if clock.now < finish { RunLoop.current.run(until: Date().addingTimeInterval(seconds > 300 ? 4 : 0.5)) }
        } while clock.now < finish
        print("Finished \(cycles) window cycles over at least \(seconds) seconds.")
    }

    private static func exercise() throws -> [Probe] {
        let invalid = CocoaError(.fileReadCorruptFile)
        var windows: [NSWindow] = []
        var probes: [Probe] = []
        let body = String(repeating: "《論語》𠮷，學而時習之。\n", count: 120)
        for i in 0..<50 {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 320),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: true)
            window.isReleasedWhenClosed = false
            let view = WriterTextView(usingTextLayoutManager: true)
            let scroll = NSScrollView(frame: window.contentView?.bounds ?? .zero)
            window.contentView = scroll
            scroll.documentView = view
            view.allowsUndo = true
            view.string = "\(i)" + body
            guard view.textLayoutManager != nil else { throw invalid }
            windows.append(window)
            probes.append(Probe(view))
        }
        defer {
            for window in windows {
                if let scroll = window.contentView as? NSScrollView {
                    (scroll.documentView as? WriterTextView)?.detachFromEditor()
                    scroll.documentView = nil
                }
                window.contentView = nil
                window.close()
            }
        }
        for (i, window) in windows.enumerated() {
            guard let view = (window.contentView as? NSScrollView)?.documentView as? WriterTextView, let storage = view.textStorage else { throw invalid }
            let at = NSRange(location: storage.length, length: 0)
            view.insertText("测试𠮷", replacementRange: at)
            var draft = DraftDocument()
            try draft.chapters[0].update(from: storage)
            let saved = try DraftDocument.readNative(draft.verifiedBytes())
            guard try saved.chapters[0].attributedText().string == "\(i)" + body + "测试𠮷" else { throw invalid }
        }
        return probes
    }
}
