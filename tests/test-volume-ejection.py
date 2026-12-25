#!/usr/bin/env python3
"""A volume that is not ejected is said, and keeps its place in the Sources list.

The eject button of a volume threw away the error of the system: with a file of
the disk open in another application the disk stayed mounted, and nothing was
said, so that it could be taken away believing it was ejected. The row was undone
as soon as the system said that the volume was about to go: its scan stopped and
its button went, and neither came back when the volume stayed.

VolumeEjection.swift is compiled as it is, with an unmounter that refuses and one
that ejects, around the members of MountedDatabaseNodeIdentifier that make the
button, eject and undo the row (BrowserController+Sources.swift) and what the
list does with a volume that stays (SourceList.swift), over stand-ins of the
table, the threads and the alert.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

SKIPPED = 2
root = Path(__file__).resolve().parents[1]
sources = root / 'Horos/Sources'
if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(SKIPPED)


def member(name, signature):
    source = (sources / name).read_text(encoding='utf-8')
    if source.count(signature) != 1:
        sys.exit('FAIL: %s has no single %s' % (name, signature))
    at = source.index(signature)
    return source[at:source.index('\n    }\n', at) + 7]


NODE = 'BrowserController+Sources.swift'
eject = member(NODE, 'private func eject() {')
start = 'VolumeEjection.start(volumeAtPath: devicePath ?? "")'
if eject.count(start) != 1:
    sys.exit('FAIL: the eject button does not go through VolumeEjection')
eject = eject.replace(start, 'VolumeEjection.start(volumeAtPath: devicePath ?? "", unmounter: Machine.unmounter, isMounted: { _ in Machine.isMounted })')
members = '\n'.join([member(NODE, 'private func makeUnmountButton() -> NSButton {'), '@objc(_eject:)\n' + member(NODE, 'func _eject(_ sender: Any?) {'), eject,
                     member(NODE, '@MainActor private func ejectionRefused() {'), member(NODE, 'public func willUnmount() {')])

PROBE = r'''
import AppKit
import Synchronization

enum Machine {
    nonisolated(unsafe) static var isMounted = true
    /// What the system does before it answers.
    nonisolated(unsafe) static var refuses = false
    nonisolated(unsafe) static var announces: @Sendable () -> Void = {}
    static let unmounter: VolumeEjection.Unmounter = { _ in
        DispatchQueue.main.sync { announces() }
        if refuses { throw CocoaError(.fileWriteUnknown) }
        isMounted = false
    }
}
enum ActivityThread {
    static func startUnlisted(name: String, _ body: @escaping @Sendable (_ list: @Sendable () -> Void) -> Void) {
        Thread.detachNewThread { body {} }
    }
}
@MainActor enum HorosAlertPanel {
    static var said: [String] = []
    static func runCritical(title: String, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        said.append(title + ": " + message)
        return 1
    }
}
enum DCMPix { static func purgeCachedFiles(ofVolumeAt path: String?) {} }
func autoreleaseLater(_ object: AnyObject?) {}
struct ScannedVolume: @unchecked Sendable { let node: Node }
typealias MountedDatabaseNodeIdentifier = Node

final class Node: NSObject {
    let scanThread = Mutex<Thread?>(nil)
    var _unmountButton: NSButton?
    @MainActor var wasInterrupted = false
    @MainActor weak var sourceList: SourceList?
    var devicePath: String? = "/Volumes/PATIENT"
    override var description: String { "PATIENT" }
    override init() { super.init(); _unmountButton = makeUnmountButton() }
    /// A scan that runs: only its cancellation is looked at.
    func scan() { scanThread.withLock { $0 = Thread {} } }
    var scanIsCancelled: Bool { scanThread.withLock { $0?.isCancelled == true } }
    MEMBERS
}
/// What was annotated on a disc is asked about before it goes: nothing, or the user keeps it here.
@MainActor final class DiscAnnotations {
    var mayGo = true, goOn: (@MainActor @Sendable () -> Void)?
    func mayEject(_ volume: Node, goOn: @escaping @MainActor @Sendable () -> Void) -> Bool { self.goOn = goOn; return mayGo }
}
@MainActor final class SourceList {
    let discAnnotations = DiscAnnotations()
    var removed = 0, analyzed: [String] = []
    func redraw() {}
    func remove(_ volume: Node) { removed += 1 }
    func analyzeVolume(atPath path: String) { analyzed.append(path) }
    STAYS
}

func run(until done: () -> Bool, for limit: TimeInterval = 5) {
    let end = Date(timeIntervalSinceNow: limit)
    while !done() && end.timeIntervalSinceNow > 0 { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02)) }
}
@MainActor func check(_ condition: Bool, _ message: String) {
    if !condition { print("FAIL: " + message); exit(1) }
}
MainActor.assumeIsolated {
    _ = NSApplication.shared
    let message = "PATIENT: Unable to unmount this disk. This disk is probably in used by another application."

    // Refused, after the system said that the volume was about to go.
    var node = Node(), list = SourceList()
    node.sourceList = list
    var going = ScannedVolume(node: node)
    Machine.refuses = true
    Machine.announces = { [going] in going.node.willUnmount() }
    check(node._unmountButton != nil, "a volume has an eject button")
    node._eject(nil)
    run(until: { !HorosAlertPanel.said.isEmpty })
    check(HorosAlertPanel.said == [message], "a refused ejection is said, with the name of the volume: \(HorosAlertPanel.said)")
    check(node._unmountButton?.action == #selector(Node._eject(_:)) && node._unmountButton?.target === node, "the row has its button again")
    check(list.removed == 0 && list.analyzed.isEmpty, "a volume read whole is not read again")

    // The same, with the scan still running.
    node = Node(); list = SourceList(); node.sourceList = list
    node.scan()
    going = ScannedVolume(node: node)
    Machine.announces = { [going] in going.node.willUnmount() }
    HorosAlertPanel.said = []
    node._eject(nil)
    run(until: { !HorosAlertPanel.said.isEmpty })
    check(node.scanIsCancelled && list.removed == 1 && list.analyzed == ["/Volumes/PATIENT"], "a volume whose scan was stopped is read again")

    // Ejected: nothing is said, and the row is left to go.
    node = Node(); list = SourceList(); node.sourceList = list
    going = ScannedVolume(node: node)
    Machine.refuses = false
    Machine.announces = { [going] in going.node.willUnmount() }
    HorosAlertPanel.said = []
    node._eject(nil)
    run(until: { !Machine.isMounted })
    run(until: { false }, for: 0.2)
    check(HorosAlertPanel.said.isEmpty && node._unmountButton == nil && list.analyzed.isEmpty, "a volume ejected goes without a word")

    // With annotations that are copied first, it is ejected only after them.
    node = Node(); list = SourceList(); node.sourceList = list
    list.discAnnotations.mayGo = false
    Machine.isMounted = true
    Machine.announces = {}
    node._eject(nil)
    run(until: { !Machine.isMounted }, for: 0.3)
    check(Machine.isMounted, "a disc is not ejected before its annotations were copied")
    list.discAnnotations.goOn?()
    run(until: { !Machine.isMounted })
    check(!Machine.isMounted, "a disc whose annotations were copied is ejected")

    // Unmounted, and the device not ejected: the volume is gone all the same.
    node = Node(); list = SourceList(); node.sourceList = list
    Machine.refuses = true
    Machine.announces = {}
    node._eject(nil)
    run(until: { false }, for: 0.3)
    check(HorosAlertPanel.said.isEmpty, "a volume that is gone is not said to be there")
    print("PASS: a volume that stays mounted is said by its name, has its button again and is read again if its scan was stopped; one ejected goes without a word")
}
'''.replace('MEMBERS', members).replace('STAYS', member('SourceList.swift', 'func volumeStays(_ volume: MountedDatabaseNodeIdentifier) {'))

with tempfile.TemporaryDirectory(prefix='volume-ejection-') as folder:
    work = Path(folder)
    (work / 'main.swift').write_text(PROBE, encoding='utf-8')
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-suppress-warnings', str(work / 'main.swift'), str(sources / 'VolumeEjection.swift'),
                    str(sources / 'MainActorCallbacks.swift'), '-o', str(work / 'probe')], check=True, timeout=300)
    sys.exit(subprocess.run([str(work / 'probe')], timeout=60).returncode)
