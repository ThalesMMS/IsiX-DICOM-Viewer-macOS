#!/usr/bin/env python3
"""The orthogonal PET-CT window titles its colour and opacity menus with its key sub-view's names.

A window tells the others that a presets menu may have changed with one
notification for each menu, whose object is the name of the announcing
window's current preset; it does not say which window sent it. The orthogonal
PET-CT window has nine sub-views, each with the name of its colour table and
of its opacity table, and titled the two popups with the name notified: a
colour table or an opacity table chosen in any other window changed the
titles, while its images stayed as they were.

The window now titles the two popups with the names its key sub-view keeps,
and with the names last chosen in it when no sub-view is the key one. A
sub-view that becomes the first responder tells the window itself, with the
view: the notifications it posts before do not say who announced, and the
window's first responder may not be that view yet.

Checked here, on the window's code (-UpdateCLUTMenu:, -UpdateOpacityMenu: and
the titling they share, of OrthogonalMPRPETCTViewer.swift), compiled with
stand-ins for the popups, the preferences and the sub-views:

1. without a key sub-view, the popups show the names last chosen in the
   window, whatever another window announces;
2. with a key sub-view, the popups show its names: another window's
   announcement, or one without a name, changes neither; a change of the
   stored tables builds both menus again, under the same names;
3. a sub-view that becomes the key one and tells the window gives the popups
   its names before the window's first responder is that view, and they stay
   once it is;
4. a table applied to the key sub-view and announced, as a choice in the
   popup and the hot key of an opacity table do, is the title;
5. in the sources, the two menus do not read the name notified; the sub-view
   tells the window after it became the first responder, and still posts its
   three notifications; a choice in a popup still applies to the controllers
   of the key sub-view, titles the popup and announces.

An opacity table is applied to the images of a row as it reslices them. The
fused row reslices none, so a table chosen with one of its views as the key
view changed nothing on screen until the crossing moved. Checked on the
window's -ApplyOpacityString:, with stand-ins that note what each row is told:

6. with a view of the PET or of the fused row as the key view, the PET and the
   fused row are given the table, then the PET is resliced and the fused row
   after it; with one of the CT, the CT is given it and resliced, then the
   fused row shows its images; «Linear Table» does the same, and each table
   given is on the images shown at once;
7. without a view of the window as the key view, no row is resliced.

The fused row draws the PET from the views of the PET's row. In the PET mode
"B/W Inverse", the one the app starts with, every fused series is drawn with
one table shared by all the windows, so a colour table chosen for the PET, whose
name the popup took, left the fused row in the colours it had. Checked on the
window's -ApplyCLUTString: and the colours the views give their fused series:

8. in either mode, a table chosen with a view of the PET or of the fused row as
   the key view gives the three views of the fused row the colours of the PET's
   row, and both rows are drawn again; «No CLUT» does the same; until then, and with
   a view of the CT as the key view, the mode decides, and the shared table,
   which other windows draw with, is never changed.

`<git revision>` as an optional argument reads the sources from that
revision: that is the negative control.

Exit 2 when there is no Swift compiler.
"""
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None
failures = []


def text(relative):
    if revision is None:
        return (root / relative).read_text(encoding='utf-8')
    return subprocess.check_output(['git', '-C', str(root), 'show', f'{revision}:{relative}'],
                                   stderr=subprocess.DEVNULL).decode('utf-8')


viewer = text('Horos/Sources/OrthogonalMPRPETCTViewer.swift')
start = viewer.index('    public override dynamic func updateCLUTMenu(_ note: Notification!) {\n')
colour = viewer[start:viewer.index('    @IBAction public override dynamic func addCLUT(', start)]
colour = colour.replace('public override dynamic func updateCLUTMenu', '@objc public dynamic func updateCLUTMenu')
start = viewer.index('    @objc(UpdateOpacityMenu:)\n')
opacity = viewer[start:viewer.index('    @objc(transferFunction)\n', start)]

