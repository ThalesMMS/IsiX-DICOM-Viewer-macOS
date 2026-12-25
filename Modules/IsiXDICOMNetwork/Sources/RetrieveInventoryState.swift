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
import IsiXPreferences

/// The decisions of a retrieve inventory, as a value: what the node listed,
/// what this attempt received or was refused, what is here, and from them
/// what is missing, what a second pass asks for and how the retrieve is judged.
///
/// `RetrieveInventory` holds one behind its lock; nothing here waits, reads the
/// disk or the database.
struct RetrieveInventoryState: Sendable {
    var record: RetrieveInventoryRecord
    /// The Core Data revision the imported identities were last refreshed at.
    var lastImportRevision: UInt?
    /// The retrieves that receive into this inventory now.
    var receivers = 0
    /// The node they receive from; nil until one begins.
    var endpoint: String?
    var attemptReceived: Set<String> = []
    /// Grows with every sign that what was asked for is arriving: a store in
    /// progress, and each one completed, repeated and refused ones included.
    var receptionActivity = 0
    var attemptRefused: Set<String> = []
    var baselineImported: Set<String>?
    /// Instances the peer had already declared it cannot send when this attempt began:
    /// their absence was reported by the attempt that found it.
    var knownUnsendable: Set<String> = []
    /// The stores of this attempt that arrived, each copy of an instance counted.
    var attemptStores = 0
    /// What the peer answered to each C-MOVE and C-GET of this attempt.
    var attemptOperations: [PeerOperation] = []
    /// The instances the peer named as failed, in this attempt, in the answer
    /// of a request it failed or ended with some sub-operations failed:
    /// asked again in the same retrieve, it names them again.
    var attemptFailedForGood: Set<String> = []

    /// The final response of a C-MOVE or C-GET: its status and its counters.
    struct PeerOperation: Sendable, Equatable {
        var status: UInt
        var completed: UInt
        var failed: UInt
        var warnings: UInt
        var remaining: UInt

        /// The peer ended in success and left nothing failed, questioned or unsent.
        var endedClean: Bool { status == 0 && failed == 0 && warnings == 0 && remaining == 0 }
    }

    init(record: RetrieveInventoryRecord) {
        self.record = record
        setRefusalsApart()
    }

    /// Takes out of what the peer cannot send the instances that were refused
    /// here, as a full disk refuses them, and never arrived: a manifest of an
    /// earlier version has them there, and the study passed for complete.
    private mutating func setRefusalsApart() {
        guard record.refusalsSetApart != true else { return }
        record.refusalsSetApart = true
        let refused = (record.peerFailed ?? []).filter { record.rejected[$0] != nil && record.received[$0] == nil }
        record.peerFailed?.subtract(refused)
        recordDeferred(refused)
    }

    var receiving: Bool { receivers > 0 }

    // MARK: The listing

    /// What the node listed, read as `begin` reads it: a new record of
    /// `study` and `series`, unconfirmed when an instance lacks its UID or
    /// series, or when nothing was listed. `outcome` is how a listing made
    /// before the transfer ended, and `status` what the peer refused it with.
    static func listing(study: String, series: String, instances: [RetrieveListedInstance], confirmed: Bool,
                        reported: Int, seriesReported: [String: Int], outcome: RetrieveListing? = nil,
                        status: UInt16? = nil) -> RetrieveInventoryRecord {
        var record = RetrieveInventoryRecord(study: study, series: series, expected: [:], inventoryConfirmed: confirmed)
        record.discovery = outcome?.rawValue
        if outcome == .notImplemented, let status { record.listingStatus = Int(status) }
        for item in instances {
            guard !item.sopInstanceUID.isEmpty, !item.seriesInstanceUID.isEmpty else {
                record.inventoryConfirmed = false
                continue
            }
            let uid = item.sopInstanceUID
            if record.expected[uid] != nil { record.duplicateInventory.insert(uid) }
            record.expected[uid] = item.seriesInstanceUID
            if let sopClass = item.sopClassUID, !sopClass.isEmpty { record.sopClasses?[uid] = sopClass }
            if let number = instanceNumber(item.instanceNumber) {
                if record.numbers == nil { record.numbers = [:] }
                record.numbers?[uid] = number
            }
            if !item.offered { record.unoffered?.insert(uid) }
        }
        if record.expected.isEmpty { record.inventoryConfirmed = false }
        record.reported = max(reported, 0)
        record.seriesReported = seriesReported
        record.seriesListed = Dictionary(grouping: record.expected.values, by: { $0 }).mapValues { $0.count }
        return record
    }

    /// How many answers of earlier attempts the manifest keeps.
    static let keptResponses = 50

