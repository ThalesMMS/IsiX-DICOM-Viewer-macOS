#!/usr/bin/env python3
"""A START series has one SUV from its first bed to its last, in the viewer.

The SUV of DCMPix (DCMPix+SUV.swift whole, and from DCMPix.swift,
DCMPix+ImageAttributes.swift and DCMPix+Loading.swift what stores it, reads it
from a file, copies it and drops it when the slice is read again) and that of
the 2D viewer (ViewerWindowLevel.swift from its SUV mark: the conversion and
the sheet) are compiled as they are over a stand-in slice and a stand-in
viewer, with the form of the sheet and the modules of this checkout. The
slices are read from data sets made here: the pixels of every bed hold the
same concentration. What the user gave the slices is kept when the sheet converts
again, in a series brought to another plane too, which a revert reads from its
files into other slices. No file, window, database or build of the app is needed.

--sources reads the application's files from another checkout, to see the
former code fail.
"""
import argparse
from pathlib import Path
import re
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: F401,E402  - its own TMPDIR for the tools it runs
import isix_modules  # noqa: E402

ROOT = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
parser.add_argument('--sources', type=Path, default=ROOT / 'Horos/Sources')
args = parser.parse_args()


def read(name):
    return (args.sources / name).read_text(encoding='utf-8')


def between(text, start, end, name):
    at = text.find(start)
    stop = text.find(end, at + len(start)) if at >= 0 else -1
    if stop < 0:
        sys.exit(f'FAIL: {name} no longer has the part from {start!r} to {end!r}')
    return text[at:stop + len(end)]


pix, attributes, loading, suv, level = map(read, (
    'DCMPix.swift', 'DCMPix+ImageAttributes.swift', 'DCMPix+Loading.swift', 'DCMPix+SUV.swift', 'ViewerWindowLevel.swift'))
properties = between(pix, '    var factorPET2SUV: Float {', '    func computeTotalDoseCorrected() { correctTotalDose() }\n', 'DCMPix.swift')
adopted = between(attributes, '        horos_patientsWeight = load.patientsWeight\n',
                  '        if load.needsTotalDoseCorrection { computeTotalDoseCorrected() }\n', 'DCMPix+ImageAttributes.swift')
copied = between(pix, '        copy.horos_patientsWeight = horos_patientsWeight\n', '        copy.horos_philipsFactor = horos_philipsFactor\n', 'DCMPix.swift')
dropped = between(loading, '        self.horos_SUVConverted = false\n', '        self.horos_decayCorrection = nil\n', 'DCMPix+Loading.swift')
placed = re.search(r'\n    @nonobjc final func placeInjectionOnReferenceDay\(\) \{.*?\n    \}\n', attributes, re.S)
used = set(re.findall(r'\b\w+', suv + properties + adopted + copied)) | {'horos_checking', 'horos_generated'}
field = re.compile(r'    (?:@nonobjc )?final var (\w+)\b')
storage = ''.join(line + '\n' for line in pix.splitlines()
                  if (found := field.match(line)) and found.group(1) in used and not line.endswith('{'))
stored = set(field.findall(storage))
dropped = ''.join(line + '\n' for line in dropped.splitlines() if (found := re.match(r'\s*self\.(\w+) = ', line)) and found.group(1) in stored)
sheet = level[level.index('    // MARK: - SUV\n'):]
settle = 'DCMPix.settleDecayReferences(of: phases.flatMap { $0 })' if 'func settleDecayReferences(' in suv else ''

