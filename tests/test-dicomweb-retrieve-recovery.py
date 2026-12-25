#!/usr/bin/env python3
"""A DICOMweb retrieve recovers from what interrupts it, and a held delivery is no inactivity.

A user retrieving about ten studies at once over DICOMweb found slices missing
from some, to be fetched again by hand. A study cut in the middle of its
response was left so: the first error stopped every request still queued, and
the pass that asks for each listed instance still missing ran only without
one. And a cut was easy to come by: while the importer was behind, one
response held its session's delegate queue for its reader, and every other
request of that session, receiving nothing meanwhile, timed out after 60 s of
"inactivity".

The client's sources, with HorosDICOMwebRetrieveRecovery, compiled with the
DICOM-Swift products the app links, over loopback:

- the recovery policy: a lost connection, a timeout, an answer cut short or
  invalid, HTTP 206, 408, 425, 429, 500, 502, 503 and 504 are asked again, or
  resumed when something arrived, up to three attempts in all; HTTP 404, 410,
  400 or 406 are left missing; authentication, credentials, the node's
  settings, TLS, a redirect, a full disk and a cancellation stop the retrieve,
  and so does an identity provider still unavailable after three attempts;
  the wait
  before an attempt is 1, 2, 4 s, or the node's Retry-After up to a minute;
- an answer of 206 Partial Content hands over what it brought and says so,
  as HTTP 206 with the count, which the policy resumes;
- three retrieves at once on one session: while the first holds its delivery
  for a reader slower than the inactivity timeout, a second that keeps
  arriving is not timed out and completes; a third whose node stopped sending
  still times out.

- a volume of 5 MB that fills up while an answer is staged, or spooled, is a
  full disk and not an invalid answer: one request, the object that arrived
  before it kept, no temporary file left.

- a picture of a series asked of a busy node says so, with its Retry-After,
  and at once when the caller paces the requests; a node without one does not.

And in the sources: retrieveDICOMweb recovers each failed request through the
policy, drops an object that another request of the same retrieve already
brought or that is here, resumes a cut study or series without a listing by
asking for it again, asks with a listing for each listed instance still
missing, asks for a listed series nothing of which is here in one request and,
when the node does not send it so, for its instances, asks for whole the series the node counts more instances in than it
lists, reports the first failure nothing made up for once every request has
ended, and stops at once only for a failure no request can get past. move:
calls a DICOMweb study the node counts more instances in than are here
incomplete. A retrieve of several studies tells what did not arrive complete
in one notice at its end; the query window does not call a DICOMweb study
"already here" while its node counts more instances than it listed and than
are here.

Needs the prepared DICOM-Swift products; without them this check is skipped
(exit 2).
"""
import http.server
import re
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'tests'))
sys.path.insert(0, str(ROOT / 'tools'))
from dicomweb_package import swift_flags  # noqa: E402
from local_http import ThreadingLocalHTTPServer  # noqa: E402

failures = []


def check(ok, message):
    if not ok:
        failures.append(message)
        print('FAIL: ' + message)


# --- sources ------------------------------------------------------------------

def block(text, start, end='\n    }\n'):
    body = text[text.index(start):]
    return body[:body.index(end)]


# The query node is Swift: its DICOMweb retrieve, and the session that runs its
# requests and recovers their failures, are in DCMTKQueryNode+DICOMweb.swift.
node = (ROOT / 'Horos/Sources/DCMTKQueryNode+DICOMweb.swift').read_text()
retrieve = block(node, 'func retrieveDICOMweb() -> Bool')
# How a failed request recovers is the module's queue: the session waits for a
# retry and hands the action back to it.
queue = (ROOT / 'Modules/IsiXDICOMNetwork/Sources/DICOMwebRetrieveQueue.swift').read_text()
recovery = block(queue, 'public func recovery(of request: DICOMwebRetrieveRequest, failure: DICOMwebRequestFailure)')
apply = block(queue, 'public func apply(_ action: DICOMwebRecovery.Action, to request: DICOMwebRetrieveRequest')
recover = block(node, 'func recover(_ request: DICOMwebRetrieveRequest, failure: DICOMwebRequestFailure)')
check('DICOMwebRecovery.action(for: failure, attempts: request.attempts + 1)' in recovery
      and 'guard let action = queue.recovery(of: request, failure: failure) else { return }' in recover,
      'a failed request recovers as the policy says')
