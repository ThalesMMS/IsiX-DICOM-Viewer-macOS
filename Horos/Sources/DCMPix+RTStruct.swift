/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation, �version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE. �See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos. �If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program: � OsiriX
 �Copyright (c) OsiriX Team
 �All rights reserved.
 �Distributed under GNU - LGPL
 �
 �See http://www.osirix-viewer.com/copyright.html for details.
 � � This software is distributed WITHOUT ANY WARRANTY; without even
 � � the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
 � � PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import AppKit
import CoreData
import Foundation
import IsiXDICOMDataset
import IsiXPreferences
import IsiXROI

/// The ROIs an RT structure set describes, made on the images of the series
/// it refers to and saved with them, as the ROIs drawn on those images are.
extension DCMPix {
    /// Converts the RT STRUCT `dcmObject` in ROIs on a thread of its own, shown
    /// in the activity window. Refused when this image's database is one shared
    /// over Bonjour, whichever database the browser shows.
    @objc(createROIsFromRTSTRUCT:)
    public dynamic func createROIs(fromRTSTRUCT dcmObject: DCMObject!) {
        if databaseOfImage()?.isLocal() == false {
            NSLog("Can't (or shouldn't?) export ROIs to Bonjour mounted Database")
            DCMPix.tell(RTStructConversionReport(failure: .sharedDatabase))
            return
        }
        NSLog("createROIsFromRTSTRUCT")
        let dict = NSDictionary(object: dcmObject as Any, forKey: "dcmObject" as NSString)
        let thread = Thread(target: self, selector: #selector(createROIs(fromRTSTRUCTThread:)), object: dict)
        thread.name = NSLocalizedString("Converting RTSTRUCT in ROIs...", comment: "")
        thread.supportsCancel = false
        thread.status = NSLocalizedString("Reading...", comment: "")
        ThreadsManager.default().addThreadAndStart(thread)
    }

    /// The thread's work: the referenced images are read in this image's
    /// database, on a private-queue context of it, on its queue.
    @objc(createROIsFromRTSTRUCTThread:)
    public dynamic func createROIs(fromRTSTRUCTThread dict: NSDictionary!) {
        guard let database = privateQueueDatabase(databaseOfImage()) else { return DCMPix.tell(RTStructConversionReport(failure: .failed)) }
        database.performBlockAndWait {
            self.createROIs(fromRTSTRUCT: dict, in: database)
        }
    }

    /// Whether images of `database`, on its queue, already have ROIs made from
    /// the RT STRUCT `dcmObject`, which a conversion replaces.
    @objc(horos_hasROIsFromRTSTRUCT:inDatabase:)
    dynamic func hasROIs(fromRTSTRUCT dcmObject: DCMObject?, in database: DicomDatabase?) -> Bool {
        var found = false
        if let exception = HorosObjCException.caught({
            found = RTStructConversion(structure: dcmObject, database: database).wasConverted()
        }) {
            _N2LogExceptionImpl(exception, false, "-[DCMPix horos_hasROIsFromRTSTRUCT:inDatabase:]")
        }
        return found
    }

    /// Makes the ROIs of the structure set `dict["dcmObject"]` on the images of
    /// `database` it refers to, adds them to those images' ROIs, in the place of
    /// those a former conversion made, and the files to the database. The user
    /// is told of what was left out.
    @objc(createROIsFromRTSTRUCT:inDatabase:)
    public dynamic func createROIs(fromRTSTRUCT dict: NSDictionary!, in database: DicomDatabase!) {
        autoreleasepool {
            let dcmObject = dict?.object(forKey: "dcmObject") as? DCMObject
            var report = RTStructConversionReport(failure: .failed)
            if let exception = HorosObjCException.caught({
                report = RTStructConversion(structure: dcmObject, database: database).run()
            }) {
                _N2LogExceptionImpl(exception, false, "-[DCMPix createROIsFromRTSTRUCT:inDatabase:]")
            } else if let failure = report.failure {
                _N2LogExceptionImpl(NSException(name: NSExceptionName("RTStruct"), reason: failure.reason), false,
                                    "-[DCMPix createROIsFromRTSTRUCT:inDatabase:]")
            }
            DCMPix.tell(report)
        }
    }

    /// Tells the user what a conversion left out; nothing after a complete one.
    private static func tell(_ report: RTStructConversionReport) {
        if let message = report.message { showRTStructNotice(message) }
    }

    /// Shows `message` from the main run loop: the thread of the conversion
    /// goes on, and ends, without waiting for the answer.
    @objc(horos_showRTStructNotice:)
    static dynamic func showRTStructNotice(_ message: String) {
        onMainRunLoop {
            HorosAlertPanel.runInformational(title: NSLocalizedString("RTSTRUCT", comment: ""), message: message,
                                             defaultButton: nil, alternateButton: nil, otherButton: nil)
        }
    }
}

/// What is asked before the ROIs of an RT STRUCT are made.
@MainActor enum RTStructInvitation {
    /// Whether the user wants the ROIs of `structure`, made on the images of the
    /// database of `pix`. When they were made before, the question says that
    /// they are replaced; otherwise it is only asked when `asksFirst`.
    static func isAccepted(for structure: DCMObject?, on pix: DCMPix?, asksFirst: Bool) -> Bool {
        let database = pix?.databaseOfImage()
        let isConverted = database?.isLocal() == true && pix?.hasROIs(fromRTSTRUCT: structure, in: database) == true
        guard isConverted || asksFirst else { return true }
        let message = isConverted
            ? NSLocalizedString("The ROIs of this RTSTRUCT were already generated. If you generate them again, the generated contours will be replaced, including those you edited. The ROIs you drew are kept.", comment: "Asked before the ROIs of an RTSTRUCT are generated a second time")
            : NSLocalizedString("This series contains RTSTRUCT ROIs. Should I generate the corresponding ROIs on the images series?", comment: "")
        return HorosAlertPanel.runInformational(title: NSLocalizedString("RTSTRUCT", comment: ""), message: message,
                                                defaultButton: isConverted ? NSLocalizedString("Replace", comment: "") : NSLocalizedString("OK", comment: ""),
                                                alternateButton: NSLocalizedString("Cancel", comment: ""),
                                                otherButton: nil) == HorosAlertPanel.defaultResponse
    }
}

/// One conversion of a structure set, step by step as the Objective-C did it.
private struct RTStructConversion {
    let structure: DCMObject?
    let database: DicomDatabase?

