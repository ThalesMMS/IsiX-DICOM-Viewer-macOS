//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation
import Synchronization
import Testing
@testable import IsiXDICOMNetwork

/// What the user was told, counted from any thread.
private final class Notices: Sendable {
    private let count = Mutex(0)
    var told: Int { count.withLock { $0 } }
    func tell() { count.withLock { $0 += 1 } }
}

/// A node that drops in the middle of a send while `failuresLeft` lasts: the
/// first `arrivesBeforeDrop` files of a try arrive, the rest do not. Then it
/// takes everything. Records the files of each try and each wait.
private actor DroppingNode: DICOMSendTransport {
    var tries: [[String]] = []
    var waits: [Int] = []
    var failuresLeft: Int
    let arrivesBeforeDrop: Int
    let cancelsWait: Bool
    nonisolated let notices = Notices()

    init(failures: Int, arrivesBeforeDrop: Int = 1, cancelsWait: Bool = false) {
        failuresLeft = failures
        self.arrivesBeforeDrop = arrivesBeforeDrop
        self.cancelsWait = cancelsWait
    }

    private func take(_ files: [String]) -> DICOMSendTry {
        tries.append(files)
        guard failuresLeft > 0 else { return DICOMSendTry(outcome: .sent) }
        failuresLeft -= 1
        let notices = self.notices
        return DICOMSendTry(outcome: .failed, unsent: Array(files.dropFirst(arrivesBeforeDrop)), report: { notices.tell() })
    }

    func store(_ part: DICOMStorePart) async -> DICOMSendOutcome {
        let single = take(part.files)
        single.report?()
        return single.outcome
    }

    func tryStore(_ part: DICOMStorePart) async -> DICOMSendTry {
        take(part.files)
    }

    func sendByDICOMweb(_ request: DICOMSendRequest) async -> DICOMSendOutcome {
        .sent
    }

    func trySendByDICOMweb(_ request: DICOMSendRequest) async -> DICOMSendTry {
        take(request.allFiles)
    }

    func sendByDirectTransfer(_ request: DICOMSendRequest) async -> DICOMSendOutcome {
        .failed
    }

    func waitBeforeTry(_ number: Int, of request: DICOMSendRequest, seconds: TimeInterval) async -> Bool {
        #expect(seconds == DICOMSendRetry.interval)
        waits.append(number)
        return !cancelsWait
    }
}

/// A node that never takes a file named "refused", answers one named "warned"
/// with a warning, and loses the connection at each file of `drops`, once: that
/// file and those after it in the part do not arrive. Keeps what it did and what
/// the user was told, in order.
private actor RefusingNode: DICOMSendTransport {
    var log: [String] = []
    var drops: Set<String>
    let cancelsWait: Bool
    nonisolated let notices = Notices()

    init(drops: Set<String>, cancelsWait: Bool = false) {
        self.drops = drops
        self.cancelsWait = cancelsWait
    }

    private func take(_ files: [String]) -> DICOMSendTry {
        log.append("try " + files.joined(separator: " "))
        let lost = files.firstIndex(where: drops.contains) ?? files.count
        if lost < files.count { drops.remove(files[lost]) }
        let refused = files[..<lost].filter { $0.contains("refused") }
        let toTell = files[..<lost].filter { $0.contains("refused") || $0.contains("warned") }
        let unsent = Array(files[lost...])
        var single = DICOMSendTry(outcome: refused.isEmpty && unsent.isEmpty ? .sent : .failed, unsent: unsent)
        if !toTell.isEmpty { single.settled = DICOMSettledFiles(failed: refused.count, detail: toTell.joined(separator: " ")) }
        let notices = self.notices
        if !(toTell.isEmpty && unsent.isEmpty) { single.report = { notices.tell() } }
        return single
    }

    func store(_ part: DICOMStorePart) async -> DICOMSendOutcome { .failed }
    func tryStore(_ part: DICOMStorePart) async -> DICOMSendTry { take(part.files) }
    func sendByDICOMweb(_ request: DICOMSendRequest) async -> DICOMSendOutcome { .failed }
    func trySendByDICOMweb(_ request: DICOMSendRequest) async -> DICOMSendTry { take(request.allFiles) }
    func sendByDirectTransfer(_ request: DICOMSendRequest) async -> DICOMSendOutcome { .failed }

    func tell(_ settled: [DICOMSettledFiles], of request: DICOMSendRequest) async {
        log.append("tell " + settled.map(\.detail).joined(separator: " + "))
    }

    func waitBeforeTry(_ number: Int, of request: DICOMSendRequest, seconds: TimeInterval) async -> Bool {
        log.append("wait")
        return !cancelsWait
    }
}

