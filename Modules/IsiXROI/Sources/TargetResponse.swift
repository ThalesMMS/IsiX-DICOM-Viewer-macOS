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

/// Assisted time-point calculation for explicitly reviewed CT targets.
/// The caller owns patient identity checks, acquisition and qualitative input.
public enum TargetResponse {
    public static let version = "RECIST 1.1 / CT v1"

    public enum Organ: String, CaseIterable, Codable, Sendable {
        case lung, liver, kidney, adrenal, ovary, lymphNodes, softTissue, bone, peritoneum, pleura
    }
    public enum NonTargets: String, CaseIterable, Codable, Sendable {
        case notEvaluated, complete, persistent, progressing
    }
    public enum NewLesion: String, CaseIterable, Codable, Sendable { case indeterminate, absent, unequivocal }
    public enum Response: String, Codable, Sendable { case CR, PR, SD, PD, NE }
    public enum Limitation: String, Error, Codable, Sendable {
        case noTargets, tooManyTargets, invalidBaseline, unsupportedAcquisition, conflictingIdentity
        case invalidChronology, incompatibleMeasurement, indeterminateNewLesion, zeroNadir, reappearance
    }

    public enum Value: Codable, Equatable, Sendable {
        case length(Decimal), tooSmall, disappeared, missing

        public var millimetres: Decimal? {
            switch self {
            case let .length(value): value
            case .tooSmall: 5
            case .disappeared: 0
            case .missing: nil
            }
        }
    }

    public struct Reading: Codable, Equatable, Sendable {
        public fileprivate(set) var track: UUID
        public let organ: Organ
        /// Of the measurement of this visit, or of the last one the target had
        /// when nothing of it was measured here.
        public fileprivate(set) var revision: String
        public let value: Value
        private let unmeasured: Bool?
        /// Whether the target has a measurement in this visit, whatever its state.
        public var measured: Bool { unmeasured != true }

        public init?(track: UUID, organ: Organ, selection: LesionFollowUp.ReportSelection, item: LesionFollowUp.Observation,
                     reviewed: Bool, state: Value? = nil) {
            guard selection.category == .target, selection.revision == item.key, reviewed, item.valid, item.covered,
                  item.unit == .mm, selection.kind == (organ == .lymphNodes ? .shortAxis : .longAxis) else { return nil }
            self.track = track
            self.organ = organ
            unmeasured = nil
            revision = selection.revision
            if let state {
                // A caller cannot substitute another number for a reviewed measurement.
                if case .length = state { return nil }
                value = state
            } else {
                guard let length = Decimal(string:String(item.value),locale:Locale(identifier:"en_US_POSIX")),
                      !length.isNaN, length > 0 else { return nil }
                value = .length(length)
            }
        }

        /// A target of the visit before with nothing measured in this one. Only
        /// the reader can say that it is gone, or that it was not assessed.
        public init?(after last: Reading, state: Value) {
            guard state == .disappeared || state == .missing else { return nil }
            track = last.track
            organ = last.organ
            revision = last.revision
            value = state
            unmeasured = true
        }
    }

    public struct Visit: Codable, Equatable, Sendable {
        public let patient: String
        public let study: String
        public fileprivate(set) var date: Date
        public let thicknessMM: Double
        public fileprivate(set) var readings: [Reading]
        public let nonTargets: NonTargets
        public let newLesion: NewLesion
        public let revision: UUID

        public init(patient: String, study: String, date: Date, thicknessMM: Double, readings: [Reading],
                    nonTargets: NonTargets, newLesion: NewLesion, revision: UUID = UUID()) {
            self.patient = patient
            self.study = study
            self.date = date
            self.thicknessMM = thicknessMM
            self.readings = readings
            self.nonTargets = nonTargets
            self.newLesion = newLesion
            self.revision = revision
        }
    }

    public struct Result: Equatable, Sendable {
        public let date: Date
        public let sum: Decimal?
        public let baseline: Decimal
        public let nadir: Decimal
        public let nadirDate: Date
        public let nadirRevision: UUID
        public let targets: Response
        public let overall: Response
        public let limitation: Limitation?
    }

    public struct Episode: Codable, Equatable, Sendable {
        public let rules: String
        public fileprivate(set) var baseline: Visit
        public fileprivate(set) var visits: [Visit]
        public let revision: UUID
        public fileprivate(set) var reviewedAt: Date?

        public init(baseline: Visit, visits: [Visit]) throws {
            rules = TargetResponse.version
            self.baseline = baseline
            self.visits = visits.sorted { $0.date < $1.date }
            revision = UUID()
            _ = try calculate()
        }

        fileprivate func holds(_ study: String) -> Bool { ([baseline]+visits).contains { $0.study == study } }

