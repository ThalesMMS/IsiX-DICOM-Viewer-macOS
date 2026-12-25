//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is part of a fork of Horos (https://github.com/ThalesMMS/horos).
//
//  It is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import AppKit
import IsiXDatabase

/// RTF and RTFD reports as PDF, drawn by the app itself.
///
/// The conversion used to run /System/Library/Printers/Libraries/convert, gone since OS X 10.8, or
/// else cupsfilter, which on macOS 27 has no filter from text/rtf to application/pdf: it exited 1
/// and left the PDF the app had created empty, and every caller went on with it - the PDF export,
/// the DICOM PDF, the web portal, a burnt medium.
///
/// The report is read with NSAttributedString and laid out by TextKit in pages of the document's
/// own paper size and margins (the RTF defaults when it has none), then drawn as text into a PDF
/// context. The PDF replaces the destination only once it is complete and readable.
///
/// NSAttributedString leaves the headers, the footers and the pictures of an
/// RTF out without an error. `RichTextParts` gives them back: the headers and
/// the footers are drawn on each page, with their page numbers, and the PNG and
/// JPEG pictures in their place in the text. A report with a part that is not
/// drawn - a WMF picture, a text box - is refused, and the error names it: a
/// report without a figure or a signature is not sent as if it were whole.
@objc(HorosRichTextReportPDF)
public final class RichTextReportPDF: NSObject {
    /// RTF's defaults: US Letter, 1.25 in left and right, 1 in top and bottom.
    private static let defaultPaper = NSSize(width: 612, height: 792)
    private static let defaultMargins = (left: CGFloat(90), right: CGFloat(90), top: CGFloat(72), bottom: CGFloat(72))
    fileprivate static let pageLimit = 5000