PROGRAM = r'''
import AppKit
import IsiXDICOMFile
import IsiXImaging
import IsiXPreferences

final class Dataset: NSObject, DICOMAttributeSource {
    var values: [String: Any], items: [Dataset]
    init(_ values: [String: Any], items: [Dataset] = []) { self.values = values; self.items = items }
    func attributeValue(withName name: String) -> Any? { values[name] }
    func attributeArray(withName name: String) -> [Any]? { values[name].map { [$0] } }
    func attributeValue(forKey key: String) -> Any? { values[key] }
    func attributeArray(forKey key: String) -> [Any]? { values[key].map { [$0] } }
    func sequenceItems(withName name: String) -> Any? { name == "RadiopharmaceuticalInformationSequence" && !items.isEmpty ? items as NSArray : nil }
}

/// Every pixel holds 5000 Bq/ml in the file.
final class DCMPix: NSObject {
STORAGE
    let dataset: Dataset
    let buffer = UnsafeMutablePointer<Float>.allocate(capacity: 4)
    var loaded = false
    init(_ dataset: Dataset) { self.dataset = dataset; horos_checking = NSRecursiveLock() }
    var fImage: UnsafeMutablePointer<Float>! { load(); return buffer }
    let pwidth = 2, pheight = 2
    var isRGB: Bool { horos_isRGB }
    var savedWL: Float = 0, savedWW: Float = 0, maxValueOfSeries: Float = 0, minValueOfSeries: Float = 0, slope: Float = 1
    // The modality goes to the pictures cut from a series: tests/test-mpr-value-unit.py.
    var acquisitionDate: String?, rescaleType: String?, modalityString: String?
    var annotationsDictionary: NSMutableDictionary! { horos_annotationsDictionary }
    func computePixMinPixMax() {}
    // The number of the pixels, for the commits of the plug-ins: read by none here.
    func renewPixelsVersion() {}

PROPERTIES
PLACED
    func load() {
        guard !loaded else { return }
        loaded = true
        let load = ImageAttributeLoad()
        load.suvAcquisitionTimeField = suvField
        precondition(load.readImage(from: dataset), "the data set was not read")
ADOPTED
        for i in 0..<4 { buffer[i] = 5000 }
        checkSUV()
    }
    func revert() {
DROPPED
        loaded = false
    }
    override func copy() -> Any {
        let copy = DCMPix(dataset)
        copy.fillAsGenerated()
COPIED
        return copy
    }
    /// An image made in memory: its pixels are not those of a file.
    func fillAsGenerated() {
        (loaded, horos_generated) = (true, true)
        for i in 0..<4 { buffer[i] = 5000 }
    }
}

nonisolated(unsafe) var suvField = 0

enum HorosObjCException { static func caught(_ work: () -> Void) -> NSException? { work(); return nil } }
enum ViewerSender { static func tag(_ sender: Any?) -> Int { sender as? Int ?? 0 } }
@MainActor enum HorosAlertPanel {
    static var messages: [String] = []
    static func run(title: String?, message: String?, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        messages.append(message ?? ""); return 0
    }
}
extension NSWindow { func orderOutAndEndSheet(returnCode: NSApplication.ModalResponse) {} }
extension Notification.Name {
    static let OsirixUpdateVolumeData = Notification.Name("update"), OsirixRecomputeROI = Notification.Name("recompute")
}
/// The wait for the pending load, which leaves it as the loader does.
@MainActor struct ViewerLoadingWait {
    let viewer: ViewerController, computesInterval: Bool
    func waitUntilLoaded() { viewer.finishLoad() }
}

@MainActor final class ImageView {
    var curDCM: DCMPix?
    func getWLWW(_ wl: UnsafeMutablePointer<Float>, _ ww: UnsafeMutablePointer<Float>) { wl.pointee = 2500; ww.pointee = 5000 }
    func setWLWW(_ wl: Float, _ ww: Float) {}
    func updatePresentationStateFromSeries() {}
}

@MainActor final class ViewerController: NSObject {
    private(set) var phases: [[DCMPix]]
    var pending = true
    /// The series is in another plane than its files: a revert makes other slices.
    var isResliced = false
    let horos_imageView: ImageView? = ImageView()
    let horos_suvForm: HorosFormView? = HorosFormView(frame: NSRect(x: 0, y: 0, width: 427, height: 172))
    let box = NSBox()
    var horos_displaySUVWindow: NSWindow?, horos_injectionTimeWindow: NSWindow?, window: NSWindow?
    let horos_suvConversion: NSMatrix?
    var horos_editedRadiopharmaceuticalStartTime: Date?, horos_editedAcquisitionTime: Date?
    var horos_factorPET2SUV: Float = 1
    let horos_curMovieIndex: Int16 = 0
    var horos_maxMovieIndex: Int16 { Int16(phases.count) }
    /// The time the user picks in the sheet of the times, over the one it proposes.
    var picked: Date?, proposed: Date?
    var injectionDateTime: Date? { get { picked ?? proposed } set { proposed = newValue } }

    init(_ phases: [[DCMPix]]) {
        self.phases = phases
        horos_suvConversion = NSMatrix(frame: .zero, mode: .radioModeMatrix, prototype: NSButtonCell(), numberOfRows: 3, numberOfColumns: 1)
        for (row, tag) in [3, 1, 2].enumerated() { horos_suvConversion?.cell(atRow: row, column: 0)?.tag = tag }
        super.init()
        for _ in 0..<6 { horos_suvForm?.addRow() }
        for row in [3, 4] {
            let formatter = DateFormatter()
            (formatter.dateStyle, formatter.timeStyle) = (.medium, .medium)
            horos_suvForm?.cell(at: row)?.formatter = formatter
        }
        let content = NSView()
        box.title = "nib"
        content.addSubview(box); content.addSubview(horos_suvForm!)
        horos_displaySUVWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 503, height: 532), styleMask: .titled, backing: .buffered, defer: true)
        horos_displaySUVWindow?.contentView = content
        horos_imageView?.curDCM = phases[0].last
        // The slice on screen is read first.
        horos_imageView?.curDCM?.load()
    }
    func horos_pixArray(_ index: Int) -> [DCMPix] { phases[index] }
    func horos_pixList(at index: Int) -> NSMutableArray? { NSMutableArray(array: phases[index]) }
    func setWindowTitle(_ sender: Any?) {}
    func horosLoadViewerPanels() {}
    func finishLoad() {
        guard pending else { return }
        pending = false
        for pix in phases.joined() { pix.load() }
        SETTLE
    }
    func revertSeries(_ sender: Any?) {
        if isResliced {
            let shown = phases[0].firstIndex { $0 === horos_imageView?.curDCM } ?? 0
            phases = phases.map { $0.map { DCMPix($0.dataset) } }
            horos_imageView?.curDCM = phases[0][shown]
        } else {
            for pix in phases.joined() { pix.revert() }
        }
        pending = true
        finishLoad()
    }
}

@MainActor final class ViewerWindowLevel {
    private unowned let viewer: ViewerController
    private let preferences: any PreferenceStore
    init(_ viewer: ViewerController, _ preferences: any PreferenceStore) { self.viewer = viewer; self.preferences = preferences }

SHEET

var failures = 0
@MainActor func check(_ value: Bool, _ message: String) {
    if !value { failures += 1; print("FAIL: " + message) }
}

let hour = 3600.0
/// F-18, 370 MBq in 70 kg.
func expected(_ secondsAfterInjection: Double, weight: Double = 70) -> Double { 5000 * weight * 1000 / (370e6 * exp2(-secondsAfterInjection / 6586.2)) }

/// Eight beds of 150 s from `start`, in seconds of 5 January 2026, injected `delay` after it, an hour before unless
/// given; two phases of four. The beds state their duration with a Decay Factor, or when `timed`. With `zone`, the
/// injection alone states its offset from UTC.
@MainActor func viewer(start: Double = 10 * hour, series: Double? = nil, correction: String = "START", factor: Double? = nil,
                       delay: Double = -hour, timed: Bool = false, zone: String? = nil) -> ViewerController {
    func text(_ seconds: Double) -> (day: DICOMCalendarDate?, time: DICOMCalendarDate?) {
        let s = Int(seconds), rest = s % 86400
        return (DICOMCalendarDate.dicomDate(String(20260105 + s / 86400)), DICOMCalendarDate.dicomTime(String(format: "%02d%02d%02d", rest / 3600, rest / 60 % 60, rest % 60)))
    }
    let pixes = (0..<8).map { bed -> DCMPix in
        let acquired = start + 150 * Double(bed), made = series ?? start
        var values: [String: Any] = ["PatientsWeight": "70", "Units": "BQML", "DecayCorrection": correction, "0020,000E": "1.2.3"]
        (values["SeriesDate"], values["SeriesTime"]) = (text(made).day, text(made).time)
        (values["AcquisitionDate"], values["AcquisitionTime"]) = (text(acquired).day, text(acquired).time)
        if let factor { values["0054,1321"] = NSNumber(value: factor) }
        if factor != nil || timed { values["0018,1242"] = "150000" }
        let injection = Dataset(["RadionuclideTotalDose": "370000000", "RadionuclideHalfLife": "6586.2", "RadiopharmaceuticalStartTime": text(start + delay).time as Any])
        if let zone {
            let seconds = Int(start + delay)
            injection.values["0018,1078"] = DICOMCalendarDate.dicomDateTime(String(format: "20260105%02d%02d%02d", seconds / 3600, seconds / 60 % 60, seconds % 60) + zone)
        }
        return DCMPix(Dataset(values, items: [injection]))
    }
    return ViewerController([Array(pixes[..<4]), Array(pixes[4...])])
}

/// What the cursor reads in each slice, converted or not, and what a ROI measures once converted.
@MainActor func suvs(_ v: ViewerController) -> [Double] {
    v.phases.joined().map { pix in Double(pix.fImage[0]) * (pix.suvConverted ? 1 : pix.bodyWeightScale ?? .nan) }
}
@MainActor func expect(_ v: ViewerController, _ value: Double, _ message: String) {
    let found = suvs(v)
    check(found.allSatisfy { abs($0 / value - 1) < 1e-4 }, "\(message): \(found.map { String(format: "%.4f", $0) }) for \(String(format: "%.4f", value))")
}
/// OK in the sheet: 1 converts the pixels, 2 displays SUV, 3 does neither.
@MainActor func accept(_ level: ViewerWindowLevel, _ v: ViewerController, _ conversion: Int) {
    v.horos_suvConversion?.selectCell(withTag: conversion)
    level.endSUVSheet(1)
    check(HorosAlertPanel.messages.isEmpty, "the sheet refused its values: \(HorosAlertPanel.messages)")
    HorosAlertPanel.messages = []
}
@MainActor func date(_ v: ViewerController, _ row: Int) -> Date? { v.horos_suvForm?.cell(at: row)?.objectValue as? Date }
@MainActor func title(_ v: ViewerController) -> String { v.horos_suvForm?.cell(at: 4)?.title ?? "" }

_ = NSApplication.shared
let preferences = MemoryPreferences()
let one = expected(hour)
do {
    let v = viewer(), level = ViewerWindowLevel(v, preferences)
    level.openSUVSheet()
    let reference = v.phases[0][0].acquisitionTime
    check(date(v, 4) == reference, "the sheet shows \(String(describing: date(v, 4))), not the start of the series, \(String(describing: reference))")
    check(title(v) == "Reference (SeriesTime):", "the sheet names its time \(title(v).debugDescription)")
    check(v.box.title == "Warning", "the sheet warns without a reason: \(v.box.title)")
    accept(level, v, 2)
    expect(v, one, "SUV displayed")
    level.openSUVSheet(); accept(level, v, 1)
    check(v.phases.joined().allSatisfy { $0.suvConverted }, "the series was not converted")
    expect(v, one, "converted")
    v.revertSeries(v)
    expect(v, one, "reverted")
    level.convertToSUV()
    expect(v, one, "converted again")
    // The sheet reverts a converted series before it converts it again.
    level.openSUVSheet()
    check(date(v, 4) == reference, "the sheet opened again shows another time")
    accept(level, v, 1)
    expect(v, one, "converted by the sheet opened again")

    // A new weight leaves the times alone, now and when the series is reverted for the next change.
    level.openSUVSheet()
    v.horos_suvForm?.cell(at: 0)?.stringValue = "140"
    accept(level, v, 1)
    expect(v, 2 * one, "another weight")
    level.openSUVSheet(); accept(level, v, 1)
    expect(v, 2 * one, "another weight, in the sheet opened again")

    // A time the user gives is that of every slice, and stands until the series is reverted.
    level.openSUVSheet()
    v.picked = reference?.addingTimeInterval(1800)
    level.editInjectionTime(1)
    check(title(v) == "Reference (Edited):" && date(v, 4) == v.picked, "the sheet does not show the edited time")
    accept(level, v, 1)
    expect(v, expected(1.5 * hour, weight: 140), "an edited time")
    v.picked = nil
    level.openSUVSheet()
    check(title(v) == "Reference (Edited):" && date(v, 4) == reference?.addingTimeInterval(1800), "the edited time was forgotten")
    accept(level, v, 1)
    expect(v, expected(1.5 * hour, weight: 140), "an edited time, in the sheet opened again")
    v.revertSeries(v)
    expect(v, one, "edits reverted")
}
// A plugin converts without waiting for the load.
do { let v = viewer(); ViewerWindowLevel(v, preferences).convertToSUV(); expect(v, one, "converted before the end of the load") }
// A derived series made at noon, and one that passes midnight: the injection of 22:55 is of the day before the last beds.
do {
    let v = viewer(series: 12 * hour), level = ViewerWindowLevel(v, preferences)
    level.openSUVSheet()
    check(title(v) == "Reference (AcquisitionTime):" && date(v, 4) == v.phases[0][0].acquisitionTime, "a derived series: \(title(v))")
    accept(level, v, 1)
    expect(v, one, "a derived series")
    // A plugin opens some of the converted slices in a viewer of their own.
    let last = v.phases[1], doses = last.map(\.radionuclideTotalDoseCorrected)
    ViewerController([last]).finishLoad()
    check(last.map(\.radionuclideTotalDoseCorrected) == doses, "converted slices were given another reference than that of their pixels")
}
// Midnight among the beds, and between the injection and the first bed.
for start in [23 * hour + 3300, 24.5 * hour] {
    let v = viewer(start: start)
    v.finishLoad()
    expect(v, one, "a series that passes midnight, from \(start / hour)")
    v.revertSeries(v)
    expect(v, one, "a series that passes midnight, from \(start / hour), reverted")
}
// Preferences > PET.
suvField = 1
do {
    let v = viewer(series: 9.9 * hour), level = ViewerWindowLevel(v, preferences)
    level.openSUVSheet()
    check(title(v) == "Reference (AcquisitionTime):", "the preference has no effect: \(title(v))")
    accept(level, v, 2)
    expect(v, one, "the acquisition preferred")
}
suvField = 0
do { let v = viewer(series: 9.9 * hour); v.finishLoad(); expect(v, expected(0.9 * hour), "the series preferred") }
// Each bed was corrected to its own start: the sheet says that the reference is not that of the pixels.
do {
    let v = viewer(factor: 1.008), level = ViewerWindowLevel(v, preferences)
    level.openSUVSheet()
    check(v.box.title.hasPrefix("Warning: "), "the sheet does not warn of a Decay Factor of another time")
}
// ADMIN: the injected dose, whatever the times.
do {
    let v = viewer(correction: "ADMIN"), level = ViewerWindowLevel(v, preferences)
    level.openSUVSheet()
    check(title(v) == "Acquisition Time:", "an ADMIN series is given a reference: \(title(v))")
    accept(level, v, 1)
    expect(v, expected(0), "ADMIN")
}
// A slice made from others keeps the reference of the series, not the acquisition of the slice it was made from,
// and one alone has only its own.
do {
    let v = viewer(series: 12 * hour)
    v.finishLoad()
    let made = v.phases[1].map { $0.copy() as! DCMPix }
    let other = DCMPix(v.phases[1][3].dataset)
    other.fillAsGenerated()
    other.copySUV(from: v.phases[1][3])
    let w = ViewerController([made, [other]])
    w.finishLoad()
    for pix in w.phases.joined() { pix.computeTotalDoseCorrected(); pix.checkSUV() }
    expect(w, one, "slices made from others")
    let alone = DCMPix(v.phases[1][3].dataset)
    alone.load()
    check(abs(5000 * (alone.bodyWeightScale ?? 0) / expected(hour + 7 * 150) - 1) < 1e-4, "a slice alone changed its SUV")
}
// A copy, as a reduced, reoriented, resampled or duplicated series is made of, has the SUV of its slice
// before any conversion, with a dose given in place of the file's, and none when the slice has none.
do {
    let v = viewer()
    v.finishLoad()
    let slice = v.phases[0][1]
    var copy = slice.copy() as! DCMPix
    check(slice.hasSUV && copy.hasSUV && copy.bodyWeightScale == slice.bodyWeightScale, "a copy lost the SUV of its slice")
    expect(ViewerController([v.phases[0].map { $0.copy() as! DCMPix }]), one, "copies not converted")
    slice.radionuclideTotalDoseCorrected = 2e8
    slice.suvEdited = true
    copy = slice.copy() as! DCMPix
    check(copy.hasSUV && copy.radionuclideTotalDoseCorrected == 2e8 && copy.bodyWeightScale == slice.bodyWeightScale, "a copy lost the dose given to its slice")
    let without = viewer(correction: "NONE")
    without.finishLoad()
    check(!without.phases[0][0].hasSUV && !(without.phases[0][0].copy() as! DCMPix).hasSUV, "the copy of a slice without SUV has one")
}
// A dynamic series injected as it starts, or 30 s later: the dose at the start is that of the sheet and of every frame.
for (delay, dose) in [(0.0, 370e6), (30, 370e6 * exp2(30 / 6586.2))] {
    let v = viewer(delay: delay, timed: true), level = ViewerWindowLevel(v, preferences)
    let value = 5000 * 70 * 1000 / dose, shown = String(format: "%2.3f", dose / 1e6)
    level.openSUVSheet()
    check(HorosAlertPanel.messages.isEmpty, "no sheet for an injection \(delay) s after the start: \(HorosAlertPanel.messages)")
    func corrected() -> Double { v.horos_suvForm?.cell(at: 2)?.doubleValue ?? 0 }
    check(abs(corrected() - dose / 1e6) < 0.01, "the sheet shows a corrected dose of \(corrected()) MBq for \(shown)")
    accept(level, v, 1)
    check(v.phases.joined().allSatisfy { $0.suvConverted }, "the dynamic series was not converted")
    expect(v, value, "injected \(delay) s after the start")
    v.revertSeries(v)
    expect(v, value, "injected \(delay) s after the start, reverted")
    // Another injection time, still during the acquisition; the sheet shows its dose before OK. After the last frame it is refused.
    level.openSUVSheet()
    v.picked = v.phases[0][0].acquisitionTime.addingTimeInterval(600)
    level.editInjectionTime(0)
    check(HorosAlertPanel.messages.isEmpty && abs(corrected() - 370 * exp2(600 / 6586.2)) < 0.01, "the dose proposed for another injection: \(corrected()) \(HorosAlertPanel.messages)")
    accept(level, v, 2)
    expect(v, expected(-600), "an edited injection during the acquisition")
    level.openSUVSheet()
    v.picked = v.phases[0][0].acquisitionTime.addingTimeInterval(1201)
    level.editInjectionTime(0)
    check(HorosAlertPanel.messages.count == 1 && HorosAlertPanel.messages[0].hasPrefix("Injection time"), "an injection after the last frame: \(HorosAlertPanel.messages)")
    HorosAlertPanel.messages = []
}
// An injection before the series is not during it: an acquisition time given before that injection is a wrong one, in
// the sheet and in a slice, though the frames state their duration.
do {
    let v = viewer(timed: true), level = ViewerWindowLevel(v, preferences)
    level.openSUVSheet()
    let slice = v.phases[0][0], wrong = slice.acquisitionTime.addingTimeInterval(-1.5 * hour)
    v.picked = wrong
    level.editInjectionTime(1)
    check(HorosAlertPanel.messages.count == 1 && HorosAlertPanel.messages[0].hasPrefix("Injection time"), "an acquisition given before the injection: \(HorosAlertPanel.messages)")
    HorosAlertPanel.messages = []
    expect(v, one, "a refused acquisition time")
    slice.acquisitionTime = wrong
    slice.computeTotalDoseCorrected()
    check(slice.radionuclideTotalDoseCorrected == 0, "a dose for an acquisition given before the injection")
}
// The help of the sheet says that the time zone of a time was deduced, and no more once the user gave one of them:
// here, or in the sheet opened again over the converted series. A new weight says nothing of the times.
for givesInjection in [true, false] {
    let v = viewer(zone: "-0300"), level = ViewerWindowLevel(v, preferences)
    func deduced() -> Bool {
        let help = v.horos_suvForm?.toolTip ?? ""
        check(help == v.horos_suvForm?.accessibilityHelp(), "the sheet and its description say different things")
        return help.contains("Only one of the times states its time zone")
    }
    level.openSUVSheet()
    check(deduced(), "the sheet does not say that a time zone was deduced")
    var given = date(v, 3)
    if givesInjection {
        given = given?.addingTimeInterval(-600)
        v.picked = given
        level.editInjectionTime(0)
        check(!deduced(), "the injection time is given, and its time zone deduced")
    } else { v.horos_suvForm?.cell(at: 0)?.stringValue = "140" }
    for time in ["again", "a third time"] {
        accept(level, v, 1)
        level.openSUVSheet()
        check(deduced() != givesInjection && date(v, 3) == given, "opened \(time), with \(givesInjection ? "a given injection" : "a new weight"): \(v.horos_suvForm?.toolTip ?? "")")
    }
    expect(v, givesInjection ? expected(hour + 600) : 2 * one, "the edited values")
    v.revertSeries(v)
    level.openSUVSheet()
    check(deduced(), "reverted, the time zone is not said to be deduced")
}
// A series normalized by a ROI is a ratio: no SUV is offered for it or made of it, converted before or not, nor for a
// slice made from it, until it is reverted.
for converted in [false, true] {
    let v = viewer(), level = ViewerWindowLevel(v, preferences), slices = Array(v.phases.joined())
    if converted { level.convertToSUV() }
    check(slices.allSatisfy { $0.fImage != nil && $0.hasSUV && $0.valuesAreSUV == converted && $0.valueUnit() == (converted ? "SUV" : "") }, "the series has no SUV to begin with")
    for pix in slices { pix.calculatedUnit = "" }
    let values = slices.map { $0.fImage[0] }
    level.convertToSUV()
    let copy = slices[0].copy() as! DCMPix, carried = DCMPix(slices[0].dataset)
    carried.copySUV(from: slices[0])
    check(slices.map { $0.fImage[0] } == values, "the ratio was multiplied by the factor of the SUV")
    check((slices + [copy, carried]).allSatisfy { !$0.hasSUV && $0.bodyWeightScale == nil && !$0.valuesAreSUV && $0.valueUnit().isEmpty },
          "a ratio is offered as SUV, converted \(converted)")
    v.revertSeries(v)
    check(slices.allSatisfy { $0.fImage != nil && $0.hasSUV && $0.calculatedUnit == nil }, "the reverted series has no SUV")
    expect(v, one, "normalized and reverted")
}
// After the last frame, or in frames that do not state their duration: no SUV, and no sheet.
for v in [viewer(delay: 1201, timed: true), viewer(delay: 0), viewer(delay: 30)] {
    ViewerWindowLevel(v, preferences).openSUVSheet()
    check(v.phases.joined().allSatisfy { !$0.hasSUV } && HorosAlertPanel.messages.count == 1, "SUV for an injection after the end, or without one")
    HorosAlertPanel.messages = []
}
// A series brought to another plane, whose slices all have the values of one: what the user gave them is in the slices
// that the sheet makes again, also when only another value is changed.
for resliced in [true, false] {
    let v = viewer(), level = ViewerWindowLevel(v, preferences), plane = resliced ? "another plane" : "the same plane"
    level.openSUVSheet()
    v.horos_suvForm?.cell(at: 0)?.stringValue = "80"
    let injection = date(v, 3)?.addingTimeInterval(-1800)
    v.picked = injection
    level.editInjectionTime(0)
    v.picked = nil
    accept(level, v, 1)
    v.isResliced = resliced
    func given(_ weight: Float, _ dose: Float) -> Bool {
        v.phases.joined().allSatisfy { $0.patientsWeight == weight && $0.radionuclideTotalDose == dose && $0.radiopharmaceuticalStartTime == injection
            && $0.suvEdited && $0.injectionTimeIsGiven && !$0.acquisitionTimeIsGiven && $0.suvConverted }
    }
    level.openSUVSheet()
    let before = v.phases[0][0]
    accept(level, v, 1)
    check((v.phases[0][0] !== before) == resliced, "premise: the slices in \(plane)")
    check(given(80, 370e6), "accepted again in \(plane): \(v.phases[0][0].patientsWeight) kg, \(v.phases[0][0].radionuclideTotalDose) Bq, edited \(v.phases[0][0].suvEdited)")
    expect(v, expected(1.5 * hour, weight: 80), "accepted again in \(plane)")
    level.openSUVSheet()
    check(v.horos_displaySUVWindow?.subtitle.hasPrefix("Edited") == true, "in \(plane) the sheet says \(v.horos_displaySUVWindow?.subtitle ?? "")")
    v.horos_suvForm?.cell(at: 1)?.stringValue = "185"
    accept(level, v, 1)
    check(given(80, 185e6), "the dose alone changed in \(plane): \(v.phases[0][0].patientsWeight) kg, \(v.phases[0][0].radionuclideTotalDose) Bq")
    expect(v, 2 * expected(1.5 * hour, weight: 80), "the dose alone changed in \(plane)")
}
// The weight and the dose typed: whole, with the region's decimal separator or a point, and shown as the sheet opens with
// them. What is not a number is refused and converts nothing; the fields left as they were edit nothing.
let comma = Locale.current.decimalSeparator == ","
for (weight, dose) in [("72.5", "37.5"), ("72,5", "37,5")] where comma || weight == "72.5" {
    let v = viewer(), level = ViewerWindowLevel(v, preferences)
    level.openSUVSheet()
    v.horos_suvForm?.cell(at: 0)?.stringValue = weight
    level.updateSUVValues()
    check(v.horos_suvForm?.cell(at: 0)?.stringValue == "72.500", "the weight is shown as \(v.horos_suvForm?.cell(at: 0)?.stringValue ?? "")")
    v.horos_suvForm?.cell(at: 1)?.stringValue = dose
    accept(level, v, 1)
    check(v.phases.joined().allSatisfy { $0.patientsWeight == 72.5 && $0.radionuclideTotalDose == 37.5e6 && $0.suvConverted && $0.suvEdited },
          "\(weight) kg and \(dose) MBq are \(v.phases[0][0].patientsWeight) and \(v.phases[0][0].radionuclideTotalDose)")
    check(v.horos_suvForm?.cell(at: 1)?.stringValue == "37.500", "the dose is shown as \(v.horos_suvForm?.cell(at: 1)?.stringValue ?? "")")
}
for row in [0, 1] {
    for text in ["1.250,5", "abc", ""] {
        let v = viewer(), level = ViewerWindowLevel(v, preferences)
        level.openSUVSheet()
        v.horos_suvForm?.cell(at: row)?.stringValue = text
        level.endSUVSheet(1)
        check(HorosAlertPanel.messages == ["These values (weight and dose) are not correct."] && v.phases.joined().allSatisfy { !$0.suvConverted && !$0.suvEdited },
              "row \(row): \(text.debugDescription) is taken: \(HorosAlertPanel.messages)")
        HorosAlertPanel.messages = []
    }
}
do {
    let v = viewer(), level = ViewerWindowLevel(v, preferences)
    level.openSUVSheet(); accept(level, v, 1)
    check(v.phases.joined().allSatisfy { $0.suvConverted && !$0.suvEdited }, "the sheet accepted as it opened marks the parameters as edited")
}
print(failures == 0 ? "PASS: one SUV in every bed, displayed, converted, reverted, edited and derived" : "\(failures) failure(s)")
exit(failures == 0 ? 0 : 1)
'''

