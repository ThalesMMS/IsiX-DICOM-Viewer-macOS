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

/// What a conversion of an RT structure set to ROIs made and what it left out,
/// and how the user is told: a structure missing from the images looks like
/// one that is empty.
public struct RTStructConversionReport: Equatable, Sendable {
    /// Why nothing was converted.
    public enum Failure: Equatable, Sendable {
        /// The file lacks a sequence it must have, or refers to no series.
        case incomplete(String)
        /// None of the series it refers to, by their UIDs, has images in the database.
        case missingSeries([String])
        /// The images are in the database of another computer.
        case sharedDatabase
        /// The database could not be read or written.
        case failed

        /// The reason as it is logged.
        public var reason: String {
            switch self {
            case let .incomplete(reason): reason
            case .missingSeries: "No images in Series"
            case .sharedDatabase: "The images are in a shared database"
            case .failed: "The conversion failed"
            }
        }
    }

    public var failure: Failure?
    /// The contours the structure set describes.
    public var contours = 0
    /// The ROIs saved with their images.
    public var savedROIs = 0
    public var contoursWithoutImage = 0
    /// The contours of the types no ROI is made of, by type.
    public var unsupportedContours: [String: Int] = [:]
    /// The contours whose points are not as many as they say.
    public var damagedContours = 0
    /// The image files that could not be read: one with several frames counts once.
    public var unreadableFiles: Set<String> = []
    /// The images whose file has no position, orientation and pixel spacing where a single-frame image has them.
    public var imagesWithoutPlane = 0
    /// The images left as they are because the ROIs they have cannot be read.
    public var unreadableArchives = 0
    /// The images whose ROIs could not be saved.
    public var unsavedImages = 0

    public init(failure: Failure? = nil) {
        self.failure = failure
    }

    /// Whether every contour is a ROI of its images. An image without a plane
    /// is missed only by a contour that found none: a series can have one that
    /// no contour is on.
    public var isComplete: Bool {
        failure == nil && savedROIs > 0 && leftOut.isEmpty
    }

    /// What the user is told; nil after a complete conversion.
    public var message: String? {
        if isComplete { return nil }
        switch failure {
        case .incomplete:
            return Self.nothingToConvert
        case let .missingSeries(uids):
            return String(format: NSLocalizedString("The images this RTSTRUCT refers to are not in this database. Import the series and generate the ROIs again.\n\nSeries Instance UID: %@", comment: "RTSTRUCT: no ROIs were generated. %@ is the UID of the missing series"),
                          uids.joined(separator: "\n"))
        case .sharedDatabase:
            return NSLocalizedString("ROIs cannot be generated from an RTSTRUCT in a shared database. Copy the study to a database of this computer first.", comment: "RTSTRUCT: no ROIs were generated")
        case .failed:
            return NSLocalizedString("The ROIs could not be generated: the database could not be read or written.", comment: "RTSTRUCT: no ROIs were generated")
        case nil:
            break
        }
        if contours == 0 { return Self.nothingToConvert }
        let summary = savedROIs == 0
            ? NSLocalizedString("No ROIs were generated from this RTSTRUCT.", comment: "RTSTRUCT: followed by the reasons, one a line")
            : String(format: NSLocalizedString("Part of this RTSTRUCT was left out. ROIs generated: %d", comment: "RTSTRUCT: followed by what was left out, one a line"), savedROIs)
        return ([summary, ""] + leftOut).joined(separator: "\n")
    }

    private static var nothingToConvert: String {
        NSLocalizedString("This RTSTRUCT is incomplete or has no contours. There are no ROIs to generate.", comment: "")
    }

    /// What was left out, one line for each reason.
    private var leftOut: [String] {
        var lines: [String] = []
        func add(_ count: Int, _ format: @autoclosure () -> String) {
            if count > 0 { lines.append(String(format: format(), count)) }
        }
        add(contoursWithoutImage, NSLocalizedString("Contours that lie on no image of the series: %d", comment: "RTSTRUCT: what was left out of the ROIs"))
        if contoursWithoutImage > 0 {
            add(imagesWithoutPlane, NSLocalizedString("Images of a type not supported yet, such as Enhanced CT: %d", comment: "RTSTRUCT: images without the position a contour is placed by"))
        }
        add(unreadableFiles.count, NSLocalizedString("Image files that could not be read: %d", comment: "RTSTRUCT: what was left out of the ROIs"))
        for (type, count) in unsupportedContours.sorted(by: { $0.key < $1.key }) {
            lines.append(String(format: NSLocalizedString("Contours of a type not supported (%@): %d", comment: "RTSTRUCT: what was left out of the ROIs. %@ is the DICOM name of the type"), type, count))
        }
        add(damagedContours, NSLocalizedString("Contours with missing points: %d", comment: "RTSTRUCT: what was left out of the ROIs"))
        add(unreadableArchives, NSLocalizedString("Images left as they are because their existing ROIs could not be read: %d", comment: "RTSTRUCT: what was left out of the ROIs"))
        add(unsavedImages, NSLocalizedString("Images whose ROIs could not be saved: %d", comment: "RTSTRUCT: what was left out of the ROIs"))
        return lines
    }
}
