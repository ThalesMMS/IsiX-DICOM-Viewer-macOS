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
import IsiXDICOMDataset
import IsiXDICOMFile

private actor CADReportReader {
    /// The reports, and what each image of `shown` (instance to path) was made
    /// from: a report may cite that image instead, even when another report, or
    /// another finding, cites the one shown.
    func read(_ files: MammographyCAD.ReportFiles, shown: [String: String])
        -> (reports: [MammographyCAD], sources: [String: [MammographyCAD.SourceImage]]) {
        let reports = self.reports(files)
        var sources = [String: [MammographyCAD.SourceImage]]()
        guard reports.contains(where: { !$0.findings.isEmpty }) else { return (reports, sources) }
        for (instance, path) in shown {
            guard !Task.isCancelled else { break }
            autoreleasepool {
                _ = HorosObjCException.caught {
                    // The sequence comes long before the pixels, which are not read.
                    if let dataset = DCMObject.object(contentsOfFile: path, decodingPixelData: false, lastGroup: 0x0028) {
                        sources[instance] = MammographyCAD.SourceImage.all(of: dataset)
                    }
                }
            }
        }
        return (reports, sources)
    }

    private func reports(_ files: MammographyCAD.ReportFiles) -> [MammographyCAD] {
        var reports = [MammographyCAD]()
        for (path, instance) in files.instancesByPath {
            guard !Task.isCancelled else { break }
            autoreleasepool {
                _ = HorosObjCException.caught {
                    if let dataset = DCMObject.object(withContentsOfFile: path, decodingPixelData: false) {
                        reports.append(MammographyCAD(dataset, expectedInstance: instance))
                    }
                }
            }
        }
        return reports
    }
}

/// This layer belongs to a single viewer. Its marks never enter the editable ROI array.
@MainActor final class ViewerMammographyCAD {
    private weak var series: DicomSeries?
    private var shapes = [NSManagedObjectID: [[CGPoint]]]()
    private var task: Task<Void, Never>?

    private static func reports(in series: DicomSeries) -> [DicomSeries] {
        guard let study = series.study else { return [] }
        return (study.series?.allObjects as? [DicomSeries] ?? []).filter {
            $0.seriesSOPClassUID == MammographyCAD.storage && !$0.isDeleted
        }
    }

    private static func frame(_ image: DicomImage) -> MammographyCAD.Frame {
        MammographyCAD.Frame(index: image.frameID?.intValue, count: image.numberOfFrames?.intValue ?? 1,
                             width: image.width()?.intValue ?? 0, height: image.height()?.intValue ?? 0)
    }

