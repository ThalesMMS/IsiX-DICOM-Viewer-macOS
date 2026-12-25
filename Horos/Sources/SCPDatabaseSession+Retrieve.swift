/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation,  version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE.  See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos.  If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program:   OsiriX
  Copyright (c) OsiriX Team
  All rights reserved.
  Distributed under GNU - LGPL
  
  See http://www.osirix-viewer.com/copyright.html for details.
     This software is distributed WITHOUT ANY WARRANTY; without even
     the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
     PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import Foundation
import IsiXContracts
import IsiXDICOMNetwork

/// The C-MOVE and C-GET the listener answers: the files of the matching
/// studies, series or images, read through `LocalMetadataQuerying`
/// (SCPLocalQuery), each once, in path order, with the network log entry of
/// the retrieve.
extension SCPDatabaseSession {

    func startRetrieve(withSOPClass sopClass: String, identifier: IsiXDCMTKDataset,
                       moveDestination destination: Data?) -> IsiXDCMTKSCPRequestStart {
        let elements = Self.elements(of: identifier)
        if let refused = Self.start(SCPRequestCheck.check(service: .retrieve, sopClass: sopClass, elements: elements)) {
            return refused
        }
        moveDestination = destination.map { Array($0) } ?? []
        // An association can ask for several retrieves: nothing of the
        // previous one stays, even when this one matches nothing.
        retrievePaths = nil
        retrievePosition = 0
        retrieveUIDs.removeAll()
        retrieveLog = nil
        autoreleasepool { prepareRetrieve(identifier, elements: elements) }
        guard retrievePaths != nil else { return .failed }
        return retrieveCount > 0 ? .matches : .noMatch
    }

    var retrieveCount: Int { retrievePaths?.count ?? 0 }

    func nextRetrievePath() -> String? {
        if Thread.current.isCancelled { return nil }
        guard let paths = retrievePaths, retrievePosition < paths.count else { return nil }
        let path = paths[retrievePosition]
        retrievePosition += 1
        return path
    }

    func retrieveUID(forPath path: String) -> String? { retrieveUIDs[path] }

    func retrieveCompleted(_ completed: UInt, failed: UInt, status: UInt16) {
        guard let log = retrieveLog else { return }
        // The provider returns a pending response after the final suboperation,
        // followed by the actual status. Wait for it before closing this entry.
        if status == 0xff00 && retrievePosition == retrieveCount { return }
        log["logNumberReceived"] = NSNumber(value: completed)
        if failed > 0 { log["logNumberError"] = NSNumber(value: failed) }
        if status != 0xff00 {
            log["logMessage"] = status == 0 && failed == 0 ? "Complete" : "Incomplete"
            retrieveLog = nil
        }
        log["logEndTime"] = Date()
        (LogManager.currentLogManager() as? LogManager)?.addLogLine(log)
    }

    func cancelRetrieve() {
        if let log = retrieveLog {
            log["logMessage"] = "Cancelled"
            log["logEndTime"] = Date()
            (LogManager.currentLogManager() as? LogManager)?.addLogLine(log)
            retrieveLog = nil
        }
        retrievePaths = nil
        retrieveUIDs.removeAll()
        retrievePosition = 0
    }

    /// A successful read with no matches sets an empty list. Keep the list
    /// nil on a failed database read so the peer sees a terminal failure.
    private func prepareRetrieve(_ identifier: IsiXDCMTKDataset, elements: [SCPIdentifierElement]) {
        let level = Self.level(of: identifier)
        let predicates = fetchPredicates(identifier, elements: elements, level: level)
        // The condition is made of the values the peer asked for, a patient's
        // identifier among them: the log is told the level and the keys.
        let asked = elements.map { $0.name }.joined(separator: ", ")
        func failed(_ what: String) {
            NSLog("prepareMoveForDataSet exception")
            NSLog("%@", what)
            NSLog("%@ level, keys %@", level ?? "(null)", asked)
        }
        guard let queryLevel = level.flatMap(SCPQueryLevel.init(rawValue:)) else {
            failed("no entity for the level \(level ?? "(null)")")
            // There is no corresponding local entity at this level.
            retrievePaths = []
            return
        }
        let logged = networkLogsActive
        let query = SCPLocalQuery.retrieve(level: queryLevel, predicates: predicates, logged: logged)
        let records: [LocalMetadataRecord]
        do {
            records = try localMetadata.records(matching: query) { read in
                if Thread.current.isCancelled { return false }
                if read.total != 0 { Thread.current.progress = CGFloat(Float(read.read) / Float(read.total)) }
                return true
            }.records
        } catch LocalMetadataQueryError.raised(let description) {
            // What the database raised quotes the condition.
            failed("the database raised " + LogText.shape(of: description))
            return
        } catch {
            // No database, or a read that failed: nothing to send.
            return
        }
        updateRetrieveLog(records, level: queryLevel, logged: logged)
        retrievePaths = SCPLocalQuery.files(of: records)
        for record in records { retrieveUIDs.merge(record.fileUIDs) { first, _ in first } }
    }

    /// The network log entry of a retrieve: who asked, for whom, what.
    private func updateRetrieveLog(_ records: [LocalMetadataRecord], level: SCPQueryLevel, logged: Bool) {
        guard logged, let record = records.first else { return }
        let log = NSMutableDictionary()
        retrieveLog = log
        func set(_ value: Any?, _ key: String) {
            // An absent patient name or study description must not prevent
            // delivery of an otherwise matching instance.
            if let value { log[key] = value }
        }
        set(ListenerLogRules.retrieveParties(callingAETitle: callingAETitle, moveDestination: moveDestination), "logCallingAET")
        set(Date(), "logStartTime")
        set(Date(), "logEndTime")
        set("In Progress", "logMessage")
        set(NSNumber(value: 0), "logNumberReceived")
        set("Move", "logType")
        set("UTF-8", "logEncoding")
        let patient = log["logPatientName"].map { "\($0)" } ?? "(null)"
        set("\(Int32(bitPattern: UInt32(truncatingIfNeeded: time(nil))))\(Int32(bitPattern: UInt32(truncatingIfNeeded: arc4random())))\(patient)", "logUID")
        let names = SCPLocalQuery.logKeyPaths(level: level)
        set(record.object(at: names.patientName), "logPatientName")
        set(record.object(at: names.studyDescription), "logStudyDescription")
        // A study or series counts its files; images count themselves.
        let total = names.fileCount.map { Self.int(record.object(at: $0)) } ?? Int32(truncatingIfNeeded: records.count)
        set(NSNumber(value: total), "logNumberTotal")
        (LogManager.currentLogManager() as? LogManager)?.addLogLine(log)
    }
}