private let node = DICOMNode(entry: ["AETitle": .string("PACS"), "Address": .string("127.0.0.1"), "Port": .string("104"),
                                     "TLSEnabled": .boolean(false)])

private func request(_ batches: [DICOMSendRequest.Batch], retry: DICOMSendRetry, route: DICOMSendRoute = .cStore)
    -> DICOMSendRequest {
    DICOMSendRequest(destination: node, batches: batches, transferSyntax: 5, compression: 1, route: route,
                     options: DICOMSendOptions(callingAETitle: "ISIX", retry: retry))
}

@Suite struct DICOMSendRetryTests {
    @Test func aSendTriesAgainOnlyTheFilesThatDidNotArrive() async {
        let transport = DroppingNode(failures: 2)
        let sent = request([.init(patientName: "Alpha", files: ["/a1", "/a2", "/a3", "/a4"])], retry: .fiveTimes)
        #expect(await DICOMSendQueue().send(sent, through: transport) == .sent)
        #expect(await transport.tries == [["/a1", "/a2", "/a3", "/a4"], ["/a2", "/a3", "/a4"], ["/a3", "/a4"]])
        #expect(await transport.waits == [2, 3])
        // The tries that failed told nothing: the last one arrived.
        #expect(transport.notices.told == 0)
    }

    @Test func theFailureIsToldOnceWhenTheLastTryFails() async {
        let transport = DroppingNode(failures: 100, arrivesBeforeDrop: 0)
        let sent = request([.init(patientName: "Alpha", files: ["/a1", "/a2"])], retry: .fiveTimes)
        #expect(await DICOMSendQueue().send(sent, through: transport) == .failed)
        #expect(await transport.tries.count == 6)
        #expect(await transport.waits == [2, 3, 4, 5, 6])
        #expect(transport.notices.told == 1)
    }

    @Test func withoutRetryTheFailureIsToldAtOnce() async {
        let transport = DroppingNode(failures: 1)
        let sent = request([.init(patientName: "Alpha", files: ["/a1", "/a2"])], retry: .never)
        #expect(await DICOMSendQueue().send(sent, through: transport) == .failed)
        #expect(await transport.tries.count == 1)
        #expect(await transport.waits.isEmpty)
        #expect(transport.notices.told == 1)
    }

    @Test func cancellingTheWaitStopsTheSendWithoutANotice() async {
        let transport = DroppingNode(failures: 1, cancelsWait: true)
        let sent = request([.init(patientName: "Alpha", files: ["/a1", "/a2"])], retry: .forOneHour)
        #expect(await DICOMSendQueue().send(sent, through: transport) == .cancelled)
        #expect(await transport.tries.count == 1)
        #expect(await transport.waits == [2])
        #expect(transport.notices.told == 0)
    }

    @Test func batchesThatArrivedAreNotSentAgain() async {
        // Each batch is a try of its own part: the first fails after its
        // first file, the second arrives whole.
        let transport = DroppingNode(failures: 1)
        let sent = request([.init(patientName: "Alpha", files: ["/a1", "/a2"]), .init(patientName: "Beta", files: ["/b1"])],
                           retry: .fiveTimes)
        #expect(await DICOMSendQueue().send(sent, through: transport) == .sent)
        #expect(await transport.tries == [["/a1", "/a2"], ["/b1"], ["/a2"]])
    }

