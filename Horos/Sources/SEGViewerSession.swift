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

import CryptoKit
import Foundation
import simd

/// Identity of a decoded frame already owned by the native viewer. Frame
/// numbers use DICOM's one-based convention, unlike DCMPix/DicomImage.frameID.
@objc(HorosSEGSourceFrame)
public final class SEGSourceFrame: NSObject {
    public let sopInstanceUID: String
    public let frameNumber: Int
    public let frameCount: Int
    @objc public init?(sopInstanceUID: String, frameNumber: Int, frameCount: Int) {
        guard !sopInstanceUID.isEmpty, frameCount > 0,
              frameNumber > 0, frameNumber <= frameCount else { return nil }
        self.sopInstanceUID = sopInstanceUID
        self.frameNumber = frameNumber; self.frameCount = frameCount
        super.init()
    }
}

/// SEG state belongs to the existing volume session, with the shared ROI and SEG codec and
/// command history as its only model. Native views consume immutable snapshots.
@objc(HorosSEGViewerSession)
public final class SEGViewerSession: NSObject {
    private weak var volume: VolumeSession?
    private let identity: VolumeIdentity
    private let sourceSOPs: Set<String>
    private let sourceFrames: [String: Set<Int>]
    private let sourceFrameCounts: [String: Int]
    /// The series and the class of the open volume's instances, by SOP
    /// Instance UID, where the viewer knows them: what a segmentation that
    /// does not say which series its sources are of is told.
    private let sourceOrigins: [String: DicomSEGSourceSeries]
    private let preferences: UserDefaults
    private let presentationKey: String
    public private(set) var store: DicomSEGStore?
    private var surfaces: HorosSEGSurfaceSet?
    @objc public private(set) var snapshots: [SEGViewerSurface] = []
    @objc public static let changedNotification = "HorosSEGViewerSessionChanged"

    @objc public convenience init(volume: VolumeSession, sourceSOPInstanceUIDs: [String]) {
        self.init(volume: volume, sourceSOPInstanceUIDs: sourceSOPInstanceUIDs, preferences: .standard)
    }

    public convenience init(volume: VolumeSession, sourceSOPInstanceUIDs: [String], preferences: UserDefaults) {
        self.init(volume: volume, sourceFrames: sourceSOPInstanceUIDs.compactMap {
            SEGSourceFrame(sopInstanceUID: $0, frameNumber: 1, frameCount: 1)
        }, preferences: preferences)
    }

    @objc public convenience init(volume: VolumeSession, sourceFrames: [SEGSourceFrame]) {
        self.init(volume: volume, sourceFrames: sourceFrames, preferences: .standard)
    }

    /// `origins` gives, for the SOP Instance UID of an instance of the volume,
    /// its series with that one instance and its class.
    public init(volume: VolumeSession, sourceFrames: [SEGSourceFrame], preferences: UserDefaults,
                origins: [String: DicomSEGSourceSeries] = [:]) {
        self.preferences = preferences
        sourceOrigins = origins
        presentationKey = "HorosSEGSurfacePresentation:" + volume.identity.description
        self.volume = volume
        identity = volume.identity
        let grouped = Dictionary(grouping: sourceFrames, by: \.sopInstanceUID)
            .filter { Set($0.value.map(\.frameCount)).count == 1 }
        sourceSOPs = Set(grouped.keys)
        self.sourceFrames = grouped.mapValues { Set($0.map(\.frameNumber)) }
        sourceFrameCounts = grouped.mapValues { $0[0].frameCount }
        super.init()
    }

    @objc public var isCurrent: Bool {
        volume?.isOpen == true && volume?.isStale == false && volume?.identity == identity
    }

    /// Refusal is transactional: invalid input cannot replace the current SEG.
    @objc(loadData:)
    public func load(_ data: Data) -> String? { load(data, sliceOrigins: []) }

    /// `sliceOrigins` are the patient positions of the slices of the open
    /// volume, which tell the slices a segmentation leaves out from those the
    /// series does not have.
    public func load(_ data: Data, sliceOrigins: [[Double]]) -> String? {
        guard isCurrent else { return Self.closedVolume }
        switch reader(sliceOrigins: sliceOrigins).read(data) {
        case .surfaces(let read): return show(read)
        case .refused(let reason): return reason
        case .stopped: return nil
        }
    }

