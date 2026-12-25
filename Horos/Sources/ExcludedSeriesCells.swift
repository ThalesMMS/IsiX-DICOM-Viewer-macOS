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
import IsiXDatabase

/// The placeholders of the series a DICOMweb node's rule left out of the
/// selected study, in the cells after its series' thumbnails. Their cells
/// are outside `matrixViewArray`, with negative tags: every use of the
/// thumbnails that takes a series by its cell's tag (open, merge, export,
/// print, drag, the context menu) checks the tag against that array with
/// IsiXDatabase's ThumbnailCellTag, or as an unsigned index, and passes
/// them by; the preview's slider falls back to the first thumbnail. A
/// click retrieves the series.
@MainActor final class ExcludedSeriesCells {
    private let browser: BrowserController
    /// The placeholders of the selected study.
    var series: [ExcludedSeries] = []
    private var changes: NSObjectProtocol?

    /// The tag of the first placeholder cell; the next ones count down.
    static let firstTag = -1000

    init(browser: BrowserController) { self.browser = browser }

    /// The placeholders of `item` when it is a study, none otherwise.
    func prepare(for item: Any?) {
        if changes == nil {
            changes = NotificationCenter.default.addObserver(forName: ExcludedSeries.didChangeNotification,
                                                             object: nil, queue: .main) { [weak self] note in
                let uid = note.object as? String
                MainActor.assumeIsolated {
                    guard let self, let outline = self.browser.horos_databaseOutline,
                          let study = outline.item(atRow: outline.selectedRow) as? DicomStudy,
                          study.studyInstanceUID == uid else { return }
                    self.prepare(for: study)
                    self.browser.previewMatrixScrollViewFrameDidChange(nil)
                }
            }
        }
        guard let study = item as? DicomStudy, let uid = study.studyInstanceUID,
              let database = browser.database?.dataBaseDirPath, !database.isEmpty else {
            series = []
            return
        }
        series = Self.placeholders(ofLocalStudy: study, studyUID: uid, database: database)
    }

    /// The placeholders of a local study: neither their series nor their middle
    /// instance in the database.
    static func placeholders(ofLocalStudy study: DicomStudy, studyUID uid: String, database: String) -> [ExcludedSeries] {
        let local = Set(((study.series as NSSet?)?.allObjects ?? []).compactMap { ($0 as? DicomSeries)?.seriesDICOMUID })
        let pending = ExcludedSeries.placeholders(study: uid, database: database, localSeries: local)
        return ExcludedSeries.withoutLocalInstances(pending) { middles in
            guard let context = study.managedObjectContext else { return [] }
            var encoded: [Data] = []
            for middle in middles {
                guard let data = DicomImage.sopInstanceUIDEncode(middle) else { continue }
                encoded.append(data)
                // A stored SOP Instance UID may keep a trailing zero byte.
                var padded = data
                padded.append(0)
                encoded.append(padded)
            }
            let request = NSFetchRequest<NSManagedObject>(entityName: "Image")
            request.predicate = NSPredicate(format: "series.study == %@ AND compressedSopInstanceUID IN %@", study, encoded)
            return Set(((try? context.fetch(request)) ?? []).compactMap { ($0 as? DicomImage)?.sopInstanceUID() })
        }
    }

    /// Fills the cells after the series' with the placeholders.
    func layOut() {
        guard let matrix = browser.horos_oMatrix else { return }
        let placeholders = series
        guard !placeholders.isEmpty else { return }
        let first = browser.horos_matrixViewArray?.count ?? 0
        var rows = 0, columns = 0
        matrix.getNumberOfRows(&rows, columns: &columns)
        if columns < 1 { columns = 1 }
        let font = NSFont.systemFont(ofSize: CGFloat(browser.fontSize("dbMatrixFont")))
        let studyDate = browser.horos_databaseOutline.flatMap { ($0.item(atRow: $0.selectedRow) as? DicomStudy)?.date }
        var side = min(matrix.cellSize.width, matrix.cellSize.height) * 0.6
        if side < 16 { side = 64 }
        for (k, placeholder) in placeholders.enumerated() {
            let i = first + k
            guard i < rows * columns, let cell = matrix.cell(atRow: i / columns, column: i % columns) as? NSButtonCell else { break }
            cell.tag = Self.firstTag - k
            cell.representedObject = placeholder
            cell.isTransparent = false
            cell.isEnabled = true
            cell.setButtonType(.momentaryPushIn)
            cell.bezelStyle = .shadowlessSquare
            cell.isBordered = true
            cell.imagePosition = .imageBelow
            cell.imageScaling = .scaleProportionallyDown
            cell.lineBreakMode = .byCharWrapping
            cell.font = font
            cell.menu = nil
            cell.attributedTitle = NSAttributedString(string: placeholder.title(studyDate: studyDate),
                                                      attributes: [.font: font, .foregroundColor: NSColor.disabledControlTextColor])
            cell.image = placeholder.image(size: NSSize(width: side, height: side))
            cell.target = browser
            cell.action = #selector(BrowserController.horosRetrieveExcludedSeries(_:))
        }
    }

    /// A click on a placeholder retrieves its series.
    static func retrieve(_ sender: Any?) {
        let cell = (sender as? NSMatrix)?.selectedCell() ?? (sender as? NSCell)
        guard let placeholder = cell?.representedObject as? ExcludedSeries else { return }
        DCMTKQueryNode.retrieveExcludedSeries(placeholder)
    }
}
