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

import Foundation
import AppKit
import CoreGraphics
import IsiXImaging

/// Documented Grayscale Softcopy Presentation State subset (PS 3.3 A.33.1).
///
/// Supported SOP Class:
///   Grayscale Softcopy Presentation State Storage
///   `1.2.840.10008.5.1.4.1.1.11.1`
///
/// Supported modules, applied as view state (never written back into Pixel Data):
///   - Presentation State Relationship: Referenced Series / Image Sequence,
///     `ReferencedSOPInstanceUID` plus optional 1-based `ReferencedFrameNumber`;
///     a reference with a value that is not a frame number is to no frame
///   - Softcopy VOI LUT: Window Center/Width
///   - Displayed Area: Top Left / Bottom Right Hand Corner (1-based column\row),
///     Presentation Size Mode
///   - Spatial Transformation: Image Rotation 0/90/180/270, Image Horizontal Flip
///   - Graphic Annotation: POINT, POLYLINE, CIRCLE, ELLIPSE and text at its
///     Anchor Point, or at the top left hand corner of its Bounding Box when it
///     has no anchor, in PIXEL or DISPLAY units. The width of the box and the
///     justification in it are not reproduced
///
/// PIXEL is the stored image matrix, origin at the top-left of pixel (0,0),
/// first value column, second row — the same space Horos stores ROI vertices in.
/// DISPLAY is 0...1 inside the applicable displayed-area rectangle, from its
/// top left as shown: after the state's rotation and flip.
///
/// Anything else is listed on `unsupportedFeatures` (an unsupported SOP Class
/// first, then the rest in alphabetical order) and is not applied:
/// Color / Pseudo-Color / Blending / XA-XRF Softcopy Presentation States,
/// shutter, mask, overlay, compound graphics, interpolated/bitmap graphics,
/// a Presentation LUT other than IDENTITY, a Modality LUT carried on the GSPS,
/// and a VOI LUT Sequence. Its table is read, and is on `voiLUT` of the image's
/// presentation, but the viewer has only a window: the item's own Window
/// Center/Width is applied when it has one, and the image keeps its window
/// otherwise.
@objc(HorosGSPSDocument)
public final class GSPSDocument: NSObject {

    @objc public static let grayscaleSoftcopySOPClassUID = "1.2.840.10008.5.1.4.1.1.11.1"
    @objc public static let colorSoftcopySOPClassUID = "1.2.840.10008.5.1.4.1.1.11.2"
    @objc public static let pseudoColorSoftcopySOPClassUID = "1.2.840.10008.5.1.4.1.1.11.3"
    @objc public static let blendingSoftcopySOPClassUID = "1.2.840.10008.5.1.4.1.1.11.4"
    @objc public static let xaXrfSoftcopySOPClassUID = "1.2.840.10008.5.1.4.1.1.11.5"

    @objc public static let documentedSubset = """
        Grayscale Softcopy Presentation State Storage 1.2.840.10008.5.1.4.1.1.11.1
        Matching: ReferencedSOPInstanceUID and optional ReferencedFrameNumber
        Softcopy VOI LUT: Window Center/Width; a VOI LUT Sequence is flagged and not applied
        Displayed Area: 1-based column\\row corners, SCALE TO FIT / TRUE SIZE / MAGNIFY
        Spatial Transformation: Image Rotation 0/90/180/270, Image Horizontal Flip
        Graphic Annotation units PIXEL or DISPLAY; types POINT, POLYLINE, CIRCLE, ELLIPSE; text Anchor Point or Bounding Box corner
        Unsupported features are flagged and not applied; a missing referenced SOP Instance UID is flagged; Pixel Data is never rewritten
        """

    @objc public static let supportedGraphicTypes = ["POINT", "POLYLINE", "CIRCLE", "ELLIPSE"]

    @objc public private(set) var sopClassUID = ""
    @objc public private(set) var sopInstanceUID = ""
    @objc public private(set) var isSupportedSOPClass = false
    @objc public private(set) var referencedImages: [GSPSImageReference] = []
    /// In English, as they are logged; `unsupported` has them for the user too.
    @objc public var unsupportedFeatures: [String] { unsupported.map(\.english) }
    private(set) var unsupported: [GSPSUnsupportedFeature] = []

