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
import IsiXDICOMNetwork
import IsiXPreferences

/// What ends a send: the exception -run: raises, by name and reason.
/// `recorded` is false for a failure that only stops the send and is logged
/// (it was an exception the send did not raise itself): the exception raised
/// at the end is then the report's, if files are missing.
struct StoreSendFailure: Error {
    /// What failed, as the alerts title it and as -run: names its exception.
    /// A closed set: it cannot take text from a file, a peer or a request.
    enum Category: String {
        case store = "DICOM Network Failure (STORE-SCU)"
        case secureStore = "DICOM Network Failure (STORE-SCU TLS)"
        case network = "DICOM Network Failure"
        /// A failure of the send's own making, under NSGenericException's name.
        case generic = "NSGenericException"

        /// What failed, as an alert titles it for the user, in their
        /// language. The raw value stays the exception's name, which a plugin
        /// may read, and the log's text.
        var localizedTitle: String {
            switch self {
            case .store:
                return NSLocalizedString("DICOM Network Failure (STORE-SCU)", comment: "alert of a failed DICOM send: what failed")
            case .secureStore:
                return NSLocalizedString("DICOM Network Failure (STORE-SCU TLS)", comment: "alert of a failed DICOM send: what failed")
            case .network:
                return NSLocalizedString("DICOM Network Failure", comment: "notice of a failed DICOM association: what failed")
            // Only logged: the send records no failure of its own making.
            case .generic:
                return rawValue
            }
        }
    }

    let category: Category
    /// What the user is shown, and the reason of the exception -run: raises:
    /// the step that failed with its DCMTK condition, the diagnosis of the
    /// connection, or the report's detail, which names each file that did not
    /// arrive.
    let reason: String
    /// What the log writes: `reason`, with each file of the report told by its
    /// place in the send and the shape of its name. A file the database copied
    /// is named by a number; one it indexed where it lies, or one a plugin
    /// handed over, keeps the name its owner gave it, which may be the
    /// patient's.
    let logReason: String
    var recorded: Bool

    init(category: Category, reason: String, logReason: String? = nil, recorded: Bool = true) {
        self.category = category
        self.reason = reason
        self.logReason = logReason ?? reason
        self.recorded = recorded
    }
}

/// The diagnostics a send prints to the standard error, under storescu's name.
func storeSCUDiagnostic(_ message: String) {
    FileHandle.standardError.write(Data("storescu: \(message)\n".utf8))
}

/// N2LocalizedSingularPluralCount of N2Stuff.h.
func storeSCUCount(_ count: Int, _ singular: String, _ plural: String) -> String {
    "\(NumberFormatter.localizedString(from: NSNumber(value: count), number: .decimal)) \(count == 1 ? singular : plural)"
}

/// DICOM send: the files go to a node over one association, each in the
/// transfer syntax of the send's setting when the node accepts it. The
/// association, the C-STOREs and the conversions are DCMTK's, through the
/// adapter (Adapters/DCMTK); the rules of what to propose and when to convert
/// are IsiXDICOMNetwork's; this class keeps the files, the report, the
/// progress, the notifications and the network log.
///
/// -run: raises an NSException when files were not sent, as the callers
/// (the Send sheet, routing, Bonjour, the web portal) expect.
@objc(DCMTKStoreSCU)
public final class DCMTKStoreSCU: NSObject, @unchecked Sendable {
    let callingAET: String?
    let calledAET: String?
    var port: Int32
    let hostname: String?
    var transferSyntax: Int32
    var compression: Float
    let tls: TLSNodeSettings

    private let filesToSend: [String]
    private let numberOfFiles: Int
    private var numberSent = 0 { didSet { _numberSent = Int32(truncatingIfNeeded: numberSent) } }
    /// Whether the node opened an association for the files: false when it
    /// could not be reached or refused it, and no file was tried.
    var openedAssociation = false
    private var numberErrors = 0 { didSet { _numberErrors = Int32(truncatingIfNeeded: numberErrors) } }
    /// Readable by key, as the Objective-C++ ivar was: the native send
    /// diagnostics attribute each reported path to its own send through it.
    @objc var report: StoreReport {
        if let _report { return _report }
        let made = StoreReport()
        _report = made
        return made
    }
    private var patientName: String? { didSet { _patientName = patientName as NSString? } }
    private var studyDescription: String? { didSet { _studyDescription = studyDescription as NSString? } }
    private var logEntry: NSMutableDictionary? { didSet { _logEntry = logEntry } }