TITLING = 'func showPresetNames(of view: OrthogonalMPRView?'
if TITLING in colour:
    told = ''
else:
    failures.append('a sub-view has no way to tell the window to title its popups with its names')
    # What a sub-view could do: nothing but its notifications.
    told = '    func showPresetNames(of view: OrthogonalMPRView?) {}\n'

program = r'''
import AppKit

extension NSNotification.Name {
    static let OsirixUpdateCLUTMenu = NSNotification.Name("UpdateCLUTMenu")
    static let OsirixUpdateOpacityMenu = NSNotification.Name("UpdateOpacityMenu")
}
// Stand-ins: the stored tables, the popups of the toolbar and a sub-view.
final class Store { var names: [String: [String]] = [:] }
enum ImagePresetPreferences { static let colourTables = "CLUT", opacityTables = "OPACITY" }
enum ReconstructionPreferences { static func menuNames(_ presets: String, in store: Store) -> [String] { store.names[presets] ?? [] } }
final class Popup { var menu: NSMenu? = NSMenu() }
final class OrthogonalMPRView {
    var colourTable: String?, opacityTable: String?
    init(_ colourTable: String?, _ opacityTable: String?) { self.colourTable = colourTable; self.opacityTable = opacityTable }
    func curCLUTMenu() -> String! { colourTable }
    func curOpacityMenu() -> String! { opacityTable }
}

final class OrthogonalMPRPETCTViewer: NSObject {
    let preferenceStore = Store()
    let colourPopup = Popup(), opacityTablePopup = Popup()
    var curCLUTMenuIvar: String? = "No CLUT"
    var curOpacityMenuIvar: String? = "Linear Table"
    /// The window's first responder, when it is a sub-view.
    var keyOrthogonalView: OrthogonalMPRView?
    func clutPopup() -> Popup! { colourPopup }
    func opacityPopup() -> Popup! { opacityTablePopup }
    func copyMenusOfOlderSDK() {}
    @objc func applyCLUT(_ sender: Any!) {}
    @objc func applyOpacity(_ sender: Any!) {}
    func observe() {
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(updateCLUTMenu(_:)), name: .OsirixUpdateCLUTMenu, object: nil)
        center.addObserver(self, selector: #selector(UpdateOpacityMenu(_:)), name: .OsirixUpdateOpacityMenu, object: nil)
    }

<<COLOUR>>
<<OPACITY>>
<<TOLD>>}

nonisolated(unsafe) var failed = false
func check(_ condition: @autoclosure () -> Bool, _ what: String, line: Int = #line) {
    if !condition() { fputs("FAIL: \(what) (line \(line))\n", stderr); failed = true }
}

@MainActor func scenario() {
let window = OrthogonalMPRPETCTViewer()
let center = NotificationCenter.default
window.observe()
func shown() -> String { "\(window.colourPopup.menu?.item(at: 0)?.title ?? "nil") / \(window.opacityTablePopup.menu?.item(at: 0)?.title ?? "nil")" }
func announce(_ colourTable: String?, _ opacityTable: String?, presetsChanged: Bool = false) {
    center.post(name: .OsirixUpdateCLUTMenu, object: colourTable, userInfo: presetsChanged ? [:] : nil)
    center.post(name: .OsirixUpdateOpacityMenu, object: opacityTable, userInfo: presetsChanged ? [:] : nil)
}

// 1. The window opens, and announces the names it starts with; no sub-view is the key one yet.
announce(window.curCLUTMenuIvar, window.curOpacityMenuIvar)
check(shown() == "No CLUT / Linear Table", "the window opens under its own names: \(shown())")
announce("Hot Iron", "Logarithmic Table")
check(shown() == "No CLUT / Linear Table", "another window's names became this window's, without a key sub-view: \(shown())")

// 2. A sub-view of the CT is the key one.
let ct = OrthogonalMPRView("No CLUT", "Linear Table"), pet = OrthogonalMPRView("PET", "Exponential Table")
window.keyOrthogonalView = ct
announce("Hot Iron", "Logarithmic Table")
check(shown() == "No CLUT / Linear Table", "another window's names became this window's: \(shown())")
announce(nil, nil)
check(shown() == "No CLUT / Linear Table", "a notification without a name changed the titles: \(shown())")
// The stored tables changed: both menus are built again, under the same names.
window.preferenceStore.names = ["CLUT": ["Hot Iron", "PET"], "OPACITY": ["Exponential Table"]]
announce("Hot Iron", "Exponential Table", presetsChanged: true)
check(shown() == "No CLUT / Linear Table", "a change of the stored tables renamed the popups: \(shown())")
check((window.colourPopup.menu?.items ?? []).map(\.title).suffix(2) == ["Hot Iron", "PET"],
      "the colour tables menu was not built again: \((window.colourPopup.menu?.items ?? []).map(\.title))")
check((window.opacityTablePopup.menu?.items ?? []).map(\.title).last == "Exponential Table",
      "the opacity tables menu was not built again: \((window.opacityTablePopup.menu?.items ?? []).map(\.title))")

// 3. A sub-view of the PET becomes the key one: it posts its names, then tells
// the window, whose first responder is still the CT's.
announce(pet.curCLUTMenu(), pet.curOpacityMenu())
window.showPresetNames(of: pet)
check(shown() == "PET / Exponential Table", "the sub-view that becomes the key one does not title the popups: \(shown())")
window.keyOrthogonalView = pet
announce("Hot Iron", "Logarithmic Table")
check(shown() == "PET / Exponential Table", "another window's names replaced the key sub-view's: \(shown())")

// 4. A table applied to the key sub-view, then announced with its name.
pet.colourTable = "Hot Iron"
announce("Hot Iron", pet.curOpacityMenu())
check(shown() == "Hot Iron / Exponential Table", "the colour table applied to the key sub-view is not the title: \(shown())")
pet.opacityTable = "Linear Table"
announce(pet.curCLUTMenu(), "Linear Table")
check(shown() == "Hot Iron / Linear Table", "the opacity table applied to the key sub-view is not the title: \(shown())")
// Back to the CT's sub-view, which kept its own.
window.showPresetNames(of: ct)
window.keyOrthogonalView = ct
check(shown() == "No CLUT / Linear Table", "the sub-view of the CT lost its names: \(shown())")

center.removeObserver(window)
}
MainActor.assumeIsolated { scenario() }
exit(failed ? 1 : 0)
'''.replace('<<COLOUR>>', colour).replace('<<OPACITY>>', opacity).replace('<<TOLD>>', told)