    /// The contours of one ROI Number.
    private struct Structure {
        let number: String
        let name: String?
        let frameUID: String?
        let colour: RGBColor
        let contours: [DCMObject]
    }

    /// A contour as it is made into ROIs.
    private struct Contour {
        /// Its place among those of its structure.
        let index: Int
        let type: ToolMode
        let count: Int
        let coordinates: [Float]
        /// The images it names; nil when it names none.
        let referencedSOPs: Set<String>?
    }

    /// What the file of the ROIs of an image holds.
    private enum Stored {
        /// There is no file.
        case nothing
        /// Its ROIs. `isFormer`: in a file of the ROIs folder of former
        /// versions, which is the archive itself and no report.
        case read([ROI], isFormer: Bool)
        /// A damaged file, or one that names a class a ROI archive does not
        /// hold, as that of a plugin: another version may still read it.
        case unreadable
    }

    /// A ROI made on an image.
    private struct Made {
        let roi: ROI
        /// The contour as it was drawn, which `roi` is too unless it was made a brush.
        let outline: ROI
        let image: DCMObject
        let plane: RTStructContours.Plane
    }

    private func floatValue(_ value: Any?) -> Float {
        (value as? NSNumber)?.floatValue ?? (value as? NSString)?.floatValue ?? 0
    }

