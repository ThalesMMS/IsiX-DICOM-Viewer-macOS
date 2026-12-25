#!/usr/bin/env python3
"""DICOMweb nodes in the Query/Retrieve window, the Send sheet and Locations' Test.

Object level, with the DICOMweb sources compiled together and preferences in
a defaults domain of this check's own name, removed when it ends:

- the Query/Retrieve window's sources are the valid nodes with Q&R on, as
  server dictionaries that name the node and ask for no listener; the Send
  sheet's destinations are the valid nodes with Send on; a SERVERS entry left
  with the former DICOMweb mode, or a DIMSE node, is never taken for one, and
  keeps its host:port address;
- a node's client goes to its QIDO and WADO paths with its Retrieve Syntax,
  the inventory is kept under its WADO endpoint, a node removed from
  Locations is refused with a message saying so;
- Locations' Test gives a message of its own for network, TLS, timeout,
  401/403, 404, redirect and HTTP errors, against a loopback server;
- of a send that failed, a new try takes the files that may still arrive: all
  of them after a 503, a timeout or a lost connection, none after a 401, a 404
  or a TLS failure or for a node that is not valid, and never a file that is
  not DICOM, could not be converted or whose SOP class or transfer syntax the
  node does not support, which are told of apart;
- with another Send Syntax the files are converted and sent a batch at a time:
  the folder holds one batch, a refused credential ends the conversion, and a
  disk without room for a copy is told as such;
- STOW-RS through the sender, against tools/serve-dicomweb-fixture.py: "As
  stored" sends the files as they are, with a refused instance reported with
  its reason; another Send Syntax converts only the files in another syntax,
  sends the converted ones, reports a file that cannot be converted as not
  stored, and leaves no temporary folder; a cancelled send says what was not
  sent. The conversion stands for DCMTK's (HorosDICOMWriter), which needs the
  application; the fixture needs a Python with pydicom and numpy, and without
  one this part is skipped (exit 2 once the rest passed).

Source level: the Query window appends the DICOMweb sources to the DIMSE ones
and keeps DIMSE retrieve destinations, matches a saved DICOMweb source by its
identifier and follows DICOMWEB_SERVERS; DCMTKQueryNode queries, retrieves and
verifies through the node's client and no longer reads the pilot's
DICOMwebURL or compares the retrieve mode with DICOMwebRetrieveMode; the Send
sheet lists the DICOMweb destinations after the DIMSE ones and sends to them
by STOW-RS, converting with HorosDICOMWriter; Test maps the error kinds; the
new file is in the target and its strings are in every localized catalog.

Pass a git revision to run everything against that revision's sources (the
one before this part fails: it has no DICOMwebIntegration.swift).
"""
from pathlib import Path
from dicomweb_package import swift_flags
import http.server
import json
import os
import re
import select
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import threading
import time

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tools'))
sys.path.insert(0, str(root / 'tests'))
from local_http import ThreadingLocalHTTPServer  # noqa: E402
import python_with  # noqa: E402

revision = sys.argv[1] if len(sys.argv) > 1 else None
failures = []
UNIQUE = 'org.horos.test.dicomweb-integration'
BIND_ADDRESS = os.environ.get('DICOMWEB_TEST_HOST', '127.0.0.1')
JPEG_LOSSLESS = '1.2.840.10008.1.2.4.70'
EXPLICIT = '1.2.840.10008.1.2.1'


def check(ok, message):
    if not ok:
        failures.append(message)
        print('FAIL: ' + message)


def text(path):
    if revision:
        result = subprocess.run(['git', '-C', str(root), 'show', f'{revision}:{path}'], capture_output=True)
        return result.stdout.decode('latin1') if result.returncode == 0 else None
    full = root / path
    return full.read_bytes().decode('latin1') if full.exists() else None


if shutil.which('xcrun') is None:
    print('skipped: xcrun is needed to compile the DICOMweb sources', file=sys.stderr)
    sys.exit(2)


# --- DICOM files -----------------------------------------------------------

def element(group, elem, vr, value):
    if len(value) % 2:
        value += b'\0' if vr == b'UI' else b' '
    if vr in (b'OB', b'OW', b'SQ', b'UN', b'UT'):
        return struct.pack('<HH', group, elem) + vr + b'\0\0' + struct.pack('<I', len(value)) + value
    return struct.pack('<HH', group, elem) + vr + struct.pack('<H', len(value)) + value


LABEL_MAP = b'1.2.840.10008.5.1.4.1.1.66.7'
RLE = '1.2.840.10008.1.2.5'
JPEG_LS_LOSSY = '1.2.840.10008.1.2.4.81'


def part10(uid, syntax, sop_class=b'1.2.840.10008.5.1.4.1.1.7'):
    meta = (element(2, 1, b'OB', b'\0\1') + element(2, 2, b'UI', sop_class)
            + element(2, 3, b'UI', uid.encode()) + element(2, 0x10, b'UI', syntax.encode()))
    data = (element(8, 0x16, b'UI', sop_class) + element(8, 0x18, b'UI', uid.encode())
            + element(0x10, 0x10, b'PN', b'SYNTHETIC^STOW799') + element(0x20, 0x0D, b'UI', b'2.25.799.1')
            + element(0x20, 0x0E, b'UI', b'2.25.799.2'))
    return b'\0' * 128 + b'DICM' + element(2, 0, b'UL', struct.pack('<I', len(meta))) + meta + data


# --- a node that answers the Test query in every way it can fail -----------

