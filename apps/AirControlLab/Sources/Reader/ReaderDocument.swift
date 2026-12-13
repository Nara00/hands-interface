import AppKit
import IOSurface
import CoreGraphics
import CoreText
import Foundation

/// A document the Reader shows: its pages' sizes (all the logic needs) and, for drawing, the PDF they come from.
/// Page coordinates everywhere in the Reader: points of the page as shown upright, origin at its top left, y down.
final class ReaderDocument: @unchecked Sendable {
    let title: String
    let pageSizes: [CGSize]
    let pdf: CGPDFDocument?

    init(title: String, pageSizes: [CGSize]) {
        self.title = title; self.pageSizes = pageSizes; pdf = nil
    }

    init(title: String, pdf: CGPDFDocument) {
        self.title = title
        self.pdf = pdf
        pageSizes = (0..<pdf.numberOfPages).compactMap { i in
            guard let page = pdf.page(at: i + 1) else { return nil }
            let box = page.getBoxRect(.cropBox)
            let turned = abs(page.rotationAngle) % 180 == 90
            return turned ? CGSize(width: box.height, height: box.width) : box.size
        }
    }

    /// Renders (part of) a page into an image, `scale` pixels per page point. `region`: page coordinates (y down),
    /// the whole page when nil. Off the main thread; one thread at a time per document.
    ///
    /// The image is an IOSurface: a layer shows it without Core Animation copying it on the main thread (a 16 MB
    /// CGImage handed to a layer cost a missed frame each time a page arrived).
    static func render(_ pdf: CGPDFDocument, page index: Int, pageSize: CGSize, scale: CGFloat, region: CGRect? = nil) -> IOSurface? {
        guard let page = pdf.page(at: index + 1) else { return nil }
        let r = region ?? CGRect(origin: .zero, size: pageSize)
        let w = Int((r.width * scale).rounded()), h = Int((r.height * scale).rounded())
        guard w > 0, h > 0, w * h <= 40_000_000,
              let surface = IOSurface(properties: [.width: w, .height: h, .bytesPerElement: 4,
                                                   .pixelFormat: 0x4247_5241 /* 'BGRA' */])
        else { return nil }
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        surface.lock(options: [], seed: nil)
        defer { surface.unlock(options: [], seed: nil) }
        guard let ctx = CGContext(data: surface.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: surface.bytesPerRow,
                                  space: srgb,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        if let plist = srgb.copyPropertyList() { IOSurfaceSetValue(surface, kIOSurfaceColorSpace, plist) }
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.interpolationQuality = .high
        ctx.scaleBy(x: scale, y: scale)
        // the bitmap is y up: the region's bottom edge (page y down) sits at the bitmap's bottom
        ctx.translateBy(x: -r.minX, y: -(pageSize.height - r.maxY))
        ctx.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: pageSize), rotate: 0, preserveAspectRatio: true))
        ctx.drawPDFPage(page)
        ctx.flush()
        return surface
    }
}

// MARK: - The default document: the project's own pages

extension ReaderDocument {
    static let defaultPageSize = CGSize(width: 540, height: 720)

    /// The repository's README, the app's README and the research digest, laid out as a book of pages. Our own
    /// text, nothing downloaded. A short built-in text when the repository is not found.
    static func makeDefault(repo: URL?) -> ReaderDocument {
        var sources: [String] = []
        if let repo {
            for rel in ["README.md", "apps/AirControlLab/README.md", "docs/research/results/DIGEST.md"] {
                if let s = try? String(contentsOf: repo.appendingPathComponent(rel), encoding: .utf8) { sources.append(s) }
            }
        }
        if sources.isEmpty { sources = [builtIn] }
        let text = Markdown.attributed(intro + "\n\n" + sources.joined(separator: "\n\n"))
        let data = pdfData(text, footer: "Air Control · Reader")
        guard let provider = CGDataProvider(data: data as CFData), let pdf = CGPDFDocument(provider) else {
            return ReaderDocument(title: "Air Control", pageSizes: [defaultPageSize])
        }
        return ReaderDocument(title: "Air Control: the project's own pages", pdf: pdf)
    }

