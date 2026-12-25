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
import IsiXImaging

/// The source of one chart and its maps. The viewer can replace the entire
/// dataset in place, even when its shape, displayed index and title do not
/// change. Hold weak identities so a detached chart cannot pin pixel buffers.
@MainActor final class DCEContext {
    @MainActor private struct Source {
        weak var image: DCMPix?
        let studyID, seriesID, imageID: NSObject?
        let series, instance, path: String?
        let frameNumber: Int?
        let geometry: DCEFrame?

        private static func frame(_ pix: DCMPix?, study: String?) -> DCEFrame? {
            guard let pix else { return nil }
            return withUnsafeTemporaryAllocation(of: Float.self, capacity: 9) { cosines in
                pix.orientation(cosines.baseAddress)
                return DCEFrame(width: pix.pwidth, height: pix.pheight, rgb: pix.isRGB,
                                spacing: SIMD2(pix.pixelSpacingX, pix.pixelSpacingY),
                                origin: pix.isOriginDefined ? SIMD3(pix.originX, pix.originY, pix.originZ) : SIMD3(repeating: .nan),
                                row: SIMD3(Double(cosines[0]), Double(cosines[1]), Double(cosines[2])),
                                column: SIMD3(Double(cosines[3]), Double(cosines[4]), Double(cosines[5])),
                                study: study, reference: pix.frameofReferenceUID,
                                slab: pix.stackMode > 0 && pix.stack >= 1)
            }
        }

        init(_ pix: DCMPix?) {
            image = pix
            let record = pix?.imageObj()
            let source = record?.series
            studyID = source?.study?.objectID
            seriesID = source?.objectID
            imageID = record?.objectID
            series = source?.seriesDICOMUID
            instance = record?.sopInstanceUID()
            path = pix?.srcFile
            frameNumber = pix?.frameNo
            geometry = Self.frame(pix, study: source?.study?.studyInstanceUID)
        }

        func matches(_ pix: DCMPix?, checkGrid: Bool) -> Bool {
            guard image === pix, path == pix?.srcFile, frameNumber == pix?.frameNo else { return false }
            let record = pix?.imageObj()
            let source = record?.series
            let study = source?.study?.studyInstanceUID
            guard imageID == record?.objectID, seriesID == source?.objectID, studyID == source?.study?.objectID,
                  geometry?.study == study, series == source?.seriesDICOMUID,
                  instance == record?.sopInstanceUID() else { return false }
            // Rotation, flipping and slab projection can change the actual
            // measurement plane while keeping all the object identities.
            return !checkGrid || geometry == Self.frame(pix, study: study)
        }
    }

    private weak var owner: ViewerController?
    private let sources: [[Source]]
    let phaseCount, sliceCount: Int
    let failure: DCEFrame.Failure?
    let timeline: DCETimeline
    var synchronized = true

    init(viewer: ViewerController) {
        owner = viewer
        let phases = max(0, Int(viewer.maxMovieIndex()))
        phaseCount = phases
        let lists = (0..<phases).map { index -> [Source] in
            guard let list = viewer.pixList(index) else { return [] }
            return list.map { Source($0 as? DCMPix) }
        }
        sources = lists
        let count = lists.first?.count ?? 0
        sliceCount = count
        // The database can contain distinct patients with the same study UID.
        let firstStudy = lists.first?.first?.studyID
        failure = DCEFrame.validate(phaseCount: phases, slices: { lists[$0].count },
                                    sameStudy: { lists[$0][$1].studyID == firstStudy }) { t, z in
            lists[t][z].geometry
        }

        timeline = Self.clock(in: viewer)
    }

