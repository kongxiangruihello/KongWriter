import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension DraftWindow {
    private func openCitationAudit() {
        citationFindings = CitationAudit.findings(in: document)
        showCitationAudit = true
    }

    var citationAuditSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("脚注与引文核对").font(.headline)
            if citationFindings.isEmpty {
                ContentUnavailableView("未发现需要核对的项目", systemImage: "checkmark.circle")
            } else {
                List(citationFindings) { item in
                    if let note = item.note {
                        Button(item.text) {
                            showCitationAudit = false
                            navigateNote(note)
                        }.buttonStyle(.plain)
                    } else {
                        Text(item.text)
                    }
                }
            }
            HStack {
                Spacer()
                Button("关闭") { showCitationAudit = false }
            }
        }.padding(18).frame(minWidth: 510, minHeight: 320)
    }

    private func openReferencePicker() {
        do {
            referenceTargets = try ManuscriptReferences.targets(in: document)
            showReferences = true
        } catch { report(error) }
    }

    var referenceSheet: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("交叉引用").font(.headline)
            List(referenceTargets) { target in
                Button(target.label) {
                    showReferences = false
                    insertReference(target)
                }.buttonStyle(.plain)
            }
            Button("关闭") { showReferences = false }
        }.padding(16).frame(minWidth: 460, minHeight: 330)
    }

    private func insertReference(_ target: ManuscriptReferences.Target) {
        guard let editor, !editor.hasMarkedText(), imported?.readOnly != true,
              let targetIndex = document.chapters.firstIndex(where: { $0.id == target.chapter }) else { return }
        do {
            let selection = editor.selectedRange()
            var revised = document
            if let range = target.range {
                let anchored = NSMutableAttributedString(attributedString: try revised.chapters[targetIndex].attributedText())
                guard NSMaxRange(range) <= anchored.length else { return }
                anchored.addAttribute(.writerHeadingReference, value: target.id.uuidString, range: range)
                try revised.chapters[targetIndex].update(from: anchored)
            }
            let text = NSMutableAttributedString(attributedString: try revised.chapters[currentIndex].attributedText())
            guard NSMaxRange(selection) <= text.length else { return }
            var attributes = editor.typingAttributes
            attributes[.link] = ManuscriptReferences.url(for: target.id)
            attributes[.writerHeadingReference] = nil
            text.replaceCharacters(in: selection, with: NSAttributedString(string: "见" + target.label, attributes: attributes))
            try revised.chapters[currentIndex].update(from: text)
            performDocumentEdit(revised, name: "插入交叉引用")
        } catch { report(error) }
    }

    private func refreshReferences() {
        do {
            let revised = try ManuscriptReferences.refresh(document)
            if revised != document { performDocumentEdit(revised, name: "刷新交叉引用") }
            let missing = try ManuscriptReferences.missing(in: revised)
            if !missing.isEmpty { notice = "这些章节含有目标缺失的交叉引用：\(missing.joined(separator: "、"))" }
        } catch { report(error) }
    }

    func navigateReference(_ id: UUID) {
        do {
            guard let target = try ManuscriptReferences.targets(in: document).first(where: { $0.id == id }),
                  let index = document.chapters.firstIndex(where: { $0.id == target.chapter }) else {
                notice = "这个交叉引用的章节或标题已移除。"
                return
            }
            let range = target.range ?? NSRange(location: 0, length: 0)
            if index == currentIndex { editor?.navigate(range) }
            else { navigateOnChapterChange = range; activeChapter = index }
        } catch { report(error) }
    }

    func insertText(_ text: String) {
        guard let editor, imported?.readOnly != true else { return }
        editor.insertText(text, replacementRange: editor.selectedRange())
    }

    func notesForClipboard(_ ids: [UUID]) -> [WriterNote] {
        let selected = Set(ids)
        return document.notes.filter { selected.contains($0.id) }
    }

    func mergeNotes(_ additions: [WriterNote]) {
        var existing = Set(document.notes.map(\.id))
        var next = (document.notes.map(\.number).max() ?? 0) + 1
        for var note in additions where existing.insert(note.id).inserted {
            note.number = next
            document.notes.append(note)
            next += 1
        }
    }

    func noteCaptions() -> [UUID: String] {
        if document.restartFootnotesByChapter != true {
            return FootnoteAnchors.numbers(for: document).mapValues { "注 \($0)" }
        }
        var captions: [UUID: String] = [:]
        for (index, chapter) in document.chapters.enumerated() {
            guard let text = try? chapter.attributedText() else { continue }
            for (id, number) in FootnoteAnchors.numbers(in: text) where captions[id] == nil {
                captions[id] = "第 \(index + 1) 章 · 注 \(number)"
            }
        }
        return captions
    }

    func addNote() {
        guard insertNote(note) else { return }
        note = ""
        showLibrary = false
    }

    @discardableResult
    func insertNote(_ text: String, sourceID: UUID? = nil, sourceURL: String? = nil,
                            sourceLinks: [String]? = nil, citationLocator: String? = nil) -> Bool {
        guard let editor, imported?.readOnly != true, !editor.hasMarkedText() else { return false }
        let item = WriterNote(number: (document.notes.map(\.number).max() ?? 0) + 1, text: text,
                              sourceID: sourceID, sourceURL: sourceURL, sourceLinks: sourceLinks, citationLocator: citationLocator)
        let selection = editor.selectedRange()
        let insertion = NSRange(location: NSMaxRange(selection), length: 0)
        let attributes = editor.typingAttributes
        editor.insertText(FootnoteAnchors.symbol(item.id, attributes: attributes), replacementRange: insertion)
        var next = attributes
        next[.link] = nil
        next[.superscript] = nil
        editor.typingAttributes = next
        document.notes.append(item)
        return true
    }

    func navigateNote(_ id: UUID) {
        for (index, chapter) in document.chapters.enumerated() {
            guard let text = try? chapter.attributedText(),
                  let location = FootnoteAnchors.locations(in: text).first(where: { $0.0 == id }) else { continue }
            activeChapter = index
            showLibrary = false
            Task { @MainActor in editor?.navigate(location.1) }
            return
        }
    }

    func removeNote(_ id: UUID) {
        do {
            var revised = document
            for index in revised.chapters.indices {
                let text = NSMutableAttributedString(attributedString: try revised.chapters[index].attributedText())
                let anchorRanges = FootnoteAnchors.locations(in: text).filter { $0.0 == id }
                for (_, range) in anchorRanges.reversed() { text.deleteCharacters(in: range) }
                if !anchorRanges.isEmpty { try revised.chapters[index].update(from: text) }
            }
            revised.notes.removeAll { $0.id == id }
            performDocumentEdit(revised, name: "删除脚注")
        } catch { report(error) }
    }

    func pasteFolioExcerpt(asNote: Bool) {
        do {
            guard let text = NSPasteboard.general.string(forType: .string), !text.isEmpty else {
                throw WordTransferError.incompatible("请在 KongFolio 使用「原文与出处」，再回到此处粘贴。")
            }
            var richLinks: [URL] = []
            if let rtf = NSPasteboard.general.data(forType: .rtf), let value = try? DraftDocument.decode(rtf) {
                value.enumerateAttribute(.link, in: NSRange(location: 0, length: value.length)) { item, _, _ in
                    if let url = folioURL((item as? URL)?.absoluteString ?? item as? String) { richLinks.append(url) }
                }
            }
            var seen = Set<URL>()
            let links = richLinks.filter { seen.insert($0).inserted }
            let lines = text.split(whereSeparator: \.isNewline)
            let citation = try NSRegularExpression(pattern: #"^(?:(.*?)：)?《(.+?)》(.*?)，PDF 第 ([0-9]+) 页(.*)$"#)
            var records: [WriterSource] = []
            var quoteLines: [String] = []
            var citationLines: [String] = []
            var pendingLink: Int?
            for line in lines {
                if let link = folioURL(String(line)) {
                    if let pendingLink { records[pendingLink].url = link.absoluteString }
                    pendingLink = nil
                    continue
                }
                pendingLink = nil
                let source = String(line) as NSString
                guard let match = citation.firstMatch(in: String(line), range: NSRange(location: 0, length: source.length)) else {
                    quoteLines.append(String(line))
                    continue
                }
                citationLines.append(String(line))
                func value(_ index: Int) -> String {
                    let range = match.range(at: index)
                    return range.location == NSNotFound ? "" : source.substring(with: range)
                }
                records.append(WriterSource(author: value(1), title: value(2),
                                            edition: value(3).trimmingCharacters(in: CharacterSet(charactersIn: "， ")),
                                            page: "PDF 第 \(value(4)) 页" + value(5)))
                pendingLink = records.count - 1
            }
            guard !records.isEmpty else {
                throw WordTransferError.incompatible("剪贴板中未识别到 KongFolio 的 PDF 页码行。请使用「原文与出处」复制。")
            }
            if links.count == records.count {
                for index in records.indices where records[index].url.isEmpty { records[index].url = links[index].absoluteString }
            }
            guard editor != nil, imported?.readOnly != true else { return }
            if asNote {
                guard !quoteLines.isEmpty else {
                    throw WordTransferError.incompatible("剪贴板只有出处，请先在 KongFolio 复制带原文的摘录。")
                }
                insertText(quoteLines.joined(separator: "\n"))
                let single = records.count == 1 ? records.first : nil
                let retained = records.map(\.url).filter { !$0.isEmpty }
                guard insertNote(citationLines.joined(separator: "\n"), sourceID: single?.id,
                                 sourceURL: single?.url, sourceLinks: retained.isEmpty ? nil : retained) else { return }
            } else {
                insertText(text)
            }
            document.sources.append(contentsOf: records)
        } catch { report(error) }
    }

    func folioURL(_ raw: String?) -> URL? {
        guard let raw, let components = URLComponents(string: raw),
              components.scheme == "kongfolio", components.host == "source",
              components.queryItems?.contains(where: { $0.name == "ref" && $0.value?.isEmpty == false }) == true else { return nil }
        return components.url
    }

    func importCitations() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["bib", "bibtex", "ris"].compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try ManuscriptVersions.read(url, limit: 4 * 1024 * 1024)
            guard let text = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadInapplicableStringEncoding) }
            let records = try CitationImport.read(text, extension: url.pathExtension)
            var revised = document
            for item in records where !revised.sources.contains(where: { $0.author == item.author && $0.title == item.title && $0.edition == item.edition }) {
                revised.sources.append(item)
            }
            performDocumentEdit(revised, name: "导入文献")
        } catch { report(error) }
    }

    func exportBibliography() {
        do {
            let bibliography = document.sources.enumerated().map { "\($0.offset + 1). \($0.element.citation)" }.joined(separator: "\n")
            try export(type: .plainText, name: "参考文献.txt") { try DocxTransfer.writeExclusive(Data(bibliography.utf8), to: $0) }
        } catch { report(error) }
    }
}
