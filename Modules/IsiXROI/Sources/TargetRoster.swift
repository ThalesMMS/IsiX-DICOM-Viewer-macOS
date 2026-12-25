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

extension TargetResponse {
    /// What the reader says of a target in the later exam.
    public enum Answer: CaseIterable, Sendable { case measured, disappeared, tooSmall, missing, notTarget }

    /// The targets for which no state was given, and those whose pair was not
    /// reviewed as a target in both exams. No response is calculated without them.
    public struct Unanswered: Error, Equatable, Sendable {
        public let open: [UUID]
        public let unreviewed: [UUID]
        public init(open: [UUID], unreviewed: [UUID]) {
            self.open = open
            self.unreviewed = unreviewed
        }
    }

    /// The targets a time point has to answer for: those of the earlier exam and,
    /// when the episode goes on, those of its baseline. One with no measurement in
    /// the later exam is among them, since leaving it out changes the sum. That
    /// it has none says nothing of the lesion: the reader does.
    public struct Roster: Sendable {
        public typealias Link = LesionFollowUp.History.Link
        public typealias Selection = LesionFollowUp.ReportSelection

        /// A measurement of an exam and what it is known by.
        public struct Entry: Sendable {
            public let item: LesionFollowUp.Observation
            public let revision: LesionFollowUp.Revision
            public init(item: LesionFollowUp.Observation, revision: LesionFollowUp.Revision) {
                self.item = item
                self.revision = revision
            }
        }

        public enum Evidence: Equatable, Sendable {
            /// Reviewed as a target in both exams.
            case pair(Selection,Selection)
            /// Measured in the earlier exam alone, with its type when it was reviewed.
            case earlier(Selection?)
            /// Not measured in the earlier exam: the episode has had nothing of it since one before.
            case neither
            /// Measured in both exams, but not reviewed as a target in the two.
            case unreviewed(target: Bool)
        }

        public struct Subject: Equatable, Sendable {
            public let track: UUID
            /// The organ it has in the episode.
            public let organ: Organ?
            /// Of its measurement in the earlier exam, or of the last one it had.
            public let revision: String
            public let evidence: Evidence
            /// With nothing in the earlier exam to be paired with, the measurements of the
            /// later one that can be its own: those of no other lesion. The reader says which.
            public fileprivate(set) var measurements: [String] = []
            public var answers: [Answer] {
                switch evidence {
                case .pair: [.measured,.disappeared,.tooSmall,.missing]
                case .earlier: [.disappeared,.missing,.notTarget]
                case .neither: (measurements.isEmpty ? [] : [.measured]) + [.disappeared,.missing]
                case .unreviewed: []
                }
            }
        }

        /// No baseline target is shorter than this (`Episode.calculate`).
        private static let shortestMM = 10.0

        public let subjects: [Subject]
        private let earlier: [Entry]
        private let later: [Entry]
        private let episode: Episode?

