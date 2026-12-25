//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation

/// The document of a request, made once its bytes are known to be safe to make
/// one of.
///
/// An XMLDocument is a tree, and reading or releasing one goes down it by
/// recursion: a body of a few tens of kilobytes with thousands of elements one
/// inside another runs over the stack of the connection's thread and takes the
/// application down, which nothing can catch. So a pass that keeps no tree goes
/// over the bytes first and stops at the first element too deep.
///
/// It also expands the entities a document type declares: one that names a
/// file becomes the file's text, which a fault quotes back, and a few that name
/// one another become gigabytes. XML-RPC has no document type, so a request
/// with one is refused. The pass stops at the first entity declared inside the
/// request, before anything is expanded. It is not told of one that names a
/// file, nor of an empty document type: the document, which never loads what is
/// outside it, has them.
public enum XMLRPCRequestDocument {
    /// The document of `body`. An `XMLRPCCodingError` is a request refused for
    /// what it has; any other error is the parser's, over a body that is not
    /// XML or not all there.
    public static func document(of body: Data) throws -> XMLDocument {
        let scan = Scan()
        let parser = XMLParser(data: body)
        parser.delegate = scan
        let isWellFormed = parser.parse()
        if let refusal = scan.refusal { throw refusal }
        // What stopped the pass stops the document too, at the same place: it
        // is made for the parser's description, and never answered.
        let document = try XMLDocument(data: body, options: .nodeLoadExternalEntitiesNever)
        guard document.dtd == nil else { throw XMLRPCCodingError.generic(hasDocumentType) }
        guard isWellFormed else { throw XMLRPCCodingError.generic("the request is not well-formed XML") }
        return document
    }

    private static let hasDocumentType = "the request has a document type declaration (DOCTYPE), which XML-RPC does not have"

    /// The pass's delegate, used on the parsing thread only.
    private final class Scan: NSObject, XMLParserDelegate {
        private(set) var refusal: XMLRPCCodingError?
        private var depth = 0

        private func refuse(_ parser: XMLParser, _ reason: String) {
            if refusal == nil { refusal = .generic(reason) }
            parser.abortParsing()
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                    qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            depth += 1
            if depth > XMLRPCValueCoder.maximumElementDepth {
                refuse(parser, "the request has more than \(XMLRPCValueCoder.maximumNesting) values one inside another")
            }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            depth -= 1
        }

        func parser(_ parser: XMLParser, foundInternalEntityDeclarationWithName name: String, value: String?) {
            refuse(parser, XMLRPCRequestDocument.hasDocumentType)
        }

        func parser(_ parser: XMLParser, foundExternalEntityDeclarationWithName name: String, publicID: String?, systemID: String?) {
            refuse(parser, XMLRPCRequestDocument.hasDocumentType)
        }
    }
}
