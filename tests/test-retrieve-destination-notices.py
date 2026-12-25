#!/usr/bin/env python3
"""A retrieve to another node says what does not go there.

With another node chosen in the "Retrieve to" menu, a study of a DICOMweb node
came to this computer, one on the destination itself was not asked for, and a
destination that had left Locations ended the whole batch: each in silence, as
a retrieve that went well.

The window's retrieve, compiled as it is (query_retrieve_harness.py), is asked
for a mixed batch: the question about the DICOMweb studies comes before
anything starts, the others go to the destination whatever the answer, and a
study on the destination is told once with the name of the node. Nothing left
out stays in transfer. A destination that is gone is told with its name, by an
automatic retrieve only in the log.

A study can be on its way to two places at once. In transfer to this computer,
it was not asked for again to another node, nor the other way round, and only
the log said so. Asked for here and to the archive, one after the other, both
run at once, each on a node of its own, and only the one that comes here ends
the viewing of the study. Asked for again to either place, also when its node
reports no number of images, it is not retrieved twice and the user is told
which study and where to.

The automatic retrieve (the members of QueryWindowAutoQueryPorts.swift that
claim and start it, compiled as they are) does not repeat what goes to the same
place, retrieves what only goes to another, and leaves nothing in transfer when
the menu changes between its choice and its start.

The part of -refreshSources that fills the menu, compiled as it is over a real
pop-up button, keeps a chosen destination that left the list or was renamed.

Takes no argument; exits 2 when the toolchain cannot compile the probe.
"""
from pathlib import Path
import sys

from query_retrieve_harness import SOURCES, run

ROOT = Path(__file__).resolve().parents[1]
menu = (ROOT / 'Horos/Sources/QueryController+Query.swift').read_text(encoding='utf-8')
menu = menu[menu.index('// *********** Update Send To popup menu'):menu.index('func servicesDidChange(')]
menu = menu[:menu.index('        captureWindowState()\n    }\n')]

ports = (SOURCES / 'QueryWindowAutoQueryPorts.swift').read_text(encoding='utf-8')
answers = ports[ports.index('final class AutoQueryAnswerNodes'):ports.index('/// Answers of a query, handed')]
claims = ports[ports.index('    func claimTransfer('):ports.rindex('}')]

