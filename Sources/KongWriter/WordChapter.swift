import AppKit

struct WordChapter: Equatable {
    enum Edit: Equatable {
        case move(Int, Int)
        case level(Int, Int)
    }
    let depths: [Int]
    let edit: Edit

    static func end(_ index: Int, in levels: [Int]) -> Int {
        var stop = index + 1
        while stop < levels.count && levels[stop] > levels[index] { stop += 1 }
        return stop
    }

    static func siblings(_ i: Int, _ j: Int, in levels: [Int]) -> Bool {
        guard i != j, levels.indices.contains(i), levels.indices.contains(j), levels[i] == levels[j] else { return false }
        return !levels[min(i,j)...max(i,j)].contains { $0 < levels[i] }
    }

    @MainActor
    func apply(to body: XMLElement) throws -> Set<Int> {
        let children = body.children ?? []
        let nodes = children.compactMap { $0 as? XMLElement }.filter {
            $0.uri == DocxTransfer.wordNamespace && $0.localName == "p" && WordStructure.level($0) > 0
        }
        guard nodes.map({ WordStructure.level($0) }) == depths else {
            throw WordTransferError.incompatible("大纲包含空标题、嵌套或特殊样式，请先检查正文标题。")
        }
        switch edit {
        case let .level(i, delta):
            guard nodes.indices.contains(i), abs(delta) == 1 else { throw WordTransferError.malformed }
            var needed = Set<Int>()
            for k in i..<Self.end(i, in: depths) {
                let depth = depths[k] + delta
                guard (1...3).contains(depth) else {
                    throw WordTransferError.incompatible("调整后会超出标题 1 至 3 的范围。")
                }
                try WordFormat.style("Heading\(depth)", depth).apply(to: nodes[k])
                needed.insert(depth)
            }
            return needed
        case let .move(i, j):
            guard Self.siblings(i, j, in: depths) else {
                throw WordTransferError.incompatible("请拖到同一父标题下的同级标题。")
            }
            let limit = children.firstIndex { $0.localName == "sectPr" } ?? children.count
            func boundary(_ k: Int) -> Int { k == nodes.count ? limit : nodes[k].index }
            let start = boundary(i), stop = boundary(Self.end(i, in: depths))
            let dest = boundary(i < j ? Self.end(j, in: depths) : j)
            guard start < stop, stop <= limit, dest <= limit else { throw WordTransferError.malformed }
            // Never split Word fields, bookmarks, revision ranges or section properties.
            for case let element as XMLElement in children[min(start,dest)..<max(stop,dest)] {
                guard element.uri == DocxTransfer.wordNamespace, ["p","tbl"].contains(element.localName ?? ""),
                      try element.nodes(forXPath: ".//*[local-name()='sectPr' or local-name()='fldChar' or local-name()='bookmarkStart' or local-name()='bookmarkEnd' or contains(local-name(),'RangeStart') or contains(local-name(),'RangeEnd') or local-name()='permStart' or local-name()='permEnd']").isEmpty
                else { throw WordTransferError.incompatible("移动范围含分节、书签、复杂域或受保护内容，已保留原文。") }
            }
            let block = Array(children[start..<stop])
            for node in block { node.detach() }
            let target = dest > start ? dest - block.count : dest
            for (offset, node) in block.enumerated() { body.insertChild(node, at: target + offset) }
            return []
        }
    }
}
