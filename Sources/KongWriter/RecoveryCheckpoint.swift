import Foundation

@MainActor
enum RecoveryCheckpoint {
    private static var timer: Task<Void, Never>?
    private static var pending: DraftDocument?

    static func schedule(_ document: DraftDocument) {
        pending = document
        timer?.cancel()
        timer = Task {
            do {
                try await Task.sleep(for: .milliseconds(700))
                flush()
            } catch is CancellationError {}
            catch { NSLog("KongWriter recovery scheduling: %@", error.localizedDescription) }
        }
    }

    static func flush() {
        guard let pending else { return }
        do {
            let destination = try checkpointURL()
            let data = try JSONEncoder().encode(pending)
            try data.write(to: destination, options: .atomic)
            self.pending = nil
        } catch { NSLog("KongWriter recovery write: %@", error.localizedDescription) }
    }

    static func load() throws -> DraftDocument {
        let data = try Data(contentsOf: checkpointURL())
        return try DraftDocument.readNative(data)
    }

    private static func checkpointURL() throws -> URL {
        let fm = FileManager.default
        let root = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask,
                              appropriateFor: nil, create: true).appendingPathComponent("KongWriter", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        return root.appendingPathComponent("recovery.kongwriter")
    }
}
