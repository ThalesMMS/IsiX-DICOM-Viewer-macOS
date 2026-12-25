#!/usr/bin/env python3
"""Exercise the browser's GSPS selection and alert with synthetic study rows.

A series of several presentation states opens the images of all of them, each
with the most recent state that refers to it; those passed over, and the files
that cannot be read, are named (ViewerPresentationState.choice, as it stands)."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
sources = root / 'Horos/Sources'
overlay = root / 'Modules/IsiXImaging/Sources/PresentationStateOverlay.swift'
opener = (sources / 'ViewerOpener.swift').read_text()
start = opener.index('    func presentGSPSFlags(')
end = opener.index('\n    }\n', opener.index('    func openPresentationState(', start)) + 6
presentation = (sources / 'ViewerPresentationState.swift').read_text()
start_choice = presentation.index('    static func choice(of documents: [GSPSDocument]')
choice = presentation[start_choice:presentation.index('\n    }\n', start_choice) + 7]
applying = presentation[presentation.index('    static func apply(_ documents: [GSPSDocument], notices: [String], to viewer'):]
applying = applying[:applying.index('\n    }\n')]
assert 'choice(of: documents, for: images.map(' in applying and 'notices + [notice].compactMap' in applying \
    and applying.count('presentSheet(') == 1, 'the states of a series are not chosen by the rule, or not told in one alert'
code = r'''
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation

let sop = "2.25.1"
var fixture: GSPSDocument!
/// The states of a series of several, by path; one that cannot be read is not here.
var fixtures: [String: GSPSDocument]?
extension GSPSDocument {
    static func document(contentsOfFile path: String?) -> GSPSDocument? { fixtures.map { $0[path ?? ""] } ?? fixture }
}
enum DICOMSOPClass { static func isPresentationState(_ uid: String?) -> Bool { false } }
func formatArgument(_ name: String?) -> NSString { "" }
final class NSAlert {
    enum Style { case informational }
    var alertStyle = Style.informational
    var messageText = "", informativeText = ""
    static var shown = [String]()
    func runModal() { Self.shown.append(informativeText) }
}
final class DicomImage: NSObject {
    let uid: String
    var series: DicomSeries?
    @objc let instanceNumber: NSNumber = 1
    @objc let frameID: NSNumber?
    let numberOfFrames: NSNumber? = 4
    var path = "synthetic"
    init(_ index: Int?, uid: String = sop) {
        frameID = index.map { NSNumber(value: $0) }
        self.uid = uid
    }
    func sopInstanceUID() -> String? { uid }
    func completePath() -> String? { path }
}
final class Study {
    var rows = [DicomImage]()
    func images() -> NSSet { NSSet(array: rows) }
}
final class DicomSeries {
    let study: Study? = Study()
    var images: [Any]? = [DicomImage(0)]
    let seriesSOPClassUID: String? = GSPSDocument.grayscaleSoftcopySOPClassUID
    let name: String? = "Synthetic"
    func sortedImages() -> [Any]? { images }
}
enum StudyListItem {
    static func sorted(_ rows: [Any], by order: [NSSortDescriptor]) -> [Any] { (rows as NSArray).sortedArray(using: order) }
}
final class ViewerController: NSObject {
    var rows = [DicomImage]()
    var result: GSPSApplicationResult?
    var choice: (results: [GSPSApplicationResult], states: [Int?], notice: String?)?
    var notices: [String] = []
    @objc(applyGrayscaleSoftcopyPresentationStateFromPath:) func apply(_ path: String) {
        result = (fixture ?? fixtures?.values.first)!.apply(to: available)
    }
    var available: [GSPSAvailableImage] {
        rows.flatMap { row in
            let indices = row.frameID.map { [$0.intValue] } ?? Array(0..<row.numberOfFrames!.intValue)
            return indices.map { index in
                let image = GSPSAvailableImage()
                image.sopInstanceUID = row.uid
                image.frameNumber = PresentationStateOverlay.frameNumber(frameInFile: index)!
                return image
            }
        }
    }
}
enum ViewerPresentationState {
    @discardableResult
    static func apply(_ documents: [GSPSDocument], notices: [String], to viewer: ViewerController) -> [GSPSApplicationResult] {
        viewer.notices = notices
        viewer.choice = choice(of: documents, for: viewer.available)
        return viewer.choice!.results
    }
''' + choice + r'''
}
final class ViewerOpener {
    func openViewer(_ lists: [[DicomImage]], movie: Bool, viewer: ViewerController?,
                    keyImagesOnly: Bool, tryToFlipData: Bool) -> ViewerController? {
        let opened = ViewerController()
        opened.rows = lists[0]
        return opened
    }
''' + opener[start:end] + r'''
}

// Inputs to the browser and selected rows are zero-based. GSPS uses DICOM numbers.
func check(_ frames: [Int], rows: [Int?] = [3, 1, 0, 2], selected: [Int?], applied: [Int] = [], missing: [Int] = []) {
    let series = DicomSeries()
    series.study?.rows = rows.map { DicomImage($0) } + [DicomImage(nil, uid: "2.25.2")]
    var ref: [String: Any] = ["ReferencedSOPInstanceUID": sop]
    if !frames.isEmpty { ref["ReferencedFrameNumber"] = frames }
    fixture = GSPSDocument(dictionary: ["SOPClassUID": series.seriesSOPClassUID!, "ReferencedImageSequence": [ref]])
    NSAlert.shown.removeAll()
    let outcome = ViewerOpener().openPresentationState(series, viewer: nil, keyImagesOnly: false)
    precondition(outcome.handled)
    if selected.isEmpty {
        precondition(outcome.viewer == nil && NSAlert.shown.count == 1 && NSAlert.shown[0].contains(sop))
        return
    }
    let viewer = outcome.viewer!
    precondition(NSAlert.shown.isEmpty && viewer.rows.allSatisfy { $0.uid == sop })
    precondition(viewer.rows.map { $0.frameID?.intValue } == selected, "wrong selection for \(frames)")
    precondition(viewer.result?.presentations.map(\.frameNumber) == applied)
    precondition(viewer.result?.missingReferences.flatMap(\.frameNumbers) == missing)
}
check([1], selected: [0], applied: [1])
check([2], selected: [1], applied: [2])
check([3, 1], selected: [0, 2], applied: [1, 3])
check([2], rows: [0, 2, 3], selected: [])
check([1, 3], rows: [0, 1, 3], selected: [0], applied: [1], missing: [3])
check([], selected: [0, 1, 2, 3], applied: [1, 2, 3, 4])
check([3], rows: [nil], selected: [nil], applied: [3])
check([5], rows: [nil], selected: [])

// Several states in one series, each a file: (path, time, label, frames, SOP Instance UID, SOP class).
func open(_ states: [(path: String, time: String, label: String, frames: [Int], uid: String, sopClass: String)], unreadable: [String] = []) -> ViewerController? {
    let series = DicomSeries()
    series.study?.rows = [3, 1, 0, 2].map { DicomImage($0) }
    series.images = (states.map(\.path) + unreadable).sorted().map { path in let image = DicomImage(nil, uid: path); image.path = path; return image }
    fixtures = [:]
    for state in states {
        fixtures![state.path] = GSPSDocument(dictionary: [
            "SOPClassUID": state.sopClass, "SOPInstanceUID": state.uid, "ContentLabel": state.label,
            "PresentationCreationDate": "20260101", "PresentationCreationTime": [state.time],
            "ReferencedImageSequence": [["ReferencedSOPInstanceUID": sop, "ReferencedFrameNumber": state.frames]]])
    }
    NSAlert.shown.removeAll()
    let outcome = ViewerOpener().openPresentationState(series, viewer: nil, keyImagesOnly: false)
    precondition(outcome.handled)
    return outcome.viewer
}
let gray = GSPSDocument.grayscaleSoftcopySOPClassUID, colour = GSPSDocument.colorSoftcopySOPClassUID
// One for each image marked: every image opens, with its own.
var viewer = open([("a", "100000", "ONE", [1], "9.1", gray), ("b", "110000", "TWO", [3], "9.2", gray)])!
precondition(viewer.rows.map { $0.frameID!.intValue } == [0, 2], "the images of every state do not open")
precondition(viewer.choice!.states == [0, 1] && viewer.choice!.notice == nil && viewer.notices.isEmpty)
precondition(viewer.choice!.results.allSatisfy { $0.missingReferences.isEmpty })
// Two that refer to the second frame: the newer has it, the older keeps the first and is named.
viewer = open([("a", "120000", "NEW", [2], "9.1", gray), ("b", "110000", "OLD", [1, 2], "9.2", gray)])!
precondition(viewer.choice!.states == [1, 0], "the most recent state is not the one applied")
precondition(viewer.choice!.notice!.contains("1 not applied") && viewer.choice!.notice!.contains("OLD (2026-01-01 11:00:00)") && !viewer.choice!.notice!.contains("NEW"))
// A state of a kind that is not applied takes no image, and a second copy of a state is none.
viewer = open([("a", "100000", "ONE", [1], "9.1", gray), ("b", "100000", "ONE", [1], "9.1", gray), ("c", "130000", "COLOUR", [1], "9.3", colour)])!
precondition(viewer.choice!.states == [0] && viewer.choice!.notice == nil && viewer.choice!.results.count == 2)
precondition(viewer.choice!.results.contains { !$0.unsupportedFeatures.isEmpty })
// A file that cannot be read, first or in the middle, is named and stops none of the others.
viewer = open([("a", "100000", "ONE", [1], "9.1", gray), ("c", "110000", "TWO", [2], "9.2", gray)], unreadable: ["0", "b"])!
precondition(viewer.choice!.states == [0, 1] && viewer.notices.count == 1 && viewer.notices[0].contains("0, b") && NSAlert.shown.isEmpty)
// None readable, or no image of theirs in the study: one alert, and no viewer.
precondition(open([], unreadable: ["a", "b"]) == nil && NSAlert.shown.count == 1)
precondition(open([("a", "100000", "ONE", [7], "9.1", gray), ("b", "110000", "TWO", [8], "9.2", gray)]) == nil && NSAlert.shown.count == 1)
// One state alone goes as before.
viewer = open([("a", "100000", "ONE", [1], "9.1", gray)])!
precondition(viewer.choice == nil && viewer.result != nil)
print("PASS: a series of several presentation states opens the images of all, each with its most recent one, and names the rest")
print("PASS GSPS opening, missing frames, whole SOP and legacy file")
'''

with tempfile.TemporaryDirectory(prefix='gsps-opening-') as directory:
    main = Path(directory) / 'main.swift'
    main.write_text(code)
    binary = main.with_suffix('')
    # In one module with the overlay it imports in the application.
    document = Path(directory) / 'GSPSDocument.swift'
    document.write_text((sources / 'GSPSDocument.swift').read_text().replace('import IsiXImaging\n', ''))
    subprocess.run(['xcrun', 'swiftc', sources / 'VOILookupTable.swift', document,
                    overlay, main, '-o', binary], check=True, timeout=120)
    subprocess.run([binary], check=True, timeout=30)