# 6 and 7. The rows an opacity table is given to, and resliced with, in their order.
start = viewer.index('    public override dynamic func applyOpacityString(_ str: String!) {\n')
applied = viewer[start:viewer.index('    public override dynamic func applyOpacity(_ sender: Any!) {\n', start)].replace('public override dynamic ', '')
rows = r'''
import AppKit

extension NSNotification.Name { static let OsirixUpdateOpacityMenu = NSNotification.Name("UpdateOpacityMenu") }
enum AnyLanguage { static func says(_ text: String?, _ english: String) -> Bool { text == english } }
struct Table {}
enum ImagePresetPreferences { static let opacityTables = "OPACITY" }
enum ReconstructionPreferences {
    static func preset(_ name: String?, of presets: String, in store: Int) -> Table? { name == "Logarithmic Table" ? Table() : nil }
    static func pointTexts(_ table: Table) -> [String] { [] }
}
enum OpacityTransferView { static func tableWith4096Entries(_ points: NSArray) -> NSData { NSData() } }
final class Popup { var menu: NSMenu? = NSMenu() }

nonisolated(unsafe) var told: [String] = []
final class View { unowned let row: Row; init(_ row: Row) { self.row = row }; func controller() -> Row! { row } }
/// A row: the table it was given, and the one its images have since it was last resliced. The fused row shows the images of the two others.
final class Row {
    let name: String, sources: [Row]
    var given = "Linear Table", images = "Linear Table", view: View!
    init(_ name: String, showing sources: [Row] = []) { self.name = name; self.sources = sources; view = View(self) }
    func containsView(_ view: View?) -> Bool { view === self.view }
    func setTransferFunction(_ table: Data?) {}
    func applyOpacityString(_ name: String!) { given = name; told.append("\(self.name) given") }
    func refreshViews() {
        images = sources.isEmpty ? given : sources.map(\.images).joined(separator: " + ")
        told.append("\(name) resliced")
    }
}
final class Window {
    let CTController: Row?, PETController: Row?, PETCTController: Row?
    var key: View?, curOpacityMenuIvar: String?, preferenceStore = 0
    var keyOrthogonalView: View? { key }
    init() {
        let ct = Row("CT"), pet = Row("PET")
        CTController = ct; PETController = pet; PETCTController = Row("fused", showing: [ct, pet])
    }
    func keyView() -> View! { key }
    func opacityPopup() -> Popup! { nil }
<<APPLIED>>}

var failed = false
func check(_ condition: Bool, _ what: String) { if !condition { fputs("FAIL: \(what)\n", stderr); failed = true } }
for (key, order, shown) in [("CT", ["CT given", "CT resliced", "fused resliced"], { (table: String) in "\(table) + Linear Table" }),
                            ("PET", ["PET given", "fused given", "PET resliced", "fused resliced"], { "Linear Table + \($0)" }),
                            ("fused", ["PET given", "fused given", "PET resliced", "fused resliced"], { "Linear Table + \($0)" })] {
    let window = Window()
    window.key = [window.CTController, window.PETController, window.PETCTController].first { $0!.name == key }!!.view
    for table in ["Logarithmic Table", "Linear Table"] {
        told = []
        window.applyOpacityString(table)
        let given = told.filter { $0.hasSuffix("given") }.sorted()
        check(given + told.filter { !$0.hasSuffix("given") } == order && told.prefix(given.count).allSatisfy { $0.hasSuffix("given") },
              "\(table) with the \(key) row as the key one: \(told)")
        check(window.PETCTController!.images == shown(table), "\(table) with the \(key) row as the key one: the fused row shows \(window.PETCTController!.images)")
    }
}
told = []
Window().applyOpacityString("Logarithmic Table")
check(told.isEmpty, "a row is resliced without a key view: \(told)")
exit(failed ? 1 : 0)
'''.replace('<<APPLIED>>', applied)

