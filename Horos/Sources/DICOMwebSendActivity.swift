//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is part of a fork of Horos (https://github.com/ThalesMMS/horos).
//
//  It is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import AppKit
import IsiXDICOMNetwork

/// A send to a DICOMweb node as the activity panel shows it: what
/// `SendController` runs, on its own activity thread, when the destination
/// chosen in the Send sheet is a DICOMweb node.
///
/// Progress and status go to the thread, and Cancel in the panel stops the
/// send between requests. At the end the thread says how many instances were
/// stored, and why the first one not stored was not; the instances not
/// stored, or stored with a warning, are listed with their reason in an alert
/// and in the log, and the network log gets a line, as a DIMSE send does. A Send Syntax other than "As stored" is applied by
/// DCMTK (`HorosDICOMWriter`) before the files are posted.
///
/// The alert and the panel name each file and say what the node said. The
/// log, which every process of the user can read, is written the report's
/// `logDetail` and the kind of an error: no file name, and none of the
/// node's own words.
@objc(HorosDICOMwebSendActivity)
public final class DICOMwebSendActivity: NSObject {
    /// What a send left: whether instances were not stored, the files a new
    /// try may store, and what tells the user how it went, which the caller
    /// runs once no try follows.
    struct Sent: Sendable {
        var failed: Bool
        var unsent: [String]
        /// What `notice` tells of the files that are not `unsent`.
        var settled: DICOMSettledFiles?
        var notice: (@Sendable () -> Void)?
    }

    /// Sends `files` to the node `server` names, on `thread`.
    @objc(sendFiles:patientName:toServer:thread:)
    public static func send(files: [String], patientName: String?, to server: [AnyHashable: Any]?, thread: Thread) {
        sendHoldingNotice(files: files, patientName: patientName, to: server, thread: thread).notice?()
    }

    /// The send of `send(files:patientName:to:thread:)`, which leaves its
    /// alert and notification to the caller.
    static func sendHoldingNotice(files: [String], patientName: String?, to server: [AnyHashable: Any]?, thread: Thread) -> Sent {
        guard let node = DICOMwebSources.node(forServer: server) else {
            let message = NSLocalizedString("This DICOMweb node is no longer in Locations.", comment: "")
            return Sent(failed: true, unsent: [], notice: { alert(message) })
        }
        thread.name = String(format: NSLocalizedString("Sending to %@ (DICOMweb)...", comment: ""), node.name)
        thread.status = String(format: "%ld %@", files.count,
                               files.count == 1 ? NSLocalizedString("file", comment: "") : NSLocalizedString("files", comment: ""))
        thread.progress = 0
        // What the log calls the node: the name Locations gives it, which is
        // configuration.
        let destination = node.name

        let log = NSMutableDictionary()
        log["logUID"] = String(format: "%lf", Date().timeIntervalSince1970)
        log["logStartTime"] = Date()
        log["logType"] = "Send"
        log["logCalledAET"] = node.name
        log["logCallingAET"] = UserDefaults.defaultAETitle()
        if let patientName { log["logPatientName"] = patientName }
        func record(_ message: String, sent: Int, failed: Int) {
            log["logNumberTotal"] = files.count
            log["logNumberReceived"] = sent
            log["logNumberError"] = failed
            log["logEndTime"] = Date()
            log["logMessage"] = message
            (LogManager.currentLogManager() as? LogManager)?.addLogLine(log)
        }
        record("In Progress", sent: 0, failed: 0)

        let sender = DICOMwebSender(node: node) { source, destination, syntax in
            try HorosDICOMWriter.transcodeFile(atPath: source, toPath: destination, transferSyntax: syntax)
        }
        sender.progress = { status, fraction in
            thread.status = status
            thread.progress = CGFloat(fraction)
        }
        do {
            let report = try sender.send(files: files, cancelled: { thread.isCancelled })
            thread.status = report.statusLine
            thread.progress = 1
            NSLog("DICOMweb send to %@: %@", destination, report.logSummary)
            record(report.cancelled ? "Cancelled" : report.isComplete ? "Complete" : "Incomplete",
                   sent: report.sentCount, failed: report.failedCount)
            var notice: (@Sendable () -> Void)?
            if !report.isComplete || report.warningCount > 0 {
                let detail = report.detail(limit: 20)
                NSLog("DICOMweb send to %@:\n%@", destination, report.logDetail(limit: 20))
                let summary = report.failedCount > 0 ? report.summary : ""
                // A send cancelled before anything was stored says so in the panel only.
                let alerts = !report.cancelled || report.sentCount > 0
                notice = { tell(summary: summary, detail: alerts ? detail : "") }
            }
            let settled = report.settled.map { DICOMSettledFiles(failed: $0.failedCount, detail: $0.detail(limit: 20)) }
            return Sent(failed: report.failedCount > 0, unsent: report.filesToTryAgain, settled: settled, notice: notice)
        } catch {
            let message = (error as NSError).localizedDescription
            thread.status = message
            // The message may quote an identity provider's own words.
            NSLog("DICOMweb send to %@ failed: %@", destination, DICOMwebClient.logReason(for: error as NSError) ?? "(null)")
            record("Incomplete", sent: 0, failed: files.count)
            return Sent(failed: true, unsent: DICOMwebClient.mayPass(error as NSError) ? files : [], notice: { alert(message) })
        }
    }

    /// The notification and the alert of a send, each left out when its text is empty.
    static func tell(summary: String, detail: String) {
        if !summary.isEmpty {
            PreferencesSource.process.processGraph.userNotifications.post(title: NSLocalizedString("DICOMweb Send", comment: ""),
                                                                          description: summary, name: "send")
        }
        if !detail.isEmpty { alert(detail) }
    }

    private static func alert(_ message: String) {
        onMainRunLoop {
            HorosAlertPanel.runCritical(title: NSLocalizedString("DICOMweb Send", comment: ""), message: message,
                                        defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
        }
    }
}