    private static let intro = """
    # Air Control Reader

    Grab the page and move your hand to scroll it; open your fingers while moving and it glides. Two hands pinching zoom it. \
    The tools on the left mark the page: a pen, a highlighter, and a spoken note that is turned into text on this Mac. \
    The buttons on the right turn the pages, so a cook with a recipe or a musician with a score never has to touch the Mac.

    What follows are this project's own documents: the repository's README, the lab app's README and the digest of the research.
    """

    private static let builtIn = """
    # Air Control

    A spatial input layer for macOS: an iPhone lying on the desk tracks the hands at 240 frames a second and the Mac turns \
    them into pointing, grabbing, throwing and drawing.

    ## Reading with your hands

    - Pinch and move to scroll; let go while moving to glide.
    - Two hands pinching zoom about the point between them.
    - Pen and highlighter mark the page; the marks stay on the page as it moves.
    - A note listens to you and writes what you say, on this Mac only.
    """

    /// Lays the text out in pages with CoreText and writes them as a PDF.
    static func pdfData(_ text: NSAttributedString, footer: String) -> Data {
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: defaultPageSize)
        guard let consumer = CGDataConsumer(data: data as CFMutableData), let ctx = CGContext(consumer: consumer, mediaBox: &box, nil)
        else { return Data() }
        let setter = CTFramesetterCreateWithAttributedString(text as CFAttributedString)
        let body = CGRect(x: 50, y: 58, width: box.width - 100, height: box.height - 58 - 54)
        let footFont = NSFont.systemFont(ofSize: 8.5, weight: .medium)
        var start = 0, number = 0
        while start < text.length, number < 400 {
            number += 1
            ctx.beginPDFPage(nil)
            let frame = CTFramesetterCreateFrame(setter, CFRange(location: start, length: 0), CGPath(rect: body, transform: nil), nil)
            CTFrameDraw(frame, ctx)
            let shown = CTFrameGetVisibleStringRange(frame).length
            // footer: a hairline and the page number
            ctx.setStrokeColor(CGColor(gray: 0.8, alpha: 1)); ctx.setLineWidth(0.5)
            ctx.move(to: CGPoint(x: body.minX, y: 40)); ctx.addLine(to: CGPoint(x: body.maxX, y: 40)); ctx.strokePath()
            let foot = NSAttributedString(string: "\(footer)   \(number)", attributes: [.font: footFont, .foregroundColor: NSColor(white: 0.5, alpha: 1)])
            let line = CTLineCreateWithAttributedString(foot)
            let width = CTLineGetTypographicBounds(line, nil, nil, nil)
            ctx.textPosition = CGPoint(x: body.maxX - width, y: 26)
            CTLineDraw(line, ctx)
            ctx.endPDFPage()
            guard shown > 0 else { break }
            start += shown
        }
        ctx.closePDF()
        return data as Data
    }
}