    /// A new listing for this inventory: what earlier attempts received,
    /// were refused or learned of the peer is kept; a retrieve that is not
    /// already receiving into it starts a new attempt.
    mutating func begin(_ listing: RetrieveInventoryRecord) {
        var next = listing
        next.received = record.received
        next.rejected = record.rejected
        next.storageWarnings = record.storageWarnings
        next.httpRejected = record.httpRejected
        next.tlsUntrusted = record.tlsUntrusted
        next.peerResponses = record.peerResponses
        next.earlierResponses = record.earlierResponses
        next.peerFailed = record.peerFailed
        next.peerDeferred = record.peerDeferred
        next.refusalsSetApart = record.refusalsSetApart
        next.derived = record.derived
        next.unreferenced = record.unreferenced
        next.superseded = record.superseded
        record = next
        if !receiving {
            // The history of a study retrieved on every cycle does not grow for ever.
            record.peerResponses = record.peerResponses.map { Array($0.suffix(Self.keptResponses)) }
            record.earlierResponses = record.peerResponses?.count ?? 0
            attemptReceived = []
            attemptRefused = []
            baselineImported = nil
            knownUnsendable = expectedAbsent
            attemptStores = 0
            attemptOperations = []
            attemptFailedForGood = []
        }
        lastImportRevision = nil
        receivers += 1
    }

    /// What the peer listed, once the listing that ran beside the transfer
    /// has ended: the same reading as `begin`, keeping what this attempt has
    /// received, refused or imported.
    mutating func confirm(instances: [RetrieveListedInstance], confirmed: Bool, reported: Int,
                          seriesReported: [String: Int], discovery: String) {
        var expected: [String: String] = [:]
        var duplicates = Set<String>()
        var classes: [String: String] = [:]
        var numbers: [String: Int] = [:]
        var unoffered = Set<String>()
        var valid = confirmed
        for item in instances {
            guard !item.sopInstanceUID.isEmpty, !item.seriesInstanceUID.isEmpty else { valid = false; continue }
            let uid = item.sopInstanceUID
            if expected[uid] != nil { duplicates.insert(uid) }
            expected[uid] = item.seriesInstanceUID
            if let sopClass = item.sopClassUID, !sopClass.isEmpty { classes[uid] = sopClass }
            if let number = Self.instanceNumber(item.instanceNumber) { numbers[uid] = number }
            if !item.offered { unoffered.insert(uid) }
        }
        record.expected = expected
        record.duplicateInventory = duplicates
        record.sopClasses = classes
        record.numbers = numbers
        record.unoffered = unoffered
        record.inventoryConfirmed = valid && !expected.isEmpty
        record.reported = max(reported, 0)
        record.seriesReported = seriesReported
        record.seriesListed = Dictionary(grouping: expected.values, by: { $0 }).mapValues { $0.count }
        record.discovery = discovery
        record.derived = record.derived?.filter { expected[$0.key] == nil }
        record.unreferenced = record.unreferenced?.filter { expected[$0.key] == nil }
        matchUnreferenced()
        record.queried = Date()
        lastImportRevision = nil
    }

    /// An Instance Number as an integer; nil when there is none.
    static func instanceNumber(_ text: String?) -> Int? {
        text.flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
    }

    /// Listed instances neither received in this attempt nor in the index,
    /// leaving out those the peer cannot send, by series: what a second pass
    /// still has to ask for.
    var unreceivedSeries: [String: [String]] {
        guard record.inventoryConfirmed else { return [:] }
        let left = Set(record.expected.keys).subtracting(here)
            .subtracting(listed(attemptReceived)).subtracting(expectedAbsent).subtracting(excludedUIDs)
        return Dictionary(grouping: left.sorted(), by: { record.expected[$0] ?? "" })
    }

    /// What the IMAGE level asks for: the listed instances but `uids`, by
    /// series, in the order of their UIDs. Nil without a confirmed listing.
    func imageLevelRequests(leavingOut uids: Set<String>) -> [(series: String, instances: [String])]? {
        guard record.inventoryConfirmed else { return nil }
        let asked = Dictionary(grouping: Set(record.expected.keys).subtracting(uids), by: { record.expected[$0] ?? "" })
        return asked.sorted { $0.key < $1.key }.map { series, instances in
            (series, instances.sorted { $0.compare($1, options: .numeric) == .orderedAscending })
        }
    }

    /// Listed instances of the series left out.
    var excludedUIDs: Set<String> {
        guard let excluded = record.excluded, !excluded.isEmpty else { return [] }
        return Set(record.expected.filter { excluded[$0.value] != nil }.keys)
    }

    var scopeExpectedCount: Int { record.expected.count - excludedUIDs.count }
    var scopeImportedCount: Int {
        Set(record.expected.keys).subtracting(excludedUIDs).intersection(here).count
    }

    // MARK: What arrives