    @objc(convertReportAtPath:toPDFAtPath:error:)
    public static func convert(reportPath: String, toPDFAtPath pdfPath: String) throws {
        let source = URL(fileURLWithPath: reportPath)
        let format = source.pathExtension.lowercased()
        let type: NSAttributedString.DocumentType = format == "txt" ? .plain : (format == "rtfd" ? .rtfd : .rtf)
        var attributes: NSDictionary?
        let read: NSAttributedString
        var parts: RichTextParts?
        do {
            if type == .plain {
                read = NSAttributedString(string: try plainText(at: source))
            } else if type == .rtf {
                let rtf = try Data(contentsOf: source)
                parts = RichTextParts(rtf: rtf)
                read = try NSAttributedString(data: parts?.body?.rtf ?? rtf, options: [.documentType: type], documentAttributes: &attributes)
            } else {
                read = try NSAttributedString(url: source, options: [.documentType: type], documentAttributes: &attributes)
            }
        } catch {
            throw failure(String(format: NSLocalizedString("The report could not be read as %@: %@", comment: ""),
                                 format.uppercased(), error.localizedDescription))
        }
        if let parts, !parts.undrawable.isEmpty { throw missing(parts.undrawable) }

        var paper = (attributes?[NSAttributedString.DocumentAttributeKey.paperSize] as? NSValue)?.sizeValue ?? defaultPaper
        var margins = defaultMargins
        if let value = attributes?[NSAttributedString.DocumentAttributeKey.leftMargin] as? NSNumber { margins.left = CGFloat(value.doubleValue) }
        if let value = attributes?[NSAttributedString.DocumentAttributeKey.rightMargin] as? NSNumber { margins.right = CGFloat(value.doubleValue) }
        if let value = attributes?[NSAttributedString.DocumentAttributeKey.topMargin] as? NSNumber { margins.top = CGFloat(value.doubleValue) }
        if let value = attributes?[NSAttributedString.DocumentAttributeKey.bottomMargin] as? NSNumber { margins.bottom = CGFloat(value.doubleValue) }
        var area = NSSize(width: paper.width - margins.left - margins.right, height: paper.height - margins.top - margins.bottom)
        if paper.width < 72 || paper.height < 72 || area.width < 36 || area.height < 36 {
            paper = defaultPaper
            margins = defaultMargins
            area = NSSize(width: paper.width - margins.left - margins.right, height: paper.height - margins.top - margins.bottom)
        }

        // A header or a footer that is taller than its margin takes from the text.
        let edges = PageEdges(parts: parts, width: area.width)
        func space(onPage page: Int) throws -> (top: CGFloat, height: CGFloat) {
            let header = try edges.height(.header, page: page), footer = try edges.height(.footer, page: page)
            let top = max(margins.top, header > 0 ? edges.headerDistance + header : 0)
            let bottom = max(margins.bottom, footer > 0 ? edges.footerDistance + footer : 0)
            return (top, paper.height - top - bottom)
        }

        // The pictures fit the lowest page: the first, one that is odd or one that is even.
        let text = NSMutableAttributedString(attributedString: read)
        if let pictures = parts?.body?.pictures, !pictures.isEmpty {
            let height = try (0..<3).map { try space(onPage: $0).height }.min() ?? area.height
            try place(pictures, in: text, fitting: NSSize(width: area.width, height: height))
        }

        // One text container a page, until every glyph has one.
        let storage = NSTextStorage(attributedString: text)
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        var pages: [NSRange] = [], tops: [CGFloat] = []
        repeat {
            let space = try space(onPage: pages.count)
            guard space.height > 0 else { throw tooLarge() }
            tops.append(space.top)
            let container = NSTextContainer(size: NSSize(width: area.width, height: space.height))
            layout.addTextContainer(container)
            let range = layout.glyphRange(for: container)
            if range.length == 0 && NSMaxRange(range) < layout.numberOfGlyphs || pages.count >= pageLimit {
                throw tooLarge()
            }
            pages.append(range)
        } while NSMaxRange(pages[pages.count - 1]) < layout.numberOfGlyphs

        // With the count of pages, which a header may say.
        let headers = try pages.indices.map { try edges.text(.header, page: $0, of: pages.count) }
        let footers = try pages.indices.map { try edges.text(.footer, page: $0, of: pages.count) }

        let destination = URL(fileURLWithPath: pdfPath)
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".horos-report-\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: temporary) }
        var box = CGRect(origin: .zero, size: paper)
        guard let context = CGContext(temporary as CFURL, mediaBox: &box, [kCGPDFContextCreator: "IsiX DICOM Viewer"] as CFDictionary) else {
            throw failure(String(format: NSLocalizedString("The PDF could not be created at %@.", comment: ""), pdfPath))
        }
        // The page is white paper whatever the appearance of the application. A
        // report may name a colour of the system, as macOS writes for text
        // typed in a plain text view, and that colour has its value only when
        // it is drawn: in dark mode it came out white on the page.
        (NSAppearance(named: .aqua) ?? NSAppearance.currentDrawing()).performAsCurrentDrawingAppearance {
            let previous = NSGraphicsContext.current
            for (page, range) in pages.enumerated() {
                context.beginPDFPage(nil)
                context.saveGState()
                // TextKit draws top-down: a flipped page, and a context that says so.
                context.translateBy(x: 0, y: paper.height)
                context.scaleBy(x: 1, y: -1)
                NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
                let origin = NSPoint(x: margins.left, y: tops[page])
                layout.drawBackground(forGlyphRange: range, at: origin)
                layout.drawGlyphs(forGlyphRange: range, at: origin)
                headers[page]?.draw(at: NSPoint(x: margins.left, y: edges.headerDistance))
                if let footer = footers[page] {
                    footer.draw(at: NSPoint(x: margins.left, y: paper.height - edges.footerDistance - footer.height))
                }
                NSGraphicsContext.current = previous
                context.restoreGState()
                context.endPDFPage()
            }
        }
        context.closePDF()

        guard let written = CGPDFDocument(temporary as CFURL), written.numberOfPages == pages.count else {
            throw failure(String(format: NSLocalizedString("The PDF written for the report is not readable: %@", comment: ""), reportPath))
        }
        do {
            if FileManager.default.fileExists(atPath: pdfPath) {
                _ = try FileManager.default.replaceItemAt(destination, withItemAt: temporary)
            } else {
                try FileManager.default.moveItem(at: temporary, to: destination)
            }
        } catch {
            throw failure(String(format: NSLocalizedString("The PDF could not be saved at %@: %@", comment: ""), pdfPath, error.localizedDescription))
        }
    }