    /// What reads a file for this session, on any thread: `load` in two parts,
    /// the reading, which takes long for a large file, and `show`.
    func reader(sliceOrigins: [[Double]]) -> SEGFileReader {
        SEGFileReader(studyInstanceUID: identity.studyInstanceUID, frameOfReferenceUID: identity.frameOfReferenceUID, sourceSOPs: sourceSOPs,
                      sourceFrames: sourceFrames, sourceFrameCounts: sourceFrameCounts, sourceOrigins: sourceOrigins, sliceOrigins: sliceOrigins)
    }

    /// Puts what `reader` read in the place of the current SEG, unless the
    /// volume it was read for is no longer open; returns why it was not.
    func show(_ read: SEGFileReader.Surfaces) -> String? {
        guard isCurrent else { return Self.closedVolume }
        var document = read.document
        let saved = preferences.dictionary(forKey: presentationKey) as? [String: [String: Double]] ?? [:]
        var opacities: [String: Double] = [:]
        for index in document.segments.indices {
            let uid = document.segments[index].trackingUID
            if let state = saved[uid] {
                if let visible = state["visible"] { document.segments[index].visible = visible != 0 }
                opacities[uid] = state["opacity"]
            }
        }
        let next = DicomSEGStore(document: document, surfaceOpacities: opacities)
        store = next
        surfaces = HorosSEGSurfaceSet(store: next, sliceOrigins: read.sliceOrigins, made: read.overlays)
        reload()
        return nil
    }

    private static var closedVolume: String {
        NSLocalizedString("The source volume is no longer available.", comment: "SEG Surfaces: why a segmentation or a document of ROIs is refused")
    }

    @objc public func rename(_ number: UInt16, label: String) {
        guard isCurrent else { return }; _ = store?.setLabel(label, segment: number); reload()
    }
    @objc public func recolor(_ number: UInt16, red: Double, green: Double, blue: Double) {
        guard isCurrent, [red, green, blue].allSatisfy({ $0.isFinite && (0...1).contains($0) }) else { return }
        _ = store?.setColor((red, green, blue), segment: number); reload()
    }
    @objc public func setVisible(_ number: UInt16, visible: Bool) {
        guard isCurrent else { return }; _ = store?.setVisibility(visible, segment: number); reload()
    }
    @objc public func duplicate(_ number: UInt16) {
        guard isCurrent else { return }; _ = store?.duplicate(segment: number); reload()
    }
    @objc public func remove(_ number: UInt16) {
        guard isCurrent else { return }; _ = store?.remove(segment: number); reload()
    }
    @objc public func setOpacity(_ number: UInt16, opacity: Double) {
        guard isCurrent, opacity.isFinite,
              let segment = store?.document.segments.first(where: { $0.number == number }) else { return }
        surfaces?.setOpacity(opacity, trackingUID: segment.trackingUID); reload()
    }
    @objc public func undo() { guard isCurrent else { return }; _ = store?.undo(); reload() }
    @objc public func redo() { guard isCurrent else { return }; _ = store?.redo(); reload() }
    @objc public var canUndo: Bool { isCurrent && store?.canUndo == true }
    @objc public var canRedo: Bool { isCurrent && store?.canRedo == true }
    @objc public func exportDerived() throws -> Data { try exportDerived(header: DicomSEGHeader()) }

    /// `header` tells the patient and the study of the open series, which the
    /// object is written for.
    public func exportDerived(header: DicomSEGHeader) throws -> Data {
        guard isCurrent, let store else { throw DicomSEGDiagnosis.incompatibleGeometry }
        return try store.exportDerived(header: header)
    }
    @objc public func close() {
        store = nil; surfaces = nil; snapshots = []
        NotificationCenter.default.post(name: Notification.Name(Self.changedNotification), object: self)
    }
    private func reload() {
        guard let store, let surfaces else { return }
        surfaces.reload(from: store)
        snapshots = surfaces.overlays.map(SEGViewerSurface.init)
        var saved = preferences.dictionary(forKey: presentationKey) as? [String: [String: Double]] ?? [:]
        for surface in snapshots {
            saved[surface.trackingUID] = ["opacity": surface.opacity, "visible": surface.visible ? 1 : 0]
        }
        preferences.set(saved, forKey: presentationKey)
        NotificationCenter.default.post(name: Notification.Name(Self.changedNotification), object: self)
    }
}

