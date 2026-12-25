#!/usr/bin/env python3
"""The ROI Info panel shows or hides the label of a ROI.

"Show label" is a check box of ROI.xib bound to the ROI's own
`displayTextualData`: unchecked, the name and the measurements are no longer
written beside the ROI, which stays drawn and selectable. With "All with same
name" checked the choice goes to the ROIs of that name. The property is what
the ROI archive already saves, so the choice lasts.

An angle used to write that property at every draw: true with its three
points, false before. The choice of the panel would not have held for it. The
rule now lives in the reading (`isTextualDataDisplayed`), and drawing a ROI
writes nothing to the property.

What is checked:

- every copy of ROI.xib has the check box, wired to the outlet and the action
  of ROIWindow, with the title the language's catalog gives it; the languages
  that have no copy of the nib have the title in their catalog;
- -setLabelShown: of ROIWindow.swift, compiled with xcrun swiftc into a
  stand-in ROIWindow beside stand-in ROI and ViewerController: the ROI alone,
  then the ROIs of its name, each with its change notification, and one undo
  step for each click;
- -setROI:: shows the ROI's state in the check box;
- `isAngleIncomplete` and `isTextualDataDisplayed` of ROI+Label.swift,
  compiled into a stand-in ROI: an angle of two points has no label and keeps
  its property; with three points the property decides;
- ROI+Drawing.swift and ROI+Label.swift do not assign the property.

`<git revision>` as an optional argument reads that revision's sources, the
negative control.
"""
from pathlib import Path
import json
import re
import shutil
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tests'))
import isix_modules  # noqa: E402
revision = sys.argv[1] if len(sys.argv) > 1 else None
resources = 'Horos/Resources'
NIB_LANGUAGES = ['en', 'ar', 'de', 'fr', 'hi', 'ko', 'pt-BR', 'ru', 'zh-Hans']
CATALOG_LANGUAGES = ['ar', 'de', 'es', 'fr', 'hi', 'it-IT', 'ja-JP', 'ko', 'pt-BR', 'ru', 'zh-Hans']
TITLE = 'Show label'
failures = []


def data(path):
    if revision:
        return subprocess.check_output(['git', '-C', str(root), 'show', f'{revision}:{path}'])
    return (root / path).read_bytes()


def read(path):
    return data(path).decode('utf-8')


def catalog(language):
    with tempfile.NamedTemporaryFile(suffix='.strings') as copy:
        copy.write(data(f'{resources}/{language}.lproj/Localizable.strings'))
        copy.flush()
        return json.loads(subprocess.check_output(['plutil', '-convert', 'json', '-o', '-', copy.name]))


def member(source, signature, end='\n    }\n'):
    start = source.find(signature)
    if start < 0:
        return None
    return source[start:source.index(end, start) + len(end)]


# The nib copies and the catalogs.
catalogs = {language: catalog(language) for language in CATALOG_LANGUAGES}
for language in CATALOG_LANGUAGES:
    if not catalogs[language].get(TITLE):
        failures.append(f'{language}: the catalog has no "{TITLE}"')
found = sorted(path.parent.name[:-len('.lproj')] for path in (root / resources).glob('*.lproj/ROI.xib'))
if not revision and found != sorted(NIB_LANGUAGES):
    failures.append(f'the copies of ROI.xib are {found}; this test lists {sorted(NIB_LANGUAGES)}')
for language in NIB_LANGUAGES:
    tree = ET.fromstring(read(f'{resources}/{language}.lproj/ROI.xib'))
    owner = tree.find(".//customObject[@id='-2']")
    outlet = owner.find("./connections/outlet[@property='showLabelButton']")
    if outlet is None:
        failures.append(f'{language}: ROI.xib has no showLabelButton outlet')
        continue
    button = tree.find(f".//button[@id='{outlet.get('destination')}']")
    cell = button.find('./buttonCell') if button is not None else None
    action = button.find('./connections/action') if button is not None else None
    if cell is None or cell.get('type') != 'check':
        failures.append(f'{language}: the showLabelButton outlet is not a check box')
        continue
    if action is None or action.get('selector') != 'setLabelShown:' or action.get('target') != '-2':
        failures.append(f'{language}: the check box does not send -setLabelShown: to the File\'s Owner')
    if cell.get('state') != 'on':
        failures.append(f'{language}: the check box is not on in the nib, as a new ROI has its label')
    expected = TITLE if language == 'en' else catalogs[language].get(TITLE)
    if cell.get('title') != expected:
        failures.append(f'{language}: the check box reads {cell.get("title")!r}, not {expected!r}')
    panel = tree.find(".//window[@id='637']/view")
    if button not in list(panel.find('./subviews')):
        failures.append(f'{language}: the check box is not in the ROI Info panel')