    mutating func record(uid: String, status: Int) {
        if status == 0 || (status & 0xf000) == 0xb000 {
            record.received[uid, default: 0] += 1
            attemptReceived.insert(uid)
            attemptStores += 1
            record.tlsUntrusted?[uid] = nil
        }
        if (status & 0xf000) == 0xb000 {
            var warnings = record.storageWarnings ?? [:]
            warnings[uid, default: []].append(status)
            record.storageWarnings = warnings
        } else if status != 0 {
            record.rejected[uid, default: []].append(status)
            attemptRefused.insert(uid)
        }
    }

    /// Whether a store the listener completed is one of this inventory's: an
    /// instance it lists that failed or came without its study, or an
    /// instance of its study (and series).
    func concerns(uid: String, status: Int, study: String, series: String) -> Bool {
        ((study.isEmpty || status != 0) && record.expected[uid] != nil)
            || (study == record.study && (record.series.isEmpty || record.series == series))
    }

    /// Whether a store still in progress, whose data set has not been read,
    /// may be one this inventory waits for: an instance it lists, or any when
    /// the peer confirmed no listing.
    func awaits(uid: String) -> Bool {
        !record.inventoryConfirmed || record.expected[uid] != nil
    }

    mutating func record(uid: String, status: Int, sources: [String]) {
        let named = sources.filter { !$0.isEmpty && $0 != uid }
        if !named.isEmpty && !(record.inventoryConfirmed && record.expected[uid] != nil) {
            if record.derived == nil { record.derived = [:] }
            record.derived?[uid] = named
        }
        self.record(uid: uid, status: status)
    }

    mutating func record(uid: String, status: Int, series: String, sopClass: String, instanceNumber: String) {
        let unlisted = !(record.inventoryConfirmed && record.expected[uid] != nil)
        if let number = Self.instanceNumber(instanceNumber), !series.isEmpty, !sopClass.isEmpty, unlisted {
            if record.unreferenced == nil { record.unreferenced = [:] }
            record.unreferenced?[uid] = [series, sopClass, String(number)]
        }
        self.record(uid: uid, status: status)
        if record.inventoryConfirmed && record.unreferenced?[uid] != nil { matchUnreferenced() }
    }

    /// Matches each unreferenced object the listing does not name to the one
    /// listed instance with its series, SOP class and Instance Number that
    /// has not arrived in this attempt or in the index, neither by its own
    /// UID nor through another copy. A matched object moves to `derived`, as
    /// if its Source Image Sequence named that instance; one with no such
    /// instance, or more than one, stays where it is and stands for itself.
    mutating func matchUnreferenced() {
        guard record.inventoryConfirmed, let unreferenced = record.unreferenced, !unreferenced.isEmpty else { return }
        var keys: [[String]: [String]] = [:]
        for (uid, series) in record.expected {
            guard let sopClass = record.sopClasses?[uid], let number = record.numbers?[uid] else { continue }
            keys[[series, sopClass, String(number)], default: []].append(uid)
        }
        for uid in unreferenced.keys.sorted() where record.expected[uid] == nil {
            guard let key = unreferenced[uid], let candidates = keys[key], candidates.count == 1 else { continue }
            let arrived = record.imported.union(attemptReceived).subtracting([uid])
            guard !listed(arrived).contains(candidates[0]) else { continue }
            if record.derived == nil { record.derived = [:] }
            record.derived?[uid] = candidates
            record.unreferenced?[uid] = nil
        }
    }

    /// The instances the objects `uids` stand for: each one the listing
    /// names stands for itself, and one it does not name, received with a
    /// Source Image Sequence that names a listed instance, for that instance.
    func listed(_ uids: Set<String>) -> Set<String> {
        guard let derived = record.derived, !derived.isEmpty else { return uids }
        return Set(uids.map { uid in
            record.expected[uid] != nil ? uid : derived[uid]?.first { record.expected[$0] != nil } ?? uid
        })
    }

    /// The report or ROIs `uid` arrived, or were here, and the import kept
    /// `version` in their place. `uid` may be one made here, which the node does
    /// not have: it is noted when it took the place of one that is.
    mutating func recordSuperseded(_ uid: String, by version: String) {
        guard !uid.isEmpty, !version.isEmpty, uid != version,
              record.expected[uid] != nil || attemptReceived.contains(uid) || receiving && !record.inventoryConfirmed
                || record.superseded?.values.contains(uid) == true else { return }
        if record.superseded == nil { record.superseded = [:] }
        record.superseded?[uid] = version
    }

    /// The instances whose place a version that is in the index took, itself or
    /// through others: nothing of them is missing here. Once that version leaves
    /// the index they are missing again.
    var supersededHere: Set<String> {
        guard let superseded = record.superseded, !superseded.isEmpty else { return [] }
        return Set(superseded.keys.filter { uid in
            var version = uid, seen: Set<String> = []
            while seen.insert(version).inserted, let next = superseded[version] {
                if record.imported.contains(next) { return true }
                version = next
            }
            return false
        })
    }

