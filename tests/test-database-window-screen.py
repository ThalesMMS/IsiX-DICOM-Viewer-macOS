#!/usr/bin/env python3
"""The database window stays on the screen chosen for it, and out of the way while 2D viewers are open.

The production ScreenRolesStore, DatabaseWindowKeeper, DatabaseWindowDuringReading,
DatabaseWindowPlacement and the pane's ScreenRolesPaneView are compiled with the
two rules of IsiXImaging they use (ScreenRoles, DatabaseWindowHiding), the
preference keys of IsiXPreferences and the picture of the screens
(O2ScreensPrefsView), over real AppKit windows and stand-in screens, which the
test connects, disconnects and moves. The windows are transparent.

Checked: the first launch after an update (the saved frame and the former
reserve), a screen that goes and comes back in the same launch and after
another one, elsewhere on the desk, a window the user drags, the choice in the
pane, the last screen of the viewers, the database window with none, one and
two viewers, called back by the user, already in the Dock, and with the
preference turned off; and that the texts of the pane fit in every language.

HOROS_PANE_IMAGES=folder writes a picture of the pane in every language there.
"""
from pathlib import Path
import os
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: E402,F401  - its own TMPDIR, removed however the test ends
import harness_defaults  # noqa: E402
import isix_modules  # noqa: E402

ROOT = Path(__file__).resolve().parents[1]
PANE = 'Preference Panes/OSIViewerPreferencePane'
SOURCES = ['Modules/IsiXImaging/Sources/ViewerWorkspace/ScreenRoles.swift',
           'Modules/IsiXImaging/Sources/ViewerWorkspace/DatabaseWindowHiding.swift',
           'Modules/IsiXImaging/Sources/ViewerWorkspace/ScreenTitles.swift',
           'Horos/Sources/ScreenRolesStore.swift', 'Horos/Sources/DatabaseWindowKeeper.swift',
           'Horos/Sources/DatabaseWindowDuringReading.swift', 'Horos/Sources/DatabaseWindowPlacement.swift',
           f'{PANE}/ScreenRolesPaneView.swift', f'{PANE}/O2ScreensPrefsView.swift',
           'Preference Panes/PaneCatalogTranslation.swift']
# What the application gives the stand-in screens: their lasting identity.
SCREEN_MEMBERS = '''    var displayIdentity: String { (self as? DeskScreen)?.identity ?? "" }
    func displayName() -> String? { localizedName }'''
LANGUAGES = ('ar', 'de', 'en', 'es', 'fr', 'hi', 'it-IT', 'ja-JP', 'ko', 'pt-BR', 'ru', 'zh-Hans')

STAND_INS = r'''
import AppKit
import IsiXPreferences

/// A screen of the test.
final class DeskScreen: NSScreen {
    nonisolated(unsafe) static var desk: [NSScreen] = []
    let identity: String, place: NSRect, name: String
    init(_ identity: String, _ place: NSRect, name: String) { self.identity = identity; self.place = place; self.name = name; super.init() }
    override var frame: NSRect { place }
    override var visibleFrame: NSRect { NSRect(x: place.minX, y: place.minY, width: place.width, height: place.height - 25) }
    override var localizedName: String { name }
    override func isEqual(_ object: Any?) -> Bool { self === object as AnyObject? }
    override var hash: Int { identity.hashValue }
}
extension NSScreen {
SCREEN_MEMBERS
}
extension UserDefaults {
    @objc func screensUsedForViewers() -> [Any]? {
        let excluded = stringArray(forKey: "excluded") ?? []
        return DeskScreen.desk.filter { !excluded.contains($0.displayIdentity) }
    }
    func screen(_ screen: NSScreen?, setIsUsedForViewers used: Bool) {
        guard let id = screen?.displayIdentity else { return }
        set((stringArray(forKey: "excluded") ?? []).filter { $0 != id } + (used ? [] : [id]), forKey: "excluded")
    }
}
@MainActor final class ViewerController: NSWindowController {
    func fullScreenON() -> Bool { false }
}
@MainActor final class Registry { var viewers: [ViewerController]? = [] }
@MainActor final class ProcessGraph {
    let preferences = UserDefaults.standard
    let viewerRegistry = Registry()
    var keeper: DatabaseWindowKeeper?
    var databaseWindowKeeper: DatabaseWindowKeeper { keeper! }
}
@MainActor struct PreferencesSource {
    static let process = PreferencesSource()
    let processGraph = ProcessGraph()
}
'''