    // The instance variables of the former Horos and OsiriX plugin SDK, which a
    // plugin reads and writes at the offset the application exports for each:
    // stored fields of this class with the type the C declaration has in
    // memory, never private, constant, lazy or observed. The port, the transfer
    // syntax, the compression and the report are the send's own. The titles,
    // the host, the parameters, the files, the three counts, the two names and
    // the log entry are copies, written when the send is made and when one
    // changes, and never read here: the send reads its own Swift values. The
    // thread status and the TLS settings of the association the SDK's class
    // made itself have no state here, the node's settings being in `tls`:
    // zero and nil, but the verification, which is the SDK's default.
    // _shouldAbort, which only the header of an older SDK declared, is a copy
    // too: a send is given up by cancelling the operation or the thread it
    // runs on, and the field is what the send last read of that.
    var _report: StoreReport? = StoreReport()
    var _callingAET: NSString?, _calledAET: NSString?, _hostname: NSString?
    var _extraParameters: NSDictionary?
    var _filesToSend: NSMutableArray?
    var _numberOfFiles: Int32 = 0, _numberSent: Int32 = 0, _numberErrors: Int32 = 0
    var _patientName: NSString?, _studyDescription: NSString?
    var _logEntry: AnyObject?
    var _threadStatus = false
    var _secureConnection = false, _doAuthenticate = false
    var _keyFileFormat: Int32 = 0
    var _cipherSuites: NSArray?
    var _readSeedFile: UnsafePointer<CChar>?, _writeSeedFile: UnsafePointer<CChar>?
    var certVerification: TLSCertificateVerificationType = RequirePeerCertificate
    var _dhparam: UnsafePointer<CChar>?
    var _shouldAbort = false

    /// The send setting that matches the listener's preferred syntax for
    /// incoming images, as the preferences store it (`ListenerPreferredSyntax`).
    @objc(sendSyntaxForListenerSyntax:)
    public static func sendSyntax(forListenerSyntax listenerSyntax: Int32) -> Int32 {
        Int32(StoreSendSyntax.setting(forListenerTransferSyntax: ListenerPreferredSyntax.transferSyntax(code: Int(listenerSyntax))))
    }

    @objc(initWithCallingAET:calledAET:hostname:port:filesToSend:transferSyntax:compression:extraParameters:)
    public init(callingAET: String?, calledAET: String?, hostname: String?, port: Int32, filesToSend: [Any]?,
                transferSyntax: Int32, compression: Float, extraParameters: [AnyHashable: Any]?) {
        self.callingAET = callingAET
        self.calledAET = calledAET
        self.hostname = hostname
        self.port = port
        self.transferSyntax = transferSyntax
        self.compression = compression
        if extraParameters == nil { NSLog("--- DCMTKStoreSCU extraParameters == nil : TLS support not available") }
        tls = TLSNodeSettings(extraParameters: extraParameters)

        // Absent paths stay in the inventory: the send records their read
        // failure with the other per-file outcomes. Each path once, compared
        // as -isEqualToString: does, by its UTF-16 code units.
        var seen = Set<[UInt16]>()
        self.filesToSend = (filesToSend ?? []).compactMap { $0 as? String }.filter { seen.insert(Array($0.utf16)).inserted }
        numberOfFiles = self.filesToSend.count
        _callingAET = callingAET as NSString?
        _calledAET = calledAET as NSString?
        _hostname = hostname as NSString?
        _extraParameters = extraParameters as NSDictionary?
        _filesToSend = NSMutableArray(array: self.filesToSend)
        _numberOfFiles = Int32(truncatingIfNeeded: numberOfFiles)
        super.init()
        if let first = self.filesToSend.first { readNames(ofFileAtPath: first) }
    }

