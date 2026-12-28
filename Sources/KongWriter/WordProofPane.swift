import AppKit
import PDFKit
import SwiftUI

struct WordProofPane: View {
    @ObservedObject var model: WordDocumentModel
    let selection: NSRange
    let jump: (WordProof.Hit) -> Void
    let export: () -> Void
    let apply: (WordProof.Hit, UUID, String) throws -> Void
    @AppStorage("word.pageEdit.wholeParagraph") private var wholeParagraph = true
    @State private var editingPage = false
    @State private var follow = true
    @State private var page = 1
    @State private var error: String?

    private func makeDraft(_ hit: WordProof.Hit) -> PageDraft? {
        guard let proof = model.proof, !model.previewNeedsRefresh, let content = model.content, !hit.picture else { return nil }
        var target = hit
        let initial: String
        if let note = hit.note, let value = content.footnotes[note] {
            initial = value
        } else {
            let source = content.text.string as NSString
            guard let range = Self.editRange(hit.range, in: source, paragraph: wholeParagraph) else { return nil }
            target = WordProof.Hit(page: hit.page, range: range,
                                   rect: hit.rect, note: nil, picture: false)
            initial = source.substring(with: target.range)
        }
        return PageDraft(text: initial) { value in try apply(target, proof.id, value) }
    }

    static func editRange(_ line: NSRange, in source: NSString, paragraph: Bool) -> NSRange? {
        guard line.location <= source.length, line.length <= source.length - line.location else { return nil }
        var range = paragraph && line.location < source.length
            ? source.paragraphRange(for: NSRange(location: line.location, length: 0)) : line
        while range.length > 0 && [10, 13, 0x2029].contains(source.character(at: NSMaxRange(range) - 1)) {
            range.length -= 1
        }
        return range
    }

    private var toolbar: some View {
            HStack(spacing: 10) {
                if let proof = model.proof {
                    Text("\(min(page, proof.pages.count)) / \(proof.pages.count) 页")
                        .monospacedDigit()
                }
                Spacer()
                if !model.isEditing && model.content?.canEdit == true {
                    Toggle("页面编辑", isOn: $editingPage).toggleStyle(.button)
                }
                if model.isEditing {
                    Toggle("跟随光标", isOn: $follow).toggleStyle(.checkbox)
                }
                Button {
                    do { try model.refreshPreview(); error = nil }
                    catch { self.error = error.localizedDescription }
                } label: { Image(systemName: "arrow.clockwise") }
                .help("立即重新分页").accessibilityLabel("立即重新分页")
                .disabled(!model.previewNeedsRefresh)
                Button("导出 PDF…", action: export)
            }
            .font(.callout).controlSize(.small).padding(8)
    }

    private var draftAction: ((WordProof.Hit) -> PageDraft?)? {
        guard editingPage && !model.isEditing else { return nil }
        return { hit in makeDraft(hit) }
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            if editingPage && !model.isEditing {
                Picker("编辑范围", selection: $wholeParagraph) {
                    Text("整段").tag(true)
                    Text("当前行").tag(false)
                }.pickerStyle(.segmented).frame(maxWidth: 230).padding(.bottom, 5)
            }
            Divider()
            if let proof = model.proof {
                WordProofSurface(proof: proof, selection: selection,
                                 follow: follow && model.isEditing && !model.previewNeedsRefresh,
                                 enabled: !model.previewNeedsRefresh && model.content?.canEdit == true,
                                 page: $page, jump: jump, draft: draftAction)
            } else {
                Spacer()
            }
            if model.previewNeedsRefresh {
                Text(error ?? model.previewFailure ?? "正在更新分页，当前显示上次结果…")
                    .foregroundStyle(.orange).font(.caption).padding(6)
            } else if model.content?.canEdit == true {
                Text(editingPage && !model.isEditing ? "双击纸面上的文字或脚注进行修改" : "双击正文、表格或脚注可返回编辑位置")
                    .foregroundStyle(.secondary).font(.caption).padding(6)
            }
        }
        .onChange(of: model.proof?.id) { error = nil }
        .background(.bar)
        .accessibilityIdentifier("word-proof-pane")
    }
}

private struct WordProofSurface: NSViewRepresentable {
    let proof: WordProof
    let selection: NSRange
    let follow: Bool
    let enabled: Bool
    @Binding var page: Int
    let jump: (WordProof.Hit) -> Void

    let draft: ((WordProof.Hit) -> PageDraft?)?