    /// Content Label, and Presentation Creation Date and Time as the file writes them.
    public private(set) var contentLabel = "", creationDate = "", creationTime = ""
    /// Content Description and Content Creator's Name.
    public private(set) var contentDescription = "", contentCreator = ""

    private var rotationDegrees = 0
    private var horizontalFlip = false
    private var voiItems: [GSPSVOIItem] = []
    private var areaItems: [GSPSDisplayedAreaItem] = []
    private var annotationItems: [GSPSAnnotationItem] = []

    @objc(isSoftcopyPresentationStateSOPClass:)
    public static func isSoftcopyPresentationStateSOPClass(_ uid: String?) -> Bool {
        guard let uid, !uid.isEmpty else { return false }
        return [
            grayscaleSoftcopySOPClassUID,
            colorSoftcopySOPClassUID,
            pseudoColorSoftcopySOPClassUID,
            blendingSoftcopySOPClassUID,
            xaXrfSoftcopySOPClassUID,
        ].contains(uid)
    }

    @objc(documentWithJSON:)
    public static func document(json: Data) -> GSPSDocument? {
        GSPSDocument(json: json)
    }

    @objc(documentWithDictionary:)
    public static func document(dictionary: [String: Any]) -> GSPSDocument? {
        GSPSDocument(dictionary: dictionary)
    }

