import AppKit
import SwiftUI

@MainActor
func outlineScrollOffset(_ notification: Notification, editor: NSTextView?) -> Int? {
    guard let editor, let clip = notification.object as? NSClipView,
          clip === editor.enclosingScrollView?.contentView else { return nil }
    let point = NSPoint(x: editor.textContainerInset.width + 1, y: editor.visibleRect.minY + editor.textContainerInset.height + 1)
    return editor.characterIndexForInsertion(at: point)
}

extension Notification.Name {
    static let sourceSearchRequested = Self("KongWriter.sourceSearchRequested")
}

final class SourceFindTextView: NSTextView {
    override func performTextFinderAction(_ sender: Any?) {
        if let item = sender as? NSMenuItem,
           [NSTextFinder.Action.showFindInterface.rawValue, NSTextFinder.Action.showReplaceInterface.rawValue].contains(item.tag) {
            NotificationCenter.default.post(name: .sourceSearchRequested, object: self)
        } else { super.performTextFinderAction(sender) }
    }
}

struct SourceSearchPanel: View {
    let text: String
    let editor: NSTextView?
    let kind: WriterSourceKind
    let close: () -> Void
    @State private var query = ""
    @State private var replacement = ""
    @State private var confirm = false
    @FocusState private var searching: Bool

    private func next(_ hits: [ManuscriptHit]) {
        guard let editor, editor.string == text, !editor.hasMarkedText(),
              let hit = hits.first(where: { $0.range.location >= NSMaxRange(editor.selectedRange()) }) ?? hits.first else { return }
        editor.setSelectedRange(hit.range)
        editor.scrollRangeToVisible(hit.range)
        editor.window?.makeFirstResponder(editor)
    }

    var body: some View {
        let hits = ManuscriptSearch.matches(query, text: text)
        let headings = kind == .markdown ? MarkupTools.markdownHeadings(in: text) : []
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                TextField("查找", text: $query).focused($searching)
                Text("\(hits.count) 处").font(.caption)
                Button("下一处") { next(hits) }.disabled(hits.isEmpty)
                Button("关闭", action: close)
            }
            HStack {
                TextField("替换为", text: $replacement)
                Button("替换") {
                    guard let editor, editor.string == text, !editor.hasMarkedText() else { return }
                    if hits.contains(where: { $0.range == editor.selectedRange() }) {
                        editor.insertText(replacement, replacementRange: editor.selectedRange())
                    } else { next(hits) }
                }.disabled(hits.isEmpty)
                Button("全部替换") { confirm = true }.disabled(hits.isEmpty)
            }
            if !hits.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading) {
                        ForEach(hits) { hit in
                            Button {
                                guard let editor, editor.string == text, !editor.hasMarkedText() else { return }
                                editor.setSelectedRange(hit.range)
                                editor.scrollRangeToVisible(hit.range)
                                editor.window?.makeFirstResponder(editor)
                            } label: {
                                HStack {
                                    Text(headings.last { $0.id <= hit.range.location }?.title ?? kind.title)
                                        .foregroundStyle(.secondary)
                                    Text(verbatim: hit.context).lineLimit(1)
                                }
                            }.buttonStyle(.plain)
                        }
                    }
                }.frame(maxHeight: 100)
            }
        }.padding(6)
        .onAppear { searching = true }
        .confirmationDialog("将替换全文中的 \(hits.count) 处匹配", isPresented: $confirm) {
            Button("替换 \(hits.count) 处", role: .destructive) {
                guard let editor, editor.string == text, !editor.hasMarkedText(), !hits.isEmpty else { return }
                let result = NSMutableString(string: text)
                for hit in hits.reversed() { result.replaceCharacters(in: hit.range, with: replacement) }
                editor.breakUndoCoalescing()
                editor.insertText(result as String, replacementRange: NSRange(location: 0, length: text.utf16.count))
                editor.breakUndoCoalescing()
                editor.window?.makeFirstResponder(editor)
            }
            Button("取消", role: .cancel) {}
        }
    }
}
