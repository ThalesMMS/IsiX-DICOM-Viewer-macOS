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

/// What the selection asks of the database the images are in, and of the
/// destination. Declared here so that the decision does not reach the app;
/// the app implements it over its Core Data objects, on the thread of their
/// context, and the selection calls it there, synchronously. Anything the app
/// cannot answer is thrown: the rule then sends nothing.
public protocol RoutingCatalog {
    /// The files among `files` that the smart-album filter `filter` matches,
    /// in their order.
    func files(_ files: [RoutedFile], matchingFilter filter: String) throws -> [RoutedFile]

    /// The studies of the database whose patient UID is exactly `patientUID`.
    func studies(ofPatientUID patientUID: String) throws -> [RoutedStudy]

    /// Every file of every series of `study`.
    func files(of study: RoutedStudy) throws -> [RoutedFile]

    /// The number of files of the study of `file`, as the database counts them.
    func fileCount(ofStudyOf file: RoutedFile) throws -> Int32

    /// The number of images `node` reports for each study it answers with
    /// when asked for `studyInstanceUID`; empty when it answers none.
    func remoteImageCounts(ofStudyInstanceUID studyInstanceUID: String, on node: DICOMNode) throws -> [Int32]
}

/// What a rule cannot work out about its images.
public struct RoutingSelectionError: Error, Sendable, Hashable {
    public var reason: String

    public init(_ reason: String) {
        self.reason = reason
    }

    /// The reason an exception gives, without the addresses of the objects it
    /// names: the same problem reads the same for every image.
    public init(raised reason: String) {
        self.reason = reason.replacingOccurrences(of: " 0x[0-9a-fA-F]+", with: "", options: .regularExpression)
    }
}

/// Which imported files each autorouting rule sends.
public enum RoutingSelection {
    /// The files of one rule, for the queue.
    public struct Pick: Sendable, Hashable {
        public var rule: RoutingRule
        public var files: [RoutedFile]

        public init(rule: RoutingRule, files: [RoutedFile]) {
            self.rule = rule
            self.files = files
        }
    }

    /// What a rule did with the files it was applied to.
    public struct Outcome: Sendable, Hashable {
        /// Why a rule takes none of the files it was given, or not now.
        public enum Refusal: Sendable, Hashable {
            /// None matches its filter, filter type and images only.
            case noMatch
            /// Its filter cannot be applied.
            case filterError(String)
            /// Its destination has the studies of those that match.
            case alreadyThere
            /// Something else about the images cannot be worked out.
            case failed(String)
            /// Its schedule applies it at this date.
            case waits(until: Date)
            /// The time window of its schedule cannot be read.
            case unreadableWindow
            /// The images are not in a local database.
            case notLocal
        }

        public var rule: RoutingRule
        /// What it sends: those it takes of the files given, and earlier studies.
        public var files: [RoutedFile]
        /// The IDs of the files it takes of those given.
        public var taken: Set<String>
        /// Nil when it takes some.
        public var refusal: Refusal?

        public init(rule: RoutingRule, files: [RoutedFile] = [], taken: Set<String> = [], refusal: Refusal? = nil) {
            self.rule = rule
            self.files = files
            self.taken = taken
            self.refusal = refusal
        }

        /// The files for the queue; nil without any.
        public var pick: Pick? {
            files.isEmpty ? nil : Pick(rule: rule, files: files)
        }

        /// How many of the files given are taken by one rule or another.
        public static func takenCount(_ outcomes: [Outcome]) -> Int {
            outcomes.reduce(into: Set<String>()) { $0.formUnion($1.taken) }.count
        }
    }

    /// Applies each activated rule of `rules`, in their order, to `files`,
    /// and logs which rule matched how many: the rules that matched files,
    /// with their files.
    public static func apply(_ rules: [RoutingRule], to files: [RoutedFile], nodes: [DICOMNode],
                             databasePath: String, catalog: some RoutingCatalog, now: Date = Date()) -> [Pick] {
        outcomes(of: rules, for: files, nodes: nodes, databasePath: databasePath, catalog: catalog, now: now).compactMap(\.pick)
    }