class Node(http.server.BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'

    def log_message(self, *_):
        pass

    def answer(self, status, extra=()):
        self.send_response(status)
        for key, value in extra:
            self.send_header(key, value)
        self.send_header('Content-Length', '0')
        self.end_headers()

    def do_GET(self):
        path = self.path.split('?')[0]
        if path in ('/ok/studies', '/ok/qido/studies'):
            return self.answer(204)
        if path.startswith('/auth/'):
            return self.answer(401)
        if path.startswith('/forbidden/'):
            return self.answer(403)
        if path.startswith('/redirect/'):
            return self.answer(302, [('Location', '/ok/studies')])
        if path.startswith('/broken/'):
            return self.answer(500)
        if path.startswith('/html/'):
            body = b'<html>not QIDO</html>'
            self.send_response(200)
            self.send_header('Content-Type', 'text/html')
            self.send_header('Content-Length', str(len(body)))
            self.end_headers()
            return self.wfile.write(body)
        if path.startswith('/slow/'):
            time.sleep(3)
            return self.answer(204)
        return self.answer(404)

    # What becomes of an instance, by the end of its UID: stored (0), refused
    # with a Failure Reason, or left out of the answer (None).
    REASONS = {b'21': 0, b'22': 0x0122, b'23': 0xC122, b'24': 0xA700, b'25': None, b'26': 0,
               b'31': 0, b'32': 0, b'33': 0, b'34': 0, b'35': 0}

    def do_POST(self):
        if self.headers.get('Transfer-Encoding', '').lower() == 'chunked':
            body = b''
            while size := int(self.rfile.readline().split(b';')[0], 16):
                body += self.rfile.read(size)
                self.rfile.readline()
            self.rfile.readline()
        else:
            body = self.rfile.read(int(self.headers.get('Content-Length', 0)))
        path = self.path
        if path.startswith('/auth/'):
            return self.answer(401)
        if path.startswith('/busy/'):
            return self.answer(503, [('Retry-After', '0')])
        if path.startswith('/slow/'):
            time.sleep(3)
            return self.answer(200)
        if path.startswith('/drops/'):
            self.close_connection = True
            return self.connection.shutdown(socket.SHUT_RDWR)
        if not path.startswith('/ok/'):
            return self.answer(404)
        uids = list(dict.fromkeys(re.findall(rb'2\.25\.799\.([23]\d)', body)))

        def item(uid, **more):
            return {'00081155': {'vr': 'UI', 'Value': ['2.25.799.' + uid.decode()]}, **more}
        stored = [item(uid) for uid in uids if self.REASONS.get(uid) == 0]
        refused = [item(uid, **{'00081197': {'vr': 'US', 'Value': [self.REASONS[uid]]}}) for uid in uids if self.REASONS.get(uid)]
        reply = {tag: {'vr': 'SQ', 'Value': items} for tag, items in (('00081199', stored), ('00081198', refused)) if items}
        data = json.dumps(reply).encode()
        self.send_response(202)
        self.send_header('Content-Type', 'application/dicom+json')
        self.send_header('Content-Length', str(len(data)))
        self.end_headers()
        self.wfile.write(data)


DRIVER = r'''
import Foundation
var failed = false
func check(_ ok: Bool, _ what: String) { if !ok { print("FAIL: " + what); failed = true } }
func kind(_ error: Error?) -> DICOMwebErrorKind { DICOMwebClient.errorKind(for: error as NSError?) }
func make(_ name: String, _ address: String, qr: Bool, send: Bool, qido: String = "", wado: String = "",
          retrieve: String = DICOMwebNode.asStored, sendSyntax: String = DICOMwebNode.asStored) -> DICOMwebNode {
 let node = DICOMwebNode()
 node.name = name; node.address = address; node.queryRetrieve = qr; node.send = send
 node.allowInsecureHTTP = ProcessInfo.processInfo.environment["DICOMWEB_TEST_HOST"] != nil
 node.qidoPath = qido; node.wadoPath = wado; node.retrieveSyntax = retrieve; node.sendSyntax = sendSyntax
 return node
}

@main struct Check {
 static func main() {
  let arguments = CommandLine.arguments
  let suite = arguments[1], base = arguments[2], closedPort = arguments[3], stowBase = arguments[4]
  let files = URL(fileURLWithPath: arguments[5]), temporaryRoot = URL(fileURLWithPath: arguments[6])
  let tlsBase = base.replacingOccurrences(of: "http://", with: "https://")
  let defaults = UserDefaults(suiteName: suite)!
  defaults.removePersistentDomain(forName: suite)
  defer { defaults.removePersistentDomain(forName: suite); defaults.synchronize() }

  // The lists the windows show.
  let alpha = make("Alpha", base + "/ok", qr: true, send: false, qido: "qido", wado: "wado/rs", retrieve: "1.2.840.10008.1.2.4.50")
  let beta = make("Beta", base + "/ok", qr: false, send: true)
  let gamma = make("Gamma", "ftp://127.0.0.1/nothing", qr: true, send: true)
  let delta = make("Delta", base + "/ok", qr: true, send: true)
  DICOMwebNode.save([alpha, beta, gamma, delta], to: defaults)
  let sources = DICOMwebSources.queryRetrieveServers(in: defaults)
  check(sources.compactMap { $0["Description"] as? String } == ["Alpha", "Delta"], "Q&R sources are the valid nodes with Q&R on: \(sources)")
  for source in sources {
   check(DICOMwebSources.isDICOMwebServer(source), "a source names its node")
   check((source["retrieveMode"] as? Int) == 3 && (source["AETitle"] as? String) == "DICOMweb" && (source["QR"] as? Bool) == true,
         "a source asks for no listener and shows DICOMweb as its AE title: \(source)")
   check(Set(source.keys) == ["DICOMwebNode", "Description", "AETitle", "Address", "QR", "Send", "Activated", "retrieveMode"],
         "a source carries no path, syntax or credential: \(source.keys.sorted())")
   check(DicomNodeConfiguration.address(forServer: source) == (source["Address"] as? String), "the Address column shows the node's address")
  }
  let destinations = DICOMwebSources.sendDestinations(in: defaults)
  check(destinations.compactMap { $0["Description"] as? String } == ["Beta", "Delta"], "Send destinations are the valid nodes with Send on")
  let dimse: [String: Any] = ["AETitle": "MAIN", "Address": "10.0.0.4", "Port": 104, "retrieveMode": 0]
  let stray: [String: Any] = ["AETitle": "OLD", "Address": "10.0.0.5", "Port": 104, "retrieveMode": 3,
                              "DICOMwebURL": "https://pacs.example/dicomweb", "DICOMwebCredentialID": UUID().uuidString]
  check(!DICOMwebSources.isDICOMwebServer(dimse) && !DICOMwebSources.isDICOMwebServer(stray) && !DICOMwebSources.isDICOMwebServer(nil),
        "a DIMSE entry, even one left with the former DICOMweb mode, is not a DICOMweb node")
  check(DicomNodeConfiguration.address(forServer: dimse) == "10.0.0.4:104" && DicomNodeConfiguration.address(forServer: stray) == "10.0.0.5:104",
        "DIMSE entries keep host:port in the Address column")

  // What a request is made with.
  do {
   let configuration = try DICOMwebSources.configuration(for: alpha)
   check(configuration.qidoURLString == base + "/ok/qido" && configuration.wadoURLString == base + "/ok/wado/rs"
         && configuration.storeURLString == base + "/ok/studies", "the node's QIDO, WADO and STOW URLs")
   check(configuration.retrieveTransferSyntax == "1.2.840.10008.1.2.4.50", "the node's Retrieve Syntax")
   let client = DICOMwebClient(node: configuration, timeout: 5)
   check(client.retrieveAcceptHeader.hasPrefix("multipart/related; type=\"application/dicom\"; transfer-syntax=1.2.840.10008.1.2.4.50,"),
         "WADO-RS asks first for the Retrieve Syntax")
   check(DICOMwebClient(node: try DICOMwebSources.configuration(for: delta), timeout: 5).retrieveAcceptHeader.hasPrefix("multipart/related; type=\"application/dicom\"; transfer-syntax=*,"),
         "As stored asks first for transfer-syntax=*")
  } catch { check(false, "a valid node's configuration: \(error)") }
  do { _ = try DICOMwebSources.configuration(for: gamma); check(false, "an invalid node is refused") }
  catch { check(kind(error) == .configuration, "an invalid node is a configuration error") }
  do { _ = try DICOMwebSources.client(forServer: [DICOMwebSources.nodeKey: UUID().uuidString], timeout: 1, in: defaults); check(false, "a removed node is refused") }
  catch { check(kind(error) == .configuration && (error as NSError).localizedDescription.contains("no longer in Locations"), "a removed node says so: \(error)") }
  let alphaServer = DICOMwebSources.server(for: alpha), deltaServer = DICOMwebSources.server(for: delta)
  check(DICOMwebSources.inventoryEndpoint(forServer: alphaServer, in: defaults) == base + "/ok/wado/rs"
        && DICOMwebSources.inventoryEndpoint(forServer: deltaServer, in: defaults) == base + "/ok",
        "the inventory is kept under the WADO endpoint, the address without a WADO path")
  check(DICOMwebSources.storeURL(forServer: deltaServer, in: defaults) == base + "/ok/studies", "the Send sheet shows {address}/studies")
  // A node whose services all answer under one prefix stores there too.
  let prefixed = make("Prefixed", base, qr: true, send: true, qido: "/ok", wado: "ok")
  check(prefixed.stowEndpoint == base + "/ok" && (try? DICOMwebSources.configuration(for: prefixed).storeURLString) == base + "/ok/studies",
        "STOW-RS goes below the path QIDO and WADO share")

  // Test's messages: one per kind.
  let kinds: [DICOMwebErrorKind] = [.network, .tls, .timeout, .authentication, .notFound, .redirect, .http, .invalidResponse, .credentials, .cancelled]
  let messages = kinds.map { DICOMwebVerification.message(for: DICOMwebClient.failure(401, "raw", kind: $0)) }
  check(Set(messages).count == kinds.count && !messages.contains("") && !messages.contains("raw"), "a distinct message per kind: \(messages)")
  check(DICOMwebVerification.message(for: DICOMwebClient.failure(403, "raw", kind: .authentication)).contains("403"), "403 is named")
  check(DICOMwebVerification.message(for: DICOMwebClient.failure(401, "raw", kind: .authentication)).contains("401"), "401 is named")
  check(DICOMwebVerification.message(for: DICOMwebClient.failure(1, "The address is wrong.", kind: .configuration)) == "The address is wrong.",
        "a configuration error keeps its own message")

  let done = DispatchSemaphore(value: 0)
  Thread.detachNewThread {
   defer { done.signal() }
   // Test against the loopback node, as Locations runs it.
   func verify(_ address: String, qido: String = "") -> NSError? {
    let node = make("Test", address, qr: true, send: false, qido: qido)
    do { try DICOMwebClient(node: try DICOMwebSources.configuration(for: node), timeout: 1).verify(); return nil }
    catch { return error as NSError }
   }
   check(verify(base + "/ok", qido: "qido") == nil, "Test passes at the QIDO path")
   let expected: [(String, DICOMwebErrorKind, String)] = [
    ("http://127.0.0.1:" + closedPort + "/ok", .network, "network"), (base + "/missing", .notFound, "404"),
    (base + "/auth", .authentication, "401"), (base + "/forbidden", .authentication, "403"), (base + "/slow", .timeout, "timeout"),
    (base + "/redirect", .redirect, "redirect"), (base + "/broken", .http, "500"), (base + "/html", .invalidResponse, "not QIDO"),
    (tlsBase + "/ok", .tls, "TLS"),
   ]
   var seen: [String] = []
   for (address, wanted, label) in expected {
    let error = verify(address)
    check(kind(error) == wanted, "Test \(label): kind \(kind(error).rawValue), wanted \(wanted.rawValue): \(error?.localizedDescription ?? "none")")
    let message = DICOMwebVerification.message(for: error)
    check(!message.contains("127.0.0.1"), "Test \(label): no address in the message")
    seen.append(message)
   }
   check(verify(base + "/forbidden").map { DICOMwebVerification.message(for: $0).contains("403") } == true, "Test names 403")
   check(Set(seen).count == seen.count, "each Test failure has its own message: \(seen)")

   // What a new try of a send that failed takes, and what is told of apart.
   func sample(_ name: String) -> String { files.appendingPathComponent(name).path }
   let two = [sample("again-1.dcm"), sample("again-2.dcm")]
   func outcome(_ address: String, _ paths: [String], syntax: String = DICOMwebNode.asStored) -> DICOMwebSendReport? {
    let sender = DICOMwebSender(node: make("Again", address, qr: false, send: true, sendSyntax: syntax)) { _, _, _ in
     throw NSError(domain: "HorosDICOMTranscoding", code: 1)
    }
    sender.timeout = 1
    sender.temporaryRoot = temporaryRoot
    do { return try sender.send(files: paths, cancelled: { false }) }
    catch { check(false, "a send to \(address): \(error)"); return nil }
   }
   for (address, label, again) in [(base + "/auth", "401", false), (base + "/missing", "404", false), (tlsBase + "/ok", "TLS", false),
                                   (base + "/busy", "503", true), (base + "/slow", "a timeout", true), (base + "/drops", "a lost connection", true),
                                   ("http://127.0.0.1:" + closedPort + "/ok", "no connection", true)] {
    let report = outcome(address, two)
    check(report?.failedCount == 2 && report?.filesToTryAgain == (again ? two : []) && (report?.settled?.failedCount ?? 0) == (again ? 0 : 2),
          "after \(label), \(again ? "all" : "none") of the files are tried again: \(report?.detail(limit: 5) ?? "")")
   }
   let mixed = two + [sample("no-class.dcm"), sample("no-syntax.dcm"), sample("no-room.dcm"), sample("unreported.dcm"), sample("not-dicom.dcm")]
   if let report = outcome(base + "/ok", mixed) {
    check(report.filesToTryAgain == [sample("no-room.dcm"), sample("unreported.dcm")], "of a mixed send, what may arrive: \(report.filesToTryAgain)")
    check(report.settled?.results.map(\.path) == two + [sample("no-class.dcm"), sample("no-syntax.dcm"), sample("not-dicom.dcm")]
          && report.settled?.failedCount == 3, "of a mixed send, what is told of apart: \(report.settled?.detail(limit: 9) ?? "nothing")")
   }
   if let report = outcome(base + "/ok", two, syntax: "1.2.840.10008.1.2.4.70") {
    check(report.filesToTryAgain.isEmpty && report.settled?.failedCount == 2, "files that could not be converted are not tried again")
   }
   // Converted and sent a batch at a time: what the transcoder, the node and the folder see, in order.
   let many = (31...35).map { sample("batch-\($0).dcm") }
   func byBatches(_ address: String, cancelAfter: Int = .max, _ convert: @escaping (Int) throws -> Void = { _ in })
       -> (log: [String], peak: Int, report: DICOMwebSendReport?) {
    var log: [String] = [], peak = 0, conversions = 0, fractions: [Double] = []
    let sender = DICOMwebSender(node: make("Batches", address, qr: false, send: true, sendSyntax: "1.2.840.10008.1.2.4.70")) { source, destination, _ in
     let name = (source as NSString).lastPathComponent, number = name.filter(\.isNumber)
     conversions += 1
     log.append("convert " + number)
     try convert(Int(number)!)
     try FileManager.default.copyItem(atPath: files.appendingPathComponent("converted/" + name).path, toPath: destination)
     peak = max(peak, try FileManager.default.contentsOfDirectory(atPath: (destination as NSString).deletingLastPathComponent).count)
    }
    sender.timeout = 5
    sender.temporaryRoot = temporaryRoot
    sender.batchMaximumCount = 2
    sender.progress = { status, fraction in
     fractions.append(fraction)
     if status.hasPrefix("DICOMweb: ") { log.append("sent " + String(status.dropFirst(10).prefix(1))) }
    }
    let report = try? sender.send(files: many, cancelled: { conversions >= cancelAfter })
    check(fractions == fractions.sorted() && fractions.allSatisfy { (0...1).contains($0) }, "the progress of a send by batches only rises: \(fractions)")
    check(((try? FileManager.default.contentsOfDirectory(atPath: temporaryRoot.path)) ?? []).allSatisfy { !$0.hasPrefix("horos-dicomweb-send-") },
          "a send by batches removes its folder")
    check(report?.results.map(\.path) == many, "a send by batches has one result per file, in order")
    return (log, peak, report)
   }
   let whole = byBatches(base + "/ok")
   check(whole.log.filter { $0 != "sent 0" } == ["convert 31", "convert 32", "sent 2", "convert 33", "convert 34", "sent 2", "sent 4", "convert 35", "sent 4", "sent 5"],
         "each batch is sent before the next is converted: \(whole.log)")
   check(whole.peak == 2 && whole.report?.sentCount == 5, "the folder holds one batch: \(whole.peak), \(whole.report?.summary ?? "")")
   let refusedAll = byBatches(base + "/auth")
   check(refusedAll.log.filter { $0.hasPrefix("convert") } == ["convert 31", "convert 32"] && refusedAll.report?.failedCount == 5
         && refusedAll.report?.cancelled == false && refusedAll.report?.filesToTryAgain == []
         && refusedAll.report?.results[4].reason.hasPrefix("Not sent. ") == true && refusedAll.report?.results[4].sopInstanceUID == "2.25.799.35",
         "a refused credential ends the conversion: \(refusedAll.log) \(refusedAll.report?.detail(limit: 9) ?? "")")
   let full = byBatches(base + "/ok") { number in
    if number == 32 { throw NSError(domain: "HorosDICOMTranscoding", code: 1, userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))]) }
    if number == 34 { throw NSError(domain: "HorosDICOMTranscoding", code: 1) }
   }
   check(full.report?.results.map(\.status) == [.success, .failure, .success, .failure, .success]
         && full.report?.results[1].reason.contains("not enough free disk space") == true && full.report?.results[1].logReason.contains("disk space") == true
         && full.report?.results[3].reason.contains("could not be converted") == true && full.report?.filesToTryAgain == [many[1]],
         "a full disk has its own message and is tried again: \(full.report?.detail(limit: 9) ?? "")")
   let halfway = byBatches(base + "/ok", cancelAfter: 3)
   check(halfway.report?.cancelled == true && halfway.report?.sentCount == 2 && halfway.report?.results[4].reason.contains("cancelled") == true,
         "a send cancelled in its second batch keeps what the first stored: \(halfway.report?.detail(limit: 9) ?? "")")
   do { _ = try DICOMwebSender(node: gamma, transcoder: { _, _, _ in }).send(files: two, cancelled: { false }); check(false, "an invalid node sends nothing") }
   catch { check(!DICOMwebClient.mayPass(error as NSError), "a node that is not valid is not tried again: \(error)") }

   guard stowBase != "-" else { return }
   // Real synthetic fixture: Test, Query and WADO before STOW, on the same node.
   let fixtureNode = make("Fixture", stowBase, qr: true, send: true)
   do {
    let fixtureClient = DICOMwebClient(node: try DICOMwebSources.configuration(for: fixtureNode), timeout: 5)
    try fixtureClient.verify()
    let studies = try fixtureClient.query(path: "studies", parameters: [:])
    check(studies.count == 1, "the synthetic fixture answers Query")
    let attribute = studies.first?["0020000D"] as? [String: Any]
    let studyUID = (attribute?["Value"] as? [String])?.first ?? ""
    let staging = temporaryRoot.appendingPathComponent("retrieved-fixture")
    let retrieved = try fixtureClient.retrieve(path: "studies/" + studyUID, stagingDirectory: staging.path)
    check(retrieved.count == 1 && retrieved.allSatisfy { FileManager.default.fileExists(atPath: $0) }, "WADO retrieves the synthetic fixture")
    try? FileManager.default.removeItem(at: staging)
   } catch { check(false, "synthetic fixture Test/Query/Retrieve: " + (error as NSError).localizedDescription) }
   func leftovers() -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: temporaryRoot.path)) ?? []).filter { $0.hasPrefix("horos-dicomweb-send-") }
   }
   func path(_ name: String) -> String { files.appendingPathComponent(name).path }
   var calls: [String] = []
   let transcoder: DICOMwebSender.Transcoder = { source, destination, syntax in
    let name = (source as NSString).lastPathComponent
    calls.append(name)
    check(syntax == "1.2.840.10008.1.2.4.70", "the transcoder is asked for the Send Syntax")
    check((destination as NSString).deletingLastPathComponent.hasPrefix(temporaryRoot.appendingPathComponent("horos-dicomweb-send-").path),
          "the converted file goes to the send's own folder")
    let converted = files.appendingPathComponent("converted").appendingPathComponent(name)
    guard FileManager.default.fileExists(atPath: converted.path) else {
     throw NSError(domain: "HorosDICOMTranscoding", code: 1, userInfo: [NSLocalizedDescriptionKey: "no codec"])
    }
    try FileManager.default.copyItem(at: converted, to: URL(fileURLWithPath: destination))
   }

   // As stored: the files as they are; the refused instance is reported per instance.
   let asStored = make("Store", stowBase, qr: false, send: true)
   let plain = DICOMwebSender(node: asStored, transcoder: transcoder)
   plain.temporaryRoot = temporaryRoot
   var fractions: [Double] = []
   plain.progress = { _, fraction in fractions.append(fraction) }
   do {
    let report = try plain.send(files: [path("plain-1.dcm"), path("plain-2.dcm"), path("refused.dcm")], cancelled: { false })
    check(report.sentCount == 2 && report.failedCount == 1 && !report.cancelled, "as stored: two stored, one refused: \(report.summary)")
    check(report.results.map(\.path) == [path("plain-1.dcm"), path("plain-2.dcm"), path("refused.dcm")], "one result per file, in order, with its own path")
    check(report.results[2].status == .failure && report.results[2].reasonCode == 0x0110 && report.results[2].reason.contains("0x0110"),
          "the refused instance has its Failure Reason: \(report.results[2].reason)")
    check(report.results[2].sopInstanceUID == "2.25.799.13", "the refused instance is named by its SOP Instance UID")
    check(report.detail(limit: 5).contains("2.25.799.13"), "the detail lists the refused instance")
    check(report.logDetail(limit: 5) == report.summary + "\n  2.25.799.13: " + report.results[2].reason,
          "the log is told the refused instance by its UID and its Failure Reason: \(report.logDetail(limit: 5))")
    check(calls.isEmpty && leftovers().isEmpty, "as stored converts nothing and makes no folder")
    check(fractions.last == 1.0 && fractions == fractions.sorted(), "progress rises to 1: \(fractions)")
   } catch { check(false, "as stored: \(error)") }

   // Another Send Syntax: only the files in another syntax are converted.
   let converting = make("Convert", stowBase, qr: false, send: true, sendSyntax: "1.2.840.10008.1.2.4.70")
   let sender = DICOMwebSender(node: converting, transcoder: transcoder)
   sender.temporaryRoot = temporaryRoot
   calls = []
   do {
    let report = try sender.send(files: [path("plain-1.dcm"), path("lossless.dcm"), path("plain-3.dcm"), path("unconvertible.dcm")], cancelled: { false })
    check(calls == ["plain-1.dcm", "plain-3.dcm", "unconvertible.dcm"], "only the files in another syntax are converted: \(calls)")
    check(report.results.map(\.status) == [.success, .success, .success, .failure], "three stored, the unconvertible one not: \(report.detail(limit: 9))")
    check(report.results[3].reason.contains("could not be converted") && report.results[3].sopInstanceUID == "2.25.799.16",
          "the unconvertible file is reported: \(report.results[3].reason)")
    check(report.results[3].logReason == "Not sent: it could not be converted to the Send Syntax 1.2.840.10008.1.2.4.70.",
          "the log is told the syntax by its UID: \(report.results[3].logReason)")
    check(report.results.map(\.path) == [path("plain-1.dcm"), path("lossless.dcm"), path("plain-3.dcm"), path("unconvertible.dcm")],
          "results name the original files, not the converted copies")
    check(leftovers().isEmpty, "the converted files' folder is removed")
   } catch { check(false, "converting send: \(error)") }

   // A lossy Send Syntax: a label map goes uncompressed, beside an image that is recompressed.
   let lossy = make("Lossy", stowBase, qr: false, send: true, sendSyntax: "1.2.840.10008.1.2.4.81")
   var asked: [String] = []
   let lossySender = DICOMwebSender(node: lossy) { source, destination, syntax in
    let name = (source as NSString).lastPathComponent
    asked.append(name + " " + syntax)
    try FileManager.default.copyItem(at: files.appendingPathComponent("converted").appendingPathComponent(name), to: URL(fileURLWithPath: destination))
   }
   lossySender.temporaryRoot = temporaryRoot
   do {
    let report = try lossySender.send(files: [path("mask-rle.dcm"), path("mask-plain.dcm"), path("image-rle.dcm")], cancelled: { false })
    check(asked == ["mask-rle.dcm 1.2.840.10008.1.2.1", "image-rle.dcm 1.2.840.10008.1.2.4.81"],
          "only the image is converted with loss, and an uncompressed label map goes as it is: \(asked)")
    check(report.sentCount == 3 && report.failedCount == 0, "the label maps and the image are stored: \(report.detail(limit: 9))")
   } catch { check(false, "lossy send: \(error)") }

   // Cancelled while converting: nothing more is sent, and what was not is said.
   calls = []
   var progressCalls = 0
   sender.progress = { _, _ in progressCalls += 1 }
   do {
    let report = try sender.send(files: [path("plain-1.dcm"), path("plain-2.dcm"), path("plain-3.dcm")], cancelled: { progressCalls >= 1 })
    check(report.cancelled && report.sentCount == 0 && report.failedCount == 3, "a cancelled send stores nothing more: \(report.summary)")
    check(report.results.allSatisfy { $0.reason.contains("cancelled") }, "each file not sent says the send was cancelled")
    // A file the send never read has no UID to be told by: the user is shown
    // its name, and the log its place and the shape of its name.
    let logged = report.logDetail(limit: 9)
    check(report.detail(limit: 9).contains("  plain-2.dcm: ") && !logged.contains("plain")
          && logged.contains("  file 2 <name of 11 characters>: Not sent: the send was cancelled."),
          "a cancelled send names its files to the user and not to the log: \(logged)")
    check(leftovers().isEmpty, "a cancelled send removes its folder")
   } catch { check(false, "cancelled send: \(error)") }
   print("PASS: STOW-RS as stored and converted, per-instance results, cancellation, no folder left")
  }
  done.wait()
  if failed { exit(1) }
  print("PASS: sources, destinations, node clients and Test messages")
 }
}
'''


def sources_at(folder):
    names = ['Horos/Sources/DICOMwebIntegration.swift', 'Horos/Sources/DICOMwebNode.swift', 'Horos/Sources/DICOMwebClient.swift',
             'Horos/Sources/DICOMwebCredentials.swift', 'Horos/Sources/DICOMwebMultipart.swift',
             'Horos/Sources/DicomNodeConfiguration.swift']
    if not revision:
        names += ['Horos/Sources/NonInteractiveKeychainRead.swift', 'Horos/Sources/DICOMwebOIDC.swift',
                  'Horos/Sources/StoreReport.swift', 'Horos/Sources/DICOMwebClient+LogText.swift']
    if revision:
        listed = subprocess.run(['git', 'ls-tree', '--name-only', revision, 'Horos/Sources/DICOM-Swift/'], cwd=root,
                                capture_output=True, text=True).stdout.split()
        names += [n for n in listed if n.endswith('.swift')]
    paths = []
    for name in names:
        content = text(name)
        if content is None:
            check(False, f'{name} exists')
            continue
        target = folder / name.replace('/', '_')
        target.write_bytes(content.encode('latin1'))
        paths.append(str(target))
    return paths


def free_port():
    with socket.socket() as probe:
        probe.bind(('127.0.0.1', 0))
        return probe.getsockname()[1]


stow_skipped = False
node_server = ThreadingLocalHTTPServer((BIND_ADDRESS, 0), Node)
threading.Thread(target=node_server.serve_forever, daemon=True).start()
fixture = None
try:
    with tempfile.TemporaryDirectory(prefix='horos-dicomweb-integration-') as folder:
        temporary = Path(folder)
        (temporary / 'src').mkdir()
        sources = sources_at(temporary / 'src')
        (temporary / 'check.swift').write_text(DRIVER if revision else DRIVER.replace("import Foundation\n", "import Foundation\nimport DicomWebClient\nimport DicomData\n").replace(" static func main() {", " static func main() {\n  if NonInteractiveKeychainRead.runHelperIfRequested() { exit(0) }"))
        executable = temporary / f'{UNIQUE}-check'
        if not failures:
            build = subprocess.run(['xcrun', 'swiftc', '-parse-as-library', '-suppress-warnings',
                                    '-module-cache-path', str(temporary / 'module-cache'), *sources,
                                    *(swift_flags(temporary) if not revision else []),
                                    str(temporary / 'check.swift'), '-o', str(executable)], capture_output=True, text=True)
            check(build.returncode == 0, 'the DICOMweb sources and the check compile\n' + build.stderr[-3000:])

        # Files to send: Explicit VR Little Endian, one refused by the fixture,
        # one already in the Send Syntax, one the stand-in cannot convert.
        files = temporary / 'files'
        (files / 'converted').mkdir(parents=True)
        for name, uid, syntax, convertible in (('plain-1.dcm', '2.25.799.11', EXPLICIT, True),
                                               ('plain-2.dcm', '2.25.799.12', EXPLICIT, True),
                                               ('refused.dcm', '2.25.799.13', EXPLICIT, True),
                                               ('plain-3.dcm', '2.25.799.14', EXPLICIT, True),
                                               ('lossless.dcm', '2.25.799.15', JPEG_LOSSLESS, False),
                                               ('unconvertible.dcm', '2.25.799.16', EXPLICIT, False)):
            (files / name).write_bytes(part10(uid, syntax))
            if convertible:
                (files / 'converted' / name).write_bytes(part10(uid, JPEG_LOSSLESS))
        # For the sends that fail: Node.REASONS says what becomes of each.
        for name, uid in (('again-1.dcm', '2.25.799.21'), ('again-2.dcm', '2.25.799.26'), ('no-class.dcm', '2.25.799.22'),
                          ('no-syntax.dcm', '2.25.799.23'), ('no-room.dcm', '2.25.799.24'), ('unreported.dcm', '2.25.799.25')):
            (files / name).write_bytes(part10(uid, EXPLICIT))
        for number in range(31, 36):
            for target, syntax in ((files, EXPLICIT), (files / 'converted', JPEG_LOSSLESS)):
                (target / f'batch-{number}.dcm').write_bytes(part10(f'2.25.799.{number}', syntax))
        (files / 'not-dicom.dcm').write_bytes(b'not DICOM ' * 40)
        # Label maps and an image for a node with a lossy Send Syntax.
        for name, uid, sop_class, syntax, converted in (('mask-rle.dcm', '2.25.799.17', LABEL_MAP, RLE, EXPLICIT),
                                                        ('mask-plain.dcm', '2.25.799.18', LABEL_MAP, EXPLICIT, None),
                                                        ('image-rle.dcm', '2.25.799.19', b'1.2.840.10008.5.1.4.1.1.7', RLE, JPEG_LS_LOSSY)):
            (files / name).write_bytes(part10(uid, syntax, sop_class))
            if converted:
                (files / 'converted' / name).write_bytes(part10(uid, converted, sop_class))

        stow_base = '-'
        fixture_python = python_with.interpreter('import pydicom', 'import numpy')
        record = temporary / 'evidence' / 'dicomweb-fixture.json'
        if fixture_python is None:
            stow_skipped = True
        elif not failures:
            (temporary / 'refuse.txt').write_text('2.25.799.13\n')
            port = free_port()
            fixture = subprocess.Popen([fixture_python, '-u', str(root / 'tools/serve-dicomweb-fixture.py'), str(temporary / 'fixture'),
                                        str(temporary / 'evidence'), '--port', str(port), '--bind-address', BIND_ADDRESS, '--instances', '1',
                                        '--store', str(temporary / 'stored'), '--refuse-uids-file', str(temporary / 'refuse.txt')],
                                       stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            # The fixture prints one line once it listens; a minute is ample for pydicom to load.
            ready, _, _ = select.select([fixture.stdout], [], [], 60)
            line = fixture.stdout.readline() if ready else ''
            check(line.startswith('{'), 'the fixture started: ' + line + (fixture.stderr.read() if fixture.poll() is not None else ''))
            stow_base = f'http://{BIND_ADDRESS}:{port}'

        closed = free_port()
        (temporary / 'send-temp').mkdir()
        (temporary / 'tmp').mkdir()
        if not failures:
            try:
                run = subprocess.run([str(executable), UNIQUE, f'http://{BIND_ADDRESS}:{node_server.server_port}', str(closed), stow_base,
                                      str(files), str(temporary / 'send-temp')], capture_output=True, text=True, timeout=180,
                                     env=dict(os.environ, TMPDIR=f"{temporary / 'tmp'}/"))
                sys.stdout.write(run.stdout)
                check(run.returncode == 0, 'the object-level checks\n' + run.stderr[-2000:])
            finally:
                # cfprefsd writes a removed domain back as an empty file some seconds later.
                for _ in range(40):
                    time.sleep(0.25)
                    for leftover in (Path.home() / 'Library/Preferences').glob(UNIQUE + '*.plist'):
                        leftover.unlink(missing_ok=True)
            check(not any((temporary / 'tmp').iterdir()), 'the client left nothing in TMPDIR')

        if stow_base != '-' and not failures:
            posts = [r for r in json.loads(record.read_text())['requests'] if r.get('method') == 'POST']
            check(all(r['path'] == 'studies' for r in posts), 'STOW-RS posts to {address}/studies')
            sent = [i for r in posts for i in r['instances']]
            first = [i for i in sent if i['sop'] in ('2.25.799.11', '2.25.799.12', '2.25.799.13')][:3]
            check([i['transferSyntax'] for i in first] == [EXPLICIT] * 3, 'as stored sends the files unchanged')
            converted = [i for i in sent if i['transferSyntax'] == JPEG_LOSSLESS]
            check(sorted(i['sop'] for i in converted) == ['2.25.799.11', '2.25.799.14', '2.25.799.15'],
                  'the converting send sent the converted files and the one already in the syntax: '
                  + str(sorted(i['sop'] for i in converted)))
            check(all(i['partType'] == f'application/dicom; transfer-syntax={JPEG_LOSSLESS}' for i in converted),
                  'each converted part is typed with the Send Syntax')
            check('2.25.799.16' not in {i['sop'] for i in sent}, 'the unconvertible file was not sent')
            check([i['status'] for i in sent if i['sop'] == '2.25.799.13'] == ['refused'], 'the fixture refused the listed instance')
            stored = sorted(p.stem for p in (temporary / 'stored').glob('*.dcm'))
            check(stored == ['2.25.799.11', '2.25.799.12', '2.25.799.14', '2.25.799.15', '2.25.799.17', '2.25.799.18', '2.25.799.19'],
                  f'the node stored: {stored}')
            lossy = {i['sop']: i['transferSyntax'] for i in sent if i['sop'] in ('2.25.799.17', '2.25.799.18', '2.25.799.19')}
            check(lossy == {'2.25.799.17': EXPLICIT, '2.25.799.18': EXPLICIT, '2.25.799.19': JPEG_LS_LOSSY},
                  f'a lossy Send Syntax is for the image and not for the label maps: {lossy}')
finally:
    node_server.shutdown()
    node_server.server_close()
    if fixture is not None:
        fixture.terminate()
        try:
            fixture.wait(timeout=10)
        except subprocess.TimeoutExpired:
            fixture.kill()
        fixture.stdout.close()
        fixture.stderr.close()

# --- source level ------------------------------------------------------------
# The Query window is Swift, split by responsibility.
query = '\n'.join(text('Horos/Sources/QueryController%s.swift' % part) or ''
                  for part in ('', '+Query', '+Network', '+Retrieve'))
refresh = query[query.find('public func refreshSources()'):query.find('nonisolated func servicesDidChange(')]
popup = refresh.find('Update Send To popup menu')
check('serversArray.append(contentsOf: DICOMwebSources.queryRetrieveServers() as [Any])' in refresh[:popup],
      'the Query window appends the DICOMweb Q&R nodes to its sources')
check(refresh.find('DICOMNodeService.dicomNodes(sendOnly: false, queryRetrieveOnly: false)') < refresh.find('DICOMwebSources.queryRetrieveServers()')
      and 'DICOMwebSources' not in refresh[popup:] and 'DICOMNodeService.dicomNodes(sendOnly: false, queryRetrieveOnly: false)' in refresh[popup:],
      'the DIMSE sources come first and the retrieve destinations stay DIMSE')
matcher = query[query.find('func findCorrespondingServer('):query.find('public func refreshSources()')]
# The rule itself is QueryNodeReference of IsiXDICOMNetwork (QueryWindowFiltersTests).
check('identifier: server.object(forKey: DICOMwebSources.nodeKey) as? String' in matcher and 'QueryNodeReference.rows(of:' in matcher
      and 'QueryController.reference(ofServer:' in refresh,
      'a saved DICOMweb source is matched by its identifier and never taken for a DIMSE one')
# The window observes the user defaults controller with the catalog's key path for
# DICOMWEB_SERVERS and refreshes its sources when that path changes.
network_preferences = text('Modules/IsiXPreferences/Sources/NetworkPreferences.swift') or ''
dicomweb_key_path = 'NetworkPreferences.controllerKeyPath(NetworkPreferences.dicomwebNodes)'
observed = query[query.find('func observeValue('):]
check('static let dicomwebNodes = PreferenceKey<[PropertyListValue]?>("DICOMWEB_SERVERS")' in network_preferences
      and '"values." + key.name' in network_preferences
      and 'addObserver(self, forKeyPath: ' + dicomweb_key_path in query
      and 'removeObserver(self, forKeyPath: ' + dicomweb_key_path in query
      and dicomweb_key_path in observed[:observed.find('controller.refreshSources()')],
      'the Query window follows DICOMWEB_SERVERS')
check('if DICOMwebSources.isDICOMwebServer(server) {' in query
      and 'DCMTKQueryNode.verifyDICOMServer(server)' in query, 'Verify in the Query window reaches the node')
# The query node is Swift, split by responsibility into DCMTKQueryNode+*.swift.
node = '\n'.join(text('Horos/Sources/DCMTKQueryNode%s.swift' % part) or ''
                 for part in ('', '+Query', '+Network', '+Retrieve', '+RetrieveInventory', '+WADO', '+DICOMweb'))
for pilot in ('DICOMwebURL', 'DICOMwebCredentialID', 'initWithEndpoint:', 'DICOMwebClient(endpoint:', '== DICOMwebRetrieveMode'):
    check(pilot not in node, f'DCMTKQueryNode no longer uses the pilot\'s {pilot}')
check('== DICOMwebRetrieveMode' not in query, 'QueryController no longer compares the retrieve mode with the pilot\'s')
check(node.count('DICOMwebSources.client(forServer:') == 4, 'query, retrieve, verify and the pictures of left-out series use the node\'s client')
move = node[node.find('func move(_ dictionary: [AnyHashable: Any]!, retrieveMode: Int32)'):]
check('let dicomweb = DICOMwebSources.isDICOMwebServer(extraParameters())' in move and 'if dicomweb {' in move,
      'a retrieve goes to DICOMweb only for a DICOMweb node')
listener = text('Horos/Sources/RetrieveListenerRequirement.swift') or ''
check(re.search(r'case wado, dicomweb:\s*return false', listener) is not None, 'a DICOMweb source needs no listener')
send = text('Horos/Sources/SendController.swift') or ''
check('DICOMwebSources.sendDestinations()' in send and send.count('SendController.destinations()') >= 3
      and send.count('DICOMNodeService.dicomNodes(sendOnly: true') == 1, 'the Send sheet lists DIMSE then DICOMweb destinations everywhere')
request = send[send.find('private func sendRequest(to node'):send.find('// MARK: serversArray functions')]
check(request.find('isDICOMwebServer') < request.find('DirectTransferPolicy.route') and 'route = .dicomweb' in request,
      'a DICOMweb destination is sent to before any DIMSE path')
transport = text('Horos/Sources/ActivitySendTransport.swift') or ''
check('settled: sent.settled' in transport, 'what no new try will send is told of apart from the rest')
check('DICOMwebSendActivity.sendHoldingNotice(files:' in transport and 'thread: thread' in transport
      and 'ActivityThread.run(' in transport, 'the send runs on the activity thread')
activity = text('Horos/Sources/DICOMwebSendActivity.swift') or ''
check('DICOMwebSender(node: node)' in activity and 'HorosDICOMWriter.transcodeFile(atPath:' in activity
      and 'cancelled: { thread.isCancelled }' in activity and 'thread.progress = CGFloat(fraction)' in activity,
      'STOW-RS with DCMTK conversion, progress and the activity panel\'s Cancel')
check('unsent: report.filesToTryAgain, settled: settled' in activity and 'DICOMwebClient.mayPass(error as NSError) ? files : []' in activity,
      'a send is tried again with the files that may still arrive')
check('addLogLine' in activity and 'report.detail(limit: 20)' in activity and 'runCritical' in activity
      and 'report.logDetail(limit: 20))' in activity,
      'per-instance results reach the log, the network log and an alert')
adapter = text('Horos/Sources/Adapters/DCMTK/IsiXDCMTKFile.mm') or ''
transcode = adapter[adapter.find('+ (BOOL)transcodeFileAtPath:'):]
check('HorosChooseDICOMRepresentation(file, target' in transcode and 'file.saveFile(IsiXDCMTKFileSystemPath(temporary), target)' in transcode
      and 'rename(' in transcode, 'the conversion uses the host\'s DCMTK codecs and publishes a complete file')
writer = text('Horos/Sources/HorosDICOMWriter.swift') or ''
check('errno == ENOSPC' in transcode[:transcode.find('+ (NSString *)temporaryPathBeside:')] and 'NSUnderlyingErrorKey: error' in writer,
      'a conversion the disk had no room for keeps the error of the system')
check('IsiXDCMTKFile.transcodeFile(atPath: source' in writer, 'the writer converts through the DCMTK file adapter')
check('transcodeFileAtPath:(NSString *)source toPath:' in (text('Horos/Sources/HorosDICOMWriter.h') or ''), 'the conversion is declared')
editor = text('Horos/Sources/DICOMwebNodeEditor.swift') or ''
check('DICOMwebSources.configuration(for: node)' in editor and 'DICOMwebClient(node: configuration' in editor
      and 'DICOMwebVerification.message(for: failure)' in editor and 'DICOMwebClient(endpoint:' not in editor,
      'Test uses the node\'s paths and maps the error kinds')
pbx = text('Horos.xcodeproj/project.pbxproj') or ''
check('DICOMwebIntegration.swift in Sources' in pbx and 'DICOMwebSendActivity.swift in Sources' in pbx,
      'the new files are in the Horos target')
integration = text('Horos/Sources/DICOMwebIntegration.swift') or ''
for name, content in (('DICOMwebIntegration.swift', integration), ('DICOMwebSendActivity.swift', activity)):
    check(content.startswith('//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)\n//\n'),
          f'{name} has the fork\'s header')
check(not re.search(r'NSLog\([^)]*(secret|password|token|credential)', send + integration + activity, re.I), 'no secret is logged')
if not revision:
    result = subprocess.run([sys.executable, str(root / 'tools/collect-localized-strings.py'), '--check'], capture_output=True, text=True)
    check(result.returncode == 0, 'every new string is in every localized catalog\n' + result.stdout[-2000:])

if failures:
    print(f'FAIL: {len(failures)} check(s) failed')
    sys.exit(1)
if stow_skipped:
    print('skipped: the STOW-RS part needs a Python with pydicom and numpy for tools/serve-dicomweb-fixture.py; '
          'for example local-validation/fixture-venv', file=sys.stderr)
    sys.exit(2)
print('PASS: DICOMweb Q&R sources and Send destinations beside the DIMSE ones, node clients, Test messages, STOW-RS with conversion')
