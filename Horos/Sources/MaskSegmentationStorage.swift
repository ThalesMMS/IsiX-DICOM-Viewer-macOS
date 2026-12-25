//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import DicomData
import DicomObjects
import DicomSEG
import Foundation
import IsiXSegmentation
import simd

// A mask layer written as a DICOM segmentation object, and segmentation
// objects read back as mask layers, through the DICOM library. Nothing here
// touches the database or a viewer: the caller gives the layer, the images it
// lies on and the files, and puts what comes back where it belongs. Runs on
// any thread.

/// Why a layer could not be written, or an object read.
enum MaskSegmentationStorageError: Error, Equatable {
    /// The layer has no label, no voxel with a label, or no image positions.
    case nothingToWrite(String)
    /// The file is not a segmentation object the library reads.
    case notSegmentation(String)
    /// The frames do not have the images' size, or lie on none of them.
    case dimensionMismatch(String)
    /// A segmentation type no layer can hold, or a compression the library does not decode.
    case unsupported(String)
    /// The stored frames, or one of them, cannot be decoded.
    case damaged(String)
    case cancelled

    var message: String {
        switch self {
        case .nothingToWrite(let text), .notSegmentation(let text), .dimensionMismatch(let text), .unsupported(let text),
             .damaged(let text):
            return text
        case .cancelled:
            return "Cancelled."
        }
    }
}

/// The Cancel and the progress of a read, handed to the library's progress,
/// which wants them sendable. The read calls them on the thread that asked
/// for it, during the call, so they are not shared.
private struct MaskReadCallbacks: @unchecked Sendable {
    let isCancelled: () -> Bool
    let report: (Double) -> Void
}

/// The images a layer lies on, and the study they belong to.
struct MaskSegmentationSource: Sendable {
    var studyInstanceUID: String
    var seriesInstanceUID: String
    var frameOfReferenceUID: String?
    /// One for each slice of the layer, in order.
    var slices: [MaskSourceSlice]
    /// Images of the series, which the object cites when its slices name none:
    /// an object that cites no image does not say which series it is of.
    var seriesInstances: [String] = []
    var sopClassUID: String?
    var columnSpacing: Double?
    var rowSpacing: Double?
    var sliceThickness: Double?
    /// An image of the series, whose patient and study attributes the object repeats.
    var headerFile: URL?
}

/// How the object is written.
struct MaskSegmentationWriteOptions: Sendable {
    var binary = false
    var seriesDescription = ""
    var algorithmName: String?
    var algorithmVersion: String?
    /// What made each label, by its value, as the segmentation the layer comes
    /// from says; for the labels neither a review nor `algorithmName` tells of.
    var origins = [Int:MaskSegmentAlgorithm]()
    var seriesNumber = 1
    var manufacturer = ""
    var softwareVersions = ""
    var trackingUIDs = [Int:String]()
    var review: AnatomyReviewRecord?
}

/// A Part 10 segmentation object ready to be put in the database.
struct MaskSegmentationFile: Sendable {
    let data: Data
    let seriesInstanceUID: String
    let sopInstanceUID: String
    let sopClassUID: String
    let trackingUIDs: [Int:String]
    let algorithms: [Int:MaskSegmentAlgorithm]
}

/// What the header of a segmentation object says, without its pixels.
struct MaskSegmentationHeader: Sendable, Equatable {
    enum Kind: Sendable, Equatable { case labelMap, binary, fractional, unknown }
    let kind: Kind
    /// Without the background.
    let segmentCount: Int
    let referencedSeries: Set<String>
    let referencedInstances: Set<String>
    let frameOfReferenceUID: String?

