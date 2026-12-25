#!/usr/bin/env python3
"""A retrieve of the Query window ends what was begun for it, however it leaves.

A study asked for is recorded as in transfer before the thread of its retrieve
starts, and a double click opens a viewing that waits for its first image. The
end of the retrieve takes both back. A retrieve refused before it asked a node
for anything (the database being rebuilt, or the listener off and every node
needing it) returned without doing so: the viewing went on trying to open the
study every second, and every later retrieve of it stopped at "Already in
transfer".

A retrieve asked for during a rebuild is refused at once and says so, one of the
queue whose turn comes meanwhile says which studies it lost, and a double click
refused because the destination is another node leaves nothing in transfer: each
can be asked for again.

A retrieve of the queue that yields to another one ends no viewing: it resumes,
and ends them once, when its last turn has ended or the user stops it, under
way, in line or while it yields. Ended with the turn, a series given to it
stayed "Transfer interrupted" with every image here.

A double click on a study already in transfer, or in line, starts nothing and
leaves its viewing to the retrieve that brings it, which goes ahead of the
others.

A retrieve of the queue goes where the menu said when it was asked for, in its
first turn and when it resumes, though the menu changed meanwhile;
-performRetrieve: goes where the menu says when it is called.

The members of QueryController+Retrieve.swift that run and end a retrieve are
compiled as they are, with RetrieveQueue.swift and
RetrieveListenerRequirement.swift, over stand-ins of the nodes, of the browser
and of the transfer itself. Both forms of -performRetrieve: are refused for
each reason, then run, and the window's retrieve is asked twice around each
refusal.

Takes no argument; exits 2 when the toolchain cannot compile the probe.
"""
from query_retrieve_harness import run