    /// The text of a TXT report. A file with accents in the 8 bits of Windows
    /// has nothing that says so, and the system reads it as no encoding at all:
    /// it is read as Windows-1252, which has the letters of Latin-1. What has
    /// control characters there is no text.
    private static func plainText(at source: URL) throws -> String {
        func isText(_ text: String, allowing: (Unicode.Scalar) -> Bool) -> Bool {
            text.unicodeScalars.allSatisfy { $0.properties.generalCategory != .control || allowing($0) }
        }
        var encoding = String.Encoding.utf8
        do {
            let text = try String(contentsOf: source, usedEncoding: &encoding)
            guard !text.unicodeScalars.contains("\0") else { throw CocoaError(.fileReadCorruptFile) }
            return text
        } catch {
            guard let data = try? Data(contentsOf: source), let text = String(data: data, encoding: .windowsCP1252),
                  isText(text, allowing: { "\t\n\r\u{0C}".unicodeScalars.contains($0) }) else { throw error }
            return text
        }
    }

    /// Puts each picture in the place of its mark, as large as the report says
    /// and no larger than `area` takes with a line of text under it.
    fileprivate static func place(_ pictures: [(mark: String, picture: RichTextParts.Picture)], in text: NSMutableAttributedString,
                                  fitting area: NSSize) throws {
        for (mark, picture) in pictures {
            let range = (text.string as NSString).range(of: mark)
            guard range.location != NSNotFound, let (image, size) = drawn(picture) else { throw missing([.pictures]) }
            // TextKit keeps 5 points free at each end of a line.
            let scale = min(1, (area.width - 10) / size.width, max(area.height - 36, 18) / size.height)
            let attachment = NSTextAttachment()
            attachment.image = image
            attachment.bounds = CGRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale)
            let place = NSMutableAttributedString(attributedString: text.attributedSubstring(from: range))
            place.mutableString.setString("\u{fffc}")
            place.addAttribute(.attachment, value: attachment, range: NSRange(location: 0, length: 1))
            text.replaceCharacters(in: range, with: place)
            // In lines of an exact height the picture would be drawn over the others.
            let line = (text.string as NSString).paragraphRange(for: NSRange(location: range.location, length: 1))
            if let style = text.attribute(.paragraphStyle, at: line.location, effectiveRange: nil) as? NSParagraphStyle, style.maximumLineHeight > 0,
               let free = style.mutableCopy() as? NSMutableParagraphStyle {
                free.maximumLineHeight = 0
                text.addAttribute(.paragraphStyle, value: free, range: line)
            }
        }
    }

    /// The picture without what the report cuts from it, and its size in points.
    private static func drawn(_ picture: RichTextParts.Picture) -> (NSImage, NSSize)? {
        guard let bitmap = NSBitmapImageRep(data: picture.data), let whole = bitmap.cgImage else { return nil }
        let size = picture.size ?? bitmap.size
        let crop = picture.crop
        // A negative crop is a border, which stays white.
        let kept = CGRect(x: max(crop.left, 0) / size.width, y: max(crop.top, 0) / size.height,
                          width: 1 - (max(crop.left, 0) + max(crop.right, 0)) / size.width,
                          height: 1 - (max(crop.top, 0) + max(crop.bottom, 0)) / size.height)
        guard kept.width > 0, kept.height > 0,
              let image = whole.cropping(to: CGRect(x: kept.minX * CGFloat(whole.width), y: kept.minY * CGFloat(whole.height),
                                                    width: kept.width * CGFloat(whole.width), height: kept.height * CGFloat(whole.height))) else { return nil }
        let drawn = NSSize(width: size.width * kept.width * picture.scale.width, height: size.height * kept.height * picture.scale.height)
        guard drawn.width >= 1, drawn.height >= 1 else { return nil }
        return (NSImage(cgImage: image, size: drawn), drawn)
    }

    /// The refusal of a report with parts that are not drawn, by their names.
    private static func missing(_ parts: [RichTextParts.Undrawable]) -> NSError {
        let names = parts.map { part in
            switch part {
            case .pictures: NSLocalizedString("pictures that are not PNG or JPEG", comment: "Part of an RTF report that cannot be drawn")
            case .shapes: NSLocalizedString("shapes or text boxes", comment: "Part of an RTF report that cannot be drawn")
            case .objects: NSLocalizedString("objects of other applications", comment: "Part of an RTF report that cannot be drawn")
            case .footnotes: NSLocalizedString("footnotes", comment: "Part of an RTF report that cannot be drawn")
            case .sectionHeaders: NSLocalizedString("headers or footers that change between sections", comment: "Part of an RTF report that cannot be drawn")
            }
        }
        return failure(String(format: NSLocalizedString("The report has parts that cannot be drawn in the PDF: %@. No PDF was made, so that nothing is left out. Save the report as PDF in the application it was written in, and attach that PDF.", comment: "RTF report; followed by the names of the parts"),
                              names.formatted(.list(type: .and))))
    }

    private static func tooLarge() -> NSError {
        failure(NSLocalizedString("The report could not be laid out in pages: part of it does not fit a page.", comment: ""))
    }

    private static func failure(_ description: String) -> NSError {
        NSError(domain: "HorosReportPDF", code: 1, userInfo: [NSLocalizedDescriptionKey: description])
    }
}

