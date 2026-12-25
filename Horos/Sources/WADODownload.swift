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

import Cocoa
import IsiXPreferences
import IsiXContracts
import IsiXDICOMNetwork
import Synchronization

/// What the session reported about one of its tasks, kept for the thread that
/// runs the pass.
private enum WADOTransferEvent {
    case response(Int, URLResponse)
    case data(Int, Data)
    /// The time to the first byte of the answer, before its completion.
    case firstByte(Int, TimeInterval)
    case completion(Int, Error?)
}

/// The URLSession delegate of one pass. It decides nothing: every callback is
/// put in the mailbox, and the thread that called -WADODownload: takes them out
/// and handles them, so the files, the manifest, the counts and the thread's
/// progress are all written on that thread, as they were when the connection
/// callbacks arrived on its run loop. Once the pass closes the mailbox, what
/// the session still reports - the cancellation of what did not finish - is
/// dropped: nothing is written after the end of a pass.
///
/// No authentication challenge is given a credential here, on purpose: the
/// server's certificate is evaluated the way the system evaluates any https
/// connection, and the node's credential goes in each request's
/// `Authorization` header, never in the URL. A server that refuses it is not
/// sent it again: its 401 is what the request is told to have answered. A
/// redirect is followed, but one to another origin leaves that header behind.
///
/// @unchecked Sendable, as every URLSession delegate must be: the session's
/// queue posts while the pass's thread takes. `events`, `closed` and `woken` are
/// read and written only with `condition` locked, the condition the taking
/// thread waits on, and so is `refusals`.
private final class WADOTransferMailbox: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let condition = NSCondition()
    private var events: [WADOTransferEvent] = []
    private var bufferedBytes = 0
    private var closed = false
    private var woken = false
    /// The 401 of each task whose challenge was cancelled, until it has ended.
    private var refusals: [Int: HTTPURLResponse] = [:]

    private func post(_ event: WADOTransferEvent) {
        condition.lock()
        // A slow disk must also slow the serial delegate. Otherwise a whole
        // study can accumulate here even though each response streams to disk.
        while !closed && bufferedBytes >= 1_048_576 { condition.wait() }
        if closed == false {
            if case let .data(_, data) = event { bufferedBytes += data.count }
            events.append(event)
            condition.broadcast()
        }
        condition.unlock()
    }

    /// What happened since the last call, waiting up to `interval` for something
    /// if nothing has.
    func take(waitingUpTo interval: TimeInterval) -> [WADOTransferEvent] {
        condition.lock()
        defer { condition.unlock() }
        if events.isEmpty && closed == false && woken == false {
            _ = condition.wait(until: Date(timeIntervalSinceNow: interval))
        }
        woken = false
        let taken = events
        events.removeAll()
        bufferedBytes = 0
        condition.broadcast()
        return taken
    }

    /// Ends the wait of `take` though nothing happened to a request: a slot of
    /// the node may be free.
    func wake() {
        condition.lock()
        woken = true
        condition.broadcast()
        condition.unlock()
    }

    func close() {
        condition.lock()
        closed = true
        events.removeAll()
        condition.broadcast()
        condition.unlock()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        post(.response(dataTask.taskIdentifier, response))
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        post(.data(dataTask.taskIdentifier, data))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard let refusal = HTTPCredentialRefusal.answer(to: challenge, of: task) else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        condition.withLock { refusals[task.taskIdentifier] = refusal }
        completionHandler(.cancelAuthenticationChallenge, nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        if let time = metrics.timeToFirstByte { post(.firstByte(task.taskIdentifier, time)) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let refusal = condition.withLock { refusals.removeValue(forKey: task.taskIdentifier) }
        if let refusal, (error as? URLError)?.code == .cancelled {
            post(.response(task.taskIdentifier, refusal))
            post(.completion(task.taskIdentifier, nil))
        } else {
            post(.completion(task.taskIdentifier, error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(WADOCredentials.redirect(request, from: task.originalRequest))
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, willCacheResponse proposedResponse: CachedURLResponse,
                    completionHandler: @escaping (CachedURLResponse?) -> Void) {
        //We dont want to store the images in the cache! Caches/BUNDLE_IDENTIFIER/Cache.db
        completionHandler(nil)
    }
}

/// The delegate of the Locations test request: only the redirect rule of a
/// retrieve, and its answer to a refused credential.
private final class WADORedirectPolicy: NSObject, URLSessionTaskDelegate, Sendable {
    /// The status of the answer that refused the credential; 0 for none.
    let refusedStatus = Mutex(0)

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard let refusal = HTTPCredentialRefusal.answer(to: challenge, of: task) else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        refusedStatus.withLock { $0 = refusal.statusCode }
        completionHandler(.cancelAuthenticationChallenge, nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(WADOCredentials.redirect(request, from: task.originalRequest))
    }
}

/// What the test request returned, set once before its semaphore is signalled.
private final class WADOProbeOutcome: @unchecked Sendable {
    var error: Error?
}

/// One request of a pass: what was asked for and what has come back so far.
private final class WADOTransfer {
    let url: URL
    /// What was sent, which drops the wildcard for an endpoint that refused it.
    let sent: URL
    let body: WADOResponseFile
    let task: URLSessionDataTask
    /// How long the answer took to begin, for the automatic request limit; 0
    /// when it is not known.
    var timeToFirstByte: TimeInterval = 0

    init(url: URL, sent: URL, folder: IngestFolder, task: URLSessionDataTask) {
        self.url = url
        self.sent = sent
        self.task = task
        body = WADOResponseFile(folder: folder)
    }
}

@objc(WADODownload)
public final class WADODownload: NSObject {
    private var WADOThreads: Int32 = 0
    private var WADOTotal: Int32 = 0
    private var firstReceivedTime: TimeInterval = 0
    private var lastStatusUpdate: TimeInterval = 0
    // The requests of the current pass that are still being answered, by task.
    // A request the server refused leaves it as soon as the status arrives.
    private var WADODownloadDictionary: [Int: WADOTransfer]?
    // Every task the current pass created, to tell one of ours from a stray.
    private var startedTasks = Set<Int>()
    // The entry LogManager keeps and reads again: it is filled in place.
    private var logEntry: NSMutableDictionary?
    private var logPolicy: String?
    private var network = WADONetworkTally()
    // Instances refused while asked for with `transferSyntax=*`, asked again
    // without it once the pass has ended.
    private var wildcardRefusedURLs: [URL] = []
    // The pass that asks for those again sends none with the wildcard, whatever
    // the endpoint's mark says by then.
    private var passWithoutWildcard = false
    private var lastActivity: TimeInterval = 0
    private var outOfSpace = false

    // One entry for the whole download, including retries and attempts that
    // receive nothing. Diagnostic text never contains URLs, UIDs or error bodies.
    private func beginNetworkLog(_ urls: [URL]) {
        network = WADONetworkTally()
        let entry = NSMutableDictionary()
        entry["logUID"] = UUID().uuidString
        entry["logStartTime"] = Date()
        entry["logType"] = "Receive"
        entry["logCallingAET"] = urls.first?.host ?? "WADO"
        logEntry = entry
        let policy = WADONetworkTally.policy(for: urls)
        logPolicy = policy
        entry["logWADOPolicy"] = policy
        updateNetworkLog()
    }

    /// Bounded, even for a large study with distinct errors.
    private func recordNetworkIssue(_ reason: String) {
        network.record(reason)
    }

    private func updateNetworkLog(finished: Bool = false) {
        guard let entry = logEntry, let manifest else { return }
        entry["logNumberTotal"] = manifest.requestedCount
        entry["logNumberReceived"] = manifest.receivedCount
        entry["logNumberError"] = finished ? manifest.missingObjectUIDs.count : 0
        entry["logMessage"] = network.message(finished: finished, complete: manifest.isComplete)
        if finished {
            entry["logEndTime"] = Date()
            entry["logDetails"] = network.details(received: manifest.receivedCount, requested: manifest.requestedCount,
                                                  missing: manifest.missingObjectUIDs.count, policy: logPolicy)
        }
        (LogManager.currentLogManager() as? LogManager)?.addLogLine(entry)
    }

    private func finishNetworkLog(completed: Bool, urls: [URL]) {
        receiver = nil
        if !completed {
            for url in urls { manifest?.recordAbandoned(url: url) }
        }
        updateNetworkLog(finished: true)
        logEntry = nil
    }

    // Read and written on the thread that runs -WADODownload:, which is also the
    // one that handles what its requests report; the Objective-C properties were
    // atomic, and a word is read and written whole.
    @objc public var _abortAssociation = false
    @objc public var showErrorMessage = true
    /// The node's limit of requests at once, 1 to 16; 0 reads the former
    /// global setting. With `limiterNode`, the limit is shared by every
    /// retrieve of that node (`NodeRequestLimiter`).
    @objc public var maximumConcurrentDownloads = 0
    @objc public var limiterNode: String?
    /// The `Authorization` value every request carries, from the node's
    /// credential; nil for none. Never logged.
    @objc public var authorization: String?
    /// The credentials refused during the operation this download is part of,
    /// its studies sharing them; its own, for each of its lists of instances,
    /// when it is part of none.
    var refusedCredentials = WADORefusedCredentials()
    /// Whether the node refused the credential: nothing more is asked of it.
    /// A list of addresses, which is of no node, has none to refuse.
    private var credentialRefused: Bool {
        guard let node = limiterNode else { return false }
        return refusedCredentials.contains(node: node, authorization: authorization)
    }
    /// No other request of this download can bring anything.
    private var cannotGoOn: Bool { outOfSpace || credentialRefused }
    /// The node's automatic mode: its window moves with its answers, between
    /// 1 and `maximumConcurrentDownloads` (`NodeRequestLimiter`).
    @objc public var adaptiveRequests = false
    /// The order the requests start in: each one not started yet follows the
    /// plan's order of series, and a series given priority meanwhile goes
    /// first. Nil keeps the order of the list.
    @objc public var retrievePlan: RetrievePlan?
    /// The requests of this pass holding a slot of `limiterNode`.
    private var slotHeld = Set<Int>()
    /// This pass among those who wait for a slot of `limiterNode`.
    private var slotWaiter: NodeSlotWaiter?

    /// Gives back what the pass still holds of the node's limiter: the slots
    /// of requests it did not see end, and its place among those who wait.
    private func leaveLimiter() {
        if let node = limiterNode {
            for _ in self.slotHeld { NodeRequestLimiter.shared.release(node: node) }
            if let slotWaiter { NodeRequestLimiter.shared.leave(node: node, waiter: slotWaiter) }
        }
        slotHeld.removeAll()
        slotWaiter = nil
    }
    @objc public var countOfSuccesses: Int32 = 0
    @objc public var WADOGrandTotal: Int32 = 0
    @objc public var WADOBaseTotal: Int32 = 0
    @objc public var totalData: UInt = 0
    @objc public var receivedData: UInt = 0
    @objc public var baseStatus: String?

    // What was asked for and what arrived, by SOP Instance UID. Valid once
    // -WADODownload: has returned; nil before the first call.
    @objc public private(set) var manifest: RetrieveManifest?

    @objc(errorMessage:)
    public class func errorMessage(_ msg: [Any]) {
        if ProcessGraph.process.preferences[NetworkPreferences.hidesListenerErrors] == false {
            // NSRunCriticalAlertPanel(msg[0], @"%@", msg[2], nil, nil, msg[1])
            HorosAlertPanel.runCritical(title: msg[0] as? String, message: msg[1] as? String ?? "", defaultButton: msg[2] as? String, alternateButton: nil, otherButton: nil)
        } else {
            // Told as every other notice is, by its title and the length of
            // its text: not being shown is no reason to write it whole.
            let title = msg.first.map { "\($0)" } ?? ""
            let text = msg.count > 1 ? "\(msg[1])" : ""
            NSLog("*** listener error (not displayed - hideListenerError): %@", LogText.notice(title: title, text: text))
        }
    }

    private func handle(_ event: WADOTransferEvent) {
        switch event {
        case let .response(task, response):
            didReceive(response, task: task)
        case let .data(task, data):
            didReceive(data, task: task)
        case let .firstByte(task, time):
            WADODownloadDictionary?[task]?.timeToFirstByte = time
        case let .completion(task, error):
            if slotHeld.remove(task) != nil, let node = limiterNode { NodeRequestLimiter.shared.release(node: node) }
            guard startedTasks.contains(task) else {
                N2LogStackTraceMessage("a WADO request this pass did not make")
                return
            }
            if let error {
                didFail(task: task, error: error)
            } else {
                didFinishLoading(task: task)
            }
        }
    }

    private func didReceive(_ response: URLResponse, task: Int) {
        // Anything that is not HTTP - a file URL in a list of URLs - has no status.
        let httpResponse = response as? HTTPURLResponse
        let statusCode = httpResponse?.statusCode ?? 200

        if WADORequestRules.refuses(status: statusCode) {
            NSLog("***** WADO http status code error: %d", Int32(truncatingIfNeeded: statusCode))
            recordNetworkIssue("HTTP \(statusCode)")
            report(NodeRequestLimiter.outcome(forStatus: statusCode), task: task, retryAfter: httpResponse?.value(forHTTPHeaderField: "Retry-After"))
            if WADORequestRules.endsRetrieve(status: statusCode), let node = limiterNode {
                refusedCredentials.insert(node: node, authorization: authorization)
            }

            // The alert waits for the end of the retrieval, where the manifest can
            // say how many instances are missing instead of repeating the status of
            // whichever one failed first.
            if let transfer = WADODownloadDictionary?[task] {
                let url = transfer.url
                manifest?.recordFailure(forURL: url,
                                        statusCode: statusCode,
                                        reason: String(format: "HTTP %d", Int32(truncatingIfNeeded: statusCode)))
                // Sent with the wildcard, refused in a way the wildcard explains.
                if WADOOriginalSyntax.carriesWildcard(transfer.sent), WADOOriginalSyntax.refusesWildcard(status: statusCode) {
                    if !WADOOriginalSyntax.refuses(url) {
                        NSLog("------ WADO: the server answered HTTP %d to transferSyntax=*; Original Syntax asks it with useOrig=true alone", Int32(truncatingIfNeeded: statusCode))
                        recordNetworkIssue("transferSyntax=* refused: asked with useOrig=true")
                    }
                    WADOOriginalSyntax.noteRefusal(of: url)
                    wildcardRefusedURLs.append(url)
                } else if WADOOriginalSyntax.carriesWildcard(url), !WADOOriginalSyntax.carriesWildcard(transfer.sent),
                          WADOOriginalSyntax.refusesWildcard(status: statusCode) {
                    WADOOriginalSyntax.noteRefusalWithoutWildcard(of: url)
                }
            }

            WADODownloadDictionary?.removeValue(forKey: task)
        } else {
            let length = WADORequestRules.expectedLength(contentLength: httpResponse?.value(forHTTPHeaderField: "Content-Length"),
                                                         isHTTP: httpResponse != nil, expectedContentLength: response.expectedContentLength)
            totalData = totalData &+ UInt(bitPattern: Int(length))
        }
    }

    private func didReceive(_ data: Data, task: Int) {
        autoreleasepool {
            guard let entry = WADODownloadDictionary?[task], !data.isEmpty else { return }
            lastActivity = ProcessInfo.processInfo.systemUptime
            let failure = entry.body.append(data)
            if failure != 0 {
                localFailure("write", code: failure, entry: entry)
                entry.task.cancel()
                WADODownloadDictionary?.removeValue(forKey: task)
                return
            }

            receivedData = receivedData &+ UInt(data.count)

            if WADOTotal == 1 { // Only one file: display progress in bytes
                if totalData > 0 {
                    Thread.current.progress = CGFloat(Double(receivedData) / Double(totalData))
                }

                if firstReceivedTime == 0 {
                    firstReceivedTime = Date.timeIntervalSinceReferenceDate
                }

                if Date.timeIntervalSinceReferenceDate - lastStatusUpdate > 1 && Date.timeIntervalSinceReferenceDate - firstReceivedTime > 2 {
                    lastStatusUpdate = Date.timeIntervalSinceReferenceDate
                    let rate = Double(receivedData) / (Date.timeIntervalSinceReferenceDate - firstReceivedTime)
                    Thread.current.status = String(format: "%@ - %@/s", (self.baseStatus ?? "(null)") as NSString, NSString.sizeString(UInt64(rate)))
                }
            }
        }
    }

    private func localFailure(_ operation: String, code: Int32, entry: WADOTransfer) {
        let reason = "Local \(operation) failed (errno \(code))"
        recordNetworkIssue(reason)
        manifest?.recordFailure(forURL: entry.url, statusCode: 0, reason: reason, logReason: reason)
        if code == ENOSPC || code == EDQUOT { outOfSpace = true }
    }

    /// Tells the node's automatic mode what a request showed.
    private func report(_ outcome: RequestOutcome, task: Int, retryAfter: String? = nil) {
        guard adaptiveRequests, let node = limiterNode else { return }
        let latency = outcome == .success ? WADODownloadDictionary?[task]?.timeToFirstByte ?? 0 : 0
        NodeRequestLimiter.shared.report(node: node, outcome: outcome, latency: latency, retryAfter: retryAfter)
    }

    private func didFail(task: Int, error: Error) {
        let failure = error as NSError
        // A timeout or a dropped connection says the node is strained; a
        // certificate refused or a cancellation says nothing of its capacity.
        report(WADORequestRules.strainsNode(domain: failure.domain, code: failure.code) ? .transient : .neutral, task: task)
        let url = WADODownloadDictionary?[task]?.url
        WADODownloadDictionary?.removeValue(forKey: task)

        // NSError descriptions/userInfo can include credentials in a failing URL.
        let logReason = WADORequestRules.failureReason(domain: failure.domain, code: failure.code)
        if url != nil { recordNetworkIssue(logReason) }
        NSLog("***** WADO Retrieve error: %@", logReason)

        // No status: the request never got one. That is worth asking again,
        // unless the server's certificate was not trusted: the system's trust
        // evaluation will say the same thing next time, and nothing it sent
        // was kept.
        if let url {
            if let reason = Self.untrustedServerReason(error, host: url.host) {
                manifest?.recordUntrustedServer(forURL: url, reason: reason)
            } else {
                manifest?.recordFailure(forURL: url, statusCode: 0, reason: error.localizedDescription, logReason: logReason)
            }
        }

        WADOThreads -= 1

    }

    /// Why a failed request is a TLS trust failure, or nil when it is not one.
    /// The codes are those URL loading uses when the server's certificate or the
    /// secure connection itself is refused.
    static func untrustedServerReason(_ error: Error, host: String?) -> String? {
        let error = error as NSError
        return WADORequestRules.untrustedServerReason(domain: error.domain, code: error.code,
                                                      description: error.localizedDescription, host: host)
    }

    /// The database the retrieve this download is part of goes to; nil for the
    /// one active when the download begins.
    var database: DicomDatabase?
    /// The database of the download under way, for each of its passes: another
    /// one opened meanwhile left part of the study in each. Held, so that the
    /// importer goes on with its folder.
    private var receiver: DicomDatabase?

    /// The process graph, whose preferences each pass reads.
    private let processGraph: ProcessGraph
    private let inactivityTimeout: Float?

    public override convenience init() {
        self.init(processGraph: ProcessGraph.process)
    }

    init(inactivityTimeout: Float? = nil, processGraph: ProcessGraph) {
        self.processGraph = processGraph
        self.inactivityTimeout = inactivityTimeout
        super.init()

        showErrorMessage = true

        URLCache.shared.diskCapacity = 0
        URLCache.shared.memoryCapacity = 0
    }

    private func didFinishLoading(task: Int) {
        autoreleasepool {
            let ingest = processGraph.databaseIngest

            defer {
                WADODownloadDictionary?.removeValue(forKey: task)
                WADOThreads -= 1
            }
            guard let entry = WADODownloadDictionary?[task] else { return }
            let head = entry.body.head
            guard WADORequestRules.carriesObject(head) else {
                recordNetworkIssue("Empty or short response")
                manifest?.recordFailure(forURL: entry.url, statusCode: 0, reason: "Empty or short response", logReason: "Empty or short response")
                return
            }
            guard WADORequestRules.fileExtension(ofBody: head) != "dcm" || WADORequestRules.looksLikeDICOM(head) else {
                let refused = "what arrived is not a DICOM object (\(entry.body.count) bytes)"
                recordNetworkIssue("Invalid DICOM response")
                manifest?.recordFailure(forURL: entry.url, statusCode: 0, reason: refused, logReason: refused)
                return
            }
            let result = entry.body.finish()
            guard let draft = result.draft else {
                localFailure("write", code: result.errorNumber, entry: entry)
                return
            }

            // Read the hidden file before the importer can take it, but only
            // add the metadata to the log once the file has been published.
            var patient: Any?
            var study: Any?
            if countOfSuccesses == 0 {
                do {
                    try HorosObjCException.perform {
                        if DicomFile.isDICOMFile(draft.path), let dcmFile = DicomFile(draft.path) {
                            patient = dcmFile.element(forKey: "patientName")
                            study = dcmFile.element(forKey: "studyDescription")
                        }
                    }
                } catch {
                    recordNetworkIssue("Could not read log metadata")
                }
            }

            let publication = ingest.publish(draft, preset: .wado)
            guard publication.succeeded else {
                localFailure("publication", code: publication.errorNumber, entry: entry)
                return
            }
            entry.body.published()
            countOfSuccesses += 1
            manifest?.recordSuccess(forURL: entry.url)
            report(.success, task: task)
            if countOfSuccesses == 1 {
                logEntry?["logPatientName"] = patient
                logEntry?["logStudyDescription"] = study
                ingest.requestImport(of: receiver)
            }
            updateNetworkLog()

            if WADOGrandTotal != 0 {
                Thread.current.progress = CGFloat(Float((WADOTotal - WADOThreads) + WADOBaseTotal) / Float(WADOGrandTotal))
                ActivityProgressCount.set(done: Int((WADOTotal - WADOThreads) + WADOBaseTotal), total: Int(WADOGrandTotal), on: Thread.current)
            } else if WADOTotal != 0 {
                Thread.current.progress = CGFloat(1.0 - Double(Float(WADOThreads) / Float(WADOTotal)))
                ActivityProgressCount.set(done: Int(WADOTotal - WADOThreads), total: Int(WADOTotal), on: Thread.current)
            }
        }
    }

    /// Waits up to a tenth of a second - the slice the run loop used to be run
    /// for - for what the requests report, and handles it on this thread.
    private func handleEvents(from mailbox: WADOTransferMailbox) {
        for event in mailbox.take(waitingUpTo: 0.1) {
            if outOfSpace { break }
            autoreleasepool {
                handle(event)
            }
        }
    }

    // One pass over a list of URLs. Returns NO when it gave up early - aborted,
    // cancelled or timed out - because a pass that did not finish is not evidence
    // that the instances it did not reach are missing.
    @objc(WADODownloadPass:)
    public func WADODownloadPass(_ urlToDownload: [Any]) -> Bool {
        if urlToDownload.count == 0 {
            NSLog("**** urlToDownload.count == 0 in WADODownload")
            return true
        }

        let urls = Self.urls(urlToDownload)
        var urlToDownload = urls
        let standalone = logEntry == nil
        if standalone {
            receiver = database ?? DicomDatabase.activeLocal()
            manifest = RetrieveManifest(urls: urls)
            beginNetworkLog(urls)
        }
        let completed = autoreleasepool { () -> Bool in
            self.baseStatus = Thread.current.status

            var result = true
            do {
                try HorosObjCException.perform {
                    if urlToDownload.count != 0 {
                        urlToDownload = RetrievePlan.unique(urlToDownload) // unique, in order
                    }

                    if urlToDownload.count != 0 {
                        result = autoreleasepool { () -> Bool in
                            #if DEBUG
                            NSLog("------ WADO downloading : %d files", Int32(truncatingIfNeeded: urlToDownload.count))
                            #endif
                            self.WADODownloadDictionary = [:]
                            self.startedTasks.removeAll()

                            let settings = WADORetrieveSettings(nodeLimit: self.maximumConcurrentDownloads,
                                                                preferences: self.processGraph.preferences)
                            let WADOMaximumConcurrentDownloads = settings.maximumConcurrentDownloads
                            let node = self.limiterNode
                            let timeout = self.inactivityTimeout ?? settings.timeout

                            #if DEBUG
                            NSLog("------ WADO parameters: timeout:%2.2f [secs] / WADOMaximumConcurrentDownloads:%d [URLRequests]", Double(timeout), WADOMaximumConcurrentDownloads)
                            #endif

                            // A session per pass, whose tasks all end with it. Nothing
                            // is cached, as before: the images go to the database, not
                            // to Caches/BUNDLE_IDENTIFIER/Cache.db. Ephemeral: no cookie,
                            // credential or cache outlives the pass.
                            let configuration = WADORequestRules.sessionConfiguration(timeout: TimeInterval(timeout))
                            let mailbox = WADOTransferMailbox()
                            // No queue given: the session makes a serial one of its own
                            // for the mailbox, which takes one event at a time.
                            let session = URLSession(configuration: configuration, delegate: mailbox, delegateQueue: nil)
                            self.slotWaiter = NodeSlotWaiter { mailbox.wake() }

                            let passStart = self.countOfSuccesses // successes accumulate across passes
                            self.WADOThreads = Int32(truncatingIfNeeded: urlToDownload.count)
                            self.WADOTotal = self.WADOThreads

                            self.lastActivity = ProcessInfo.processInfo.systemUptime
                            self.outOfSpace = false
                            let folder = self.processGraph.databaseIngest.admissionFolder(of: self.receiver)

                            var aborted = false
                            var remaining = urlToDownload
                            var revision = self.retrievePlan?.revision
                            while !remaining.isEmpty {
                                // Dont download more than XXX images at the same time, nor
                                // more than the node's slots shared with its other retrieves.
                                while (self.WADODownloadDictionary?.count ?? 0) >= Int(WADOMaximumConcurrentDownloads)
                                        || (node != nil && !NodeRequestLimiter.shared.tryAcquire(node: node!, limit: Int(WADOMaximumConcurrentDownloads), adaptive: self.adaptiveRequests, waiter: self.slotWaiter)) {
                                    self.handleEvents(from: mailbox)

                                    // With nothing of its own under way, the pass waits for
                                    // the node's other retrieves to give it a slot: that is
                                    // no inactivity of the node, however long they take.
                                    if self.WADODownloadDictionary?.isEmpty != false { self.lastActivity = ProcessInfo.processInfo.systemUptime }

                                    if self._abortAssociation || Thread.current.isCancelled || HorosDICOMGlobalAbortRequested() != 0 || self.cannotGoOn || ProcessInfo.processInfo.systemUptime - self.lastActivity > Double(timeout) {
                                        aborted = true
                                        break
                                    }
                                }
                                if aborted { break }
                                if self._abortAssociation || Thread.current.isCancelled || self.cannotGoOn {
                                    // The slot was taken for a request that is not sent.
                                    if let node { NodeRequestLimiter.shared.release(node: node) }
                                    aborted = true
                                    break
                                }
                                self.lastActivity = ProcessInfo.processInfo.systemUptime
                                // A priority given since the last request reorders what has not started.
                                if let plan = self.retrievePlan, plan.revision != revision {
                                    revision = plan.revision
                                    remaining = plan.order(urls: remaining)
                                }
                                let url = remaining.removeFirst()

                                // The URL asked for stays the transfer's identity; what is
                                // sent drops the wildcard for an endpoint that refused it.
                                let sent = WADOOriginalSyntax.request(for: url, withoutWildcard: self.passWithoutWildcard)
                                let request = WADORequestRules.request(for: sent, authorization: self.authorization, timeout: TimeInterval(timeout))
                                let downloadTask = session.dataTask(with: request)

                                self.WADODownloadDictionary?[downloadTask.taskIdentifier] = WADOTransfer(
                                    url: url, sent: sent, folder: folder, task: downloadTask)
                                self.startedTasks.insert(downloadTask.taskIdentifier)
                                if node != nil { self.slotHeld.insert(downloadTask.taskIdentifier) }
                                self.network.requests += 1
                                downloadTask.resume()

                                if self._abortAssociation || Thread.current.isCancelled || HorosDICOMGlobalAbortRequested() != 0 || self.cannotGoOn || ProcessInfo.processInfo.systemUptime - self.lastActivity > Double(timeout) {
                                    aborted = true
                                    break
                                }
                            }

                            if aborted == false {
                                while self.WADOThreads > 0 {
                                    self.handleEvents(from: mailbox)

                                    if self._abortAssociation || Thread.current.isCancelled || HorosDICOMGlobalAbortRequested() != 0 || self.cannotGoOn || ProcessInfo.processInfo.systemUptime - self.lastActivity > Double(timeout) {
                                        aborted = true
                                        break
                                    }
                                }

                                if aborted == false && (self.WADODownloadDictionary?.count ?? 0) > 0 {
                                    NSLog("**** [[WADODownloadDictionary allKeys] count] > 0")
                                }

                                self.processGraph.databaseIngest.requestImport(of: self.receiver)
                            }

                            if aborted {
                                self.network.cancelled = self._abortAssociation || Thread.current.isCancelled || HorosDICOMGlobalAbortRequested() != 0
                                if !self.cannotGoOn { self.recordNetworkIssue(self.network.cancelled ? "Cancelled" : "Retrieval timed out") }
                            }

                            // The pass is over: what the session still reports is not
                            // read. Dropping unfinished transfers discards their drafts.
                            mailbox.close()
                            session.invalidateAndCancel()
                            self.leaveLimiter()

                            self.WADODownloadDictionary = nil
                            self.startedTasks.removeAll()

                            #if DEBUG
                            if aborted {
                                NSLog("------ WADO downloading ABORTED")
                            } else {
                                NSLog("------ WADO downloading : %d files - finished (errors: %d / total: %d)", Int32(truncatingIfNeeded: urlToDownload.count), Int32(truncatingIfNeeded: urlToDownload.count - Int(self.countOfSuccesses - passStart)), Int32(truncatingIfNeeded: urlToDownload.count))
                            }
                            #endif
                            return aborted == false
                        }
                    }
                }
            } catch {
                if let exception = (error as NSError).userInfo[HorosObjCExceptionKey] as? NSException {
                    LogText.log(exception, stack: false, in: "-[WADODownload WADODownloadPass:]")
                }
                recordNetworkIssue("Internal retrieval error")
                leaveLimiter()
                result = false
            }

            return result
        }
        if standalone { finishNetworkLog(completed: completed, urls: urls) }
        return completed
    }

    /// The URLs of a list an Objective-C caller or a plugin gives; anything
    /// else in it is not a request.
    private static func urls(_ list: [Any]) -> [URL] {
        list.compactMap { $0 as? URL }
    }

    @objc(WADODownload:)
    public func WADODownload(_ urlToDownload: [Any]) {
        if urlToDownload.count == 0 {
            NSLog("**** urlToDownload.count == 0 in WADODownload")
            return
        }

        // The list is uniqued here rather than in the pass, so the manifest is built
        // from what will actually be asked for.
        let unique = RetrievePlan.unique(Self.urls(urlToDownload))

        let manifest = RetrieveManifest(urls: unique)
        self.manifest = manifest
        self.countOfSuccesses = 0
        // Refused to an earlier list of this retrieve, or to an earlier study of
        // its operation, whose notice and log entry said so.
        if credentialRefused {
            for url in unique { manifest.recordAbandoned(url: url) }
            return
        }
        receiver = database ?? DicomDatabase.activeLocal()
        beginNetworkLog(unique)

        // An instance that did not arrive is worth asking for again when the reason
        // was transient; one the server refused is not, and repeating a whole study
        // to collect a handful of instances is what this replaces.
        // In the automatic mode a busy node is asked again, more slowly, a few
        // more times: each pass waits for its Retry-After or backoff, and asks
        // only for what did not arrive.
        let attempts = WADORetrieveSettings.retryAttempts(preferences: processGraph.preferences, adaptive: adaptiveRequests)

        wildcardRefusedURLs = []
        var completed = WADODownloadPass(unique)

        // Instances refused because of the wildcard are asked once more without
        // it, whatever the retry setting: this is a different request, not a
        // repeat. Those the pass already sent without it are not among them.
        if completed {
            // Each instance of the pass was asked for once, so each is here once.
            let received = Set(manifest.receivedObjectUIDs)
            let refused = wildcardRefusedURLs.filter { !received.contains(RetrieveManifest.objectUID(for: $0)) }
            wildcardRefusedURLs = []
            if !refused.isEmpty {
                NSLog("------ WADO asking again for %d instance(s) without transferSyntax=*", Int32(truncatingIfNeeded: refused.count))
                network.retries += 1
                passWithoutWildcard = true
                completed = WADODownloadPass(refused)
                passWithoutWildcard = false
            }
        }

        var attempt = 0
        while completed && attempt < attempts {
            let again = manifest.retryableURLs
            if again.count == 0 {
                break
            }

            NSLog("------ WADO retrying %d instance(s) that did not arrive (attempt %d of %d)", Int32(truncatingIfNeeded: again.count), Int32(truncatingIfNeeded: attempt + 1), Int32(truncatingIfNeeded: attempts))
            network.retries += 1
            completed = WADODownloadPass(again)
            attempt += 1
        }

        finishNetworkLog(completed: completed, urls: unique)

        if manifest.isComplete == false || manifest.duplicateObjectUIDs.count != 0 {
            // The detail for the log: a failed request's reason is otherwise
            // the description the system has of its error.
            NSLog("------ WADO retrieve incomplete: %@", manifest.logDetail(limit: 20))
        }

        if manifest.isComplete == false && showErrorMessage && !Thread.current.isCancelled {
            var message = manifest.summary
            if credentialRefused {
                message += "\n\n" + NSLocalizedString("The node refused the user name or password (HTTP 401), and nothing more was asked of it. Correct them for this node in Settings > Locations, then retrieve again.",
                                                      comment: "notice of an incomplete WADO retrieve")
            }
            Self.performSelector(onMainThread: #selector(Self.errorMessage(_:)),
                                         with: [NSLocalizedString("WADO Retrieve Incomplete", comment: ""), message, NSLocalizedString("Continue", comment: "")],
                                         waitUntilDone: false)
        }
    }
}

extension WADODownload {
    /// One GET sent the way a retrieve sends it - an ephemeral session, the
    /// credential in its header, none to another origin - for the Locations
    /// test button. Nil when the server answered, as the test UIDs may well be
    /// unknown to it, unless it refused the credential (401 or 403).
    static func probe(_ url: URL, authorization: String?, timeout: TimeInterval) -> Error? {
        let configuration = WADORequestRules.sessionConfiguration(timeout: timeout, ignoresLocalCache: false)
        let policy = WADORedirectPolicy()
        let session = URLSession(configuration: configuration, delegate: policy, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let request = WADORequestRules.request(for: url, authorization: authorization, timeout: timeout)
        let finished = DispatchSemaphore(value: 0)
        let outcome = WADOProbeOutcome()
        session.dataTask(with: request) { _, response, error in
            let refused = policy.refusedStatus.withLock { $0 }
            if let error, refused == 0 {
                outcome.error = error
            } else if let status = refused != 0 ? refused : (response as? HTTPURLResponse)?.statusCode, WADORequestRules.refusesCredential(status: status) {
                outcome.error = NSError(domain: NSURLErrorDomain, code: NSURLErrorBadServerResponse, userInfo: [
                    NSLocalizedDescriptionKey: HTTPURLResponse.localizedString(forStatusCode: status) + " (HTTP \(status))"])
            }
            finished.signal()
        }.resume()
        if finished.wait(timeout: .now() + timeout + 5) == .timedOut {
            session.invalidateAndCancel()
            return NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut, userInfo: nil)
        }
        return outcome.error
    }
}