check('if action == .skip && request.uid == nil && !request.besideOthers { action = .stop }' in recovery,
      'the study, or the only series asked for, ends the retrieve when it is left missing')
check(retrieve.count('series: seriesUID, besideOthers: ordered.count > 1)') == 2
      and 'if request.uid == nil, let series = request.series { state.refusedSeries.append((series, failure)) }' in apply,
      'a series among others leaves them to come, and is remembered')
check(re.search(r'if action == \.retry \{.*?DICOMwebRecovery\.delay\(beforeAttempt: made \+ 1.*?Thread\.sleep.*?queue\.apply\(action, to: request, failure: failure\)',
                recover, re.S) is not None and re.search(r'case \.retry:\s*state\.pending\.append\(again\)', apply) is not None,
      'asked again after the policy\'s wait, which cancellation cuts short')
check(re.search(r'case \.resume:.*?state\.interrupted\.append\(again\)', apply, re.S) is not None,
      'a cut study or series is kept to be resumed')
check(re.search(r'case \.skip:.*?if state\.unresolved == nil \{ state\.unresolved = failure \}', apply, re.S) is not None,
      'what is left missing is reported once the others have ended')
check(re.search(r'case \.stop:.*?if state\.firstFailure == nil \{ state\.firstFailure = failure \}', apply, re.S) is not None,
      'only a failure no request can get past stops the others')
check('} else if let failure {\n                        recover(request, failure: failure)' in node,
      'the workers hand every failure to the policy')
check(queue.count('state.firstFailure = failure') == 1 and 'firstFailure' not in node, 'nothing else stops the retrieve')
take = block(node, 'func take(_ request: DICOMwebRetrieveRequest) -> DICOMwebRequestFailure?')
check('if queue.isTaken(objectUID) || localUIDs.contains(objectUID) {' in take
      and 'queue.take(objectUID)' in take,
      'an object another request brought, or that is here, is dropped')
known = take.index('if queue.isTaken(objectUID) || localUIDs.contains(objectUID) {')
check(take.index('return "WADO-RS returned invalid') < known < take.index('ingest.publish(fileAt: file'),
      'only once its identifiers are checked, and before it is queued')
resume = retrieve[retrieve.index('        while true {\n            let resumed = session.queue.takeInterrupted()'):]
resume = resume[:resume.index('\n        }\n')]
check('if resumed.isEmpty || succeeded || session.failed || thread.isCancelled { break }' in resume
      and 'for request in resumed { session.queue(request) }' in resume
      and 'session.drain()' in resume, 'without a listing, a cut request is asked for again until it is not cut')
second = retrieve.index('for (seriesUID, uids) in inventory.unreceivedSeries {')
check('if refused.contains(seriesUID) { continue }' in retrieve[second:second + 200]
      and 'for (seriesUID, count) in seriesCounts where !refused.contains(seriesUID) {' in retrieve,
      'a series the node did not send is not asked for again by instance, nor whole')
check('let refusal = Self.refusalError(ofSeries: session.queue.refusedSeries,' in retrieve
      and 'names.joined(separator: ", ")' in block(node, 'static func refusalError(ofSeries refused'),
      'the notice names each series the node did not send')
check(second < retrieve.index('while true {\n            let resumed = session.queue.takeInterrupted()'), 'that comes after the pass for what the listing names')
# A study some of which is here: a listed series nothing of which is here comes in
# one request, its instances counted as asked for, and what that request did not
# bring is asked for by instance.
partial = retrieve[retrieve.index('let images = batch.compactMap'):retrieve.index('while !listing.isFinished')]
check('let asksWhole = DICOMwebRetrieveQueue.asksWhole(listed: uids, local: localUIDs)' in partial
      and 'if asksWhole { session.queue(DICOMwebRetrieveRequest.listedSeries(seriesUID, study: study)) }' in partial
      and 'if askedWhole[seriesUID] == true { asked.formUnion(uids) }' in partial
      and partial.index('listedSeries(') < partial.index('instance: uid), uid: uid, series: seriesUID)')
      and '!(plan?.isExcluded(series: seriesUID) ?? false) else { continue }' in partial,
      'a series nothing of which is here is asked for in one request')
check('askedWhole[seriesUID] == true || !asked.contains(uid)' in retrieve[second:]
      and re.search(r'case \.skip where request\.hasListedInstances:[^}]*?break\s*case \.skip:', apply) is not None,
      'its instances are asked for when the node does not send it whole')
