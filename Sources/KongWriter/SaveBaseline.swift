import CryptoKit
import Foundation

/// Shared by immutable document snapshots. Only an observed write advances the baseline.
final class SaveBaseline: @unchecked Sendable, Equatable {
    private let lock = NSLock()
    private var committed: SHA256.Digest?
    private var candidate: SHA256.Digest?
    private var externallyChanged = false
    private var target: URL?
    private var independent: URL?
    func setIndependentDestination(_ url: URL?) { lock.withLock { independent = url } }
    var independentDestination: URL? { lock.withLock { independent } }
    private var revision = UUID()

    func bind(_ url: URL?) {
        lock.withLock { target = url }
    }

    var pendingRevision: UUID? {
        lock.withLock { candidate == nil ? nil : revision }
    }

    // SwiftUI FileDocument provides a wrapper, not a did-save callback. Only
    // confirm the precise revision observed after AppKit finishes saving.
    func verifySavedFile(_ url: URL, revision expected: UUID) throws {
        let disk = try ManuscriptVersions.read(url, limit: WriterLimits.document)
        let digest = SHA256.hash(data: disk)
        try lock.withLock {
            guard revision == expected, let candidate, target == url else { return }
            guard digest == candidate else {
                externallyChanged = true
                throw FileSafety.mismatch
            }
            committed = digest
            self.candidate = nil
        }
    }

    static func == (lhs: SaveBaseline, rhs: SaveBaseline) -> Bool { lhs === rhs }

    private func observe(_ digest: SHA256.Digest) -> Bool {
        if digest == candidate {
            committed = digest
            candidate = nil
        }
        return committed == digest
    }

    func checkAndStage(existing: Data?, output: Data) throws {
        if let url = lock.withLock({ target }) {
            try FileSafety.preflight(url, bytes: output.count)
        }
        let old = existing.map { SHA256.hash(data: $0) }
        let next = SHA256.hash(data: output)
        lock.lock()
        defer { lock.unlock() }
        guard !externallyChanged, old.map({ observe($0) }) ?? true else {
            throw WordTransferError.incompatible("磁盘文件已被其他程序修改。当前稿件仍保留，请使用新的文件名保存副本。")
        }
        revision = UUID()
        candidate = next
    }

    func confirm(_ actual: Data, commit: Bool = true) -> Bool {
        let digest = SHA256.hash(data: actual)
        lock.lock()
        defer { lock.unlock() }
        guard digest == (candidate ?? committed) else { return false }
        if commit { committed = digest }
        candidate = nil
        return true
    }

    func discardPending() {
        lock.lock()
        defer { lock.unlock() }
        candidate = nil
    }

    func accept(_ data: Data) {
        let digest = SHA256.hash(data: data)
        lock.lock()
        defer { lock.unlock() }
        committed = digest
        candidate = nil
        externallyChanged = false
    }

    func markExternalChange(_ value: Bool) {
        lock.lock()
        defer { lock.unlock() }
        externallyChanged = value
    }

    func accepts(_ data: Data) -> Bool {
        let digest = SHA256.hash(data: data)
        lock.lock()
        defer { lock.unlock() }
        return observe(digest)
    }
}

enum WriterLimits {
    static let document = 128 * 1024 * 1024
    static func checked(_ bytes: Data) throws -> Data {
        guard bytes.count <= document else {
            throw WordTransferError.incompatible("文件超过 128 MiB，原文件已保留。请分章另存。")
        }
        return bytes
    }
}
