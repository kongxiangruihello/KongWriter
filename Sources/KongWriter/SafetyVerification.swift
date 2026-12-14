import AppKit

@MainActor
enum SafetyVerification {
    static func run(in root: URL) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try FileSafety.check(bytes: 4096, available: 4096, conflict: false)
        try FileSafety.check(bytes: 4096, available: nil, conflict: false)
        guard (try? FileSafety.check(bytes: 4096, available: 4095, conflict: false)) == nil,
              (try? FileSafety.check(bytes: 0, available: nil, conflict: true)) == nil else {
            throw WordTransferError.incompatible("低空间及同步冲突拦截失败。")
        }

        let file = root.appendingPathComponent("保存校验.kongwriter")
        let a = Data("原文".utf8), b = Data("新版".utf8), c = Data("异文".utf8)
        try FileSafety.replaceRecovery(a, at: file)
        let baseline = SaveBaseline()
        baseline.bind(file)
        baseline.accept(a)
        try baseline.checkAndStage(existing: a, output: b)
        guard let first = baseline.pendingRevision else { throw FileSafety.mismatch }
        try FileSafety.replaceRecovery(b, at: file)
        try baseline.verifySavedFile(file, revision: first)
        guard baseline.pendingRevision == nil, !baseline.accepts(a), baseline.accepts(b) else { throw FileSafety.mismatch }
        try baseline.checkAndStage(existing: b, output: a)
        guard let second = baseline.pendingRevision else { throw FileSafety.mismatch }
        try c.write(to: file, options: .atomic)
        try baseline.verifySavedFile(file, revision: first)
        guard baseline.pendingRevision == second,
              (try? baseline.verifySavedFile(file, revision: second)) == nil,
              (try? FileSafety.verify(file, expected: a)) == nil,
              (try? DocxTransfer.writeExclusive(b, to: file)) == nil,
              try Data(contentsOf: file) == c else { throw FileSafety.mismatch }

        let history = WritingHistory(root: root.appending(path: "history"))
        let id = UUID()
        try await history.record(id: id, name: "讲稿", suffix: "txt", bytes: a)
        try await history.record(id: id, name: "讲稿", suffix: "txt", bytes: b)
        let points = try await history.all()
        guard points.count == 2, RecoveryItem(points[0]).canCompare(with: RecoveryItem(points[1])) else {
            throw WordTransferError.incompatible("同稿历史匹配失败。")
        }
        let point = points[0]
        let content = try WritingHistory.read(point.url)
        try c.write(to: point.url, options: .atomic)
        guard (try? WritingHistory.read(point.url)) == nil else { throw FileSafety.mismatch }
        try fm.removeItem(at: point.url.deletingLastPathComponent().appending(path: ".sha256"))
        try content.write(to: point.url, options: .atomic)
        guard try WritingHistory.read(point.url) == content else { throw FileSafety.mismatch }
        let before = try RecoveryItem.draft(a, suffix: "txt")
        let after = try RecoveryItem.draft(b, suffix: "txt")
        let delta = try ManuscriptComparison.compare(earlier: before, later: after)
        guard delta.count == 1, delta.first?.before == "原文", delta.first?.after == "新版" else {
            throw WordTransferError.incompatible("历史正文对照失败。")
        }
        var native = DraftDocument()
        let long = String(repeating: "文", count: 12_001) + "尾部"
        try native.chapters[0].update(from: NSAttributedString(string: long))
        let copy = try DraftDocument.readNative(RecoveryItem.copyBytes(native.verifiedBytes(), suffix: "kongwriter"))
        guard native.manuscriptID != copy.manuscriptID, try copy.compiledText().string == long else { throw FileSafety.mismatch }
        let original = try DocxTransfer.blankDocument()
        guard let word = try DocxTransfer.openOriginal(original).original else { throw FileSafety.mismatch }
        try word.updateText("Word文稿𠮷")
        let edited = try word.encoded()
        let wordCopy = try RecoveryItem.copyBytes(edited, suffix: "docx")
        let wordDiff = try ManuscriptComparison.compare(earlier: RecoveryItem.draft(original, suffix: "docx"),
                                                       later: RecoveryItem.draft(edited, suffix: "docx"))
        guard edited == wordCopy, wordDiff.contains(where: { $0.after?.contains("Word文稿𠮷") == true }) else {
            throw WordTransferError.incompatible("Word 历史文字对照或恢复副本校验失败。")
        }
        try await history.record(id: UUID(), name: "讲稿", suffix: "txt", bytes: b)
        let other = try await history.all().first { $0.manuscript != id }
        guard let other, !RecoveryItem(point).canCompare(with: RecoveryItem(other)) else {
            throw WordTransferError.incompatible("同名文稿未正确区分。")
        }
        try retention(in: root)
        NSLog("Save readback, stale verification, checksum damage, legacy history, text diff, tiered retention and simulated storage/conflict gates passed.")
    }

    private static func retention(in root: URL) throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = Date(timeIntervalSince1970: 1_800_001_800)
        func point(_ age: Int, size: Int = 128) -> WritingHistory.Point {
            .init(size: size, url: root.appending(path: "t\(age)"), date: now.addingTimeInterval(-Double(age)))
        }
        let recent = (0..<20).map { point($0) }
        let hour = 3600, day = 24 * hour
        let keep = [point(hour), point(2 * day), point(50 * day)]
        let discard = [point(21), point(hour + 1), point(2 * day + 1), point(50 * day + 1), point(200 * day)]
        let sorted = (recent + keep + discard).sorted { $0.date > $1.date }
        let removed = WritingHistory.expired(sorted, now: now, calendar: calendar)
        let bulky = (1...5).map { point($0 * hour, size: 128 * 1024 * 1024) }
        guard Set(removed.map(\.url)) == Set(discard.map(\.url)),
              WritingHistory.expired(recent + bulky, now: now, calendar: calendar).count == 1 else {
            throw WordTransferError.incompatible("历史版本分层保留失败。")
        }
    }
}
