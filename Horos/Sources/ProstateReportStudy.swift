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
import CryptoKit
import IsiXROI

/// A private draft belongs to a patient and study together, in the folder of
/// their database. Its file is not named after the database record: the full
/// rebuild, a new model of the index and a study received again all change it.
@MainActor final class ProstateReportStudy {
    typealias Draft = ProstateReport
    let study: DicomStudy
    let key: String
    private let database: DicomDatabase
    /// The place of the draft, which no two databases share.
    let file: URL
    /// Whose the draft is, as the study said when it was opened.
    private let opened: Draft.Owner
    private weak var viewer: ViewerController?

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func digest(_ values: [String]) -> String {
        digest(Data(values.joined(separator: "\u{0}").utf8))
    }

    /// The study, then the patient: a draft saved for the former identity of
    /// the patient is found by its first part.
    private static func key(of study: DicomStudy) -> String? {
        guard !study.isDeleted, !study.objectID.isTemporaryID,
              let uid = study.studyInstanceUID, !uid.isEmpty else { return nil }
        return digest([uid]) + "-" + digest([study.patientUID ?? "", study.patientID ?? ""])
    }

    /// The key of the versions that counted the database record in.
    private static func recordKey(of study: DicomStudy) -> String {
        digest([study.objectID.uriRepresentation().absoluteString, study.studyInstanceUID ?? "",
                study.patientUID ?? "", study.patientID ?? ""])
    }

    private var owner: Draft.Owner { Self.owner(of: study) }

