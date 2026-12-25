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
import IsiXContracts
import IsiXDICOMFile
import IsiXImaging

/// A secondary capture of the displayed colours, one instance per slice.
/// A private staging directory keeps a cancelled sequence out of the database.
@MainActor final class DCEMapExport {
    enum Failure: Error { case sourceChanged, write, indexing }

    private let database: DicomDatabase
    private let study: DicomStudy
    private let studyUID: String
    private let writer = DICOMExport()
    private let folder: URL
    private var instances: [(url: URL, uid: String)] = []
    private let description: String

    init(viewer: ViewerController, context: DCEContext, settings: DCEMapPlane.Settings,
         scale: ClosedRange<Double>) throws {
        guard let database = DatabaseIngest.process.browserDatabase, database.isLocal(), !database.isReadOnly,
              let study = context.pix(phase: 0, slice: 0, in: viewer)?.imageObj()?.series?.study,
              !study.isDeleted, study.managedObjectContext === database.managedObjectContext,
              let uid = study.studyInstanceUID, !uid.isEmpty else { throw Failure.sourceChanged }
        self.study = study
        studyUID = uid
        self.database = database
        let now = Calendar.current.dateComponents([.minute, .second], from: Date())
        writer.beginSeries(withNumber: SeriesExportSettings.seriesNumber(.series, minute: now.minute ?? 0, second: now.second ?? 0))
        writer.setSeriesDescription("DCE \(settings.metric.rawValue) - RGB visualization")
        let p = settings.parameters
        description = "DCE RGB visualization only. No parametric pixel values. Metric \(settings.metric.rawValue), "
            + "range \(scale.lowerBound)...\(scale.upperBound), baseline 1-\(p.baselineCount), "
            + "early \(p.earlyPhase + 1), subtraction \(p.subtractionPhase + 1), "
            + "Gaussian sigma \(settings.sigma) px, minimum baseline \(settings.minimumBaseline)."
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
    }

    func discardStaging() {
        try? FileManager.default.removeItem(at: folder)
    }

    private static func value(_ item: IsiXDCMTKItem, _ tag: UInt32) -> String? {
        item.string(forTag: tag).map { String(cString: $0) }
    }

    /// A study UID alone does not distinguish database rows filed under
    /// different patients. Every phase contributing to this plane must
    /// belong to the same live study, including phases without an ROI.
    private func sourcePlane(slice: Int, viewer: ViewerController, context: DCEContext) throws -> DCMPix {
        guard let first = context.pix(phase: 0, slice: slice, in: viewer) else { throw Failure.sourceChanged }
        for phase in 0..<context.phaseCount {
            guard let image = context.pix(phase: phase, slice: slice, in: viewer)?.imageObj(),
                  !image.isDeleted, let series = image.series, !series.isDeleted, series.study === study
            else { throw Failure.sourceChanged }
        }
        return first
    }