    /// The chart, maps and selector must use the same plane even when the
    /// viewed slice has a different acquisition offset or no timing tags.
    static func clock(in viewer: ViewerController) -> DCETimeline {
        let count = max(0, Int(viewer.maxMovieIndex()))
        let middle = count > 0 ? (viewer.pixList(0)?.count ?? 0) / 2 : 0
        let phases = (0..<count).map { ViewerROIEnhancement.pix(atMovie: $0, slice: middle, in: viewer) }
        // The viewer's acquisitionTime can also be the time chosen for SUV
        // decay correction. Like database dates, that can come from series,
        // study or content time. File-backed DCE requires acquisition tags.
        let fileBacked = phases.contains { $0?.srcFile?.isEmpty == false }
        let acquisition: [Date?] = phases.map { fileBacked ? nil : $0?.acquisitionTime as Date? }
        let filed: [Date?] = fileBacked ? [] : phases.map { $0?.imageObj()?.date }
        return DCETimeline.resolve(acquisition: acquisition, filed: filed) {
            var records = Array(repeating: [String: String](), count: phases.count)
            let paths = Dictionary(grouping: phases.indices) { phases[$0]?.srcFile ?? "" }
            for (path, indices) in paths where !path.isEmpty {
                let top = DicomFile.acquisitionTiming(forFile: path) as? [String: String] ?? [:]
                for i in indices { records[i] = top }
                guard indices.count > 1 || indices.contains(where: { (phases[$0]?.horos_numberOfFrames ?? 0) > 1 }) else {
                    continue
                }
                // A multiframe SOP has one top-level clock, but the central
                // planes of different phases can have distinct frame times.
                autoreleasepool {
                    guard let file = try? IsiXDCMTKFile.file(atPath: path) else { return }
                    for i in indices {
                        guard let frame = phases[i]?.frameNo, frame >= 0,
                              let group = file.dataset.item(at: frame, ofSequence: 0x5200_9230),
                              let content = group.item(at: 0, ofSequence: 0x0020_9111),
                              let bytes = content.stringArray(forTag: 0x0018_9074) else { continue }
                        records[i]["FrameAcquisitionDateTime"] = String(data: bytes, encoding: .ascii)
                    }
                }
            }
            return records
        }
    }

    func isSameSeries(as other: DCEContext) -> Bool {
        if self === other { return true }
        guard let owner, other.owner === owner, phaseCount == other.phaseCount else { return false }
        return zip(sources, other.sources).allSatisfy { lhs, rhs in
            lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { $0.matches($1.image, checkGrid: failure == nil) }
        }
    }

    /// Used again at publication and at export, including after a save sheet.
    func isCurrent(in viewer: ViewerController) -> Bool {
        guard viewer === owner, !viewer.windowWillClose(), Int(viewer.maxMovieIndex()) == phaseCount else { return false }
        for phase in sources.indices {
            guard let list = viewer.pixList(phase), list.count == sources[phase].count else { return false }
            for index in sources[phase].indices {
                guard sources[phase][index].matches(list[index] as? DCMPix, checkGrid: failure == nil) else { return false }
            }
        }
        return true
    }

    func pix(phase: Int, slice: Int, in viewer: ViewerController) -> DCMPix? {
        guard owner === viewer, sources.indices.contains(phase), sources[phase].indices.contains(slice),
              let pix = ViewerROIEnhancement.pix(atMovie: phase, slice: slice, in: viewer),
              sources[phase][slice].matches(pix, checkGrid: failure == nil) else { return nil }
        return pix
    }

    /// The number the viewer writes on the images of `slice`.
    func shownNumber(of slice: Int) -> Int {
        ShownSliceNumber.of(slice, among: sliceCount, in: owner)
    }

    /// The Instance Number of the image of `slice` at each phase, nil for one
    /// that has none.
    func instanceNumbers(of slice: Int) -> [Int?] {
        sources.map { $0.indices.contains(slice) ? ShownSliceNumber.instance(of: $0[slice].image) : nil }
    }

    func navigate(phase: Int, slice: Int, in viewer: ViewerController) {
        guard synchronized, isCurrent(in: viewer), pix(phase: phase, slice: slice, in: viewer) != nil else { return }
        if Int(viewer.horos_curMovieIndex) != phase { viewer.setMovieIndex(Int16(phase)) }
        guard let view = viewer.imageView(), Int(view.curImage) != slice else { return }
        // DCMPix positions are stack indices, regardless of display direction.
        view.setIndex(slice)
        view.sendSyncMessage(0)
        viewer.adjustSlider()
    }
}
