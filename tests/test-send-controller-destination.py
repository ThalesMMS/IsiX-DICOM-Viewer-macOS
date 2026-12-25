#!/usr/bin/env python3
"""The Send sheet sends to the node its menu shows when the list changes under it.

A computer that starts or stops announcing itself on the network, or an edit of
the nodes in the settings, changes the list of destinations of an open sheet.
The sheet kept the place of the choice in the list, while its menu followed the
title: the images went to the node that took the place of the one shown.

SendController.swift is compiled as it is over the doubles of
send_controller_harness.py, with a menu, an address, a syntax list and a Send
button for those of the nib, and is told of each change as the application
tells it (DCMNetServicesDidChange):
- inserted: a node appears before the DICOMweb node chosen;
- removed: the node before the DIMSE node chosen goes;
- syntax: the syntax set in the sheet stays when another node appears, and
  follows the node's own when that changes;
- gone: the node chosen goes: no node is shown, Send is disabled and does
  nothing until another node is chosen, even when the first comes back.
In each, Send then sends to the node shown. Every Send.xib connects the button.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import harness_defaults  # noqa: E402  the harness's preferences stay in its own process
import send_controller_harness as harness  # noqa: E402

ROOT = Path(__file__).resolve().parents[1]

DRIVER = harness_defaults.SWIFT + harness.DRIVER_PRELUDE + r'''
import IsiXDICOMNetwork

UserDefaults.standard.register(defaults: [
    "sendROIs": false, "SendControllerConcurrentThreads": 1, "MaximumSendControllerConcurrentThreads": 4,
    "MaximumSendGlobalControllerConcurrentThreads": 4, "syntaxListOffis": 0, "lastSendServer": 0, "lastSendWhat": 0,
])
_ = NSApplication.shared

func node(_ title: String, _ host: String, syntax: Int = 0) -> DICOMNode {
    DICOMNode(propertyList: ["AETitle": title, "Address": host, "Port": "104", "Description": title, "TransferSyntax": syntax,
                             "Send": true, "Activated": true] as [String: Any])!
}
let web: [String: Any] = ["DICOMwebNode": "7B0E1C9A-0000-4000-8000-000000003083", "AETitle": "DICOMweb", "Description": "web",
                          "Address": "https://pacs.example", "TransferSyntax": 0]
let early = node("EARLY", "10.0.0.1"), kept = node("KEPT", "10.0.0.2", syntax: 1), late = node("LATE", "10.0.0.3", syntax: 13)

var wrong: [String] = []
func check(_ condition: Bool, _ what: String) { if !condition { wrong.append(what) } }

func changed() { NotificationCenter.default.post(name: Notification.Name("DCMNetServicesDidChange"), object: nil) }

var controller: SendController! = SendController(files: images(DicomStudy("P1", "Alpha"), "CT", 1, ["/a1"]))
_ = Unmanaged.passRetained(controller)
let menu = NSPopUpButton(frame: .zero, pullsDown: false), address = NSTextField(string: ""), syntaxes = NSPopUpButton(frame: .zero, pullsDown: false)
let ok = NSButton(title: "Send", target: nil, action: nil)
ok.tag = 1
controller.window = NSWindow()
(controller.newServerList, controller.addressAndPort, controller.syntaxListOffis, controller.sendButton) = (menu, address, syntaxes, ok)
func choose(_ index: Int) {
    menu.selectItem(at: index)
    controller.selectServer(menu)
}
var syntax: Int { UserDefaults.standard.integer(forKey: "syntaxListOffis") }
func shows(_ title: String?, _ text: String, _ step: String) {
    check(menu.titleOfSelectedItem == title, "\(step): the menu shows \(menu.titleOfSelectedItem ?? "nothing")")
    check(address.stringValue == text, "\(step): the address is \(address.stringValue)")
    check(ok.isEnabled == (title != nil), "\(step): Send enabled is \(ok.isEnabled)")
}

let sent: String
switch CommandLine.arguments[1] {
case "inserted":
    (listedNodes, listedWebNodes) = ([kept], [web])
    changed(); choose(1)
    listedNodes = [early, kept, late]
    changed()
    shows("DICOMweb - web", "https://pacs.example/studies", "inserted")
    check(!syntaxes.isEnabled, "a DICOMweb node sends in its own syntax")
    check(UserDefaults.standard.integer(forKey: "lastSendServer") == 3, "the next sheet opens on another node")
    sent = "stow   activity | 7B0E1C9A-0000-4000-8000-000000003083 Alpha | /a1"
case "removed":
    listedNodes = [early, kept, late]
    changed(); choose(1)
    listedNodes = [kept, late]
    changed()
    shows("KEPT - KEPT", "10.0.0.2 : 104", "removed")
    sent = "KEPT@10.0.0.2:104 syntax 1 "
case "syntax":
    listedNodes = [kept]
    changed(); choose(0)
    UserDefaults.standard.set(5, forKey: "syntaxListOffis")
    listedNodes = [early, kept]
    changed()
    check(syntax == 5, "the syntax set for this send became \(syntax)")
    listedNodes = [early, node("KEPT", "10.0.0.2", syntax: 10)]
    changed()
    shows("KEPT - KEPT", "10.0.0.2 : 104", "syntax")
    sent = "KEPT@10.0.0.2:104 syntax 10 "
case "gone":
    listedNodes = [early, kept, late]
    changed(); choose(1)
    listedNodes = [early, late]
    changed()
    shows(nil, "No longer available: choose a destination.", "gone")
    check(controller.server() == nil, "a node is still the destination: \(controller.server() ?? "")")
    controller.endSelectServer(ok)
    listedNodes = [early, kept, late]
    changed()
    shows(nil, "No longer available: choose a destination.", "back")
    controller.endSelectServer(ok)
    check(!finished(within: 0.5) && lines().isEmpty, "something was sent: \(lines())")
    choose(2)
    shows("LATE - LATE", "10.0.0.3 : 104", "chosen again")
    check(syntaxes.isEnabled && syntax == 13, "the syntax of the node chosen is not shown: \(syntax)")
    sent = "LATE@10.0.0.3:104 syntax 13 "
default: exit(64)
}
controller.endSelectServer(ok)
controller = nil
check(finished(within: 10), "the send did not finish")
check(lines().count == 1 && lines()[0].contains(sent), "sent: \(lines())")
for line in wrong { print("WRONG " + line) }
exit(wrong.isEmpty ? 0 : 1)
'''

CASES = {
    'inserted': 'a node that appears before the one chosen does not take its images',
    'removed': 'a node that goes before the one chosen changes nothing',
    'syntax': 'the syntax set for the send stays, and follows the node\'s own',
    'gone': 'a node that left the list gets nothing, nor does another, until one is chosen',
}

failures = []
for nib in sorted((ROOT / 'Horos/Resources').glob('*.lproj/Send.xib')):
    if '<outlet property="sendButton" destination="38"' not in nib.read_text(encoding='utf-8'):
        failures.append(f'{nib.parent.name}/Send.xib does not connect the Send button')
with tempfile.TemporaryDirectory(prefix='horos-send-destination-') as directory:
    try:
        executable = harness.build(directory, (ROOT / 'Horos/Sources/SendController.swift').read_text(encoding='utf-8'), DRIVER, 'send')
    except subprocess.CalledProcessError as error:
        print('FAIL: SendController did not build:', (error.stderr or b'').decode(errors='replace')[-4000:])
        sys.exit(1)
    for case, claim in CASES.items():
        result = harness.run(executable, case, timeout=40)
        if result.returncode == 0:
            print('ok:', claim)
        else:
            failures.append(f'{claim}: {(result.stdout.strip() or result.stderr.strip())[-800:]} (exit {result.returncode})')
if failures:
    for failure in failures:
        print('FAIL:', failure)
    sys.exit(1)
print('PASS: the images go to the node the sheet shows, whatever becomes of the list')
