#!/usr/bin/env python3
"""The preference panes are mirrored in a language written from right to left.

The nibs of the panes are laid out by frames and their copies keep the frames
of the English nib: in Arabic the label stayed on the left of its pop-up and
the box of a checkbox on the left of its title. `PaneMirror` mirrors a loaded
pane. What is checked, with the helper compiled as the app compiles it:

- Arabic and Hebrew are mirrored, and no language written from left to right;
- in a view made here, each view goes to the other side of the view it is in,
  inside a box and inside a tab too; a margin kept on one side is kept on the
  other; text set to one side goes to the other and centred text stays; the
  box of a checkbox follows the direction; every control is told it;
- mirrored twice, the frames are those it had;
- the Arabic copy of the Viewers pane, compiled and loaded: after the mirror
  no view leaves the view it is in, and every checkbox has its box on the
  side the direction gives it;
- the loader of the panes mirrors the windows of a nib, and the pane that
  lays its own rows out afterwards asks it not to;
- a row a pane builds in code, placed from the left as the pane places it, goes
  to the right with the rest; the Viewers panes build theirs after the nib is
  loaded, so they load it without the mirror and mirror every window once the
  rows are there. So do the Listener, Locations and Web Server panes;
- in the Arabic copy of the Listener pane, the line that says whether the
  listener is listening is there, inside its box and over nothing, once the
  pane is mirrored after it; mirrored before, the line found no room;
- in the Arabic copy of Locations, the rows of the Q&R downloads and those the
  pane adds to the WADO sheet have their label on the right of the control,
  whole, and the first pop-up in line with the one of the nib above it;
- the button of the links is at the free end of the title line of its box, on
  the left in Arabic, whichever direction the application itself says it has:
  asked for Arabic by a launch argument, it says left to right;
- in English the mirror after the rows moves nothing.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
helper = root / 'Preference Panes/PaneCatalogTranslation.swift'
failures = []

MAIN = r'''
import AppKit
_ = NSApplication.shared
var failed = false
func expect(_ ok: Bool, _ message: String) { if !ok { print("FAIL: \(message)"); failed = true } }

expect(PaneMirror.isNeeded(language: "ar") && PaneMirror.isNeeded(language: "he"), "Arabic and Hebrew are mirrored")
for language in ["en", "de", "fr", "ja-JP", "ko", "zh-Hans", "hi", "ru", "pt-BR", "es", "it-IT"] {
    expect(!PaneMirror.isNeeded(language: language), "\(language) is not mirrored")
}
expect(!PaneMirror.isNeeded(language: nil), "no language, no mirror")

let root = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
let label = NSTextField(labelWithString: "Label:")
label.frame = NSRect(x: 20, y: 250, width: 100, height: 17); label.alignment = .right
let popUp = NSPopUpButton(frame: NSRect(x: 130, y: 245, width: 150, height: 25))
popUp.autoresizingMask = [.maxXMargin]
let check = NSButton(checkboxWithTitle: "A checkbox", target: nil, action: nil)
check.frame = NSRect(x: 20, y: 200, width: 200, height: 18); check.alignment = .left; check.imagePosition = .imageLeft
let centred = NSTextField(labelWithString: "Centre")
centred.frame = NSRect(x: 150, y: 170, width: 100, height: 17); centred.alignment = .center
let box = NSBox(frame: NSRect(x: 50, y: 60, width: 200, height: 100)); box.boxType = .custom; box.borderWidth = 0; box.contentViewMargins = .zero
let inner = NSTextField(frame: NSRect(x: 10, y: 10, width: 60, height: 22)); inner.alignment = .left
box.contentView?.addSubview(inner)
let tabs = NSTabView(frame: NSRect(x: 260, y: 20, width: 130, height: 120))
let item = NSTabViewItem(identifier: "a"); item.view = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 60))
let tabbed = NSButton(frame: NSRect(x: 5, y: 5, width: 40, height: 20)); item.view?.addSubview(tabbed); tabs.addTabViewItem(item)
let stretched = NSTextField(frame: NSRect(x: 20, y: 20, width: 100, height: 22)); stretched.autoresizingMask = [.minXMargin, .width]
for view in [label, popUp, check, centred, box, tabs, stretched] as [NSView] { root.addSubview(view) }
let innerWidth = box.contentView!.bounds.width
let tabWidth = item.view!.bounds.width
let before = root.subviews.map(\.frame)

PaneMirror.mirror(contentsOf: root)
expect(label.frame.minX == 280 && popUp.frame.minX == 120, "the label goes to the right of its pop-up: \(label.frame.minX), \(popUp.frame.minX)")
expect(label.frame.minX >= popUp.frame.maxX, "the label and the pop-up overlap")
expect(label.alignment == .left, "a label set to the right is set to the left, towards its field")
expect(check.frame.minX == 180 && check.alignment == .right, "the checkbox and its text go to the right")
expect(check.imagePosition == .imageLeading && check.userInterfaceLayoutDirection == .rightToLeft, "the box of a checkbox follows the direction")
expect(centred.frame.minX == 150 && centred.alignment == .center, "centred text stays centred")
expect(box.frame.minX == 150 && inner.frame.minX == innerWidth - 70 && inner.alignment == .right, "a box is mirrored and what it holds too: \(inner.frame.minX) of \(innerWidth)")
expect(tabbed.frame.minX == tabWidth - 45, "what a tab holds is mirrored: \(tabbed.frame.minX) of \(tabWidth)")
expect(popUp.autoresizingMask == [.minXMargin] && stretched.autoresizingMask == [.maxXMargin, .width], "a margin kept on one side is kept on the other")
expect(popUp.userInterfaceLayoutDirection == .rightToLeft && label.userInterfaceLayoutDirection == .rightToLeft, "every control is told the direction")
PaneMirror.mirror(contentsOf: root)
expect(root.subviews.map(\.frame) == before, "mirrored twice, the frames are those it had")

// A row built in code before the mirror, as the pane of the ROIs builds its checks.
let host = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 40))
let built = NSButton(checkboxWithTitle: "Built", target: nil, action: nil)
built.sizeToFit(); built.setFrameOrigin(NSPoint(x: 12, y: 10)); built.autoresizingMask = [.maxXMargin]
let builtNote = NSTextField(labelWithString: "Beside it")
builtNote.sizeToFit(); builtNote.setFrameOrigin(NSPoint(x: built.frame.maxX + 8, y: 10)); builtNote.autoresizingMask = [.maxXMargin]
let builtSize = built.frame.size
host.addSubview(built); host.addSubview(builtNote)
PaneMirror.mirror(contentsOf: host)
expect(built.frame.maxX == 288 && built.frame.size == builtSize, "a check built in code goes to the right: \(built.frame)")
expect(builtNote.frame.maxX == built.frame.minX - 8, "what was built after it stands on its left: \(builtNote.frame)")
expect(built.autoresizingMask == [.minXMargin] && builtNote.autoresizingMask == [.minXMargin], "what was built holds to the right side")
expect(built.userInterfaceLayoutDirection == .rightToLeft && built.imagePosition != .imageLeft && built.imagePosition != .imageRight,
       "the box of a check built in code follows the direction")

// The Arabic copy of a pane. Its bindings ask its owner for the pane's values: this one has none.
final class Owner: NSObject {
    override func value(forUndefinedKey key: String) -> Any? { nil }
    override func setValue(_ value: Any?, forUndefinedKey key: String) {}
}
let owner = Owner()
let nib = NSNib(nibData: try! Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])), bundle: nil)
var top: NSArray?
expect(nib.instantiate(withOwner: owner, topLevelObjects: &top), "the Arabic copy loads")
var views = 0, checkboxes = 0
for case let window as NSWindow in top ?? [] {
    guard let content = window.contentView else { continue }
    func inside(_ view: NSView) -> [ObjectIdentifier: Bool] {
        var result: [ObjectIdentifier: Bool] = [:]
        var stack = [view]
        while let next = stack.popLast() {
            for subview in next.subviews where !(next is NSControl) && !(next is NSScrollView) {
                result[ObjectIdentifier(subview)] = next.bounds.insetBy(dx: -0.5, dy: -0.5).contains(subview.frame)
                stack.append(subview)
            }
        }
        return result
    }
    let was = inside(content)
    PaneMirror.mirror(contentsOf: content)
    let now = inside(content)
    for (view, fitted) in was where fitted { views += 1; expect(now[view] == true, "a view left the view it is in") }
    var stack = [content]
    while let next = stack.popLast() {
        stack.append(contentsOf: next.subviews)
        if let tabs = next as? NSTabView { stack.append(contentsOf: tabs.tabViewItems.compactMap(\.view).filter { $0.superview == nil }) }
        guard let button = next as? NSButton, let cell = button.cell as? NSButtonCell, !(next is NSPopUpButton), !button.title.isEmpty else { continue }
        if cell.imagePosition == .imageLeft || cell.imagePosition == .imageRight { expect(false, "the button \(button.title) keeps its image on a fixed side") }
        if cell.imagePosition == .imageLeading { checkboxes += 1; expect(button.userInterfaceLayoutDirection == .rightToLeft, "\(button.title) was not told the direction") }
    }
}
expect(views > 50 && checkboxes > 10, "the Arabic copy was not walked: \(views) views, \(checkboxes) checkboxes")
if failed { exit(1) }
print("PASS: a pane is mirrored for Arabic: \(views) views of the Viewers pane stay inside theirs, \(checkboxes) checkboxes follow the direction")
'''

# The rows of two panes over their nibs, built as the panes build them and mirrored after.
ROWS = r'''
import AppKit
_ = NSApplication.shared
var failed = false
func expect(_ ok: Bool, _ message: String) { if !ok { print("FAIL: \(message)"); failed = true } }

// What the rows of the WADO sheet read of the application.
enum DICOMwebNodesController { static let maximumRequestsHelp = "help" }
enum NodeRequestLimiter { static let minimum = 1, maximum = 16, adaptiveHelp = "help" }
enum RetrievePlan { static let orderHelp = "help", exclusionHelp = "help", orderTitles = ["As Listed", "Series Number", "Fewest Instances First (estimate)"] }

class Owner: NSObject {
    @IBOutlet @objc var mainWindow: NSWindow?
    override func value(forUndefinedKey key: String) -> Any? { nil }
    override func setValue(_ value: Any?, forUndefinedKey key: String) {}
    func load(_ path: String) -> NSArray? {
        var top: NSArray?
        let nib = NSNib(nibData: try! Data(contentsOf: URL(fileURLWithPath: path)), bundle: nil)
        expect(nib.instantiate(withOwner: self, topLevelObjects: &top) && mainWindow?.contentView != nil, "the nib loads")
        return top
    }
}
@MainActor final class Locations: Owner {
    @IBOutlet @objc var characterSetPopup: NSPopUpButton?
    @IBOutlet @objc var WADOSettings: NSWindow?
    @objc dynamic var WADOMaxRequests: Int32 = 10
    @objc dynamic var WADOSeriesOrder: Int32 = 0
    @objc dynamic var WADOExcludeSeries: String?
    @objc dynamic var WADOAdaptiveRequests = false
    func layOut() { if let sheet = WADOSettings { layOutWADOSheet(sheet) } }
WADO_ROWS
}
enum NetworkPreferences {
    static let xmlrpcServerPort = "httpXMLRPCServerPort"
    static func controllerKeyPath(_ key: String) -> String { "values." + key }
}
@MainActor final class LinkButton: NSObject {
    static let shared = LinkButton(), buttonIdentifier = NSUserInterfaceItemIdentifier("links")
    @objc func openFromButton(_ sender: NSButton) {}
LINK_BUTTON
}
func alone(_ view: NSView) -> Bool {
    view.superview!.bounds.contains(view.frame) && !view.superview!.subviews.contains { $0 !== view && $0.frame.intersects(view.frame) }
}

let arabic = CommandLine.arguments[1] == "ar"
expect(PaneMirror.isNeeded() == arabic, "the language of the run is not \(CommandLine.arguments[1])")
MainActor.assumeIsolated {
    // Listener.
    let listener = Owner()
    let listenerObjects = listener.load(CommandLine.arguments[2])
    if let line = ListenerStatusLine.install(in: listener.mainWindow!.contentView!), let field = ListenerStatusLine.timeoutField(in: listener.mainWindow!.contentView!) {
        let placed = line.frame
        PaneMirror.mirrorWindows(of: listenerObjects)
        expect(alone(line) && line.frame.width >= 150, "the line of the listener leaves its box or covers a control: \(line.frame)")
        expect(arabic ? line.frame.maxX < field.frame.minX : line.frame == placed && line.frame.minX > field.frame.maxX, "the line is not beside the time-outs: \(line.frame)")
    } else { expect(false, "no line of the listener") }
    if arabic {
        let before = Owner()
        PaneMirror.mirrorWindows(of: before.load(CommandLine.arguments[2]))
        expect(ListenerStatusLine.install(in: before.mainWindow!.contentView!) == nil, "the line finds room in a pane already mirrored: the order would not matter")
    }

    // The button of the links, in a pane that is told its direction and in one that is not.
    for direction in [NSApp.userInterfaceLayoutDirection, arabic ? .rightToLeft : .leftToRight] {
        let pane = Owner()
        PaneMirror.mirrorWindows(of: pane.load(CommandLine.arguments[2]))
        let content = pane.mainWindow!.contentView!, box = LinkButton.linkBox(in: content)!
        content.userInterfaceLayoutDirection = direction
        guard let button = LinkButton.installButton(in: content) else { expect(false, "no button of the links with the direction \(direction.rawValue)"); continue }
        let title = box.superview!.convert(box.titleRect, from: box), free = arabic ? button.frame.maxX < title.minX : button.frame.minX > title.maxX
        expect(free && button.frame.minX >= box.frame.minX && button.frame.maxX <= box.frame.maxX && button.frame.width >= button.fittingSize.width - 1,
               "the button of the links is over the title, cut or out of its box: \(button.frame), \(title), \(box.frame)")
    }

    // Locations.
    let locations = Locations()
    let locationsObjects = locations.load(CommandLine.arguments[3])
    let popup = locations.characterSetPopup!
    let settings = QueryRetrieveDownloadSettings.install(below: popup, in: locations.mainWindow!.contentView!, defaults: UserDefaults())!
    locations.layOut()
    let sheet = locations.WADOSettings!.contentView!
    let was = sheet.subviews.map(\.frame), rowsWere = settings.mode.superview!.subviews.map(\.frame)
    PaneMirror.mirrorWindows(of: locationsObjects)
    if !arabic {
        expect(sheet.subviews.map(\.frame) == was && settings.mode.superview!.subviews.map(\.frame) == rowsWere, "in English the rows moved")
        return
    }
    let label = settings.mode.superview!.viewWithTag(QueryRetrieveDownloadSettings.tag) as! NSTextField
    expect(label.frame.minX >= settings.mode.frame.maxX && label.alignment == .left && alone(label), "the label of the downloads is not on the right of its pop-up: \(label.frame), \(settings.mode.frame)")
    expect(abs(settings.mode.frame.maxX - popup.frame.maxX) < 1, "the pop-up of the downloads is not in line with the one above it")
    expect(settings.queueAbove.frame.minX >= settings.count.frame.maxX && settings.count.frame.minX >= settings.countLabel.frame.maxX, "the limit does not read from the right")
    var rows = 0
    for (title, key) in [("Parallel Requests:", "WADOMaxRequests"), ("Series Order:", "WADOSeriesOrder"), ("Exclude Series:", "WADOExcludeSeries")] {
        guard let label = sheet.subviews.compactMap({ $0 as? NSTextField }).first(where: { $0.stringValue == title }),
              let control = sheet.subviews.first(where: { $0.identifier?.rawValue == key }) else { expect(false, "the WADO sheet has no \(title)"); continue }
        rows += 1
        expect(label.frame.minX >= control.frame.maxX && label.alignment == .left, "\(title) is not on the right of its control: \(label.frame), \(control.frame)")
        expect(label.fittingSize.width <= label.frame.width + 0.5 && alone(label) && alone(control), "\(title) is clipped, or something covers its row")
    }
    let automatic = sheet.subviews.first { $0.identifier?.rawValue == "WADOAdaptiveRequests" }!
    let maximum = sheet.subviews.first { $0.identifier?.rawValue == "WADOMaxRequests" }!
    expect(automatic.frame.maxX <= maximum.frame.minX && alone(automatic), "the automatic limit is not after the pop-up it goes with")
    expect(rows == 3, "the rows of the WADO sheet were not all there")
}
if failed { exit(1) }
print("PASS: the rows built in code over the nibs of Listener and Locations are laid out for \(CommandLine.arguments[1])")
'''

text = helper.read_text(encoding='utf-8')
if 'if mirrors && PaneMirror.isNeeded() { PaneMirror.mirror(contentsOf: content) }' not in text:
    failures.append('the loader of the panes does not mirror the windows of a nib')
annotations = (root / 'Preference Panes/OSICustomImageAnnotations/OSICustomImageAnnotations.swift').read_text(encoding='utf-8')
if 'instantiatePaneNib(named: "OSICustomImageAnnotations", mirrors: false' not in annotations:
    failures.append('the Annotation Layout pane, which lays its rows out after the load, is mirrored before it does')
viewers = (root / 'Preference Panes/OSIViewerPreferencePane/OSIViewerPreferencePanePref.swift').read_text(encoding='utf-8')
steps = [viewers.find(piece) for piece in ('instantiatePaneNib(named: "OSIViewerPreferencePanePref", mirrors: false',
                                           '{ addROIStatisticsChecks() }',
                                           'if let content = window.contentView { PaneMirror.mirror(contentsOf: content) }')]
if -1 in steps or steps != sorted(steps):
    failures.append('the Viewers panes are not mirrored after the rows they build in code are there')
if viewers.count('.autoresizingMask = [.maxXMargin]') != 4:
    failures.append('a row the Viewers panes build in code does not hold to the side the mirror turns over')

# The three panes that build rows in code after their nib: loaded without the mirror, mirrored once, after the rows.
panes = {}
for name, rows in (('Listener', ('ListenerStatusLine.install(in: view)',)),
                   ('Locations', ('self.mainViewDidLoad()', 'layOutWADOSheet(sheet)')),
                   ('WebSharing', ('self.mainViewDidLoad()',))):
    path = root / f'Preference Panes/OSI{name}PreferencePane/OSI{name}PreferencePanePref.swift'
    panes[name] = path.read_text(encoding='utf-8')
    load = panes[name][panes[name].index('    private func finishInitOnMainActor() {'):]
    load = load[:load.index('\n    }\n')]
    steps = [load.find(piece) for piece in (f'instantiatePaneNib(named: "OSI{name}PreferencePanePref", mirrors: false', *rows, 'PaneMirror.mirrorWindows(of: ')]
    if -1 in steps or steps != sorted(steps):
        failures.append(f'the {name} pane is not mirrored after the rows it builds in code are there')
# The button of the links places itself by the direction: after the mirror, which mainViewDidLoad follows.
listener = panes['Listener']
if not 0 < listener.find('PaneMirror.mirrorWindows(of: ') < listener.find('self.mainViewDidLoad()') < listener.find('LinkSchemeSettings.installButton(in: view)'):
    failures.append('the button of the links, which places itself by the direction, is mirrored too')
mail = (root / 'Preference Panes/OSIWebSharingPreferencePane/WebPortalMailServerSettings.swift').read_text(encoding='utf-8')
if 'PaneMirror' in mail or 'rightToLeft' in mail:
    failures.append('the rows of the mail server mirror themselves, and the pane mirrors them again')
locations = panes['Locations']
if 'layOutWADOSheet(' in locations[locations.index('@IBAction public func editWADO('):]:
    failures.append('the WADO sheet is laid out again after it was mirrored')
start = locations.find('    private func layOutWADOSheet(')
WADO_ROWS = locations[start:locations.index('    @IBAction public func editWADO(')] if start >= 0 else ''

links = (root / 'Horos/Sources/LinkSchemeSettings.swift').read_text(encoding='utf-8')
LINK_BUTTON = links[links.index('    @objc(installButtonInView:)'):links.index('    @objc private func openFromButton(')]

with tempfile.TemporaryDirectory(prefix='horos-pane-mirror-') as directory:
    path = Path(directory)
    (path / 'main.swift').write_text(MAIN)
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', str(helper), str(path / 'main.swift'), '-o', str(path / 'test')],
                           capture_output=True, text=True)
    if built.returncode:
        sys.exit('FAIL: the helper does not mirror a pane:\n' + built.stderr[-1500:])
    copy = root / 'Horos/Resources/ar.lproj/OSIViewerPreferencePanePref.xib'
    subprocess.run(['xcrun', 'ibtool', '--errors', '--compile', str(path / 'pane.nib'), str(copy)], check=True, capture_output=True)
    compiled = path / 'pane.nib'
    if compiled.is_dir():
        compiled = compiled / 'keyedobjects.nib'
    ran = subprocess.run([str(path / 'test'), str(compiled)], capture_output=True, text=True)
    lines = [line for line in ran.stdout.splitlines() if line.startswith(('FAIL', 'PASS'))]
    if ran.returncode or not any(line.startswith('PASS') for line in lines):
        failures.extend(lines or [ran.stderr[-800:]])
    else:
        print(lines[-1])

    # The rows of the panes, in a program whose folder has the two languages, so that its main bundle runs in either.
    rows = path / 'rows'
    for language in ('ar', 'en'):
        (rows / f'{language}.lproj').mkdir(parents=True)
        (rows / f'{language}.lproj/Localizable.strings').write_text('')
    (rows / 'main.swift').write_text(ROWS.replace('WADO_ROWS', WADO_ROWS).replace('LINK_BUTTON', LINK_BUTTON))
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', str(helper), str(rows / 'main.swift'),
                            *(str(root / 'Horos/Sources' / f'{name}.swift') for name in ('ListenerStatus', 'ListenerStatusLine', 'RetrieveQueue')),
                            *(str(root / 'Preference Panes/OSILocationsPreferencePane' / f'{name}.swift')
                              for name in ('QueryRetrieveDownloadSettings', 'SheetLabelColumn')),
                            '-o', str(rows / 'test')], capture_output=True, text=True) if WADO_ROWS else None
    if built is None or built.returncode:
        failures.append('the rows of the panes do not compile:\n' + (built.stderr[-2500:] if built else 'no layOutWADOSheet'))
    else:
        for language in ('ar', 'en'):
            nibs = []
            for name in ('Listener', 'Locations'):
                folder = root / 'Horos/Resources/ar.lproj' if language == 'ar' else root / f'Preference Panes/OSI{name}PreferencePane/Base.lproj'
                nibs.append(rows / f'{name}-{language}.nib')
                subprocess.run(['xcrun', 'ibtool', '--errors', '--compile', str(nibs[-1]), '--flatten', 'YES',
                                str(folder / f'OSI{name}PreferencePanePref.xib')], check=True, capture_output=True)
            ran = subprocess.run([str(rows / 'test'), language, *map(str, nibs), '-AppleLanguages', f'({language})'],
                                 capture_output=True, text=True, timeout=120)
            lines = [line for line in ran.stdout.splitlines() if line.startswith(('FAIL', 'PASS'))]
            if ran.returncode or not any(line.startswith('PASS') for line in lines):
                failures.extend(f'{language}: {line}' for line in lines or [ran.stderr[-800:]])
            else:
                print(lines[-1])

if failures:
    sys.exit('FAIL:\n' + '\n'.join(failures))
