//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import AppKit
import IsiXROI
import UniformTypeIdentifiers

/// What placing a ROI on an image needs to know of it besides its spacing and
/// origin: whether it has a position in the patient. DCMPix conforms in
/// DCMView+ROIEditing.swift, whose paste places ROIs the same way. The
/// interchange reads it through this protocol, not as a member of DCMPix,
/// because this file is also compiled alone, against a stand-in DCMPix that
/// does not declare it.
protocol ROIPlacementImage: AnyObject {
    var isOriginDefined: Bool { get }
}

/// The ROI interchange of a 2D viewer: its ROIs as the records of the JSON
/// document (ROIInterchange, written as IsiXROI's ROIInterchangeDocument) and
/// back, the export of a series, and the import of a JSON document or of the
/// .roi and .rois_series archives, matched against the open series by
/// ROIAssociation. The viewer passes itself to each call: nothing here keeps
/// it. The former selectors of ViewerController (ROIInterchange) call these.
@MainActor enum ViewerROIInterchange {

    /// The former ROIImportSetError: the error every failed import reports.
    static func importError(_ code: Int, _ reason: String?) -> NSError {
        NSError(domain: ROIAssociation.errorDomain, code: code,
                userInfo: [NSLocalizedDescriptionKey: reason ?? ""])
    }

    // MARK: - Menu

    /// The former ROIInterchangeFindItem: depth first, the item and the menu that holds it.
    static func findItem(_ menu: NSMenu?, _ action: Selector, _ owner: inout NSMenu?) -> NSMenuItem? {
        for item in menu?.items ?? [] {
            if item.action == action {
                owner = menu
                return item
            }
            if let submenu = item.submenu, let found = findItem(submenu, action, &owner) {
                return found
            }
        }
        return nil
    }