    /// Whether the object, one of the series' study, is of the series `uid`
    /// or of images of it. An object that cites nothing, as earlier versions
    /// wrote a mask from a resliced stack, may be of any series in its frame
    /// of reference: the positions of its frames decide when it is read.
    func derives(fromSeries uid: String, instances: Set<String>, frameOfReferenceUID frame: () -> String?) -> Bool {
        if referencedSeries.isEmpty, referencedInstances.isEmpty {
            guard let own = frameOfReferenceUID, !own.isEmpty else { return false }
            return own == frame()
        }
        return referencedSeries.contains(uid) || !referencedInstances.isDisjoint(with: instances)
    }
}

/// One layer read back from a segmentation object.
struct MaskSegmentationLayer: Sendable {
    let name: String
    let labels: [MaskLabel]
    let volume: MaskLabelVolume
    var trackingUIDs = [Int:String]()
    var algorithms = [Int:MaskSegmentAlgorithm]()
    var instanceUID: String?
    var review: AnatomyReviewRecord?
}

enum MaskSegmentationStorage {
    /// Segment labels and tracking identifiers are LO and UT values of at most 64 characters here.
    private static let labelLength = 64

    // MARK: writing

    /// The layer's labels and voxels as a segmentation object over `source`.
    /// `report` hears the fraction done; `isCancelled` is asked between steps.
    static func encode(volume: MaskLabelVolume, labels: [MaskLabel], name: String, source: MaskSegmentationSource,
                       options: MaskSegmentationWriteOptions, isCancelled: () -> Bool = { false },
                       report: (Double) -> Void = { _ in }) throws -> MaskSegmentationFile {
        let plans = MaskSegmentPlan.segments(of: labels)
        guard !plans.isEmpty else { throw MaskSegmentationStorageError.nothingToWrite("The layer has no label to write.") }
        guard source.slices.count == volume.slices else {
            throw MaskSegmentationStorageError.dimensionMismatch("The layer has \(volume.slices) slices; its series has \(source.slices.count) images.")
        }
        report(0.05)
        let planes = MaskSegmentPlan.planes(of: volume, labels: labels)
        if isCancelled() { throw MaskSegmentationStorageError.cancelled }
        report(0.3)

        let measures = pixelMeasures(source)
        let frames = planes.enumerated().map { index, plane in
            let slice = source.slices[index]
            let references = slice.sopInstanceUID.map { uid in
                [DicomSourceImageReference(referencedSOPClassUID: source.sopClassUID, referencedSOPInstanceUID: uid,
                                           referencedFrameNumbers: slice.frameNumber.map { [$0] } ?? [])]
            } ?? []
            let orientation = slice.orientation
            let geometry = DicomFrameGeometry(
                frameIndex: index, imagePositionPatient: slice.origin,
                imageOrientationPatient: DicomPlaneOrientation(row: SIMD3(orientation[0], orientation[1], orientation[2]),
                                                               column: SIMD3(orientation[3], orientation[4], orientation[5])),
                pixelMeasures: measures)
            let pixels: DicomLabelmapPlane
            switch plane {
            case .uint8(let values): pixels = .uint8(values)
            case .uint16(let values): pixels = .uint16(values)
            }
            return DicomSegmentationFrame(index: index, segmentNumber: 0, geometry: geometry,
                                          sourceImageReferences: references, pixelData: .labelmap(pixels),
                                          segmentAttribution: .unattributed)
        }
        let background = DicomSegment(number: 0, label: "Background", algorithmType: "MANUAL",
                                      propertyCategory: concept(MaskSegmentCodes.backgroundCategory),
                                      propertyType: concept(MaskSegmentCodes.backgroundType))
        let segments = [background] + plans.map { segment($0, options: options) }
        if options.review != nil, segments.dropFirst().contains(where: { $0.description == nil }) {
            throw MaskSegmentationStorageError.unsupported("The review has incomplete segment references.")
        }
        let named = source.slices.compactMap(\.sopInstanceUID)
        let instances = (named.isEmpty ? source.seriesInstances : named).map {
            DicomSourceImageReference(referencedSOPClassUID: source.sopClassUID, referencedSOPInstanceUID: $0)
        }
        let labelMap = DicomSegmentation(
            frameOfReferenceUID: source.frameOfReferenceUID, segmentationType: .labelmap,
            rows: volume.rows, columns: volume.columns, referencedSeriesInstanceUIDs: [source.seriesInstanceUID],
            segments: segments, frames: frames, contentLabel: "SEGMENTATION",
            contentDescription: String(name.prefix(labelLength)),
            referencedInstancesBySeries: instances.isEmpty ? [:] : [source.seriesInstanceUID: instances],
            sharedFunctionalGroups: [.pixelMeasures, .planeOrientation], pixelPaddingValue: 0)

        let header = source.headerFile.flatMap(studyHeader)
        var build = buildOptions(header: header, options: options)
        build.referencedInstancesBySeries = labelMap.referencedInstancesBySeries
        let seriesUID = DicomDataSetWriter.makeUID(), instanceUID = DicomDataSetWriter.makeUID()
        var dataSet: DicomDataSet, syntax: DicomTransferSyntax, sopClassUID: String
        if options.binary {
            guard let plan = DicomSegmentationBuilder.binaryPlan(forLabelmap: labelMap) else {
                throw MaskSegmentationStorageError.nothingToWrite("The layer holds no voxel with a label.")
            }
            dataSet = DicomSegmentationBuilder.binaryDataSet(convertingLabelmap: labelMap, plan: plan,
                                                             studyInstanceUID: source.studyInstanceUID,
                                                             seriesInstanceUID: seriesUID, sopInstanceUID: instanceUID,
                                                             options: build)
            syntax = .explicitVRLittleEndian
            sopClassUID = DicomSegmentationBuilder.segmentationStorageSOPClassUID
        } else {
            (dataSet, syntax) = try DicomSegmentationBuilder.encodedDataSet(
                from: labelMap, studyInstanceUID: source.studyInstanceUID, seriesInstanceUID: seriesUID,
                sopInstanceUID: instanceUID, encoding: .rleLossless, options: build)
            sopClassUID = DicomSegmentationBuilder.labelMapSegmentationStorageSOPClassUID
        }
        // Study attributes the build options do not carry. Without them the
        // object says less of its study than the images it was made of.
        for (tag, vr) in [(0x0008_1030, DicomVR.LO), (0x0008_0080, DicomVR.LO), (0x0008_1050, DicomVR.PN), (0x0010_1010, DicomVR.AS)]
        where dataSet[tag] == nil {
            let text = studyValue(header, tag)
            if !text.isEmpty { dataSet.set(DicomDataElement(tag: tag, vr: vr, value: .strings([text]))) }
        }
        if isCancelled() { throw MaskSegmentationStorageError.cancelled }
        report(0.8)
        let data = try DicomDataSetWriter.part10Data(from: dataSet, options: DicomPart10WriterOptions(
            transferSyntax: syntax, mediaStorageSOPClassUID: sopClassUID, mediaStorageSOPInstanceUID: instanceUID))
        if isCancelled() { throw MaskSegmentationStorageError.cancelled }
        report(0.9)
        let byNumber = Dictionary(grouping: segments.dropFirst(), by: \.number)
        return MaskSegmentationFile(data: data, seriesInstanceUID: seriesUID, sopInstanceUID: instanceUID,
                                    sopClassUID: sopClassUID,
                                    trackingUIDs: byNumber.compactMapValues { $0.first?.trackingUID },
                                    algorithms: byNumber.compactMapValues(algorithm))
    }

