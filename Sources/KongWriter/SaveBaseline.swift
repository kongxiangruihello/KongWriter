import CryptoKit
import Foundation

/// Shared by immutable document snapshots. Only an observed write advances the baseline.
final class SaveBaseline: @unchecked Sendable, Equatable {
    private let lock = NSLock()
    private var committed: SHA256.Digest?
    private var candidate: SHA256.Digest?
    private var externallyChanged = false

    static func == (lhs: SaveBaseline, rhs: SaveBaseline) -> Bool { lhs === rhs }

    private func observe(_ digest: SHA256.Digest) -> Bool {
        if digest == candidate {
            committed = digest
            candidate = nil
        }
        return committed == digest
    }

    func checkAndStage(existing: Data?, output: Data) throws {
        let old = existing.map { SHA256.hash(data: $0) }
        let next = SHA256.hash(data: output)
        lock.lock()
        defer { lock.unlock() }
        guard !externallyChanged, old.map({ observe($0) }) ?? true else {
            throw WordTransferError.incompatible("磁盘文件已被其他程序修改。当前稿件仍保留，请使用新的文件名保存副本。")
        }
        candidate = next
    }

    func confirm(_ actual: Data) -> Bool {
        let digest = SHA256.hash(data: actual)
        lock.lock()
        defer { lock.unlock() }
        guard digest == (candidate ?? committed) else { return false }
        committed = digest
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
