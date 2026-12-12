import SwiftUI

enum FileTags {
    static func parse(_ input: String) -> [String] {
        var seen = Set<String>()
        return input.components(separatedBy: CharacterSet(charactersIn: ",，;；、\n")).compactMap {
            let tag = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            return !tag.isEmpty && seen.insert(tag.lowercased()).inserted ? tag : nil
        }
    }
}

struct FileTagSheet: View {
    let url: URL
    @ObservedObject private var workspace = WriterWorkspace.shared
    @Environment(\.dismiss) private var dismiss
    @State private var value = ""
    @FocusState private var editing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("编辑标签", systemImage: "tag").font(.headline)
            Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
            TextField("用逗号分隔多个标签", text: $value, axis: .vertical)
                .lineLimit(2...5).focused($editing)
            Text("标签仅用于本机整理文稿。清空后保存可移除全部标签。")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                if !workspace.allTags.isEmpty {
                    Menu("已有标签") {
                        ForEach(workspace.allTags, id: \.self) { tag in
                            let tags = FileTags.parse(value)
                            let selected = tags.contains { $0.lowercased() == tag.lowercased() }
                            Button {
                                let next = selected ? tags.filter { $0.lowercased() != tag.lowercased() } : tags + [tag]
                                value = next.joined(separator: "，")
                            } label: {
                                Label(tag, systemImage: selected ? "checkmark" : "tag")
                            }
                        }
                    }.fixedSize()
                }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") { workspace.setTags(value, for: url); dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width: 400)
        .onAppear {
            value = workspace.entry(for: url)?.tagNames.joined(separator: "，") ?? ""
            editing = true
        }
    }
}