    func makeNSView(context: Context) -> WordProofView {
        let view = WordProofView()
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.autoScales = true
        view.configure()
        return view
    }

    func updateNSView(_ view: WordProofView, context: Context) {
        view.draft = enabled ? draft : nil
        view.jump = enabled ? jump : nil
        let binding = $page
        view.changed = { binding.wrappedValue = $0 }
        view.display(proof, caret: follow ? selection.location : nil)
    }

    static func dismantleNSView(_ view: WordProofView, coordinator: ()) {
        view.jump = nil
        view.changed = nil
    }
}

final class WordProofView: PDFView {
    var changed: ((Int) -> Void)?
    var jump: ((WordProof.Hit) -> Void)?
    private(set) var proof: WordProof?
    fileprivate var draft: ((WordProof.Hit) -> PageDraft?)?
    private var caret: Int?

    func configure() {
        let click = NSClickGestureRecognizer(target: self, action: #selector(returnToEditor(_:)))
        click.numberOfClicksRequired = 2
        addGestureRecognizer(click)
        NotificationCenter.default.addObserver(self, selector: #selector(pageChanged(_:)),
            name: .PDFViewPageChanged, object: self)
    }

    @objc private func pageChanged(_ notification: Notification) {
        Task { @MainActor [weak self] in
            guard let self, let document, let currentPage else { return }
            let index = document.index(for: currentPage)
            if index < document.pageCount { changed?(index + 1) }
        }
    }

    @objc private func returnToEditor(_ click: NSClickGestureRecognizer) {
        let point = click.location(in: self)
        guard let page = page(for: point, nearest: false), let document else { return }
        activate(page: document.index(for: page), point: convert(point, to: page))
    }

    func activate(page: Int, point: CGPoint) {
        guard let target = proof?.hit(page: page, point: point) else { return }
        if let draft {
            guard let entry = draft(target), let window, window.attachedSheet == nil else { return }
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 410, height: 300),
                                styleMask: [.titled], backing: .buffered, defer: false)
            panel.title = "页面编辑"
            panel.contentViewController = NSHostingController(rootView: PageDraftEditor(entry: entry) {
                [weak panel] in
                if let panel { panel.sheetParent?.endSheet(panel) }
            })
            window.beginSheet(panel)
        } else { jump?(target) }
    }

    func display(_ output: WordProof, caret offset: Int?) {
        let replace = proof?.id != output.id
        guard replace || offset != caret else { return }
        let oldPage = currentPage.flatMap { document?.index(for: $0) } ?? 0
        if replace {
            guard let pdf = PDFDocument(data: output.data), pdf.pageCount > 0 else { return }
            proof = output
            document = pdf
            autoScales = true
            if offset == nil, oldPage > 0, let target = pdf.page(at: min(oldPage, pdf.pageCount - 1)) {
                go(to: target)
            }
        }
        caret = offset
        clearSelection()
        guard let offset, let hit = output.line(at: offset), let page = document?.page(at: hit.page) else { return }
        go(to: hit.rect.insetBy(dx: -6, dy: -14), on: page)
        if let line = page.selection(for: hit.rect) { setCurrentSelection(line, animate: false) }
    }
}

private struct PageDraft {
    let text: String
    let apply: (String) throws -> Void
}

private struct PageDraftEditor: View {
    let entry: PageDraft
    let close: () -> Void
    @State private var text: String
    @State private var failure: String?
    @State private var confirmDiscard = false
    @FocusState private var focused: Bool

    init(entry: PageDraft, close: @escaping () -> Void) {
        self.entry = entry
        self.close = close
        _text = State(initialValue: entry.text)
    }

    var body: some View {
        VStack(alignment: .leading) {
            TextEditor(text: $text).focused($focused).frame(width: 360, height: entry.text.utf16.count > 100 ? 200 : 100)
                .accessibilityLabel("页面文字")
            if let failure { Text(failure).font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("取消") {
                    if text.utf8.elementsEqual(entry.text.utf8) { close() }
                    else { confirmDiscard = true }
                }.keyboardShortcut(.cancelAction)
                .alert("放弃尚未应用的文字修改？", isPresented: $confirmDiscard) {
                    Button("继续编辑", role: .cancel) { focused = true }
                    Button("放弃修改", role: .destructive, action: close)
                }
                Button("应用") {
                    do { try entry.apply(text); close() }
                    catch { failure = error.localizedDescription }
                }.keyboardShortcut(.return, modifiers: .command)
            }
        }.padding(12).onAppear { focused = true }
    }
}