    @objc public convenience init?(json: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: json),
              let dictionary = object as? [String: Any]
        else { return nil }
        self.init(dictionary: dictionary)
    }

    @objc public init?(dictionary: [String: Any]) {
        super.init()
        sopClassUID = GSPSValue.string(dictionary, "SOPClassUID")
        sopInstanceUID = GSPSValue.string(dictionary, "SOPInstanceUID")
        guard !sopClassUID.isEmpty else { return nil }
        contentLabel = GSPSValue.string(dictionary, "ContentLabel")
        creationDate = GSPSValue.string(dictionary, "PresentationCreationDate")
        creationTime = GSPSValue.string(dictionary, "PresentationCreationTime")
        contentDescription = GSPSValue.string(dictionary, "ContentDescription")
        // The dictionary of the DICOM reader has the attribute's former name.
        contentCreator = ["ContentCreatorName", "ContentCreatorsName"].map { GSPSValue.string(dictionary, $0) }.first { !$0.isEmpty } ?? ""

        isSupportedSOPClass = (sopClassUID == Self.grayscaleSoftcopySOPClassUID)
        if !isSupportedSOPClass {
            unsupported.append(Self.flagForUnsupportedSOP(sopClassUID))
        }

        referencedImages = Self.readReferences(in: dictionary["ReferencedSeriesSequence"])
            + Self.readImageSequence(dictionary["ReferencedImageSequence"])
        rotationDegrees = Self.normalizedRotation(GSPSValue.int(dictionary, "ImageRotation"))
        horizontalFlip = GSPSValue.string(dictionary, "ImageHorizontalFlip").uppercased() == "Y"
        voiItems = Self.readVOIItems(dictionary["SoftcopyVOILUTSequence"])
        areaItems = Self.readAreaItems(dictionary["DisplayedAreaSelectionSequence"])
        annotationItems = Self.readAnnotationItems(dictionary["GraphicAnnotationSequence"])
        unsupported.append(contentsOf: Self.scanUnsupported(dictionary))
        unsupported = Self.unique(unsupported)
    }

    @objc(referencesSOPInstanceUID:frame:)
    public func references(sopInstanceUID: String, frame: Int) -> Bool {
        referencedImages.contains { $0.matches(sopInstanceUID: sopInstanceUID, frame: frame) }
    }

    @objc(applyToImages:)
    public func apply(to images: [GSPSAvailableImage]) -> GSPSApplicationResult {
        let result = GSPSApplicationResult()
        result.unsupportedFeatures = unsupportedFeatures
        result.localizedUnsupportedFeatures = unsupported.map(\.localized)
        result.pixelFingerprints = images.map { $0.pixelFingerprint }

        for image in images {
            guard references(sopInstanceUID: image.sopInstanceUID, frame: max(image.frameNumber, 1)) else {
                continue
            }
            guard isSupportedSOPClass else { continue }

            let before = image.pixelFingerprint
            let presentation = presentation(for: image)
            result.presentations.append(presentation)
            result.originalPixelsUnchanged = result.originalPixelsUnchanged && before == image.pixelFingerprint
        }

        for reference in referencedImages {
            // A reference that names no frame is to the object, every frame it
            // has (PS 3.3 10.3). How many that is only the object says, and it
            // is not asked here: what can be told missing is the object, when
            // none of its frames is among the images. A frame taken for it,
            // the first, was reported missing with any other frame open, and
            // the state applied to that frame all the same.
            if reference.frameNumbers.isEmpty {
                if !images.contains(where: { $0.sopInstanceUID == reference.sopInstanceUID }) {
                    result.missingReferences.append(reference)
                }
                continue
            }
            for frame in reference.frameNumbers {
                let present = images.contains {
                    $0.sopInstanceUID == reference.sopInstanceUID && max($0.frameNumber, 1) == frame
                }
                if !present {
                    let missing = GSPSImageReference()
                    missing.sopInstanceUID = reference.sopInstanceUID
                    missing.sopClassUID = reference.sopClassUID
                    missing.frameNumbers = [frame]
                    result.missingReferences.append(missing)
                }
            }
        }

        for image in images {
            result.originalPixelsUnchanged = result.originalPixelsUnchanged
                && result.pixelFingerprints.contains(image.pixelFingerprint)
        }
        return result
    }

    private func presentation(for image: GSPSAvailableImage) -> GSPSImagePresentation {
        let frame = max(image.frameNumber, 1)
        let presentation = GSPSImagePresentation()
        presentation.sopInstanceUID = image.sopInstanceUID
        presentation.frameNumber = frame
        presentation.rotationDegrees = rotationDegrees
        presentation.horizontalFlip = horizontalFlip

        if let voi = firstApplicable(voiItems, sop: image.sopInstanceUID, frame: frame) {
            // The table's own window is over its output. The image's values
            // have not been through the table, so it is never set on them.
            presentation.voiLUT = voi.table
            if let center = voi.windowCenter, let width = voi.windowWidth {
                presentation.hasVOI = true
                presentation.windowCenter = center
                presentation.windowWidth = width
            }
        }

        if let area = firstApplicable(areaItems, sop: image.sopInstanceUID, frame: frame) {
            presentation.displayedArea = area.resolved(columns: image.columns, rows: image.rows)
        }

        let area = presentation.displayedArea
            ?? GSPSDisplayedArea.fullImage(columns: image.columns, rows: image.rows)
        let pixelArea = CGRect(x: area.column, y: area.row, width: area.width, height: area.height)
        for item in annotationItems where item.applies(to: image.sopInstanceUID, frame: frame) {
            presentation.annotations.append(contentsOf: item.annotations { point, units in
                guard units.uppercased() == "DISPLAY" else { return point }
                return PresentationStateOverlay.pixel(display: point, area: pixelArea, rotation: rotationDegrees, flipped: horizontalFlip)
            })
        }
        return presentation
    }

    private func firstApplicable<T: GSPSApplicable>(_ items: [T], sop: String, frame: Int) -> T? {
        if let exact = items.first(where: { $0.restricts(to: sop, frame: frame) }) {
            return exact
        }
        return items.first(where: { $0.references.isEmpty })
    }

    private static func flagForUnsupportedSOP(_ uid: String) -> GSPSUnsupportedFeature {
        switch uid {
        case colorSoftcopySOPClassUID:
            return .outsideSubset("Color Softcopy Presentation State \(uid)")
        case pseudoColorSoftcopySOPClassUID:
            return .outsideSubset("Pseudo-Color Softcopy Presentation State \(uid)")
        case blendingSoftcopySOPClassUID:
            return .outsideSubset("Blending Softcopy Presentation State \(uid)")
        case xaXrfSoftcopySOPClassUID:
            return .outsideSubset("XA/XRF Grayscale Softcopy Presentation State \(uid)")
        default:
            return GSPSUnsupportedFeature(uid) { NSLocalizedString("SOP Class %@ is not Grayscale Softcopy Presentation State Storage", bundle: $0, comment: "Notice about a DICOM presentation state; the UID of its class") }
        }
    }

    private static func normalizedRotation(_ value: Int) -> Int {
        let turned = ((value % 360) + 360) % 360
        let allowed = [0, 90, 180, 270]
        return allowed.contains(turned) ? turned : 0
    }

    private static func unique(_ items: [GSPSUnsupportedFeature]) -> [GSPSUnsupportedFeature] {
        var seen = Set<String>()
        return items.filter { seen.insert($0.english).inserted }
    }

    private static func readReferences(in series: Any?) -> [GSPSImageReference] {
        GSPSValue.objects(series).flatMap { readImageSequence($0["ReferencedImageSequence"]) }
    }

    private static func readImageSequence(_ sequence: Any?) -> [GSPSImageReference] {
        GSPSValue.objects(sequence).compactMap { item in
            let uid = GSPSValue.string(item, "ReferencedSOPInstanceUID")
            guard !uid.isEmpty else { return nil }
            let reference = GSPSImageReference()
            reference.sopInstanceUID = uid
            reference.sopClassUID = GSPSValue.string(item, "ReferencedSOPClassUID")
            var frames = GSPSValue.frameNumbers(item["ReferencedFrameNumber"])
            if frames.isEmpty {
                frames = GSPSValue.frameNumbers(item["ReferencedFrameNumbers"])
            }
            reference.namesInvalidFrame = frames.contains(nil)
            reference.frameNumbers = reference.namesInvalidFrame ? [] : frames.compactMap { $0 }
            return reference
        }
    }

    private static func readVOIItems(_ sequence: Any?) -> [GSPSVOIItem] {
        GSPSValue.objects(sequence).map { item in
            let voi = GSPSVOIItem()
            voi.references = readImageSequence(item["ReferencedImageSequence"])
            let centers = GSPSValue.doubles(item, "WindowCenter")
            let widths = GSPSValue.doubles(item, "WindowWidth")
            if let center = centers.first, let width = widths.first {
                voi.windowCenter = center
                voi.windowWidth = width
            }
            if let tableItem = GSPSValue.objects(item["VOILUTSequence"]).first {
                let descriptor = GSPSValue.numbers(tableItem, "LUTDescriptor")
                let data = tableItem["LUTData"] ?? tableItem["LUTDataUS"] ?? tableItem["LUTDataOW"]
                // The JSON already carries the first mapped value with its sign.
                let signed = descriptor.count >= 2 && descriptor[1].intValue < 0
                voi.table = VOILookupTable(descriptor: descriptor, data: data, signed: signed)
            }
            return voi
        }
    }

    private static func readAreaItems(_ sequence: Any?) -> [GSPSDisplayedAreaItem] {
        GSPSValue.objects(sequence).map { item in
            let area = GSPSDisplayedAreaItem()
            area.references = readImageSequence(item["ReferencedImageSequence"])
            area.tlhc = GSPSValue.doubles(item, "DisplayedAreaTopLeftHandCorner")
            area.brhc = GSPSValue.doubles(item, "DisplayedAreaBottomRightHandCorner")
            area.sizeMode = GSPSValue.string(item, "PresentationSizeMode")
            area.magnification = GSPSValue.doubles(item, "PresentationPixelMagnificationRatio").first
            area.spacing = GSPSValue.doubles(item, "PresentationPixelSpacing")
            return area
        }
    }

    private static func readAnnotationItems(_ sequence: Any?) -> [GSPSAnnotationItem] {
        GSPSValue.objects(sequence).map { item in
            let annotation = GSPSAnnotationItem()
            annotation.references = readImageSequence(item["ReferencedImageSequence"])
            annotation.graphics = GSPSValue.objects(item["GraphicObjectSequence"])
            annotation.texts = GSPSValue.objects(item["TextObjectSequence"])
            return annotation
        }
    }

    /// The modules and values outside the documented subset, in alphabetical
    /// order: the document arrives as dictionaries keyed by attribute name,
    /// which keep no order of their own, so the list is sorted to come out
    /// the same on every reading.
    private static func scanUnsupported(_ dictionary: [String: Any]) -> [GSPSUnsupportedFeature] {
        var flags: [GSPSUnsupportedFeature] = []
        let keys = [
            "DisplayShutterSequence": "Display Shutter",
            "FrameDisplayShutterSequence": "Frame Display Shutter",
            "ShutterShape": "Display Shutter",
            "ShutterLeftVerticalEdge": "Display Shutter",
            "BitmapDisplayShutterSequence": "Bitmap Display Shutter",
            "MaskSubtractionSequence": "Mask Subtraction",
            "OverlayRows": "Overlay",
            "OverlayData": "Overlay",
            "CompoundGraphicSequence": "Compound Graphic",
            "ModalityLUTSequence": "Modality LUT on the GSPS",
            "SoftcopyPresentationLUTSequence": "Softcopy Presentation LUT",
            "PresentationLUTSequence": "Presentation LUT",
        ]
        func walk(_ object: [String: Any]) {
            for (key, value) in object {
                if let label = keys[key] {
                    flags.append(.outsideSubset(label))
                }
                if key == "VOILUTSequence", !GSPSValue.objects(value).isEmpty {
                    flags.append(GSPSUnsupportedFeature { NSLocalizedString("VOI LUT Sequence is not applied: the images have the window the state also gives, or keep their own", bundle: $0, comment: "Notice about a DICOM presentation state whose contrast is a lookup table, which is not used") })
                }
                if key == "ReferencedImageSequence", readImageSequence(value).contains(where: \.namesInvalidFrame) {
                    flags.append(GSPSUnsupportedFeature { NSLocalizedString("A reference with an invalid frame number is not applied to any frame", bundle: $0, comment: "Notice about a DICOM presentation state: one of its references to images names a frame with a value that is not a frame number") })
                }
                if key == "TextObjectSequence", GSPSValue.objects(value).contains(where: { GSPSValue.textPosition($0) == nil }) {
                    flags.append(GSPSUnsupportedFeature { NSLocalizedString("A text with neither an anchor point nor a bounding box is not shown", bundle: $0, comment: "Notice about a DICOM presentation state: one of its text annotations says nowhere where it goes") })
                }
                if key == "PresentationLUTShape" {
                    let shape = GSPSValue.string(object, "PresentationLUTShape").uppercased()
                    if !shape.isEmpty && shape != "IDENTITY" {
                        flags.append(.outsideSubset("Presentation LUT Shape \(shape)"))
                    }
                }
                if key == "GraphicType" {
                    let type = GSPSValue.string(object, "GraphicType").uppercased()
                    if !type.isEmpty && !supportedGraphicTypes.contains(type) {
                        flags.append(.outsideSubset("Graphic Type \(type)"))
                    }
                }
                if let nested = value as? [String: Any] {
                    walk(nested)
                } else if let array = value as? [Any] {
                    for item in array {
                        if let nested = item as? [String: Any] { walk(nested) }
                    }
                }
            }
        }
        walk(dictionary)
        return flags.sorted { $0.english < $1.english }
    }
}