    /// `array[index]`: nil for no array, an NSRangeException past its end, as -objectAtIndex: answered.
    private func element(_ array: [Any]?, _ index: Int) -> Any? {
        guard let array else { return nil }
        return (array as NSArray).object(at: index)
    }

    private func intValue(_ value: Any?) -> Int32 {
        (value as? NSNumber)?.int32Value ?? (value as? NSString)?.intValue ?? 0
    }

    private func items(_ attribute: DCMAttribute?) -> [Any] {
        (attribute as? DCMSequenceAttribute)?.sequence ?? []
    }

    private func setProgress(_ value: Double) {
        Thread.current.progress = CGFloat(value)
    }

    /// The UIDs of the series the structure set refers to; nil for a reference without one.
    private func seriesUIDs(in frames: DCMAttribute) -> [Any?] {
        var uids: [Any?] = []
        for case let frame as DCMObject in items(frames) {
            for case let study as DCMObject in items(frame.attribute(withName: "RTReferencedStudySequence")) {
                for case let series as DCMObject in items(study.attribute(withName: "RTReferencedSeriesSequence")) {
                    uids.append(series.attributeValue(withName: "SeriesInstanceUID"))
                }
            }
        }
        return uids
    }

    /// The images of all the referenced series: one fetch, rather than one per ROI.
    private func fetchImages(ofSeries uids: [Any?]) -> [NSObject] {
        let predicates = uids.map { NSPredicate(format: "series.seriesDICOMUID == %@", argumentArray: [$0 as Any]) }
        let request = NSFetchRequest<NSFetchRequestResult>(entityName: "Image")
        request.predicate = NSCompoundPredicate(orPredicateWithSubpredicates: predicates)
        var images: [NSObject] = []
        if let exception = HorosObjCException.caught({
            // -executeFetchRequest:error:, as before (NSManagedObjectContext.fetch sends -executeRequest:error:).
            images = ((try? database?.managedObjectContext.__execute(request)) ?? []).map { $0 as AnyObject as! NSObject }
        }) {
            _N2LogExceptionImpl(exception, true, "-[DCMPix createROIsFromRTSTRUCT:inDatabase:]")
        }
        return images
    }

    /// The plane of the image `object`, the one at `index`; nil when its file does not say it.
    private func imagePlane(_ object: DCMObject, at index: Int) -> RTStructContours.Image? {
        // DICOM Pixel Spacing is the row spacing, then the column spacing.
        guard let spacings = object.attributeArray(withName: "PixelSpacing"), spacings.count >= 2,
              let position = object.attributeArray(withName: "ImagePositionPatient"),
              let orientation = object.attributeArray(withName: "ImageOrientationPatient"),
              let plane = RTStructContours.Plane(position: position.prefix(3).map(floatValue),
                                                  orientation: orientation.prefix(6).map(floatValue),
                                                  rowSpacing: floatValue(spacings[0]), columnSpacing: floatValue(spacings[1]),
                                                  thickness: floatValue(object.attributeValue(withName: "SliceThickness"))) else { return nil }
        return RTStructContours.Image(index: index, plane: plane,
                                      seriesUID: object.attributeValue(withName: "SeriesInstanceUID") as? String ?? "",
                                      frameUID: object.attributeValue(withName: "FrameofReferenceUID") as? String,
                                      sopUID: object.attributeValue(withName: "SOPInstanceUID") as? String)
    }

    /// Reads the contours of `item`, whose name and frame of reference are in `names` and `frames` by ROI Number.
    private func readStructure(_ item: DCMObject, names: [String: String], frames: [String: String]) -> Structure {
        let rgb = item.attributeArray(withName: "ROIDisplayColor")
        let colour = RGBColor(red: RTStructContours.colour(floatValue(element(rgb, 0))),
                              green: RTStructContours.colour(floatValue(element(rgb, 1))),
                              blue: RTStructContours.colour(floatValue(element(rgb, 2))))
        let referenced = item.attributeValue(withName: "ReferencedROINumber") as? String
        return Structure(number: referenced ?? "", name: referenced.flatMap { names[$0] },
                         frameUID: referenced.flatMap { frames[$0] }, colour: colour,
                         contours: items(item.attribute(withName: "ContourSequence")).compactMap { $0 as? DCMObject })
    }