    func append(rgb: [UInt8], slice: Int, viewer: ViewerController, context: DCEContext) throws {
        let pix = try sourcePlane(slice: slice, viewer: viewer, context: context)
        guard slice == instances.count, let source = pix.imageObj(), !study.isDeleted,
              let path = source.completePath(), !path.isEmpty, rgb.count == pix.pwidth * pix.pheight * 3,
              let instance = source.sopInstanceUID(), !instance.isEmpty,
              let originalSeries = source.series?.seriesDICOMUID, !originalSeries.isEmpty,
              let seriesUID = writer.horos_seriesUID, seriesUID != originalSeries else {
            throw Failure.sourceChanged
        }

        var orientation = [Float](repeating: 0, count: 9)
        pix.orientation(&orientation)
        let grid = DCEMapPlane.Grid(width: pix.pwidth, height: pix.pheight,
                                    spacing: [pix.pixelSpacingY, pix.pixelSpacingX],
                                    origin: [pix.originX, pix.originY, pix.originZ],
                                    orientation: orientation.prefix(6).map(Double.init),
                                    thickness: pix.sliceThickness == 0 ? nil : pix.sliceThickness,
                                    reference: pix.frameofReferenceUID)
        let image = SecondaryCaptureExport.Image(
            width: grid.width, height: grid.height, samplesPerPixel: 3, bitsPerSample: 8,
            isSigned: false, offset: 0, slope: 1, windowWidth: -1, windowLevel: -1,
            spacingX: Float(pix.pixelSpacingX), spacingY: Float(pix.pixelSpacingY),
            sliceThickness: Float(pix.sliceThickness), orientation: Array(orientation.prefix(6)),
            position: grid.origin.map(Float.init), slicePosition: Float(pix.sliceLocation),
            transform: .identity.derived())
        let destination = folder.appendingPathComponent("\(slice + 1).dcm")
        try HorosObjCException.throwing({ _ in Failure.write }) {
            // Write over the same header we verified. Reopening by path could
            // inherit the metadata of another instance of this study.
            let file = IsiXDCMTKFile()
            try file.read(fileAtPath: path)
            guard Self.value(file.dataset, 0x0020_000d) == studyUID,
                  Self.value(file.dataset, 0x0020_000e) == originalSeries,
                  Self.value(file.dataset, 0x0008_0018) == instance,
                  Self.value(file.dataset, 0x0020_0052) == grid.reference
            else { throw Failure.sourceChanged }
            let dataset = file.dataset
            // Drop the source pixel payload before the shared writer loads
            // deferred values, especially for large multiframe objects. Neither
            // float pixels nor their real-world units describe an RGB capture.
            dataset.removeAllElements(ofGroup: 0x7fe0)
            for tag: UInt32 in [0x0040_9096, 0x0020_9221, 0x0020_9222, 0x0020_9311] {
                dataset.removeElement(forTag: tag)
            }
            try rgb.withUnsafeBufferPointer { bytes in
                guard let base = bytes.baseAddress else { throw Failure.write }
                SecondaryCaptureDataset.writeImage(
                    into: file, image: image, pixels: UnsafeMutablePointer(mutating: base),
                    seriesUID: seriesUID, seriesDescription: writer.horos_seriesDescription,
                    seriesNumber: writer.horos_seriesNumber, instanceNumber: Int32(slice + 1),
                    modalityAsSource: false, overDICOMSource: true, anatomyFrame: pix.frameNo)
                try dataset.putString("DERIVED\\SECONDARY", forTag: 0x0008_0008)
                try dataset.putString(description, forTag: 0x0008_2111)
                guard case .written(let written) = writer.write(file, to: destination.path),
                      written == destination.path else { throw Failure.write }
            }
        }

        let check = IsiXDCMTKFile()
        try check.read(fileAtPath: destination.path)
        let data = check.dataset
        guard Self.value(data, 0x0020_000d) == studyUID, Self.value(data, 0x0020_000e) == seriesUID,
              let sop = Self.value(data, 0x0008_0018), !sop.isEmpty, sop != instance,
              Self.value(check.metaInfo, 0x0002_0003) == sop,
              Self.value(data, 0x0008_0016) == SecondaryCaptureExport.secondaryCaptureStorage,
              !instances.contains(where: { $0.uid == sop }), Self.matches(data, grid: grid),
              let pixels = data.bytes(forTag: 0x7fe0_0010), pixels.count == rgb.count + rgb.count % 2,
              pixels.prefix(rgb.count).elementsEqual(rgb) else {
            throw Failure.write
        }
        instances.append((destination, sop))
    }

