import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension DraftWindow {
    func inspectDiskVersion() {
        guard let fileURL else { return }
        do {
            let data = try Data(contentsOf: fileURL, options: .mappedIfSafe)
            let changed = !document.saveBaseline.accepts(data)
            document.saveBaseline.markExternalChange(changed)
            externalChange = changed ? "磁盘文件已被修改。当前窗口保留编辑内容，可另存副本。" : nil
        } catch {
            document.saveBaseline.markExternalChange(true)
            externalChange = "找不到原文件或无法读取。当前窗口保留编辑内容。"
        }
    }

    func openRecovery() {
        do {
            recoveryEntries = try RecoveryCheckpoint.entries()
            recoveryPreview = nil
            recoverySheet = true
        } catch { report(error) }
    }

    var recovery: some View {
        VStack(alignment: .leading) {
            Text("文稿检查点").font(.headline)
            HSplitView {
                List(recoveryEntries) { entry in
                    Button {
                        do { recoveryPreview = try RecoveryCheckpoint.load(entry.id) }
                        catch { report(error) }
                    } label: {
                        VStack(alignment: .leading) {
                            Text(entry.name)
                            Text("\(entry.chapterCount) 章 · \(entry.recordedAt.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }.buttonStyle(.plain)
                }.frame(minWidth: 220)
                ScrollView {
                    if let recoveryPreview, let text = try? recoveryPreview.compiledText() {
                        Text(text.string).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Text("选择文稿查看检查点。").foregroundStyle(.secondary)
                    }
                }.frame(minWidth: 300).padding(8)
            }
            HStack {
                Spacer()
                Button("关闭") { recoverySheet = false }
                Button("另存恢复副本…") { saveRecoveryCopy() }.disabled(recoveryPreview == nil)
            }
        }.padding().frame(minWidth: 600, minHeight: 360)
    }

    private func saveRecoveryCopy() {
        guard var copy = recoveryPreview else { return }
        do {
            try FootnoteAnchors.migrate(&copy)
            copy.manuscriptID = UUID()
            let data = try copy.verifiedBytes()
            try export(type: .kongWriter, name: "检查点-恢复副本.kongwriter") {
                try DocxTransfer.writeExclusive(data, to: $0)
            }
        } catch { report(error) }
    }
}