    /// The patient's name and the study's description the network log shows,
    /// from the first file, in its character sets.
    private func readNames(ofFileAtPath path: String) {
        guard let dataset = try? IsiXDCMTKDataset.dataset(ofFileAtPath: path, transferSyntax: nil) else { return }
        var encodings = [UInt](repeating: 0, count: 10)
        encodings[0] = String.Encoding.isoLatin1.rawValue
        if let raw = dataset.rawValue(forTag: DICOMTag.specificCharacterSet.rawValue),
           let characterSet = String(data: raw, encoding: .utf8) {
            let names = characterSet.components(separatedBy: "\\")
            if names.count >= 10 { NSLog("Encoding number >= 10 ???") }
            if names.count < 10 {
                for (index, name) in names.enumerated() { encodings[index] = NSString.encoding(forDICOMCharacterSet: name) }
            }
        }
        patientName = dataset.text(.patientName, encodings: encodings) ?? "Unnamed"
        studyDescription = dataset.text(.studyDescription, encodings: encodings) ?? "Unnamed"
    }

    private func cancelled(_ operation: Operation?) -> Bool {
        let cancelled = operation?.isCancelled ?? Thread.current.isCancelled
        _shouldAbort = cancelled
        return cancelled
    }

    @objc(run:)
    public func run(_ operation: Operation?) {
        do {
            try sendFiles(operation)
        } catch let failure as StoreSendFailure {
            NSException(name: NSExceptionName(failure.category.rawValue), reason: failure.reason, userInfo: nil).raise()
        } catch {
            NSException(name: .genericException, reason: error.localizedDescription, userInfo: nil).raise()
        }
    }

    /// The send of -run:, which throws the StoreSendFailure that ended it
    /// where -run: raises it.
    func sendFiles(_ operation: Operation? = nil) throws {
        if let failure = sendReportingFailure(operation) {
            throw failure
        }
    }

    /// The send of -run:, with what ended it returned instead of raised, for
    /// a caller that tells the user itself. Without an operation, the thread
    /// it runs on is cancelled to stop it. With `holdsErrorNotice`, a send
    /// that did not deliver every file leaves its notification to the caller
    /// (`errorNotice()`), which posts it once no try follows.
    func sendReportingFailure(_ operation: Operation? = nil, holdsErrorNotice: Bool = false) -> StoreSendFailure? {
        var failure: StoreSendFailure?
        let files = StoreTemporaryFiles()
        autoreleasepool {
            failure = send(operation, temporaryFiles: files, holdsErrorNotice: holdsErrorNotice)
        }
        files.remove()
        return failure
    }

    /// Posts the notification of the last send's files that did not arrive.
    func errorNotice() -> @Sendable () -> Void {
        let errors = numberOfFiles - numberSent
        let files = numberOfFiles
        return { Self.postErrorNotice(errors: errors, of: files) }
    }

    private static func postErrorNotice(errors: Int, of files: Int) {
        PreferencesSource.process.processGraph.userNotifications.post(
            title: NSLocalizedString("DICOM Send", comment: ""),
            description: String(format: NSLocalizedString("Errors ! %@ of %@ generated errors.", comment: ""),
                                NumberFormatter.localizedString(from: NSNumber(value: errors), number: .decimal),
                                storeSCUCount(files, NSLocalizedString("file", comment: ""), NSLocalizedString("files", comment: ""))),
            name: "send")
    }

    /// The send of -run: for a caller with no one to show what ended it to,
    /// which writes it to the log: `log` is given the reason that tells the
    /// files by their place in the send. Such a caller used to log the
    /// exception of -run:, whose reason names each file that did not arrive.
    func sendLoggingFailure(_ log: (String) -> Void) {
        if let failure = sendReportingFailure() {
            log(failure.logReason)
        }
    }

