#!/usr/bin/env python3
"""The burn window says the size again when a burn is given up before it starts.

Burn clears the size. Cancelling the save panel of a disc image, the password
or the fields to anonymize left it blank, with the window waiting. The size
stays out only once the burn thread starts.

-burn: is compiled as it is, over doubles of the panels and of the thread.

`<git revision>` as an optional argument reads the source from that revision,
the negative control.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
path = 'Horos/Sources/BurnerWindowController.swift'
text = (root / path).read_text() if len(sys.argv) < 2 else subprocess.check_output(['git', '-C', str(root), 'show', f'{sys.argv[1]}:{path}']).decode()
start = text.index('    public func burn(_ sender: Any?)')
burn = text[start:text.index('\n    }\n', start)] + '\n    }\n'

SOURCE = r'''
import AppKit
import UniformTypeIdentifiers

enum Destination: Int { case disc, usb, image }
let USBKey = Destination.usb, DMGFile = Destination.image
/// What the user answers.
@MainActor var saves = true, anonymizes = false, encrypts = false, takesPassword = true
@MainActor final class NSSavePanel {
    var canSelectHiddenExtension = false, allowedContentTypes: [UTType] = [], title = "", nameFieldStringValue = ""
    var url: URL? { URL(fileURLWithPath: "/tmp/x.dmg") }
    func runModal() -> NSApplication.ModalResponse { saves ? .OK : .cancel }
}
@MainActor enum HorosAlertPanel {
    static func run(title: String, message: String, defaultButton: String, alternateButton: String?, otherButton: String?) -> Int { 1 }
    static func runCritical(title: String, message: String, defaultButton: String, alternateButton: String?, otherButton: String?) {}
}
enum HorosObjCException { static func caught(_ body: () -> Void) -> NSException? { body(); return nil } }
@MainActor final class IncompleteStudyMarks { static let shared = IncompleteStudyMarks(); func confirmsLeaving(_ rows: [Any], title: String) -> Bool { true } }
struct BurnOptions {
    let anonymized: Bool, encrypted: Bool, destination = DMGFile.rawValue, lacksSupplementaryFolder = false, supplementaryFolderPath = ""
    var includesSupplementaryFolder = false
    @MainActor init(_ preferences: Int) { (anonymized, encrypted) = (anonymizes, encrypts) }
}
struct Documents { enum Choice { case leaveOut, include, cancel }; let count = 0; func choose() -> Choice { .leaveOut } }
struct Cancel { let rawValue = 0 }
let AnonymizationPanelCancel = Cancel()
final class AnonymizationController { func tagsValues() -> [Any]? { [] } }
final class AnonymizationPanel { let end = 0, anonymizationViewController: AnonymizationController? = nil }
@MainActor enum Anonymization {
    static func showPanel(forDefaultsKey key: String, modalFor window: NSWindow?, modalDelegate: Any?, didEnd: Any?, representedObject: Any?) -> AnonymizationPanel? { AnonymizationPanel() }
}
enum AnonymizationIdentityLeft { static func confirm(_ tags: NSArray?, paths: [String], images: [DicomImage?]) -> NSArray? { tags } }
final class DicomImage {}
@MainActor enum ZIPEncryptionChoice {
    static func show(in sheet: NSWindow) {
        // The buttons of the sheet, once its loop runs.
        RunLoop.main.add(Timer(timeInterval: 0.05, repeats: false) { _ in MainActor.assumeIsolated { takesPassword ? NSApp.stopModal() : NSApp.abortModal() } }, forMode: .common)
    }
}
@MainActor final class ThreadsManager {
    static let shared = ThreadsManager(); var started = 0
    static func `default`() -> ThreadsManager! { shared }
    func addThreadAndStart(_ thread: Thread) { started += 1 }
}
struct SourceList { func beginWriting(volumeAtPath path: String) {} }
struct Browser { let sourceList = SourceList() }
struct Graph { let browser = Browser() }
@MainActor func unseen() -> NSWindow {
    let made = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 80, height: 40), styleMask: [.titled], backing: .buffered, defer: false)
    made.isReleasedWhenClosed = false; made.alphaValue = 0
    return made
}
@MainActor final class BurnerWindowController: NSObject {
    var isExtracting = false, isSettingUpBurn = false, burning = false, cancelled = false, buttonsDisabled = false, runBurnAnimation = false
    var includesDocuments = false, writeDMG = false, selectedUSB: UInt = 0, cdName: String?, writeDMGPath: String?, writeVolumePath: String?
    var anonymizationTags: NSArray?, anonymizedFiles: NSMutableArray?, dbObjectsID: NSMutableArray?, browserWindow: Graph? = Graph()
    var password: String? { didSet { if password == "" { password = "a password" } } }
    let preferences = 0, sizeField: NSTextField? = NSTextField(labelWithString: "the size"), nameField: NSTextField? = NSTextField(labelWithString: "NAME")
    let window: NSWindow? = unseen(), passwordWindow: NSWindow! = unseen()
    func removeWorkspace() {}
    func rows(_ rows: [Any]?) -> [Any] { [] }
    func estimateFolderSize(_ sender: Any?) { sizeField?.stringValue = "the size" }
    func mediaContent(anonymized: Bool) -> (files: [Any], dbObjectsID: [Any]?) { (["file"], []) }
    func anonymizableContent(anonymized: Bool) -> (documents: Documents, files: Int)? { nil }
    func volumes() -> [Any] { [] }
    func volumeTakesFiles(_ path: String) -> Bool { true }
    static func burnsWithoutSupplementaryFolder(_ path: String?) -> Bool { true }
    static func volumeErasureQuestion(_ path: String) -> NSAlert { NSAlert() }
    static func erasesVolume(_ answer: NSApplication.ModalResponse) -> Bool { true }
    func burnJob(_ options: BurnOptions) -> NSObject { NSObject() }
    @objc func performBurn(_ job: Any?) {}
BURN
}

NSApplication.shared.setActivationPolicy(.accessory)
var failed = false
let burner = BurnerWindowController()
for (name, answers, starts) in [("the save panel is cancelled", { saves = false }, false), ("the password is cancelled", { encrypts = true; takesPassword = false }, false),
                                ("the fields to anonymize are cancelled", { anonymizes = true }, false), ("nothing is cancelled", {}, true)] as [(String, () -> Void, Bool)] {
    (saves, anonymizes, encrypts, takesPassword) = (true, false, false, true)
    answers()
    ThreadsManager.shared.started = 0
    burner.burn(nil)
    if ThreadsManager.shared.started != (starts ? 1 : 0) || burner.isSettingUpBurn != starts || burner.buttonsDisabled != starts {
        print("FAIL: when \(name), the burn \(starts ? "does not start" : "leaves the window busy")"); failed = true
    }
    if burner.sizeField!.stringValue != (starts ? "" : "the size") { print("FAIL: when \(name), the window says \"\(burner.sizeField!.stringValue)\" as the size"); failed = true }
}
exit(failed ? 1 : 0)
'''

with tempfile.TemporaryDirectory(prefix='isix-burn-size-') as folder:
    folder = Path(folder)
    (folder / 'main.swift').write_text(SOURCE.replace('BURN\n', burn).replace('@MainActor var saves', 'var saves'))
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-suppress-warnings', str(folder / 'main.swift'), '-o', str(folder / 'size')],
                           capture_output=True, text=True)
    if built.returncode:
        print('\n'.join(line for line in built.stderr.splitlines() if 'error:' in line) or built.stderr[-4000:])
        print('FAIL: the burn does not compile')
        sys.exit(1)
    run = subprocess.run([str(folder / 'size')], capture_output=True, text=True, timeout=60)
print(run.stdout, end='')
if run.returncode:
    print(run.stderr[-2000:])
    sys.exit(1)
print('PASS: a burn given up before it starts leaves the window with its size')