        /// `active` are the reviewed links of `history`, those of the interval;
        /// `preceding`, the reviewed ones of the interval before. The entries are
        /// all those of each exam. `episode` is given when it can be continued.
        public init(history: LesionFollowUp.History, active: [Link], preceding: [Link],
                    earlier: [Entry], later: [Entry], episode: Episode?) {
            let last = episode?.visits.last?.readings ?? []
            var subjects = active.compactMap { link -> Subject? in
                guard let prior = link.priorReport, let report = link.report,
                      prior.category == .target, report.category == .target else { return nil }
                // One that came back was chosen in the exam it came back in, and its pairs
                // from there on can have a track of their own.
                let known = last.first { $0.revision == prior.revision } ?? last.first { $0.track == link.track }
                return Subject(track:known?.track ?? link.track,organ:known?.organ,
                               revision:prior.revision,evidence:.pair(prior,report))
            }
            for entry in earlier where entry.item.valid && entry.item.covered && entry.item.unit == .mm {
                let key = entry.revision.key
                guard !subjects.contains(where:{ $0.revision == key }) else { continue }
                let known = last.first { $0.revision == key }
                let link = history.links.first { $0.refers(to:entry.revision,earlier:true) }
                let before = preceding.first { $0.current == [key] }
                if let link, later.contains(where:{ link.refers(to:$0.revision,earlier:false) }) {
                    // A target of the interval before is one until its pair says otherwise.
                    let category = link.priorReport?.category ?? .unspecified
                    let target = category == .target || (category == .unspecified && before?.report?.category == .target)
                    guard target || known != nil else { continue }
                    subjects.append(Subject(track:known?.track ?? link.track,organ:known?.organ,revision:key,
                                            evidence:.unreviewed(target:target)))
                    continue
                }
                // What it was reviewed as, in a pair whose other side is gone or
                // in the interval before.
                let report = [link?.priorReport,before?.report].compactMap { $0 }.first { $0.revision == key }
                let reviewed = report?.category == .target ? report : nil
                guard known != nil || reviewed != nil ||
                      (report?.category != .nonTarget && entry.item.value >= Self.shortestMM) else { continue }
                subjects.append(Subject(track:known?.track ?? before?.track ?? link?.track ?? UUID(),
                                        organ:known?.organ,revision:key,evidence:.earlier(reviewed)))
            }
            let unpaired = later.filter { entry in
                entry.item.valid && entry.item.covered && entry.item.unit == .mm && entry.item.value > 0 &&
                !history.pairs(entry.revision,withOneOf:earlier.map(\.revision))
            }.map(\.revision.key)
            for target in episode?.baseline.readings ?? [] where !subjects.contains(where:{ $0.track == target.track }) {
                let reading = last.first { $0.track == target.track }
                let isGone = reading?.measured == false
                subjects.append(Subject(track:target.track,organ:target.organ,revision:(reading ?? target).revision,
                                        evidence:isGone ? .neither : .unreviewed(target:false),measurements:isGone ? unpaired : []))
            }
            self.subjects = subjects
            self.earlier = earlier
            self.later = later
            self.episode = episode
        }

        /// The readings of the two exams. In a new baseline every target of the
        /// earlier exam needs an answer; in an episode that goes on, every one of
        /// its baseline, and no other target can join it. `measurements` has the one
        /// chosen for each target measured again after an exam without it.
        public func readings(continuing: Bool, _ choices: [UUID:(organ: Organ?, answer: Answer?)], measurements: [UUID:String] = [:])
            throws -> (baseline: [Reading], current: [Reading]) {
            let last = continuing ? episode?.visits.last?.readings ?? [] : []
            let tracks = Set(episode?.baseline.readings.map(\.track) ?? [])
            var baseline = [Reading](), current = [Reading]()
            var open = [UUID](), unreviewed = [UUID]()
            for subject in subjects {
                let choice = choices[subject.track]
                let measurement = measurements[subject.track].flatMap { subject.measurements.contains($0) ? $0 : nil }
                let answer = choice?.answer.flatMap { answer in
                    subject.answers.contains(answer) && (subject.evidence != .neither || answer != .measured || measurement != nil) ? answer : nil
                }
                if continuing {
                    if !tracks.contains(subject.track) {
                        guard choice?.organ == nil || answer == nil || answer == .notTarget else { throw Limitation.conflictingIdentity }
                        continue
                    }
                } else if subject.evidence == .neither || subject.evidence == .unreviewed(target:false) { continue }
                if case .unreviewed = subject.evidence { unreviewed.append(subject.track); continue }
                if answer == .notTarget && !continuing { continue }
                guard let answer, answer != .notTarget, let organ = choice?.organ else { open.append(subject.track); continue }
                let (start,end) = try reading(of:subject,organ:organ,answer:answer,measurement:measurement,last:last)
                if continuing {
                    guard last.contains(where:{ $0.track == start.track && $0.revision == start.revision && $0.organ == start.organ })
                    else { throw Limitation.conflictingIdentity }
                }
                baseline.append(start)
                current.append(end)
            }
            guard open.isEmpty, unreviewed.isEmpty else { throw Unanswered(open:open,unreviewed:unreviewed) }
            // One measurement is not of two lesions.
            let measured = current.filter(\.measured).map(\.revision)
            guard Set(measured).count == measured.count else { throw Limitation.conflictingIdentity }
            return (baseline,current)
        }