# Drawing and labelling a ROI leave the property alone.
assignment = re.compile(r'\b_?displayTextualData\s*=(?!=)')
for path in ('Horos/Sources/ROI+Drawing.swift', 'Horos/Sources/ROI+Label.swift'):
    lines = [line.strip() for line in read(path).splitlines()
             if assignment.search(line) and not line.lstrip().startswith('//')]
    if lines:
        failures.append(f'{path} writes displayTextualData: {lines}')

window_source = read('Horos/Sources/ROIWindow.swift')
label_source = read('Horos/Sources/ROI+Label.swift')
set_label = member(window_source, '    @IBAction @objc(setLabelShown:)')
set_axes = member(window_source, '    @objc private func setAxesShown(')
structure = member(window_source, '    private func updateStructure(')
set_roi = member(window_source, '    @objc(setROI::)')
incomplete = member(label_source, '    var isAngleIncomplete: Bool {')
displayed = member(label_source, '    @objc public var isTextualDataDisplayed: Bool {')
if set_label is None:
    failures.append('ROIWindow.swift has no -setLabelShown:')
if not set_axes or not structure or 'updateAxesButton()' not in (set_roi or ''):
    failures.append('ROIWindow.swift does not offer the diameter toggle for automatic brushes')
if set_roi is None or not re.search(r'showLabelButton\?\.state = \(roi\?\.displayTextualData \?\? true\) \? \.on : \.off', set_roi):
    failures.append('-setROI:: does not show the ROI\'s displayTextualData in the check box')
if '@IBOutlet var showLabelButton: NSButton!' not in window_source:
    failures.append('ROIWindow.swift has no showLabelButton outlet')
if incomplete is None or displayed is None:
    failures.append('ROI+Label.swift has no isAngleIncomplete or no isTextualDataDisplayed')

if failures:
    for failure in failures:
        print('FAIL:', failure)
    sys.exit(1)

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(2)

