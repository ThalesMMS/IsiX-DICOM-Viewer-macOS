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
import IsiXDICOMNetwork
@_spi(IsiXHost) import IsiXPluginKit

/// What one refresh of the Modality Worklist window found.
struct ModalityWorklistAnswer: Sendable {
    /// A node that could not be asked, and why.
    struct Failure: Sendable, Equatable {
        var node: String
        var reason: String
    }

    var procedures: [ScheduledProcedure]
    var failures: [Failure]
    /// How many nodes were asked: 0 when Locations has no worklist node.
    var askedNodes: Int
}

/// The Modality Worklist window's work outside the window: the C-FIND of the
/// Modality Worklist model on every node Locations marks for it, and the
/// search of the received studies that match the scheduled steps.
///
/// The C-FIND is the one the plugin API sends (PluginCFind), with the node's
/// entry, so the node's TLS settings and the network timeouts apply as they do
/// to the Query window's associations. The database is only read: the window
/// shows which steps have arrived and changes nothing of the studies.
enum ModalityWorklistService {
    typealias Source = ModalityWorklistQuery.Source

    static func sources() -> [Source] {
        ModalityWorklistQuery.sources(DICOMNodeService.store.dicomNodes())
    }

    /// Asks the selected worklist nodes of Locations, one after the other, on a
    /// thread of its own: an association blocks until the node answers or
    /// the timeout ends.
    static func refresh(filter: ModalityWorklistQuery.Filter, sources: [Source]) async -> ModalityWorklistAnswer {
        return await Task.detached(priority: .userInitiated) {
            ModalityWorklistService.query(sources: sources, filter: filter, now: Date())
        }.value
    }

    /// The scheduled steps of the selected sources, merged, and the nodes that failed.
    static func query(sources: [Source], filter: ModalityWorklistQuery.Filter, now: Date) -> ModalityWorklistAnswer {
        let keys: [PluginQueryKeys.Key]
        do {
            keys = try ModalityWorklistQuery.keys(for: filter, now: now)
        } catch {
            let reason = NSLocalizedString("A filter holds a backslash or a control character.", comment: "Modality Worklist window, a filter DICOM cannot send")
            return ModalityWorklistAnswer(procedures: [], failures: sources.map { .init(node: $0.name, reason: reason) },
                                          askedNodes: sources.count)
        }
        var answers: [[ScheduledProcedure]] = []
        var failures: [ModalityWorklistAnswer.Failure] = []
        for source in sources {
            let node = source.node
            let name = source.name
            do {
                let identifier = try CFindKeysCoding.identifier(for: keys)
                let matches = try PluginCFind.run(entry: node.propertyList, abstractSyntax: ModalityWorklistQuery.abstractSyntax,
                                                  identifier: identifier)
                answers.append(matches.map { match in
                    ScheduledProcedure(values: CFindKeysCoding.values(of: match, keys: keys), node: name)
                }.filter(filter.includes))
            } catch {
                NSLog("Modality Worklist: %@ failed: %@", name, LogText.error(error))
                failures.append(.init(node: name, reason: IsiXUserMessage(for: error)))
            }
        }
        return ModalityWorklistAnswer(procedures: ScheduledProcedure.merged(answers), failures: failures, askedNodes: sources.count)
    }

    /// The study each step that has arrived was found as, by the step's
    /// identity: the studies of the local database with one of the steps'
    /// Study Instance UIDs, Accession Numbers or Patient IDs, read on the main
    /// thread, which owns the database's context.
    @MainActor
    static func matches(for procedures: [ScheduledProcedure]) -> [String: WorklistReceivedStudy] {
        guard !procedures.isEmpty, let database = BrowserDatabaseSource.process.activeLocalDatabase else { return [:] }
        let values = ModalityWorklistMatching.lookupValues(of: procedures)
        var terms: [NSPredicate] = []
        if !values.studyInstanceUIDs.isEmpty {
            terms.append(NSPredicate(format: "studyInstanceUID IN %@", argumentArray: [values.studyInstanceUIDs]))
        }
        if !values.accessionNumbers.isEmpty {
            terms.append(NSPredicate(format: "accessionNumber IN %@", argumentArray: [values.accessionNumbers]))
        }
        if !values.patientIDs.isEmpty {
            terms.append(NSPredicate(format: "patientID IN %@", argumentArray: [values.patientIDs]))
        }
        guard !terms.isEmpty else { return [:] }
        let found = (database.objects(forEntity: database.studyEntity(),
                                      predicate: NSCompoundPredicate(orPredicateWithSubpredicates: terms)) ?? [])
            .compactMap { $0 as? DicomStudy }
        let studies = found.map { study in
            ReceivedStudy(studyInstanceUID: study.studyInstanceUID, accessionNumber: study.accessionNumber, patientID: study.patientID,
                          date: study.date)
        }
        var matches: [String: WorklistReceivedStudy] = [:]
        for procedure in procedures {
            if let received = ModalityWorklistMatching.received(procedure, among: studies) { matches[procedure.id] = received }
        }
        return matches
    }

    /// The study of the local database a step arrived as, nil once it has
    /// been deleted or moved to another database.
    @MainActor
    static func study(of received: WorklistReceivedStudy) -> DicomStudy? {
        guard !received.studyInstanceUID.isEmpty, let database = BrowserDatabaseSource.process.activeLocalDatabase else { return nil }
        return (database.objects(forEntity: database.studyEntity(),
                                 predicate: NSPredicate(format: "studyInstanceUID == %@", received.studyInstanceUID)) ?? [])
            .compactMap { $0 as? DicomStudy }.first
    }
}
