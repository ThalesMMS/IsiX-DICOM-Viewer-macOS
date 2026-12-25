//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import AppKit
import IsiXDICOMNetwork

/// The sends of `DICOMSendQueue`, each on a thread of its own that the
/// Activity window lists, with its name, progress and Cancel button: the
/// C-STORE of each part through `DCMTKStoreSCU`, the STOW-RS of a DICOMweb
/// node through `DICOMwebSendActivity`, and the direct transfer of a Horos
/// peer through `DirectTransferService`. Each is blocking work, which the
/// queue awaits without holding a thread of its own; Cancel in the window
/// stops it, and cancelling the queue's task cancels the thread. A send
/// waiting to try again shows on a thread of its own as well, whose Cancel
/// ends the send.
struct ActivitySendTransport: DICOMSendTransport {
    func store(_ part: DICOMStorePart) async -> DICOMSendOutcome {
        let single = await tryStore(part)
        single.report?()
        return single.outcome
    }

    func tryStore(_ part: DICOMStorePart) async -> DICOMSendTry {
        let name = String(format: "%@ %@", NSLocalizedString("Sending...", comment: ""), part.patientName ?? "(null)")
        return await ActivityThread.run(name: name) {
            let thread = Thread.current
            thread.progress = 0
            thread.status = Self.count(part.files.count)

            let destination = part.destination
            let storeSCU = DCMTKStoreSCU(callingAET: part.callingAETitle, calledAET: destination.aeTitle,
                                         hostname: destination.address, port: part.port, filesToSend: part.files,
                                         transferSyntax: Int32(truncatingIfNeeded: part.transferSyntax),
                                         compression: part.compression, extraParameters: destination.propertyList)
            guard let failure = storeSCU.sendReportingFailure(holdsErrorNotice: true) else {
                return DICOMSendTry(outcome: thread.isCancelled ? .cancelled : .sent)
            }
            let notice = storeSCU.errorNotice()
            let report: @Sendable () -> Void = {
                notice()
                Self.report(failure)
            }
            if thread.isCancelled { return DICOMSendTry(outcome: .cancelled, report: report) }
            let settled = storeSCU.report.settled().map {
                DICOMSettledFiles(failed: $0.failedCount, detail: $0.localizedDetail(limit: 5))
            }
            return DICOMSendTry(outcome: .failed, unsent: storeSCU.report.filesToTryAgain(of: part.files), settled: settled, report: report)
        }
    }

    func sendByDICOMweb(_ request: DICOMSendRequest) async -> DICOMSendOutcome {
        let single = await trySendByDICOMweb(request)
        single.report?()
        return single.outcome
    }

    func trySendByDICOMweb(_ request: DICOMSendRequest) async -> DICOMSendTry {
        await ActivityThread.run(name: NSLocalizedString("Sending...", comment: "")) {
            let thread = Thread.current
            thread.progress = 0
            thread.status = Self.count(request.fileCount)
            let sent = DICOMwebSendActivity.sendHoldingNotice(files: request.allFiles, patientName: request.batches.first?.patientName,
                                                              to: request.destination.propertyList, thread: thread)
            if thread.isCancelled { return DICOMSendTry(outcome: .cancelled, report: sent.notice) }
            return DICOMSendTry(outcome: sent.failed ? .failed : .sent, unsent: sent.unsent, settled: sent.settled, report: sent.notice)
        }
    }

    /// One notification and one alert, like those of the last try.
    func tell(_ settled: [DICOMSettledFiles], of request: DICOMSendRequest) async {
        let summary = settled.lazy.filter { $0.failed > 0 }.map(\.summary).joined(separator: "\n")
        let detail = settled.map(\.detail).joined(separator: "\n\n")
        if request.route == .dicomweb {
            DICOMwebSendActivity.tell(summary: summary, detail: detail)
            return
        }
        PreferencesSource.process.processGraph.userNotifications.post(title: NSLocalizedString("DICOM Send", comment: ""),
                                                                      description: summary, name: "send")
        Self.report(StoreSendFailure(category: .store, reason: detail))
    }

