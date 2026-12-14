import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension DraftWindow {
    func inspectDiskVersion() {
        guard let fileURL else { return }
        do {
            try FileSafety.preflight(fileURL, bytes: 0)
            let data = try ManuscriptVersions.read(fileURL, limit: WriterLimits.document)
            let changed = !document.saveBaseline.accepts(data)
            document.saveBaseline.markExternalChange(changed)
            externalChange = changed ? "磁盘文件已被修改。当前窗口保留编辑内容，可另存副本。" : nil
        } catch let warning as WordTransferError {
            document.saveBaseline.markExternalChange(true)
            externalChange = warning.localizedDescription
        } catch {
            document.saveBaseline.markExternalChange(true)
            externalChange = "找不到原文件或无法读取。当前窗口保留编辑内容。"
        }
    }

    func openRecovery() {
        recoverySelection = nil
        recoveryPreview = nil
        recoveryText = ""
        recoveryEntries = []
        recoverySheet = true
    }

    private func loadCheckpoint(_ id: UUID?) async {
        guard let id else { return }
        do {
            try await Task.sleep(for: .milliseconds(100))
            let draft = try await RecoveryCheckpoint.open(id)
            guard !Task.isCancelled, recoverySelection == id else { return }
            recoveryText = try draft.recoveryExcerpt()
            recoveryPreview = draft
        } catch is CancellationError {} catch {
            guard !Task.isCancelled, recoverySelection == id else { return }
            recoveryText = error.localizedDescription
        }
    }

    var recovery: some View {
        VStack(alignment: .leading) {
            Text("文稿检查点").font(.headline)
            HSplitView {
                List(recoveryEntries) { entry in
                    Button {
                        guard recoverySelection != entry.id else { return }
                        recoveryPreview = nil
                        recoveryText = "正在读取…"
                        recoverySelection = entry.id
                    } label: {
                        VStack(alignment: .leading) {
                            Text(entry.name)
                            Text("\(entry.chapterCount) 章 · \(entry.recordedAt.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }.buttonStyle(.plain)
                }.frame(minWidth: 220)
                ScrollView {
                    if !recoveryText.isEmpty || recoveryPreview != nil {
                        Text(recoveryText).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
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
        .task {
            do {
                recoveryEntries = try await RecoveryCheckpoint.listing()
                if recoveryEntries.isEmpty { recoveryText = "暂无检查点。" }
            } catch is CancellationError {} catch { recoveryText = error.localizedDescription }
        }
        .task(id: recoverySelection) { await loadCheckpoint(recoverySelection) }
        .onDisappear { recoveryPreview = nil }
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