/// Something of a presentation state that is not applied: the line about it in
/// English, for the log and for who compares it, and in the language of the
/// application, for an alert.
struct GSPSUnsupportedFeature {
    let english: String
    let localized: String

    /// `line` looks its text up in the bundle it is given; one without strings,
    /// as that of a system class is, answers the key, which is the English.
    /// `value` is a term or a UID of DICOM, which has no translation.
    init(_ value: String? = nil, line: (Bundle) -> String) {
        func text(_ bundle: Bundle) -> String { value.map { String(format: line(bundle), $0) } ?? line(bundle) }
        english = text(Bundle(for: NSObject.self))
        localized = text(.main)
    }

    static func outsideSubset(_ feature: String) -> GSPSUnsupportedFeature {
        GSPSUnsupportedFeature(feature) { NSLocalizedString("%@ is not in the documented GSPS subset", bundle: $0, comment: "Notice about a DICOM presentation state: the DICOM name of something in it that is not applied") }
    }
}

private protocol GSPSApplicable {
    var references: [GSPSImageReference] { get }
}

extension GSPSApplicable {
    func restricts(to sop: String, frame: Int) -> Bool {
        !references.isEmpty && references.contains { $0.matches(sopInstanceUID: sop, frame: frame) }
    }

    func applies(to sop: String, frame: Int) -> Bool {
        references.isEmpty || restricts(to: sop, frame: frame)
    }
}

