#!/usr/bin/env python3
"""The Send sheet sends the images that were chosen, whatever becomes of the database under it.

The index of a shared database is replaced every two minutes when no viewer
shows it, under an open sheet too. The images chosen are then objects without
data: no path, no series, no patient. The sheet read them only when Send was
clicked, made a batch of no file of them, and the send ended as sent with
nothing said.

SendController.swift is compiled as it is over the doubles of
send_controller_harness.py; the replaced index is images that lost their path,
their series and their marks after the controller was made:
- replaced: the files of both patients go, each patient's under its name;
- replaced-key: "Only key images" still finds the key image;
- no-files: a request whose images have no file says so and sends nothing;
- some-files: the image with a file goes, and the sheet says how many did not;
- incomplete: nothing goes when the user, told that a retrieve left images of
  the study out, does not go on.

"Include ROIs, Comments, Reports" did nothing for a series, sent from its viewer
or from the database: the application keeps those in series of their own, which
the images chosen did not include. With it on, the images take them along:
- companions: a series goes with the ROIs of its images, the annotations and
  the report, and not with the ROIs of another series;
- companions-current: one image goes with its own ROIs, the annotations and the report;
- companions-key: the ROIs follow the images "Only key images" leaves;
- companions-replaced: they go too when the index is replaced under the sheet;
- companions-off: with the box off, the images alone;
- companions-study: a whole study sends each file once;
- companions-asked: a send asked by a plugin or a script takes what it is given.

In a shared database those are files to download, which the sheet did on the main
thread before it showed, with the box off too:
- opening-off: with the box off nothing is read, until it is turned on;
- opening-on: the sheet does not wait for them, and counts them once they came;
- companions-cancelled: cancelled in Activity while they come, nothing is sent.
SendCompanionsSource.swift, which reads them from Core Data, is a double here.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import send_controller_harness as harness  # noqa: E402

ROOT = Path(__file__).resolve().parents[1]

DRIVER = harness.DRIVER_PRELUDE + r'''
import IsiXDICOMNetwork

UserDefaults.standard.register(defaults: [
    "sendROIs": false, "SendControllerConcurrentThreads": 1, "MaximumSendControllerConcurrentThreads": 4,
    "MaximumSendGlobalControllerConcurrentThreads": 4, "syntaxListOffis": 0, "lastSendServer": 0, "lastSendWhat": 0,
])
_ = NSApplication.shared
listedNodes = [DICOMNode(propertyList: ["AETitle": "PACS", "Address": "10.0.0.1", "Port": "104", "Description": "PACS",
                                        "TransferSyntax": 0, "Send": true, "Activated": true] as [String: Any])!]

/// The sheet over `chosen`, `meanwhile` while it is open, then a click on Send.
func sheet(_ chosen: [DicomImage], what: Int32 = 0, meanwhile: () -> Void = {}) {
    let controller = SendController(files: chosen)
    _ = Unmanaged.passRetained(controller)
    controller.window = NSWindow()
    controller.setKeyImageIndex(what)
    controller.readCompanions()
    meanwhile()
    let ok = NSButton(title: "Send", target: nil, action: nil)
    ok.tag = 1
    controller.endSelectServer(ok)
}
/// The index the images belong to is replaced by a new one.
func replaceIndex(of images: [DicomImage]) {
    for image in images { (image.path, image.series, image.isKeyImage) = (nil, nil, false) }
}
/// "<patient>: <files>" of each association, then each alert.
func outcome() -> [String] {
    lines().map { line in
        let fields = line.dropFirst(7).components(separatedBy: " | ")
        return line.hasPrefix("store") ? "\(fields[0]): \(fields[2])" : line
    }.sorted()
}

/// A sheet that opened over `chosen`, and stays open.
func opened(_ chosen: [DicomImage]) -> SendController {
    let controller = SendController(files: chosen)
    controller.window = NSWindow()
    controller.readCompanions()
    return controller
}
func waits(until condition: () -> Bool, atMost seconds: TimeInterval = 5) -> Bool {
    let deadline = Date(timeIntervalSinceNow: seconds)
    while !condition(), Date() < deadline {
        autoreleasepool { _ = RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.02)) }
    }
    return condition()
}
func readings() -> [String] { recordLock.lock(); defer { recordLock.unlock() }; return companionReadings }
func check(_ condition: Bool, _ what: String) {
    if !condition { print("\(what); readings \(readings())"); exit(1) }
}

let a = images(DicomStudy("P1", "Alpha"), "CT", 1, ["/a1", "/a2"]), b = images(DicomStudy("P2", "Beta"), "CT", 1, ["/b1"])
// The SRs of the study: the ROIs of each of its images and of one of another series, its annotations, its report.
let alpha = a[0].series.study!
let rois = images(alpha, "OsiriX ROI SR", 5002, ["/roi-a1", "/roi-a2", "/roi-other"])
let annotations = images(alpha, "OsiriX Annotations SR", 5004, ["/notes"]), report = images(alpha, "OsiriX Report SR", 5003, ["/report"])
let app = rois + annotations + report
for (index, uid) in ["1.1", "1.2", "1.9"].enumerated() {
    if index < 2 { a[index].uid = uid }
    rois[index].comment = "\(uid)-0"
}
b[0].uid = "2.1"
func withCompanions(_ on: Bool = true) {
    UserDefaults.standard.register(defaults: ["sendROIs": on])
    alpha.rois = rois[0].series
    alpha.rois.images = Set(rois)
    (alpha.annotations, alpha.report) = (annotations[0], report[0])
}
let expected: [String]
switch CommandLine.arguments[1] {
case "replaced":
    sheet(a + b + a) { replaceIndex(of: a + b) }
    expected = ["Sending... Alpha: /a1,/a2", "Sending... Beta: /b1"]
case "replaced-key":
    a[1].isKeyImage = true
    sheet(a + b, what: 1) { replaceIndex(of: a + b) }
    expected = ["Sending... Alpha: /a2"]
case "no-files":
    replaceIndex(of: a + b)
    sheet(a + b)
    expected = ["alert  DICOM Send | Nothing was sent: the files of the selected images are not available. "
                + "If they are in a shared database, check that it is connected, then select the images again."]
case "some-files":
    a[0].path = nil
    sheet(a + b)
    expected = ["Sending... Alpha: /a2", "Sending... Beta: /b1",
                "alert  DICOM Send | Images not sent because their files are not available: 1 of 3. The others are being sent."]
case "incomplete":
    goesOnIncomplete = false
    // The click's own pool gives the controller back, as an event's does.
    autoreleasepool { sheet(a + b) }
    expected = []
case "companions":
    withCompanions()
    sheet(a + b)
    expected = ["Sending... Alpha: /a1,/a2,/roi-a1,/roi-a2,/notes,/report", "Sending... Beta: /b1"]
case "companions-current":
    withCompanions()
    sheet([a[1]])
    expected = ["Sending... Alpha: /a2,/roi-a2,/notes,/report"]
case "companions-key":
    withCompanions()
    a[0].isKeyImage = true
    sheet(a, what: 1)
    expected = ["Sending... Alpha: /a1,/roi-a1,/notes,/report"]
case "companions-replaced":
    withCompanions()
    sheet([a[0]]) { replaceIndex(of: a + app) }
    expected = ["Sending... Alpha: /a1,/roi-a1,/notes,/report"]
case "companions-off":
    withCompanions(false)
    sheet(a)
    expected = ["Sending... Alpha: /a1,/a2"]
case "opening-off":
    withCompanions(false)
    autoreleasepool {
        let controller = opened(a)
        check(!waits(until: { !readings().isEmpty }, atMost: 0.3) && controller.numberFiles() == "2", "read with the box off")
        withCompanions()
        controller.observeValue(forKeyPath: "values.sendROIs", of: NSUserDefaultsController.shared, change: nil, context: nil)
        check(waits(until: { controller.numberFiles() == "6" }), "not read once the box is on")
        withCompanions(false)
        controller.observeValue(forKeyPath: "values.sendROIs", of: NSUserDefaultsController.shared, change: nil, context: nil)
        check(controller.numberFiles() == "2" && readings() == ["worker"], "counted with the box off")
    }
    expected = []
case "opening-on":
    withCompanions()
    companionGate = DispatchSemaphore(value: 0)
    autoreleasepool {
        let controller = opened(a)
        check(waits(until: { readings() == ["worker"] }) && controller.numberFiles() == "2", "the sheet waits for them")
        companionGate?.signal()
        check(waits(until: { controller.numberFiles() == "6" }), "not counted once they came")
    }
    expected = []
case "companions-cancelled":
    withCompanions()
    companionGate = DispatchSemaphore(value: 0)
    sheet(a)
    check(waits(until: { !ThreadsManager.listed.isEmpty && readings().count == 2 }), "the send is not listed in Activity")
    ThreadsManager.cancelAll()
    for _ in 0..<2 { companionGate?.signal() }
    expected = []
case "companions-study":
    withCompanions()
    sheet(a + app)
    expected = ["Sending... Alpha: /a1,/a2,/roi-a1,/roi-a2,/roi-other,/notes,/report"]
case "companions-asked":
    withCompanions()
    SendController.sendFiles(a, toNode: listedNodes[0].propertyList)
    expected = ["Sending... Alpha: /a1,/a2"]
default: exit(64)
}
let done = finished(within: 10), got = outcome()
if !done || got != expected { print("finished \(done): \(got)") }
exit(done && got == expected ? 0 : 1)
'''

CASES = {
    'replaced': 'the files chosen go when the index is replaced under the sheet, each patient\'s under its name',
    'replaced-key': 'the key images are still told after the index is replaced',
    'no-files': 'a request without a file says so and sends nothing',
    'some-files': 'the images without a file are counted, and the others go',
    'incomplete': 'a study with images missing stays when the user does not go on',
    'companions': 'a series takes the ROIs of its images, the annotations and the report of the study',
    'companions-current': 'one image takes its own ROIs, the annotations and the report',
    'companions-key': 'the ROIs follow the key images',
    'companions-replaced': 'they go when the index is replaced under the sheet',
    'companions-off': 'with the box off the images go alone',
    'opening-off': 'the sheet reads nothing of them while the box is off',
    'opening-on': 'the sheet opens without waiting for them, and counts them once they came',
    'companions-cancelled': 'nothing goes when the send is cancelled while they come',
    'companions-study': 'a whole study sends each file once',
    'companions-asked': 'a send a plugin or a script asks for takes what it is given',
}

failures = []
with tempfile.TemporaryDirectory(prefix='horos-send-selection-') as directory:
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
print('PASS: what was chosen is what is sent, and what cannot be sent is said')