    /// The names and the frames of reference of the structures, by ROI Number, a string (IS).
    private func structureNames(in sequence: DCMAttribute) -> (names: [String: String], frames: [String: String]) {
        var names: [String: String] = [:], frames: [String: String] = [:]
        for case let item as DCMObject in items(sequence) {
            guard let number = item.attributeValue(withName: "ROINumber") as? String else { continue }
            names[number] = item.attributeValue(withName: "ROIName") as? String
            frames[number] = item.attributeValue(withName: "ReferencedFrameofReferenceUID") as? String
        }
        return (names, frames)
    }

    /// The contour at `index` of its structure, nil for one no ROI is made of, which `report` counts.
    private func readContour(_ contour: DCMObject, at index: Int, in report: inout RTStructConversionReport) -> Contour? {
        let imageSequence = items(contour.attribute(withName: "ContourImageSequence"))
        let contourImages = Set(imageSequence.compactMap { ($0 as? DCMObject)?.attributeValue(withName: "ReferencedSOPInstanceUID") as? String }
            .filter { !$0.isEmpty })
        let contourType = contour.attributeValue(withName: "ContourGeometricType") as? String
        guard RTStructContours.isSupported(contourType) else {
            NSLog("Contour type %@ is not supported at this time.", contourType ?? "(null)")
            report.unsupportedContours[contourType ?? "?", default: 0] += 1
            return nil
        }
        let count = intValue(contour.attributeValue(withName: "NumberofContourPoints"))
        guard let points = contour.attributeArray(withName: "ContourData"),
              RTStructContours.pointCountMatches(declared: count, coordinates: points.count) else {
            report.damagedContours += 1
            return nil
        }
        return Contour(index: index, type: count == 1 ? .t2DPoint : .tCPolygon, count: Int(count), coordinates: points.map(floatValue),
                       referencedSOPs: imageSequence.isEmpty ? nil : contourImages)
    }

    /// The ROI `contour` of `structure` makes on `image`, which lies on `match`.
    private func makeROI(of contour: Contour, in structure: Structure, on match: RTStructContours.Image, image: DCMObject) -> Made? {
        let plane = match.plane
        let pointList = NSMutableArray()
        for point in plane.points(contour.coordinates, count: contour.count) {
            pointList.add(MyPoint.point(point))
        }

        guard let roi = ROI(type: contour.type, plane.spacingX, plane.spacingY, plane.origin) else { return nil }
        roi.name = structure.name
        roi.rgbcolor = structure.colour
        if contour.type == .t2DPoint, let last = pointList.lastObject as? MyPoint {
            roi.rect = NSRect(x: CGFloat(last.x), y: CGFloat(last.y), width: 1, height: 1)
        } else {
            roi.points = pointList
        }
        roi.opacity = 1.0
        roi.thickness = 1.0
        roi.isSpline = false
        let brush = PreferencesSource.process.preferences[ViewerPreferences.rtStructConvertsToBrush] ? brushROI(of: roi, image: image, plane: plane) : nil
        let made = Made(roi: brush ?? roi, outline: roi, image: image, plane: plane)
        made.roi.persistentID = RTStructROIs.identifier(structureSet: structureUID, number: structure.number, contour: contour.index,
                                                        image: image.attributeValue(withName: "SOPInstanceUID") as? String ?? "")
        return made
    }

    private var structureUID: String { structure?.attributeValue(withName: "SOPInstanceUID") as? String ?? "" }