# 8. The colours of the fused row. The declarations are the sources', the views and the rows stand-ins.
def declaration(name, signature):
    source = text(name)
    at = source.find(signature)
    return source[at:source.index('\n    }\n', at) + len('\n    }\n')] if at >= 0 else ''


CHOSEN, FUSED = 'public override dynamic func applyCLUTString(_ str: String!) {', 'dynamic func blendingColorTables('
own = declaration('Horos/Sources/OrthogonalMPRPETCTView.swift', 'public override ' + FUSED)
kept = re.search(r'^    var drawsPETInColoursOfItsRow = false\n', text('Horos/Sources/OrthogonalMPRPETCTView.swift'), re.M)
colours = r'''
import AppKit

enum ImagePresetPreferences { static let colourTables = "CLUT" }
struct Table { let red: UInt8, green: UInt8, blue: UInt8 }
enum ReconstructionPreferences {
    static func preset(_ name: String?, of presets: String, in store: Int) -> Table? { name.flatMap { names[$0] }.map { Table(red: $0, green: $0, blue: $0) } }
    static func levels(_ value: UInt8) -> [UInt8] { Array(repeating: value, count: 256) }
}
extension NSNotification.Name { static let OsirixUpdateCLUTMenu = NSNotification.Name("UpdateCLUTMenu") }
final class Popup { var menu: NSMenu? = NSMenu() }
typealias Channel = UnsafeMutablePointer<UInt8>
/// A table of one value, which names it.
func channel(_ value: UInt8) -> Channel { let c = Channel.allocate(capacity: 256); c.initialize(repeating: value, count: 256); return c }
let names: [String: UInt8] = ["No CLUT": 0, "B/W Inverse": 1, "Hot Iron": 2]
let sharedTable: UInt8 = 99
enum PETBlendingTables {
    nonisolated(unsafe) static var drawFusedSeries = true
    static func drawsSeries(of pix: Int?) -> Bool { drawFusedSeries }
    nonisolated(unsafe) static let redTable: Channel? = channel(sharedTable), greenTable: Channel? = channel(sharedTable), blueTable: Channel? = channel(sharedTable)
}
class DCMView: NSObject {
    let horos_alphaTable: Channel! = channel(7), table: Channel! = channel(1)
    let curDCM: Int? = nil
    var horos_blending: DCMView!, needsDisplay = false, curImage = 0, name: String?
    @objc dynamic func colorTables(_ a: UnsafeMutablePointer<Channel?>!, _ r: UnsafeMutablePointer<Channel?>!, _ g: UnsafeMutablePointer<Channel?>!, _ b: UnsafeMutablePointer<Channel?>!) {
        (a.pointee, r.pointee, g.pointee, b.pointee) = (horos_alphaTable, table, table, table)
    }
<<SHARED>>
    func loadTextures() {}
    /// As the view's: the table is written, and nothing is drawn for it.
    func setCLUT(_ r: Channel!, _ g: Channel!, _ b: Channel!) { table.update(repeating: r?.pointee ?? 0, count: 256) }
    func setIndex(_ index: Int) { needsDisplay = true }
    func curCLUTMenu() -> String! { name }
    func setCurCLUTMenu(_ name: String!) { self.name = name }
    /// The red, green and blue the fused series is drawn with.
    var fusedColours: [UInt8?] {
        var a: Channel?, r: Channel?, g: Channel?, b: Channel?
        blendingColorTables(&a, &r, &g, &b)
        return [r?.pointee, g?.pointee, b?.pointee]
    }
}
class OrthogonalMPRView: DCMView {}
final class OrthogonalMPRPETCTView: OrthogonalMPRView {
<<OWN>>
}
/// The controller of a row, which gives its views a table by the source's own code.
class OrthogonalMPRController {
    let views = (0..<3).map { _ in OrthogonalMPRPETCTView() }, preferenceStore = 0
    var _originalView: OrthogonalMPRView? { views[0] }
    var _xReslicedView: OrthogonalMPRView? { views[1] }
    var _yReslicedView: OrthogonalMPRView? { views[2] }
<<GIVEN>>
}
final class OrthogonalMPRPETCTController: OrthogonalMPRController {
    var windowLevelShown: (level: Float, width: Float)?
    func originalView() -> OrthogonalMPRView! { views[0] }
    func xReslicedView() -> OrthogonalMPRView! { views[1] }
    func yReslicedView() -> OrthogonalMPRView! { views[2] }
    func containsView(_ view: DCMView?) -> Bool { views.contains { $0 === view } }
    func adjustViews(_ level: Float, _ width: Float) {}
    override func applyCLUTString(_ name: String!) {
        super.applyCLUTString(name)
        for view in views { view.name = name }
    }
}
final class Window {
    let CTController: OrthogonalMPRPETCTController? = .init(), PETController: OrthogonalMPRPETCTController? = .init(), PETCTController: OrthogonalMPRPETCTController? = .init()
    var key: DCMView?, curCLUTMenuIvar: String?
    init() { for (fused, pet) in zip(PETCTController!.views, PETController!.views) { fused.horos_blending = pet } }
    func keyView() -> DCMView! { key }
    func clutPopup() -> Popup! { nil }
<<CHOSEN>>
<<SHOWN>>
}

var failed = false
func check(_ condition: Bool, _ what: String) { if !condition { fputs("FAIL: \(what)\n", stderr); failed = true } }
for shared in [true, false] {
    PETBlendingTables.drawFusedSeries = shared
    let mode = shared ? "in B/W Inverse mode" : "in the other PET modes"
    for row in ["PET", "fused"] {
        let window = Window(), fused = window.PETCTController!.views
        check(fused.allSatisfy { $0.fusedColours == Array(repeating: shared ? sharedTable : 1, count: 3) }, "\(mode), the window opens with \(fused.map(\.fusedColours))")
        window.key = window.CTController!.views[0]
        window.applyCLUTString("Hot Iron")
        check(fused.allSatisfy { $0.fusedColours == Array(repeating: shared ? sharedTable : 1, count: 3) }, "\(mode), a table of the CT changed the PET: \(fused.map(\.fusedColours))")
        window.key = (row == "PET" ? window.PETController : window.PETCTController)!.views[1]
        for name in ["Hot Iron", "No CLUT", "B/W Inverse"] {
            (fused + window.PETController!.views).forEach { $0.needsDisplay = false }
            window.applyCLUTString(name)
            check(window.PETController!.views.allSatisfy { $0.table.pointee == names[name]! && $0.needsDisplay }, "\(name) with the \(row) row as the key one, \(mode): not shown on the PET row")
            check(fused.allSatisfy { $0.fusedColours == Array(repeating: names[name]!, count: 3) },
                  "\(name) with the \(row) row as the key one, \(mode): the fused row is drawn with \(fused.map(\.fusedColours))")
            check(fused.allSatisfy { $0.needsDisplay && $0.curCLUTMenu() == name }, "\(name) with the \(row) row as the key one, \(mode): the fused row is not drawn again under its name")
        }
        check(PETBlendingTables.redTable!.pointee == sharedTable, "the table the other windows draw with was changed")
    }
}
exit(failed ? 1 : 0)
'''
for mark, piece in (('<<SHARED>>', '    ' + declaration('Horos/Sources/DCMView+Geometry.swift', 'public ' + FUSED)),
                    ('<<GIVEN>>', '    ' + declaration('Horos/Sources/OrthogonalMPRController.swift', 'public dynamic func applyCLUTString(_ str: String!) {').replace('public dynamic ', '')),
                    ('<<OWN>>', (kept.group(0) if kept else '') + '    ' + own),
                    ('<<CHOSEN>>', '    ' + declaration('Horos/Sources/OrthogonalMPRPETCTViewer.swift', CHOSEN).replace('public override dynamic ', '')),
                    ('<<SHOWN>>', '    ' + declaration('Horos/Sources/OrthogonalMPRPETCTViewer.swift', 'func showInFusedRow('))):
    colours = colours.replace(mark, piece)