/// Reads a segmentation, or a document of ROIs, checks that it is of the open
/// volume and makes its surfaces: all that takes long of an import, which
/// needs nothing of the session but what is here.
struct SEGFileReader: Sendable {
    let studyInstanceUID: String
    let frameOfReferenceUID: String
    let sourceSOPs: Set<String>
    let sourceFrames: [String: Set<Int>]
    let sourceFrameCounts: [String: Int]
    let sourceOrigins: [String: DicomSEGSourceSeries]
    let sliceOrigins: [[Double]]

    /// A document and the surface of each of its segments, in their order.
    struct Surfaces {
        let document: DicomSEGDocument
        let overlays: [HorosSEGSurfaceOverlay]
        let sliceOrigins: [[Double]]
    }

    enum Outcome {
        case surfaces(Surfaces)
        /// Why the file cannot be shown on the volume.
        case refused(String)
        case stopped
    }

    /// The part of the work that decoding is, for its progress.
    private static let decodingPart = 0.2

    /// `goesOn` is told how far the reading is, from 0 to 1, and answers
    /// whether to go on.
    func read(_ data: Data, goesOn: (Double) -> Bool = { _ in true }) -> Outcome {
        // Identified ROI interchange documents go through the existing
        // legacy converter and then the same SEG checks as any other file.
        // Typedstream archives carry no SOP identity and are refused as such.
        var bytes = data
        switch ROIArchiveFormat.classify(data) {
        case .jsonInterchange:
            let series: ROIInterchangeSeries
            do { series = try ROIInterchange.decode(data) } catch {
                return .refused("ROI: " + error.localizedDescription)
            }
            // A 4D series is exported with the ROIs of all its time points, at the same
            // positions; this volume is one of them, whose images it knows.
            if Set(series.images.map(\.temporalIndex)).count > 1 {
                let shown = series.images.filter { sourceFrames[$0.sopInstanceUID ?? ""]?.contains($0.frame + 1) == true }
                if !shown.isEmpty { series.images = shown }
            }
            switch HorosLegacyROISeg.convert(series, multiframeSOPInstanceUIDs: Set(sourceFrameCounts.filter { $0.value > 1 }.keys),
                                             sopClassUIDs: sourceOrigins.compactMapValues { $0.instances.first?.sopClassUID }) {
            case .failure(let refusal): return .refused("ROI: " + Self.describe(refusal))
            case .success(let converted):
                do { bytes = try DicomSEGCodec.encode(converted, namingUnclassedSources: true) } catch {
                    return .refused("ROI: " + error.localizedDescription)
                }
            }
        case .typedstream, .keyedArchive:
            return .refused("ROI: " + Self.describe(HorosLegacyROISeg.convertTypedstreamArchive(data)))
        case .empty, .unknown:
            break
        }
        var stopped = false
        var document = DicomSEGCodec.decode(bytes) { part in
            stopped = stopped || !goesOn(part * Self.decodingPart)
            return !stopped
        }
        if stopped { return .stopped }
        guard document.diagnoses.isEmpty else {
            return .refused("SEG: " + document.diagnoses.map(\.message).sorted().joined(separator: "\n"))
        }
        // Tracking UID is optional (PS 3.3 C.8.20.2). A segment without one is
        // known by its number in this object, whenever it is opened.
        let instance = document.identity.sopInstanceUID
        if !instance.isEmpty {
            for index in document.segments.indices where document.segments[index].trackingUID.isEmpty {
                document.segments[index].trackingUID = Self.trackingUID(ofSegment: document.segments[index].number, in: instance)
            }
        }
        guard !document.segments.isEmpty,
              Set(document.segments.map(\.number)).count == document.segments.count,
              Set(document.segments.map(\.trackingUID)).count == document.segments.count,
              document.segments.allSatisfy({ !$0.trackingUID.isEmpty }) else {
            return .refused(NSLocalizedString("The SEG segment identities are missing or duplicated.", comment: "SEG Surfaces: why a segmentation or a document of ROIs is refused"))
        }
        guard document.kind == .binary,
              document.segments.allSatisfy({ $0.kind == .binary }) else {
            return .refused(NSLocalizedString("A fractional SEG requires an explicit threshold before surface extraction.", comment: "SEG Surfaces: why a segmentation or a document of ROIs is refused"))
        }
        guard document.identity.studyInstanceUID == studyInstanceUID,
              !frameOfReferenceUID.isEmpty,
              document.identity.frameOfReferenceUID == frameOfReferenceUID else {
            return .refused(NSLocalizedString("The SEG belongs to a different study or frame of reference.", comment: "SEG Surfaces: why a segmentation or a document of ROIs is refused"))
        }
        let references = Set(document.identity.sourceSOPInstanceUIDs)
        guard !references.isEmpty, references.isSubset(of: sourceSOPs) else {
            return .refused(NSLocalizedString("The SEG references images outside the open source volume.", comment: "SEG Surfaces: why a segmentation or a document of ROIs is refused"))
        }
        // The general series reference is not a substitute for functional-group
        // provenance: inspect every SourceImage item, including multiframe SOPs.
        for reference in document.segments.flatMap(\.frameReferences).flatMap({ $0 }) {
            guard references.contains(reference.sopInstanceUID),
                  let available = sourceFrames[reference.sopInstanceUID],
                  let count = sourceFrameCounts[reference.sopInstanceUID] else {
                return .refused(NSLocalizedString("The SEG frame references images outside the open source volume.", comment: "SEG Surfaces: why a segmentation or a document of ROIs is refused"))
            }
            if reference.frameNumbers.isEmpty {
                guard available.count == count else {
                    return .refused(NSLocalizedString("The SEG references a complete multiframe image outside the open timepoint.", comment: "SEG Surfaces: why a segmentation or a document of ROIs is refused"))
                }
            } else if !Set(reference.frameNumbers).isSubset(of: available) {
                return .refused(NSLocalizedString("The SEG references frames outside the open source volume.", comment: "SEG Surfaces: why a segmentation or a document of ROIs is refused"))
            }
        }
        let geometry = document.geometry
        guard geometry.rows > 0, geometry.columns > 0, geometry.frames > 0,
              geometry.rows <= Int.max / geometry.columns,
              geometry.spacingRow.isFinite, geometry.spacingRow > 0,
              geometry.spacingCol.isFinite, geometry.spacingCol > 0,
              geometry.sliceThickness.isFinite, geometry.sliceThickness > 0,
              geometry.orientation.count == 6,
              geometry.orientation.allSatisfy(\.isFinite),
              geometry.frameOrigins.count == geometry.frames,
              geometry.frameOrigins.allSatisfy({ $0.count == 3 && $0.allSatisfy(\.isFinite) }),
              document.segments.allSatisfy({ $0.frames.count == geometry.frames &&
                  $0.frames.allSatisfy({ $0.count == geometry.rows * geometry.columns }) }) else {
            return .refused(NSLocalizedString("The SEG geometry is incomplete or invalid.", comment: "SEG Surfaces: why a segmentation or a document of ROIs is refused"))
        }
        let col = SIMD3(geometry.orientation[0], geometry.orientation[1], geometry.orientation[2])
        let row = SIMD3(geometry.orientation[3], geometry.orientation[4], geometry.orientation[5])
        guard abs(simd_length(col) - 1) < 1e-5, abs(simd_length(row) - 1) < 1e-5,
              abs(simd_dot(col, row)) < 1e-5 else { return .refused(NSLocalizedString("The SEG orientation is invalid.", comment: "SEG Surfaces: why a segmentation or a document of ROIs is refused")) }
        let normal = simd_cross(col, row)
        let positions = geometry.frameOrigins.map { simd_dot(SIMD3($0[0], $0[1], $0[2]), normal) }
        if positions.count > 1 {
            // Planes shifted within one another are at one position but for the rounding of their decimals.
            let step = positions[1] > positions[0] ? DicomSEGCodec.positionTolerance : -DicomSEGCodec.positionTolerance
            guard zip(positions, positions.dropFirst()).allSatisfy({ step > 0 ? $1 - $0 > step : $1 - $0 < step }) else {
                return .refused(NSLocalizedString("The SEG planes are coincident or unordered.", comment: "SEG Surfaces: why a segmentation or a document of ROIs is refused"))
            }
        }
        // The sources are instances of the volume open here: an object that
        // does not say which series they are of (what this application wrote
        // before did not) is told, so that what is exported from it does. So
        // is one that has no class for them, or CT Image Storage for images
        // of another, as was written before whatever they were.
        document.identity.sourceSeries = document.identity.namingSourceSeries { sourceOrigins[$0] }
        for segment in document.segments.indices {
            document.segments[segment].frameReferences = document.segments[segment].frameReferences.map { references in
                references.map { reference in
                    var reference = reference
                    reference.sopClassUID = DicomSEGSourceInstance.sopClass(
                        stated: reference.sopClassUID, known: sourceOrigins[reference.sopInstanceUID]?.instances.first?.sopClassUID ?? "")
                    return reference
                }
            }
        }
        let planes = HorosSEGSurfacePlanes(document.geometry, sliceOrigins: sliceOrigins)
        var overlays: [HorosSEGSurfaceOverlay] = []
        for segment in document.segments {
            let made = Double(overlays.count) / Double(document.segments.count)
            guard goesOn(Self.decodingPart + (1 - Self.decodingPart) * made) else { return .stopped }
            let overlay = HorosSEGSurface.overlay(segment: planes.fill(segment), geometry: planes.geometry)
            // Voxels in contact at an edge alone make a surface that is not a
            // manifold, but has no opening: what counts is that it encloses the mask.
            guard let volume = ROISurfaceAlgorithm.watertightVolumeCm3(overlay.mesh),
                  HorosSEGSurface.volumeIsCoherent(meshCm3: volume, maskCm3: overlay.maskVolumeCm3) else {
                return .refused(NSLocalizedString("This SEG mask does not produce a closed surface.", comment: "SEG Surfaces: why a segmentation or a document of ROIs is refused"))
            }
            overlays.append(overlay)
        }
        guard goesOn(1) else { return .stopped }
        return .surfaces(Surfaces(document: document, overlays: overlays, sliceOrigins: sliceOrigins))
    }