swift = r'''import AppKit
import IsiXROI

extension NSNotification.Name {
    static let OsirixROIChange = NSNotification.Name("OsirixROIChangeNotification")
}

private func objcEqualStrings(_ a: String?, _ b: String?) -> Bool {
    guard let a = a, let b = b else { return false }
    return (a as NSString).isEqual(to: b)
}

enum ROIEventEmitter {
    static func changed(_ roi: ROI) {
        NotificationCenter.default.post(name: .OsirixROIChange, object: roi)
    }
}

enum ToolMode { case tMesure, tAngle, tOPolygon, tCPolygon, tPencil, tPlain }
let ROI_sleep = 0, ROI_drawing = 1, ROI_selected = 2, ROI_selectedModify = 3

final class ROI: NSObject {
    struct Settings { var textIfSelected = false }
    static var settings = Settings()

    @objc var name: String?
    var structureLink: ROIStructureLink?
    var _displayTextualData = true
    var _hidden = false
    var _displayCalciumScoring = false
    var _mouseOverROI = false
    var _type = ToolMode.tMesure
    var _points = NSMutableArray()
    var mode = ROI_sleep
    var displayTextualData: Bool {
        get { _displayTextualData }
        set { _displayTextualData = newValue }
    }

    init(_ name: String, _ type: ToolMode = .tMesure, points: Int = 2) {
        self.name = name
        _type = type
        for _ in 0..<points { _points.add(NSObject()) }
    }

%s

%s
}

final class ViewerController: NSObject {
    let horos_curMovieIndex = 0
    func needsDisplayUpdate() {}
    let rois = NSMutableArray(array: [
        NSMutableArray(array: [ROI("A"), ROI("B"), ROI("A", .tAngle, points: 3)]),
        NSMutableArray(array: [ROI("A")]),
        NSMutableArray(array: [ROI("C"), ROI("A"), ROI("B")]),
    ])
    func roiList() -> NSMutableArray? { rois }
    var all: [ROI] { (rois as! [NSMutableArray]).flatMap { $0 as! [ROI] } }
}

struct ViewerROISlices {
    let all: [[ROI]]
    init?(_ viewer: ViewerController, movie: Int) { all = viewer.rois as! [[ROI]] }
}

/// The undo steps of the window, counted.
final class ROIEditSteps {
    var recorded = 0
    func record(_ rois: [ROI], in viewer: ViewerController?) { recorded += 1 }
}

final class ROIWindow: NSObject {
    private var roi: ROI?
    let undoSteps = ROIEditSteps()
    private var curController: ViewerController?
    var same = false

    init(roi: ROI, controller: ViewerController) {
        self.roi = roi
        curController = controller
    }

    func allWithSameName() -> Bool { same }
    /// No name is being typed here.
    func shareName() {}

    func showAxes(_ box: NSButton) { setAxesShown(box) }

%s
%s
%s
}

func check(_ condition: Bool, _ what: String) {
    if !condition {
        print("FAIL: \(what)")
        exit(1)
    }
}

// The angle: no label before its third point, and the property is its own.
do {
    let angle = ROI("Angle", .tAngle, points: 2)
    check(angle.isAngleIncomplete && !angle.isTextualDataDisplayed, "an angle of two points shows a label")
    check(angle.displayTextualData, "an angle of two points lost its displayTextualData")
    angle._points.add(NSObject())
    check(!angle.isAngleIncomplete && angle.isTextualDataDisplayed, "a complete angle shows no label")
    angle.displayTextualData = false
    check(!angle.isTextualDataDisplayed && !angle.displayTextualData, "a complete angle shows the label that was switched off")
    let length = ROI("Length")
    check(!length.isAngleIncomplete && length.isTextualDataDisplayed, "a Length shows no label")
    length.displayTextualData = false
    check(!length.isTextualDataDisplayed, "a Length shows the label that was switched off")
    length.displayTextualData = true
    length._hidden = true
    check(!length.isTextualDataDisplayed, "a hidden ROI shows a label")
}

// The check box.
let viewer = ViewerController()
let all = viewer.all
let opened = all[0]
let window = ROIWindow(roi: opened, controller: viewer)
var changed: [ROI] = []
let observer = NotificationCenter.default.addObserver(forName: .OsirixROIChange, object: nil, queue: nil) { note in
    if let roi = note.object as? ROI { changed.append(roi) }
}
let box = NSButton(checkboxWithTitle: "Show label", target: nil, action: nil)

box.state = .off
window.setLabelShown(box)
check(!opened.displayTextualData, "the unchecked box left the label of the ROI")
check(all.dropFirst().allSatisfy { $0.displayTextualData }, "the unchecked box hid the label of another ROI")
check(changed.count == 1 && changed[0] === opened, "the ROI did not announce its change once")

box.state = .on
window.setLabelShown(box)
check(all.allSatisfy { $0.displayTextualData }, "the checked box did not bring the label back")

changed = []
window.same = true
box.state = .off
window.setLabelShown(box)
let hidden = all.filter { !$0.displayTextualData }.map { $0.name! }
check(hidden == ["A", "A", "A", "A"], "with All with same name the labels hidden are those of \(hidden)")
check(all.filter { $0.name != "A" }.allSatisfy { $0.displayTextualData }, "a ROI of another name lost its label")
check(changed.count == 4 && Set(changed.map { ObjectIdentifier($0) }).count == 4, "the ROIs of the name did not each announce their change")
check(!all[2].isTextualDataDisplayed, "the angle of that name still shows its label")

box.state = .on
window.setLabelShown(box)
check(all.allSatisfy { $0.displayTextualData } && all[2].isTextualDataDisplayed, "the labels of the name did not come back")

// A renamed plane is a different group. The two automatic volumes and
// a manual namesake keep independent choices.
opened.structureLink = ROIStructureLink()
all[3].structureLink = opened.structureLink
all[4].structureLink = opened.structureLink
all[5].structureLink = ROIStructureLink()
changed = []
window.same = false
window.showAxes(box)
check(changed == [opened, all[3]], "wrong planes updated by axes control")
check(all.filter { $0.structureLink?.showsAxes == true } == [opened, all[3]], "unexpected axes")
box.state = .off
window.setLabelShown(box)
check(all.filter { !$0.displayTextualData } == [opened, all[3]], "wrong automatic label group")
check(opened.structureLink?.showsAxes == true, "hiding the label hid the axes")
window.showAxes(box)
check(!opened.displayTextualData && all[3].structureLink?.showsAxes == false, "axes toggle changed the label")
check(window.undoSteps.recorded == 7, "7 clicks were \(window.undoSteps.recorded) undo steps")
NotificationCenter.default.removeObserver(observer)
print("the angle keeps its choice; the check box hides and shows the label of the ROI, and of the ROIs of its name")
''' % (incomplete, displayed, structure, set_axes, set_label)

with tempfile.TemporaryDirectory(prefix='horos-roi-label-') as tmp:
    p = Path(tmp)
    (p / 'main.swift').write_text(swift)
    compiled = subprocess.run(['xcrun', 'swiftc', *isix_modules.module_flags('IsiXROI', p / 'modules'),
                               str(p / 'main.swift'), '-o', str(p / 'probe')], capture_output=True, text=True)
    if compiled.returncode:
        print(compiled.stderr.strip()[-3000:])
        print('FAIL: the label members did not compile in the stand-ins')
        sys.exit(1)
    run = subprocess.run([str(p / 'probe')], capture_output=True, text=True, timeout=60)
    print((run.stdout + run.stderr).strip()[-2000:])
    if run.returncode:
        sys.exit(1)
print(f'ok: "{TITLE}" in {len(NIB_LANGUAGES)} copies of ROI.xib and {len(CATALOG_LANGUAGES)} catalogs; the ROI Info panel shows and hides the label')