        public func calculate() throws -> [Result] {
            let targets = baseline.readings
            guard rules == TargetResponse.version, !targets.isEmpty else { throw Limitation.noTargets }
            guard targets.count <= 5, Dictionary(grouping:targets,by:\.organ).values.allSatisfy({ $0.count <= 2 })
            else { throw Limitation.tooManyTargets }
            guard !baseline.patient.isEmpty, Set(targets.map(\.track)).count == targets.count else {
                throw Limitation.conflictingIdentity
            }
            let groups = Dictionary(uniqueKeysWithValues:targets.map { ($0.track,$0.organ) })
            var studies = Set<String>()
            var revisions = Set<UUID>()
            var date = Date.distantPast
            for visit in [baseline]+visits {
                guard visit.patient == baseline.patient, !visit.study.isEmpty,
                      studies.insert(visit.study).inserted, revisions.insert(visit.revision).inserted,
                      Set(visit.readings.map(\.track)).count == visit.readings.count else {
                    throw Limitation.conflictingIdentity
                }
                guard visit.date > date else { throw Limitation.invalidChronology }
                date = visit.date
                guard visit.thicknessMM > 0, visit.thicknessMM <= 5 else { throw Limitation.unsupportedAcquisition }
                for reading in visit.readings {
                    guard groups[reading.track] == reading.organ, !reading.revision.isEmpty else {
                        throw Limitation.conflictingIdentity
                    }
                    if case let .length(length) = reading.value, length.isNaN || length <= 0 {
                        throw Limitation.incompatibleMeasurement
                    }
                }
            }
            guard targets.allSatisfy({ reading in
                guard case let .length(mm) = reading.value else { return false }
                return mm >= (reading.organ == .lymphNodes ? 15 : 10)
            }) else { throw Limitation.invalidBaseline }
            let initial = targets.compactMap(\.value.millimetres).reduce(Decimal.zero,+)
            var minimum = initial, minimumVisit = baseline
            var completeResponse = false
            var disappeared = Set<UUID>()
            var results = [Result]()
            for visit in visits {
                let lengths = visit.readings.compactMap(\.value.millimetres)
                let allMeasured = lengths.count == targets.count
                let subtotal = lengths.reduce(Decimal.zero,+)
                let sum = allMeasured ? subtotal : nil
                let complete = allMeasured && visit.readings.allSatisfy { reading in
                    if reading.value == .disappeared { return true }
                    // A node too small to measure counts as its 5 mm here as in the sum.
                    guard reading.organ == .lymphNodes, let length = reading.value.millimetres else { return false }
                    return length < 10
                }
                // Only a target that was gone in a complete response reappears.
                // A node that stayed below the limit has a sum to grow from.
                let reappeared = visit.readings.contains { reading in
                    disappeared.contains(reading.track) && (reading.value.millimetres ?? 0) > 0
                }
                let response: Response
                var limitation: Limitation?
                if complete { response = .CR }
                else if reappeared { response = .NE; limitation = .reappearance }
                else if minimum == 0 && subtotal > 0 { response = .NE; limitation = .zeroNadir }
                else if minimum > 0 && subtotal*100 >= minimum*120 && subtotal-minimum >= 5 {
                    // Even the lower bound can establish progression. An
                    // incomplete sum is never reported or used as a nadir.
                    response = .PD
                } else if !allMeasured { response = .NE }
                // Neither PR nor SD follows a complete response.
                else if completeResponse { response = .NE; limitation = .reappearance }
                else if subtotal*100 <= initial*70 { response = .PR }
                else { response = .SD }
                let overall: Response
                if response == .PD || visit.newLesion == .unequivocal || visit.nonTargets == .progressing {
                    overall = .PD
                    limitation = nil
                } else if visit.newLesion == .indeterminate {
                    overall = .NE
                    limitation = .indeterminateNewLesion
                } else if response == .CR && visit.nonTargets != .complete { overall = .PR }
                else { overall = response }
                results.append(Result(date:visit.date,sum:sum,baseline:initial,nadir:minimum,
                                      nadirDate:minimumVisit.date,nadirRevision:minimumVisit.revision,
                                      targets:response,overall:overall,limitation:limitation))
                if let sum, sum < minimum { minimum = sum; minimumVisit = visit }
                if overall == .CR {
                    completeResponse = true
                    disappeared.formUnion(visit.readings.filter { $0.value == .disappeared }.map(\.track))
                }
            }
            return results
        }
    }

    public struct Journal: Codable, Sendable {
        public private(set) var revisions = [Episode]()
        public init() {}
        public var current: Episode? { revisions.last }
        public mutating func revise(baseline: Visit, visits: [Visit]) throws {
            if let current, current.baseline.patient != baseline.patient { throw Limitation.conflictingIdentity }
            revisions.append(try Episode(baseline:baseline,visits:visits))
        }
        public mutating func review(_ revision: UUID, at date: Date = Date()) {
            guard current?.revision == revision, let current, current.reviewedAt == nil,
                  let results = try? current.calculate(), !results.isEmpty else { return }
            revisions[revisions.count-1].reviewedAt = date
        }
        public mutating func undoLast() { _ = revisions.popLast() }