    @Test func aDICOMwebSendTriesAgainTheInstancesNotStored() async {
        let transport = DroppingNode(failures: 1, arrivesBeforeDrop: 2)
        let sent = request([.init(patientName: "Alpha", files: ["/w1", "/w2", "/w3"])], retry: .forTwelveHours, route: .dicomweb)
        #expect(await DICOMSendQueue().send(sent, through: transport) == .sent)
        #expect(await transport.tries == [["/w1", "/w2", "/w3"], ["/w3"]])
    }

    @Test func aFileTheNodeRefusesIsToldOfWhenTheRestArrivesOnANewTry() async {
        let transport = RefusingNode(drops: ["/ct2"])
        let sent = request([.init(patientName: "Alpha", files: ["/ct1", "/refused", "/ct2", "/ct3"])], retry: .fiveTimes)
        #expect(await DICOMSendQueue().send(sent, through: transport) == .failed)
        #expect(await transport.log == ["try /ct1 /refused /ct2 /ct3", "tell /refused", "wait", "try /ct2 /ct3"])
        // One notice in all: the last try has nothing to tell.
        #expect(transport.notices.told == 0)
    }

    @Test func aBatchTheNodeRefusesIsToldOfWhenOnlyAnotherIsTriedAgain() async {
        let transport = RefusingNode(drops: ["/b1"])
        let sent = request([.init(patientName: "Alpha", files: ["/refused"]), .init(patientName: "Beta", files: ["/b1", "/b2"])],
                           retry: .fiveTimes)
        #expect(await DICOMSendQueue().send(sent, through: transport) == .failed)
        #expect(await transport.log == ["try /refused", "try /b1 /b2", "tell /refused", "wait", "try /b1 /b2"])
        #expect(transport.notices.told == 0)
    }

    @Test func aFileRefusedOnTheLastTryIsToldOfByItsReportAlone() async {
        let transport = RefusingNode(drops: ["/ct1"])
        let sent = request([.init(patientName: "Alpha", files: ["/ct1", "/refused"])], retry: .fiveTimes)
        #expect(await DICOMSendQueue().send(sent, through: transport) == .failed)
        #expect(await transport.log == ["try /ct1 /refused", "wait", "try /ct1 /refused"])
        #expect(transport.notices.told == 1)
    }