MAIN = harness_defaults.SWIFT + r'''
import AppKit
import IsiXPreferences

setvbuf(stdout, nil, _IONBF, 0)
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
var failures = 0
@MainActor func check(_ condition: Bool, _ what: String) { if !condition { failures += 1; print("FAIL: \(what)") } }
@MainActor func spin(_ seconds: TimeInterval = 0.05) { RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds)) }

/// A window that goes where it is told, seen by nobody.
final class DeskWindow: NSWindow {
    override func constrainFrameRect(_ frame: NSRect, to screen: NSScreen?) -> NSRect { frame }
    convenience init(_ frame: NSRect) {
        self.init(contentRect: frame, styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        isReleasedWhenClosed = false; alphaValue = 0; animationBehavior = .none; setFrame(frame, display: false)
    }
}

let laptop = DeskScreen("laptop", NSRect(x: 0, y: 0, width: 1500, height: 950), name: "Built-in Display")
let external = DeskScreen("external", NSRect(x: 1500, y: 0, width: 2500, height: 1400), name: "Reading Monitor")
let graph = PreferencesSource.process.processGraph, defaults = UserDefaults.standard
defaults.register(defaults: ["ReserveScreenForDB": "1"])

@MainActor func identities(_ screens: [NSScreen]) -> [String] { screens.map(\.displayIdentity) }
@MainActor func all(_ view: NSView) -> [NSView] { view.subviews.flatMap { [$0] + all($0) } }
@MainActor func holds(_ screen: NSScreen, _ window: NSWindow) -> Bool { screen.visibleFrame.contains(window.frame) }
/// What the application does when the screens change.
@MainActor func connect(_ screens: [NSScreen], _ window: NSWindow) {
    DeskScreen.desk = screens
    DatabaseWindowPlacement.restore(window, savedFrame: window.frame)
    graph.databaseWindowKeeper.screensChanged()
}
/// A new launch, with the frame the last one saved.
@MainActor func launch(_ saved: NSRect) -> NSWindow {
    let window = DeskWindow(NSRect(x: 100, y: 100, width: 900, height: 600))
    graph.keeper = DatabaseWindowKeeper(processGraph: graph)
    graph.databaseWindowKeeper.start(window, savedFrame: saved)
    return window
}

// MARK: The first launch after an update, and the screens that come and go

@MainActor func scenarios() {
DeskScreen.desk = [laptop, external]
let saved = NSRect(x: 1700, y: 200, width: 1200, height: 800)
var window = launch(saved)
check(window.frame == saved, "the window opens where it was saved")
check(defaults.string(forKey: "DatabaseScreen") == "external", "the first launch takes the screen of the saved frame")
check(identities(graph.databaseWindowKeeper.screens.viewerScreens()) == ["laptop"], "the former reserve keeps the viewers off it")
check(graph.databaseWindowKeeper.screens.reservedDatabaseScreen()?.displayIdentity == "external", "the reserved screen")
check(!defaults.bool(forKey: "ReserveScreenForDB"), "the reserve was converted")

connect([laptop], window)
check(holds(laptop, window), "without its screen the window is within reach")
check(identities(graph.databaseWindowKeeper.screens.viewerScreens()) == ["laptop"], "the viewers have the screen left")
window.setFrameOrigin(NSPoint(x: 40, y: 40))
check(defaults.string(forKey: "DatabaseScreen") == "external", "moving it meanwhile is no choice")
graph.databaseWindowKeeper.save(frame: window.frame)

window = launch(window.frame)
check(holds(laptop, window), "launched without its screen")
check(defaults.string(forKey: "DatabaseScreen") == "external", "a launch without the screen keeps the choice")
let moved = DeskScreen("external", NSRect(x: -2500, y: 100, width: 2500, height: 1400), name: "Reading Monitor")
connect([moved, laptop], window)
check(window.frame == saved.offsetBy(dx: -4000, dy: 100), "the window returns to its place on the screen: \(window.frame)")
check(identities(graph.databaseWindowKeeper.screens.viewerScreens()) == ["laptop"], "the viewers keep their screens")

// An update made away from the desk: the window is moved on the only screen, over two launches, before the saved one is there.
let kept = window
for key in ["DatabaseScreen", "DatabaseScreenPlace", "ReserveScreenForDB", "excluded"] { defaults.removeObject(forKey: key) }
DeskScreen.desk = [laptop]
window = launch(saved)
check(holds(laptop, window), "updated without the saved screen, the window is within reach")
window.setFrameOrigin(NSPoint(x: 60, y: 60))
check(defaults.string(forKey: "DatabaseScreen") == nil, "moving it on the only screen chooses nothing")
let left = window.frame
graph.databaseWindowKeeper.save(frame: left)
window = launch(left)
check(window.frame == left, "it opens where the user left it: \(window.frame)")
connect([laptop, external], window)
check(defaults.string(forKey: "DatabaseScreen") == "external" && window.frame == saved, "the saved screen is the choice once it is there: \(window.frame)")
check(identities(graph.databaseWindowKeeper.screens.viewerScreens()) == ["laptop"], "with the former reserve")
window.orderOut(nil)
window = kept
graph.keeper = DatabaseWindowKeeper(processGraph: graph)
connect([moved, laptop], window)
graph.databaseWindowKeeper.start(window, savedFrame: window.frame)
check(holds(moved, window), "the window of the scenarios is on its screen again: \(window.frame)")

// MARK: Dragged, chosen and shown

window.setFrameOrigin(NSPoint(x: 200, y: 100))
check(defaults.string(forKey: "DatabaseScreen") == "laptop", "a window the user moves takes the choice with it")
graph.databaseWindowKeeper.placeForShowing()
check(window.frame.origin == NSPoint(x: 200, y: 100), "showing it leaves it there")

connect([laptop, external], window)
let pane = ScreenRolesPaneView(frame: NSRect(x: 0, y: 0, width: 623, height: 232))
let holder = DeskWindow(NSRect(x: 0, y: 0, width: 700, height: 300))
holder.contentView?.addSubview(pane)
pane.loadContent()
@MainActor func button(_ label: String) -> NSButton { all(pane).compactMap { $0 as? NSButton }.first { $0.accessibilityLabel() == label }! }
let main = "Built-in Display (main screen)"
@MainActor func states() -> [Bool] {
    [button("Database window on \(main)"), button("Database window on Reading Monitor"),
     button("2D viewers on \(main)"), button("2D viewers on Reading Monitor")].map { $0.state == .on }
}
@MainActor func last() -> NSButton { all(pane).compactMap { $0 as? NSButton }.first { $0.title.hasPrefix("When arranging") }! }
check(states() == [true, false, true, false], "the pane shows the roles: \(states())")
check(!button("2D viewers on \(main)").isEnabled && button("2D viewers on \(main)").accessibilityHelp()?.isEmpty == false, "the last screen of the viewers is kept, and says why")
check(last().isHidden, "no database screen to use last")

button("Database window on Reading Monitor").performClick(nil)
check(states() == [false, true, true, false], "one screen for the database, and the viewers keep theirs: \(states())")
check(holds(external, window), "the window went there: \(window.frame)")
button("2D viewers on Reading Monitor").performClick(nil)
check(states() == [false, true, true, true] && !last().isHidden, "both screens for the viewers: \(states())")
defaults.set(true, forKey: "UseDBScreenAtLast")
check(identities(graph.databaseWindowKeeper.screens.arrangementScreens(windows: 1)) == ["laptop"], "the database screen goes last")
button("2D viewers on \(main)").performClick(nil)
check(states() == [false, true, false, true] && last().isHidden, "database and viewers on the same screen: \(states())")
graph.databaseWindowKeeper.setViewers(false, on: "external")
check(identities(graph.databaseWindowKeeper.screens.viewerScreens()) == ["external"], "the viewers never lose their last screen")
connect([laptop], window)
spin()
NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
spin()
check([button("Database window on \(main)"), button("2D viewers on \(main)")].allSatisfy { $0.state == .on && !$0.isEnabled }, "one screen does both")
connect([laptop, external], window)

// MARK: While 2D viewers are open

@MainActor func viewer() -> ViewerController {
    let controller = ViewerController(window: DeskWindow(NSRect(x: 1600, y: 100, width: 600, height: 500)))
    graph.viewerRegistry.viewers?.append(controller)
    controller.window?.orderFront(nil)
    return controller
}
@MainActor func close(_ controller: ViewerController) {
    graph.viewerRegistry.viewers?.removeAll { $0 === controller }
    controller.window?.close()
}
/// The notification of the window that came to the front, which an application that is never active does not get.
@MainActor func settle() { NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window); spin() }

window.orderFront(nil)
var first = viewer(); settle()
check(window.isVisible, "off, the preference hides nothing")
defaults.set(true, forKey: "HidesDatabaseWindowWhileReading"); settle()
check(!window.isVisible, "turned on with a viewer open")
defaults.set(false, forKey: "HidesDatabaseWindowWhileReading"); settle()
check(window.isVisible, "turned off, the window is back")
close(first); settle()
defaults.set(true, forKey: "HidesDatabaseWindowWhileReading"); settle()
check(window.isVisible, "no viewer, nothing hidden")
first = viewer(); settle()
check(!window.isVisible, "hidden by the first viewer")
let second = viewer(); settle()
close(first); settle(); spin(0.5)
check(!window.isVisible, "one of two closed")
close(second)
let third = viewer(); settle(); spin(0.5)
check(!window.isVisible, "another study in place of the first")
close(third); settle(); spin(0.5)
check(window.isVisible && holds(external, window), "back on its screen after the last one")

// A question put on the window while it is hidden, and a return that other events do not put off.
let questioned = viewer(); settle()
let question = DeskWindow(NSRect(x: 0, y: 0, width: 200, height: 100))
window.beginSheet(question); settle()
check(window.isVisible, "a sheet brings its window out")
window.endSheet(question); question.orderOut(nil); settle()
check(!window.isVisible, "answered, the window goes again")
close(questioned)
for _ in 0..<12 { settle() }
check(window.isVisible, "back after a question, with other windows changing all the time")
let fourth = viewer(); settle()
graph.databaseWindowKeeper.placeForShowing(); window.orderFront(nil); settle()
check(window.isVisible, "called by the user, it stays")
close(fourth); settle(); spin(0.5)
window.orderOut(nil)
let fifth = viewer(); settle(); close(fifth); settle(); spin(0.5)
check(!window.isVisible, "put away by the user, it is not brought back")
holder.orderOut(nil)
}
// Their labels are looked for in English.
if !defaults.bool(forKey: "textsOnly") { scenarios() }

// MARK: The texts of the pane

DeskScreen.desk = [laptop, external, DeskScreen("third", NSRect(x: 4000, y: 0, width: 1400, height: 2400), name: "Reading Monitor")]
defaults.set([String](), forKey: "excluded")
defaults.set("external", forKey: "DatabaseScreen")
graph.keeper = DatabaseWindowKeeper(processGraph: graph)
let folder = ProcessInfo.processInfo.environment["HOROS_PANE_IMAGES"]
let language = Bundle.main.preferredLocalizations.first ?? "en"
let sheet = DeskWindow(NSRect(x: 0, y: 0, width: 663, height: 300))
sheet.appearance = NSAppearance(named: .aqua)
let shown = ScreenRolesPaneView(frame: NSRect(x: 20, y: 20, width: 623, height: 232))
sheet.contentView?.addSubview(shown)
shown.loadContent()
if PaneMirror.isNeeded(), let content = sheet.contentView { PaneMirror.mirror(contentsOf: content) }
for view in all(shown) where !view.isHidden {
    guard let control = view as? NSControl, !control.stringValue.isEmpty || (control as? NSButton)?.title.isEmpty == false else { continue }
    // The names of the screens are of any length: cut in the middle, whole in the tooltip.
    if control.cell?.lineBreakMode == .byTruncatingMiddle {
        check(control.toolTip == control.stringValue, "\(language): the whole name of a screen is its tooltip")
        continue
    }
    let wraps = control.cell?.wraps == true
    let needed = wraps ? control.sizeThatFits(NSSize(width: control.frame.width, height: 1000)).height : control.intrinsicContentSize.width
    check(needed <= (wraps ? control.frame.height : control.frame.width) + 3, "\(language): \(control.stringValue) needs \(needed), has \(control.frame.size)")
    check(control.superview!.bounds.insetBy(dx: -1, dy: -1).contains(control.frame), "\(language): \((control as? NSButton)?.title ?? control.stringValue) is outside at \(control.frame)")
}
if let folder, let content = sheet.contentView, let image = content.bitmapImageRepForCachingDisplay(in: content.bounds) {
    content.cacheDisplay(in: content.bounds, to: image)
    try? image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(language).png"))
}
exit(failures == 0 ? 0 : 1)
'''


