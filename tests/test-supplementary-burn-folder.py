#!/usr/bin/env python3
"""The folder to include in every burned medium is not dropped without a word.

The CD/DVD pane and the burn window turned the option off when the folder was not
there, as when its volume was out: opening or searching the preferences was enough,
and the media went without the folder from then on, also with the volume back. The App
Store edition lost the access to the folder when it quit, because the pane kept only
its path. The pane now keeps the access, leaves the option alone and says beside the
path that the folder is not available; the burn window asks before it makes a medium
without it.

The pane runs compiled as it is in the source, with stand-ins for its nib, for the
open panel, the preferences and the sandbox. So does the question of the burn window;
where the window asks it is read from the source. `<git revision>` as an optional
argument reads the sources of that revision, the negative control.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tests'))
from isix_modules import module_flags  # noqa: E402

revision = sys.argv[1] if len(sys.argv) > 1 else None
failures = []
PANE = 'Preference Panes/OSICDPreferencePane/OSICDPreferencePanePref.swift'
WINDOW = 'Horos/Sources/BurnerWindowController.swift'


def read(path):
    if revision:
        return subprocess.run(['git', '-C', str(root), 'show', f'{revision}:{path}'], capture_output=True, check=True).stdout.decode('utf-8')
    return (root / path).read_text(encoding='utf-8')


window = read(WINDOW)
if re.search(r'set\(false, for: ApplicationPreferences\.burnSupplementaryFolder\)', window):
    failures.append('the burn window still turns the option off')
question = re.search(r'^    private static func burnsWithoutSupplementaryFolder\(.*?^    }\n', window, re.S | re.M)
burn = window[window.index('public func burn(_ sender: Any?)'):window.index('ThreadsManager.default().addThreadAndStart(t)')]
asked = burn.find('if options.lacksSupplementaryFolder {')
if not question or asked < 0 or 'guard Self.burnsWithoutSupplementaryFolder(options.supplementaryFolderPath) else {' not in burn[asked:asked + 200]:
    failures.append('the burn window does not ask before it makes a medium without the folder')
elif asked > burn.index('buttonsDisabled = true'):
    failures.append('the burn window asks after the burn has started')

DRIVER = r'''
import AppKit
import IsiXPreferences
import PreferencePanes

/// In place of the preferences of whoever runs the test.
final class UserDefaults {
    nonisolated(unsafe) static let standard = UserDefaults()
    var values: [String: Any] = [:]
    func string(forKey key: String) -> String? { values[key] as? String }
    func bool(forKey key: String) -> Bool { values[key] as? Bool ?? false }
    func set(_ value: Any?, forKey key: String) { values[key] = value }
}
/// The panel, answered with `chosen`.
final class NSOpenPanel {
    nonisolated(unsafe) static var chosen: URL?
    var canChooseDirectories = false, canChooseFiles = true
    var url: URL? { Self.chosen }
    func begin(completionHandler: @escaping @MainActor (NSApplication.ModalResponse) -> Void) { MainActor.assumeIsolated { completionHandler(Self.chosen == nil ? .cancel : .OK) } }
}
enum SandboxFileAccess {
    nonisolated(unsafe) static var remembered: [String] = []
    nonisolated(unsafe) static var refuses = false
    static func remember(_ url: URL) -> Bool {
        remembered.append(url.path)
        return !refuses
    }
}
nonisolated(unsafe) let status = MainActor.assumeIsolated { NSTextField(labelWithString: "") }
extension NSPreferencePane {
    @MainActor @discardableResult
    func instantiatePaneNib(named name: String, mirrors: Bool = true, topLevelObjects: inout NSArray?) -> Bool {
        if class_getInstanceVariable(type(of: self), "supplementaryFolderStatus") != nil { setValue(status, forKey: "supplementaryFolderStatus") }
        return true
    }
}
/// The alert of the burn window, answered with the button of `answer`.
@MainActor final class NSAlert {
    static var answer = NSApplication.ModalResponse.alertFirstButtonReturn
    static var shown: [String] = []
    var alertStyle = AppKit.NSAlert.Style.informational, messageText = "", informativeText = ""
    var buttons: [String] = []
    func addButton(withTitle title: String) { buttons.append(title) }
    func runModal() -> NSApplication.ModalResponse {
        Self.shown.append(informativeText)
        return Self.answer
    }
}
@MainActor enum Window {
QUESTION
}

func check(_ condition: Bool, _ what: String) { if !condition { print("FAIL: \(what)") } }

let folder = URL(fileURLWithPath: CommandLine.arguments[1])
let there = folder.appendingPathComponent("there"), missing = folder.appendingPathComponent("missing")
let defaults = UserDefaults.standard

MainActor.assumeIsolated {
defaults.values = ["BurnSupplementaryFolder": true, "SupplementaryBurnPath": missing.path]
var pane = OSICDPreferencePanePref(bundle: .main)
check(defaults.bool(forKey: "BurnSupplementaryFolder"), "opening the pane with the folder missing turned the option off")
check(defaults.string(forKey: "SupplementaryBurnPath") == missing.path, "opening the pane changed the path")
check(status.stringValue == "Not available", "the pane does not say that the folder is not available: \(status.stringValue)")

// The volume is back while the preferences are open: the pane says so when it is shown again.
try! FileManager.default.createDirectory(at: missing, withIntermediateDirectories: false)
pane.willSelect()
check(status.stringValue.isEmpty, "a folder that is back is still said not to be available")
check(defaults.bool(forKey: "BurnSupplementaryFolder"), "the option is off with the folder back")
try! FileManager.default.removeItem(at: missing)

NSOpenPanel.chosen = there
pane.chooseSupplementaryBurnPath(nil)
check(SandboxFileAccess.remembered == [there.path], "the access to the chosen folder is not kept: \(SandboxFileAccess.remembered)")
check(defaults.string(forKey: "SupplementaryBurnPath") == there.path, "the chosen folder is not the one to burn")
check(status.stringValue.isEmpty, "the chosen folder is said not to be available")

// An access that cannot be kept, and a panel that is cancelled, leave the folder there was.
SandboxFileAccess.refuses = true
NSOpenPanel.chosen = folder
pane.chooseSupplementaryBurnPath(nil)
NSOpenPanel.chosen = nil
pane.chooseSupplementaryBurnPath(nil)
check(defaults.string(forKey: "SupplementaryBurnPath") == there.path, "a folder whose access is not kept is stored")

// Nobody chose a folder: there is none to miss.
defaults.values = [:]
pane = OSICDPreferencePanePref(bundle: .main)
check(status.stringValue.isEmpty, "an installation without a folder is told that it is missing")

ASKED
}
print("end")
'''
ASKED = r'''
check(!Window.burnsWithoutSupplementaryFolder(missing.path), "Return burns the medium without the folder")
NSAlert.answer = .alertSecondButtonReturn
check(Window.burnsWithoutSupplementaryFolder(missing.path), "the medium cannot be made without the folder")
check(NSAlert.shown.allSatisfy { $0.contains(missing.path) }, "the question does not name the folder")
'''

with tempfile.TemporaryDirectory(prefix='horos-burn-folder-') as directory:
    directory = Path(directory)
    (directory / 'pane.swift').write_text(read(PANE))
    (directory / 'main.swift').write_text(DRIVER.replace('QUESTION', question.group(0).replace('private static', 'static') if question else '')
                                          .replace('ASKED', ASKED if question else ''))
    binary = directory / 'pane'
    built = subprocess.run(['xcrun', '--sdk', 'macosx', 'swiftc', '-suppress-warnings', '-o', str(binary),
                            *module_flags('IsiXPreferences', directory / 'modules'), '-framework', 'PreferencePanes',
                            str(directory / 'pane.swift'), str(directory / 'main.swift'),
                            str(root / 'Horos/Sources/MainActorCallbacks.swift')], capture_output=True, text=True)
    if built.returncode != 0:
        failures.append('the pane does not compile:\n%s' % built.stderr[-2500:])
    else:
        (directory / 'folders/there').mkdir(parents=True)
        run = subprocess.run([str(binary), str(directory / 'folders')], capture_output=True, text=True, timeout=60)
        failures += [line[6:] for line in run.stdout.splitlines() if line.startswith('FAIL: ')]
        if run.returncode != 0 or not run.stdout.endswith('end\n'):
            failures.append('the pane stopped (%d): %s' % (run.returncode, run.stderr[-800:]))

# Every copy of the nib has the text beside the path.
for nib in sorted([*(root / PANE).parent.glob('*.lproj/OSICDPreferencePanePref.xib'), *(root / 'Horos/Resources').glob('*.lproj/OSICDPreferencePanePref.xib')]):
    if 'property="supplementaryFolderStatus" destination="230"' not in nib.read_text(encoding='utf-8'):
        failures.append('%s does not say that the folder is not available' % nib.relative_to(root))

for failure in failures:
    print('FAIL: %s' % failure)
if failures:
    sys.exit(1)
print('ok: a folder that is out leaves the option on and is said, the access to a chosen folder is kept, and a medium without it is asked for')