    /// What the listing names that is here: in the index, or in a later version.
    var here: Set<String> { listed(record.imported).union(supersededHere) }

    func sourceUIDs(ofDerived uids: [String]) -> [String] {
        guard let derived = record.derived, !derived.isEmpty else { return [] }
        return Array(Set(uids.flatMap { derived[$0] ?? [] })).sorted()
    }

    /// The final statuses of a C-MOVE or C-GET that speak of sub-operations
    /// that failed among others that did not: success, a warning, and the
    /// refusal of some of them. What they left out may arrive when asked again.
    static let partialStatuses: Set<UInt> = [0x0000, 0xB000, 0xA702]

    /// Whether what the peer names as failed in the final response of a
    /// request is what it cannot send, and would name again if asked again in
    /// the same retrieve: after a failure, and after the warning that the
    /// sub-operations are complete with some failed (0xB000), which says the
    /// node tried them. Not after success, nor after 0xA702, sub-operations
    /// refused for want of resources, which may pass; nor after a cancellation
    /// or a response still pending.
    static func namesFailedForGood(_ status: UInt) -> Bool {
        status == 0xB000 || (!partialStatuses.contains(status) && status != 0xFE00 && status != 0xFF00 && status != 0xFF01)
    }

    /// The final statuses whose failed sub-operations the peer does not give
    /// up: success, and the refusal of some for want of resources (0xA702),
    /// as a server that cannot reach the destination of a C-MOVE answers.
    static let deferringStatuses: Set<UInt> = [0x0000, 0xA702]

    /// See `RetrieveInventory.recordPeerFailedUID`.
    mutating func recordPeerFailedUID(_ uid: String, requestStatus: UInt? = nil) {
        // One this computer refused is a failed sub-operation of the peer too,
        // under any status: the peer sent it, and can send it again.
        let refusedHere = attemptRefused.contains(uid) && !attemptReceived.contains(uid)
        if let requestStatus, refusedHere || Self.deferringStatuses.contains(requestStatus) {
            if refusedHere {
                record.peerFailed?.remove(uid)
                knownUnsendable.remove(uid)
            }
            recordDeferred([uid])
            return
        }
        if record.peerFailed == nil { record.peerFailed = [] }
        record.peerFailed?.insert(uid)
        record.peerDeferred?.remove(uid)
        if let requestStatus, Self.namesFailedForGood(requestStatus) { attemptFailedForGood.insert(uid) }
    }

    /// Records `uids` as failed under a deferring status, unless the peer
    /// already failed them for good.
    private mutating func recordDeferred(_ uids: Set<String>) {
        let fresh = uids.subtracting(record.peerFailed ?? [])
        guard !fresh.isEmpty else { return }
        record.peerDeferred = (record.peerDeferred ?? []).union(fresh)
    }

    /// See `RetrieveInventory.recordUnsent`.
    mutating func recordUnsent(requested: [String], series: String, status: UInt, failed: UInt, remaining: UInt,
                               named: Set<String> = []) -> Bool {
        guard Self.partialStatuses.contains(status), failed > 0, remaining == 0 else { return false }
        let asked = requested.isEmpty
            ? Set(record.expected.filter { series.isEmpty || $0.value == series }.keys)
            : Set(requested.filter { !$0.isEmpty })
        let refusedHere = asked.intersection(attemptRefused).count
        let unsent = asked.subtracting(attemptReceived).subtracting(attemptRefused)
        guard !unsent.isEmpty, unsent.count == Int(failed) - refusedHere else { return false }
        // A peer that names what failed has said which: what it neither sent
        // nor named, as a node that stops at the first failure and counts
        // the rest as failed leaves, may come by another request.
        if named.isEmpty {
            if Self.deferringStatuses.contains(status) {
                recordDeferred(unsent)
            } else {
                record.peerFailed = (record.peerFailed ?? []).union(unsent)
                record.peerDeferred?.subtract(unsent)
            }
        }
        return refusedHere == 0 && unsent.isSubset(of: record.unoffered ?? [])
    }

    mutating func forgetPeerFailures() {
        record.peerFailed = []
        record.peerDeferred = nil
        record.unoffered = []
        knownUnsendable = []
        attemptFailedForGood = []
    }

    /// What will not arrive by asking: what the peer declared it cannot send, and instances of
    /// classes this retrieve does not offer to receive.
    var expectedAbsent: Set<String> { (record.peerFailed ?? []).union(record.unoffered ?? []) }

    mutating func recordHTTPRejectedUID(_ uid: String) {
        if record.httpRejected == nil { record.httpRejected = [] }
        record.httpRejected?.insert(uid)
    }

