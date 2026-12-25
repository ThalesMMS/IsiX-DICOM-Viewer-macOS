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
import CoreData
import IsiXDICOMDataset
import IsiXDICOMFile
import IsiXImaging

/// Read a bounded sample of local headers serially. No database object or
/// AppKit cell crosses to this actor. The read stops before pixel data.
private actor MRHeaderReader {
    private func sample<T>(_ path: String, _ body: (DCMObject) -> T?) -> T? {
        autoreleasepool {
            var result: T?
            _ = HorosObjCException.caught {
                if let header = DCMObject.object(contentsOfFile: path, decodingPixelData: false, lastGroup: 0x0028) {
                    result = body(header)
                }
            }
            return result
        }
    }

    func read(_ paths: [String], name: String) -> MRSequence.Result {
        var samples = [MRSequence.Sample]()
        for path in paths {
            guard !Task.isCancelled else { return .uncertain(.insufficient) }
            guard let value = sample(path, { MRSequence.Sample($0) }) else { return .uncertain(.insufficient) }
            samples.append(value)
        }
        return MRSequence.classify(samples, seriesName: name)
    }

    func metadata(_ paths: [String], name: String) -> HangingSeriesPlan.Values {
        let revisions = paths.compactMap { FileRevision.cacheKey(forPath: $0) }
        guard revisions.count == paths.count else { return [:] }
        var samples = [HangingSeriesPlan.Sample]()
        for path in paths {
            guard !Task.isCancelled, let value = sample(path, { HangingSeriesPlan.Sample($0) }) else { return [:] }
            samples.append(value)
        }
        guard revisions == paths.compactMap({ FileRevision.cacheKey(forPath: $0) }) else { return [:] }
        return HangingSeriesPlan.metadata(samples, name: name)
    }

    func reasons(_ files: [String: String], uid: String) -> [String: SeriesGroupingEvidence.Rule] {
        var evidence = [String: SeriesGroupingEvidence]()
        for (key, path) in files {
            guard !Task.isCancelled else { return [:] }
            evidence[key] = sample(path) { SeriesGroupingEvidence(header: $0, uid: uid, key: key) }
        }
        guard evidence.count >= 2 else { return [:] }
        // Compare to a stable sibling. Do not report mere differences in
        // tags ignored by the grouping settings at the time of import.
        let firstTwo = evidence.keys.sorted().prefix(2)
        var results = [String: SeriesGroupingEvidence.Rule]()
        for (key, entry) in evidence {
            if let other = firstTwo.first(where: { $0 != key }), let sibling = evidence[other] {
                results[key] = entry.difference(from: sibling)
            }
        }
        return results
    }
}

/// A classification lives as long as a matrix represents its series. Both
/// matrices share in-flight reads and the result, including abstentions.
@MainActor enum MRThumbnailLabels {
    private static let reader = MRHeaderReader()
    private static let cells = NSMapTable<NSButtonCell, Binding>(
        keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)
    private static let reads = NSMapTable<NSManagedObjectID, Read>.strongToWeakObjects()
    private static let studies = NSMapTable<NSManagedObjectID, Grouping>.strongToWeakObjects()
    private static var observer: NSObjectProtocol?

    private final class Binding {
        weak var matrix: NSMatrix?
        weak var series: DicomSeries?
        let read: Read?
        let grouping: Grouping
        var toolTip: String?
        init(_ matrix: NSMatrix, _ series: DicomSeries, _ read: Read?, _ grouping: Grouping) {
            self.matrix = matrix
            self.series = series
            self.read = read
            self.grouping = grouping
        }
    }

    /// The two matrices share a snapshot of the study. Read one local
    /// header per distinct key only where a UID actually has siblings.
    @MainActor private final class Grouping {
        let studyID: NSManagedObjectID
        let members: Set<NSManagedObjectID>
        var reasons = [String: [String: SeriesGroupingEvidence.Rule]]()
        var task: Task<Void, Never>?

        init(_ study: DicomStudy) {
            studyID = study.objectID
            let list = study.series?.compactMap { $0 as? DicomSeries } ?? []
            members = Set(list.map(\.objectID))
            var groups = [String: [String: String]]()
            for (uid, siblings) in Dictionary(grouping: list, by: { $0.seriesDICOMUID ?? "" })
                where !uid.isEmpty && siblings.count > 1 {
                var files = [String: String]()
                for sibling in siblings {
                    guard let key = sibling.seriesInstanceUID, !key.isEmpty,
                          let image = sibling.images?.first as? DicomImage,
                          let path = image.completePathWithNoDownloadAndLocalOnly() else { continue }
                    files[key] = path
                }
                if files.count > 1 { groups[uid] = files }
            }
            guard !groups.isEmpty else { return }
            task = Task(priority: .utility) { [weak self, groups] in
                for (uid, files) in groups {
                    guard !Task.isCancelled else { return }
                    let result = await reader.reasons(files, uid: uid)
                    guard let self else { return }
                    reasons[uid] = result
                    for case let cell as NSButtonCell in cells.keyEnumerator().allObjects
                        where cells.object(forKey: cell)?.grouping === self {
                        present(cell)
                    }
                }
            }
        }

