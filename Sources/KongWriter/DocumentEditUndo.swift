import SwiftUI

@MainActor
final class DocumentEditUndo {
    private var binding: Binding<DraftDocument>
    private weak var undo: UndoManager?
    private let name: String

    init(binding: Binding<DraftDocument>, undo: UndoManager?, name: String) {
        self.binding = binding
        self.undo = undo
        self.name = name
    }

    func apply(_ next: DraftDocument) {
        let before = binding.wrappedValue
        if let undo {
            undo.registerUndo(withTarget: self) { target in
                MainActor.assumeIsolated { target.apply(before) }
            }
            undo.setActionName(name)
        }
        binding.wrappedValue = next
    }
}