    private static func algorithm(_ entries: [DicomSegment]) -> MaskSegmentAlgorithm? {
        guard entries.count == 1, let item = entries.first, let name = item.algorithmName else { return nil }
        if item.algorithmType == "SEMIAUTOMATIC", name == AnatomyReviewRecord.algorithm.name,
           item.description != nil { return AnatomyReviewRecord.algorithm }
        return MaskSegmentAlgorithm(name: name, version: item.algorithmIdentification?.version,
                                    kind: item.algorithmType.flatMap(MaskSegmentAlgorithm.Kind.init),
                                    family: item.algorithmIdentification.map { concept($0.family) })
    }

    /// What made the label `value`: the algorithm the caller names, or the one
    /// the label comes from. The name of a review without the review, as when
    /// its mask was edited, says nothing.
    private static func algorithm(of value: Int, options: MaskSegmentationWriteOptions) -> MaskSegmentAlgorithm? {
        if let name = options.algorithmName, !name.isEmpty {
            return MaskSegmentAlgorithm(name: name, version: options.algorithmVersion, kind: .automatic)
        }
        return options.origins[value].flatMap { $0.isAnatomyReview ? nil : $0 }
    }

    private static func segment(_ plan: MaskSegmentPlan, options: MaskSegmentationWriteOptions) -> DicomSegment {
        let name = String(plan.label.name.prefix(labelLength))
        let review = options.review
        let algorithm = review == nil ? algorithm(of: plan.number, options: options) : AnatomyReviewRecord.algorithm
        let algorithmName = algorithm.map { String($0.name.prefix(labelLength)) }
        let identification = review == nil ? algorithmName.flatMap { algorithmName in
            algorithm?.version.flatMap { version in
                version.isEmpty ? nil : DicomSegmentAlgorithmIdentification(
                    name: algorithmName, version: String(version.prefix(labelLength)),
                    family: concept(algorithm?.family ?? MaskSegmentCodes.artificialIntelligence))
            }
        } : nil
        return DicomSegment(number: plan.number, label: name.isEmpty ? "Segment \(plan.number)" : name,
                            description: review?.description(label: plan.number),
                            algorithmType: algorithm.map { ($0.kind ?? .automatic).rawValue } ?? "MANUAL",
                            algorithmName: algorithmName,
                            propertyCategory: concept(plan.category), propertyType: concept(plan.type),
                            trackingID: name.isEmpty ? nil : name,
                            trackingUID: options.trackingUIDs[plan.number] ?? DicomDataSetWriter.makeUID(),
                            recommendedDisplayCIELabValue: plan.cielab, algorithmIdentification: identification)
    }