        /// The readings of measurements known by another key from now on keep
        /// what was reviewed, as the links do (`LesionFollowUp.History.move`).
        @discardableResult public mutating func move(_ keys: [String:String]) -> Bool {
            func moved(_ visit: Visit) -> Visit {
                var visit = visit
                for i in visit.readings.indices {
                    if let key = keys[visit.readings[i].revision] { visit.readings[i].revision = key }
                }
                return visit
            }
            return update { episode in
                episode.baseline = moved(episode.baseline)
                episode.visits = episode.visits.map(moved)
            }
        }

        /// The readings follow their lesion to its one track, as the links do
        /// (`LesionFollowUp.History.unify`). A visit that reads two of the tracks
        /// has them for two lesions, and its episode stays as it is.
        @discardableResult public mutating func unify(_ tracks: Set<UUID>, as track: UUID) -> Bool {
            let all = tracks.union([track])
            return update { episode in
                var visits = [episode.baseline]+episode.visits
                guard visits.allSatisfy({ $0.readings.filter { all.contains($0.track) }.count <= 1 }) else { return }
                for i in visits.indices {
                    for j in visits[i].readings.indices where tracks.contains(visits[i].readings[j].track) {
                        visits[i].readings[j].track = track
                    }
                }
                episode.baseline = visits.removeFirst()
                episode.visits = visits
            }
        }

        /// The dates the exams have now, by study. A correction that leaves the
        /// visits in their order changes no result. One that does not leaves the
        /// episode with the dates it was calculated from.
        @discardableResult public mutating func follow(dates: [String:Date]) -> Bool {
            update { episode in
                var visits = [episode.baseline]+episode.visits
                for i in visits.indices { visits[i].date = dates[visits[i].study] ?? visits[i].date }
                guard zip(visits,visits.dropFirst()).allSatisfy({ $0.date < $1.date }) else { return }
                episode.baseline = visits.removeFirst()
                episode.visits = visits
            }
        }

        private mutating func update(_ change: (inout Episode) -> Void) -> Bool {
            var updated = revisions
            for i in updated.indices { change(&updated[i]) }
            guard updated != revisions else { return false }
            revisions = updated
            return true
        }

        /// How much of the open exams the journal is about; nil when it holds
        /// none of them, and is of other exams. First comes the one that has both
        /// visits of the interval, then the one the later visit would continue.
        fileprivate func relevance(earlier: String, later: String, open: Set<String>) -> Int? {
            guard revisions.contains(where:{ episode in open.contains(where:episode.holds) }), let current else { return nil }
            var points = 0
            if current.holds(earlier) { points += 2 }
            if current.holds(later) { points += current.holds(earlier) ? 4 : 1 }
            if current.visits.last?.study == earlier { points += 2 }
            return points
        }
    }
}

extension FollowUpStore {
    /// Gives one lesion the one `track` in every journal, those of intervals that
    /// are not open included. False when one of them has the tracks for different
    /// lesions, and then none is written.
    public func unify(_ tracks: Set<UUID>, as track: UUID) throws -> Bool {
        var changed = [(name: String, links: LesionFollowUp.History)]()
        for name in names(Self.links) {
            guard var links = try? read(name,as:LesionFollowUp.History.self), links.holds(tracks) else { continue }
            guard links.unify(tracks,as:track) else { return false }
            changed.append((name,links))
        }
        for (name,links) in changed { try write(links,name) }
        for name in names(Self.responses) {
            guard var journal = try? read(name,as:TargetResponse.Journal.self), journal.unify(tracks,as:track) else { continue }
            try write(journal,name)
        }
        return true
    }
}

/// The journals of response are found by the exams they hold. The patient ID,
/// the name and the birth date can be corrected, and none of them leads to one.
extension FollowUpStore {
    public struct Response {
        public let name: String
        public let journal: TargetResponse.Journal
    }

    /// The journal of the interval from `earlier` to `later`, digests of Study
    /// Instance UIDs as in `TargetResponse.Visit.study`, among those that hold
    /// one of the `open` exams. `unreadable` says that a journal could not be
    /// read, whose exams are unknown.
    public func response(earlier: String, later: String, open: Set<String>) -> (found: Response?, unreadable: Bool) {
        var best: (points: Int, last: Date, visits: Int, response: Response)?
        var unreadable = false
        for name in names(Self.responses) {
            do {
                guard let journal = try read(name,as:TargetResponse.Journal.self), let current = journal.current,
                      let points = journal.relevance(earlier:earlier,later:later,open:open.union([earlier,later])) else { continue }
                let last = current.visits.last?.date ?? current.baseline.date, visits = current.visits.count
                if let best, (best.points,best.last,best.visits) >= (points,last,visits) { continue }
                best = (points,last,visits,Response(name:name,journal:journal))
            } catch { unreadable = true }
        }
        return (best?.response,unreadable)
    }
}