    /// The same, with what became of the files under each activated rule.
    public static func outcomes(of rules: [RoutingRule], for files: [RoutedFile], nodes: [DICOMNode],
                                databasePath: String, catalog: some RoutingCatalog, now: Date = Date()) -> [Outcome] {
        rules.filter(\.isActivated).map { rule in
            let outcome = self.outcome(of: rule, for: files, nodes: nodes, databasePath: databasePath, catalog: catalog, now: now)

            // Which rule queued which images, so a send that surprises someone
            // can be traced to the rule that asked for it.
            let filter = rule.entry[RoutingRule.Key.filter]
            let filterText: String
            if case .string(let text)? = filter, !text.isEmpty {
                filterText = ", filter: " + text
            } else {
                filterText = ""
            }
            let problem: String
            switch outcome.refusal {
            case .filterError(let reason): problem = "; its filter cannot be applied: " + reason
            case .failed(let reason): problem = "; it could not be applied: " + reason
            default: problem = ""
            }
            NSLog(" Autorouting rule \"%@\" -> %@: %d of %d image(s) matched%@%@",
                  rule.loggedName, rule.entry[RoutingRule.Key.destination]?.text ?? "(null)",
                  Int32(truncatingIfNeeded: outcome.files.count), Int32(truncatingIfNeeded: files.count), filterText, problem)
            return outcome
        }
    }

    private static func outcome(of rule: RoutingRule, for files: [RoutedFile], nodes: [DICOMNode],
                                databasePath: String, catalog: some RoutingCatalog, now: Date) -> Outcome {
        func reason(_ error: any Error) -> String {
            (error as? RoutingSelectionError)?.reason ?? error.localizedDescription
        }
        let matching: [RoutedFile]
        do {
            matching = try self.matching(rule, of: files, catalog: catalog)
        } catch {
            return Outcome(rule: rule, refusal: .filterError(reason(error)))
        }
        guard !matching.isEmpty else { return Outcome(rule: rule, refusal: .noMatch) }
        do {
            let chosen = try toSend(matching, for: rule, nodes: nodes, databasePath: databasePath, catalog: catalog, now: now)
            let taken = Set(files.map(\.id)).intersection(chosen.map(\.id))
            return Outcome(rule: rule, files: chosen, taken: taken, refusal: taken.isEmpty ? .alreadyThere : nil)
        } catch {
            return Outcome(rule: rule, refusal: .failed(reason(error)))
        }
    }

    /// The files `rule` sends of `files`:
    /// - those its filter matches, of the files the app generated (filter
    ///   type 1) or imported (2) when it asks for them;
    /// - only image storage when it asks for images only;
    /// - when any are left, the files of up to `previousStudies` earlier
    ///   studies of each study's patient that the rule's destination has not
    ///   been given within three hours (`PreviousRoutingStudies`);
    /// - with a C-FIND test, without the studies the destination already has
    ///   with at least as many images.
    public static func files(for rule: RoutingRule, of imported: [RoutedFile], nodes: [DICOMNode],
                             databasePath: String, catalog: some RoutingCatalog, now: Date = Date()) throws -> [RoutedFile] {
        let files = try matching(rule, of: imported, catalog: catalog)
        guard !files.isEmpty else { return files }
        return try toSend(files, for: rule, nodes: nodes, databasePath: databasePath, catalog: catalog, now: now)
    }

    /// The files the settings of `rule` match.
    private static func matching(_ rule: RoutingRule, of imported: [RoutedFile], catalog: some RoutingCatalog) throws -> [RoutedFile] {
        var files = imported
        switch rule.filterType {
        case 1: files = files.filter(\.isGeneratedByApp)
        case 2: files = files.filter(\.isImported)
        default: break
        }
        files = try catalog.files(files, matchingFilter: rule.effectiveFilter ?? "")

        if rule.imagesOnly {
            files = files.filter(\.isImageStorage)
        }
        return files
    }

    /// The matching `files`, with the earlier studies and without what the
    /// destination has, as `rule` asks.
    private static func toSend(_ matching: [RoutedFile], for rule: RoutingRule, nodes: [DICOMNode],
                               databasePath: String, catalog: some RoutingCatalog, now: Date) throws -> [RoutedFile] {
        var earlier: [RoutedFile] = []
        do {
            if rule.previousStudies > 0 {
                try addPreviousStudyFiles(to: &earlier, for: rule, of: matching, nodes: nodes, databasePath: databasePath,
                                          catalog: catalog, now: now)
            }
            let files = matching + earlier
            guard rule.cfindTest else { return files }
            return try withoutStudiesAlreadyThere(files, rule: rule, nodes: nodes, catalog: catalog)
        } catch {
            // Nothing is queued: the earlier studies go when the rule is applied again.
            if let node = RoutingDestination.resolve(named: rule.destinationName, in: nodes, ruleName: rule.name).node {
                PreviousRoutingStudies.release(studies: Set(earlier.compactMap(\.study.studyInstanceUID)), node: node, databasePath: databasePath)
            }
            throw error
        }
    }