# 5. The sources.
for name, body in (('colour tables', colour[:colour.index('\n    }\n')]), ('opacity tables', opacity)):
    if re.search(r'note\??\.object', body):
        failures.append(f'the menu of the {name} of the PET-CT window reads the name notified')
view = text('Horos/Sources/OrthogonalMPRPETCTView.swift')
start = view.index('    public override dynamic func becomeFirstResponder() -> Bool {\n')
became = view[start:view.index('\n    }\n', start)]
posts = re.findall(r'\.post\(name: NSNotification\.Name\.OsirixUpdate(CLUT|WLWW|Opacity)Menu, object: self\.cur\1Menu\(\),', became)
if sorted(posts) != ['CLUT', 'Opacity', 'WLWW']:
    failures.append(f'the sub-view that becomes the first responder no longer posts its three names: {posts}')
if not re.search(r'let became = super\.becomeFirstResponder\(\)\s+if became \{ \(self\.window\?\.windowController as\? '
                 r'OrthogonalMPRPETCTViewer\)\?\.showPresetNames\(of: self\) \}\s+return became', became):
    failures.append('the sub-view that became the first responder does not tell its window to title the popups with its names')
start = viewer.index('    public override dynamic func applyCLUTString(_ str: String!) {\n')
chosen = viewer[start:viewer.index('\n    }\n', start)]
if not all(piece in chosen for piece in (
        'CTController?.applyCLUTString(str)', 'PETController?.applyCLUTString(str)',
        'NotificationCenter.default.post(name: NSNotification.Name.OsirixUpdateCLUTMenu, object: curCLUTMenuIvar, userInfo: nil)',
        'self.clutPopup()?.menu?.item(at: 0)?.title = str')):
    failures.append('a colour table chosen in the popup no longer applies to the key sub-view, titles the popup and announces')
