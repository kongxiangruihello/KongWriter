import AppKit
import SwiftUI

/// One session per document. Only leave a full-screen Space that we entered.
@MainActor
final class ImmersiveWriting: NSObject, ObservableObject {
    @Published private(set) var active = false
    private weak var editor: MarkdownTextView?
    private weak var window: NSWindow?
    private var ownsFullScreen = false
    private var entering = false
    private var exiting = false

    func toggle(_ editor: MarkdownTextView) {
        guard !editor.hasMarkedText(), let window = editor.window, window.attachedSheet == nil,
              !exiting else { return }
        window.makeFirstResponder(editor)
        if active {
            active = false
            if !entering { finish() }
            return
        }
        active = true
        if entering { return }
        self.window = window
        self.editor = editor
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(didEnter(_:)), name: NSWindow.didEnterFullScreenNotification, object: window)
        center.addObserver(self, selector: #selector(willExit(_:)), name: NSWindow.willExitFullScreenNotification, object: window)
        center.addObserver(self, selector: #selector(didExit(_:)), name: NSWindow.didExitFullScreenNotification, object: window)
        center.addObserver(self, selector: #selector(detach(_:)), name: NSWindow.willCloseNotification, object: window)
        if editor.enclosingScrollView?.isFindBarVisible == true {
            let item = NSMenuItem()
            item.tag = NSTextFinder.Action.hideFindInterface.rawValue
            editor.performTextFinderAction(item)
        }
        guard !window.styleMask.contains(.fullScreen) else { return }
        ownsFullScreen = true
        entering = true
        window.toggleFullScreen(nil)
        // If macOS declines the transition, the same editor remains usable
        // without chrome and can still be dismissed with the normal keys.
        Task { @MainActor [weak self, weak window] in
            try? await Task.sleep(for: .seconds(3))
            guard let self, let window, self.window === window, self.entering else { return }
            self.entering = false
            self.ownsFullScreen = window.styleMask.contains(.fullScreen)
            if !self.active { self.finish() }
        }
    }

    @objc private func didEnter(_ notification: Notification? = nil) {
        entering = false
        if active { revealCaret() }
        else { finish() }
    }

    private func finish() {
        if ownsFullScreen, let window, window.styleMask.contains(.fullScreen) {
            exiting = true
            Task { @MainActor [weak self, weak window] in
                guard let self, let window, self.window === window, self.exiting else { return }
                if window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
                else { self.didExit(); return }
                try? await Task.sleep(for: .seconds(3))
                if self.window === window, self.exiting { self.didExit() }
            }
        } else {
            revealCaret()
            detach()
        }
    }

    @objc private func willExit(_ notification: Notification? = nil) {
        // The green window button or Control-Command-F can also end the session.
        exiting = true
        active = false
    }

    @objc private func didExit(_ notification: Notification? = nil) {
        active = false
        revealCaret()
        detach()
    }

    private func revealCaret() {
        guard let editor, !editor.hasMarkedText() else { return }
        editor.scrollRangeToVisible(editor.selectedRange())
    }

    @objc private func detach(_ notification: Notification? = nil) {
        NotificationCenter.default.removeObserver(self)
        entering = false
        exiting = false
        ownsFullScreen = false
        editor = nil
        window = nil
    }
}

struct ImmersiveWritingControls: View {
    @Binding var focusParagraph: Bool
    let exit: () -> Void
    @State private var hovering = false
    @State private var hint = true

    var body: some View {
        HStack(spacing: 12) {
            Button { focusParagraph.toggle() } label: {
                Image(systemName: "scope")
                    .foregroundStyle(focusParagraph ? Color.accentColor : Color.secondary)
            }.help(focusParagraph ? "关闭段落聚焦" : "开启段落聚焦")
                .accessibilityLabel("段落聚焦")
                .accessibilityAddTraits(focusParagraph ? .isSelected : [])
            Divider().frame(height: 14)
            Button(action: exit) { Label("退出沉浸式写作", systemImage: "arrow.down.right.and.arrow.up.left") }
                .help("退出沉浸式写作（Esc 或 ⌘D）")
        }
        .buttonStyle(.plain).font(.callout)
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .opacity(hovering || hint ? 1 : 0)
        .disabled(!hovering && !hint)
        .padding(14)
        .background(Color.clear)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.18), value: hovering || hint)
        .task {
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            hint = false
        }
    }
}
