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

import AppKit
import CoreData

// LogManager is implemented in Swift: the Objective-C name, the
// selectors and <Horos/LogManager.h> are those of the former class.
//
// Synchronization: every @synchronized (self) of the Objective-C locks self
// around the same statements. Each @try is a HorosObjCException.logged, whose
// exception is logged as N2LogException did; where everything inside the lock
// is in one, defer leaves the lock, and where a raise can reach the lock (the
// nil key of -removeFromCurrentLog:) it is HorosObjCException.synchronized.

/// `[value intValue]`: 0 for nil, and the value's own -intValue otherwise
/// (NSNumber, NSString); a value without one raises, as the message did.
fileprivate func intValue(_ value: Any?) -> Int32 {
    guard let value = value as AnyObject? else { return 0 }
    return (value.value(forKey: "intValue") as? NSNumber)?.int32Value ?? 0
}

/// `[value isEqualToString:string]`, NO for nil.
fileprivate func isString(_ value: Any?, _ string: String) -> Bool {
    return (value as? NSString)?.isEqual(to: string) ?? false
}

/// `[dictionary objectForKey:key]`: nil for a nil key.
fileprivate func object(_ dictionary: NSDictionary?, _ key: Any?) -> Any? {
    guard let key else { return nil }
    return dictionary?.object(forKey: key)
}