DRIVER = r'''
import AppKit

_ = NSApplication.shared
var failures = 0
func check(_ condition: Bool, _ message: String) {
    if !condition { print("FAIL: " + message); failures += 1 }
}
let archive = DICOMNode(nodeDescription: "Archive", aeTitle: "ARCHIVE", address: "archive")
let moved = DCMTKQueryNode("moved"), web = DCMTKQueryNode("web", mode: 3), stored = DCMTKQueryNode("stored", host: "archive")
let second = DCMTKQueryNode("second", host: "archive"), webOfArchive = DCMTKQueryNode("webOfArchive", mode: 3, host: "archive")

/// The window's retrieve of `items` to the archive, its thread run to its end.
func retrieve(_ items: [Any], answer: Int = 1, nodes: [DICOMNode] = [archive], showGUI: Bool = true) -> QueryController {
    let window = QueryController()
    window.runs = true
    window.menu = archive
    DICOMNodeService.nodes = nodes
    HorosAlertPanel.shown = []
    HorosAlertPanel.response = answer
    DCMTKQueryNode.told = []
    RetrieveInTransfer.counts = [:]
    window.retrieve(nil, onlyIfNotAvailable: false, forViewing: false, items: items, showGUI: showGUI)
    if !window.started.isEmpty { check(window.ended.wait(timeout: .now() + 10) == .success, "the retrieve does not end") }
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    check(RetrieveInTransfer.counts.isEmpty, "left in transfer: \(RetrieveInTransfer.counts)")
    return window
}

let accepted = retrieve([moved, web, webOfArchive, stored, second])
check(accepted.asked == ["moved", "web", "webOfArchive"] && accepted.sentTo == ["ARCHIVE", "ARCHIVE", "ARCHIVE"], "mixed, accepted: \(accepted.asked)")
check(HorosAlertPanel.shown.count == 1 && HorosAlertPanel.shown[0].contains("Archive") && HorosAlertPanel.shown[0].contains("2 of 5")
      && HorosAlertPanel.shown[0].contains("The others"), "the question: \(HorosAlertPanel.shown)")
check(DCMTKQueryNode.told.count == 1 && DCMTKQueryNode.told[0].hasPrefix("Archive is both"), "on the destination: \(DCMTKQueryNode.told)")

let refused = retrieve([moved, web], answer: 0)
check(refused.asked == ["moved"] && refused.lines == [" \u{2192} Archive"], "mixed, refused: \(refused.asked) \(refused.lines)")
let onlyWeb = retrieve([web])
check(onlyWeb.asked == ["web"] && onlyWeb.sentTo == ["here"] && onlyWeb.lines == [""] && !HorosAlertPanel.shown[0].contains("The others"),
      "only DICOMweb: \(onlyWeb.sentTo) \(onlyWeb.lines) \(HorosAlertPanel.shown)")
check(retrieve([web], answer: 0).started.isEmpty, "refused, a DICOMweb study is retrieved")
check(retrieve([stored]).started.isEmpty && DCMTKQueryNode.told.count == 1 && HorosAlertPanel.shown.isEmpty, "on the destination alone: \(DCMTKQueryNode.told)")
check(retrieve([moved]).asked == ["moved"] && DCMTKQueryNode.told.isEmpty && HorosAlertPanel.shown.isEmpty, "told of a retrieve that goes there")

// Removed or turned off in Locations; renamed, it is the same node.
check(retrieve([moved, web], nodes: []).started.isEmpty && HorosAlertPanel.shown.isEmpty && DCMTKQueryNode.told.count == 1
      && DCMTKQueryNode.told[0].contains("destination Archive is no longer available"), "removed: \(DCMTKQueryNode.told)")
check(retrieve([moved], nodes: [DICOMNode(nodeDescription: "PACS", aeTitle: "ARCHIVE", address: "archive")]).asked == ["moved"], "renamed, it is gone")

// An automatic retrieve, which tells no failure, and a plug-in's, which does.
for shows in [false, true] {
    let window = QueryController()
    window.menu = archive
    window.captureWindowState()
    DICOMNodeService.nodes = []
    DCMTKQueryNode.told = []
    RetrieveInTransfer.counts = [QueryController.transfer(of: moved, to: archive): 12]
    moved.shows = shows
    window.performRetrieve([moved])
    check(window.asked.isEmpty && RetrieveInTransfer.counts.isEmpty && DCMTKQueryNode.told.count == (shows ? 1 : 0),
          "removed, tells \(shows): asked \(window.asked), told \(DCMTKQueryNode.told)")
}

// One study to two places.
DICOMNodeService.nodes = [archive]
let here = DICOMNode(nodeDescription: "Here", aeTitle: "THISMAC", address: "thismac")
for reported in [12, 0] {
    let both = QueryController(), what = "\(reported) images", go = DispatchSemaphore(value: 0), lock = NSLock()
    var askedNodes: [DCMTKQueryNode] = []
    both.runs = true
    both.transfer = { node in lock.withLock { askedNodes.append(node) }; go.wait() }
    (moved.reported, moved.shows) = (reported, true)
    RetrieveInTransfer.counts = [:]
    DCMTKQueryNode.told = []
    func ask(_ destination: DICOMNode?) {
        both.menu = destination
        both.retrieve(nil, onlyIfNotAvailable: false, forViewing: false, items: [moved], showGUI: true)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }
    ask(nil)
    ask(archive)
    check(both.started == ["moved", "moved"] && DCMTKQueryNode.told.isEmpty, "\(what), to two places: started \(both.started), told \(DCMTKQueryNode.told)")
    ask(archive)
    check(both.started.count == 2 && DCMTKQueryNode.told.count == 1 && DCMTKQueryNode.told.last?.contains("retrieved to Archive") == true
          && DCMTKQueryNode.told.last?.contains("DOE moved, CT") == true, "\(what), again to the archive: \(DCMTKQueryNode.told)")
    ask(nil)
    // This computer's own entry among the nodes is this computer.
    ask(here)
    check(both.started.count == 2 && DCMTKQueryNode.told.count == 3 && DCMTKQueryNode.told.dropFirst().allSatisfy { $0.contains("to this computer") },
          "\(what), again here: \(DCMTKQueryNode.told)")
    check(lock.withLock { askedNodes.count == 2 && askedNodes[0] !== askedNodes[1] && askedNodes.contains { $0 === moved } },
          "\(what): the two do not run at once, each on its node")
    for _ in 0..<2 { go.signal() }
    for _ in 0..<2 { check(both.ended.wait(timeout: .now() + 10) == .success, "\(what): a retrieve does not end") }
    check(Set(both.sentTo) == ["here", "ARCHIVE"] && RetrieveInTransfer.counts.isEmpty, "\(what): to \(both.sentTo), left \(RetrieveInTransfer.counts)")
    check(both.settled.filter { !$0.hasPrefix(" ") } == ["moved ended"], "\(what): the viewing ended \(both.settled)")
}
moved.reported = 12

// The automatic retrieve.
struct AutoQueryStudy: Sendable {
    let handle: Int
    init(handle: Int, studyInstanceUID: String, patientID: String?, patient: String?, accessionNumber: String?, modality: String?,
         studyDescription: String?, numberOfImages: Int?, date: Date?, time: Date?) { self.handle = handle }
}
struct AutoQueryInstance {}
extension DCMTKQueryNode {
    func uid() -> String? { uidOfStudy }
    func patientID() -> String? { nil }
    var patientOfCopies: String? { nil }
    func accessionNumber() -> String? { nil }
    func modality() -> String? { nil }
    func date() -> NSDate? { nil }
    func time() -> NSDate? { nil }
}
struct RetrievesStandIn { func run(_ retrieve: () async -> Void) async { await retrieve() } }
struct ApplicationStandIn { func notificationTitle(_ title: String, description: String, name: String) {} }
extension QueryController { var retrieves: RetrievesStandIn { RetrievesStandIn() } }
extension ProcessGraph { var appController: ApplicationStandIn? { nil } }
extension ActivityThread {
    static func run(name: String, configure: @escaping @Sendable (Thread) -> Void, _ body: @escaping @Sendable () -> Void) async {
        await withCheckedContinuation { done in Thread { configure(.current); body(); done.resume() }.start() }
    }
}
ANSWERS
final class Starter: @unchecked Sendable {
    let controller: QueryController, answers = AutoQueryAnswerNodes(), processGraph = ProcessGraph()
    init(_ controller: QueryController) { self.controller = controller }
CLAIMS
}
let auto = QueryController(), starter = Starter(auto), go = DispatchSemaphore(value: 0)
auto.transfer = { _ in go.wait() }
/// Whether an automatic query claims the study, the menu at `destination`; it is started when the menu shows `then`.
func claims(_ destination: DICOMNode?, then: DICOMNode?) -> Bool {
    starter.answers.forgetAll()
    let chosen = starter.answers.study(of: moved), done = DispatchSemaphore(value: 0)
    auto.windowState.sendToNode = destination
    nonisolated(unsafe) var claimed = false
    Task.detached {
        claimed = await starter.claimTransfer(of: chosen, expectedFiles: 12)
        await MainActor.run { auto.windowState.sendToNode = then }
        if claimed { await starter.startRetrieve(of: [chosen], for: AutoQueryInstance()) }
        done.signal()
    }
    while done.wait(timeout: .now()) != .success { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    return claimed
}
RetrieveInTransfer.counts = [:]
check(claims(nil, then: archive) && !claims(nil, then: nil), "the automatic retrieve repeats what is under way")
check(claims(archive, then: nil) && !claims(archive, then: nil), "it leaves out what only goes elsewhere, or repeats it")
let window = QueryController()
DCMTKQueryNode.told = []
window.retrieve(nil, onlyIfNotAvailable: false, forViewing: false, items: [moved], showGUI: true)
RunLoop.main.run(until: Date().addingTimeInterval(0.05))
check(window.started.isEmpty && DCMTKQueryNode.told.count == 1, "the window repeats the automatic retrieve: \(window.started) \(DCMTKQueryNode.told)")
for _ in 0..<2 { go.signal() }
for _ in 0..<200 where !RetrieveInTransfer.withLock({ $0.isEmpty }) { Thread.sleep(forTimeInterval: 0.02) }
check(auto.sentTo == ["here", "ARCHIVE"] && RetrieveInTransfer.counts.isEmpty, "automatic: went to \(auto.sentTo), left \(RetrieveInTransfer.counts)")

// The menu, filled again as the nodes change.
struct PropertyListValue { let text: String? }
extension DICOMNode {
    enum Key { static let description = 0, aeTitle = 1, address = 2, port = 3 }
    subscript(key: Int) -> PropertyListValue? { PropertyListValue(text: [nodeDescription, aeTitle, address, "\(port)"][key]) }
}
extension UserDefaults { static func defaultAEPort() -> Int { 4096 } }
extension QueryController {
    static let destinationAddress = Task<String, Never> { "127.0.0.1" }
    @MainActor func fill(_ sendToPopup: NSPopUpButton?) {
MENU
    }
}
let popup = NSPopUpButton(frame: .zero, pullsDown: false), listing = QueryController()
let twin = DICOMNode(nodeDescription: "Archive", aeTitle: "ARCHIVE", address: "elsewhere"), ward = DICOMNode(nodeDescription: "Ward", aeTitle: "WARD", address: "ward")
let renamed = DICOMNode(nodeDescription: "PACS", aeTitle: "ARCHIVE", address: "archive")
func fill(_ nodes: [DICOMNode]) -> DICOMNode? {
    DICOMNodeService.nodes = nodes
    MainActor.assumeIsolated { listing.fill(popup) }
    return popup.selectedItem?.representedObject as? DICOMNode
}
check(fill([twin, archive, ward]) == nil && popup.indexOfSelectedItem == 0 && popup.numberOfItems == 5, "first filled: \(popup.itemTitles)")
popup.selectItem(at: 3)
check(fill([ward, twin, archive]) == archive && popup.numberOfItems == 5, "in another order, the menu shows \(popup.titleOfSelectedItem ?? "")")
check(fill([twin, ward]) == archive && popup.numberOfItems == 5, "turned off, the menu shows \(popup.titleOfSelectedItem ?? "")")
check(fill([twin, ward]) == archive && popup.numberOfItems == 5, "filled twice without it, the menu shows \(popup.itemTitles)")
check(fill([archive, ward]) == archive && popup.numberOfItems == 4, "on again, the menu shows \(popup.itemTitles)")
check(fill([ward, renamed]) == renamed && popup.numberOfItems == 4, "renamed, the menu shows \(popup.titleOfSelectedItem ?? "")")
popup.selectItem(at: 0)
check(fill([archive]) == nil && popup.numberOfItems == 3, "this computer chosen, the menu shows \(popup.titleOfSelectedItem ?? "")")

if failures > 0 { exit(1) }
print("PASS: a retrieve to another node asks about DICOMweb studies first, tells of its own studies and of a node that is gone, and does not keep a study from coming here")
'''

run(DRIVER.replace('MENU', menu).replace('ANSWERS', answers).replace('CLAIMS', claims))