short = retrieve[retrieve.index('var listedInSeries: [String: Int] = [:]'):]
short = short[:short.index('session.drain()')]
check('if count.intValue > listedCount && !(plan?.isExcluded(series: seriesUID) ?? false)\n                        && !done.contains(base) && !done.contains(path) {' in short
      and 'session.enqueue(path, series: seriesUID, besideOthers: series.isEmpty && seriesCounts.count > 1)' in short, 'a series listed short is asked for whole, unless it already arrived whole')
check('error = session.queue.failure?.error' in retrieve and 'state.withLock { $0.firstFailure ?? $0.unresolved }' in queue,
      'the retrieve reports the failure nothing made up for')
check('!session.failed && !unresolvedFailure && !thread.isCancelled' in retrieve, 'a node without a listing is not excused when something stayed missing')
check('databaseFull = DiskSpaceShortage.explains(errorNumber: publication.errorNumber)' in take
      and take.index('var requestFailure = queue.perform(') < take.index('requestFailure?.kind = .diskFull'),
      'no room to queue an object for import is a full disk')
check('if session.queue.failure?.kind == .diskFull {' in retrieve and 'comment: "DICOMweb retrieve"), countOfSuccessfulSuboperations)' in retrieve,
      'the notice of a full disk counts what the whole retrieve imported')
move_source = (ROOT / 'Horos/Sources/DCMTKQueryNode+Retrieve.swift').read_text()
move = block(move_source, 'func move(_ dictionary: [AnyHashable: Any]!, retrieveMode: Int32)')
check('dicomwebShort = dicomweb && inventory.inventoryConfirmed && counted > here && inventory.excludedSeries.isEmpty' in move
      and 'incomplete = inventory.needsAttention || !receivedIndexed || dicomwebShort' in move,
      'a DICOMweb study its node counts more instances in than are here is incomplete')
check('if incomplete && showErrorMessageValue && !deferFailureNotice' in move
      and 'if showErrorMessageValue && !deferFailureNotice {' in block(move_source, 'func reportDICOMwebError(_ error: NSError) -> Bool'),
      'a retrieve of several studies defers each one\'s notice')
check('lastRetrieveIncomplete = !Thread.current.isCancelled && (incomplete || reportedDICOMwebFailure)' in move,
      'each retrieve says whether it ended incomplete')
# The Query window is Swift; its retrieves are in QueryController+Retrieve.swift.
query = (ROOT / 'Horos/Sources/QueryController+Retrieve.swift').read_text()
perform = block(query, '    private nonisolated func askNodes(for given: [Any],')
check('let batch = moveArray.count > 1' in perform and '(d.object(forKey: "query") as? DCMTKQueryNode)?.deferFailureNotice = true' in perform,
      'several studies defer their notices')
check(perform.index('deferFailureNotice = true') < perform.index('object.move(d as? [AnyHashable: Any], retrieveMode:') < perform.index('var incomplete: [String] = []'),
      'before the retrieves, told after them')
check('%lu of %lu did not arrive complete. Retrieve them again to complete them:' in perform and 'if !object.lastRetrieveIncomplete || !object.showErrorMessage() {' in perform,
      'one notice lists what did not arrive complete')
check('(inventory?.unlistedCount ?? 0) > 0 && localNumber < reported' in query and 'node?.leavesNothingToAsk(inventory) != true || listingShort' in query,
      'a DICOMweb study listed short is not "already here"')

# --- client -------------------------------------------------------------------

BOUNDARY = 'recovery1253'
HOLD_PARTS, HOLD_PAYLOAD = 12, 512 * 1024
STEADY_PARTS = 6


def element(group, elem, vr, value):
    if len(value) % 2:
        value += b'\0' if vr == b'UI' else b' '
    if vr in (b'OB', b'OW', b'SQ', b'UN', b'UT'):
        return struct.pack('<HH', group, elem) + vr + b'\0\0' + struct.pack('<I', len(value)) + value
    return struct.pack('<HH', group, elem) + vr + struct.pack('<H', len(value)) + value


def part10(uid, payload=b''):
    meta = (element(2, 1, b'OB', b'\0\1') + element(2, 2, b'UI', b'1.2.840.10008.5.1.4.1.1.7')
            + element(2, 3, b'UI', uid.encode()) + element(2, 0x10, b'UI', b'1.2.840.10008.1.2.1'))
    data = element(8, 0x16, b'UI', b'1.2.840.10008.5.1.4.1.1.7') + element(8, 0x18, b'UI', uid.encode())
    if payload:
        data += element(0x7FE0, 0x10, b'OB', payload)
    return b'\0' * 128 + b'DICM' + element(2, 0, b'UL', struct.pack('<I', len(meta))) + meta + data