    private static func concept(_ code: MaskCodedConcept) -> DicomCodedConcept {
        DicomCodedConcept(codeValue: code.value, codingSchemeDesignator: code.scheme, codeMeaning: code.meaning)
    }

    private static func pixelMeasures(_ source: MaskSegmentationSource) -> DicomPixelMeasures? {
        var between: Double?
        if source.slices.count > 1, source.slices[0].orientation.count >= 6 {
            let o = source.slices[0].orientation
            let normal = simd_cross(SIMD3(o[0], o[1], o[2]), SIMD3(o[3], o[4], o[5]))
            let step = abs(simd_dot(source.slices[1].origin - source.slices[0].origin, normal))
            between = step > 0 && step.isFinite ? step : nil
        }
        let spacing = source.rowSpacing.flatMap { row in source.columnSpacing.map { SIMD2(row, $0) } }
        let thickness = source.sliceThickness ?? between
        guard spacing != nil || thickness != nil else { return nil }
        return DicomPixelMeasures(pixelSpacing: spacing, sliceThickness: thickness, spacingBetweenSlices: between)
    }

    /// The patient and study attributes of the series' own image, so that
    /// the object joins the same patient and study wherever it goes.
    private static func buildOptions(header: DicomDataSet?,
                                     options: MaskSegmentationWriteOptions) -> DicomSegmentationBuildOptions {
        func value(_ tag: Int) -> String { studyValue(header, tag) }
        var build = DicomSegmentationBuildOptions(
            patientName: value(0x0010_0010), patientID: value(0x0010_0020), patientBirthDate: value(0x0010_0030),
            patientSex: value(0x0010_0040), studyDate: value(0x0008_0020), studyTime: value(0x0008_0030),
            referringPhysicianName: value(0x0008_0090), studyID: value(0x0020_0010),
            accessionNumber: value(0x0008_0050), seriesNumber: options.seriesNumber, instanceNumber: 1,
            contentDescription: String(options.seriesDescription.prefix(labelLength)),
            manufacturer: options.manufacturer, manufacturerModelName: options.manufacturer,
            deviceSerialNumber: "1", softwareVersions: options.softwareVersions,
            positionReferenceIndicator: value(0x0020_1040))
        build.seriesDescription = options.seriesDescription.isEmpty ? nil : String(options.seriesDescription.prefix(labelLength))
        build.specificCharacterSet = "ISO_IR 192"
        // Content Date and Time in local time, as a DA and a TM without a
        // Timezone Offset From UTC are read: the library's default wrote UTC.
        let now = Date()
        build.contentDate = localContent(now, format: "yyyyMMdd")
        build.contentTime = localContent(now, format: "HHmmss")
        return build
    }