        private func reading(of subject: Subject, organ: Organ, answer: Answer, measurement: String?,
                             last: [Reading]) throws -> (Reading,Reading) {
            func item(_ entries: [Entry], _ key: String) -> LesionFollowUp.Observation? {
                entries.first { $0.revision.key == key }?.item
            }
            let state: Value? = switch answer {
            case .disappeared: .disappeared
            case .tooSmall: .tooSmall
            case .missing: .missing
            case .measured, .notTarget: nil
            }
            func first(_ selection: Selection?) -> Reading? {
                guard let selection, let old = item(earlier,subject.revision) else { return nil }
                return Reading(track:subject.track,organ:organ,selection:selection,item:old,reviewed:true)
            }
            /// As a target, by the length its organ is measured with.
            func target(_ item: LesionFollowUp.Observation) -> Selection? {
                Selection(kind:organ == .lymphNodes ? .shortAxis : .longAxis,category:.target,measurement:item,context:"viewer")
            }
            let start: Reading?
            var end: Reading?
            switch subject.evidence {
            case let .pair(prior,report):
                start = first(prior)
                end = item(later,report.revision).flatMap {
                    Reading(track:subject.track,organ:organ,selection:report,item:$0,reviewed:true,state:state)
                }
            case let .earlier(reviewed):
                start = first(reviewed ?? item(earlier,subject.revision).flatMap(target))
                if let start, let state { end = Reading(after:start,state:state) }
            case .neither:
                start = last.first { $0.track == subject.track }
                if let start, let state { end = Reading(after:start,state:state) }
                else if let measurement, let now = item(later,measurement), let selection = target(now) {
                    end = Reading(track:subject.track,organ:organ,selection:selection,item:now,reviewed:true)
                }
            case .unreviewed: start = nil
            }
            guard let start, let end else { throw Limitation.incompatibleMeasurement }
            // The organ of an episode does not change with the visit.
            guard start.organ == organ else { throw Limitation.conflictingIdentity }
            return (start,end)
        }
    }
}

extension LesionFollowUp.History {
    /// Whether what `reading` was calculated from, after `prior` in the visit
    /// before, still is there. `active` are the reviewed links of the interval.
    /// A target with nothing measured in the later exam has no link: it stands
    /// while its last measurement does and nothing was paired with it. One measured
    /// again after an exam without it has none either: it stands while the
    /// measurement chosen for it does, and is not the pair of another lesion.
    public func supports(_ reading: TargetResponse.Reading, after prior: TargetResponse.Reading, active: [Link],
                         earlier: [LesionFollowUp.Revision], later: [LesionFollowUp.Revision]) -> Bool {
        guard reading.track == prior.track else { return false }
        if reading.measured {
            guard prior.measured else {
                guard let source = later.first(where:{ $0.key == reading.revision }) else { return false }
                return !pairs(source,withOneOf:earlier)
            }
            // The two measurements tell the lesion. After one it came back with, the
            // pairs can have a track of their own.
            return active.contains { link in
                link.report?.revision == reading.revision &&
                link.priorReport?.revision == prior.revision && link.report?.category == .target &&
                link.priorReport?.category == .target &&
                link.report?.kind == (reading.organ == .lymphNodes ? .shortAxis : .longAxis)
            }
        }
        guard reading.revision == prior.revision else { return false }
        // Its last measurement is of an exam before, and was looked at there.
        guard prior.measured else { return true }
        guard let source = earlier.first(where:{ $0.key == prior.revision }) else { return false }
        return !links.contains { link in
            link.refers(to:source,earlier:true) && later.contains { link.refers(to:$0,earlier:false) }
        }
    }

    /// Whether a link has `later`, of the later exam, with one of the measurements `earlier`.
    fileprivate func pairs(_ later: LesionFollowUp.Revision, withOneOf earlier: [LesionFollowUp.Revision]) -> Bool {
        links.contains { link in link.refers(to:later,earlier:false) && earlier.contains { link.refers(to:$0,earlier:true) } }
    }
}