    private static func owner(of study: DicomStudy) -> Draft.Owner {
        let birth = study.dateOfBirth.map { $0.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day()) }
        let patient = [study.name, study.patientID, birth].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        return .init(studyInstanceUID: study.studyInstanceUID ?? "", patientID: study.patientID ?? "", patient: patient)
    }

    /// Who the study is of, as `Saved.patient` says it of a draft.
    var patient: String { owner.patient }

    init(_ viewer: ViewerController) throws {
        guard let study = viewer.currentStudy(), let key = Self.key(of: study),
              let database = BrowserDatabaseSource.process.database(of: study), database.isLocal(),
              let base = database.baseDirPath, !base.isEmpty else { throw Draft.Review.study }
        self.study = study
        self.database = database
        self.key = key
        self.viewer = viewer
        opened = Self.owner(of: study)
        file = URL(fileURLWithPath: base, isDirectory: true)
            .appendingPathComponent("Prostate Drafts.noindex", isDirectory: true).appendingPathComponent(key + ".json")
    }

    private func check() throws {
        guard let viewer, !viewer.windowWillClose(), viewer.currentStudy() === study,
              Self.key(of: study) == key, BrowserDatabaseSource.process.database(of: study) === database
        else { throw Draft.Review.study }
    }

    /// A draft saved under another key.
    struct Saved {
        let file: URL
        let report: Draft
        /// Who it was saved for; nil when the version that saved it did not say.
        var patient: String? { report.owner?.patient }
    }

    enum Opening {
        /// The draft of this study and patient, empty when there is none.
        case draft(Draft)
        /// A draft of this study under another, or no, identity of the patient.
        /// Only the reader can say that it is of this one.
        case otherIdentity(Saved)
        /// More than one draft, or one that another study may claim as well.
        case uncertain
    }

    private static func draft(at file: URL, key: String) throws -> Draft {
        let result = try JSONDecoder().decode(Draft.self, from: Data(contentsOf: file))
        try result.validate(for: key)
        return result
    }

    func open() throws -> Opening {
        try check()
        if FileManager.default.fileExists(atPath: file.path) { return .draft(try Self.draft(at: file, key: key)) }
        let folder = file.deletingLastPathComponent()
        let former = Self.recordKey(of: study), old = folder.appendingPathComponent(former + ".json")
        if FileManager.default.fileExists(atPath: old.path) {
            return .draft(try resume(Saved(file: old, report: Self.draft(at: old, key: former))))
        }
        guard FileManager.default.fileExists(atPath: folder.path) else { return .draft(Draft(studyKey: key)) }

        // The name says the study of a draft, and nothing of one of a former version.
        let prefix = Self.digest([study.studyInstanceUID ?? ""]) + "-"
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter {
            $0.pathExtension == "json" && ($0.lastPathComponent.hasPrefix(prefix) || !$0.lastPathComponent.contains("-"))
        }
        guard !files.isEmpty else { return .draft(Draft(studyKey: key)) }

        guard let others = otherStudies() else { throw Draft.Review.study }
        let claimed = Self.keys(of: others)
        var found = [Saved]()
        for file in files {
            let name = file.deletingPathExtension().lastPathComponent
            guard !claimed.contains(name) else { continue }
            guard let report = try? Self.draft(at: file, key: name) else {
                NSLog("---- the prostate report draft %@ cannot be read", name)
                continue
            }
            if let owner = report.owner {
                guard owner.studyInstanceUID == study.studyInstanceUID else { continue }
            } else {
                guard Self.holds(study, linksOf: report) else { continue }
                if others.contains(where: { Self.holds($0, linksOf: report) }) { return .uncertain }
            }
            found.append(Saved(file: file, report: report))
        }
        guard let only = found.first else { return .draft(Draft(studyKey: key)) }
        return found.count == 1 ? .otherIdentity(only) : .uncertain
    }

    /// The studies of other patients with the same UID, which keep what is
    /// theirs; nil when the index cannot be read.
    private func otherStudies() -> [DicomStudy]? {
        database.objects(forEntity: database.studyEntity(),
                         predicate: NSPredicate(format: "studyInstanceUID == %@", study.studyInstanceUID ?? ""))?
            .compactMap { $0 as? DicomStudy }.filter { $0 !== study && !$0.isDeleted }
    }

    private static func keys(of studies: [DicomStudy]) -> Set<String> {
        Set(studies.flatMap { [key(of: $0), recordKey(of: $0)].compactMap { $0 } })
    }

    /// Whether a linked image of the draft is one of the study's.
    private static func holds(_ study: DicomStudy, linksOf report: Draft) -> Bool {
        let links = Dictionary(grouping: report.lesions.flatMap(\.images).map(\.source), by: \.seriesUID)
        guard !links.isEmpty else { return false }
        return (study.series?.allObjects ?? []).compactMap { $0 as? DicomSeries }.contains { series in
            guard !series.isDeleted, let sources = links[series.seriesDICOMUID ?? ""] else { return false }
            let instances = Set(sources.map(\.instanceUID))
            return (series.images ?? []).contains { ($0 as? DicomImage)?.sopInstanceUID().map(instances.contains) ?? false }
        }
    }

    /// Takes a draft saved under another key as the one of this study. Its file
    /// goes only once the new one is written: until then the draft stays where it was.
    func resume(_ saved: Saved) throws -> Draft {
        try check()
        let result = saved.report.rekeyed(to: key, owner: owner)
        do {
            try write(result)
            try FileManager.default.removeItem(at: saved.file)
        } catch {
            NSLog("---- the prostate report draft %@ was not moved to its new name: %@", saved.file.lastPathComponent,
                  error.localizedDescription)
        }
        return result
    }

    // MARK: Copies left when the session ended

    /// The kind of the copies among the kept drafts.
    static let keptType = "json"

    /// Keeps `report`, which could not be written, outside of the database, in
    /// place of `previous`. It asks nothing of the study, nor of its database:
    /// what kept the draft from being written may be that they are gone.
    func keep(_ report: Draft, replacing previous: URL?, in drafts: KeptReportDrafts = .process) throws -> URL {
        try drafts.keep(JSONEncoder().encode(report.rekeyed(to: key, owner: opened)), type: Self.keptType,
                        studyUID: opened.studyInstanceUID, replacing: previous)
    }

    /// The copies kept of drafts of this study, the latest first. One made for
    /// another identity of the patient is among them, unless another study has it.
    func kept(in drafts: KeptReportDrafts = .process) -> [Saved] {
        let name = KeptReportDrafts.name(ofStudy: opened.studyInstanceUID)
        let copies = drafts.all(type: Self.keptType).reversed().filter { KeptReportDrafts.studyUID(of: $0) == name }.compactMap { copy -> Saved? in
            guard let report = try? JSONDecoder().decode(Draft.self, from: Data(contentsOf: copy)) else {
                NSLog("---- the copy of a prostate report draft %@ cannot be read", copy.lastPathComponent)
                return nil
            }
            return report.owner?.studyInstanceUID == opened.studyInstanceUID ? Saved(file: copy, report: report) : nil
        }
        if copies.allSatisfy({ isOfThisPatient($0) }) { return copies }
        guard let others = otherStudies() else { return copies.filter { isOfThisPatient($0) } }
        let claimed = Self.keys(of: others)
        return copies.filter { isOfThisPatient($0) || !claimed.contains($0.report.studyKey) }
    }

    /// Whether `saved` was made for the identity the patient has now.
    func isOfThisPatient(_ saved: Saved) -> Bool { saved.report.studyKey == key }

    /// Whether the database got a draft of the study after `copy` was made.
    func isSaved(after copy: Saved) -> Bool {
        guard let saved = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date,
              let made = (try? FileManager.default.attributesOfItem(atPath: copy.file.path))?[.modificationDate] as? Date else { return false }
        return saved > made
    }

    /// The draft of a copy as one of this study. The copy stays until the draft is saved.
    func draft(ofKept copy: Saved) -> Draft { copy.report.rekeyed(to: key, owner: owner) }

    func write(_ report: Draft) throws {
        try check()
        try report.validate(for: key)
        let report = report.rekeyed(to: key, owner: owner)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(report).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    @MainActor struct Candidate {
        let source: Draft.Source
        let caption: String
        let roi: ROI
        let image: DCMPix
        let viewer: ViewerController
        let phase: Int
    }

    /// A visible series is authoritative even after its last ROI was removed.
    /// Only a closed series can fall back to the archive on disk.
    private func scan(_ visit: (ViewerController, Int, DCMPix, DicomImage, [ROI]) -> Void) {
        for case let view as ViewerController in ViewerController.getDisplayed2DViewers() ?? []
            where view.currentStudy() === study && !view.windowWillClose() {
            for phase in 0..<max(1, Int(view.maxMovieIndex())) {
                guard let frames = view.pixList(phase) as? [DCMPix] else { continue }
                let lists = IsiXViewerAdapter.roiLists(of: view, phase: phase)
                for (index, pixel) in frames.enumerated() {
                    guard let image = pixel.imageObj(), image.series?.study === study,
                          image.series?.modality == "MR" else { continue }
                    let rois = lists.indices.contains(index) ? lists[index] as? [ROI] : nil
                    visit(view, phase, pixel, image, rois ?? [])
                }
            }
        }
    }

    func candidates() -> [Candidate] {
        var result = [Candidate]()
        scan { view, phase, pixel, image, rois in
            guard let series = image.series, let uid = series.seriesDICOMUID, !uid.isEmpty,
                  let sop = image.sopInstanceUID(), !sop.isEmpty else { return }
            let frame = image.frameID?.intValue ?? 0
            for roi in rois where !roi.hidden && Self.bounds(of: roi) != nil {
                let identities = IsiXPluginHost.shared.identities
                let id = identities.id(of: roi, in: identities.id(of: view)).rawValue
                let source = Draft.Source(studyKey: key, seriesUID: uid, instanceUID: sop, frame: frame, roi: id)
                let parts = [series.id?.stringValue, series.name, image.instanceNumber?.stringValue,
                             image.frameID.map { "F\($0.intValue + 1)" }, roi.name]
                let caption = parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                result.append(Candidate(source: source, caption: caption, roi: roi, image: pixel, viewer: view, phase: phase))
            }
        }
        return result
    }

    private static func points(of roi: ROI) -> [CGPoint] {
        if roi.type == .tPlain {
            let x = Int(roi.textureUpLeftCornerX), y = Int(roi.textureUpLeftCornerY)
            return [CGPoint(x: x, y: y), CGPoint(x: x + Int(roi.textureWidth), y: y + Int(roi.textureHeight))]
        }
        if roi.type == .tROI || roi.type == .tOval {
            let r = roi.rect
            if roi.type == .tOval {
                return [CGPoint(x: r.origin.x - r.width, y: r.origin.y - r.height),
                        CGPoint(x: r.origin.x + r.width, y: r.origin.y + r.height)]
            }
            return [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY)]
        }
        return ROI.points(of: roi.points ?? [])
    }

    private static func bounds(of roi: ROI) -> CGRect? {
        let points = points(of: roi)
        guard !points.isEmpty, points.allSatisfy({ $0.x.isFinite && $0.y.isFinite }) else { return nil }
        return points.reduce(.null) { $0.union(CGRect(origin: $1, size: CGSize(width: 1, height: 1))) }
    }

    private static func fingerprint(_ roi: ROI) -> String {
        var parts = [String(roi.type.rawValue), roi.name ?? "", roi.comments ?? ""]
        let vertices = points(of: roi)
        // The archive stores the vertex coordinates as floats.
        for point in vertices { parts += [String(Float(point.x)), String(Float(point.y))] }
        // Match the contours that splinePoints() smooths. Keep the original
        // fingerprint for straight segments and tools unaffected by smoothing.
        if vertices.count >= 3, roi.type == .tCPolygon || roi.type == .tOPolygon || roi.type == .tPencil,
           roi.isSpline {
            parts.append("spline")
        }
        if roi.type == .tPlain, let bytes = roi.textureBuffer, roi.textureWidth > 0, roi.textureHeight > 0 {
            parts.append(digest(Data(bytes: bytes, count: Int(roi.textureWidth) * Int(roi.textureHeight))))
        }
        return digest(Data(parts.joined(separator: "\u{0}").utf8))
    }

    func illustration(_ selected: Candidate) throws -> Draft.Illustration {
        try check()
        let candidates = candidates().filter { $0.source == selected.source }
        guard candidates.count == 1, let live = candidates.first, live.roi === selected.roi,
              let region = Self.bounds(of: live.roi),
              let full = live.image.image()?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        else { throw Draft.Review.missing }
        let imageBounds = CGRect(x: 0, y: 0, width: full.width, height: full.height)
        guard imageBounds.intersects(region) else { throw Draft.Review.missing }
        let margin = max(24, max(region.width, region.height) / 2)
        let rect = region.insetBy(dx: -margin, dy: -margin).integral.intersection(imageBounds)
        guard let crop = full.cropping(to: rect),
              let bytes = NSBitmapImageRep(cgImage: crop).representation(using: .png, properties: [:])
        else { throw Draft.Review.invalid }
        live.viewer.saveROI(live.phase)
        return .init(source: live.source, fingerprint: Self.fingerprint(live.roi), caption: live.caption, image: bytes)
    }

    /// Resolve the pixel width relative to its height at the same time as the
    /// linked ROI, including for drafts saved before spacing was considered.
    typealias PixelAspects = [Draft.Source: Double]

    @discardableResult func verify(_ report: Draft) throws -> PixelAspects {
        try check()
        var current = [ObjectIdentifier: [(roi: ROI, pixel: DCMPix?)]]()
        scan { _, _, pixel, image, rois in
            current[ObjectIdentifier(image), default: []] += rois.map { ($0, pixel) }
        }
        var aspects = PixelAspects()
        try report.verify(for: key) { id in
            // The import splits a multi-echo series into several that keep the UID
            // of the file: the instance and its frame are what must be unique.
            let matching = study.series?.allObjects.compactMap { $0 as? DicomSeries }
                .filter { !$0.isDeleted && $0.seriesDICOMUID == id.seriesUID && $0.modality == "MR" } ?? []
            let images = matching.flatMap { ($0.images ?? []).compactMap { $0 as? DicomImage } }
            let frames = images.filter { !$0.isDeleted && $0.sopInstanceUID() == id.instanceUID &&
                ($0.frameID?.intValue ?? 0) == id.frame }
            guard frames.count == 1, let image = frames.first else { return [] }
            var rois = current[ObjectIdentifier(image)]
            if rois == nil, let viewer {
                let store = viewer.sessionGraph.processGraph.roiArchives(of: [image], in: database)
                if let stored = store.storedArchive(of: ViewerROIArchiveStore.reference(of: image)) {
                    rois = RestrictedUnarchiver.unarchiveROIs(with: stored.archive)?.compactMap { $0 as? ROI }.map { ($0, nil) }
                }
            }
            return (rois ?? []).filter { $0.roi.persistentID == id.roi }.map { roi, pixel in
                let x = pixel?.pixelSpacingX ?? roi.pixelSpacingX
                let y = pixel?.pixelSpacingY ?? roi.pixelSpacingY
                let ratio = x / y
                aspects[id] = x > 0 && y > 0 && ratio.isFinite && ratio > 0 ? ratio : 1
                return Self.fingerprint(roi)
            }
        }
        return aspects
    }
}