    private static func localContent(_ date: Date, format: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = format
        return formatter.string(from: date)
    }

    private static func studyValue(_ header: DicomDataSet?, _ tag: Int) -> String {
        header?.string(for: tag)?.trimmingCharacters(in: .whitespaces) ?? ""
    }

    /// The data set of a Part 10 file up to the Frame of Reference UID.
    static func studyHeader(_ url: URL) -> DicomDataSet? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let meta = try? DicomPart10FileMetaParser.parse(data),
              let syntax = DicomTransferSyntax(uid: meta.transferSyntaxUID ?? DicomTransferSyntax.explicitVRLittleEndian.rawValue)
        else { return nil }
        return try? DicomDataSetParser.dataSet(from: data, startingAt: meta.dataSetOffset, transferSyntax: syntax,
                                               throughTag: 0x0020_1040)
    }

    // MARK: reading

    /// The Frame of Reference UID an image file gives its series.
    static func frameOfReferenceUID(of url: URL) -> String? {
        studyHeader(url)?.string(for: 0x0020_0052)?.trimmingCharacters(in: CharacterSet(charactersIn: " \0"))
    }

    /// What the header of `url` says; nil when it is not a segmentation object.
    static func header(of url: URL) -> MaskSegmentationHeader? {
        guard let description = try? DicomSegmentationReader.description(contentsOf: url) else { return nil }
        let kind: MaskSegmentationHeader.Kind
        switch description.segmentationType {
        case .labelmap: kind = .labelMap
        case .binary: kind = .binary
        case .fractional: kind = .fractional
        case .unknown: kind = .unknown
        }
        let segments = description.segments.filter { !isBackground($0) }
        var series = Set(description.referencedSeriesInstanceUIDs)
        series.formUnion(description.referencedInstancesBySeries.keys)
        var instances = Set(description.referencedInstancesBySeries.values.joined().compactMap(\.referencedSOPInstanceUID))
        for frame in description.frames {
            instances.formUnion(frame.sourceImageReferences.compactMap(\.referencedSOPInstanceUID))
            instances.formUnion((frame.geometry?.sourceImageReferences ?? []).compactMap(\.referencedSOPInstanceUID))
        }
        return MaskSegmentationHeader(kind: kind, segmentCount: segments.count, referencedSeries: series,
                                      referencedInstances: instances, frameOfReferenceUID: description.frameOfReferenceUID)
    }

    private static func isBackground(_ segment: DicomSegment) -> Bool {
        segment.number == 0 || (segment.propertyType?.codeValue == MaskSegmentCodes.backgroundType.value
                                && segment.propertyType?.codingSchemeDesignator == MaskSegmentCodes.backgroundType.scheme)
    }

    /// The objects in `files` as layers on `slices`, images of `columns` by
    /// `rows`: a label map gives one layer, BINARY and FRACTIONAL objects as
    /// many as their overlapping segments need, `maximumLayers` in all.
    /// `undeclared` counts the segments that have voxels and no name in their
    /// object: the layers call each one "Segment" and its number.
    static func read(files: [URL], name: String, columns: Int, rows: Int, slices: [MaskSourceSlice],
                     allowsUnknownInstances: Bool = true,
                     maximumLayers: Int = MaskLayerStore.maximumLayers, isCancelled: () -> Bool = { false },
                     report: (Double) -> Void = { _ in }) throws
        -> (layers: [MaskSegmentationLayer], overlapped: Bool, undeclared: Int) {
        let matcher = MaskSliceMatcher(slices: slices, allowsUnknownInstances: allowsUnknownInstances)
        var layers: [MaskSegmentationLayer] = []
        var overlapped = false
        var undeclaredCount = 0
        for (fileIndex, file) in files.enumerated() {
            guard layers.count < maximumLayers else { overlapped = true; break }
            let segmentation: DicomSegmentation
            do {
                // Decoding the frames and checking their overlap is most of
                // the work on an object with many segments: it fills the first
                // part of the file's share of the bar and stops on Cancel.
                let read = try Self.segmentation(contentsOf: file, isCancelled: isCancelled) { fraction in
                    report((Double(fileIndex) + Self.readShare * fraction) / Double(files.count))
                }
                guard let read else {
                    throw MaskSegmentationStorageError.notSegmentation("\(file.lastPathComponent) is not a segmentation this application reads.")
                }
                segmentation = read
            } catch let error as MaskSegmentationStorageError {
                throw error
            } catch is CancellationError {
                throw MaskSegmentationStorageError.cancelled
            } catch {
                throw MaskSegmentationStorageError.notSegmentation("\(file.lastPathComponent) cannot be read: \(error.localizedDescription)")
            }
            if isCancelled() { throw MaskSegmentationStorageError.cancelled }
            if let refusal = refusal(of: segmentation) { throw refusal }
            guard segmentation.rows == rows, segmentation.columns == columns else {
                throw MaskSegmentationStorageError.dimensionMismatch(
                    "The segmentation's frames are \(segmentation.columns) x \(segmentation.rows); the images are \(columns) x \(rows).")
            }
            var placed: [(frame: DicomSegmentationFrame, slice: Int)] = []
            let slicesOfFrames = matcher.slices(of: segmentation.frames.map {
                place(of: $0, frameOfReferenceUID: segmentation.frameOfReferenceUID)
            })
            for (frame, slice) in zip(segmentation.frames, slicesOfFrames) {
                guard let slice else {
                    throw MaskSegmentationStorageError.dimensionMismatch(
                        "Frame \(frame.index + 1) of the segmentation lies on no image of the series: it was made on another grid.")
                }
                placed.append((frame, slice))
            }
            var descriptions = Dictionary(segmentation.segments.map { segment in
                (segment.number, MaskSegmentDescription(
                    number: segment.number, name: segment.label, cielab: segment.recommendedDisplayCIELabValue,
                    category: segment.propertyCategory.map(concept), type: segment.propertyType.map(concept)))
            }, uniquingKeysWith: { first, _ in first })
            // The file does not have to be right: a number its frames hold and
            // its segments do not declare still needs labels wide enough for
            // it, and a name, or its voxels are lost or are another segment's.
            let background = segmentation.backgroundSegmentNumber ?? segmentation.pixelPaddingValue.map(Int.init)
            let undeclared = numbers(in: segmentation, background: background).subtracting(descriptions.keys)
            for number in undeclared {
                descriptions[number] = MaskSegmentDescription(number: number, name: "", cielab: [], category: nil, type: nil)
            }
            undeclaredCount += undeclared.count
            let largest = descriptions.keys.max() ?? 0
            let byNumber = Dictionary(grouping: segmentation.segments, by: \.number)
            let algorithms = byNumber.compactMapValues(algorithm)
            let tracking = byNumber.compactMapValues {
                $0.count == 1 ? $0[0].trackingUID : nil
            }
            let annotations = byNumber.compactMapValues { segments -> String? in
                guard let first = segments.first, first.algorithmType == "SEMIAUTOMATIC",
                      algorithms[first.number] == AnatomyReviewRecord.algorithm,
                      tracking[first.number] != nil else { return nil }
                return first.description
            }
            func layer(_ name: String, _ labels: [MaskLabel], _ volume: MaskLabelVolume) -> MaskSegmentationLayer {
                let review = AnatomyReviewRecord.restored(descriptions: annotations, volume: volume, labels: labels)
                return MaskSegmentationLayer(name: name, labels: labels, volume: volume, trackingUIDs: tracking,
                                             algorithms: algorithms, instanceUID: segmentation.sopInstanceUID, review: review)
            }
            let title = name.isEmpty ? (segmentation.contentLabel ?? "Segmentation") : name

            switch segmentation.segmentationType {
            case .labelmap:
                var assembly = MaskLabelMapAssembly(columns: columns, rows: rows, slices: slices.count, largestNumber: largest)
                for (frame, slice) in placed {
                    guard case .labelmap(let plane) = frame.pixelData else { continue }
                    switch plane {
                    case .uint8(let values): try assembly.place(.uint8(values), slice: slice, background: background)
                    case .uint16(let values): try assembly.place(.uint16(values), slice: slice, background: background)
                    }
                }
                let labels = descriptions.values.filter { $0.number != background && $0.number > 0 }
                    .sorted { $0.number < $1.number }.map(\.label)
                layers.append(layer(title, labels, try assembly.volume()))
            case .binary, .fractional:
                let threshold = segmentation.segmentationType == .binary
                    ? UInt8(1) : MaskSegmentLayering.fractionalThreshold(maximum: segmentation.maximumFractionalValue)
                var layering = MaskSegmentLayering(columns: columns, rows: rows, slices: slices.count,
                                                   largestNumber: largest, maximumLayers: maximumLayers - layers.count)
                let bySegment = Dictionary(grouping: placed, by: \.frame.segmentNumber)
                for number in bySegment.keys.sorted() where number > 0 {
                    let frames = bySegment[number]!.compactMap { entry -> (slice: Int, pixels: [UInt8])? in
                        switch entry.frame.pixelData {
                        case .binary(let values), .fractional(let values, _): return (entry.slice, values)
                        default: return nil
                        }
                    }
                    try layering.place(segment: number, frames: frames, threshold: threshold)
                    if isCancelled() { throw MaskSegmentationStorageError.cancelled }
                }
                overlapped = overlapped || layering.overlapped
                for (index, made) in try layering.volumes().enumerated() {
                    let labels = made.values.compactMap { descriptions[$0]?.label }
                    layers.append(layer(index == 0 ? title : "\(title) \(index + 1)", labels, made.volume))
                }
            case .unknown:
                throw MaskSegmentationStorageError.unsupported("The segmentation does not say its type.")
            }
            report(Double(fileIndex + 1) / Double(files.count))
        }
        return (Array(layers.prefix(maximumLayers)), overlapped, undeclaredCount)
    }

    /// The segment numbers the frames of `segmentation` hold: those its BINARY
    /// and FRACTIONAL frames are of, and the values of its label planes
    /// without `background`. A plane whose values are all declared, which the
    /// library has checked, is not looked at again.
    private static func numbers(in segmentation: DicomSegmentation, background: Int?) -> Set<Int> {
        guard segmentation.segmentationType == .labelmap else {
            return Set(segmentation.frames.map(\.segmentNumber).filter { $0 > 0 })
        }
        let unknown = Set(segmentation.diagnostics.filter { $0.code == .labelmapValueWithoutSegment }.compactMap(\.frameIndex))
        var counts = [Int](repeating: 0, count: 1 << 16)
        for frame in segmentation.frames where unknown.contains(frame.index) {
            frame.pixelData.labelmapPlane?.accumulateHistogram(into: &counts)
        }
        return Set(counts.indices.filter { counts[$0] > 0 && $0 > 0 && $0 != background })
    }

    /// Why the frames of `segmentation` are not there. The library gives an
    /// object whose frames it does not decode its segments, no frame and a
    /// diagnostic: taken as it is, it would look like a segmentation in which
    /// nothing was marked. The diagnostics of the objects it does read, such
    /// as a segment that no frame has, refuse nothing.
    private static func refusal(of segmentation: DicomSegmentation) -> MaskSegmentationStorageError? {
        for diagnostic in segmentation.diagnostics {
            switch diagnostic.code {
            case .unsupportedTransferSyntax:
                let uid = diagnostic.transferSyntaxUID ?? ""
                let name = DicomTransferSyntax(uid: uid)?.registryEntry.name ?? uid
                return .unsupported(String(format: NSLocalizedString("The segmentation is stored in a compression that is not supported here: %@.", comment: "Reading a DICOM segmentation; %@ is the name of the compression, such as JPEG 2000"), name))
            case .compressedFrameDecodeFailed, .invalidBinaryRLE:
                guard let index = diagnostic.frameIndex else { return .damaged(unreadableFrames) }
                return .damaged(String(format: NSLocalizedString("Frame %ld of the segmentation is damaged and cannot be read.", comment: "Reading a DICOM segmentation; %ld is the number of the frame, from 1"), index + 1))
            default: continue
            }
        }
        return segmentation.frames.isEmpty ? .damaged(unreadableFrames) : nil
    }

    private static var unreadableFrames: String {
        NSLocalizedString("The frames of the segmentation are damaged and cannot be read.", comment: "Reading a DICOM segmentation")
    }

    /// The part of a file's share of the progress that its read fills; the
    /// rest is placing its frames on the series.
    private static let readShare = 0.8

    /// The segmentation in `file`, asking `isCancelled` and telling `report`
    /// the fraction of frames decoded and checked while it reads. The read
    /// calls both on this thread and keeps neither after it returns.
    private static func segmentation(contentsOf file: URL, isCancelled: () -> Bool,
                                     report: (Double) -> Void) throws -> DicomSegmentation? {
        try withoutActuallyEscaping(isCancelled) { isCancelled in
            try withoutActuallyEscaping(report) { report in
                let callbacks = MaskReadCallbacks(isCancelled: isCancelled, report: report)
                return try DicomSegmentationReader.segmentation(contentsOf: file, progress: DicomSegmentationReadProgress(
                    isCancelled: { callbacks.isCancelled() }, report: { callbacks.report($0) }))
            }
        }
    }

    private static func place(of frame: DicomSegmentationFrame, frameOfReferenceUID: String?) -> MaskFramePlace {
        let references = (frame.sourceImageReferences + (frame.geometry?.sourceImageReferences ?? [])).compactMap { reference in
            reference.referencedSOPInstanceUID.map {
                MaskFramePlace.Reference(sopInstanceUID: $0, frameNumbers: reference.referencedFrameNumbers)
            }
        }
        let orientation = frame.geometry?.imageOrientationPatient.map { o in
            [o.row.x, o.row.y, o.row.z, o.column.x, o.column.y, o.column.z]
        }
        return MaskFramePlace(references: references, origin: frame.geometry?.imagePositionPatient, orientation: orientation,
                              pixelSpacing: frame.geometry?.pixelMeasures?.pixelSpacing, frameOfReferenceUID: frameOfReferenceUID)
    }

    private static func concept(_ code: DicomCodedConcept) -> MaskCodedConcept {
        MaskCodedConcept(value: code.codeValue, scheme: code.codingSchemeDesignator, meaning: code.codeMeaning ?? "")
    }
}
