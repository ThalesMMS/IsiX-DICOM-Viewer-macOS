#!/usr/bin/env python3
"""A study of a node is retrieved once by the history, which says when it fails.

The history retrieves at most five studies at once; a sixth waits for a place.
A study was known to be on its way only once it had its place, and by the
object of the node's answer: a second double click on a study that waited, or
on the object another search of the nodes had made of a study under way, asked
the node for the whole study again.

Compiles DistantStudyRetrieves as it is over stand-ins of the nodes, the
database and the activity threads, with a node that sends each study when it is
told to, and asks for studies as the history (startRetrieve) and the openings
(retrieveNow) do:

- with the five places taken, a study asked for twice is retrieved once, and one
  cancelled while it waits is never asked of the node and may be asked for again
  before any place is free;
- another object with the UID of a study under way asks for nothing, on both
  paths; an opening waits for the retrieve under way;
- a study that arrived may be asked for again; two studies without a UID are two;
- who waits to open a study learns whether the end of its retrieve was explained:
  cancelled by the person, or its failure told.

Every retrieve of the history hid its errors: a node that refused the C-MOVE, as
one that does not know this computer (0xA801) does, left the user with nothing.
With a node that refuses:

- a study the user asked for shows one notice, with the reason; so does one
  that arrived in part (0xB000), and none one that arrived whole;
- studies retrieved by themselves, by an album, the history or an opening, show
  no notice, and one system notification with the reason, once per study until
  it arrives: a search that skips the study, on its way already, changes nothing.

`<git revision>` as an optional argument takes the source of that revision, the
negative control.
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
path = 'Horos/Sources/PatientHistoryList.swift'
revision = sys.argv[1] if len(sys.argv) > 1 else None
source = ((root / path).read_text(encoding='utf-8') if revision is None else
          subprocess.run(['git', '-C', str(root), 'show', f'{revision}:{path}'], capture_output=True, check=True).stdout.decode('utf-8'))
retrieves = source[source.index('final class DistantStudyRetrieves: Sendable {'):]
node = (root / 'Horos/Sources/DCMTKQueryNode.swift').read_text(encoding='utf-8')
network = (root / 'Horos/Sources/DCMTKQueryNode+Network.swift').read_text(encoding='utf-8')
shared = node[node.index('final class QueryNodeShared<Value>'):node.index("/// A node of the Query window's results")]
if revision is None:
    # The node keeps every failure it would notify of, its listing's too, for
    # the notification of the retrieve, with what the C-MOVE and C-GET answered.
    for at in range(1, network.count('Self.applicationNotices.notify(') + 1):
        before = network.split('Self.applicationNotices.notify(')[at - 1].rstrip()
        if at <= 2 and not before.endswith('} else if !keepQuietly(response) {'):
            sys.exit('FAIL: a failure of a retrieve nobody asked for by hand is notified by itself')
    if network.count('ofTransfer: true)') != 4 or 'node.quietFailure = quietFailure' not in node[node.index('func sibling<'):]:
        sys.exit('FAIL: a retrieve nobody asked for by hand does not keep what failed in it')

STUBS = r'''
import AppKit
import Synchronization

struct Handed<Value>: @unchecked Sendable { let value: Value }
struct Notices {
    static let notified = Mutex<[String]>([])
    func notify(title: String, description: String, name: String) { Notices.notified.withLock { $0.append(description) } }
}
class DCMTKQueryNode: NSObject, @unchecked Sendable {
    static let applicationNotices = Notices()
    var isAutoRetrieve = false, lastRetrieveIncomplete = false, lastRetrieveMissing = -1
    var quietFailure: QueryNodeShared<String?>?
    var incompleteRetrieveReason: String { (quietFailure?.current ?? nil) ?? "no reason" }
    @objc func name() -> String! { nil }
    @objc func theDescription() -> String! { "" }
}
final class DCMTKStudyQueryNode: DCMTKQueryNode, @unchecked Sendable {
    let uidValue: String?
    init(_ uid: String?) { uidValue = uid }
    @objc func studyInstanceUID() -> String! { uidValue }
    override func name() -> String! { "STUDY^" + (uidValue ?? "") }
}
final class DistantQueryNode: @unchecked Sendable {
    let node: DCMTKStudyQueryNode
    init(_ node: DCMTKStudyQueryNode) { self.node = node }
}
@MainActor final class WaitRendering {
    init(_ text: String) {}
    func showWindow(_ sender: Any?) {}
    func close() {}
}
enum BrowserObjC { static func singularPlural(_ count: Int, _ one: String, _ many: String) -> String { one } }
final class DicomDatabase {
    func privateQueueIndependentDatabase() -> Any? { nil }
    func performBlockAndWait(_ body: () -> Void) { body() }
    func waitForCompressThread() -> Bool { false }
}
struct ProcessGraph { let activeLocalDatabase: DicomDatabase? = nil }
struct PreferencesSource { static let process = PreferencesSource(); let processGraph = ProcessGraph() }
struct DatabaseIngest { static let process = DatabaseIngest(); func importQueueNow(in database: DicomDatabase?) -> Int { 0 } }
struct ListenerCompressionSuspension { static let shared = ListenerCompressionSuspension(); func whileWorking(_ body: () -> Void) { body() } }
extension Thread { @objc var status: String? { get { nil } set {} } }

/// Each work on a thread of its own, in the order they were started.
enum ActivityThread {
    static let threads = Mutex<[Thread]>([])
    static func run(name: String, configure: @Sendable (Thread) -> Void = { _ in }, _ body: @escaping @Sendable () -> Void) async {
        await withCheckedContinuation { continuation in
            let thread = Thread { body(); continuation.resume() }
            configure(thread)
            threads.withLock { $0.append(thread) }
            thread.start()
        }
    }
}

/// The node: each study it is asked for, which arrives when it is let go.
enum QueryController {
    static let asked = Mutex<[String]>([])
    static let released = Mutex<Set<String>>([])
    /// What the node answers to the C-MOVE of a study it does not send whole.
    static let refused = Mutex<[String: String]>([:])
    /// The studies on their way by another automatic retrieve, which are not asked for.
    static let underWay = Mutex<Set<String>>([])
    /// The notices shown.
    static let notices = Mutex<[String]>([])
    static func retrieveStudies(_ studies: [Any]!, showErrors: Bool, checkForPreviousAutoRetrieve: Bool) {
        for case let study as DCMTKStudyQueryNode in studies {
            let uid = study.uidValue ?? "none"
            if checkForPreviousAutoRetrieve && underWay.withLock({ $0.contains(uid) }) { continue }
            asked.withLock { $0.append(uid) }
            while !released.withLock({ $0.contains(uid) }) && !Thread.current.isCancelled { Thread.sleep(forTimeInterval: 0.01) }
            let refusal = refused.withLock { $0[uid] }
            study.lastRetrieveIncomplete = refusal != nil
            study.lastRetrieveMissing = refusal == nil ? 0 : 1
            if let refusal, showErrors { notices.withLock { $0.append(refusal) } }
            if let refusal, !showErrors { study.quietFailure?.modify { $0 = refusal } }
        }
    }
}
'''

DRIVER = r'''
var failures: [String] = []
func check(_ condition: Bool, _ message: String) { if !condition { failures.append(message) } }
func times(_ uid: String) -> Int { QueryController.asked.withLock { $0.filter { $0 == uid }.count } }
/// Lets the main actor and the threads work until `done`, five seconds at most.
@MainActor @discardableResult func wait(_ seconds: Double = 5, until done: () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while !done() {
        if Date() > end { return false }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return true
}
/// Time for a second request to reach the node, if there is one.
@MainActor func settle() async { try? await Task.sleep(for: .milliseconds(500)) }
func release(_ uids: String...) { QueryController.released.withLock { $0.formUnion(uids) } }
/// A retrieve on a thread of its own, as an opening asks for it.
func opening(_ retrieves: DistantStudyRetrieves, _ node: DCMTKStudyQueryNode) -> Handed<Thread> {
    let handed = Handed(value: node)
    let thread = Thread { retrieves.retrieveNow(handed.value) }
    thread.start()
    return Handed(value: thread)
}

@main struct Main {
    @MainActor static func main() async {
        let retrieves = DistantStudyRetrieves()

        // The five places taken.
        for i in 1...5 { retrieves.startRetrieve(DCMTKStudyQueryNode("1.\(i)"), showGUI: false) }
        await wait { (1...5).allSatisfy { times("1.\($0)") == 1 } }

        // A sixth study, asked for twice while it waits, once through another object.
        let sixth = DCMTKStudyQueryNode("1.6")
        retrieves.startRetrieve(sixth, showGUI: false)
        check(retrieves.isRetrieving(studyInstanceUID: "1.6"), "a study that waits for a place is not known to be on its way")
        retrieves.startRetrieve(sixth, showGUI: false)
        retrieves.startRetrieve(DCMTKStudyQueryNode("1.6"), showGUI: false)

        // A seventh, cancelled in Activity while it waits, then asked for again.
        await wait { ActivityThread.threads.withLock { $0.count } >= 6 }
        let before = ActivityThread.threads.withLock { $0.count }
        retrieves.startRetrieve(DCMTKStudyQueryNode("1.7"), showGUI: false)
        await wait { ActivityThread.threads.withLock { $0.count } > before }
        ActivityThread.threads.withLock { _ = $0.last?.cancel() }
        check(await wait(2) { !retrieves.isRetrieving(studyInstanceUID: "1.7") }, "a retrieve cancelled while it waits keeps its study until a place is free")
        check(times("1.7") == 0, "a retrieve cancelled while it waits asked the node")
        check(retrieves.endWasExplained(studyInstanceUID: "1.7"), "a cancelled retrieve would be told to have brought nothing")
        retrieves.startRetrieve(DCMTKStudyQueryNode("1.7"), showGUI: false)
        check(retrieves.isRetrieving(studyInstanceUID: "1.7"), "a retrieve cancelled while it waited cannot be asked for again")
        check(!retrieves.endWasExplained(studyInstanceUID: "1.7"), "a study asked for again keeps the end of its earlier retrieve")

        release("1.1", "1.2", "1.3")
        await wait { times("1.6") > 0 && times("1.7") > 0 }
        await settle()
        check(times("1.6") == 1, "a study asked for three times while it waited was retrieved \(times("1.6")) times")
        check(times("1.7") == 1, "a study asked for again after a cancelled wait was retrieved \(times("1.7")) times")

        // Under way: another object of the study, as another search makes, and
        // an opening that needs it.
        retrieves.startRetrieve(DCMTKStudyQueryNode("1.4"), showGUI: false)
        let waiting = opening(retrieves, DCMTKStudyQueryNode("1.4"))
        await settle()
        check(times("1.4") == 1, "another object of a study under way had it retrieved \(times("1.4")) times")
        check(!waiting.value.isFinished, "an opening does not wait for the retrieve under way of the study it needs")
        release("1.4")
        check(await wait { waiting.value.isFinished }, "an opening goes on waiting for a retrieve that has ended")
        check(times("1.4") == 1, "an opening retrieved again the study it had waited for")

        // Ended: it can be asked for again, on both paths.
        await wait { !retrieves.isRetrieving(studyInstanceUID: "1.4") }
        retrieves.startRetrieve(DCMTKStudyQueryNode("1.4"), showGUI: false)
        check(await wait { times("1.4") == 2 }, "a study that arrived cannot be asked for again")
        await wait { !retrieves.isRetrieving(studyInstanceUID: "1.4") }
        let again = opening(retrieves, DCMTKStudyQueryNode("1.4"))
        check(await wait { again.value.isFinished } && times("1.4") == 3, "an opening does not retrieve a study that no retrieve has")

        // Cancelled while it runs: again too.
        let cancelled = opening(retrieves, DCMTKStudyQueryNode("1.8"))
        await wait { times("1.8") == 1 }
        cancelled.value.cancel()
        check(await wait { !retrieves.isRetrieving(studyInstanceUID: "1.8") }, "a cancelled retrieve keeps its study")

        // Without a UID, each object is a study of its own.
        release("1.5", "1.6", "1.7", "none")
        let nameless = DCMTKStudyQueryNode(nil)
        retrieves.startRetrieve(nameless, showGUI: false)
        retrieves.startRetrieve(nameless, showGUI: false)
        retrieves.startRetrieve(DCMTKStudyQueryNode(""), showGUI: false)
        release("")
        check(await wait { times("none") == 1 && times("") == 1 }, "studies without a UID were taken for one another")
        await settle()
        check(times("none") == 1, "one study without a UID was retrieved \(times("none")) times")

        // Asked for by the user, from a node that refuses the C-MOVE.
        func shown() -> [String] { QueryController.notices.withLock { $0 } }
        func notified() -> [String] { Notices.notified.withLock { $0 } }
        func refuse(_ uid: String, _ answer: String?) { QueryController.refused.withLock { $0[uid] = answer } }
        release("2.1", "2.2", "2.3", "3.1", "3.2", "3.3", "3.4")
        refuse("2.1", "0xA801"); refuse("2.2", "0xB000")
        for (uid, expected) in [("2.1", ["0xA801"]), ("2.2", ["0xA801", "0xB000"]), ("2.3", ["0xA801", "0xB000"])] {
            retrieves.startRetrieve(DCMTKStudyQueryNode(uid), showGUI: false)
            await wait { times(uid) == 1 && !retrieves.isRetrieving(studyInstanceUID: uid) }
            check(retrieves.endWasExplained(studyInstanceUID: uid) == (uid != "2.3"), "whether the end of the retrieve of \(uid) was explained")
            check(shown() == expected, "after the user asked for \(uid) the notices are \(shown()), not \(expected)")
        }
        check(notified().isEmpty, "what the user asked for is notified as well: \(notified())")

        // Retrieved by themselves: an album's, twice as the searches ask again, then an opening's.
        func byThemselves(_ uids: String...) async {
            let studies = Handed(value: uids.map { DCMTKStudyQueryNode($0) } as [Any])
            let thread = Thread { retrieves.autoretrieveNow(studies.value) }
            thread.start()
            let ending = Handed(value: thread)
            await wait { ending.value.isFinished }
        }
        refuse("3.1", "0xA801")
        await byThemselves("3.1", "3.2")
        check(notified() == ["STUDY 3.1\n0xA801"], "a study retrieved by itself and refused is notified as \(notified())")
        await byThemselves("3.1", "3.2")
        check(notified().count == 1, "a study refused each time the nodes are searched is notified \(notified().count) times")
        QueryController.underWay.withLock { $0 = ["3.1"] }
        await byThemselves("3.1")
        QueryController.underWay.withLock { $0 = [] }
        await byThemselves("3.1")
        check(notified().count == 1, "a study refused again after a search that did not ask for it is notified \(notified().count) times")
        refuse("3.1", nil)
        await byThemselves("3.1")
        check(notified().count == 1, "a study that arrived whole is notified")
        refuse("3.1", "0xA801"); refuse("3.3", "0xA801")
        await byThemselves("3.1", "3.2", "3.3")
        check(notified().count == 2 && notified().last?.contains("STUDY 3.1") == true && notified().last?.contains("STUDY 3.3") == true
              && notified().last?.contains("STUDY 3.2") == false, "two studies refused together are notified as \(notified())")
        refuse("3.4", "0xA801")
        let refusedOpening = opening(retrieves, DCMTKStudyQueryNode("3.4"))
        await wait { refusedOpening.value.isFinished }
        check(notified().count == 3, "a study an opening needed and the node refused is notified \(notified().count - 2) times")
        check(shown().count == 2, "a study retrieved by itself shows a notice: \(shown())")

        for failure in failures { print("FAIL: " + failure) }
        if failures.isEmpty { print("ok") }
        exit(failures.isEmpty ? 0 : 1)
    }
}
'''

with tempfile.TemporaryDirectory(prefix='horos-history-retrieves-') as directory:
    work = Path(directory)
    (work / 'Retrieves.swift').write_text(STUBS + '\n' + shared + '\n' + retrieves, encoding='utf-8')
    (work / 'Driver.swift').write_text('import Foundation\nimport Synchronization\n' + DRIVER, encoding='utf-8')
    built = subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', '-swift-version', '5', '-target', 'arm64-apple-macos15.0',
                            str(work / 'Retrieves.swift'), str(work / 'Driver.swift'), '-o', str(work / 'test')], capture_output=True, text=True)
    if built.returncode:
        sys.exit('FAIL: the harness does not compile\n' + built.stderr[-5000:])
    run = subprocess.run([str(work / 'test')], capture_output=True, text=True, timeout=120)
    if run.returncode or not run.stdout.strip().endswith('ok'):
        sys.exit((run.stdout[-6000:] + run.stderr[-1500:]).strip() or 'FAIL: the harness stopped')
print('PASS: a study of the history is retrieved once however often it is asked for, and again once its retrieve ended or was cancelled; '
      'a refusal shows one notice to who asked for it, and one notification for what is retrieved by itself')
