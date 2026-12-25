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
import Testing
@testable import IsiXHTTPServer

/// The PDF the portal answers the link of a series of documents with.
@Suite struct PortalSeriesDocumentsTests {

    /// A synthetic PDF with a page for each text.
    private func pdf(_ texts: String...) -> Data {
        let data = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 300, height: 200)
        let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
        for text in texts {
            context.beginPDFPage(nil)
            context.textPosition = CGPoint(x: 20, y: 100)
            let font = CTFontCreateWithName("Helvetica" as CFString, 14, nil)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])), context)
            context.endPDFPage()
        }
        context.closePDF()
        return data as Data
    }

    private func pages(_ data: Data?) -> [String]? {
        guard let document = data.flatMap(PDFDocument.init(data:)) else { return nil }
        return (0 ..< document.pageCount).map { (document.page(at: $0)?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    @Test func theFilesComeByInstanceNumberEachOnce() {
        #expect(PortalSeriesDocuments.files(of: [(10, "/c"), (2, "/b"), (1, "/a"), (3, "/b"), (nil, "/z"), (4, nil), (2, "/aa")]) == ["/a", "/aa", "/b", "/c", "/z"])
        #expect(PortalSeriesDocuments.files(of: []).isEmpty)
    }

    @Test func everyDocumentIsInTheAnswerInOrder() {
        #expect(pages(PortalSeriesDocuments.joined([pdf("first"), pdf("second", "second again"), pdf("third")]) { "\($0)" })
            == ["first", "second", "second again", "third"])
    }

    @Test func aDocumentAloneStaysAsItIs() {
        let alone = pdf("alone") + Data([0])
        #expect(PortalSeriesDocuments.joined([alone]) { "\($0)" } == alone)
        #expect(PortalSeriesDocuments.joined([Data("no PDF".utf8)]) { "\($0)" } == Data("no PDF".utf8))
        #expect(PortalSeriesDocuments.joined([nil]) { "\($0)" } == nil)
        #expect(PortalSeriesDocuments.joined([]) { "\($0)" } == nil)
    }

    @Test func aDocumentThatCannotBeOpenedDoesNotHideTheOthers() {
        let notice = { (number: Int) in "Document \(number) could not be opened." }
        #expect(pages(PortalSeriesDocuments.joined([pdf("first"), Data("no PDF".utf8), nil, pdf("last")], notice: notice))
            == ["first", "Document 2 could not be opened.", "Document 3 could not be opened.", "last"])
        #expect(PortalSeriesDocuments.joined([nil, Data()], notice: notice) == nil)
    }
}
