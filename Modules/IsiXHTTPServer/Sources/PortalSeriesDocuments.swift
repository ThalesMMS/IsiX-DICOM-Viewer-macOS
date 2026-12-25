//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import CoreText
import Foundation
import PDFKit

/// The documents of a series, PDFs or structured reports made into PDFs, as
/// the one PDF the web portal answers the link of the series with.
public enum PortalSeriesDocuments {
    /// The files of the images of a series by instance number, each once: a PDF
    /// of several pages may have an image for each of them.
    public static func files(of images: [(instanceNumber: Int?, file: String?)]) -> [String] {
        var found = Set<String>()
        return images.compactMap { image in image.file.map { (number: image.instanceNumber ?? .max, file: $0) } }
            .sorted { ($0.number, $0.file) < ($1.number, $1.file) }
            .map(\.file)
            .filter { found.insert($0).inserted }
    }

    /// The pages of all `documents`, in order. The bytes of a document that is
    /// alone stay as they are. One that cannot be opened has a page in its place
    /// with the text `notice` gives for its number, counted from 1. Nil when
    /// none can be opened.
    public static func joined(_ documents: [Data?], notice: (Int) -> String) -> Data? {
        guard documents.count != 1 else { return documents[0] }
        let opened = documents.map { data -> PDFDocument? in
            guard let document = data.flatMap(PDFDocument.init(data:)), !document.isLocked, document.pageCount > 0 else { return nil }
            return document
        }
        guard opened.contains(where: { $0 != nil }) else { return nil }
        // A page is read from the document it came from until the end.
        let sources = opened.enumerated().compactMap { $1 ?? page(saying: notice($0 + 1)) }
        let whole = PDFDocument()
        for source in sources {
            for index in 0 ..< source.pageCount {
                if let page = source.page(at: index) { whole.insert(page, at: whole.pageCount) }
            }
        }
        return withExtendedLifetime(sources) { whole.dataRepresentation() }
    }

    private static func page(saying text: String) -> PDFDocument? {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let consumer = CGDataConsumer(data: data), let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
        context.beginPDFPage(nil)
        let font = CTFontCreateUIFontForLanguage(.system, 16, nil) ?? CTFontCreateWithName("Helvetica" as CFString, 16, nil)
        let line = NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
        let area = CGPath(rect: box.insetBy(dx: 72, dy: 72), transform: nil)
        CTFrameDraw(CTFramesetterCreateFrame(CTFramesetterCreateWithAttributedString(line), CFRange(), area, nil), context)
        context.endPDFPage()
        context.closePDF()
        return PDFDocument(data: data as Data)
    }
}