    /// The identity given to segment `number` of the object `instance`, which
    /// states none: always the same, as what is saved for a segment, its
    /// opacity and visibility, is found by it. 2.25 and a number of 128 bits.
    private static func trackingUID(ofSegment number: UInt16, in instance: String) -> String {
        let digest = SHA256.hash(data: Data("\(instance)/\(number)".utf8))
        return "2.25.\(digest.prefix(16).reduce(UInt128(0)) { $0 << 8 | UInt128($1) })"
    }

    static func describe(_ refusal: HorosLegacyROISeg.Refusal) -> String {
        switch refusal {
        case .missingIdentity:
            return NSLocalizedString("This ROI archive has no SOP or Frame of Reference identity and cannot be matched to the open volume; export it as ROI interchange JSON from its series first.", comment: "SEG Surfaces: why a segmentation or a document of ROIs is refused")
        case .missingGeometry: return NSLocalizedString("The ROI document has no image geometry.", comment: "SEG Surfaces: why a segmentation or a document of ROIs is refused")
        case .emptyMask: return NSLocalizedString("No ROI in the document covers any pixel.", comment: "SEG Surfaces: why a segmentation or a document of ROIs is refused")
        case .severalTimePoints: return NSLocalizedString("This document has ROIs on several 4D phases, and only those of the phase shown can be imported. Show the phase they are on, then try again.", comment: "Import of ROIs as surfaces, from the JSON document of a 4D series")
        case .unsupportedType: return NSLocalizedString("Only brush, closed polygon, rectangle, oval and pencil ROIs become SEG regions.", comment: "SEG Surfaces: why a segmentation or a document of ROIs is refused")
        }
    }
}

@objc(HorosSEGViewerSurface)
public final class SEGViewerSurface: NSObject {
    @objc public let number: UInt16
    @objc public let trackingUID: String
    @objc public let label: String
    @objc public let red: Double
    @objc public let green: Double
    @objc public let blue: Double
    @objc public let opacity: Double
    @objc public let visible: Bool
    @objc public let mesh: HorosSEGSurfaceMesh
    init(_ overlay: HorosSEGSurfaceOverlay) {
        number = overlay.segmentNumber; trackingUID = overlay.trackingUID
        label = overlay.name; red = overlay.color.r; green = overlay.color.g; blue = overlay.color.b
        opacity = overlay.opacity; visible = overlay.visible
        mesh = overlay.transfer
        super.init()
    }
}
