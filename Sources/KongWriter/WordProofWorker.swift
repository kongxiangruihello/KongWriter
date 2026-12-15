import AppKit
import Darwin

/// AppKit font selection requires the main actor. An isolated renderer keeps
/// that work off the editor's main actor without transferring mutable XML.
enum WordProofWorker {
    @MainActor
    static func serve() throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        guard let data = try FileHandle.standardInput.readToEnd() else { throw WordTransferError.malformed }
        let snapshot = try PropertyListDecoder().decode(WordSnapshot.self, from: data)
        let source = try DocxTransfer.openOriginal(snapshot.original, replacing: snapshot.replacements)
        guard let preview = source.preview else { throw WordTransferError.malformed }
        let proof = try PageComposer.proof(for: preview)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try FileHandle.standardOutput.write(contentsOf: encoder.encode(proof))
    }

    static func generate(_ snapshot: WordSnapshot, using executable: URL) throws -> WordProof {
        let child = Process()
        let input = Pipe(), output = Pipe()
        child.executableURL = executable
        child.arguments = ["--word-proof-worker"]
        child.standardInput = input
        child.standardOutput = output
        child.standardError = FileHandle.nullDevice
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let payload = try encoder.encode(snapshot)
        let writer = input.fileHandleForWriting
        let reader = output.fileHandleForReading
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        try child.run()
        defer {
            try? writer.close()
            try? reader.close()
            if child.isRunning { child.terminate() }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 90) { [weak child] in
            if let child, child.isRunning { child.terminate() }
        }
        try writer.write(contentsOf: payload)
        try writer.close()
        let data = try reader.readToEnd()
        child.waitUntilExit()
        guard child.terminationStatus == 0, let data else { throw WordTransferError.malformed }
        return try PropertyListDecoder().decode(WordProof.self, from: data)
    }
}
