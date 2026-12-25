#!/usr/bin/env python3
"""The save buttons of the anonymization panel follow the fields it shows.

The buttons are bound to `formatsAreOk` of AnonymizationViewController. A field
with a value out of its format turns it off; it has to come back when that
field is removed or unchecked, since its value is not used any more, and to go
off again when the field is checked. A template applied over a wrong value
leaves the state of the template's own values.

The controller, the view of the fields and N2TextField are compiled as they are
and run over the English AnonymizationView nib; the pop-up of tags, the
dictionary of tags and the graph of the process are stand-ins. Preferences go
to a suite of the test's own, removed at the end.

`<git revision>` as an optional argument reads the controller from that
revision, the negative control.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import subprocess
import sys
import tempfile

from isix_modules import module_flags

root = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None
controller = 'Horos/Sources/AnonymizationViewController.swift'
conversion = (root / 'Horos/Sources/Anonymization.swift').read_text()
conversion = conversion[conversion.index('    private static let oldKeys:'):conversion.index('    @objc(tagsArrayFromStringsArray:)')]
equality = (root / 'Horos/Sources/Anonymization.swift').read_text()
equality = equality[equality.index('    @objc(tagsValues:isEqualTo:)'):]
equality = equality[:equality.index('\n    }\n') + 7]
if equality in conversion:
    equality = ''

MAIN = r'''
import AppKit
import IsiXDICOMFile
import IsiXPreferences

@objc(HorosDICOMDictionaries) final class DictionaryHost: NSObject {
    @objc static func tagDictionary() -> NSDictionary {
        ["0008,0020": ["Description": "StudyDate", "VR": "DA"],
         "0010,1030": ["Description": "PatientsWeight", "VR": "DS"],
         "0010,0020": ["Description": "PatientID", "VR": "LO"]]
    }
    @objc static func tagForNameDictionary() -> NSDictionary {
        ["StudyDate": "0008,0020", "PatientsWeight": "0010,1030", "PatientID": "0010,0020"]
    }
}

@objc(Anonymization) final class Anonymization: NSObject {
CONVERSION
EQUALITY
}

let suiteName = "horos-anonymization-formats-test-\(getpid())"
let suite = UserDefaults(suiteName: suiteName)!

// The graph of the process, of which the controller reads the preferences and the database window.
struct PreferencesSource {
    struct Browser { let window: NSWindow? = nil }
    struct BrowserWindow { let browser = Browser() }
    struct Graph { var browserWindow: BrowserWindow? { nil } }
    let processGraph = Graph()
    var preferences: UserDefaults { suite }
    static var process: PreferencesSource { PreferencesSource() }
}
enum WindowNibCatalog { static func read(_ objects: [Any], ofNibNamed name: String, owner: AnyObject) {} }
final class HorosObjCException: NSObject { static func perform(_ block: () -> Void) throws { block() } }
final class AnonymizationTagsPopUpButton: NSPopUpButton { var selectedAttributeTag: DICOMAttributeTag? }
final class AnonymizationTemplateNamePanelController: NSWindowController {
    init(replaceValues: [Any]?) { super.init(window: nil) }
    required init?(coder: NSCoder) { nil }
    func value() -> String { "" }
}

_ = NSApplication.shared
var failed = false
func check(_ condition: Bool, _ message: String) { if !condition { print("FAIL: " + message); failed = true } }

let date = DICOMAttributeTag.tag(withName: "StudyDate")!
let weight = DICOMAttributeTag.tag(withName: "PatientsWeight")!
let patient = DICOMAttributeTag.tag(withName: "PatientID")!
suite.set(["Dated": ["PatientID": "P1"], "Wrong": ["StudyDate": "abc"]], forKey: DatabasePreferences.anonymizationTemplates.name)

weak var ended: AnonymizationViewController?
autoreleasepool {
    let panel = AnonymizationViewController(tags: [patient], values: [[patient, "P0"]])
    ended = panel
    let bound = NSButton(title: "Save", target: nil, action: nil)
    bound.bind(.enabled, to: panel, withKeyPath: "formatsAreOk", options: nil)
    func field(_ tag: DICOMAttributeTag) -> N2TextField { panel.tagsView.textField(forObject: tag) }
    func box(_ tag: DICOMAttributeTag) -> NSButton { panel.tagsView.checkBox(forObject: tag) }
    func add(_ tag: DICOMAttributeTag, _ value: String) { panel.addTag(tag); box(tag).state = .on; field(tag).stringValue = value }
    check(panel.formatsAreOk && bound.isEnabled, "at first the button is on")

    // The minus of the only wrong field.
    add(date, "abc")
    check(!panel.formatsAreOk && !bound.isEnabled, "a date out of its format turns the button off")
    panel.removeTag(date)
    check(panel.formatsAreOk && bound.isEnabled, "the only wrong field was removed: the button is on")

    // Another wrong field is left.
    add(date, "abc"); add(weight, "heavy")
    panel.removeTag(date)
    check(!panel.formatsAreOk && !bound.isEnabled, "one wrong field was removed, another is left")

    // Unchecked, as a click on its box does; checked again.
    box(weight).performClick(nil)
    check(box(weight).state == .off && panel.formatsAreOk && bound.isEnabled, "the wrong field was unchecked: the button is on")
    box(weight).performClick(nil)
    check(box(weight).state == .on && !panel.formatsAreOk && !bound.isEnabled, "checked again, the button is off")

    // Templates, applied by the pop-up over a wrong value.
    panel.templatesPopup.selectItem(withTitle: "Dated")
    panel.templatesPopupAction(panel.templatesPopup)
    check(panel.tags.count == 1 && panel.formatsAreOk && bound.isEnabled, "a template of good values over a wrong one: the button is on")
    check(panel.deleteTemplateButton.isEnabled, "the template is the one shown")
    add(date, "")
    check(!panel.deleteTemplateButton.isEnabled, "with another field no template matches")
    panel.removeTag(date)
    check(panel.deleteTemplateButton.isEnabled, "the added field removed, the template matches again")
    panel.setTagsValues([[date, "abc"]])
    check(!panel.formatsAreOk && !bound.isEnabled, "values with a wrong one leave the button off")

    // No field left.
    panel.removeTag(date)
    check(panel.tags.count == 0 && panel.formatsAreOk && bound.isEnabled, "no field left: nothing is wrong")
    add(date, "abc")
    bound.unbind(.enabled)
}
check(ended == nil, "the panel ends with its fields still in it")
suite.removePersistentDomain(forName: suiteName)
if failed { exit(1) }
print("PASS: the save buttons follow the fields removed, unchecked and checked, and the templates applied")
'''.replace('CONVERSION', conversion).replace('EQUALITY', equality)

SOURCES = ['Horos/Sources/AnonymizationTagsView.swift', 'Horos/Sources/AnonymizationFieldsScroll.swift',
           'Horos/Sources/MainActorCallbacks.swift', 'Nitrogen/Sources/N2TextField.swift',
           'Nitrogen/Sources/N2AdaptiveBox.swift', 'Nitrogen/Sources/N2HighlightImageButtonCell.swift',
           'Nitrogen/Sources/N2CustomTitledPopUpButtonCell.swift', 'Nitrogen/Sources/N2ImageButtonCell.swift']

with tempfile.TemporaryDirectory(prefix='horos-anonymization-formats-') as name:
    work = Path(name)
    (work / 'main.swift').write_text(MAIN)
    source = work / 'AnonymizationViewController.swift'
    source.write_text(subprocess.check_output(['git', '-C', str(root), 'show', f'{revision}:{controller}'], text=True)
                      if revision else (root / controller).read_text())
    # Beside the executable, where the main bundle of a program without a bundle looks.
    subprocess.run(['xcrun', 'ibtool', '--compile', str(work / 'AnonymizationView.nib'),
                    str(root / 'Horos/Resources/en.lproj/AnonymizationView.xib')], check=True, stdout=subprocess.DEVNULL, timeout=300)
    modules = work / 'modules'
    flags = module_flags('IsiXDICOMFile', modules) + module_flags('IsiXPreferences', modules)
    build = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', *flags, str(work / 'main.swift'), str(source),
                            *(str(root / each) for each in SOURCES), '-o', str(work / 'test')],
                           capture_output=True, text=True, timeout=600)
    if build.returncode:
        print(build.stderr[-4000:])
        sys.exit('FAIL: the panel does not compile')
    run = subprocess.run([str(work / 'test')], capture_output=True, text=True, timeout=60)
    print(run.stdout.strip())
    if run.returncode:
        print(run.stderr[-1500:])
        sys.exit(1)