        deinit { task?.cancel() }

        func help(_ series: DicomSeries) -> String? {
            guard let uid = series.seriesDICOMUID, let key = series.seriesInstanceUID,
                  let reason = reasons[uid]?[key] else { return nil }
            switch reason {
            case .localizer: return NSLocalizedString("Same series UID. Grouped by localizer status.", comment: "")
            case .number: return NSLocalizedString("Same series UID. Grouped by series number.", comment: "")
            case .cardiac: return NSLocalizedString("Same series UID. Grouped by cardiac phase.", comment: "")
            case .imageType: return NSLocalizedString("Same series UID. Grouped by image type.", comment: "")
            case .description: return NSLocalizedString("Same series UID. Grouped by series description.", comment: "")
            case .sopClass: return NSLocalizedString("Same series UID. Grouped by SOP class.", comment: "")
            case .echo: return NSLocalizedString("Same series UID. Grouped by echo time.", comment: "")
            case .multiframe: return NSLocalizedString("Same series UID. Grouped by multiframe file or volume.", comment: "")
            }
        }
    }

    @MainActor private final class Read {
        let name: String
        let count: Int
        var result: MRSequence.Result?
        var task: Task<Void, Never>?

        init(name: String, count: Int, paths: [String]) {
            self.name = name
            self.count = count
            task = Task(priority: .utility) { [weak self] in
                guard self != nil else { return }
                let result = await reader.read(paths, name: name)
                guard let self else { return }
                self.result = result
                for case let cell as NSButtonCell in cells.keyEnumerator().allObjects
                    where cells.object(forKey: cell)?.read === self {
                    present(cell)
                }
            }
        }

        deinit { task?.cancel() }
    }

    static func clear(_ cell: NSButtonCell?) {
        guard let cell, let binding = cells.object(forKey: cell) else { return }
        cells.removeObject(forKey: cell)
        if let hint = binding.toolTip, binding.matrix?.toolTip(for: cell) == hint {
            binding.matrix?.setToolTip(nil, for: cell)
        }
        cell.setAccessibilityLabel(nil)
        cell.setAccessibilityHelp(nil)
        binding.matrix?.needsDisplay = true
    }

    static func bind(_ cell: NSButtonCell?, in matrix: NSMatrix?, to series: DicomSeries?) {
        clear(cell)
        guard let cell, let matrix, let series, !series.isDeleted, let study = series.study,
              let context = series.managedObjectContext, DicomDatabase(for: context)?.isLocal() == true else { return }
        let grouping = studies.object(forKey: study.objectID) ?? Grouping(study)
        studies.setObject(grouping, forKey: study.objectID)
        let read = sequenceRead(series)
        cells.setObject(Binding(matrix, series, read, grouping), forKey: cell)
        present(cell)
        observeChanges()
    }

    private static func samplePaths(_ images: Set<AnyHashable>, protocolOrder: Bool = false) -> [String]? {
        // Protocol decisions must be repeatable across imports. Matrix redraws
        // retain the lightweight object-ID order and do not fault every row.
        let ordered = images.compactMap { item -> (String, DicomImage)? in
            guard let image = item as? DicomImage else { return nil }
            if protocolOrder {
                guard let uid = image.sopInstanceUID(), !uid.isEmpty else { return nil }
                return (uid + "/" + String(image.frameID?.intValue ?? 0), image)
            }
            return (image.objectID.uriRepresentation().lastPathComponent, image)
        }.sorted { $0.0 < $1.0 }
        if protocolOrder && (ordered.count != images.count || Set(ordered.map { $0.0 }).count != ordered.count) { return nil }
        let indices = MRSequence.sampleIndices(count: ordered.count)
        let paths = indices.compactMap { ordered[$0].1.completePathWithNoDownloadAndLocalOnly() }
        guard !paths.isEmpty, paths.count == indices.count else { return nil }
        return paths
    }

    /// Protocol reads are scoped to a single selection. Do not reuse a
    /// previous preview after reimport, even when the series count is equal.
    static func protocolMetadata(_ series: DicomSeries) async -> HangingSeriesPlan.Values {
        guard let images = series.images, let paths = samplePaths(images, protocolOrder: true) else { return [:] }
        let name = series.name ?? ""
        let values = await reader.metadata(paths, name: name)
        guard !Task.isCancelled, !series.isDeleted, series.images == images,
              (series.name ?? "") == name, samplePaths(images, protocolOrder: true) == paths else { return [:] }
        return values
    }