    mutating func recordTLSUntrustedUID(_ uid: String, reason: String) {
        if record.tlsUntrusted == nil { record.tlsUntrusted = [:] }
        record.tlsUntrusted?[uid] = reason
    }

    mutating func record(operation: String, status: UInt, completed: UInt, failed: UInt, warnings: UInt, remaining: UInt) {
        if record.peerResponses == nil { record.peerResponses = [] }
        record.peerResponses?.append(["operation": operation, "status": String(status), "completed": String(completed),
                                      "failed": String(failed), "warnings": String(warnings), "remaining": String(remaining)])
        attemptOperations.append(PeerOperation(status: status, completed: completed, failed: failed, warnings: warnings,
                                               remaining: remaining))
    }

    /// Returns whether the imported identities changed.
    mutating func updateImportedUIDs(_ uids: [String]) -> Bool {
        let imported = Set(uids.filter { !$0.isEmpty })
        if receiving && baselineImported == nil { baselineImported = imported }
        guard imported != record.imported else { return false }
        record.imported = imported
        return true
    }

    func arrivals(requested: [String], series: String) -> [Int] {
        let asked: Set<String>
        if !requested.isEmpty {
            asked = Set(requested)
        } else {
            asked = Set(record.expected.filter { series.isEmpty || $0.value == series }.keys).subtracting(excludedUIDs)
        }
        return [listed(attemptReceived).intersection(asked).count, asked.count]
    }

    /// With a listing, the listed instances this attempt received that the
    /// index does not hold; when the listing named none and leaves the
    /// peer's counters to judge, everything this attempt received that it
    /// does not hold.
    var receivedAwaitingImportCount: Int { receivedAwaitingImport.count }

    private var receivedAwaitingImport: Set<String> {
        if listingNamedNothing { return attemptReceived.subtracting(record.imported).subtracting(supersededHere) }
        return listed(attemptReceived).intersection(record.expected.keys).subtracting(here)
    }

    func awaitsImport(ofAnyOf uids: Set<String>) -> Bool {
        !receivedAwaitingImport.isDisjoint(with: listingNamedNothing ? uids : listed(uids))
    }

    // MARK: How the retrieve is judged

    var inventoryConfirmed: Bool { record.inventoryConfirmed }
    var expectedCount: Int { record.expected.count }
    var localUniqueCount: Int { record.imported.count }
    var localCountWithVersions: Int { record.imported.union(supersededHere.intersection(record.expected.keys)).count }

    // MARK: Judged by the peer's counters

    /// The listing made before the transfer was refused, or answered without
    /// naming an instance: nothing is expected, and nothing was heard against
    /// the transfer.
    var listingNamedNothing: Bool {
        !record.inventoryConfirmed && record.expected.isEmpty
            && RetrieveListing(rawValue: record.discovery ?? "")?.leavesTheCountersToJudge == true
    }

    /// What the peer's counters say of this attempt, when they alone can: the
    /// listing named nothing; every C-MOVE and C-GET ended in success with
    /// nothing failed, questioned or unsent, and they completed something;
    /// nothing was refused here; as many stores arrived as the peer counted;
    /// and everything that arrived is in the index. Nil when any of it fails:
    /// the retrieve is then reported, as it is without a listing.
    var countersVerdict: RetrieveCountersVerdict? {
        guard listingNamedNothing, !attemptOperations.isEmpty, attemptOperations.allSatisfy(\.endedClean) else { return nil }
        let completed = attemptOperations.reduce(0) { $0 + Int($1.completed) }
        guard completed > 0, attemptRefused.isEmpty, attemptStores >= completed,
              attemptReceived.isSubset(of: record.imported.union(supersededHere)) else { return nil }
        return RetrieveCountersVerdict(operations: attemptOperations.count, completed: completed, received: attemptStores,
                                       indexed: record.imported.count, reported: reportedCount)
    }

    /// Judges the attempt by the peer's counters and keeps the verdict in the
    /// record, for the manifest and for the retrieves that follow. Returns
    /// whether the counters judged it complete.
    mutating func judgeByPeerCounters() -> Bool {
        record.completeness = countersVerdict
        return record.completeness != nil
    }

    /// Whether the verdict of the peer's counters still stands: the peer
    /// reports what it reported then, or nothing, and no instance that was
    /// here then has gone. A count it did not give then is compared with what
    /// arrived.
    func standsByPeerCounters(reported count: Int) -> Bool {
        guard !inventoryConfirmed, let verdict = record.completeness else { return false }
        let then = verdict.reported > 0 ? verdict.reported : verdict.indexed
        return (count <= 0 || count == then) && record.imported.count >= verdict.indexed
    }

    var needsAttention: Bool {
        if !inventoryConfirmed && (record.discovery == "not supported" || record.completeness != nil) { return false }
        return !inventoryConfirmed || !Set(missingUIDs).subtracting(listed(attemptReceived)).subtracting(listed(baselineImported ?? []))
            .subtracting(knownUnsendable).subtracting(excludedUIDs).isEmpty
    }