program = PROGRAM
for name, text in (('STORAGE\n', storage), ('PROPERTIES\n', properties), ('PLACED\n', placed.group(0) if placed else ''), ('ADOPTED\n', adopted),
                   ('DROPPED\n', dropped), ('COPIED\n', copied), ('SETTLE', settle), ('SHEET\n', sheet)):
    program = program.replace(name, text, 1)

with tempfile.TemporaryDirectory(prefix='horos-suv-reference-') as tmp:
    folder = Path(tmp)
    target = ['-target', 'arm64-apple-macos15.0']
    flags = []
    for module in ('IsiXDICOMFile', 'IsiXImaging', 'IsiXPreferences'):
        flags += [flag for flag in isix_modules.module_flags(module, folder / 'modules', target) if flag not in flags]
    (folder / 'main.swift').write_text(program)
    (folder / 'DCMPix+SUV.swift').write_text(suv)
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-suppress-warnings', *target, str(folder / 'main.swift'), str(folder / 'DCMPix+SUV.swift'),
                            *(str(ROOT / 'Horos/Sources' / name) for name in ('HorosModernControls.swift', 'PreferenceWorkGuards.swift', 'TypedNumber.swift')), *flags, '-framework', 'AppKit', '-o', str(folder / 'check')],
                           capture_output=True, text=True)
    if built.returncode:
        sys.stderr.write(built.stderr[-6000:])
        sys.exit('FAIL: the SUV of the slices and of the viewer does not compile over the stand-ins')
    # The numbers typed in the sheet are read in the user's region.
    sys.exit(max(subprocess.run([str(folder / 'check'), '-AppleLocale', region, '-AppleICUNumberSymbols', '{}'], timeout=60).returncode for region in ('en_US', 'pt_BR', 'de_DE')))