DRIVER = r'''
import AppKit

_ = NSApplication.shared
var failures = 0
func check(_ condition: Bool, _ message: String) {
    if !condition { print("FAIL: " + message); failures += 1 }
}
func drainMain() { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }

/// What was told of viewings: a call without items tells nothing.
func ends(_ window: QueryController) -> [String] { window.settled.filter { !$0.hasPrefix(" ") } }

let study = DCMTKQueryNode("study"), other = DCMTKQueryNode("other")
let items: [Any] = [study, other]
let archive = DICOMNode(nodeDescription: "Archive", aeTitle: "ARCHIVE"), ward = DICOMNode(nodeDescription: "", aeTitle: "WARD")
let here = DICOMNode(nodeDescription: "Here", aeTitle: "THISMAC")
DICOMNodeService.nodes = [archive, ward, here]

for queued in [false, true] {
    for reason in ["rebuild", "listener", "none"] {
        let window = QueryController(), what = "\(reason), queued \(queued)"
        if reason == "rebuild" { window.workerGraph?.browserDatabase = nil }
        if reason == "listener" { window.workerGraph?.dicomListener.isListening = false }
        RetrieveInTransfer.counts = ["study": 12, "other": 3, "another": 7]
        DCMTKQueryNode.told = []
        if queued {
            window.performRetrieve(items, to: nil, turns: RetrieveQueue.Turns(items), getRefusals: GetBatchRefusal())
        } else {
            window.performRetrieve(items)
        }
        drainMain()
        let refused = reason != "none"
        check(window.asked == (refused ? [] : ["study", "other"]), "\(what): asked \(window.asked)")
        check(RetrieveInTransfer.counts == ["another": 7], "\(what): left in transfer \(RetrieveInTransfer.counts)")
        // The turn of a queued retrieve ends no viewing: the retrieve does.
        check(window.settled == (queued ? [] : [refused ? "study,other cancelled" : "study,other ended"]), "\(what): settled \(window.settled)")
        check(window.deferredCalls.cancelled == (refused && !queued ? items.map(QueryController.checkAndViewName) : []),
              "\(what): the tries to open the study: \(window.deferredCalls.cancelled)")
        check(reason != "rebuild" || DCMTKQueryNode.told.allSatisfy { $0.contains("being rebuilt") && $0.contains("DOE study, CT") && $0.contains("DOE other, CT") },
              "\(what): does not say what was not retrieved: \(DCMTKQueryNode.told)")
        check(DCMTKQueryNode.told.count == (refused ? 1 : 0), "\(what): told \(DCMTKQueryNode.told)")
    }
}

// To another node, the listener of this computer has no part; to this one, by
// its own entry among the nodes, it has.
for (node, goes) in [(archive, true), (here, false)] {
    let window = QueryController()
    window.workerGraph?.dicomListener.isListening = false
    DCMTKQueryNode.told = []
    window.performRetrieve(items, to: node)
    drainMain()
    check(window.asked == (goes ? ["study", "other"] : []) && DCMTKQueryNode.told.count == (goes ? 0 : 1),
          "listener off, to \(node.aeTitle ?? ""): asked \(window.asked), told \(DCMTKQueryNode.told)")
}

// A retrieve that tells no failure is not told of either.
let quiet = QueryController()
quiet.workerGraph?.browserDatabase = nil
DCMTKQueryNode.told = []
study.shows = false
quiet.performRetrieve([study])
drainMain()
check(DCMTKQueryNode.told.isEmpty && quiet.settled == ["study cancelled"], "an automatic retrieve raises a notice during a rebuild")

// Asked for in the window, by a click and by a double click: refused, then
// again with the same number of images.
for viewing in [false, true] {
    for reason in viewing ? ["rebuild", "destination"] : ["rebuild"] {
        let window = QueryController(), what = "\(reason), viewing \(viewing)"
        RetrieveInTransfer.counts = [:]
        HorosAlertPanel.shown = []
        if reason == "rebuild" { window.workerGraph?.browserDatabase = nil } else { window.menu = archive }
        window.retrieve(nil, onlyIfNotAvailable: viewing, forViewing: viewing, items: items, showGUI: true)
        check(window.started.isEmpty && HorosAlertPanel.shown.count == 1, "\(what): started \(window.started), told \(HorosAlertPanel.shown)")
        check(RetrieveInTransfer.counts.isEmpty, "\(what): left in transfer \(RetrieveInTransfer.counts)")
        // Refused before anything was begun, no viewing is said to be interrupted.
        check(window.settled == (reason == "rebuild" ? [] : ["study,other ended"]), "\(what): settled \(window.settled)")
        window.workerGraph?.browserDatabase = DicomDatabase()
        window.menu = nil
        window.retrieve(nil, onlyIfNotAvailable: viewing, forViewing: viewing, items: items, showGUI: true)
        check(window.started == ["study", "other"], "\(what): asked again, it started \(window.started)")
        check(RetrieveInTransfer.counts == ["study": 12, "other": 12], "\(what): in transfer \(RetrieveInTransfer.counts)")
        // What is under way with the same number of images is not asked for twice.
        window.retrieve(nil, onlyIfNotAvailable: viewing, forViewing: viewing, items: items, showGUI: true)
        check(window.started == ["study", "other"], "\(what): asked twice at once, it started \(window.started)")
        // Nor has its viewing ended: the retrieve that brings it ends it.
        check(ends(window) == (reason == "rebuild" ? [] : ["study,other ended"]), "\(what): a viewing ended while its images arrive: \(window.settled)")
    }
}

// A double click on a study the node was asked for before: started while
// something is left to ask for, and also when the node's rules leave out the
// whole study, as that retrieve says why nothing comes.
for (here, rules, satisfied, starts) in [(5, false, false, true), (5, true, false, false), (0, true, false, true), (0, false, true, false)] {
    let window = QueryController(), listed = DCMTKQueryNode("listed")
    listed.retrieveInventory = InventoryStandIn(isSatisfied: satisfied)
    listed.leavesTheRestOut = rules
    window.filesHere = here
    RetrieveInTransfer.counts = [:]
    window.retrieve(nil, onlyIfNotAvailable: true, forViewing: true, items: [listed], showGUI: true)
    check(window.started == (starts ? ["listed"] : []), "\(here) here, left out by rules \(rules), satisfied \(satisfied): started \(window.started)")
}

// Queued, one at a time (in the argument domain: nothing is written).
UserDefaults.standard.setVolatileDomain([RetrieveQueue.modeKey: 1], forName: UserDefaults.argumentDomain)
let queue = RetrieveQueue.shared

/// Runs the retrieve of `items` in the queue as the window does; `during` is
/// called once a transfer is under way, with the retrieve's thread and ticket.
func retrieveQueued(_ window: QueryController, _ items: [Any], during: (Thread, RetrieveQueue.Ticket) -> Void) {
    let ticket = queue.ticket(explicitlyQueued: false), ended = DispatchSemaphore(value: 0)
    let thread = Thread { window.performQueuedRetrieve(items, to: nil, ticket: ticket, status: ""); ended.signal() }
    thread.start()
    Thread.sleep(forTimeInterval: 0.3)
    during(thread, ticket)
    check(ended.wait(timeout: .now() + 10) == .success, "a queued retrieve does not end")
    drainMain()
}
func untilCancelled() { while !Thread.current.isCancelled { Thread.sleep(forTimeInterval: 0.01) } }

let yields = QueryController()
yields.transfer = { _ in if yields.asked.count == 1 { untilCancelled() } }
RetrieveInTransfer.counts = ["study": 12]
retrieveQueued(yields, [study]) { _, _ in
    let ahead = queue.ticket(explicitlyQueued: false)
    check(queue.move(.top, ahead), "nothing to yield to")
    Thread.sleep(forTimeInterval: 0.5)
    check(queue.isRunning(ahead) && yields.asked == ["study"], "it did not yield: \(yields.asked)")
    check(yields.settled.filter { !$0.hasPrefix(" ") }.isEmpty, "the viewings ended while it waits to resume: \(yields.settled)")
    check(RetrieveInTransfer.counts["study"] == 12, "what waits to resume left the transfer")
    queue.finish(ahead)
}
check(yields.asked == ["study", "study"] && ends(yields) == ["study ended"], "yielded, resumed and complete: \(yields.asked) \(ends(yields))")

let stopped = QueryController()
stopped.transfer = { if $0 === other { untilCancelled() } }
retrieveQueued(stopped, items) { thread, _ in thread.cancel() }
check(ends(stopped) == ["study ended", "other cancelled"], "stopped under way: \(ends(stopped))")

let inLine = QueryController(), before = queue.ticket(explicitlyQueued: false)
retrieveQueued(inLine, [study]) { thread, _ in thread.cancel() }
queue.finish(before)
check(inLine.asked.isEmpty && ends(inLine) == ["study cancelled"], "stopped in line: \(inLine.asked) \(ends(inLine))")

let yielding = QueryController()
yielding.transfer = { _ in untilCancelled(); Thread.sleep(forTimeInterval: 0.5) }
retrieveQueued(yielding, [study]) { thread, _ in
    let ahead = queue.ticket(explicitlyQueued: false)
    _ = queue.move(.top, ahead)
    Thread.sleep(forTimeInterval: 0.25)
    thread.cancel()
    Thread.sleep(forTimeInterval: 0.6)
    queue.finish(ahead)
}
check(yielding.asked == ["study"] && ends(yielding) == ["study cancelled"], "stopped while it yields: \(yielding.asked) \(ends(yielding))")

let rebuilt = QueryController()
rebuilt.workerGraph?.browserDatabase = nil
RetrieveInTransfer.counts = ["study": 12]
DCMTKQueryNode.told = []
study.shows = true
retrieveQueued(rebuilt, [study]) { _, _ in }
check(ends(rebuilt) == ["study cancelled"] && RetrieveInTransfer.counts.isEmpty && DCMTKQueryNode.told.count == 1,
      "its turn came during a rebuild: \(ends(rebuilt)) \(RetrieveInTransfer.counts) \(DCMTKQueryNode.told)")

// The rebuild begins while it waits to resume: what had ended is not told as lost.
let half = QueryController()
half.transfer = { if $0 === other { untilCancelled() } }
DCMTKQueryNode.told = []
other.shows = true
retrieveQueued(half, items) { _, _ in
    let ahead = queue.ticket(explicitlyQueued: false)
    _ = queue.move(.top, ahead)
    Thread.sleep(forTimeInterval: 0.5)
    half.workerGraph?.browserDatabase = nil
    queue.finish(ahead)
}
check(ends(half) == ["study ended", "other cancelled"] && DCMTKQueryNode.told.count == 1 && DCMTKQueryNode.told[0].contains("DOE other")
      && !DCMTKQueryNode.told[0].contains("DOE study"), "resumed during a rebuild: \(ends(half)) \(DCMTKQueryNode.told)")

// Each retrieve goes where the menu said when it was asked for: the menu moves
// while it waits, or while it yields to another, and the node may leave Locations.
let changed = QueryController(), third = DCMTKQueryNode("third"), blocking = queue.ticket(explicitlyQueued: false)
changed.runs = true
RetrieveInTransfer.counts = [:]
changed.retrieve(nil, onlyIfNotAvailable: false, forViewing: false, items: [study], showGUI: true)
changed.menu = archive
changed.retrieve(nil, onlyIfNotAvailable: false, forViewing: false, items: [other], showGUI: true)
changed.menu = ward
changed.retrieve(nil, onlyIfNotAvailable: false, forViewing: false, items: [third], showGUI: true)
changed.menu = nil
changed.captureWindowState()
DICOMNodeService.nodes = [here]
var resumed = false
changed.transfer = { if $0.uidOfStudy == "other" && !resumed { resumed = true; untilCancelled() } }
queue.finish(blocking)
Thread.sleep(forTimeInterval: 0.6)
let urgent = queue.ticket(explicitlyQueued: false)
check(queue.move(.top, urgent), "nothing to yield to")
Thread.sleep(forTimeInterval: 0.5)
queue.finish(urgent)
for _ in 0..<3 { check(changed.ended.wait(timeout: .now() + 10) == .success, "a retrieve of the queue does not end") }
check(changed.asked == ["study", "other", "other", "third"] && changed.sentTo == ["here", "ARCHIVE", "ARCHIVE", "WARD"],
      "the menu changed while they waited: \(changed.asked) to \(changed.sentTo)")
check(changed.lines == ["", " \u{2192} Archive", " \u{2192} WARD"], "Activity does not say where they go: \(changed.lines)")
// A double click on a study that waits in the queue: it goes ahead, and its
// viewing lasts until it has come. With another destination it is refused, and
// ends at once.
let waits = QueryController(), under = queue.ticket(explicitlyQueued: false)
waits.runs = true
RetrieveInTransfer.counts = [:]
for item in [study, other] { waits.retrieve(nil, onlyIfNotAvailable: false, forViewing: false, items: [item], showGUI: true) }
waits.retrieve(nil, onlyIfNotAvailable: true, forViewing: true, items: [other], showGUI: true)
check(waits.started == ["study", "other"] && ends(waits).isEmpty, "in line, asked to be seen: started \(waits.started), ended \(ends(waits))")
waits.menu = archive
waits.retrieve(nil, onlyIfNotAvailable: true, forViewing: true, items: [other], showGUI: true)
check(ends(waits) == ["other ended"], "refused for its destination: \(ends(waits))")
queue.finish(under)
for _ in 0..<2 { check(waits.ended.wait(timeout: .now() + 10) == .success, "a retrieve of the queue does not end") }
check(waits.asked == ["other", "study"] && ends(waits) == ["other ended", "other ended", "study ended"], "asked in order \(waits.asked), ended \(ends(waits))")
// A plug-in or the automatic retrieve asks for what the menu shows as it does.
DICOMNodeService.nodes = [archive]
let automatic = QueryController()
automatic.menu = archive
automatic.captureWindowState()
automatic.performRetrieve([study])
check(automatic.sentTo == ["ARCHIVE"], "-performRetrieve: went to \(automatic.sentTo)")
drainMain()

if failures > 0 { exit(1) }
print("PASS: a retrieve refused or run leaves nothing in transfer, ends its viewing once and can be asked for again")
'''

run(DRIVER)