@objc(HorosGSPSImageReference)
public final class GSPSImageReference: NSObject {
    @objc public var sopClassUID = ""
    @objc public var sopInstanceUID = ""
    /// The frames the reference is to; empty for every frame of the object.
    @objc public var frameNumbers: [Int] = []
    /// A frame number of the file is not one: the reference is to no frame,
    /// and `frameNumbers`, empty, does not mean every frame.
    var namesInvalidFrame = false

    func matches(sopInstanceUID: String, frame: Int) -> Bool {
        guard self.sopInstanceUID == sopInstanceUID, !namesInvalidFrame else { return false }
        if frameNumbers.isEmpty { return true }
        return frameNumbers.contains(frame)
    }
}

@objc(HorosGSPSAvailableImage)
public final class GSPSAvailableImage: NSObject {
    @objc public var sopInstanceUID = ""
    @objc public var frameNumber: Int = 1
    @objc public var columns: Int = 0
    @objc public var rows: Int = 0
    /// A copy of the stored samples. Apply never writes this buffer.
    @objc public var pixelFingerprint = Data()
}

@objc(HorosGSPSDisplayedArea)
public final class GSPSDisplayedArea: NSObject {
    /// The first column and row of the area, from 0 for the image's first:
    /// negative for an area that begins outside the image.
    @objc public var column: Int = 0
    @objc public var row: Int = 0
    @objc public var width: Int = 0
    @objc public var height: Int = 0
    @objc public var sizeMode = "SCALE TO FIT"
    @objc public var magnification: Double = 1
    @objc public var spacing: [Double] = []