def part(uid, payload=b''):
    return f'--{BOUNDARY}\r\nContent-Type: application/dicom\r\n\r\n'.encode() + part10(uid, payload) + b'\r\n'


stop = threading.Event()
fills = []
pictures = []


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'

    def log_message(self, *args):
        pass

    def write(self, data):
        self.wfile.write(f'{len(data):x}\r\n'.encode() + data + b'\r\n')
        self.wfile.flush()

    def do_GET(self):
        scenario = self.path.strip('/').split('/')[-1].split('.')[-1]
        if scenario in ('thumbnail', 'rendered'):
            pictures.append(self.path)
            busy = '/2.25.busy' in self.path
            self.send_response(503 if busy else 404)
            if busy:
                self.send_header('Retry-After', '7')
            self.send_header('Content-Length', '0')
            self.end_headers()
            return
        self.send_response(206 if scenario == 'partial' else 200)
        self.send_header('Content-Type', f'multipart/related; type="application/dicom"; boundary={BOUNDARY}')
        self.send_header('Transfer-Encoding', 'chunked')
        self.end_headers()
        try:
            if scenario == 'hold':
                for n in range(1, HOLD_PARTS + 1):
                    data = part(f'2.25.1253.hold.{n}', bytes([n]) * HOLD_PAYLOAD)
                    for offset in range(0, len(data), 64 * 1024):
                        self.write(data[offset:offset + 64 * 1024])
            elif scenario == 'steady':
                # A part every 0.25 s, the pause inside the next one.
                parts = [part(f'2.25.1253.steady.{n}', b's' * 4096) for n in range(1, STEADY_PARTS + 1)]
                self.write(parts[0] + parts[1][:300])
                for n in range(1, STEADY_PARTS):
                    time.sleep(0.25)
                    self.write(parts[n][300:] + (parts[n + 1][:300] if n + 1 < STEADY_PARTS else b''))
            elif scenario == 'stall':
                second = part('2.25.1253.stall.2', b'z' * 4096)
                self.write(part('2.25.1253.stall.1') + second[:600])
                stop.wait(30)
                return
            elif scenario == 'fill':
                fills.append(self.path)
                self.write(part('2.25.1253.fill.1'))
                data = part('2.25.1253.fill.2', b'f' * (8 << 20))
                for offset in range(0, len(data), 256 * 1024):
                    self.write(data[offset:offset + 256 * 1024])
            elif scenario == 'partial':
                self.write(part('2.25.1253.partial.1') + part('2.25.1253.partial.2'))
            self.write(f'--{BOUNDARY}--\r\n'.encode())
            self.wfile.write(b'0\r\n\r\n')
            self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError, OSError):
            pass
        self.close_connection = True