    /// Adds to `added` the files of the earlier studies that go with `files`.
    private static func addPreviousStudyFiles(to added: inout [RoutedFile], for rule: RoutingRule, of files: [RoutedFile], nodes: [DICOMNode],
                                              databasePath: String, catalog: some RoutingCatalog, now: Date) throws {
        let node = RoutingDestination.resolve(named: rule.destinationName, in: nodes, ruleName: rule.name).node
        var currentStudies: [RoutedStudy] = []
        var currentIDs = Set<String>()
        for file in files where currentIDs.insert(file.study.id).inserted {
            currentStudies.append(file.study)
        }

        var selected = Set<String>()
        for study in currentStudies {
            guard let node, let patientUID = study.patientUID, !patientUID.isEmpty else { continue }
            let candidates = try catalog.studies(ofPatientUID: patientUID).sorted(by: isListedBefore)
            var remaining = rule.previousStudies
            for prior in candidates {
                if currentIDs.contains(prior.id) { continue }
                if !PreviousRoutingStudies.matches(prior, currentStudy: study, modality: rule.previousModality,
                                                   description: rule.previousDescription) { continue }
                let exhausted = remaining <= 0
                remaining -= 1
                if exhausted { break }
                if !selected.insert(prior.id).inserted { continue }
                var priorFiles = try catalog.files(of: prior)
                if rule.imagesOnly {
                    priorFiles = priorFiles.filter(\.isImageStorage)
                }
                if !priorFiles.isEmpty && PreviousRoutingStudies.reserve(study: prior.studyInstanceUID ?? "", node: node,
                                                                        databasePath: databasePath, now: now) {
                    added += priorFiles
                }
            }
        }
    }

    /// The order the earlier studies are tried in: the most recent first,
    /// then by Study Instance UID; a study without a date last, and one
    /// without a UID before the others of its date.
    static func isListedBefore(_ left: RoutedStudy, _ right: RoutedStudy) -> Bool {
        switch (left.date, right.date) {
        case let (l?, r?) where l != r: return l > r
        case (nil, _?): return false
        case (_?, nil): return true
        default: break
        }
        switch (left.studyInstanceUID, right.studyInstanceUID) {
        case let (l?, r?): return (l as NSString).compare(r) == .orderedAscending
        case (nil, _?): return true
        default: return false
        }
    }

    /// `files` without the studies the rule's destination already has with
    /// at least as many images as here.
    static func withoutStudiesAlreadyThere(_ files: [RoutedFile], rule: RoutingRule, nodes: [DICOMNode],
                                           catalog: some RoutingCatalog) throws -> [RoutedFile] {
        // The first file of each study stands for it.
        var studies: [(uid: String, file: RoutedFile)] = []
        var seen = Set<[UInt16]>()
        for file in files {
            guard let uid = file.study.studyInstanceUID else {
                throw RoutingSelectionError("an image has no Study Instance UID to ask the destination for")
            }
            if seen.insert(Array(uid.utf16)).inserted {
                studies.append((uid, file))
            }
        }

        var kept = files
        for (uid, file) in studies {
            guard let node = RoutingDestination.firstActivatedNode(named: rule.destinationName, in: nodes) else { continue }
            let counts = try catalog.remoteImageCounts(ofStudyInstanceUID: uid, on: node)
            guard let reported = counts.last else { continue }
            if counts.count > 1 {
                NSLog("Uh? multiple studies with same StudyInstanceUID on the distal node....")
            }
            if reported >= (try catalog.fileCount(ofStudyOf: file)) {
                NSLog("Already available on the distant node : we will not send it.")
                kept.removeAll { $0.study.studyInstanceUID.map { ($0 as NSString).isEqual(to: uid) } == true }
            }
        }
        return kept
    }
}
