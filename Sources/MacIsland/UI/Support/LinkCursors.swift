import AppKit
import SwiftUI

/// Where the links sit in a block of Markdown text, so the island can show the pointing hand
/// over them and the arrow over the rest. SwiftUI's Text doesn't say where it drew a link, and
/// its own link cursor doesn't run while the island's app is inactive, so the same text is laid
/// out again with TextKit at the same width and font, and the result stretched to the height
/// SwiftUI gave the text.
enum LinkLayout {
    /// Each link's line pieces, in the text's own coordinates (top left at 0,0).
    static func rects(for text: AttributedString, width: CGFloat, height: CGFloat, fontSize: CGFloat,
                      lineSpacing: CGFloat, lineLimit: Int?) -> [CGRect] {
        guard width > 0, height > 0, text.runs.contains(where: { $0.link != nil }) else { return [] }
        let string = NSMutableAttributedString()
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = lineSpacing
        paragraph.lineBreakMode = .byWordWrapping
        var links: [NSRange] = []
        for run in text.runs {
            let piece = String(text[run.range].characters)
            let start = string.length
            string.append(NSAttributedString(string: piece, attributes: [
                .font: font(run.inlinePresentationIntent, size: fontSize),
                .paragraphStyle: paragraph,
            ]))
            if run.link != nil { links.append(NSRange(location: start, length: string.length - start)) }
        }
        let storage = NSTextStorage(attributedString: string)
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.maximumNumberOfLines = lineLimit ?? 0
        container.lineBreakMode = .byWordWrapping
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        // TextKit's lines differ from SwiftUI's by a fraction of a point each; stretching to the
        // real height keeps the last lines of a long reply on their links.
        let used = layout.usedRect(for: container).height - (layout.extraLineFragmentRect.height)
        let scale = used > 0 ? height / max(used - lineSpacing, 1) : 1
        var rects: [CGRect] = []
        for range in links {
            let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            layout.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                                           in: container) { rect, _ in
                guard rect.width > 0 else { return }
                let line = CGRect(x: rect.minX, y: rect.minY * scale, width: rect.width, height: (rect.height - lineSpacing) * scale)
                rects.append(line.intersection(CGRect(x: 0, y: 0, width: width, height: height)))
            }
        }
        return rects.filter { !$0.isEmpty }
    }

    private static func font(_ intent: InlinePresentationIntent?, size: CGFloat) -> NSFont {
        let intent = intent ?? []
        let weight: NSFont.Weight = intent.contains(.stronglyEmphasized) ? .semibold : .regular
        var font = intent.contains(.code) ? NSFont.monospacedSystemFont(ofSize: size, weight: weight)
            : NSFont.systemFont(ofSize: size, weight: weight)
        if intent.contains(.emphasized) { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
        return font
    }
}

extension View {
    /// Pointing hand over the text's links, the arrow over the rest of it.
    func linkCursors(_ text: AttributedString, fontSize: CGFloat, lineSpacing: CGFloat, lineLimit: Int? = nil) -> some View {
        background(
            GeometryReader { geo in
                let frame = geo.frame(in: .named(IslandModel.coordinateSpace))
                let rects = LinkLayout.rects(for: text, width: geo.size.width, height: geo.size.height, fontSize: fontSize,
                                             lineSpacing: lineSpacing, lineLimit: lineLimit)
                Color.clear.preference(
                    key: CursorRegionsKey.self,
                    value: rects.map { CursorRegion(rect: $0.offsetBy(dx: frame.minX, dy: frame.minY), kind: .hand) }
                )
            }
        )
    }
}
