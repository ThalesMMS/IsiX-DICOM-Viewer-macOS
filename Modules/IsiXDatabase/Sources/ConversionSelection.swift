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

/// The files the user asked to compress or to decompress where they are, apart:
/// those of the database folder, which the database owns, and those it only
/// links to, which stay in a folder of the user's and which the conversion
/// would replace there.
public struct ConversionSelection: Sendable {
    /// A file of the selection and what its database knows of it.
    public struct File: Sendable {
        let path: String
        let dataFolders: [String]
        let modality: String?
        let rows, columns: Int?

        /// `dataFolders` name the data folder of the database the image is of,
        /// which a search may have brought from another one than the shown: as
        /// the paths of its files begin, and, when that is a link, where it is.
        public init(path: String, dataFolders: [String], modality: String?, rows: Int?, columns: Int?) {
            (self.path, self.dataFolders, self.modality) = (path, dataFolders, modality)
            (self.rows, self.columns) = (rows, columns)
        }

        /// A file that is gone is of the folder it was in: the conversion says
        /// that it is not there.
        var isLinked: Bool {
            dataFolders.allSatisfy { !DatabaseCopyRule.filesOutside(dataDirectory: $0, in: [path]).isEmpty }
        }
    }

    /// The paths, each in the order of the selection.
    public let all, stored: [String]
    public let linked: [File]

    public init(_ files: [File]) {
        let linked = files.map(\.isLinked)
        all = files.map(\.path)
        stored = zip(files, linked).filter { !$1 }.map(\.0.path)
        self.linked = zip(files, linked).filter { $1 }.map(\.0)
    }

    /// Whether compressing the linked files with `settings`
    /// (DecompressConversion.settings) discards information from any of them.
    /// One of a colour palette, which is spared, is not told apart here.
    public func losesInformation(settings: NSDictionary) -> Bool {
        linked.contains { file in
            let target = DecompressConversion.targetSyntax(compress: true, settings: settings, modality: file.modality,
                                                           photometricInterpretation: nil, rows: file.rows, columns: file.columns,
                                                           originalSyntax: DecompressConversion.explicitLittleEndian, pixelDataCompressed: false)
            return [DecompressConversion.jpegLSNearLossless, DecompressConversion.jpeg2000].contains(target?.syntax)
        }
    }
}
