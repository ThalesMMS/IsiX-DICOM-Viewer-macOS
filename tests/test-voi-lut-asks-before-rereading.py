#!/usr/bin/env python3
"""Use VOI LUT asks before it reads again a series the user changed in memory.

The command reads the images again from their files, and a manual calibration,
a corrected SUV, a filter or an edited pixel went without a word. Compiled here
over stand-ins of the viewer and of its images: the command
(ViewerController+Presentation.swift), what it may lose (ViewerRereadLoss.swift)
and the positions typed for the stack (ViewerStackArrangement.swift). Checked:

- with nothing to lose the preference turns over and the series is applied
  without a question: images as read, one converted to SUV with the values of
  its file, and a series made by post processing, which is not read again;
- each change alone, in any time point, asks; Cancel leaves the preference and
  the series, Continue does what the command did;
- the slices a change of plane made of the files, which are read again, ask too;
- once the series was read again, positions typed before are not asked about,
  and Revert Series forgets them.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
sources = root / 'Horos/Sources'


def text(name):
    return (sources / f'{name}.swift').read_text(encoding='utf-8')


def part(source, start, end):
    at = source.index(start)
    return source[at:source.index(end, at) + len(end)]


presentation, arrangement, navigation = map(text, ('ViewerController+Presentation', 'ViewerStackArrangement', 'ViewerController+StudyNavigation'))
command = part(presentation, '    @objc(useVOILUT:)\n', '\n    }\n').replace('    @objc(useVOILUT:)\n', '')
rules = arrangement[arrangement.index('    private enum Rule {'):arrangement.index('    /// A new launch can be refused before')]
revert = part(navigation, '    func revert() -> Bool {', '\n    }\n')
if not (revert.index('pix.revert()') < revert.index('ViewerStackArrangement(viewer: viewer).forgetManualPositions()')):
    sys.exit('FAIL: Revert Series keeps the positions typed for slices it reads again')

program = r'''
import Foundation
import ObjectiveC

enum ImageScaleSource { case unknown, detector, manual }
final class DCMPix {
    var hasEditedPixels = false, measurementScaleSource = ImageScaleSource.detector, movedInPanel = SIMD3<Double>()
    var suvConverted = false, suvEdited = false, acquisitionTimeIsGiven = false, injectionTimeIsGiven = false
}
@MainActor enum HorosAlertPanel {
    static let defaultResponse = 1
    static var questions = 0, answer = 1
    static func run(title: String, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        questions += 1
        return answer
    }
}
enum ViewerPreferences { static let useVOILUT = "UseVOILUT" }
@MainActor final class Preferences {
    var on = false
    subscript(key: String) -> Bool { on }
    func set(_ value: Bool, for key: String) { on = value }
}
@MainActor final class Graph { let preferences = Preferences() }
final class Geometry { weak var planeChangedSeries: AnyObject? }
@MainActor struct ViewerStackArrangement {
    unowned let viewer: ViewerController
RULES
}
@MainActor final class ViewerController {
    let times: [NSMutableArray], sessionGraph = Graph(), geometryState = Geometry()
    var horos_postprocessed = false, applied = 0
    init(_ times: [[DCMPix]]) { self.times = times.map { NSMutableArray(array: $0) } }
    var horos_movieCount: Int { times.count }
    func horos_pixList(at index: Int) -> NSMutableArray? { times[index] }
    func horos_pixArray(_ index: Int) -> [DCMPix] { times[index] as? [DCMPix] ?? [] }
    @objc func applyLUT(_ sender: Any!) { applied += 1 }
    func perform(_ selector: Selector, with argument: Any?, afterDelay delay: TimeInterval) { applyLUT(argument) }
COMMAND
}

@main @MainActor struct Test {
    static var failed = false
    static func check(_ condition: Bool, _ message: String) {
        if !condition { failed = true; print("FAIL:", message) }
    }
    static func series() -> ViewerController { ViewerController((0..<2).map { _ in (0..<3).map { _ in DCMPix() } }) }
    /// Runs the command and says how often it asked, and whether it was done.
    static func use(_ viewer: ViewerController, answer: Int = 1) -> (asked: Int, done: Bool) {
        (HorosAlertPanel.questions, HorosAlertPanel.answer, viewer.applied) = (0, answer, 0)
        let before = viewer.sessionGraph.preferences.on
        viewer.useVOILUT(nil)
        let turned = viewer.sessionGraph.preferences.on != before
        check(turned == (viewer.applied == 1), "the preference and the series do not go together")
        return (HorosAlertPanel.questions, turned)
    }
    static func main() {
        check(use(series()) == (0, true), "a series as read is asked about")
        let uptake = series()
        uptake.horos_pixArray(0)[0].suvConverted = true
        check(use(uptake) == (0, true), "a conversion to SUV with the values of the file is asked about")

        let changes: [(String, (DCMPix) -> Void)] = [
            ("a manual calibration", { $0.measurementScaleSource = .manual }), ("an edited pixel or a filter", { $0.hasEditedPixels = true }),
            ("a corrected SUV", { $0.suvEdited = true }), ("an acquisition time", { $0.acquisitionTimeIsGiven = true }),
            ("an injection time", { $0.injectionTimeIsGiven = true }), ("a moved image", { $0.movedInPanel.y = 3 })]
        for (name, change) in changes {
            let viewer = series()
            change(viewer.horos_pixArray(1)[2])
            check(use(viewer, answer: 0) == (1, false), "\(name): Cancel changes something, or nothing was asked")
            check(use(viewer) == (1, true), "\(name): Continue does not do what the command does")
        }

        let typed = series(), arrangement = ViewerStackArrangement(viewer: typed)
        arrangement.recordManualPositions()
        check(use(typed, answer: 0) == (1, false), "an interval typed by hand is not asked about")
        arrangement.forgetManualPositions()
        check(use(typed) == (0, true), "positions of slices read again are asked about")

        let made = series()
        made.horos_postprocessed = true
        made.horos_pixArray(0)[0].hasEditedPixels = true
        check(use(made) == (0, true), "a series that is not read again is asked about")
        made.geometryState.planeChangedSeries = made.horos_pixList(at: 0)
        check(use(made, answer: 0) == (1, false), "the files' slices in another plane are not asked about")
        if failed { exit(1) }
        print("PASS: Use VOI LUT asks when it loses what the user made of the images, and Cancel changes nothing")
    }
}
'''.replace('RULES', rules).replace('COMMAND', command)

with tempfile.TemporaryDirectory(prefix='voi-lut-asks-') as folder:
    folder = Path(folder)
    (folder / 'Test.swift').write_text(program)
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-parse-as-library', str(folder / 'Test.swift'),
                    str(sources / 'ViewerRereadLoss.swift'), '-o', str(folder / 'test')], check=True)
    sys.exit(subprocess.run([str(folder / 'test')]).returncode)
