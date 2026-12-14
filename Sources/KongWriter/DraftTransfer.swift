import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension DraftWindow {
    func openTransfer() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.wordOpenXML, .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            if url.pathExtension.lowercased() == "docx" {
                let result = try DocxTransfer.read(url)
                wordLayoutChanges = result.changes
                if result.readOnly {
                    importedPreview = result.preview.flatMap { try? PageComposer.pdf(for: $0) }
                    imported = result
                } else {
                    try installImport(result.text, name: url.deletingPathExtension().lastPathComponent)
                    mergeNotes(result.notes)
                    sourceURL = url
                    if !result.changes.isEmpty {
                        notice = "可编辑并导出。以下版面可能变化：\n" + result.changes.joined(separator: "、")
                    }
                }
            } else {
                let content = try String(contentsOf: url, encoding: .utf8)
                let text = content.hasPrefix("\u{FEFF}") ? String(content.dropFirst()) : content
                try installImport(NSAttributedString(string: text), name: url.deletingPathExtension().lastPathComponent)
            }
        } catch { report(error) }
    }

    private func installImport(_ text: NSAttributedString, name: String) throws {
        var next = WriterChapter()
        try next.update(from: text)
        next.title = name
        // Always add content independently rather than replacing an open user's draft.
        if document.chapters.count == 1 && (try? document.chapters[0].attributedText().length) == 0
            && document.notes.isEmpty && document.sources.isEmpty {
            document.chapters[0] = next
            activeChapter = 0
        } else {
            document.chapters.append(next)
            activeChapter = document.chapters.count - 1
        }
        importedName = name
        closeWordPreview()
    }

    func closeWordPreview() {
        imported = nil
        preview = nil
        importedPreview = nil
    }

    func importExcerpt() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            struct Excerpt: Decodable {
                let text: String
                let source: String
                let page: Int
            }
            let excerpt = try JSONDecoder().decode(Excerpt.self, from: Data(contentsOf: url))
            guard !excerpt.text.isEmpty, !excerpt.source.isEmpty, excerpt.page > 0 else {
                throw CocoaError(.fileReadCorruptFile)
            }
            document.sources.append(WriterSource(title: excerpt.source, page: "第 \(excerpt.page) 页"))
            insertText(excerpt.text + "\n（\(excerpt.source)，第 \(excerpt.page) 页）")
        } catch { report(error) }
    }

    func prepareExport(_ format: ExportScope) {
        guard imported?.readOnly != true else {
            report(WordTransferError.incompatible("请关闭只读预览，再导出当前文稿。"))
            return
        }
        exportScope = format
        exportChapters = Set(document.chapters.map(\.id))
        exportIncludeBibliography = false
        exportContents = document.includeContentsInPDF == true
        exportNumbered = false
        exportAnonymous = false
        showTransferConfirmation = true
    }

    var exportOptions: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(exportScope == .word ? "导出 Word 副本" : "导出 PDF").font(.headline)
            HStack {
                Button("全稿") { exportChapters = Set(document.chapters.map(\.id)) }
                Button("当前章") { exportChapters = [document.chapters[currentIndex].id] }
            }
            List(document.chapters) { chapter in
                Toggle(chapter.title, isOn: Binding(
                    get: { exportChapters.contains(chapter.id) },
                    set: { if $0 { exportChapters.insert(chapter.id) } else { exportChapters.remove(chapter.id) } }
                )).toggleStyle(.checkbox)
            }.frame(minHeight: 125)
            exportPresetControls
            Toggle("附选中章节引用的文献", isOn: $exportIncludeBibliography).toggleStyle(.checkbox)
            Toggle("附目录", isOn: $exportContents).toggleStyle(.checkbox)
            Toggle("给章标题添加序号", isOn: $exportNumbered).toggleStyle(.checkbox)
            Toggle("省略页眉页脚及作者元数据", isOn: $exportAnonymous).toggleStyle(.checkbox)
            if exportScope == .word {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 5) {
                    GridRow { Text("保留"); Text("标题层级、基本富文本、选中章节引用的脚注") }
                    GridRow { Text("转换"); Text("A4 页面、Word 脚注和相应分节。页眉页脚请使用 PDF。") }
                    GridRow { Text("仅保存在原生稿"); Text("批注、快照、出处跳转和文献库") }
                }.font(.callout)
                if !wordLayoutChanges.isEmpty {
                    DisclosureGroup("查看导入时发现的版面变化") {
                        ForEach(Array(wordLayoutChanges.enumerated()), id: \.offset) { _, entry in
                            Text(entry).frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }
            HStack {
                Spacer()
                Button("取消") { showTransferConfirmation = false }
                Button("继续选择新文件…") {
                    showTransferConfirmation = false
                    Task { @MainActor in
                        if exportScope == .word { exportWord() } else { exportPDF() }
                    }
                }.disabled(exportChapters.isEmpty)
            }
        }.padding(18).frame(minWidth: 510)
    }

    private var exportPresetControls: some View {
        HStack {
            Menu("交稿预设") {
                ForEach(WriterExportPreset.defaults + customPresets) { preset in
                    Button(preset.name) { applyExportPreset(preset) }
                }
            }
            TextField("自订预设名称", text: $presetName)
            Button("保存预设") { saveExportPreset() }
                .disabled(exportChapters.isEmpty || presetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private var customPresets: [WriterExportPreset] {
        (try? JSONDecoder().decode([WriterExportPreset].self, from: savedExportPresets)) ?? []
    }

    private func saveExportPreset() {
        let name = String(presetName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
        guard !name.isEmpty else { return }
        var presets = customPresets.filter { $0.name != name }
        let isCurrent = exportChapters == [document.chapters[currentIndex].id]
        let explicit = !isCurrent && exportChapters.count != document.chapters.count ? exportChapters : nil
        presets.append(.init(name: name, currentChapter: isCurrent,
                             includeBibliography: exportIncludeBibliography, includeContents: exportContents,
                             numberChapters: exportNumbered, anonymous: exportAnonymous, chapterIDs: explicit))
        if let bytes = try? JSONEncoder().encode(Array(presets.suffix(30))) { savedExportPresets = bytes; presetName = "" }
    }

    private func applyExportPreset(_ preset: WriterExportPreset) {
        let available = Set(document.chapters.map(\.id))
        let saved = preset.chapterIDs?.intersection(available) ?? []
        if preset.currentChapter { exportChapters = [document.chapters[currentIndex].id] }
        else { exportChapters = saved.isEmpty ? available : saved }
        exportIncludeBibliography = preset.includeBibliography
        exportContents = preset.includeContents
        exportNumbered = preset.numberChapters
        exportAnonymous = preset.anonymous
    }

    func selectedExport() throws -> DraftDocument {
        var revised = try ManuscriptReferences.refresh(document)
        revised.chapters = revised.chapters.filter { exportChapters.contains($0.id) && $0.isGeneratedContents != true }
        if exportAnonymous {
            if revised.pageLayout != nil { revised.pageLayout?.header = ""; revised.pageLayout?.footer = "" }
            for index in revised.chapters.indices {
                revised.chapters[index].pageLayout?.header = ""
                revised.chapters[index].pageLayout?.footer = ""
            }
        }
        if exportNumbered {
            for index in revised.chapters.indices { revised.chapters[index].title = "\(index + 1). " + revised.chapters[index].title }
        }
        revised.includeContentsInPDF = exportContents
        guard !revised.chapters.isEmpty else { throw WordTransferError.incompatible("请至少选择一章。") }
        if exportIncludeBibliography {
            var ids = Set<UUID>()
            for chapter in revised.chapters {
                ids.formUnion(FootnoteAnchors.locations(in: try chapter.attributedText()).map { $0.0 })
            }
            let sources = Set(revised.notes.filter { ids.contains($0.id) }.compactMap(\.sourceID))
            let cited = revised.sources.filter { sources.contains($0.id) }
            if !cited.isEmpty {
                var references = WriterChapter(title: "参考文献")
                let list = cited.enumerated().map { "\($0.offset + 1). \($0.element.citation)" }.joined(separator: "\n")
                try references.update(from: NSAttributedString(string: list, attributes: WriterParagraphStyle.body.attributes()))
                revised.chapters.append(references)
            }
        }
        if exportContents && exportScope == .word {
            var contents = WriterChapter(title: "目录")
            var lines: [String] = []
            for chapter in revised.chapters {
                lines.append(chapter.title)
                lines += headings(in: try chapter.attributedText()).map { String(repeating: "　", count: $0.level) + $0.title }
            }
            try contents.update(from: NSAttributedString(string: lines.joined(separator: "\n")))
            revised.chapters.insert(contents, at: 0)
        }
        return revised
    }

    private func exportWord() {
        do {
            let revised = try selectedExport()
            try export(type: .wordOpenXML, name: (importedName ?? "文稿") + "-编辑稿.docx") {
                try captureExportSnapshot()
                if revised.restartFootnotesByChapter == true, revised.chapters.count > 1 {
                    let sections = try revised.chapters.map { chapter in
                        let text = NSMutableAttributedString(string: chapter.title + "\n", attributes: WriterParagraphStyle.heading1.attributes())
                        text.append(try chapter.attributedText())
                        return text as NSAttributedString
                    }
                    try DocxTransfer.writeSections(sections, notes: revised.notes, to: $0)
                } else if exportNumbered, revised.chapters.count == 1, let item = revised.chapters.first {
                    let text = NSMutableAttributedString(string: item.title + "\n", attributes: WriterParagraphStyle.heading1.attributes())
                    text.append(try item.attributedText())
                    try DocxTransfer.write(text, notes: revised.notes, to: $0)
                } else {
                    try DocxTransfer.write(revised.compiledText(), notes: revised.notes, to: $0)
                }
                lastExport = $0
                showExportComplete = true
            }
        } catch { report(error) }
    }

    func exportText() {
        do {
            let text = try document.compiledText().string + document.notes.map { "\n[\($0.number)] \($0.text)" }.joined()
            try export(type: .plainText, name: "文稿.txt") { try DocxTransfer.writeExclusive(Data(text.utf8), to: $0) }
        } catch { report(error) }
    }
}