DRIVER = r'''
import Foundation
import DicomWebClient
import DicomWebOIDC
import DicomData
import IsiXDICOMNetwork

nonisolated(unsafe) var failed = false
func check(_ ok: Bool, _ what: String) { if !ok { print("FAIL: \(what)"); failed = true } }

final class Outcome: @unchecked Sendable {
    let lock = NSLock()
    var uids: [String] = []
    var error: NSError?
    var ended = 0.0
}

func error(_ kind: DICOMwebErrorKind, _ code: Int, handedOver: Int = 0) -> NSError {
    let e = DICOMwebClient.failure(code, "synthetic", kind: kind)
    guard handedOver > 0 else { return e }
    var info = e.userInfo
    info[DICOMwebClient.objectsHandedOverKey] = handedOver
    return NSError(domain: e.domain, code: e.code, userInfo: info)
}

@main struct Check {
    static func main() {
        if NonInteractiveKeychainRead.runHelperIfRequested() { exit(0) }
        let base = CommandLine.arguments[1], work = CommandLine.arguments[2]
        typealias R = DICOMwebRetrieveRecovery
        func action(_ e: NSError, _ attempts: Int = 1) -> DICOMwebRecoveryAction { R.action(for: e, attempts: attempts) }
        let outage = DICOMwebOIDC.failure(for: DicomWebOIDCError.providerUnavailable(statusCode: 503)) as NSError
        check(action(outage) == .retry && action(outage, 2) == .retry && action(outage, 3) == .stop,
              "an identity provider that is unavailable: asked again, and the retrieve ends once the attempts are used up")
        check(action(DICOMwebOIDC.failure(for: DicomWebOIDCError.signInRequired) as NSError) == .stop, "a session that ended: the retrieve ends")
        // The policy.
        for (kind, code) in [(DICOMwebErrorKind.network, 0), (.timeout, Int(NSURLErrorTimedOut)), (.invalidResponse, 4),
                             (.http, 206), (.http, 408), (.http, 425), (.http, 429), (.http, 500), (.http, 502), (.http, 503), (.http, 504)] {
            check(action(error(kind, code)) == .retry, "\(kind.rawValue)/\(code) is asked again")
            check(action(error(kind, code), 2) == .retry, "\(kind.rawValue)/\(code) is asked a third time")
            check(action(error(kind, code), 3) == .skip, "\(kind.rawValue)/\(code) is left missing after three attempts")
            check(action(error(kind, code, handedOver: 5)) == .resume, "\(kind.rawValue)/\(code) after some objects is resumed")
            check(action(error(kind, code, handedOver: 5), 3) == .skip, "\(kind.rawValue)/\(code) after three attempts is left missing, even after some objects")
        }
        for (kind, code) in [(DICOMwebErrorKind.notFound, 404), (.http, 410), (.http, 400), (.http, 406), (.http, 501)] {
            check(action(error(kind, code)) == .skip, "\(kind.rawValue)/\(code) is left missing at once")
            check(action(error(kind, code, handedOver: 2)) == .skip, "\(kind.rawValue)/\(code) after some objects is left missing")
        }
        for (kind, code) in [(DICOMwebErrorKind.authentication, 401), (.authentication, 403), (.credentials, 1), (.configuration, 1),
                             (.tls, Int(NSURLErrorServerCertificateUntrusted)), (.redirect, 302), (.cancelled, Int(NSURLErrorCancelled)),
                             (.diskFull, DICOMwebClient.diskFullCode)] {
            check(action(error(kind, code)) == .stop, "\(kind.rawValue)/\(code) stops the retrieve")
            check(action(error(kind, code, handedOver: 3)) == .stop, "\(kind.rawValue)/\(code) after some objects stops the retrieve")
        }
        check(R.maximumAttempts == 3, "three attempts in all")
        check(R.delay(beforeAttempt: 2, retryAfter: nil) == 1 && R.delay(beforeAttempt: 3, retryAfter: nil) == 2
              && R.delay(beforeAttempt: 4, retryAfter: nil) == 4, "1, 2, 4 s before the attempts after the first")
        check(R.delay(beforeAttempt: 2, retryAfter: "7") == 7 && R.delay(beforeAttempt: 2, retryAfter: "600") == 60
              && R.delay(beforeAttempt: 2, retryAfter: "Wed, 21 Oct 2026 07:28:00 GMT") == 1,
              "the node's Retry-After in seconds, at most a minute; a date is not waited for")

        let done = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            defer { done.signal() }
            func client(_ timeout: Double) throws -> DICOMwebClient {
                DICOMwebClient(node: try DICOMwebNodeConfiguration(address: base, qidoPath: "", wadoPath: "", credentialIdentifier: "",
                                                                   retrieveTransferSyntax: ""), timeout: timeout)
            }
            func take(_ outcome: Outcome, _ url: URL, pause: Double) -> String? {
                let text = String(decoding: (FileManager.default.contents(atPath: url.path) ?? Data()).prefix(400), as: UTF8.self)
                let uid = text.range(of: #"2\.25\.1253\.[a-z]+\.[0-9]+"#, options: .regularExpression).map { String(text[$0]) } ?? ""
                if pause > 0 { Thread.sleep(forTimeInterval: pause) }
                try? FileManager.default.removeItem(at: url)
                outcome.lock.withLock { outcome.uids.append(uid) }
                return nil
            }
            func run(_ c: DICOMwebClient, _ scenario: String, pause: Double = 0) -> Outcome {
                let outcome = Outcome()
                do {
                    _ = try c.retrieve(path: "studies/2.25.\(scenario)", stagingDirectory: work + "/staging-" + scenario,
                                       objectHandler: { take(outcome, $0, pause: pause) }, cancelled: { false })
                } catch { outcome.error = error as NSError }
                outcome.ended = ProcessInfo.processInfo.systemUptime
                return outcome
            }
            do {
                // A 206 hands over what it brought, and says so.
                let partial = run(try client(10), "partial")
                check(partial.uids == ["2.25.1253.partial.1", "2.25.1253.partial.2"], "206: both parts handed over: \(partial.uids)")
                if let e = partial.error {
                    check(e.code == 206 && DICOMwebClient.errorKind(for: e) == .http, "206: HTTP 206: \(e)")
                    check(e.userInfo[DICOMwebClient.objectsHandedOverKey] as? Int == 2, "206: two objects handed over: \(e.userInfo)")
                    check(R.action(for: e, attempts: 1) == .resume, "206: resumed with what is missing")
                    check(DICOMwebClient.logReason(for: e) == "HTTP 206 after 2 objects", "206: logged as such: \(DICOMwebClient.logReason(for: e) ?? "nil")")
                } else { check(false, "206: not a success") }

                // Pictures of a busy node, and of one that has none.
                func picture(_ study: String, paced: Bool) throws -> NSError? {
                    let c = try client(10)
                    c.repeatsBusyRequests = !paced
                    do { _ = try c.previewImage(study: study, series: "1.2", instance: "1.2.3"); return nil } catch { return error as NSError }
                }
                for paced in [true, false] {
                    let busy = try picture("2.25.busy" + (paced ? "1" : "2"), paced: paced)
                    check(busy.map { $0.code == 503 && DICOMwebClient.errorKind(for: $0) == .http } == true
                          && busy?.userInfo[DICOMwebClient.retryAfterKey] as? String == "7", "a busy node's picture: \(String(describing: busy))")
                    let none = try picture("2.25.none", paced: paced)
                    check(none.map { DICOMwebClient.errorKind(for: $0) == .invalidResponse } == true, "no picture: \(String(describing: none))")
                }

                // The volume of the staging area fills up in the second object.
                let volume = CommandLine.arguments[3], staging = volume + "/staging"
                let filled = Outcome()
                do {
                    _ = try client(10).retrieve(path: "studies/2.25.fill", stagingDirectory: staging,
                                                objectHandler: { take(filled, $0, pause: 0) }, cancelled: { false })
                } catch { filled.error = error as NSError }
                check(filled.uids == ["2.25.1253.fill.1"], "full staging area: the object before it is kept: \(filled.uids)")
                if let e = filled.error {
                    check(DICOMwebClient.errorKind(for: e) == .diskFull && !e.localizedDescription.contains("nvalid"), "full staging area: a full disk: \(e)")
                    check(R.action(for: e, attempts: 1) == .stop, "full staging area: nothing more is asked for")
                    check(DICOMwebClient.logReason(for: e) == "Disk full after 1 objects", "full staging area: logged as such")
                } else { check(false, "full staging area: not a success") }
                check(!FileManager.default.fileExists(atPath: staging), "full staging area: nothing left in it")
                // The volume of the temporary folder does, nobody reading.
                let spooled = DispatchSemaphore(value: 0)
                Task.detached {
                    defer { spooled.signal() }
                    let transport = DICOMwebTransport(timeout: 10, transferCeiling: 10, operation: .retrieve,
                                                      temporaryDirectory: URL(fileURLWithPath: volume))
                    do {
                        let answer = try await transport.stream(.init(method: .get, url: URL(string: base + "/studies/2.25.fill")!))
                        try? await Task.sleep(for: .seconds(1))
                        for try await _ in answer.body {}
                        check(false, "full temporary folder: not a success")
                    } catch { check(DiskSpaceShortage.explains(error), "full temporary folder: its error says so: \(error)") }
                }
                spooled.wait()
                let left = (try? FileManager.default.contentsOfDirectory(atPath: volume))?.filter { $0.hasPrefix("horos-dicomweb-") } ?? []
                check(left.isEmpty, "full temporary folder: nothing left in it: \(left)")

                // One session, three retrieves.
                let c = try client(1.5)
                c.responseBudgets.retrieveSegmentBytes = 256 * 1024
                c.responseBudgets.retrieveAheadBytes = 1024 * 1024
                var held = Outcome(), steady = Outcome(), stalled = Outcome()
                let all = DispatchGroup()
                let started = ProcessInfo.processInfo.systemUptime
                all.enter(); Thread.detachNewThread { held = run(c, "hold", pause: 0.6); all.leave() }
                Thread.sleep(forTimeInterval: 1.0)
                all.enter(); Thread.detachNewThread { steady = run(c, "steady"); all.leave() }
                all.enter(); Thread.detachNewThread { stalled = run(c, "stall"); all.leave() }
                all.wait()
                print(String(format: "held %.1f s, steady %.1f s, stalled %.1f s after the start",
                             held.ended - started, steady.ended - started, stalled.ended - started))
                check(held.error == nil && held.uids.count == \(HOLD_PARTS),
                      "the held retrieve completes, its reader slower than the timeout: \(held.uids.count) \(String(describing: held.error))")
                check(steady.error == nil && steady.uids.count == \(STEADY_PARTS),
                      "the steady retrieve on the same session is not timed out while the other holds: \(steady.uids.count) \(String(describing: steady.error))")
                check(stalled.error.map { DICOMwebClient.errorKind(for: $0) == .timeout } == true && stalled.uids == ["2.25.1253.stall.1"],
                      "the stalled retrieve still times out: \(stalled.uids) \(String(describing: stalled.error))")
                check(held.ended - started > 4, "the reader held the delivery for several timeouts (\(held.ended - started) s)")
            } catch { check(false, "unexpected \(error)") }
        }
        done.wait()
        if failed { exit(1) }
        print("PASS: the recovery policy; 206 resumable; a held delivery is no inactivity for its session's other requests, a stall still is")
    }
}
'''.replace('\\(HOLD_PARTS)', str(HOLD_PARTS)).replace('\\(STEADY_PARTS)', str(STEADY_PARTS))