/// Just enough Markdown for our own documents: headings, paragraphs, bullets, code blocks, tables (as lines),
/// **bold**, `code` and [links](...) (their text).
enum Markdown {
    static func attributed(_ source: String) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let serif = NSFont.systemFont(ofSize: 12.5).fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: 12.5) }
            ?? NSFont.systemFont(ofSize: 12.5)
        let ink = NSColor(white: 0.1, alpha: 1)
        func style(_ spacingBefore: CGFloat, _ after: CGFloat, indent: CGFloat = 0, line: CGFloat = 2.5) -> NSParagraphStyle {
            let p = NSMutableParagraphStyle()
            p.paragraphSpacingBefore = spacingBefore; p.paragraphSpacing = after; p.lineSpacing = line
            p.headIndent = indent; p.firstLineHeadIndent = indent > 0 ? indent - 12 : 0
            if indent > 0 { p.tabStops = [NSTextTab(textAlignment: .left, location: indent)] }
            return p
        }
        let bodyStyle = style(0, 7)
        func add(_ text: String, font: NSFont, color: NSColor = ink, paragraph: NSParagraphStyle) {
            out.append(inline(text, font: font, color: color, paragraph: paragraph))
            out.append(NSAttributedString(string: "\n", attributes: [.font: font, .paragraphStyle: paragraph]))
        }
        var paragraph: [String] = []
        func flush() {
            guard !paragraph.isEmpty else { return }
            add(paragraph.joined(separator: " "), font: serif, paragraph: bodyStyle)
            paragraph = []
        }
        var inCode = false
        let mono = NSFont.monospacedSystemFont(ofSize: 9.5, weight: .regular)
        for raw in source.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") { flush(); inCode.toggle(); continue }
            if inCode {
                add(raw.isEmpty ? " " : raw, font: mono, color: NSColor(red: 0.2, green: 0.25, blue: 0.4, alpha: 1), paragraph: style(0, 0, line: 1))
                continue
            }
            if line.isEmpty { flush(); continue }
            if line.hasPrefix("#") {
                flush()
                let level = line.prefix(while: { $0 == "#" }).count
                let text = line.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)
                let size: CGFloat = level == 1 ? 24 : (level == 2 ? 17 : 14)
                add(text, font: .systemFont(ofSize: size, weight: level == 1 ? .heavy : .bold), color: NSColor(white: 0.04, alpha: 1),
                    paragraph: style(level == 1 ? 20 : 14, level == 1 ? 10 : 6, line: 1))
                continue
            }
            if line.hasPrefix("|") {
                flush()
                let cells = line.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                if cells.allSatisfy({ $0.allSatisfy { "-: ".contains($0) } }) { continue }
                add("•\t" + cells.joined(separator: " — "), font: serif, paragraph: style(0, 4, indent: 16))
                continue
            }
            if let bullet = ["- ", "* ", "+ "].first(where: { line.hasPrefix($0) }) {
                flush()
                add("•\t" + line.dropFirst(bullet.count), font: serif, paragraph: style(0, 4, indent: 16))
                continue
            }
            if let dot = line.firstIndex(of: "."), line[..<dot].allSatisfy(\.isNumber), !line[..<dot].isEmpty,
               line[line.index(after: dot)...].hasPrefix(" ") {
                flush()
                add(String(line[..<dot]) + ".\t" + String(line[line.index(dot, offsetBy: 2)...]), font: serif, paragraph: style(0, 4, indent: 18))
                continue
            }
            paragraph.append(line)
        }
        flush()
        return out
    }

    /// `**bold**`, `` `code` `` and `[text](link)` inside a line.
    private static func inline(_ s: String, font: NSFont, color: NSColor, paragraph: NSParagraphStyle) -> NSAttributedString {
        var text = s
        // links: keep their text
        while let open = text.range(of: "]("), let start = text[..<open.lowerBound].lastIndex(of: "["),
              let close = text[open.upperBound...].firstIndex(of: ")") {
            let label = text[text.index(after: start)..<open.lowerBound]
            text.replaceSubrange(start...close, with: label)
        }
        let out = NSMutableAttributedString()
        let bold = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
        let code = NSFont.monospacedSystemFont(ofSize: font.pointSize * 0.86, weight: .regular)
        var isBold = false, isCode = false
        var run = ""
        func emit() {
            guard !run.isEmpty else { return }
            let f = isCode ? code : (isBold ? bold : font)
            out.append(NSAttributedString(string: run, attributes: [.font: f, .foregroundColor: isCode ? NSColor(red: 0.15, green: 0.25, blue: 0.5, alpha: 1) : color,
                                                                     .paragraphStyle: paragraph]))
            run = ""
        }
        var i = text.startIndex
        while i < text.endIndex {
            if !isCode, text[i...].hasPrefix("**") { emit(); isBold.toggle(); i = text.index(i, offsetBy: 2); continue }
            if text[i] == "`" { emit(); isCode.toggle(); i = text.index(after: i); continue }
            run.append(text[i]); i = text.index(after: i)
        }
        emit()
        return out
    }
}