    /// The send itself; the failure -run: raises, if any.
    private func send(_ operation: Operation?, temporaryFiles: StoreTemporaryFiles, holdsErrorNotice: Bool) -> StoreSendFailure? {
        let notifications = PreferencesSource.process.processGraph.userNotifications
        notifications.post(
            title: NSLocalizedString("DICOM Send", comment: ""),
            description: String(format: NSLocalizedString("Sending %@...\rTo: %@ - %@", comment: ""),
                                storeSCUCount(filesToSend.count, NSLocalizedString("file", comment: ""), NSLocalizedString("files", comment: "")),
                                calledAET ?? "(null)", hostname ?? "(null)"),
            name: "send")

        // DCMTK's log keeps the level the application started it with: its
        // warnings and errors, and its datasets only when the dump switch asks.
        let preferences = PreferencesSource.process.preferences
        let network = StoreSendSyntax.network(forSetting: Int(transferSyntax))
        IsiXDCMTKAssociation.configureForSending(dumpsDatasets: preferences[NetworkPreferences.dumpsDICOMDatasets], deflateLevel: Int(compression),
                                                 deflated: network.transferSyntax == TransferSyntaxUID.deflatedExplicitLittleEndian)

        var recorded: StoreSendFailure?
        let link = StoreAssociation(store: self)
        do {
            try sendFiles(over: link, network: network, temporaryFiles: temporaryFiles, operation: operation)
        } catch let stopped as StoreSendFailure {
            if stopped.recorded { recorded = stopped }
            NSLog("********* Store Exception: %@", stopped.logReason)
        } catch {
            NSLog("********* Store Exception: %@", LogText.error(error))
        }

        // Other threads may still be using the association.
        Thread.sleep(forTimeInterval: 1)
        if let closing = link.close() { recorded = closing }

        let message: String
        if numberSent != numberOfFiles || recorded != nil {
            message = cancelled(operation) ? "Aborted" : "Incomplete"
            numberErrors = numberOfFiles - numberSent
            if !holdsErrorNotice {
                Self.postErrorNotice(errors: numberErrors, of: numberOfFiles)
            }
            NSLog("DCMTKStoreSCU: _numberSent: %d / _numberOfFiles : %d", numberSent, numberOfFiles)
            // The log tells each file by its place in the send, not by its name.
            NSLog("DCMTKStoreSCU: %@", report.logDetail(limit: 20))
            // The reason used to be "see Console.app for more detailed
            // informations", and what was there to see was the standard error
            // of a released application.
            // The alert says it in the user's language; the log in English.
            if recorded == nil {
                recorded = StoreSendFailure(category: .store, reason: report.localizedDetail(limit: 5), logReason: report.logDetail(limit: 5))
            }
        } else {
            message = "Complete"
        }
        updateLogEntry(message: message)
        if numberOfFiles >= 1 {
            let extraInfo = tls.enabled ? " (TLS Activated)" : ""
            Thread.current.status = String(format: NSLocalizedString("%@%@", comment: ""),
                                           storeSCUCount(numberOfFiles - numberSent, NSLocalizedString("file", comment: ""),
                                                         NSLocalizedString("files", comment: "")), extraInfo)
            Thread.current.progress = CGFloat(Float(numberSent) / Float(numberOfFiles))
            ActivityProgressCount.set(done: numberSent, total: numberOfFiles, on: Thread.current)
        }
        return recorded
    }

    /// Opens the association and sends each file on it; throws what stops the
    /// send. A file the node will not take does not stop it; a transmission
    /// that failed does, as nothing after it would arrive on the association.
    private func sendFiles(over link: StoreAssociation, network: StoreNetworkSyntax, temporaryFiles: StoreTemporaryFiles,
                           operation: Operation?) throws {
        // Every selected path is reported on; the readable storage objects
        // among them decide the presentation contexts.
        var classes: [String] = [], videos: [StoragePresentationPlan.Video] = []
        for path in filesToSend {
            var syntax: NSString?
            guard let sopClass = IsiXDCMTKStoreFile.storageSOPClassOfFile(atPath: path, transferSyntax: &syntax) else { continue }
            classes.append(sopClass)
            if let syntax = syntax as String?, TransferSyntaxUID.isVideo(syntax) {
                videos.append(StoragePresentationPlan.Video(sopClass: sopClass, transferSyntax: syntax))
            }
        }
        let association = try link.open(classes: classes, videos: videos, network: network)

        let sender = StoreFileSender(association: association, report: report, network: network, temporaryFiles: temporaryFiles)
        var condition: (any Error)?
        var associationLost = false
        for path in filesToSend {
            condition = sender.send(path)
            if condition == nil {
                numberSent += 1
            } else {
                numberErrors += 1
                if report.lastFailureIsFileLevel {
                    condition = nil  // carry on with the next file
                } else {
                    associationLost = true
                    numberErrors = numberOfFiles - numberSent
                }
            }

            updateLogEntry(message: cancelled(operation) ? "Incomplete" : "In Progress")
            if numberOfFiles >= 1 {
                let extraInfo = tls.enabled ? NSLocalizedString(" (TLS)", comment: "don't remove leading space") : ""
                let remaining = numberOfFiles - numberSent
                Thread.current.status = String(format: "%d %@%@", remaining,
                                               remaining != 1 ? NSLocalizedString("files", comment: "") : NSLocalizedString("file", comment: ""),
                                               extraInfo)
                Thread.current.progress = CGFloat(Float(numberSent) / Float(numberOfFiles))
                ActivityProgressCount.set(done: numberSent, total: numberOfFiles, on: Thread.current)
            }
            if associationLost || cancelled(operation) { break }
        }

        if report.failedCount > 0 { NSLog("**** DICOM send: %@", report.logDetail(limit: 20)) }
        try link.end(after: condition)
    }