    /// A thread of the Activity window that counts down to the next try, with
    /// the files it will send; its Cancel ends the send. The tries may go on for
    /// hours, and the Mac may sleep between them.
    func waitBeforeTry(_ number: Int, of request: DICOMSendRequest, seconds: TimeInterval) async -> Bool {
        let name = String(format: "%@ %@", NSLocalizedString("Sending...", comment: ""), request.batches.first?.patientName ?? "(null)")
        let tries = request.options.retry.mostRetries.map { $0 + 1 }
        let files = request.fileCount
        return await ActivityThread.run(name: name, keepsAwake: false) {
            let thread = Thread.current
            let end = Date(timeIntervalSinceNow: seconds)
            while !thread.isCancelled {
                let left = end.timeIntervalSinceNow
                if left <= 0 { return true }
                thread.status = Self.waitStatus(seconds: Int(left.rounded(.up)), try: number, of: tries, files: files)
                thread.progress = CGFloat(1 - left / seconds)
                Thread.sleep(forTimeInterval: min(0.5, left))
            }
            return false
        }
    }

    /// What the Activity window says of a send waiting to try again: in how
    /// many seconds, with how many files, which try of how many.
    static func waitStatus(seconds: Int, try number: Int, of tries: Int?, files: Int) -> String {
        let count = Self.count(files)
        if let tries {
            return String(format: NSLocalizedString("Sending failed: trying again in %1$d s with %2$@ (try %3$d of %4$d).",
                                                    comment: "Activity, a send waiting to try again: seconds, files, try, tries"),
                          seconds, count, number, tries)
        }
        return String(format: NSLocalizedString("Sending failed: trying again in %1$d s with %2$@ (try %3$d).",
                                                comment: "Activity, a send waiting to try again: seconds, files, try"),
                      seconds, count, number)
    }

    func sendByDirectTransfer(_ request: DICOMSendRequest) async -> DICOMSendOutcome {
        await ActivityThread.run(name: NSLocalizedString("Sending...", comment: "")) {
            let thread = Thread.current
            thread.progress = 0
            thread.status = Self.count(request.fileCount)

            let files = request.allFiles
            let destination = request.destination
            NSLog("Horos direct transfer selected: %lu files on one connection (no patient identifiers in the log)",
                  UInt(files.count))
            let sent = DirectTransferService.shared.send(files: files, toHost: destination.address ?? "",
                                                         port: destination["HorosDirectTransferPort"]?.intValue ?? 0,
                                                         token: destination["HorosDirectTransferToken"]?.stringValue ?? "",
                                                         activityThread: thread)
            if sent { return .sent }
            if thread.isCancelled { return .cancelled }
            NSLog("Horos direct transfer unavailable; falling back to DICOM C-STORE")
            thread.progress = 0
            thread.status = NSLocalizedString("Using DICOM transfer...", comment: "")
            return .failed
        }
    }

    /// N2LocalizedSingularPluralCount of files.
    private static func count(_ files: Int) -> String {
        String(format: "%@ %@", NumberFormatter.localizedString(from: NSNumber(value: files), number: .decimal),
               files == 1 ? NSLocalizedString("file", comment: "") : NSLocalizedString("files", comment: ""))
    }

    /// The alert a part that did not send all its files shows, as its
    /// operation showed it, in the user's language: what failed, then why.
    private static func report(_ failure: StoreSendFailure) {
        let message = String(format: "%@\r\r%@\r%@", NSLocalizedString("DICOM StoreSCU operation failed.", comment: ""),
                             failure.category.localizedTitle, failure.reason)
        onMainRunLoop {
            HorosAlertPanel.runCritical(title: NSLocalizedString("DICOM Send Error", comment: ""), message: message,
                                        defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
        }
    }
}