def main():
    with tempfile.TemporaryDirectory(prefix='isix-database-window-screen-') as folder:
        work = Path(folder)
        sources = []
        for path in SOURCES:
            copy = work / Path(path).name
            copy.write_text((ROOT / path).read_text(encoding='utf-8').replace('import IsiXImaging\n', '')
                            .replace('NSScreen.screens', 'DeskScreen.desk'), encoding='utf-8')
            sources.append(copy)
        (work / 'StandIns.swift').write_text(STAND_INS.replace('SCREEN_MEMBERS', SCREEN_MEMBERS), encoding='utf-8')
        (work / 'main.swift').write_text(MAIN, encoding='utf-8')
        application = work / 'Roles.app/Contents'
        (application / 'MacOS').mkdir(parents=True)
        (application / 'Info.plist').write_text('<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict>'
                                                '<key>CFBundleExecutable</key><string>Roles</string>'
                                                '<key>CFBundleIdentifier</key><string>test.screen-roles</string>'
                                                '<key>CFBundleDevelopmentRegion</key><string>en</string></dict></plist>', encoding='utf-8')
        for language in LANGUAGES:
            resources = application / f'Resources/{language}.lproj'
            resources.mkdir(parents=True)
            (resources / 'Localizable.strings').write_bytes((ROOT / f'Horos/Resources/{language}.lproj/Localizable.strings').read_bytes())
        program = application / 'MacOS/Roles'
        subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-module-name', 'Roles', *map(str, sources), str(work / 'StandIns.swift'),
                        str(work / 'main.swift'), *isix_modules.module_flags('IsiXPreferences', work),
                        *isix_modules.module_flags('IsiXGeometry', work), '-o', str(program)], check=True, timeout=600)
        failed = []
        for language in LANGUAGES:
            # The checks before the texts read English labels.
            run = subprocess.run([str(program), '-AppleLanguages', f'({language})', *([] if language == 'en' else ['-textsOnly', 'YES'])],
                                 timeout=120, env=os.environ)
            if run.returncode:
                failed.append(language)
        if failed:
            sys.exit(f'FAIL: {", ".join(failed)}')
    print('PASS: the choice of the first launch, a screen away and back, the drag, the pane and its last screen, '
          'the window hidden and shown with none, one and two viewers, and the texts in every language')


if __name__ == '__main__':
    main()