    private static func matches(_ data: IsiXDCMTKItem, grid: DCEMapPlane.Grid) -> Bool {
        func integer(_ tag: UInt32) -> Int? {
            var value: UInt16 = 0
            return data.getUInt16(&value, forTag: tag, index: 0) ? Int(value) : nil
        }
        func numbers(_ tag: UInt32, count: Int) -> [Double] {
            var values = [Double](repeating: 0, count: count + 1)
            guard data.getFloat64Values(&values, count: UInt(count + 1), forTag: tag) == UInt(count) else { return [] }
            return Array(values.prefix(count))
        }
        let thickness = numbers(0x0018_0050, count: 1).first
        guard let width = integer(0x0028_0011), let height = integer(0x0028_0010),
              value(data, 0x0028_0004) == "RGB", integer(0x0028_0002) == 3, integer(0x0028_0006) == 0,
              integer(0x0028_0100) == 8, integer(0x0028_0101) == 8, integer(0x0028_0103) == 0,
              !data.hasElement(forTag: 0x0028_0008, length: nil),
              thickness != nil || !data.hasElement(forTag: 0x0018_0050, length: nil) else { return false }
        return grid.matches(.init(width: width, height: height, spacing: numbers(0x0028_0030, count: 2),
                                  origin: numbers(0x0020_0032, count: 3), orientation: numbers(0x0020_0037, count: 6),
                                  thickness: thickness, reference: value(data, 0x0020_0052)))
    }

    /// Publish all files in the original store as one atomic operation. A
    /// partial index, a reused record or an unexpected study rolls it back.
    func commit(viewer: ViewerController, context: DCEContext, stillCurrent: @escaping @MainActor () -> Bool) async throws {
        guard instances.count == context.sliceCount, !instances.isEmpty,
              let seriesUID = writer.horos_seriesUID,
              let store = database.managedObjectContext as? N2ManagedObjectContext,
              study.managedObjectContext === store, !study.isDeleted, study.studyInstanceUID == studyUID,
              DatabaseIngest.process.browserDatabase === database, !database.isReadOnly, context.isCurrent(in: viewer)
        else { throw Failure.sourceChanged }
        var pending: [String: String] = [:]
        var committed = false
        defer {
            if !committed {
                for path in pending.keys { try? FileManager.default.removeItem(atPath: path) }
            }
        }
        for instance in instances {
            try Task.checkCancellation()
            guard let path = database.uniquePathForNewDataFile(withExtension: "dcm") else { throw Failure.write }
            try FileManager.default.copyItem(atPath: instance.url.path, toPath: path)
            pending[path] = instance.uid
            // A viewer or database change, or a click on Cancel, can occur
            // even during the copy of the final plane. Do not publish it.
            await Task.yield()
            try Task.checkCancellation()
            guard DatabaseIngest.process.browserDatabase === database, !database.isReadOnly else {
                throw Failure.sourceChanged
            }
        }
        guard database.managedObjectContext === store, study.managedObjectContext === store,
              !study.isDeleted, study.studyInstanceUID == studyUID, context.isCurrent(in: viewer),
              stillCurrent() else { throw Failure.sourceChanged }
        var error: NSError?
        guard database.save(&error) else { throw error ?? Failure.indexing as NSError }
        let expected = pending
        try HorosObjCException.throwing({ _ in Failure.indexing }) {
            try store.performAtomicChanges { _ in
                MainActor.assumeIsolated {
                    guard !Task.isCancelled, context.isCurrent(in: viewer),
                          let identifiers = DatabaseIngest.process.index(Array(expected.keys), preset: .generated, in: self.database),
                          identifiers.count == expected.count else { return false }
                    var missing = expected
                    var importedSeries: DicomSeries?
                    for case let id as NSManagedObjectID in identifiers {
                        guard let image = try? store.existingObject(with: id) as? DicomImage, !image.isDeleted,
                              let series = image.series, series.study === self.study, series.seriesDICOMUID == seriesUID,
                              importedSeries == nil || series === importedSeries,
                              let path = image.completePath(), let uid = missing.removeValue(forKey: path),
                              image.sopInstanceUID() == uid else { return false }
                        importedSeries = series
                    }
                    return missing.isEmpty && !Task.isCancelled && !self.database.isReadOnly &&
                        self.database.managedObjectContext === store && DatabaseIngest.process.browserDatabase === self.database &&
                        !self.study.isDeleted && self.study.studyInstanceUID == self.studyUID && stillCurrent()
                }
            }
        }
        committed = true
    }
}
