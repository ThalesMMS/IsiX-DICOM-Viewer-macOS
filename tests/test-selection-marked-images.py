#!/usr/bin/env python3
"""The images with ROIs and the key images of the selection, by the index of the ROI reports.

For each image selected, every ROI report of its study was looked through: with
ROIs on hundreds of slices, each click on the study in the list, and each
opening of its menu, stopped the window for up to seconds. The queries of
SelectionMarkedImages.swift, StudyROIReports (DicomStudy+ROIReports.swift) and
ROIReportIndex (IsiXDatabase) are compiled here as they stand, with stand-ins of
the rows and of the browser's cache. It is checked, against the former search
written out in the test, that:

- the lists have the same images in the same order, for a study without ROIs,
  with ROIs, with key images, with an emptied report, with two reports of one
  image, with frames of one file, with a report without a comment and with a
  file of the former ROIs folder, in a selection that mixes two studies;
- the button and the menu commands are enabled when the list is not empty;
- each report is looked at once per study, and to know whether there are ROIs
  their files are read only up to the first that holds one;
- with 2,000 images and 400 reports the search takes less than 50 ms.

`<file>` as an optional argument reads SelectionMarkedImages.swift from there.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
marked = Path(sys.argv[1] if len(sys.argv) > 1 else ROOT / 'Horos/Sources/SelectionMarkedImages.swift').read_text(encoding='utf-8')
reports = (ROOT / 'Horos/Sources/DicomStudy+ROIReports.swift').read_text(encoding='utf-8')


def between(text, start, end):
    first = text.index(start)
    return text[first:text.index(end, first)]


queries = between(marked, '    /// Whether every image is of the series of the last one.', '    // MARK: - Opening them\n')
index = between(reports, 'struct StudyROIReports {', '\n}\n') + '\n}\n'
name = between(reports, '    @nonobjc static func roiReportName(', '\n    }\n') + '\n    }\n'

PROGRAM = r'''
import Foundation

@MainActor var commentReads = 0, fileReads = 0
enum HorosObjCException { static func caught(_ body: () -> Void) -> NSException? { body(); return nil } }
enum BrowserObjC { static func log(_ exception: NSException, stack: Bool = false, _ function: String) {} }

final class DicomSeries: NSObject {
    let study: DicomStudy?
    var images: Set<AnyHashable>! = []
    init(_ study: DicomStudy?) { self.study = study }
}
final class DicomImage: NSObject {
    let uid: String?, frameID: NSNumber?, series: DicomSeries!, isKey: Bool
    let filed: String?, date: Date?, scale: NSNumber!
    /// The number of ROIs in the file of a report, and the file.
    let rois: Int, path: String?
    /// The file of the former ROIs folder of an image.
    var formerPath: String?
    init(_ uid: String?, frame: Int = 0, key: Bool = false, in series: DicomSeries) {
        (self.uid, frameID, self.series, isKey, filed, date, scale, rois, path) = (uid, NSNumber(value: frame), series, key, nil, nil, nil, 0, nil)
    }
    init(report name: String?, rois: Int, scale: NSNumber?, date: Int, in series: DicomSeries) {
        (uid, frameID, self.series, isKey, filed, self.scale, self.rois) = (nil, nil, series, false, name, scale, rois)
        self.date = Date(timeIntervalSinceReferenceDate: Double(date))
        path = "\(rois) in \(UUID().uuidString)"
        super.init()
        series.images.insert(self)
    }
    var comment: String! { MainActor.assumeIsolated { commentReads += 1 }; return filed }
    func sopInstanceUID() -> String! { uid }
    func isKeyImage() -> NSNumber! { NSNumber(value: isKey) }
}
final class DicomStudy: NSObject {
    private(set) lazy var reports = DicomSeries(self)
    func roiSRSeries() -> DicomSeries! { reports }
    /// As the application's: the latest of the reports filed for the image.
    func roiReport(of image: DicomImage?, among reports: [Any]?, readsFile: Bool = true) -> DicomImage? {
        let name = Self.roiReportName(of: image)
        return (reports ?? Array(self.reports.images)).compactMap { $0 as? DicomImage }.filter { $0.filed == name }.max { $0.date! < $1.date! }
    }
    func roiPath(forImage image: DicomImage!, inArray reports: NSArray!) -> String! {
        roiReport(of: image, among: reports as? [Any])?.path ?? image.formerPath
    }
//NAME
}
enum SRAnnotation {
    static func roi(fromDICOM path: String?) -> Data? { MainActor.assumeIsolated { fileReads += 1 }; return path.map { Data($0.utf8) } }
}
enum RestrictedUnarchiver {
    static func unarchiveROIs(with data: Data?) -> NSArray? {
        data.flatMap { Int(String(decoding: $0, as: UTF8.self).prefix { $0 != " " }) }.map { NSArray(array: Array(repeating: 0, count: $0)) }
    }
}
@MainActor final class Browser {
    var selection: [NSObject] = []
    var horos_ROIsAndKeyImagesCache: [DicomImage]?, horos_ROIsImagesCache: [DicomImage]?, horos_KeyImagesCache: [DicomImage]?
    var horos_lastROIsAndKeyImagesSelectedFiles: [NSObject]?, horos_lastROIsImagesSelectedFiles: [NSObject]?, horos_lastKeyImagesSelectedFiles: [NSObject]?
    var horos_ROIsAndKeyImagesCacheSameSeries = false, horos_ROIsImagesCacheSameSeries = false
}

//INDEX

@MainActor final class SelectionMarkedImages {
    let browser = Browser()
    private func selectedImages(for sender: Any?) -> [NSObject] { browser.selection }
//QUERIES
}

@MainActor func run() {
    var failures = 0
    func check(_ condition: Bool, _ message: String, line: Int = #line) { if !condition { failures += 1; print("FAIL: \(message) (line \(line))") } }

    /// The search as it was: every report of the study, for each image.
    func former(_ selection: [NSObject], filesRead: Bool) -> [DicomImage] {
        selection.compactMap { $0 as? DicomImage }.filter { image in
            guard filesRead else {
                if let report = image.series.study?.roiReport(of: image, among: nil) { if report.scale == nil || report.scale.int32Value > 0 { return true } }
                return image.isKey
            }
            guard let path = image.series.study?.roiPath(forImage: image, inArray: nil) else { return false }
            return Int(path.prefix { $0 != " " })! > 0
        }
    }
    func compare(_ what: String, _ selection: [NSObject]) {
        // The question first, and the list first: each may leave its answer in the cache of the other.
        for asksFirst in [true, false] {
            let marked = SelectionMarkedImages()
            marked.browser.selection = selection
            let both = former(selection, filesRead: false), rois = former(selection, filesRead: true), keys = selection.compactMap { $0 as? DicomImage }.filter(\.isKey)
            func questions() {
                check(marked.hasROIsOrKeyImages(nil) == !both.isEmpty, "\(what): whether there are ROIs or key images")
                check(marked.hasROIImages(nil) == !rois.isEmpty, "\(what): whether there are ROIs")
                check(marked.hasKeyImages(nil) == !keys.isEmpty, "\(what): whether there are key images")
            }
            if asksFirst { questions() }
            let foundBoth = marked.roisAndKeyImages(nil), foundROIs = marked.roiImages(nil)
            check(foundBoth.images == both && foundROIs.images == rois && marked.keyImages(nil) == keys, "\(what): the lists")
            check(foundBoth.sameSeries == (selection.isEmpty ? false : Set(both.map { $0.series }).count < 2), "\(what): one series")
            questions()
        }
    }

    let study = DicomStudy(), series = DicomSeries(study), second = DicomSeries(study)
    let plain = (0..<3).map { DicomImage("1.\($0)", in: series) }
    compare("nothing selected", [])
    compare("no ROI", plain)
    compare("a key image", plain + [DicomImage("1.9", key: true, in: second)])
    func report(_ name: String?, _ rois: Int, scale: NSNumber? = nil, date: Int = 0) { _ = DicomImage(report: name, rois: rois, scale: scale, date: date, in: study.reports) }
    report("1.1-0", 0, scale: 0)
    compare("an emptied report", plain)
    report("1.1-0", 2, scale: 2, date: 5)
    compare("two reports of one image", plain)
    report("2.0-3", 1, scale: 1); report(nil, 1, scale: 1); report("7.7-0", 1, scale: 1)
    let frames = (0..<5).map { DicomImage("2.0", frame: $0, in: second) }, old = DicomImage("1.8", in: second)
    old.formerPath = "3 in the former folder"
    let elsewhere = DicomStudy(), other = DicomSeries(elsewhere), others = (0..<3).map { DicomImage("1.\($0)", in: other) }
    _ = DicomImage(report: "1.0-0", rois: 1, scale: 1, date: 0, in: elsewhere.reports)
    compare("frames, a former file, an image without a UID", plain + frames + [old, DicomImage(nil, in: second)])
    compare("two studies, mixed", [others[0], plain[0], others[1], plain[1], NSObject(), others[2], frames[3]])

    // 2,000 images, ROIs on the last 400.
    let large = DicomStudy(), slices = DicomSeries(large)
    let images = (0..<2000).map { DicomImage("1.2.840.113619.2.55.3.604688119.971.\($0)", in: slices) }
    for slice in 1600..<2000 { _ = DicomImage(report: "\(images[slice].uid!)-0", rois: 1, scale: 1, date: 0, in: large.reports) }
    let marked = SelectionMarkedImages()
    marked.browser.selection = images
    (commentReads, fileReads) = (0, 0)
    let elapsed = ContinuousClock().measure { check(marked.roisAndKeyImages(nil).images == Array(images[1600...]), "the images of the large study") }
    check(commentReads == 400, "each report is looked at \(commentReads) times for 400")
    check(elapsed < .milliseconds(50), "the search took \(elapsed)")
    (commentReads, fileReads) = (0, 0)
    check(marked.hasROIImages(nil) && commentReads == 400 && fileReads == 1, "to know whether there are ROIs, \(fileReads) files were read")
    check(marked.roiImages(nil).images.count == 400, "the list after the question")
    if failures == 0 { print("ok \(elapsed)") }
    exit(failures == 0 ? 0 : 1)
}
@main struct Main { @MainActor static func main() { run() } }
'''

with tempfile.TemporaryDirectory(prefix='horos-marked-images-') as directory:
    work = Path(directory)
    (work / 'main.swift').write_text(PROGRAM.replace('//NAME', name).replace('//INDEX', index).replace('//QUERIES', queries), encoding='utf-8')
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-O', '-parse-as-library', '-suppress-warnings', '-module-cache-path', str(work / 'cache'),
                            str(work / 'main.swift'), str(ROOT / 'Modules/IsiXDatabase/Sources/ROIReportIndex.swift'), '-o', str(work / 'check')],
                           capture_output=True, text=True, timeout=300)
    if built.returncode:
        sys.exit('FAIL: the queries do not compile with their stand-ins\n' + built.stderr[-3500:])
    run = subprocess.run([str(work / 'check')], capture_output=True, text=True, timeout=60)
    if run.returncode or not run.stdout.startswith('ok'):
        sys.exit((run.stdout + run.stderr).strip()[-3000:] or f'FAIL: ended with {run.returncode}')
print('PASS: the images with ROIs and the key images are those found before, each report looked at once per study')