    var unsendableUIDs: [String] { Set(missingUIDs).intersection(expectedAbsent).sorted() }

    var unsendableClasses: [String: Int] {
        Dictionary(grouping: unsendableUIDs, by: { record.sopClasses?[$0] ?? "" }).mapValues { $0.count }
    }

    func retrySeries(afterRound round: Int, cancelled: Bool) -> [String: [String]] {
        guard !cancelled, (0..<2).contains(round), inventoryConfirmed else { return [:] }
        // Not what the peer named as failed in the answer of a request it
        // failed, or ended with some sub-operations failed, during this
        // attempt: the same request is answered the same way. What it did
        // not name is asked again, and so is what a refusal for want of
        // resources left out.
        let missing = Set(missingUIDs).subtracting(listed(attemptReceived))
            .subtracting(knownUnsendable).subtracting(record.unoffered ?? []).subtracting(excludedUIDs)
            .subtracting(attemptFailedForGood)
        return Dictionary(grouping: missing.sorted(), by: { record.expected[$0] ?? "" })
            .filter { !$0.key.isEmpty }
    }

    /// What the study or series level asks for after the IMAGE level left
    /// something out. See `RetrieveFallback`.
    var fallback: RetrieveFallback {
        guard inventoryConfirmed else { return .whole }
        let left = unreceivedSeries.filter { !$0.key.isEmpty }
        if left.isEmpty { return .nothing }
        // The inventory of one series: the node's own request is that series.
        if !record.series.isEmpty { return .whole }
        let here = here.union(listed(attemptReceived)).intersection(record.expected.keys)
        if here.isEmpty { return .whole }
        return .series(left.keys.sorted())
    }

    var nothingLeftToAsk: Bool {
        inventoryConfirmed && expectedCount > 0 &&
            Set(missingUIDs).subtracting(listed(attemptReceived)).subtracting(expectedAbsent).isEmpty
    }

    var importedCount: Int { Set(record.expected.keys).intersection(here).count }
    var missingUIDs: [String] { Set(record.expected.keys).subtracting(here).sorted() }

    var duplicateUIDs: [String] {
        let counts = (record.derived ?? [:]).isEmpty ? record.received
            : Dictionary(record.received.map { (listed([$0.key]).first ?? $0.key, $0.value) }, uniquingKeysWith: +)
        return Set(counts.filter { $0.value > 1 }.keys).union(record.duplicateInventory).sorted()
    }

    var rejectedUIDs: [String] {
        Set(record.rejected.keys).union(record.httpRejected ?? []).union(record.peerFailed ?? [])
            .union(record.peerDeferred ?? []).sorted()
    }

    var unexpectedUIDs: [String] {
        inventoryConfirmed ? listed(record.imported.union(record.received.keys)).subtracting(record.expected.keys).sorted() : []
    }

    func matchesReportedCount(_ count: Int) -> Bool {
        inventoryConfirmed && (count <= 0 || count == (reportedCount > 0 ? reportedCount : expectedCount))
    }

    var reportedCount: Int { record.reported ?? 0 }
    var unlistedCount: Int { max(reportedCount - expectedCount, 0) }

    var emptySeries: [String] {
        let listed = record.seriesListed ?? [:]
        return (record.seriesReported ?? [:]).filter { $0.value > 0 && (listed[$0.key] ?? 0) == 0 }.keys.sorted()
    }

    var isSatisfied: Bool {
        inventoryConfirmed && expectedCount > 0 && Set(missingUIDs).subtracting(expectedAbsent).isEmpty
    }

    /// `isSatisfied`, with the missing instances of `series` left aside too.
    func isSatisfied(leavingOut series: Set<String>) -> Bool {
        inventoryConfirmed && expectedCount > 0
            && Set(missingUIDs).subtracting(expectedAbsent).allSatisfy { series.contains(record.expected[$0] ?? "") }
    }

    /// What the retrieve left out, leaving aside what `isSatisfied` does and
    /// the series the node's rules leave out; nil without a confirmed listing.
    var shortfall: RetrieveShortfall? {
        guard inventoryConfirmed, expectedCount > 0 else { return nil }
        let aside = excludedUIDs.union(unsendableUIDs)
        return RetrieveShortfall(study: record.study, series: record.series, expected: expectedCount - aside.count,
                                 missing: Dictionary(grouping: Set(missingUIDs).subtracting(aside), by: { record.expected[$0] ?? "" }))
    }

    var expectedAbsenceCount: Int { unlistedCount + unsendableUIDs.count }
    var queriedAt: Date { record.queried ?? record.updated }
    var isComplete: Bool { inventoryConfirmed && expectedCount > 0 && missingUIDs.isEmpty }
    var missingSeries: [String: [String]] { Dictionary(grouping: missingUIDs, by: { record.expected[$0] ?? "" }) }