/// `[dictionary setObject:object forKey:key]`, which raises
/// NSInvalidArgumentException for a nil key.
fileprivate func setObject(_ dictionary: NSMutableDictionary, _ object: Any, _ key: Any?) {
    if let key = key as? NSCopying {
        dictionary.setObject(object, forKey: key)
    } else {
        _ = dictionary.perform(#selector(NSMutableDictionary.setObject(_:forKey:)), with: object, with: key)
    }
}

/// \brief Managed network logging
// @unchecked Sendable: the network threads and the browser share
// +currentLogManager. `_currentLogs`, its only mutable state, is read and
// changed only inside the @synchronized lock of self, as in the Objective-C.
@objc(LogManager)
public final class LogManager: NSObject, @unchecked Sendable {
    /// Made once, by whichever thread asks first: a global `let`. The lazy
    /// `var` it replaces could make two when two network threads asked first.
    private static let currentLogManagerInstance = LogManager(processGraph: ProcessGraph.process)

    private let _currentLogs = NSMutableDictionary()

    /// Where the entries that ended leave `_currentLogs` from. The network
    /// threads run no run loop and end soon after their last line, so a delayed
    /// perform asked for there never came.
    private static let endedLogsQueue = DispatchQueue(label: "LogManager.endedLogs", qos: .utility)

    /// _timer of an older header of the former Horos and OsiriX plugin SDK,
    /// exported at this field's offset for the plugins built with it: the
    /// timer that looked at the logs from time to time. Each message is
    /// written as it arrives and no timer runs: nothing here reads or writes
    /// it, and it is not retained.
    final unowned(unsafe) var _timer: Timer?

    /// The graph of the process, which answers from any thread whether the
    /// network logs are on and which database the browser shows: the logs are
    /// written from the network threads as well as from the main thread.
    private let processGraph: ProcessGraph

    @objc(currentLogManager)
    public class func currentLogManager() -> Any! {
        return currentLogManagerInstance
    }

    /// -init, the selector of the former class: a manager over the graph of the process.
    public override convenience init() {
        self.init(processGraph: ProcessGraph.process)
    }

    init(processGraph: ProcessGraph) {
        self.processGraph = processGraph
        super.init()
    }

    @objc(resetLogs)
    public func resetLogs() {
        let db = processGraph.browserDatabase

        // -updateLogDatabase:objectID: logs what its work raises.
        do {
            objc_sync_enter(self)
            defer { objc_sync_exit(self) }
            for case let (uid, _) in _currentLogs {
                let entry = _currentLogs.object(forKey: uid) as? NSDictionary
                // Its final line is saved already.
                if entry?.object(forKey: "ended") != nil { continue }
                self.updateLogDatabase(entry?.object(forKey: "dict") as? NSDictionary, objectID: entry?.object(forKey: "objectID") as? NSManagedObjectID)
            }

            _currentLogs.removeAllObjects()
        }

        HorosObjCException.logged("-[LogManager resetLogs]") {
            // A message to a nil database answered nil.
            guard let db else { return }
            let array = db.objects(forEntity: db.logEntryEntity(), predicate: NSPredicate(format: "message like[cd] %@", "In Progress"))
            for case let o as NSManagedObject in array ?? [] {
                o.setValue("Incomplete", forKey: "message")
            }
        }
    }

    @objc(updateLogDatabase:objectID:)
    @discardableResult
    func updateLogDatabase(_ dict: NSDictionary?, objectID: NSManagedObjectID?) -> Bool {
        var complete = false

        HorosObjCException.logged("-[LogManager updateLogDatabase:objectID:]") {
            // Off the main thread, a private-queue database; the entry is
            // read, changed and saved inside its context's queue.
            let database = self.processGraph.browserDatabase
            let worker: DicomDatabase? = Thread.isMainThread ? database : database?.privateQueueIndependentDatabase() as? DicomDatabase
            N2ManagedObjectContextPerformAndWait(worker?.managedObjectContext) {
            var logEntry: NSManagedObject? = nil

            if let objectID {
                logEntry = worker?.object(withID: objectID) as? NSManagedObject
            }

            if let logEntry {
                let state = dict?.value(forKey: "logMessage") as? String ?? ""
                let details = dict?.value(forKey: "logDetails") as? String
                logEntry.setValue(details.map { state + " — " + $0 } ?? state, forKey: "message")
                // A WADO attempt exists before any patient/study metadata arrives.
                for (input, output) in [("logPatientName", "patientName"), ("logStudyDescription", "studyName")] {
                    if let value = dict?.object(forKey: input) { logEntry.setValue(value, forKey: output) }
                }
                logEntry.setValue(NSNumber(value: intValue(dict?.value(forKey: "logNumberTotal"))), forKey: "numberImages")
                logEntry.setValue(NSNumber(value: intValue(dict?.value(forKey: "logNumberReceived"))), forKey: "numberSent")
                logEntry.setValue(NSNumber(value: intValue(dict?.value(forKey: "logNumberError"))), forKey: "numberError")

                var logEndTime = dict?.value(forKey: "logEndTime")

                let message = dict?.value(forKey: "logMessage")
                if (isString(message, "Complete") || isString(message, "Cancelled")) || isString(message, "Incomplete") {
                    if logEndTime == nil {
                        logEndTime = Date()
                    }

                    complete = true
                }

                if logEndTime != nil {
                    logEntry.setValue(logEndTime, forKey: "endTime")
                }

                HorosObjCException.logged("-[LogManager updateLogDatabase:objectID:]") {
                    try? logEntry.managedObjectContext?.save()
                }
            }
            }
        }

        return complete
    }

    @objc(removeFromCurrentLog:)
    func removeFromCurrentLog(_ uid: Any?) {
        HorosObjCException.synchronized(self) {
            if let uid {
                _currentLogs.removeObject(forKey: uid)
            } else {
                // -removeObjectForKey:nil raised NSInvalidArgumentException.
                _ = _currentLogs.perform(#selector(NSMutableDictionary.removeObject(forKey:)), with: nil)
            }
        }
    }

    /// Forgets the entry `uid` five seconds after its final line, so that one
    /// sent again meanwhile updates the same row. `ended` is the mark that line
    /// left in the entry: a later line of the entry, or a reset, replaced it.
    private func forgetLog(_ uid: String, ended: UUID) {
        Self.endedLogsQueue.asyncAfter(deadline: .now() + 5) {
            objc_sync_enter(self)
            defer { objc_sync_exit(self) }
            if (self._currentLogs.object(forKey: uid) as? [String: Any])?["ended"] as? UUID == ended {
                self.removeFromCurrentLog(uid)
            }
        }
    }

    /// The dictionary itself is kept, not a copy: the callers go on filling
    /// their NSMutableDictionary, and -resetLogs saves what it holds then.
    @objc(addLogLine:)
    public func addLogLine(_ dict: NSDictionary!) {
        autoreleasepool {
            if processGraph.networkLogsActive && processGraph.browserDatabase?.isLocal() == true {
                // What the line's work raises is logged inside the lock.
                objc_sync_enter(self)
                defer { objc_sync_exit(self) }
                HorosObjCException.logged("-[LogManager addLogLine:]") {
                    let message = dict?.value(forKey: "logMessage")
                    if isString(message, "In Progress") || (isString(message, "Complete") || isString(message, "Cancelled")) || isString(message, "Incomplete") {
                        let uid = dict?.value(forKey: "logUID")

                        if object(_currentLogs, uid) == nil {
                            let database = self.processGraph.browserDatabase
                            // Off the main thread, a private-queue database, used inside its queue.
                            let worker: DicomDatabase? = Thread.isMainThread ? database : database?.privateQueueIndependentDatabase() as? DicomDatabase
                            let context = worker?.managedObjectContext

                            // A nil context raised in
                            // +insertNewObjectForEntityForName:inManagedObjectContext:,
                            // which left the @try here.
                            guard let context else { return }
                            N2ManagedObjectContextPerformAndWait(context) {
                            let logEntry = NSEntityDescription.insertNewObject(forEntityName: "LogEntry", into: context)

                            logEntry.setValue(dict?.value(forKey: "logStartTime"), forKey: "startTime")
                            logEntry.setValue(dict?.value(forKey: "logType"), forKey: "type")
                            logEntry.setValue(dict?.value(forKey: "logCallingAET"), forKey: "originName")
                            logEntry.setValue(dict?.value(forKey: "logCalledAET"), forKey: "destinationName")
                            logEntry.setValue(dict?.value(forKey: "logPatientName"), forKey: "patientName")
                            logEntry.setValue(dict?.value(forKey: "logStudyDescription"), forKey: "studyName")

                            HorosObjCException.logged("-[LogManager addLogLine:]") {
                                try? logEntry.managedObjectContext?.save()
                            }

                            setObject(_currentLogs, NSDictionary(objects: [logEntry.objectID, dict!, NSNumber(value: 0)],
                                                                forKeys: ["objectID" as NSString, "dict" as NSString, "lastSave" as NSString]), uid)
                            }
                        }

                        if let current = object(_currentLogs, uid) as? NSDictionary {
                            let previousDict = current.mutableCopy() as! NSMutableDictionary

                            previousDict.setObject(dict!, forKey: "dict" as NSString)
                            // Set again below by a final line; any other line goes on with the entry.
                            previousDict.removeObject(forKey: "ended")

                            let lastSave = (previousDict.object(forKey: "lastSave") as? NSNumber)?.doubleValue ?? 0
                            if Date.timeIntervalSinceReferenceDate - lastSave > 5 || isString(message, "Complete") || isString(message, "Cancelled") || isString(message, "Incomplete") {
                                // This line, not the entry's previous "dict": a caller that passes a
                                // new dictionary per line had the Complete line never saved.
                                if self.updateLogDatabase(dict, objectID: current.object(forKey: "objectID") as? NSManagedObjectID) {
                                    let ended = UUID()
                                    previousDict.setObject(ended, forKey: "ended" as NSString)
                                    if let uid = uid as? String { self.forgetLog(uid, ended: ended) }
                                }

                                previousDict.setObject(NSNumber(value: Date.timeIntervalSinceReferenceDate), forKey: "lastSave" as NSString)
                            }

                            setObject(_currentLogs, previousDict, uid)
                        } else {
                            NSLog("********** [_currentLogs objectForKey:uid] == nil")
                        }
                    }
                }
            }
        }
    }
}