    @Test func warningsOfTheTriesBeforeTheLastAreToldTogetherAtTheEnd() async {
        let transport = RefusingNode(drops: ["/w2", "/warned-3"])
        let sent = request([.init(patientName: "Alpha", files: ["/warned-1", "/w2", "/warned-2", "/warned-3"])], retry: .fiveTimes,
                           route: .dicomweb)
        #expect(await DICOMSendQueue().send(sent, through: transport) == .sent)
        #expect(await transport.log == ["try /warned-1 /w2 /warned-2 /warned-3", "wait", "try /w2 /warned-2 /warned-3", "wait",
                                        "try /warned-3", "tell /warned-1 + /warned-2"])

        // Also when the user cancels the wait: those files are at the node.
        let cancelled = RefusingNode(drops: ["/w2"], cancelsWait: true)
        #expect(await DICOMSendQueue().send(request([.init(patientName: "Alpha", files: ["/warned", "/w2"])], retry: .fiveTimes,
                                                    route: .dicomweb), through: cancelled) == .cancelled)
        #expect(await cancelled.log == ["try /warned /w2", "wait", "tell /warned"])
    }

    @Test func aDICOMwebSendTellsOfAFileRefusedForGoodOnTheTryThatFoundIt() async {
        // The node is lost twice: the notice does not wait for the last try,
        // and the refused file goes to none after the first.
        let transport = RefusingNode(drops: ["/w1", "/w2"])
        let sent = request([.init(patientName: "Alpha", files: ["/refused", "/w1", "/w2"])], retry: .forTwelveHours, route: .dicomweb)
        #expect(await DICOMSendQueue().send(sent, through: transport) == .failed)
        #expect(await transport.log == ["try /refused /w1 /w2", "tell /refused", "wait", "try /w1 /w2", "wait", "try /w2"])
        #expect(transport.notices.told == 0)

        // Nothing to try again: told at once by its own report, with no wait.
        let alone = RefusingNode(drops: [])
        #expect(await DICOMSendQueue().send(request([.init(patientName: "Alpha", files: ["/refused"])], retry: .forTwelveHours,
                                                    route: .dicomweb), through: alone) == .failed)
        #expect(await alone.log == ["try /refused"])
        #expect(alone.notices.told == 1)
    }

    @Test func aPeriodRetriesWhileTheNextTryStartsWithinIt() async {
        // Each try takes 20 minutes on a stopped clock the transport advances.
        actor SlowNode: DICOMSendTransport {
            let clock: @Sendable () -> Void
            var tries = 0
            init(clock: @escaping @Sendable () -> Void) { self.clock = clock }
            func store(_ part: DICOMStorePart) async -> DICOMSendOutcome { .failed }
            func tryStore(_ part: DICOMStorePart) async -> DICOMSendTry {
                tries += 1
                clock()
                return DICOMSendTry(outcome: .failed, unsent: part.files)
            }
            func sendByDICOMweb(_ request: DICOMSendRequest) async -> DICOMSendOutcome { .failed }
            func sendByDirectTransfer(_ request: DICOMSendRequest) async -> DICOMSendOutcome { .failed }
            func waitBeforeTry(_ number: Int, of request: DICOMSendRequest, seconds: TimeInterval) async -> Bool { true }
        }
        let shared = Clock()
        let transport = SlowNode(clock: { shared.advance(1200) })
        let queue = DICOMSendQueue(now: { shared.read() })
        let sent = request([.init(patientName: "Alpha", files: ["/a1"])], retry: .forOneHour)
        #expect(await queue.send(sent, through: transport) == .failed)
        // Failed first at 1200: a try may start until 4800, an hour later. The
        // fourth failed at 4800, too late for a fifth 30 seconds after it.
        #expect(await transport.tries == 4)
    }

    @Test func theRuleCountsRetriesOrAPeriod() {
        #expect(!DICOMSendRetry.never.allowsAnotherTry(after: 1, firstFailure: 0, now: 0))
        #expect(DICOMSendRetry.fiveTimes.allowsAnotherTry(after: 5, firstFailure: 0, now: 1e6))
        #expect(!DICOMSendRetry.fiveTimes.allowsAnotherTry(after: 6, firstFailure: 0, now: 0))
        #expect(DICOMSendRetry.forOneHour.allowsAnotherTry(after: 50, firstFailure: 100, now: 100 + 3570))
        #expect(!DICOMSendRetry.forOneHour.allowsAnotherTry(after: 2, firstFailure: 100, now: 100 + 3571))
        #expect(DICOMSendRetry.forTwelveHours.allowsAnotherTry(after: 2, firstFailure: 0, now: 12 * 3600 - 30))
        #expect(DICOMSendRetry(preference: 3) == .forTwelveHours)
        #expect(DICOMSendRetry(preference: 9) == .fiveTimes)
    }

    @Test func keepingLeavesTheBatchesWithFilesLeft() {
        let sent = request([.init(patientName: "Alpha", files: ["/a1", "/a2"]), .init(patientName: "Beta", files: ["/b1"]),
                            .init(patientName: "Gamma", files: ["/c1", "/c2"])], retry: .never)
        let kept = sent.keeping(["/c2", "/a2"])
        #expect(kept.batches == [.init(patientName: "Alpha", files: ["/a2"]), .init(patientName: "Gamma", files: ["/c2"])])
        #expect(kept.destination == sent.destination && kept.options == sent.options)
    }
}

/// A stopped clock that a test advances, read from any thread.
private final class Clock: Sendable {
    private let time = Mutex<TimeInterval>(0)
    func read() -> TimeInterval { time.withLock { $0 } }
    func advance(_ seconds: TimeInterval) { time.withLock { $0 += seconds } }
}
