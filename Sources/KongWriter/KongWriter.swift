import AppKit
import SwiftUI

@main
struct KongWriterLauncher {
    @MainActor
    static func main() throws {
        if CommandLine.arguments.contains("--smoke-test") {
            _ = NSApplication.shared
            try smokeTest()
            return
        }
        KongWriterApp.main()
    }

    @MainActor
    private static func smokeTest() throws {
        let view = WriterTextView(usingTextLayoutManager: true)
        let mixedText = "《論語》\n中文 English 𠮷 e\u{301}"
        view.string = mixedText
        let selection = NSRange(location: 0, length: 4)
        view.setSelectedRange(selection)
        view.toggleWriterBold(nil)
        guard let contents = view.textStorage, view.textLayoutManager != nil else {
            throw CocoaError(.featureUnsupported)
        }
        let decoded = try DraftDocument.decode(DraftDocument.encode(contents))
        guard decoded.string == mixedText,
              let font = decoded.attribute(.font, at: 0, effectiveRange: nil) as? NSFont,
              NSFontManager.shared.traits(of: font).contains(.boldFontMask),
              try DraftDocument.decode(DraftDocument().rtf).length == 0 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        print("AppKit editor and RTF round trip passed: Chinese, Unicode and bold selection.")
    }
}

struct KongWriterApp: App {
    var body: some Scene {
        DocumentGroup(newDocument: DraftDocument()) { file in
            DraftWindow(document: file.$document)
        }
        .commands {
            CommandMenu("格式") {
                Button("粗体") {
                    NSApp.sendAction(#selector(WriterTextView.toggleWriterBold(_:)), to: nil, from: nil)
                }
                .keyboardShortcut("b")
                Button("斜体") {
                    NSApp.sendAction(#selector(WriterTextView.toggleWriterItalic(_:)), to: nil, from: nil)
                }
                .keyboardShortcut("i")
            }
        }
    }
}

private struct DraftWindow: View {
    @Binding var document: DraftDocument
    @State private var failureMessage: String?

    var body: some View {
        EditorView(document: $document) { error in
            let message = error.localizedDescription
            Task { @MainActor in failureMessage = message }
        }
        .frame(minWidth: 500, minHeight: 400)
        .toolbar {
            Button {
                NSApp.sendAction(#selector(WriterTextView.toggleWriterBold(_:)), to: nil, from: nil)
            } label: {
                Label("粗体", systemImage: "bold")
            }
            Button {
                NSApp.sendAction(#selector(WriterTextView.toggleWriterItalic(_:)), to: nil, from: nil)
            } label: {
                Label("斜体", systemImage: "italic")
            }
        }
        .alert("无法处理文档", isPresented: Binding(
            get: { failureMessage != nil },
            set: { if !$0 { failureMessage = nil } }
        )) {
            Button("好", role: .cancel) { failureMessage = nil }
        } message: {
            Text(failureMessage ?? "")
        }
    }
}