    func addCommand(to menu: NSMenu, in viewer: ViewerController) {
        guard let current = viewer.currentSeries(), current.modality == "MG",
              !Self.reports(in: current).isEmpty else { return }
        let item = menu.addItem(withTitle: NSLocalizedString("Mammography CAD", comment: ""),
                                action: #selector(ViewerController.toggleMammographyCAD(_:)), keyEquivalent: "")
        item.target = viewer
        item.state = current === series ? .on : .off
    }

    func changingSeries(to next: DicomSeries?) {
        if series != nil, series !== next { clear() }
    }

    private func clear() {
        task?.cancel()
        task = nil
        shapes.removeAll()
        series = nil
    }

    func toggle(in viewer: ViewerController) {
        let previous = series
        clear()
        guard let current = viewer.currentSeries(), current !== previous, current.modality == "MG" else { return }
        let images = Self.reports(in: current).flatMap { $0.images?.compactMap { $0 as? DicomImage } ?? [] }
        let files = MammographyCAD.ReportFiles(pages: images.map {
            ($0.completePathWithNoDownloadAndLocalOnly(), $0.sopInstanceUID())
        })
        var shown = [String: String]()
        for image in (current.images ?? []).compactMap({ $0 as? DicomImage }) where !image.isDeleted {
            if let uid = image.sopInstanceUID(), let path = image.completePathWithNoDownloadAndLocalOnly() { shown[uid] = path }
        }
        series = current
        task = Task { [weak self, weak viewer, weak current] in
            let (reports, sources) = await CADReportReader().read(files, shown: shown)
            guard !Task.isCancelled, let self, let viewer, let current,
                  current === viewer.currentSeries(), current === self.series, !current.isDeleted else { return }
            var issues = Set(reports.flatMap(\.rejected))
            if files.hasMissingReports(readCount: reports.count) { issues.insert(.reference) }
            // Other projections may belong to a different series. Only flag a
            // missing SOP when the study itself has no such instance.
            var studyImages = [String: DicomImage]()
            for series in current.study?.series?.allObjects as? [DicomSeries] ?? [] where !series.isDeleted {
                for image in (series.images ?? []).compactMap({ $0 as? DicomImage }) {
                    if let uid = image.sopInstanceUID() { studyImages[uid] = image }
                }
            }
            var elsewhere = false
            let targets = Dictionary(grouping: (current.images ?? []).compactMap { $0 as? DicomImage }.filter { !$0.isDeleted },
                                     by: { $0.sopInstanceUID() ?? "" })
            let findings = Dictionary(grouping: reports.flatMap(\.findings), by: \.instance)
            for (instance, group) in findings {
                let candidates = targets[instance]
                // The images shown that were made from the one the report cites.
                var derived = [(source: MammographyCAD.SourceImage, images: [DicomImage])]()
                for (uid, made) in sources {
                    if let source = made.first(where: { $0.instance == instance }) { derived.append((source, targets[uid] ?? [])) }
                }
                let original = studyImages[instance].map { Self.frame($0) }
                if candidates == nil, derived.isEmpty {
                    if studyImages[instance] == nil { issues.insert(.reference) } else { elsewhere = true }
                }
                for finding in group {
                    if let candidates {
                        switch finding.targetIndices(sopClass: current.seriesSOPClassUID ?? "", in: candidates.map { Self.frame($0) }) {
                        case .failure(let issue): issues.insert(issue)
                        case .success(let indices): self.place(finding, at: indices, of: candidates)
                        }
                    }
                    for (source, images) in derived {
                        switch finding.targetIndices(derivedFrom: source, original: original, in: images.map { Self.frame($0) }) {
                        // The mark is on the image cited, in this same series.
                        case .failure where candidates != nil: break
                        case .failure(let issue): issues.insert(issue)
                        case .success(let indices): self.place(finding, at: indices, of: images)
                        }
                    }
                }
            }
            // An image without marks reads as one without findings.
            let onlyElsewhere = elsewhere && self.shapes.isEmpty
            self.task = nil
            for case let view as DCMView in viewer.imageViews() ?? [] { view.needsDisplay = true }
            if !issues.isEmpty || onlyElsewhere, let window = viewer.window {
                let alert = NSAlert()
                alert.messageText = NSLocalizedString("Mammography CAD", comment: "")
                var messages = [String]()
                if issues.contains(.reference) {
                    messages.append(NSLocalizedString("CAD mark omitted. Check the image, frame or report reference.", comment: ""))
                }
                if issues.contains(.geometry) {
                    messages.append(NSLocalizedString("CAD mark omitted. Invalid or unsupported coordinates.", comment: ""))
                }
                if issues.contains(.intent) {
                    messages.append(NSLocalizedString("CAD mark omitted. Presentation was not authorized.", comment: ""))
                }
                if onlyElsewhere {
                    messages.append(NSLocalizedString("This series has no CAD marks to show: the report has findings on other images of the study.", comment: "Mammography CAD"))
                }
                alert.informativeText = messages.joined(separator: "\n")
                _ = await alert.beginSheetModal(for: window)
            }
        }
    }

    private func place(_ finding: MammographyCAD.Finding, at indices: [Int], of images: [DicomImage]) {
        for index in indices {
            let id = images[index].objectID
            for mark in finding.marks where shapes[id]?.contains(mark.points) != true {
                shapes[id, default: []].append(mark.points)
            }
        }
    }

    func segments(in view: DCMView) -> [(CGPoint, CGPoint)] {
        guard let series, let image = view.imageObj(), !image.isDeleted, image.series === series,
              let lines = shapes[image.objectID], let pix = view.curDCM,
              pix.frameNo == (image.frameID?.intValue ?? 0),
              pix.pwidth == image.width()?.intValue, pix.pheight == image.height()?.intValue else { return [] }
        var result = [(CGPoint, CGPoint)]()
        for line in lines {
            if line.count == 1, let p = line.first {
                let r = 10 / max(0.01, CGFloat(view.horos_scaleValue))
                result.append((CGPoint(x: p.x - r, y: p.y), CGPoint(x: p.x + r, y: p.y)))
                result.append((CGPoint(x: p.x, y: p.y - r), CGPoint(x: p.x, y: p.y + r)))
            } else {
                result.append(contentsOf: zip(line, line.dropFirst()))
            }
        }
        return result
    }
}

extension ViewerController {
    @objc func toggleMammographyCAD(_ sender: Any?) {
        imageViewsState.mammographyCAD.toggle(in: self)
        for case let view as DCMView in imageViews() ?? [] { view.needsDisplay = true }
    }
}