    /// The summary in English, as the log and the manifest's readers have it.
    var summary: String { summary(localized: { $0 }) }

    /// This computer's listener as a server must know it to send here by
    /// C-MOVE: the AE title the move names as its destination, and the port.
    struct MoveDestinationAddress: Sendable, Equatable {
        var title: String
        var port: String

        static func reading(_ preferences: any PreferenceStore) -> Self {
            Self(title: preferences[NetworkPreferences.aeTitle] ?? "", port: preferences[NetworkPreferences.aePort] ?? "")
        }
    }

    /// What the server answered to the last request of a retrieve that
    /// brought none of the instances it lists, when that answer says where
    /// to look. The counters cannot tell it: whether the server does not know
    /// this computer, or sent to another listener it knows by this computer's
    /// AE title, nothing arrives and nothing is named as failed. The answer
    /// is one of the current attempt: what an earlier C-MOVE was answered says
    /// nothing of why a WADO retrieve, or a C-MOVE no association carried, failed.
    enum NothingArrivedAnswer: Equatable {
        /// 0xA801: the server has no node with the move destination's AE title.
        case unknownDestination
        /// Success or a warning with sub-operations completed: the server
        /// sent them, to another computer than this one.
        case sentElsewhere(completed: UInt)
        /// 0xA702 with every sub-operation failed: the server could not send
        /// any, as when it cannot reach the move destination's address.
        case couldNotSend(failed: UInt)
    }

    var nothingArrivedAnswer: NothingArrivedAnswer? {
        // Something the server lists, sends and the node's rules ask for is still missing.
        guard inventoryConfirmed, expectedCount > 0, importedCount == 0,
              !Set(missingUIDs).subtracting(excludedUIDs).subtracting(expectedAbsent).isEmpty,
              Set(record.received.keys).isDisjoint(with: record.expected.keys),
              let last = record.peerResponses?.dropFirst(record.earlierResponses ?? 0).last, last["operation"] == "C-MOVE",
              let status = last["status"].flatMap({ UInt($0) }) else { return nil }
        if status == 0xA801 { return .unknownDestination }
        let completed = last["completed"].flatMap { UInt($0) } ?? 0
        let failed = last["failed"].flatMap { UInt($0) } ?? 0
        if status == 0xA702 { return completed == 0 && failed > 0 ? .couldNotSend(failed: failed) : nil }
        let succeeded = status == 0 || (status & 0xf000) == 0xb000
        return succeeded && completed > 0 ? .sentElsewhere(completed: completed) : nil
    }

    /// The summary with each sentence as `localized` gives it: the identity
    /// for the English of the log, the app's catalogs for a notice. Each
    /// sentence is one key, its English, whose numbers and names are
    /// arguments, so that a translation orders them as its language does;
    /// the identifiers (UIDs, SOP classes, rules, series) stay as they are.
    func summary(localized: (String) -> String) -> String {
        summary(localized: localized, listener: .reading(UserDefaults.standard))
    }