    /// The selector of the plugin SDK of Horos and OsiriX that updated the
    /// entry: the message is the one of its dictionary.
    @objc(updateLogEntry:) func legacyUpdateLogEntry(_ userInfo: [AnyHashable: Any]?) {
        updateLogEntry(message: userInfo?["Message"] as? String ?? "")
    }

    /// The entry of this send in the network log, when the log is on, with
    /// `message` as its state.
    private func updateLogEntry(message: String) {
        guard BrowserDatabaseSource.process.processGraph.networkLogsActive else { return }
        if logEntry == nil {
            let entry = NSMutableDictionary()
            entry.setValue(String(format: "%lf", Date().timeIntervalSince1970), forKey: "logUID")
            entry.setValue(Date(), forKey: "logStartTime")
            entry.setValue("Send", forKey: "logType")
            entry.setValue(calledAET, forKey: "logCalledAET")
            entry.setValue(callingAET, forKey: "logCallingAET")
            if let patientName { entry.setValue(patientName, forKey: "logPatientName") }
            if let studyDescription { entry.setValue(studyDescription, forKey: "logStudyDescription") }
            logEntry = entry
        }
        guard let logEntry else { return }
        logEntry.setValue(NSNumber(value: numberOfFiles), forKey: "logNumberTotal")
        logEntry.setValue(NSNumber(value: numberSent), forKey: "logNumberReceived")
        logEntry.setValue(NSNumber(value: numberErrors), forKey: "logNumberError")
        logEntry.setValue(Date(), forKey: "logEndTime")
        logEntry.setValue(message, forKey: "logMessage")
        (LogManager.currentLogManager() as? LogManager)?.addLogLine(logEntry)
    }
}

/// The folder the converted copies of one send are written to, made for the
/// first copy and removed when the send ends; each copy has a name of its own.
/// A send that converts nothing makes none.
final class StoreTemporaryFiles {
    /// Where the folder may be made, in order of preference.
    private let parents: () -> [String]
    private var folder: String?
    private var seed: UInt = 0

    /// The database's temporary folder, next to the files it is sending, and
    /// the user's, for a database that cannot be written: its disk full, read
    /// only or gone, or no database at all.
    init(parents: @escaping () -> [String] = {
        [BrowserDatabaseSource.process.activeLocalDatabase?.tempDirPath(), NSTemporaryDirectory()].compactMap { $0 }
    }) {
        self.parents = parents
    }

    /// The path of the next copy. Throws what the file system said of the last
    /// place tried when no folder could be made; the next copy tries again.
    func nextPath() throws -> String {
        let folder = try self.folder ?? makeFolder()
        self.folder = folder
        defer { seed += 1 }
        return "\(folder)/\(seed).dcm"
    }

    private func makeFolder() throws -> String {
        let files = FileManager.default
        var failure: any Error = CocoaError(.fileNoSuchFile)
        for parent in parents() {
            let path = (parent as NSString).appendingPathComponent("send-" + UUID().uuidString)
            do {
                try files.createDirectory(atPath: parent, withIntermediateDirectories: true)
                // The copies are the patient's: for this user only.
                try files.createDirectory(atPath: path, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                return path
            } catch {
                failure = error
            }
        }
        throw failure
    }

    /// Why there was no folder, as the report and the log write it: the
    /// system's word for it ("No space left on device"), without the path.
    static func reason(of error: any Error) -> String {
        let error = error as NSError
        let cause = error.userInfo[NSUnderlyingErrorKey] as? NSError ?? error
        return cause.domain == NSPOSIXErrorDomain ? String(cString: strerror(Int32(cause.code))) : "\(cause.domain) \(cause.code)"
    }

    func remove() {
        if let folder { try? FileManager.default.removeItem(atPath: folder) }
        folder = nil
    }
}