    @objc public static func fullImage(columns: Int, rows: Int) -> GSPSDisplayedArea {
        let area = GSPSDisplayedArea()
        area.width = max(columns, 0)
        area.height = max(rows, 0)
        return area
    }
}

@objc(HorosGSPSAnnotation)
public final class GSPSAnnotation: NSObject {
    @objc public var kind = ""
    @objc public var text: String?
    public var points: [CGPoint] = []

    @objc public var pointValues: [NSValue] {
        points.map { NSValue(point: NSPoint(x: $0.x, y: $0.y)) }
    }
}

@objc(HorosGSPSImagePresentation)
public final class GSPSImagePresentation: NSObject {
    @objc public var sopInstanceUID = ""
    @objc public var frameNumber: Int = 1
    @objc public var hasVOI = false
    @objc public var windowCenter: Double = 0
    @objc public var windowWidth: Double = 0
    @objc public var voiLUT: VOILookupTable?
    @objc public var rotationDegrees: Int = 0
    @objc public var horizontalFlip = false
    @objc public var displayedArea: GSPSDisplayedArea?
    @objc public var annotations: [GSPSAnnotation] = []
}

@objc(HorosGSPSApplicationResult)
public final class GSPSApplicationResult: NSObject {
    @objc public var presentations: [GSPSImagePresentation] = []
    @objc public var missingReferences: [GSPSImageReference] = []
    @objc public var unsupportedFeatures: [String] = []
    /// The same lines in the language of the application.
    var localizedUnsupportedFeatures: [String] = []
    @objc public var originalPixelsUnchanged = true
    @objc public var pixelFingerprints: [Data] = []
}

private final class GSPSVOIItem: GSPSApplicable {
    var references: [GSPSImageReference] = []
    var windowCenter: Double?
    var windowWidth: Double?
    var table: VOILookupTable?
}

private final class GSPSDisplayedAreaItem: GSPSApplicable {
    var references: [GSPSImageReference] = []
    var tlhc: [Double] = []
    var brhc: [Double] = []
    var sizeMode = ""
    var magnification: Double?
    var spacing: [Double] = []

    func resolved(columns: Int, rows: Int) -> GSPSDisplayedArea {
        let area = GSPSDisplayedArea.fullImage(columns: columns, rows: rows)
        if tlhc.count >= 2 && brhc.count >= 2 {
            let left = Int(tlhc[0].rounded(.towardZero)) - 1
            let top = Int(tlhc[1].rounded(.towardZero)) - 1
            let right = Int(brhc[0].rounded(.towardZero)) - 1
            let bottom = Int(brhc[1].rounded(.towardZero)) - 1
            // The corners may lie outside the image (PS 3.3 C.10.4): the area
            // then begins before its first column or row, or ends past its
            // last. Held to the image, the origin moved and the size stayed,
            // which shifted the whole rectangle and what is placed in it.
            area.column = min(left, right)
            area.row = min(top, bottom)
            area.width = abs(right - left) + 1
            area.height = abs(bottom - top) + 1
        }
        if !sizeMode.isEmpty { area.sizeMode = sizeMode }
        if let magnification { area.magnification = magnification }
        area.spacing = spacing
        return area
    }
}

private final class GSPSAnnotationItem: GSPSApplicable {
    var references: [GSPSImageReference] = []
    var graphics: [[String: Any]] = []
    var texts: [[String: Any]] = []