    /// The same, with `listener` the AE title and port the sentence on a
    /// C-MOVE that brought nothing names.
    func summary(localized: (String) -> String, listener: MoveDestinationAddress) -> String {
        func say(_ key: String, _ arguments: any CVarArg...) -> String {
            String(format: localized(key), arguments: arguments)
        }
        if !inventoryConfirmed {
            var text = say("Inventory unconfirmed: %ld local unique instances; %ld UIDs announced.", localUniqueCount, expectedCount)
            let listing: String? = switch record.discovery ?? "" {
            case "failed": say("The listing of the server's instances failed.")
            case "cancelled": say("The listing of the server's instances was cancelled.")
            case "in progress": say("The listing of the server's instances is still in progress.")
            case "not supported": say("The server does not implement the listing of its series or instances; the whole study or series was retrieved without error.")
            case "not implemented": record.listingStatus.map {
                say("The server refused the listing of its series or instances (C-FIND status %@).", RetrieveListing.text(ofStatus: $0))
            } ?? say("The server refused the listing of its series or instances.")
            case "empty": say("The server answered the listing of its series or instances without naming any.")
            default: nil
            }
            if let listing { text += " " + listing }
            if let verdict = record.completeness {
                return text + " " + say("Completeness was judged by the server's counters, not by an inventory: %ld sub-operations completed, none failed, with a warning or left; %ld instances arrived, all of them in the index.",
                                        verdict.completed, verdict.received)
            }
            return text + " " + say("Completeness cannot be established.")
        }
        let leftOut = excludedUIDs
        // How the retrieve stands, then the counts: one sentence for each standing.
        let counts: [any CVarArg] = [importedCount, expectedCount, missingUIDs.count, unsendableUIDs.count, duplicateUIDs.count,
                                     rejectedUIDs.count, record.storageWarnings?.count ?? 0, unexpectedUIDs.count]
        let state = isComplete
            ? "Complete: %ld of %ld unique instances imported; %ld missing (%ld the server cannot send), %ld duplicated, %ld with recorded rejections, %ld with storage warnings, %ld unexpected."
            : isSatisfied
            ? "Complete but for expected absences: %ld of %ld unique instances imported; %ld missing (%ld the server cannot send), %ld duplicated, %ld with recorded rejections, %ld with storage warnings, %ld unexpected."
            : !leftOut.isEmpty && leftOut.count == expectedCount
            ? "Not retrieved: the node's rules leave out every series: %ld of %ld unique instances imported; %ld missing (%ld the server cannot send), %ld duplicated, %ld with recorded rejections, %ld with storage warnings, %ld unexpected."
            : !leftOut.isEmpty && Set(missingUIDs).subtracting(leftOut).subtracting(expectedAbsent).isEmpty
            ? "Retrieved but for the series the node's rules leave out; the study is not complete: %ld of %ld unique instances imported; %ld missing (%ld the server cannot send), %ld duplicated, %ld with recorded rejections, %ld with storage warnings, %ld unexpected."
            : "Incomplete: %ld of %ld unique instances imported; %ld missing (%ld the server cannot send), %ld duplicated, %ld with recorded rejections, %ld with storage warnings, %ld unexpected."
        var text = String(format: localized(state), arguments: counts)
        switch nothingArrivedAnswer {
        case .unknownDestination:
            text += " " + say("The server answered that it does not know this computer as a destination (status 0xA801): in the server's Locations, a node needs the AE title %@, the address of this computer and the port %@.",
                              listener.title, listener.port)
        case .sentElsewhere(let completed):
            text += " " + say("The server says it sent %ld instances, but none arrived at this computer's listener: on the server, the node with the AE title %@ points to another computer, or another node has the same AE title.",
                              Int(completed), listener.title)
        case .couldNotSend(let failed):
            text += " " + say("The server answered that it could not send the %ld instances (status 0xA702), as when it cannot reach this computer: in the server's Locations, the node with the AE title %@ needs the address of this computer and the port %@.",
                              Int(failed), listener.title, listener.port)
        case nil:
            break
        }
        let untrusted = Set((record.tlsUntrusted ?? [:]).keys).intersection(missingUIDs)
        if !untrusted.isEmpty {
            text += " " + say("%ld not retrieved because the server's certificate is not trusted.", untrusted.count)
        }
        let byClass = unsendableClasses
        if !byClass.isEmpty {
            let offeredNot = record.unoffered ?? []
            let classes = byClass.sorted { $0.key < $1.key }.map { sopClass, count in
                if sopClass.isEmpty { return say("%ld of an unknown class", count) }
                let notOffered = unsendableUIDs.contains { record.sopClasses?[$0] == sopClass && offeredNot.contains($0) }
                return notOffered ? say("%ld of %@, a class this retrieve does not offer to receive", count, sopClass)
                    : say("%ld of %@", count, sopClass)
            }
            text += " " + say("Not sent by the server: %@.", classes.joined(separator: "; "))
        }
        if let excluded = record.excluded, !excluded.isEmpty {
            let series = excluded.sorted { $0.key < $1.key }.map {
                say("\"%@\" (rule \"%@\")", $0.value.first ?? "", $0.value.last ?? "")
            }
            text += " " + say("%ld series left out by the node's rules, intentionally: %@. Retrieve a series by itself, or hold Option while retrieving, to include it.",
                              excluded.count, series.joined(separator: ", "))
        }
        if unlistedCount > 0 {
            let empty = emptySeries.count
            text += " " + (empty > 0
                ? say("The server reports %ld: %ld it counts but does not list (%ld series with no instances listed).", reportedCount, unlistedCount, empty)
                : say("The server reports %ld: %ld it counts but does not list.", reportedCount, unlistedCount))
        }
        return text
    }

    /// The manifest as it is written: the record, `updated` now, and the
    /// reconciliation it leads to, not only its counters.
    mutating func manifest() throws -> Data {
        record.updated = Date()
        let encoded = try JSONEncoder().encode(record)
        guard var object = try JSONSerialization.jsonObject(with: encoded) as? [String: Any] else {
            throw CocoaError(.coderInvalidValue)
        }
        object["missingUIDs"] = missingUIDs
        object["duplicateUIDs"] = duplicateUIDs
        object["rejectedUIDs"] = rejectedUIDs
        object["unexpectedUIDs"] = unexpectedUIDs
        object["emptySeries"] = emptySeries
        object["unlistedCount"] = unlistedCount
        return try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
    }
}