start = viewer.index('    public override dynamic func applyOpacityString(_ str: String!) {\n')
chosen = viewer[start:viewer.index('    public override dynamic func applyOpacity(_ sender: Any!) {\n', start)]
if chosen.count('self.opacityPopup()?.menu?.item(at: 0)?.title = str') != 2 or \
        chosen.count('OsirixUpdateOpacityMenu, object: curOpacityMenuIvar, userInfo: nil)') != 2 or \
        not all(piece in chosen for piece in ('CTController?.applyOpacityString(str)', 'PETController?.applyOpacityString(str)')):
    failures.append('an opacity table chosen in the popup no longer applies to the key sub-view, titles the popup and announces')

if shutil.which('xcrun') is None or subprocess.run(['xcrun', '--find', 'swiftc'], capture_output=True).returncode != 0:
    sys.stderr.write('skipped: no Swift compiler (xcrun swiftc)\n')
    sys.exit(2)
with tempfile.TemporaryDirectory(prefix='horos-petct-preset-names-') as directory:
    folder = Path(directory)
    (folder / 'main.swift').write_text(program, encoding='utf-8')
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', '-o', str(folder / 'menus'),
                            str(folder / 'main.swift')], capture_output=True, text=True)
    if built.returncode != 0:
        failures.append("the window's menus do not compile with their stand-ins:\n" + built.stderr[-3000:])
    else:
        ran = subprocess.run([str(folder / 'menus')], capture_output=True, text=True)
        if ran.returncode != 0:
            failures.append(f"the window's menus (exit {ran.returncode}):\n" + ran.stderr[-3000:].strip())
    (folder / 'main.swift').write_text(rows, encoding='utf-8')
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', '-o', str(folder / 'rows'),
                            str(folder / 'main.swift')], capture_output=True, text=True)
    if built.returncode != 0:
        failures.append("the window's opacity tables do not compile with their stand-ins:\n" + built.stderr[-3000:])
    else:
        ran = subprocess.run([str(folder / 'rows')], capture_output=True, text=True)
        if ran.returncode != 0:
            failures.append(f"the rows an opacity table is applied to (exit {ran.returncode}):\n" + ran.stderr[-3000:].strip())
    (folder / 'main.swift').write_text(colours, encoding='utf-8')
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', '-o', str(folder / 'colours'),
                            str(folder / 'main.swift')], capture_output=True, text=True)
    if built.returncode != 0:
        failures.append("the window's colour tables do not compile with their stand-ins:\n" + built.stderr[-3000:])
    else:
        ran = subprocess.run([str(folder / 'colours')], capture_output=True, text=True)
        if ran.returncode != 0:
            failures.append(f"the colours of the fused row (exit {ran.returncode}):\n" + ran.stderr[-3000:].strip())

if failures:
    sys.exit('FAIL:\n' + '\n'.join(failures))
print('PASS: the orthogonal PET-CT window titles its colour and opacity popups with the names of its key sub-view, '
      'whatever another window announces, and a change of the stored tables still builds the menus again; '
      'an opacity table is on the row of the key view and on the fused one as soon as it is chosen, '
      'and so is a colour table of the PET')