with tempfile.TemporaryDirectory(prefix='horos-dicomweb-recovery-') as folder:
    work = Path(folder)
    flags = swift_flags(work)
    (work / 'check.swift').write_text(DRIVER)
    sources = [str(ROOT / 'Horos/Sources' / name) for name in
               ('DICOMwebClient.swift', 'DICOMwebClient+LogText.swift', 'DICOMwebNode.swift', 'DICOMwebCredentials.swift', 'DICOMwebMultipart.swift',
                'NonInteractiveKeychainRead.swift', 'DICOMwebOIDC.swift', 'DICOMwebRetrieveRecovery.swift', 'DICOMwebClient+Retrieving.swift')]
    executable = work / 'check'
    build = subprocess.run(['xcrun', 'swiftc', '-parse-as-library', '-suppress-warnings', '-module-cache-path', str(work / 'cache'),
                            *sources, *flags, str(work / 'check.swift'), '-o', str(executable)],
                           capture_output=True, text=True, timeout=900)
    check(build.returncode == 0, 'the client and the check compile\n' + build.stderr[-4000:])
    if build.returncode == 0:
        server = ThreadingLocalHTTPServer(('127.0.0.1', 0), Handler)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        # A volume without ownership, where the working folder may be, takes no mount point.
        volume = Path(tempfile.mkdtemp(prefix='horos-dicomweb-small-', dir='/private/tmp'))
        subprocess.run(['hdiutil', 'create', '-size', '5m', '-fs', 'HFS+', '-volname', 'dicomweb-small', '-quiet', str(work / 'small.dmg')],
                       check=True, capture_output=True, timeout=120)
        subprocess.run(['hdiutil', 'attach', '-nobrowse', '-quiet', '-mountpoint', str(volume), str(work / 'small.dmg')],
                       check=True, capture_output=True, timeout=120)
        try:
            result = subprocess.run([str(executable), f'http://127.0.0.1:{server.server_address[1]}', str(work), str(volume)],
                                    capture_output=True, text=True, timeout=180)
            sys.stdout.write(result.stdout)
            check(result.returncode == 0, 'the client checks\n' + result.stderr[-2000:])
            asked = [sum(f'/{study}/' in path for path in pictures) for study in ('2.25.busy1', '2.25.busy2', '2.25.none')]
            check(asked == [1, 2, 4], f'a caller that paces the requests hears of a busy node at once: {asked}')
            check(len(fills) == 2, f'a full disk is asked for once by the retrieve and once by the transport: {fills}')
        finally:
            stop.set()
            server.shutdown()
            server.server_close()
            subprocess.run(['hdiutil', 'detach', '-force', '-quiet', str(volume)], capture_output=True, timeout=120)
            volume.rmdir()

if failures:
    raise SystemExit(1)
print('PASS: retrieveDICOMweb recovers each request, resumes cuts, asks again for short listings and tells a batch once')