    /// Adds "Export ROIs as JSON..." to the ROI menu, after "Export ROIs as
    /// CSV…", which the nib puts right after "Save All ROIs of this Series...",
    /// or after the latter without it.
    static func installMenuItems() {
        var owner: NSMenu? = nil
        var ignored: NSMenu? = nil

        if findItem(NSApp.mainMenu, #selector(ViewerController.roiExportInterchange(_:)), &ignored) != nil {
            return
        }

        var anchor = findItem(NSApp.mainMenu, #selector(ViewerStudyCommands.roiExportCSV(_:)), &owner)
        if anchor == nil {
            anchor = findItem(NSApp.mainMenu, #selector(ViewerController.roiSaveSeries(_:)), &owner)
        }
        guard let anchor, let owner else {
            NSLog("ROI interchange: 'Save All ROIs of this Series' menu item not found; export item not installed")
            return
        }

        let item = NSMenuItem(title: NSLocalizedString("Export ROIs as JSON...", comment: ""),
                              action: #selector(ViewerController.roiExportInterchange(_:)),
                              keyEquivalent: "")
        item.target = nil // first responder: the front 2D viewer

        owner.insertItem(item, at: owner.index(of: anchor) + 1)
    }

    // MARK: - Conversion to interchange records

    /// A physical Length's payload as the interchange record holds it, and its two
    /// patient endpoints "a" and "b": nil unless the payload is a dictionary keyed
    /// by strings whose endpoints are three finite numbers each.
    static func volumeLengthEndpoints(_ payload: Any?) -> (payload: [String: Any], points: [[Double]])? {
        guard let payload = payload as? [String: Any] else { return nil }
        var points: [[Double]] = []
        for key in ["a", "b"] {
            guard let values = payload[key] as? [Any], values.count == 3 else { return nil }
            var point: [Double] = []
            for value in values {
                guard let number = value as? NSNumber, number.doubleValue.isFinite else { return nil }
                point.append(number.doubleValue)
            }
            points.append(point)
        }
        return (payload, points)
    }

    /// The points a ROI keeps in the patient rather than on an image: the two
    /// endpoints of a Length between slices, the vertices of a path through
    /// the volume, three coordinates each. Nil for any other ROI, and for
    /// one of these without valid points. What such a ROI has for points on
    /// an image is only what that image last showed of them.
    static func patientVertices(of roi: ROI) -> [[Double]]? {
        let vertices: [[Double]]?
        if let path = roi as? VolumePathROI {
            vertices = path.volumeLength.flatMap { ROIInterchangeDocument.VolumePath.from(payload: $0) }?.points
        } else if let length = roi as? HorosVolumeLengthROI, let payload = length.volumeLength,
                  HorosVolumeLengthROI.validPayload(payload) {
            vertices = volumeLengthEndpoints(payload)?.points
        } else {
            return nil
        }
        guard let vertices, !vertices.isEmpty, vertices.allSatisfy({ $0.count == 3 && $0.allSatisfy(\.isFinite) }) else { return nil }
        return vertices
    }

    /// The record of `roi` on the image `pix`: nil for a layer, a Length
    /// without valid patient endpoints, a path through the volume without
    /// valid vertices or a brush without a mask.
    static func record(for roi: ROI, pix: DCMPix) -> ROIInterchangeROI? {
        if roi.type == .tLayerROI {
            return nil // Layers carry an image, not a geometry; not part of the format.
        }

        let record = ROIInterchangeROI()

        record.name = roi.name ?? ""
        record.typeCode = Int(roi.type.rawValue)
        record.comments = roi.comments

        var points: [NSValue] = []
        var patientPoints: [[Double]] = []

        // A text ROI keeps its anchor in rect.origin and no points; the format
        // writes that anchor as its one point.
        let vertices: [NSPoint] = roi.type == .tText
            ? [roi.rect.origin]
            : (roi.points as? [Any] ?? []).compactMap { ($0 as? MyPoint)?.point }

        for pt in vertices {
            points.append(NSValue(point: pt))

            var d: [Float] = [0, 0, 0]
            pix.convertX(Float(pt.x), pixY: Float(pt.y), toDICOMCoords: &d, pixelCenter: pix.originIsFirstPixelCentre)
            patientPoints.append([Double(d[0]), Double(d[1]), Double(d[2])])
        }

        record.points = points
        record.patientPoints = patientPoints
        if let path = roi as? VolumePathROI {
            // The path is its vertices in the patient. The points of one
            // image are what that image last showed of it: the record gives
            // instead where each vertex projects on this image, a preview.
            guard let payload = path.volumeLength, let physical = ROIInterchangeDocument.VolumePath.from(payload: payload) else {
                NSLog("ROI interchange: path \"%@\" has no valid patient vertices; not exported", (roi.name ?? "") as NSString)
                return nil
            }
            record.volumePath = physical.payload
            record.patientPoints = physical.points
            record.points = physical.points.map { vertex in
                var depth = 0.0
                let shown = HorosVolumeLengthROI.projectPoint(vertex.map { NSNumber(value: $0) }, pix: pix, depth: &depth)
                // An image without a usable plane has no preview to give; the
                // file must still be written, and JSON has no infinity.
                return NSValue(point: shown.x.isFinite && shown.y.isFinite ? shown : .zero)
            }
        } else if let physical = roi as? HorosVolumeLengthROI {
            // A Length without its patient endpoints has nothing to export: the
            // pixel pair is only a preview of them.
            guard let payload = physical.volumeLength, HorosVolumeLengthROI.validPayload(payload),
                  let endpoints = volumeLengthEndpoints(payload) else {
                NSLog("ROI interchange: Length \"%@\" has no valid patient endpoints; not exported", (roi.name ?? "") as NSString)
                return nil
            }
            record.volumeLength = endpoints.payload
            record.patientPoints = endpoints.points
            // The patient endpoints are authoritative; the pixel pair is only a preview.
            if record.points.count != 2 { record.points = [NSValue(point: NSZeroPoint), NSValue(point: NSZeroPoint)] }
        }

        if roi.type == .tROI || roi.type == .tOval || roi.type == .t2DPoint {
            record.hasRect = true
            record.rect = roi.rect
        }

        record.thickness = Double(roi.thickness)
        record.opacity = Double(roi.opacity)

        let color = roi.rgbcolor
        record.red = Double(color.red) / 65535.0
        record.green = Double(color.green) / 65535.0
        record.blue = Double(color.blue) / 65535.0

        // A path's smoothing is in its record, not in the ROI's spline.
        record.isSpline = roi.isSpline && record.volumePath == nil
        record.groupID = roi.groupID

        if roi.type == .tPlain {
            guard let texture = roi.textureBuffer, roi.textureWidth > 0, roi.textureHeight > 0 else {
                return nil
            }

            record.brushWidth = Int(roi.textureWidth)
            record.brushHeight = Int(roi.textureHeight)
            record.brushOriginX = Int(roi.textureUpLeftCornerX)
            record.brushOriginY = Int(roi.textureUpLeftCornerY)
            record.brushMask = Data(bytes: texture, count: Int(roi.textureWidth) * Int(roi.textureHeight))
        }

        return record
    }

    /// The DICOM Series Instance UID of `series`. seriesDICOMUID is that UID;
    /// seriesInstanceUID is Horos' composite key (series number + UID), and
    /// only its UID part may leak into an exported file.
    static func seriesInstanceUID(of series: DicomSeries?) -> String? {
        if let uid = series?.seriesDICOMUID, !uid.isEmpty {
            return uid
        }
        guard let composite = series?.seriesInstanceUID as NSString? else { return nil }
        let space = composite.range(of: " ")
        return space.location != NSNotFound ? composite.substring(from: space.location + 1) : composite as String
    }

    /// The series the viewer shows, every image of every time point, with
    /// its ROIs when `includeROIs`.
    static func series(of viewer: ViewerController, includingROIs includeROIs: Bool) -> ROIInterchangeSeries {
        let series = ROIInterchangeSeries()

        let first = viewer.pixList(0)?.firstObject as? DCMPix
        let image = first?.imageObj()

        series.studyInstanceUID = image?.series?.study?.studyInstanceUID
        series.seriesInstanceUID = seriesInstanceUID(of: image?.series)
        series.frameOfReferenceUID = first?.frameofReferenceUID
        series.modality = image?.series?.modality
        series.seriesDescription = image?.series?.name

        var images: [ROIInterchangeImage] = []

        for y in 0..<Int(viewer.maxMovieIndex()) {
            let pixes = viewer.pixList(y) as? [Any] ?? []
            let rois = ViewerROISlices(viewer, movie: y)

            for x in 0..<pixes.count {
                guard let pix = pixes[x] as? DCMPix else { continue }
                let record = ROIInterchangeImage()

                record.index = x
                record.shownNumber = ShownSliceNumber.of(x, among: pixes.count, in: viewer)
                record.temporalIndex = y
                record.sopInstanceUID = pix.imageObj()?.sopInstanceUID()
                record.frame = pix.frameNo
                record.instanceNumber = pix.imageObj()?.instanceNumber.map { Int($0.int32Value) } ?? -1
                record.rows = pix.pheight
                record.columns = pix.pwidth
                record.pixelSpacingX = pix.pixelSpacingX
                record.pixelSpacingY = pix.pixelSpacingY
                record.sliceThickness = pix.sliceThickness
                record.sliceLocation = pix.sliceLocation
                record.imagePosition = [pix.originX, pix.originY, pix.originZ]

                var o: [Float] = [0, 0, 0, 0, 0, 0, 0, 0, 0]
                pix.orientation(&o)
                if o[0] != 0 || o[1] != 0 || o[2] != 0 || o[3] != 0 || o[4] != 0 || o[5] != 0 {
                    record.imageOrientation = [Double(o[0]), Double(o[1]), Double(o[2]), Double(o[3]), Double(o[4]), Double(o[5])]
                }

                if includeROIs, let rois, x < rois.count {
                    var converted: [ROIInterchangeROI] = []

                    for roi in rois.rois(at: x) {
                        // What the format cannot hold is left out and said,
                        // so that the export keeps the rest and warns.
                        guard takesRecord(roi, image: x) else {
                            if let reason = leftOut(roi, image: x, timePoint: y) { series.skippedROIs.append(reason) }
                            continue
                        }
                        if let r = viewer.interchangeROI(for: roi, pix: pix) {
                            if belongsElsewhere(r, in: series, timePoint: y) {
                                series.skippedROIs.append("\(describe(roi, image: x, timePoint: y)) was measured on another series than the file's and was left out.")
                            } else {
                                converted.append(r)
                            }
                        } else {
                            series.skippedROIs.append("\(describe(roi, image: x, timePoint: y)) has an incomplete geometry and was left out.")
                        }
                    }

                    record.rois = converted
                }

                images.append(record)
            }
        }

        series.images = images
        return series
    }

    /// "ROI "name" on image n", with its time point in a 4D series.
    private static func describe(_ roi: ROI, image x: Int, timePoint y: Int) -> String {
        "ROI \"\(roi.name ?? "")\" on image \(x + 1)" + (y > 0 ? " of time point \(y + 1)" : "")
    }

    /// Whether `roi`, listed on image `x`, takes a record there: a ROI
    /// through the volume only on its anchor image, and only the kinds the
    /// format holds. The guided copy between series finds the ROI of a
    /// record by its position among these.
    static func takesRecord(_ roi: ROI, image x: Int) -> Bool {
        if roi is HorosVolumeLengthROI && x != Int(roi.originalIndexForAlias) { return false }
        return leftOut(roi, image: x, timePoint: 0) == nil
    }

    /// Whether the record of a ROI measured in the patient names another
    /// series, Frame of Reference or time point than the document's, as in a
    /// 4D viewer made of several series: the file holds one series, and its
    /// reader refuses the whole file for such a record.
    private static func belongsElsewhere(_ record: ROIInterchangeROI, in series: ROIInterchangeSeries, timePoint y: Int) -> Bool {
        guard let payload = record.volumePath ?? record.volumeLength else { return false }
        let timePoint = (payload["temporalIndex"] as? NSNumber)?.intValue
        return payload["series"] as? String != series.seriesInstanceUID
            || payload["frameOfReference"] as? String != series.frameOfReferenceUID
            || (timePoint != nil && timePoint != y)
    }

    /// How many reasons an alert writes out before counting the rest, so
    /// that it fits the screen.
    static let reasonsListed = ROIAssociationPlan.problemsListed

    /// `reasons` one per line, the first `reasonsListed`, then how many more.
    static func listed(_ reasons: [String]) -> String {
        var lines = Array(reasons.prefix(reasonsListed))
        if reasons.count > reasonsListed { lines.append("… and \(reasons.count - reasonsListed) more.") }
        return lines.joined(separator: "\n")
    }

    /// Why the format cannot hold `roi` at all, nil when it can: a layer is
    /// an image, and some kinds of ROI have no record.
    private static func leftOut(_ roi: ROI, image x: Int, timePoint y: Int) -> String? {
        if roi.type == .tLayerROI {
            return "\(describe(roi, image: x, timePoint: y)) is a layer, an image the format does not hold, and was left out."
        }
        if ROIInterchangeType(rawValue: Int(roi.type.rawValue)) == nil {
            return "\(describe(roi, image: x, timePoint: y)) is a kind of ROI the format does not hold (code \(roi.type.rawValue)) and was left out."
        }
        return nil
    }

    // MARK: - Conversion from interchange records

    /// The ROI of `record` on the image `pix`; nil for an invalid Length or
    /// path, a brush whose mask is not its size or lies out of any image, or an
    /// unknown type.
    static func roi(from record: ROIInterchangeROI, pix: DCMPix) -> ROI? {
        let origin = DCMPix.originCorrected(accordingToOrientation: pix)
        var roi: ROI? = nil

        if let payload = record.volumePath {
            guard ROIInterchangeDocument.VolumePath.from(payload: payload) != nil,
                  let path = VolumePathROI(type: .tOPolygon, Float(pix.pixelSpacingX), Float(pix.pixelSpacingY), origin) else { return nil }
            path.volumeLength = payload
            path.name = record.name
            roi = path
        } else if let volumeLength = record.volumeLength {
            if !HorosVolumeLengthROI.validPayload(volumeLength) { return nil }
            let physical = HorosVolumeLengthROI(type: .tMesure, Float(pix.pixelSpacingX), Float(pix.pixelSpacingY), origin)
            physical?.volumeLength = volumeLength
            physical?.name = record.name
            roi = physical
        } else if record.typeCode == Int(ToolMode.tPlain.rawValue) {
            let length = record.brushMask?.count ?? 0
            guard let width = Int32(exactly: record.brushWidth), let height = Int32(exactly: record.brushHeight), width >= 0, height >= 0,
                  length == Int(width) * Int(height),
                  let originX = Int32(exactly: record.brushOriginX), let originY = Int32(exactly: record.brushOriginY) else { return nil }

            guard let buffer = malloc(length)?.assumingMemoryBound(to: UInt8.self) else { return nil }
            if length > 0, let mask = record.brushMask {
                mask.copyBytes(to: buffer, count: length)
            }

            roi = ROI(texture: buffer, textWidth: width, textHeight: height, textName: record.name,
                      positionX: originX, positionY: originY,
                      spacingX: Float(pix.pixelSpacingX), spacingY: Float(pix.pixelSpacingY), imageOrigin: origin)
            free(buffer)
        } else {
            guard let type = ToolMode(rawValue: .init(truncatingIfNeeded: record.typeCode)) else { return nil }
            roi = ROI(type: type, Float(pix.pixelSpacingX), Float(pix.pixelSpacingY), origin)
            roi?.name = record.name

            if record.typeCode == Int(ToolMode.tROI.rawValue) || record.typeCode == Int(ToolMode.tOval.rawValue) || record.typeCode == Int(ToolMode.t2DPoint.rawValue) {
                roi?.rect = record.rect
            } else if record.typeCode == Int(ToolMode.tText.rawValue) {
                // The point is the label's anchor; the size follows the text.
                if let roi, let anchor = record.points.first {
                    var rect = roi.rect
                    rect.origin = anchor.pointValue
                    roi.rect = rect
                }
            } else {
                roi?.points = myPoints(record.points.map(\.pointValue))
            }
        }

        guard let roi else { return nil }

        roi.comments = record.comments
        roi.thickness = Float(record.thickness)
        roi.opacity = Float(record.opacity)

        // Foundation's MIN and MAX: with a NaN they do not answer what Swift's
        // min and max do (MIN(MAX(NaN, 0), 1) is 1).
        func unit(_ value: Double) -> Double {
            let low = value < 0 ? 0 : value
            return low < 1 ? low : 1
        }
        var color = RGBColor()
        color.red = UInt16(unit(record.red) * 65535.0)
        color.green = UInt16(unit(record.green) * 65535.0)
        color.blue = UInt16(unit(record.blue) * 65535.0)
        roi.rgbcolor = color

        // A path's smoothing is in its payload.
        roi.isSpline = record.isSpline && !(roi is VolumePathROI)
        roi.groupID = record.groupID
        roi.pix = pix

        return roi
    }

    /// The points of a ROI, the mutable list of MyPoint it keeps.
    static func myPoints(_ points: [NSPoint]) -> NSMutableArray { NSMutableArray(array: points.map { MyPoint.point($0) }) }

    // MARK: - Export

    /// Writes every ROI of the series (all temporal positions) to `url`, and
    /// answers why the ROIs the format cannot hold were left out.
    @discardableResult
    static func export(_ viewer: ViewerController, to url: URL) throws -> [String] {
        let series = viewer.interchangeSeries(includingROIs: true)
        let version = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? NSObject) ?? ("" as NSString)
        let generator = NSString(format: "IsiX DICOM Viewer %@", version) as String

        let data: Data
        do {
            data = try ROIInterchange.encode(series, generator: generator)
        } catch let error as ROIInterchangeError where error.code == .noROIs && !series.skippedROIs.isEmpty {
            throw ROIInterchangeError(code: .noROIs, reason: "None of the ROIs of this series can be exported.\n" + listed(series.skippedROIs))
        }

        try data.write(to: url, options: .atomic)
        for reason in series.skippedROIs {
            NSLog("ROI interchange: %@", reason)
        }
        return series.skippedROIs
    }

    /// The panel that asks where to export the ROIs of the series.
    static func exportPanel(for viewer: ViewerController) -> NSSavePanel {
        let panel = NSSavePanel()

        panel.canSelectHiddenExtension = false
        panel.allowedContentTypes = [UTType(filenameExtension: ROIInterchange.fileExtension)!]

        let seriesName = ((viewer.fileList()?.firstObject as? DicomImage)?.series?.name as NSString?) ?? ""
        panel.nameFieldStringValue = NSString(format: "%@ ROIs.%@", seriesName.length != 0 ? seriesName : "Series", ROIInterchange.fileExtension) as String
        return panel
    }

    /// Asks for a destination and writes every ROI of the series.
    static func runExportPanel(for viewer: ViewerController) {
        let panel = exportPanel(for: viewer)
        guard let window = viewer.window else { return }
        panel.beginSheetModal(for: window) { result in
            guard result == .OK, let url = panel.url else {
                return
            }
            exportTelling(viewer, to: url)
        }
    }

    /// Writes every ROI of the series to `url`, and tells the user which were
    /// left out or why there is no file.
    static func exportTelling(_ viewer: ViewerController, to url: URL) {
        do {
            let leftOut = try export(viewer, to: url)
            if !leftOut.isEmpty {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = NSLocalizedString("ROIs Export Warning", comment: "")
                alert.informativeText = String(format: NSLocalizedString("%@ was exported, but some ROIs were left out.\n\n%@", comment: ""),
                                               url.lastPathComponent, listed(leftOut))
                alert.runModal()
            }
        } catch {
            let alert = NSAlert()
            alert.alertStyle = .critical
            alert.messageText = NSLocalizedString("ROIs Export Error", comment: "")
            alert.informativeText = (error as NSError).localizedDescription
            alert.runModal()
        }
    }

    // MARK: - ROI files

    /// Saves `rois`, a list of ROIs (.roi) or the lists of the images of each
    /// time point (.rois_series), as the typedstream that released
    /// Horos/OsiriX read, or tells why there is no file.
    static func saveArchive(_ rois: Any, toFile path: String) {
        telling(path) { try HistoricalArchive.archiveRootObject(rois, toFile: path) }
    }

    /// Saves the values of ROIs as an XML property list, or tells why there is no file.
    static func saveXML(_ values: Any, to url: URL) {
        telling(url.path) {
            try PropertyListSerialization.data(fromPropertyList: values, format: .xml, options: 0).write(to: url, options: .atomic)
        }
    }

    private static func telling(_ path: String, _ save: () throws -> Void) {
        do {
            try save()
        } catch {
            let reason = String(format: NSLocalizedString("%@ was not saved.\n\n%@", comment: "A file of ROIs: its name, and the reason the system gives"),
                                (path as NSString).lastPathComponent, (error as NSError).localizedDescription)
            // The save panel is still answering: the alert waits for it to end.
            onMainRunLoop {
                HorosAlertPanel.runCritical(title: NSLocalizedString("ROIs Save Error", comment: ""), message: reason,
                                            defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
            }
        }
    }

    // MARK: - Import

    static func presentImportError(forPath path: String, error: Error?) {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = NSLocalizedString("ROIs Import Error", comment: "")
        alert.informativeText = String(format: NSLocalizedString("%@ was not imported.\n\n%@", comment: ""),
                                       (path as NSString).lastPathComponent, (error as NSError?)?.localizedDescription ?? "")
        alert.runModal()
    }

    /// The ROIs of an archive and what ROIAssociation matches them by.
    struct ArchiveContent {
        var items: [ROIAssociationItem] = []
        var rois: [ROI] = []
    }

    /// Appends the ROIs of `list`, on image `slice` of time point `movie`,
    /// once each: a physical Length met again under the same identifier is
    /// left out.
    static func append(_ list: [Any], movie: Int32, slice: Int32, fileName: String?, to content: inout ArchiveContent) {
        for object in list {
            guard let roi = object as? ROI else {
                continue
            }

            let item = ROIAssociationItem()
            if let physical = roi as? HorosVolumeLengthROI {
                let duplicate = content.rois.contains {
                    guard let other = $0 as? HorosVolumeLengthROI, let identifier = other.volumeIdentifier as NSString? else { return false }
                    return identifier.isEqual(physical.volumeIdentifier as NSString?)
                }
                if duplicate { continue }
                item.volumeLength = physical.volumeLength as? [String: Any]
            }
            item.sourceIndex = content.items.count
            item.name = roi.name ?? ""
            item.typeCode = Int(roi.type.rawValue)
            item.fileName = fileName
            item.image.temporalIndex = Int(movie)
            item.image.index = Int(slice)
            item.image.hasImageOrigin = true
            item.image.imageOriginX = Double(roi.imageOrigin.x)
            item.image.imageOriginY = Double(roi.imageOrigin.y)
            item.image.pixelSpacingX = roi.pixelSpacingX
            item.image.pixelSpacingY = roi.pixelSpacingY
            item.thickness = Double(roi.thickness)
            item.opacity = Double(roi.opacity)
            item.comments = roi.comments
            item.isSpline = roi.isSpline
            item.groupID = roi.groupID

            let color = roi.rgbcolor
            item.red = Double(color.red) / 65535.0
            item.green = Double(color.green) / 65535.0
            item.blue = Double(color.blue) / 65535.0

            if roi.type == .tROI || roi.type == .tOval || roi.type == .t2DPoint {
                item.hasRect = true
                item.rect = roi.rect
            }

            item.points = (roi.points as? [Any] ?? []).compactMap { $0 as? MyPoint }.map { [Double($0.x), Double($0.y)] }

            content.items.append(item)
            content.rois.append(roi)
        }
    }

    /// Appends the ROI lists of the images of time point `movie`; the
    /// archive's layout is all that says which image a ROI was on.
    static func appendMovie(_ slices: [Any], movie: Int32, fileName: String?, to content: inout ArchiveContent) {
        let first = content.items.count
        for x in 0..<slices.count {
            if let slice = slices[x] as? [Any] {
                append(slice, movie: movie, slice: Int32(x), fileName: fileName, to: &content)
            }
        }
        for item in content.items[first...] {
            item.placement = .seriesSlot
            item.archiveSliceCount = slices.count
        }
    }

    /// Appends the ROIs of an unarchived .roi or .rois_series: lists of
    /// time points of lists of images, lists of images, or a flat list.
    static func appendUnarchived(_ object: Any?, fileName: String?, to content: inout ArchiveContent) {
        guard let root = object as? [Any], let first = root.first else {
            return
        }

        if let firstList = first as? [Any] {
            if firstList.first is [Any] {
                for (y, movie) in root.enumerated() {
                    if let movie = movie as? [Any] {
                        appendMovie(movie, movie: Int32(y), fileName: fileName, to: &content)
                    }
                }
            } else {
                appendMovie(root, movie: 0, fileName: fileName, to: &content)
            }
        } else {
            // A flat list, as Save Selected ROI(s) writes it, names no image.
            let start = content.items.count
            append(root, movie: 0, slice: 0, fileName: fileName, to: &content)
            for item in content.items[start...] {
                item.placement = .displayedImage
            }
        }
    }

    /// An image of the viewer a ROI goes to: the image and the ROI lists of its time point.
    @MainActor struct Target {
        let pix: DCMPix
        let lists: ViewerROISlices
        let index: Int

        /// Adds `roi` to the ROIs of the image and announces it.
        func add(_ roi: ROI, in viewer: ViewerController) {
            lists.list(at: index)?.add(roi)
            viewer.imageView().roiSet(roi)
            postViewerNotification(.OsirixAddROI, viewer, ["ROI": roi, "sliceNumber": NSNumber(value: index)])
        }
    }

    /// The image `x` of time point `y`, when the viewer has it and its ROI list.
    static func target(_ viewer: ViewerController, movie y: Int, image x: Int) -> Target? {
        guard y >= 0, y < Int(viewer.maxMovieIndex()), x >= 0, x < (viewer.pixList(y)?.count ?? 0),
              let pix = viewer.pixList(y)?.object(at: x) as? DCMPix,
              let lists = ViewerROISlices(viewer, movie: y), lists.list(at: x) != nil else { return nil }
        return Target(pix: pix, lists: lists, index: x)
    }

    /// Whether `pix` has a position in the patient: an Image Position
    /// (Patient), or the position of a reconstructed plane. A projection
    /// radiograph (CR, DX, MG, XA) has none. An image that does not say is
    /// taken as placed, and the ROI keeps its millimetres there. The image's
    /// attributes must be loaded, as reading its spacing does.
    private static func hasPatientPosition(_ pix: DCMPix) -> Bool {
        (pix as AnyObject as? ROIPlacementImage)?.isOriginDefined ?? true
    }

    /// Puts a ROI saved on another image, or copied from one, on `pix`, and
    /// answers whether it stayed on the pixels it was on.
    ///
    /// An image with a position in the patient takes it by
    /// `setOriginAndSpacing`: the ROI keeps its size and place in millimetres
    /// from the image origin, its points scaled by the ratio of the two
    /// spacings. An image without one has only its detector: the
    /// millimetres from its corner come from a spacing that a calibration or a
    /// magnification factor changes, and scaling by them would slide the ROI
    /// off what it was drawn on: from 0.124 to 0.125 mm, by 3.4 mm at the far
    /// edge of a 43 cm plate. There the ROI stays on its pixels and takes the
    /// image's spacing and origin as they are, as a reprojected ROI does.
    @discardableResult
    static func place(_ roi: ROI, on pix: DCMPix) -> Bool {
        // The spacing is read first: it loads the attributes the position is part of.
        let spacingX = pix.pixelSpacingX, spacingY = pix.pixelSpacingY
        let origin = DCMPix.originCorrected(accordingToOrientation: pix)
        if spacingX == 0 || spacingY == 0 || hasPatientPosition(pix) {
            roi.setOriginAndSpacing(Float(spacingX), Float(spacingY), origin)
            return false
        }
        roi.imageOrigin = origin
        roi.pixelSpacingX = spacingX
        roi.pixelSpacingY = spacingY
        return true
    }

    /// Places a ROI that no association plan has seen, loaded from a .roi file
    /// onto the displayed image or pasted, by `place(_:on:)`, and appends to
    /// `changes` what the warning after the load or the paste says
    /// (`presentSpacingWarning`) when the ROI was saved on, or copied from, an
    /// image of another pixel spacing. An empty `fileName` is a pasted ROI.
    /// The ROI's own spacing is the one it was saved or copied with; it is
    /// read before `place(_:on:)` gives it the image's. Without an image the
    /// ROI is left as it is.
    static func place(_ roi: ROI, on pix: DCMPix?, from fileName: String, noting changes: inout [ROISpacingChange]) {
        guard let pix else { return }
        let savedX = roi.pixelSpacingX, savedY = roi.pixelSpacingY
        let keptPixels = place(roi, on: pix)
        let openX = pix.pixelSpacingX, openY = pix.pixelSpacingY
        guard ROIAssociation.spacingDiffers(savedX, savedY, openX, openY) else { return }
        changes.append(ROISpacingChange(fileName: fileName, savedPixelSpacingX: savedX, savedPixelSpacingY: savedY,
                                        openPixelSpacingX: openX, openPixelSpacingY: openY, keptPixels: keptPixels))
    }

    /// Says, after an import or a paste, which ROIs went on images of another
    /// pixel spacing, both spacings and how they were placed. A sheet on the
    /// window: the ROIs are already in place and nothing waits for the answer.
    /// Without a window the lines are only logged.
    static func presentSpacingWarning(_ changes: [ROISpacingChange], in window: NSWindow?) {
        let lines = ROIAssociation.spacingNotes(changes)
        if lines.isEmpty { return }
        for line in lines {
            NSLog("ROI association: %@", line)
        }
        guard let window else { return }

        var files: [String] = []
        for change in changes where !change.fileName.isEmpty && !files.contains(change.fileName) {
            files.append(change.fileName)
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        if files.isEmpty {
            alert.messageText = NSLocalizedString("ROIs Paste Warning", comment: "")
            alert.informativeText = String(format: NSLocalizedString("The ROIs were pasted, but they were copied from an image with another pixel spacing.\n\n%@", comment: ""),
                                           listed(lines))
        } else {
            alert.messageText = NSLocalizedString("ROIs Import Warning", comment: "")
            alert.informativeText = String(format: NSLocalizedString("The ROIs of %@ were imported, but they were saved on an image with another pixel spacing.\n\n%@", comment: ""),
                                           ListFormatter.localizedString(byJoining: files), listed(lines))
        }
        alert.beginSheetModal(for: window, completionHandler: nil)
    }

    /// Matches the archived ROIs against the open series and adds them, as
    /// one undo step; nothing is added when the match fails. A ROI saved on
    /// an image of another pixel spacing is placed all the same
    /// (`place(_:on:)`), and a warning says so after the import.
    static func apply(_ items: [ROIAssociationItem], rois: [Any], in viewer: ViewerController) throws {
        if items.isEmpty {
            throw importError(ROIAssociationStatus.insufficient.rawValue, "The archive decoded but contains no ROIs.")
        }

        let targetSeries = viewer.interchangeSeries(includingROIs: false)
        let targets = ROIAssociation.targets(from: targetSeries)
        let movie = Int(viewer.curMovieIndex()), displayedSlice = Int(viewer.imageView().curImage)
        let displayed = targets.firstIndex { $0.temporalIndex == movie && $0.index == displayedSlice } ?? -1
        let plan = ROIAssociation.plan(sources: items, targets: targets, displayedIndex: displayed)
        if plan.canApply == false {
            throw plan.error
        }

        viewer.add(toUndoQueue: "roi")
        viewer.roiSelectDeselectAll(nil)

        var added: UInt = 0
        var spacingChanges: [ROISpacingChange] = []
        for (i, binding) in plan.bindings.enumerated() {
            guard binding.targetIndex >= 0, binding.targetIndex < targets.count, i < rois.count,
                  let roi = rois[i] as? ROI else {
                continue
            }

            let targetImage = targets[binding.targetIndex]
            guard let target = target(viewer, movie: targetImage.temporalIndex, image: targetImage.index) else {
                continue
            }
            let pix = target.pix
            if let physical = roi as? HorosVolumeLengthROI {
                viewer.add(physical, movieIndex: integerValue(physical.volumeLength?["temporalIndex"]))
                added += 1
                continue
            }

            if binding.reoriented {
                roi.points = myPoints(binding.points.filter { $0.count >= 2 }.map { NSMakePoint($0[0], $0[1]) })
                roi.imageOrigin = DCMPix.originCorrected(accordingToOrientation: pix)
                roi.pixelSpacingX = pix.pixelSpacingX
                roi.pixelSpacingY = pix.pixelSpacingY
            } else {
                let keptPixels = place(roi, on: pix)
                if binding.spacingChanged {
                    spacingChanges.append(ROISpacingChange(fileName: items[i].fileName ?? "",
                                                           savedPixelSpacingX: binding.savedPixelSpacingX,
                                                           savedPixelSpacingY: binding.savedPixelSpacingY,
                                                           openPixelSpacingX: binding.openPixelSpacingX,
                                                           openPixelSpacingY: binding.openPixelSpacingY,
                                                           keptPixels: keptPixels))
                }
            }

            roi.pix = pix
            target.add(roi, in: viewer)
            // The ROIs of a .roi file arrive selected, ready to be moved or
            // propagated to the rest of the series.
            if items[i].placement == .displayedImage {
                roi.roImode = ROI_selected
                postViewerNotification(.OsirixROISelected, roi)
            }
            added += 1
        }

        viewer.imageView().setIndex(viewer.imageView().curImage)
        viewer.imageView().needsDisplay = true
        NSLog("ROI association: imported %lu ROI(s)", added)
        presentSpacingWarning(spacingChanges, in: viewer.window)
    }

    /// [value integerValue] on an id: 0 for nil or for an object without it.
    static func integerValue(_ value: Any?) -> Int {
        if let number = value as? NSNumber { return number.intValue }
        if let string = value as? NSString { return string.integerValue }
        return 0
    }

    /// Reads a JSON document, matches it against the open series and creates
    /// the ROIs, as one undo step; answers the ROIs the document had to leave
    /// out. Nothing is added when the file is invalid or does not belong to
    /// the series.
    static func importInterchange(fromPath path: String, into viewer: ViewerController) throws -> [String] {
        let data = try NSData(contentsOfFile: path, options: []) as Data

        let inspection = ROIArchiveFormat.inspectJSON(data)
        if inspection.canImport == false {
            throw importError(inspection.payload.rawValue, inspection.reason)
        }

        let document = try ROIInterchange.decode(data)

        let openSeries = viewer.interchangeSeries(includingROIs: false)
        let plan = ROIAssociation.plan(document: document, against: openSeries)
        if plan.canApply == false {
            throw plan.error
        }

        viewer.add(toUndoQueue: "roi")
        viewer.roiSelectDeselectAll(nil)

        var added: UInt = 0, bindingIndex = 0
        let targets = ROIAssociation.targets(from: openSeries)

        for docImage in document.images {
            for record in docImage.rois {
                if bindingIndex >= plan.bindings.count {
                    break
                }

                let binding = plan.bindings[bindingIndex]
                bindingIndex += 1
                if binding.targetIndex < 0 || binding.targetIndex >= targets.count {
                    continue
                }

                let targetImage = targets[binding.targetIndex]
                guard let target = target(viewer, movie: targetImage.temporalIndex, image: targetImage.index) else {
                    continue
                }
                let pix = target.pix

                if binding.reoriented {
                    record.points = binding.points.filter { $0.count >= 2 }.map { NSValue(point: NSMakePoint($0[0], $0[1])) }
                }

                guard let roi = viewer.roi(fromInterchangeROI: record, pix: pix) else {
                    continue
                }
                if let physical = roi as? HorosVolumeLengthROI {
                    viewer.add(physical, movieIndex: integerValue(physical.volumeLength?["temporalIndex"]))
                    added += 1
                    continue
                }

                target.add(roi, in: viewer)
                added += 1
            }
        }

        viewer.imageView().setIndex(viewer.imageView().curImage)
        viewer.imageView().needsDisplay = true
        NSLog("ROI interchange: imported %lu ROI(s) from %@", added, (path as NSString).lastPathComponent)
        for reason in document.skippedROIs {
            NSLog("ROI interchange: %@", reason)
        }
        return document.skippedROIs
    }

    /// The typedstream of a .roi or .rois_series file, decoded only when it
    /// names no class outside those of a ROI archive: the object, or why it
    /// was refused or could not be read as the failure.
    static func unarchiveObject(withFile path: String) -> (object: Any?, failure: String?) {
        guard let data = FileManager.default.contents(atPath: path) else {
            return (nil, "the file could not be read")
        }
        do {
            return (try RestrictedUnarchiver.unarchiveObject(with: data, allowedClassNames: RestrictedUnarchiver.roiClassNames), nil)
        } catch {
            return (nil, "\(error)")
        }
    }

    /// Classifies JSON / .roi / .rois_series, matches by identity and imports.
    /// A failed or incomplete match adds nothing.
    static func importArchive(fromPath path: String, into viewer: ViewerController) throws {
        let data = try NSData(contentsOfFile: path, options: []) as Data

        switch ROIArchiveFormat.classify(data) {
        case .jsonInterchange:
            return try viewer.importROIInterchange(fromPath: path)
        case .empty:
            throw importError(ROIArchiveKind.empty.rawValue, "The archive decoded but contains no ROIs.")
        case .keyedArchive:
            throw importError(ROIArchiveKind.keyedArchive.rawValue, "NSKeyedArchiver is not a supported rois_series variant. IsiX DICOM Viewer reads NSArchiver typedstreams and the JSON interchange format.")
        case .unknown:
            throw importError(ROIArchiveKind.unknown.rawValue, "This file is not a JSON ROI document or an NSArchiver .roi / .rois_series archive.")
        default:
            break
        }

        let unarchived = unarchiveObject(withFile: path)
        if let reason = unarchived.failure {
            throw importError(ROIArchivePayloadKind.incompatible.rawValue,
                              String(format: "The archive could not be parsed (%@). Nothing was imported.", reason))
        }

        let inspection = ROIArchiveFormat.inspectUnarchived(unarchived.object)
        if inspection.canImport == false {
            throw importError(inspection.payload.rawValue, inspection.reason)
        }

        var content = ArchiveContent()
        appendUnarchived(unarchived.object, fileName: (path as NSString).lastPathComponent, to: &content)
        try apply(content.items, rois: content.rois, in: viewer)
    }

    /// Batch-imports .roi files onto the displayed image. File order and ROI names are not used as keys.
    static func importROIFiles(_ paths: [String], into viewer: ViewerController) throws {
        var content = ArchiveContent()

        for path in paths {
            let data = try NSData(contentsOfFile: path, options: []) as Data

            let kind = ROIArchiveFormat.classify(data)
            if kind != .typedstream {
                throw importError(kind.rawValue, String(format: "%@ is not an NSArchiver .roi file.", (path as NSString).lastPathComponent))
            }

            let unarchived = unarchiveObject(withFile: path)
            if let reason = unarchived.failure {
                throw importError(ROIArchivePayloadKind.incompatible.rawValue,
                                  String(format: "%@ could not be parsed (%@). Nothing was imported.", (path as NSString).lastPathComponent, reason))
            }

            let inspection = ROIArchiveFormat.inspectUnarchived(unarchived.object)
            if inspection.canImport == false {
                throw importError(inspection.payload.rawValue,
                                  String(format: "%@: %@", (path as NSString).lastPathComponent, inspection.reason))
            }

            appendUnarchived(unarchived.object, fileName: (path as NSString).lastPathComponent, to: &content)
        }

        try apply(content.items, rois: content.rois, in: viewer)
    }

    /// Imports a JSON document, with an alert on failure or when ROIs were skipped.
    static func loadInterchangeFile(_ path: String, into viewer: ViewerController) {
        do {
            let skipped = try importInterchange(fromPath: path, into: viewer)
            if !skipped.isEmpty {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = NSLocalizedString("ROIs Import Warning", comment: "")
                alert.informativeText = String(format: NSLocalizedString("%@ was imported, but some ROIs were skipped.\n\n%@", comment: ""),
                                               (path as NSString).lastPathComponent, listed(skipped))
                alert.runModal()
            }
        } catch {
            viewer.presentROIImportError(forPath: path, error: error)
        }
    }
}