/// The headers and the footers of the pages of one report, laid out.
private final class PageEdges {
    /// One of them, as tall as its text.
    struct Text {
        let storage: NSTextStorage
        let layout: NSLayoutManager
        let height: CGFloat

        func draw(at origin: NSPoint) {
            let glyphs = NSRange(location: 0, length: layout.numberOfGlyphs)
            layout.drawBackground(forGlyphRange: glyphs, at: origin)
            layout.drawGlyphs(forGlyphRange: glyphs, at: origin)
        }
    }

    private let parts: RichTextParts?
    private let width: CGFloat
    /// By its RTF: that of most pages is the same.
    private var made: [Data: Text] = [:]

    init(parts: RichTextParts?, width: CGFloat) {
        self.parts = parts
        self.width = width
    }

    var headerDistance: CGFloat { CGFloat(parts?.headerDistance ?? 0) }
    var footerDistance: CGFloat { CGFloat(parts?.footerDistance ?? 0) }

    /// The height on `page` before the count of pages is known: that of as
    /// many pages as a report may have.
    func height(_ edge: RichTextParts.Edge, page: Int) throws -> CGFloat {
        try text(edge, page: page, of: RichTextReportPDF.pageLimit)?.height ?? 0
    }

    func text(_ edge: RichTextParts.Edge, page: Int, of count: Int) throws -> Text? {
        guard let piece = parts?.piece(edge, page: page, of: count) else { return nil }
        if let text = made[piece.rtf] { return text }
        let read = NSMutableAttributedString(attributedString: try NSAttributedString(data: piece.rtf, options: [.documentType: NSAttributedString.DocumentType.rtf],
                                                                                      documentAttributes: nil))
        // The end of the last paragraph is not a line of its own.
        if read.string.hasSuffix("\n") { read.deleteCharacters(in: NSRange(location: read.length - 1, length: 1)) }
        guard read.length > 0 else { return nil }
        try RichTextReportPDF.place(piece.pictures, in: read, fitting: NSSize(width: width, height: 400))
        let storage = NSTextStorage(attributedString: read), layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
        layout.addTextContainer(container)
        layout.ensureLayout(for: container)
        let text = Text(storage: storage, layout: layout, height: layout.usedRect(for: container).height.rounded(.up))
        made[piece.rtf] = text
        return text
    }
}