    /// What repeats `roi`: nil for a ROI no contour makes.
    private func content(of roi: ROI) -> RTStructROIs.Content? {
        let name = roi.name ?? ""
        switch roi.type {
        case .t2DPoint:
            return .init(name: name, shape: .points([roi.rect.origin]))
        case .tCPolygon:
            return .init(name: name, shape: .points((roi.points as? [MyPoint] ?? []).map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) }))
        case .tPlain:
            guard let mask = roi.textureBuffer else { return nil }
            let width = Int(roi.textureWidth), height = Int(roi.textureHeight)
            return .init(name: name, shape: .brush(x: Int(roi.textureUpLeftCornerX), y: Int(roi.textureUpLeftCornerY), width: width, height: height,
                                                   mask: Data(bytes: mask, count: width * height)))
        default:
            return nil
        }
    }

    /// The ROIs of `previous`, those of an image, that `made` does not repeat.
    private func kept(of previous: [ROI], beside made: [Made]) -> [ROI] {
        // A contour made a brush before, when the setting was another, is compared as one.
        let brushes = Set(previous.filter { $0.type == .tPlain }.map { $0.name ?? "" })
        let generated = made.map { made in
            let isCompared = made.roi === made.outline && brushes.contains(made.outline.name ?? "")
            let brush = isCompared ? brushROI(of: made.outline, image: made.image, plane: made.plane) : made.roi
            return RTStructROIs.Entry(identifier: made.roi.persistentID, contents: [made.outline, brush].compactMap { $0.flatMap(content(of:)) })
        }
        let entries = previous.map { RTStructROIs.Entry(identifier: $0.persistentID, contents: [content(of: $0)].compactMap { $0 }) }
        return RTStructROIs.kept(of: entries, beside: generated).map { previous[$0] }
    }

    /// The file of the ROIs of `image`, among `reports` or, without them, those of its study.
    private func roiPath(of image: NSObject, among reports: NSArray? = nil) -> String? {
        let study = image.value(forKeyPath: "series.study") as AnyObject?
        return study?.perform(#selector(DicomStudy.roiPath(forImage:inArray:)), with: image, with: reports)?.takeUnretainedValue() as? String
    }

    /// The ROIs in the file at `path`. An archive may hold something else than
    /// ROIs beside them, which is left out, as the viewer does.
    private func storedROIs(at path: String) -> Stored {
        let report = SRAnnotation.roi(fromDICOM: path)
        if report == nil, !FileManager.default.fileExists(atPath: path) { return .nothing }
        guard let rois = RestrictedUnarchiver.unarchiveROIs(with: report ?? FileManager.default.contents(atPath: path)) else { return .unreadable }
        return .read(rois.compactMap { $0 as? ROI }, isFormer: report == nil)
    }

    /// Whether an image the structure set refers to has ROIs it made: by their
    /// identifier, which needs no contour, or, for those made before they had
    /// one, by comparing the contours of the structures of the same names. It
    /// ends at the first image that has them.
    func wasConverted() -> Bool {
        guard let frameSequence = structure?.attribute(withName: "ReferencedFrameofReferenceSequence"),
              let roiSequence = structure?.attribute(withName: "StructureSetROISequence"),
              let contourSequence = structure?.attribute(withName: "ROIContourSequence") else { return false }
        let series = seriesUIDs(in: frameSequence)
        if series.isEmpty { return false }
        let (names, frames) = structureNames(in: roiSequence)
        let structures = items(contourSequence).compactMap { ($0 as? DCMObject).map { readStructure($0, names: names, frames: frames) } }
        let structureUID = structureUID
        var contours: [Int: [Contour]] = [:]
        var reports = StudyROIReports(), ignored = RTStructConversionReport()
        for image in fetchImages(ofSeries: series) {
            let ofImage = (image as? DicomImage).flatMap { reports.reports(of: $0) as NSArray? }
            guard let path = roiPath(of: image, among: ofImage), case let .read(previous, _) = storedROIs(at: path), !previous.isEmpty else { continue }

            let identifiers = Set(previous.compactMap(\.persistentID))
            let imageUID = image.value(forKey: "sopInstanceUID") as? String ?? ""
            let isIdentified = !identifiers.isEmpty && structures.contains { structure in
                structure.contours.indices.contains { index in
                    RTStructROIs.identifier(structureSet: structureUID, number: structure.number, contour: index, image: imageUID)
                        .map { identifiers.contains($0) } ?? false
                }
            }
            if isIdentified { return true }

            let previousNames = Set(previous.map { $0.name ?? "" })
            let named = structures.indices.filter { previousNames.contains(structures[$0].name ?? "") }
            guard !named.isEmpty, let file = (image.value(forKey: "completePath") as? String).flatMap({ DCMObject.object(contentsOfFile: $0) }),
                  let candidate = imagePlane(file, at: 0) else { continue }
            var made: [Made] = []
            for position in named {
                let structure = structures[position]
                let read = contours[position] ?? structure.contours.enumerated().compactMap { readContour($0.element, at: $0.offset, in: &ignored) }
                contours[position] = read
                for contour in read where !RTStructContours.matchingImages(for: contour.coordinates, in: [candidate], frameUID: structure.frameUID,
                                                                           referencedSOPs: contour.referencedSOPs).isEmpty {
                    if let roi = makeROI(of: contour, in: structure, on: candidate, image: file) { made.append(roi) }
                }
            }
            if kept(of: previous, beside: made).count < previous.count { return true }
        }
        return false
    }

    /// The conversion, and what it left out; its failures are those the
    /// Objective-C raised as an "RTStruct" exception.
    func run() -> RTStructConversionReport {
        guard let refFrameSequence = structure?.attribute(withName: "ReferencedFrameofReferenceSequence") else {
            return .init(failure: .incomplete("ReferencedFrameofReferenceSequence not found"))
        }
        setProgress(0)
        let series = seriesUIDs(in: refFrameSequence)
        setProgress(0.1)
        if series.isEmpty { return .init(failure: .incomplete("No reference series found.")) }

        let images = fetchImages(ofSeries: series)
        if images.isEmpty { return .init(failure: .missingSeries(series.compactMap { $0 as? String })) }

        // The parsed file of each image, by the image's place in the list: nil
        // for one that does not parse, whose contours are left out.
        var report = RTStructConversionReport()
        let parsed = images.enumerated().map { index, image in
            let path = image.value(forKey: "completePath") as? String
            let object = path.flatMap { DCMObject.object(contentsOfFile: $0) }
            if object == nil {
                NSLog("RTStruct: the referenced image file %@ could not be read", path ?? "(null)")
                report.unreadableFiles.insert(path ?? "\(index)")
            }
            return object
        }

        guard let roiSequence = structure?.attribute(withName: "StructureSetROISequence") else {
            return .init(failure: .incomplete("StructureSetROISequence not found"))
        }
        let (names, frames) = structureNames(in: roiSequence)

        guard let contourSequence = structure?.attribute(withName: "ROIContourSequence") else {
            return .init(failure: .incomplete("ROIContourSequence not found"))
        }
        let contourItems = items(contourSequence)
        let numStructs = Int32(truncatingIfNeeded: contourItems.count)
        var structureIndex: UInt32 = 0
        var rois = Array(repeating: [Made](), count: images.count)
        var candidates: [RTStructContours.Image] = []
        for case let (index, object?) in parsed.enumerated() {
            if let candidate = imagePlane(object, at: index) { candidates.append(candidate) } else { report.imagesWithoutPlane += 1 }
        }

        for case let item as DCMObject in contourItems {
            let structure = readStructure(item, names: names, frames: frames)
            NSLog("roiName = %@", structure.name ?? "(null)")

            for (position, contourItem) in structure.contours.enumerated() {
                report.contours += 1
                guard let contour = readContour(contourItem, at: position, in: &report) else { continue }
                let matches = RTStructContours.matchingImages(for: contour.coordinates, in: candidates, frameUID: structure.frameUID,
                                                             referencedSOPs: contour.referencedSOPs)
                if matches.isEmpty { report.contoursWithoutImage += 1 }
                for match in matches {
                    guard let image = parsed[match.index], let made = makeROI(of: contour, in: structure, on: match, image: image) else { continue }
                    rois[match.index].append(made)
                }
            }
            structureIndex += 1
            Thread.current.progress = CGFloat(RTStructContours.progress(after: structureIndex, of: numStructs))
        }

        // The ROIs go with each image's own, in the file of its ROIs, in the
        // place of those a former conversion made: the volume of a structure
        // adds up its contours of one plane.
        var newFiles: [String] = []
        for (index, image) in images.enumerated() where !rois[index].isEmpty {
            var path = roiPath(of: image)
            var all = rois[index].map(\.roi)
            var formerFile: String?
            switch path.map(storedROIs(at:)) {
            case nil:
                path = database?.uniquePathForNewDataFile(withExtension: "dcm")
            case .nothing?:
                break
            case let .read(previous, isFormer)?:
                all.append(contentsOf: kept(of: previous, beside: rois[index]))
                // Its ROIs go to a new report, as when the viewer saves them.
                if isFormer {
                    formerFile = path
                    path = database?.uniquePathForNewDataFile(withExtension: "dcm")
                }
            case .unreadable?:
                NSLog("RTStruct: the ROIs of an image were not saved, its existing ones could not be read: %@", path ?? "(null)")
                report.unreadableArchives += 1
                continue
            }
            // A report only linked where it was is not written over: a copy of it is.
            if let former = path, let study = image.value(forKeyPath: "series.study") as? DicomStudy {
                do {
                    path = try study.roiFile(toWriteOver: former)
                } catch {
                    NSLog("RTStruct: the ROIs of an image were not saved, its linked ROI report could not be copied: %@", error.localizedDescription)
                    report.unsavedImages += 1
                    continue
                }
            }
            // Without a file of these ROIs there is nothing to index: one that is there is a former one.
            guard let path, SRAnnotation.archiveROIs(asDICOM: all, toPath: path, forImage: image) != nil else {
                NSLog("RTStruct: the ROIs of an image could not be written")
                report.unsavedImages += 1
                continue
            }
            if let formerFile { try? FileManager.default.removeItem(atPath: formerFile) }
            report.savedROIs += rois[index].count
            newFiles.append(path)
        }
        if !newFiles.isEmpty, let database { DatabaseIngest.process.index(newFiles, preset: .generated, in: database) }
        return report
    }

    /// The ROI as a brush, when the preferences ask for brushes: a polygon or a
    /// pencil filled into a texture the size of the image, kept when not empty.
    private func brushROI(of roi: ROI, image: DCMObject, plane: RTStructContours.Plane) -> ROI? {
        if roi.type == .tOval {
            let points = roi.points
            roi.type = .tCPolygon
            roi.points = points
        }
        guard roi.type == .tCPolygon || roi.type == .tOPolygon || roi.type == .tPencil else { return nil }
        var size = NSSize.zero, origin = NSPoint.zero
        guard let texture = DCMPix.getMapFromRTSTRUCTROI(roi, width: intValue(image.attributeValue(withName: "Columns")),
                                                        height: intValue(image.attributeValue(withName: "Rows")),
                                                        size: &size, origin: &origin) else { return nil }
        defer { free(texture) }
        guard let brush = ROI(texture: texture, textWidth: Int32(size.width), textHeight: Int32(size.height), textName: roi.name,
                              positionX: Int32(origin.x), positionY: Int32(origin.y), spacingX: plane.spacingX, spacingY: plane.spacingY,
                              imageOrigin: plane.origin), !brush.reduceTextureIfPossible() else { return nil }
        brush.rgbcolor = roi.rgbcolor
        brush.opacity = 0.5
        return brush
    }
}
