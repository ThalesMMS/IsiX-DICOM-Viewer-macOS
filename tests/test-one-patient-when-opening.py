#!/usr/bin/env python3
"""With one patient at a time on screen, what one command opens stays together.

"Only display images of the same patient" closes the viewers of other patients
in two places: a viewer whose series changes closes the others
(ViewerSeriesLoad), and a command that opens new viewers closes those that were
on screen before it, but none of what it opens (ViewerOpener). A new viewer is
given its series by the same -changeImageData:::: as one that changes, from its
initializer: when that closed the others too, the second of two studies of
different patients opened together closed the first one.

The two methods and the command are compiled as they are, with stand-ins for
the viewers and the database, and driven as the study list drives them.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
sources = root / 'Horos/Sources'
opener = (sources / 'ViewerOpener+Navigation.swift').read_text(encoding='utf-8')
load = (sources / 'ViewerSeriesLoad.swift').read_text(encoding='utf-8')
rules = (root / 'Modules/IsiXImaging/Sources/ViewerSeriesList/SeriesLoadRules.swift').read_text(encoding='utf-8')


def part(text, start, end):
    at = text.index(start)
    return text[at:text.index(end, at)]


# Who says that a viewer is new: its initializer, down to where the others close.
lifecycle = (sources / 'ViewerController+Lifecycle.swift').read_text(encoding='utf-8')
assert 'changeImageData(f, (d?.count ?? 0) == 0 ? nil : d, v, true)' in lifecycle, 'the initializer does not say that the viewer is new'
assert re.search(r'replace\(given, [^)]*newViewerWindow: newViewerWindow,', load), 'the change of series does not hand on that the viewer is new'
assert 'closeViewersOfOtherPatients(newViewerWindow: newViewerWindow)' in part(load, '    private func replace(', '\n    }\n'), \
    'the change of series does not say whether the viewer is new when the others close'
# The openings outside the study list that show what the user chose are commands too.
for name in ('QueryController+Retrieve.swift', 'SelectionMarkedImages.swift'):
    assert 'viewerOpener.asOneCommand {' in (sources / name).read_text(encoding='utf-8'), f'{name}: no command, so nothing closes'

program = r'''
import Foundation

final class DicomStudy { let patientUID, patientID: String?
    init(_ patient: String) { (patientUID, patientID) = (patient + "-1970", patient) } }
final class DicomSeries { let study: DicomStudy?; init(_ study: DicomStudy) { self.study = study } }
final class DicomImage { let series: DicomSeries?; init(_ series: DicomSeries) { self.series = series } }
final class DCMTKStudyQueryNode {
    func patientUID() -> String? { nil }
    func patientID() -> String? { nil }
    func studyInstanceUID() -> String? { nil }
}
enum HorosObjCException { static func caught(_ work: () -> Void) -> NSException? { work(); return nil } }
enum ViewerPreferences { static let onlyDisplayImagesOfSamePatient = "onlyDisplayImagesOfSamePatient" }
struct Preferences { var on = true; subscript(_ key: String) -> Bool { on } }
@MainActor var preferences = Preferences()

/// The ROIs drawn on images that no file has: whether they may go is the user's answer.
@MainActor enum ViewerUnstoredROIs { static var allows = true; static func allowsLeaving(_ viewers: [ViewerController]) -> Bool { allows } }
@MainActor final class Registry { var displayedViewers: [ViewerController] = [] }
struct Graph { let viewerRegistry: Registry; var registry: Registry { viewerRegistry } }
@MainActor let graph = Graph(viewerRegistry: Registry())

@MainActor final class Window { weak var viewer: ViewerController?
    func close() { graph.registry.displayedViewers.removeAll { $0 === viewer } } }

@MainActor final class ViewerController: NSObject {
    private var images: NSArray
    let window: Window? = Window()
    func fileList() -> NSArray? { images }
    init(_ study: DicomStudy) {
        images = [DicomImage(DicomSeries(study))]
        super.init()
        window?.viewer = self
        graph.registry.displayedViewers.append(self)
        ViewerSeriesLoad(viewer: self).closeViewersOfOtherPatients(newViewerWindow: true)
    }
    func change(to study: DicomStudy) {
        images = [DicomImage(DicomSeries(study))]
        ViewerSeriesLoad(viewer: self).closeViewersOfOtherPatients(newViewerWindow: false)
    }
}

@MainActor struct ViewerSeriesLoad {
    let viewer: ViewerController
    func firstImage() -> DicomImage? { viewer.fileList()?.firstObject as? DicomImage }
%(load)s
}

%(rules)s
}

@MainActor final class ViewerOpener {
    let processGraph = graph
    var command: OpeningCommand?
%(opener)s

    /// Each study opens, and its opening ends, inside the command (-openStudies).
    func openStudies(_ studies: [DicomStudy]) {
        asOneCommand(choosing: studies) {
            for study in studies { _ = ViewerController(study); closeViewersOfOtherPatients() }
        }
    }
}

%(command)s

@MainActor func shown() -> String {
    graph.registry.displayedViewers.map { (($0.fileList()?.firstObject as? DicomImage)?.series?.study?.patientID) ?? "?" }.joined()
}
@MainActor func check(_ expected: String, _ what: String) {
    if shown() != expected { print("FAIL: \(what): \(shown()), not \(expected)"); exit(1) }
}

@main struct Check {
    @MainActor static func main() {
        let a = DicomStudy("A"), b = DicomStudy("B"), c = DicomStudy("C")
        let opener = ViewerOpener()
        opener.openStudies([b, c])
        check("BC", "two patients chosen together, from an empty screen")
        opener.openStudies([a])
        check("A", "another patient alone")
        opener.openStudies([b, c])
        check("BC", "two patients chosen together, with a third on screen")
        opener.openStudies([b])
        check("BB", "one of the two patients again")
        ViewerUnstoredROIs.allows = false
        opener.openStudies([a])
        check("BBA", "the viewers of another patient stay when the user keeps the ROIs drawn on them")
        ViewerUnstoredROIs.allows = true
        opener.openStudies([b])
        check("BBB", "and close when the user does not")
        graph.registry.displayedViewers.removeLast()
        opener.asOneCommand {}
        check("BB", "an opening that failed")
        _ = ViewerController(a)
        check("BBA", "a viewer that no command opened, as a plugin opens it")
        graph.registry.displayedViewers[2].change(to: c)
        check("C", "a viewer that changed to another patient")
        preferences.on = false
        opener.openStudies([a, b])
        graph.registry.displayedViewers[0].change(to: a)
        check("AAB", "the preference off")
        print("PASS: one command keeps the patients it opens, and closes those that were there")
    }
}
'''
methods = part(opener, '    func asOneCommand(', '    /// The command that opens the study `item`') \
    + part(opener, '    func closeViewersOfOtherPatients(than', '    // MARK: - Several lines together')
source = program % {
    'load': part(load, '    private func closeViewersOfOtherPatients(', '\n    }\n').replace('private func', 'func') + '\n    }',
    'rules': 'enum SeriesLoadRules {\n' + part(rules, '    /// A patient as the database identifies one', '    // MARK: - Tables a series opens with').replace('public ', ''),
    'opener': methods,
    'command': opener[opener.index('/// A command of the database window that opens images.'):],
}
with tempfile.TemporaryDirectory() as folder:
    main, tool = Path(folder) / 'main.swift', Path(folder) / 'check'
    main = main.with_name('Check.swift')
    main.write_text(source, encoding='utf-8')
    subprocess.run(['xcrun', 'swiftc', '-parse-as-library', '-swift-version', '6', '-suppress-warnings', '-module-cache-path', str(Path(folder) / 'modules'),
                    str(main), '-o', str(tool)], check=True)
    sys.exit(subprocess.run([str(tool)]).returncode)