    /// The annotations of the item, each point put in the image by `pixel`,
    /// which is given the point and the units it is in.
    func annotations(at pixel: (_ point: CGPoint, _ units: String) -> CGPoint) -> [GSPSAnnotation] {
        var result: [GSPSAnnotation] = []
        for graphic in graphics {
            let type = GSPSValue.string(graphic, "GraphicType").uppercased()
            guard GSPSDocument.supportedGraphicTypes.contains(type) else { continue }
            let units = GSPSValue.string(graphic, "GraphicAnnotationUnits", "GraphicUnits")
            let data = GSPSValue.doubles(graphic, "GraphicData")
            let annotation = GSPSAnnotation()
            annotation.kind = type
            annotation.points = GSPSValue.points(data).map { pixel($0, units) }
            if !annotation.points.isEmpty {
                result.append(annotation)
            }
        }
        for text in texts {
            guard let position = GSPSValue.textPosition(text) else { continue }
            let annotation = GSPSAnnotation()
            annotation.kind = "TEXT"
            annotation.text = GSPSValue.string(text, "UnformattedTextValue")
            annotation.points = [pixel(position.point, position.units)]
            result.append(annotation)
        }
        return result
    }
}

private enum GSPSValue {
    static func objects(_ value: Any?) -> [[String: Any]] {
        if let object = value as? [String: Any] { return [object] }
        if let array = value as? [Any] {
            return array.compactMap { $0 as? [String: Any] }
        }
        return []
    }

    static func string(_ object: [String: Any], _ keys: String...) -> String {
        for key in keys {
            if let text = scalar(object[key]) { return text }
        }
        return ""
    }

    static func scalar(_ value: Any?) -> String? {
        if let text = value as? String { return text }
        if let number = value as? NSNumber { return number.stringValue }
        if let array = value as? [Any], let first = array.first {
            return scalar(first)
        }
        return nil
    }

    static func int(_ object: [String: Any], _ key: String) -> Int {
        ints(object, key).first ?? 0
    }

    static func ints(_ object: [String: Any], _ key: String) -> [Int] {
        doubles(object, key).compactMap { Int(exactly: $0.rounded()) }
    }

    /// The frame numbers an attribute states, nil in the place of a value that
    /// is not the number of a frame (from 1); empty when it states none.
    static func frameNumbers(_ value: Any?) -> [Int?] {
        func frame(_ number: Double) -> Int? {
            Int(exactly: number.rounded()).flatMap { $0 > 0 ? $0 : nil }
        }
        switch value {
        case nil, is NSNull: return []
        case let array as [Any]: return array.flatMap { frameNumbers($0) }
        case let number as NSNumber: return [frame(number.doubleValue)]
        case let text as String:
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? [] : [Double(trimmed).flatMap(frame)]
        default: return [nil]
        }
    }

    static func doubles(_ object: [String: Any], _ key: String) -> [Double] {
        numbers(from: object[key]).map { $0.doubleValue }
    }

    static func numbers(_ object: [String: Any], _ key: String) -> [NSNumber] {
        numbers(from: object[key])
    }

    static func numbers(from value: Any?) -> [NSNumber] {
        if let number = value as? NSNumber { return [number] }
        if let text = value as? String, let number = doubleNumber(text) { return [number] }
        if let data = value as? Data {
            return data.map { NSNumber(value: $0) }
        }
        if let array = value as? [Any] {
            return array.flatMap { numbers(from: $0) }
        }
        return []
    }

    static func doubleNumber(_ text: String) -> NSNumber? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let value = Double(trimmed) { return NSNumber(value: value) }
        return nil
    }

    /// Where a text object goes, in the units of that position: its anchor
    /// point, or the top left hand corner of its bounding box without one.
    /// A text may have either (PS 3.3 C.10.5); nil when it has neither.
    static func textPosition(_ text: [String: Any]) -> (point: CGPoint, units: String)? {
        for (key, units) in [("AnchorPoint", "AnchorPointAnnotationUnits"),
                             ("BoundingBoxTopLeftHandCorner", "BoundingBoxAnnotationUnits")] {
            if let point = points(doubles(text, key)).first { return (point, string(text, units)) }
        }
        return nil
    }

    static func points(_ data: [Double]) -> [CGPoint] {
        stride(from: 0, to: data.count - 1, by: 2).map { CGPoint(x: data[$0], y: data[$0 + 1]) }
    }
}
