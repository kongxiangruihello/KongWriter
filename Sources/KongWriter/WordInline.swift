import AppKit
import CoreText

extension NSAttributedString.Key {
    static let wordInline = NSAttributedString.Key("KongWriter.WordInline")
}

/// A run delegate reserves an inline box. Core Text owns its metrics until
/// the final frame has been released, including deferred PDF drawing.
final class WordInline: NSObject {
    let image: CGImage?
    let note: Int?
    let font: NSFont
    let size: CGSize
    let rise: CGFloat

    init(size: CGSize, image: CGImage? = nil, note: Int? = nil, font: NSFont, rise: CGFloat = 0) {
        self.size = size
        self.image = image
        self.note = note
        self.font = font
        self.rise = rise
    }

    func install(on text: NSMutableAttributedString, at index: Int) {
        var callbacks = CTRunDelegateCallbacks(version: kCTRunDelegateCurrentVersion, dealloc: {
            Unmanaged<WordInline>.fromOpaque($0).release()
        }, getAscent: {
            Unmanaged<WordInline>.fromOpaque($0).takeUnretainedValue().size.height
        }, getDescent: { _ in 0 }, getWidth: {
            Unmanaged<WordInline>.fromOpaque($0).takeUnretainedValue().size.width
        })
        let retained = Unmanaged.passRetained(self)
        guard let delegate = CTRunDelegateCreate(&callbacks, retained.toOpaque()) else {
            retained.release()
            return
        }
        let range = NSRange(location: index, length: 1)
        text.addAttributes([.wordInline: self, NSAttributedString.Key(kCTRunDelegateAttributeName as String): delegate,
                            .foregroundColor: NSColor.clear, .baselineOffset: 0], range: range)
    }

    static func draw(_ frame: CTFrame, in context: CGContext, labels: [Int: String]) {
        context.textMatrix = .identity
        CTFrameDraw(frame, context)
        guard let lines = CTFrameGetLines(frame) as? [CTLine] else { return }
        let box = CTFrameGetPath(frame).boundingBox
        for (index, line) in lines.enumerated() {
            guard let runs = CTLineGetGlyphRuns(line) as? [CTRun] else { continue }
            for run in runs {
                guard let item = (CTRunGetAttributes(run) as NSDictionary)[NSAttributedString.Key.wordInline.rawValue] as? WordInline else { continue }
                var origin = CGPoint.zero
                CTFrameGetLineOrigins(frame, CFRange(location: index, length: 1), &origin)
                let offset = CTLineGetOffsetForStringIndex(line, CTRunGetStringRange(run).location, nil)
                let point = CGPoint(x: box.minX + origin.x + offset, y: box.minY + origin.y + item.rise)
                if let image = item.image {
                    context.draw(image, in: CGRect(origin: point, size: item.size))
                } else if let number = item.note {
                    let label = NSAttributedString(string: labels[number] ?? String(number),
                        attributes: [.font: item.font, .foregroundColor: NSColor.black])
                    context.textMatrix = .identity
                    context.textPosition = point
                    CTLineDraw(CTLineCreateWithAttributedString(label), context)
                }
            }
        }
    }
}