    private static func sequenceRead(_ series: DicomSeries) -> Read? {
        guard series.modality == "MR",
              let images = series.images, !images.isEmpty else { return nil }
        let id = series.objectID
        let name = series.name ?? ""
        let read: Read
        if let existing = reads.object(forKey: id), existing.count == images.count, existing.name == name {
            read = existing
        } else {
            // Object IDs are already available on faults. Avoid fetching
            // instance attributes on every row of a long series to sort it.
            guard let paths = samplePaths(images) else { return nil }
            read = Read(name: name, count: images.count, paths: paths)
            reads.setObject(read, forKey: id)
        }
        return read
    }

    private static func present(_ cell: NSButtonCell) {
        guard let binding = cells.object(forKey: cell), let series = binding.series, !series.isDeleted else { return }
        let hint = binding.grouping.help(series)
        if let hint {
            binding.toolTip = hint
            binding.matrix?.setToolTip(hint, for: cell)
            cell.setAccessibilityHelp(hint)
        }
        guard let read = binding.read, case let .identified(kind, tags) = read.result else { return }
        // VoiceOver can give the full series name even when either matrix
        // has shortened it to fit. Keep its own date/count suffix.
        var title = cell.title ?? ""
        if !read.name.isEmpty, let end = title.firstIndex(of: "\r") {
            title = read.name + title[end...]
        }
        cell.setAccessibilityLabel(title + " · MR ≈ " + kind.rawValue)
        cell.setAccessibilityHelp((["DICOM · " + tags.joined(separator: " · ")] + [hint].compactMap { $0 }).joined(separator: "\n"))
        binding.matrix?.needsDisplay = true
    }

    private static func observeChanges() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: .NSManagedObjectContextObjectsDidChange,
                                                          object: nil, queue: nil) { note in
            // Inspect changes on the context's own queue. A saved thumbnail,
            // window level or last-opened date is not a metadata change.
            var ids = Set<NSManagedObjectID>()
            var changedStudies = Set<NSManagedObjectID>()
            for key in [NSUpdatedObjectsKey, NSRefreshedObjectsKey, NSDeletedObjectsKey, NSInvalidatedObjectsKey] {
                guard let objects = note.userInfo?[key] as? NSSet else { continue }
                for case let study as DicomStudy in objects where key != NSUpdatedObjectsKey ||
                    study.changedValuesForCurrentEvent()["series"] != nil {
                    changedStudies.insert(study.objectID)
                }
                for case let series as DicomSeries in objects {
                    if key == NSUpdatedObjectsKey &&
                        Set(series.changedValuesForCurrentEvent().keys).isDisjoint(with:
                            ["images", "name", "modality", "seriesDescription", "seriesInstanceUID", "seriesDICOMUID"]) {
                        continue
                    }
                    ids.insert(series.objectID)
                }
            }
            guard !ids.isEmpty || !changedStudies.isEmpty else { return }
            Task { @MainActor [ids, changedStudies] in
                for id in ids { reads.removeObject(forKey: id) }
                var invalidated = changedStudies
                for case let index as Grouping in studies.objectEnumerator()?.allObjects ?? []
                    where !index.members.isDisjoint(with: ids) {
                    invalidated.insert(index.studyID)
                }
                for id in invalidated { studies.removeObject(forKey: id) }
                for case let cell as NSButtonCell in cells.keyEnumerator().allObjects {
                    guard let binding = cells.object(forKey: cell) else { continue }
                    guard let series = binding.series else { clear(cell); continue }
                    if ids.contains(series.objectID) || invalidated.contains(binding.grouping.studyID) {
                        bind(cell, in: binding.matrix, to: series)
                    }
                }
            }
        }
    }

    /// Lower right, leaving the original title, count and the viewer's
    /// lower-left study number untouched. Never inspect headers at draw time.
    static func draw(_ cell: NSButtonCell, in frame: NSRect, flipped: Bool) {
        guard !cell.isTransparent, cell.isEnabled,
              case let .identified(kind, _) = cells.object(forKey: cell)?.read?.result else { return }
        let label = ("≈" + kind.rawValue) as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.boldSystemFont(ofSize: 10), .foregroundColor: NSColor.white
        ]
        let size = label.size(withAttributes: attributes)
        let height = size.height + 3
        let width = size.width + 8
        guard width < frame.width / 2, height < frame.height / 3 else { return }
        let box = NSRect(x: frame.maxX - width - 5, y: flipped ? frame.maxY - height - 5 : frame.minY + 5,
                         width: width, height: height)
        NSGraphicsContext.saveGraphicsState()
        NSColor(calibratedRed: 0.02, green: 0.25, blue: 0.31, alpha: 0.96).setFill()
        NSBezierPath(roundedRect: box, xRadius: 3, yRadius: 3).fill()
        label.draw(at: NSPoint(x: box.minX + 4, y: box.minY + 1), withAttributes: attributes)
        NSGraphicsContext.restoreGraphicsState()
    }
}
