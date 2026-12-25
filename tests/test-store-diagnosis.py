#!/usr/bin/env python3
"""A DICOM send says which of three things went wrong, per file, and carries on.

A send that lost files told the user `Errors ! 7 of 7 files generated errors.`
and, in the alert, `Unsuccessful Store Encountered, see
Applications/Utilities/Console.app for more detailed informations.` What was
there to see was fprintf(stderr) from a released application, and it did not
distinguish

  - the file - unreadable, or carrying no SOP Class and SOP Instance UID, which
    is what produces `DIMSE Inappropriate data for message`;
  - the negotiation - no presentation context for that SOP class in that
    transfer syntax, which a successful C-ECHO says nothing about;
  - the DIMSE message - the node answered the C-STORE with a failure status.

The first two are properties of one file and leave the association usable. The
send used to stop at the first failure of any kind, so one refused instance kept
six good ones from ever being offered.

The send of one file (StoreFileSender) is run here too, over a node that stands
for DCMTK's: in a lossy syntax a segmentation goes uncompressed beside a CT
that is recompressed, and one the node takes only in the lossy syntax is
reported as not sent, with the reason. A video or a damaged stream, which cannot
be converted, is not offered on a context that cannot carry it - DCMTK answers
that as a failed transmission - so the files after it still go; only a real
failed transmission is worth another try.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
failures = []
report = root / 'Horos/Sources/StoreReport.swift'
scu = ''.join((root / 'Horos/Sources' / name).read_text()
              for name in ('DCMTKStoreSCU.swift', 'DCMTKStoreSCU+Association.swift', 'DCMTKStoreSCU+File.swift'))

DRIVER = r'''
import Foundation

func emit(_ key: String, _ value: String) { print(key + "\t" + value) }

let report = StoreReport()
report.recordSent(path: "/db/1.dcm", statusText: "status 0x0000 (Success)")
report.recordRejected(path: "/db/2.dcm", statusText: "status 0xa700 (Refused: OutOfResources)")
emit("afterRejected.fileLevel", report.lastFailureIsFileLevel ? "yes" : "no")
report.recordNoPresentationContext(path: "/db/3.dcm",
                                   sopClassUID: "1.2.840.10008.5.1.4.1.1.6.1 (US)",
                                   transferSyntax: "LittleEndianExplicit")
emit("afterNegotiation.fileLevel", report.lastFailureIsFileLevel ? "yes" : "no")
report.recordWithoutIdentity(path: "/db/4.dcm")
emit("afterIdentity.fileLevel", report.lastFailureIsFileLevel ? "yes" : "no")
emit("sent", String(report.sentCount))
emit("failed", String(report.failedCount))
emit("complete", report.isComplete ? "yes" : "no")
emit("failedPaths", report.failedPaths.joined(separator: ","))
emit("summary", report.summary)
emit("detail", report.detail(limit: 10).replacingOccurrences(of: "\n", with: " | "))
// What the alert of the send says, from the catalogs of the user's language.
emit("shown", report.localizedDetail(limit: 10).replacingOccurrences(of: "\n", with: " | "))
emit("bounded", report.detail(limit: 1).replacingOccurrences(of: "\n", with: " | "))

// A transmission that failed is not about one file: nothing after it is worth
// attempting on the same association.
let broken = StoreReport()
broken.recordTransportFailure(path: "/db/5.dcm", reason: "DUL peer aborted")
emit("transport.fileLevel", broken.lastFailureIsFileLevel ? "yes" : "no")
emit("transport.detail", broken.detail(limit: 10).replacingOccurrences(of: "\n", with: " | "))

let unreadable = StoreReport()
unreadable.recordUnreadable(path: "/db/6.dcm", reason: "Invalid stream header")
unreadable.recordNonStorage(path: "/db/7.dcm", sopClassUID: "1.2.840.10008.5.1.4.38.1")
emit("other.detail", unreadable.detail(limit: 10).replacingOccurrences(of: "\n", with: " | "))

let clean = StoreReport()
clean.recordSent(path: "/db/8.dcm", statusText: "status 0x0000 (Success)")
emit("clean.summary", clean.summary)
emit("clean.complete", clean.isComplete ? "yes" : "no")
'''

# The node of a send and its files, for the real StoreFileSender: what the
# DCMTK adapter answers, with DCMTK's order of looking for a context.
SENDER_DRIVER = r'''
import Foundation

struct IsiXDCMTKTransferSyntax {
    let uid: String
    init(uid: String) { self.uid = uid }
    var known: Bool { !uid.isEmpty }
    var usesNativeFormat: Bool { ["1.2.840.10008.1.2", "1.2.840.10008.1.2.1", "1.2.840.10008.1.2.2"].contains(uid) }
    var usesEncapsulatedFormat: Bool { !usesNativeFormat }
    var pixelDataCompressed: Bool { !usesNativeFormat }
}
enum IsiXDCMTKUIDs {
    static func name(ofUID uid: String) -> String? { uid }
    static func modality(ofSOPClass sopClass: String) -> String? { sopClass.hasSuffix(".66.7") ? "SEG" : "CT" }
}
enum IsiXDCMTKError {
    enum Kind { case illegalParameter, noPresentationContext, badMessage }
    static func error(for kind: Kind) -> NSError { NSError(domain: "\(kind)", code: 1) }
}
extension Error { var conditionText: String { localizedDescription } }
func storeSCUDiagnostic(_ message: String) {}
struct StoreSendFailure: Error {
    enum Category { case generic }
    let category: Category, reason: String, recorded: Bool
}
/// Where the copies go; `gone` when neither folder can be made.
final class StoreTemporaryFiles {
    var gone = false, asked = 0
    func nextPath() throws -> String {
        asked += 1
        if gone { throw CocoaError(.fileWriteOutOfSpace) }
        return "/nonexistent/copy"
    }
    static func reason(of error: any Error) -> String { "No space left on device" }
}

/// A file whose path is "class|syntax"; a copy is one in another syntax.
/// "class|syntax|damaged" is one no codec converts, as no video is, and
/// "class|syntax|full" one whose copy finds the disk full.
nonisolated(unsafe) var copied: IsiXDCMTKStoreFile?
final class IsiXDCMTKStoreFile {
    var sopClassUID: String?
    let sopInstanceUID: String? = "1.2.3"
    let transferSyntax: IsiXDCMTKTransferSyntax
    let damaged: Bool, full: Bool
    init(path: String) throws {
        (damaged, full) = (path.hasSuffix("|damaged"), path.hasSuffix("|full"))
        if path == "/nonexistent/copy", let copied {
            (sopClassUID, transferSyntax) = (copied.sopClassUID, copied.transferSyntax)
        } else {
            let parts = path.split(separator: "|").map(String.init)
            (sopClassUID, transferSyntax) = (parts[0], IsiXDCMTKTransferSyntax(uid: parts[1]))
        }
    }
    func writeCopy(toPath path: String, transferSyntax: String, quality: Int32, notSaved: inout NSString?) -> Bool {
        if full { notSaved = "No space left on device"; return false }
        if damaged || self.transferSyntax.uid == video { return false }
        copied = try? IsiXDCMTKStoreFile(path: sopClassUID! + "|" + transferSyntax)
        return true
    }
}
let video = "1.2.840.10008.1.2.4.102"
struct Stored { var accepted = true; let status = 0; let statusText = "Success"; var condition: NSError? = nil }
final class IsiXDCMTKAssociation {
    /// The syntaxes accepted for every class, one context each: 1, 3…
    let accepted: [String]
    var sent: [String] = []
    /// The connection is lost at the first C-STORE.
    var breaks = false
    init(_ accepted: [String]) { self.accepted = accepted }
    func nextMessageID() -> UInt16 { 1 }
    func acceptedPresentationContext(forAbstractSyntax: String, transferSyntax: String?) -> UInt8 {
        let order = [transferSyntax ?? "", "1.2.840.10008.1.2.1", "1.2.840.10008.1.2.2", "1.2.840.10008.1.2", accepted.first ?? ""]
        return order.lazy.compactMap { self.accepted.firstIndex(of: $0) }.first.map { UInt8(2 * $0 + 1) } ?? 0
    }
    func acceptedTransferSyntax(ofPresentationContext identifier: UInt8) -> String? { accepted[Int(identifier) / 2] }
    func store(_ file: IsiXDCMTKStoreFile, presentationContext: UInt8, messageID: UInt16) -> Stored {
        // DCMTK refuses a dataset its context cannot carry with the condition of a write that failed.
        let context = IsiXDCMTKTransferSyntax(uid: accepted[Int(presentationContext) / 2])
        if breaks || !(file.transferSyntax.uid == context.uid || (file.transferSyntax.usesNativeFormat && context.usesNativeFormat)) {
            return Stored(accepted: false, condition: NSError(domain: "DIMSE_SENDFAILED", code: 0x20e))
        }
        sent.append("\(file.sopClassUID!) in \(file.transferSyntax.uid) on \(accepted[Int(presentationContext) / 2])")
        return Stored()
    }
}

let ct = "1.2.840.10008.5.1.4.1.1.2", mask = "1.2.840.10008.5.1.4.1.1.66.7", rle = "1.2.840.10008.1.2.5"
let explicit = "1.2.840.10008.1.2.1"
var wrong: [String] = []
for setting in [2, 3, 4, 6, 7, 8, 14, 15, 16] {
    let network = StoreSendSyntax.network(forSetting: setting), lossy = network.transferSyntax
    func send(to accepted: [String], _ paths: [String]) throws -> (IsiXDCMTKAssociation, StoreReport) {
        let node = IsiXDCMTKAssociation(accepted), report = StoreReport()
        let sender = StoreFileSender(association: node, report: report, network: network, temporaryFiles: StoreTemporaryFiles())
        for path in paths { _ = sender.send(path) }
        return (node, report)
    }
    let (both, _) = try send(to: [lossy, explicit], ["\(mask)|\(rle)", "\(mask)|\(explicit)", "\(ct)|\(rle)", "\(mask)|\(lossy)"])
    if both.sent != ["\(mask) in \(explicit) on \(explicit)", "\(mask) in \(explicit) on \(explicit)",
                     "\(ct) in \(lossy) on \(lossy)", "\(mask) in \(lossy) on \(lossy)"] { wrong.append("setting \(setting): sent \(both.sent)") }
    let (only, report) = try send(to: [lossy], ["\(mask)|\(rle)", "\(mask)|\(explicit)", "\(ct)|\(rle)"])
    if only.sent != ["\(ct) in \(lossy) on \(lossy)"] || report.failedCount != 2 || !report.lastFailureIsFileLevel
        || !report.detail(limit: 5).contains("not sent, because the node takes \(mask) (SEG) only in \(lossy)")
        || !report.summary.contains("2 the node accepted no presentation context") {
        wrong.append("setting \(setting), only lossy: sent \(only.sent), \(report.detail(limit: 5))")
    }
}

// The temporary folder is asked for only when a file is converted, and one
// that cannot be made costs only the files that needed it.
do {
    let node = IsiXDCMTKAssociation([explicit]), report = StoreReport(), files = StoreTemporaryFiles()
    files.gone = true
    let sender = StoreFileSender(association: node, report: report, network: StoreSendSyntax.network(forSetting: 0), temporaryFiles: files)
    let errors = ["\(ct)|\(explicit)", "\(ct)|\(rle)", "\(ct)|1.2.840.10008.1.2"].map { sender.send($0) }
    if files.asked != 1 { wrong.append("a send with one file to convert asked for \(files.asked) copies") }
    if errors.map({ $0 == nil }) != [true, false, true] || node.sent.count != 2 || report.failedPaths != ["\(ct)|\(rle)"] || !report.lastFailureIsFileLevel
        || !report.detail(limit: 5).contains("the converted copy could not be written to a temporary folder — No space left on device.")
        || !report.summary.contains("1 the converted copy could not be written")
        || report.filesToTryAgain(of: ["\(ct)|\(explicit)", "\(ct)|\(rle)"]) != ["\(ct)|\(rle)"] {
        wrong.append("no temporary folder: sent \(node.sent), \(report.detail(limit: 5))")
    }
}

// What cannot be converted is that file's failure, not the association's.
func batch(_ paths: [String], to accepted: [String], setting: Int = 0, breaks: Bool = false) -> (sent: [String], report: StoreReport) {
    let node = IsiXDCMTKAssociation(accepted), report = StoreReport()
    node.breaks = breaks
    let sender = StoreFileSender(association: node, report: report, network: StoreSendSyntax.network(forSetting: setting),
                                 temporaryFiles: StoreTemporaryFiles())
    for path in paths where sender.send(path) != nil && !report.lastFailureIsFileLevel { break }
    return (node.sent, report)
}
let j2k = "1.2.840.10008.1.2.4.90", good = "\(ct)|\(explicit)", wentOut = "\(ct) in \(explicit) on \(explicit)"
for bad in ["\(ct)|\(video)", "\(ct)|\(j2k)|damaged"] {
    // Uncompressed contexts only, and a compressed one the file is not in either.
    for (setting, accepted) in [(0, [explicit]), (10, [rle, explicit])] {
        let (sent, report) = batch([good, bad, good], to: accepted, setting: setting)
        let name = (bad as NSString).lastPathComponent, syntax = bad.split(separator: "|")[1]
        if sent.count != 2 || report.failedPaths != [bad] || !report.filesToTryAgain(of: [good, bad]).isEmpty
            || !report.detail(limit: 5).contains("\(name): not sent, because it is in \(syntax) and could not be converted to a transfer syntax the node accepts.")
            || !report.summary.contains("1 could not be converted for the node") {
            wrong.append("\(bad) to \(accepted): sent \(sent), \(report.detail(limit: 5))")
        }
    }
}
// A node that takes the video as it is gets it so; an image that could not be
// compressed still goes on the uncompressed context.
let whole = batch([good, "\(ct)|\(video)", good], to: [explicit, video])
if whole.sent != [wentOut, "\(ct) in \(video) on \(video)", wentOut] { wrong.append("the video to a node that takes it: \(whole.sent)") }
let uncompressed = batch(["\(ct)|\(explicit)|damaged"], to: [j2k, explicit], setting: 1)
if uncompressed.sent != [wentOut] { wrong.append("an image that cannot be compressed: \(uncompressed.report.detail(limit: 5))") }
// A copy the disk had no room for is another matter than one no codec makes:
// said as such and tried again; one of an uncompressed file is not missed.
let noRoom = batch([good, "\(ct)|\(rle)|full", good], to: [explicit])
if noRoom.sent != [wentOut, wentOut] || noRoom.report.filesToTryAgain(of: [good, "\(ct)|\(rle)|full"]) != ["\(ct)|\(rle)|full"]
    || !noRoom.report.detail(limit: 5).contains("the converted copy could not be written to a temporary folder — No space left on device.") {
    wrong.append("a full disk: sent \(noRoom.sent), \(noRoom.report.detail(limit: 5))")
}
let notMissed = batch(["\(ct)|\(explicit)|full"], to: [j2k, explicit], setting: 1)
if notMissed.sent != [wentOut] { wrong.append("a full disk, uncompressed: \(notMissed.report.detail(limit: 5))") }
// What a new try leaves out is told of apart: the file no codec converts, not
// the one the disk had no room for. Nothing is, when all that failed goes again.
let damaged = "\(ct)|\(j2k)|damaged"
let mixed = batch([good, damaged, "\(ct)|\(rle)|full"], to: [explicit]).report
if mixed.settled()?.failedPaths != [damaged] || mixed.settled()?.sentCount != 1 || mixed.failedCount != 2 || noRoom.report.settled() != nil {
    wrong.append("what a new try leaves out: \(mixed.settled()?.detail(limit: 5) ?? "nothing"), \(noRoom.report.settled()?.summary ?? "nothing")")
}
// A lost connection still ends the send, and its files are tried again.
let lost = batch([good, "\(ct)|1.2.840.10008.1.2"], to: [explicit], breaks: true)
if lost.report.failedPaths != [good] || lost.report.lastFailureIsFileLevel
    || lost.report.filesToTryAgain(of: [good, "next"]) != [good, "next"] { wrong.append("a lost connection: \(lost.report.detail(limit: 5))") }
for line in wrong { print("WRONG " + line) }
'''

# --- the report, compiled and run --------------------------------------------
results = {}
swiftc = subprocess.run(['xcrun', '--sdk', 'macosx', '-f', 'swiftc'], capture_output=True, text=True)
if swiftc.returncode != 0:
    failures.append('no swiftc here: %s' % (swiftc.stderr or '').strip())
else:
    with tempfile.TemporaryDirectory(prefix='horos-store-report-') as directory:
        # Top-level statements are only allowed in a file called main.swift.
        (Path(directory) / 'main.swift').write_text(DRIVER)
        binary = Path(directory) / 'report'
        built = subprocess.run(['xcrun', '--sdk', 'macosx', 'swiftc', '-o', str(binary),
                                str(report), str(Path(directory) / 'main.swift')],
                               capture_output=True, text=True)
        if built.returncode != 0:
            failures.append('the report does not compile:\n%s' % built.stderr[-1500:])
        else:
            run = subprocess.run([str(binary)], capture_output=True, text=True)
            if run.returncode != 0:
                failures.append('the report driver failed: %s' % run.stderr[-800:])
            for line in run.stdout.splitlines():
                key, _, value = line.partition('\t')
                results[key] = value
            # Read in another language, with the catalogs next to the tool as
            # the app's are in its bundle: the alert's detail in Portuguese,
            # the log's in English.
            (Path(directory) / 'en.lproj').mkdir()
            (Path(directory) / 'en.lproj/Localizable.strings').write_text('\n', encoding='utf-8')
            (Path(directory) / 'pt-BR.lproj').mkdir()
            (Path(directory) / 'pt-BR.lproj/Localizable.strings').write_text(''.join('"%s" = "%s";\n' % pair for pair in (
                ('%ld of %ld sent; %ld failed — %@.', 'Enviados: %ld de %ld; com falha: %ld — %@.'),
                ('%ld the node refused the C-STORE', 'C-STORE recusado pelo nó: %ld'),
                ('%@: the node answered the C-STORE with %@.', '%@: o nó respondeu ao C-STORE com %@.'),
            )), encoding='utf-8')
            translated = subprocess.run([str(binary), '-AppleLanguages', '(pt-BR)'], capture_output=True, text=True)
            if translated.returncode != 0:
                failures.append('the report driver failed in another language: %s' % translated.stderr[-800:])
            for line in translated.stdout.splitlines():
                key, _, value = line.partition('\t')
                results['pt-BR ' + key] = value

    with tempfile.TemporaryDirectory(prefix='horos-store-sender-') as directory:
        # The rules of the send are compiled beside the sender instead of as their module.
        sender = Path(directory) / 'DCMTKStoreSCU+File.swift'
        sender.write_text((root / 'Horos/Sources/DCMTKStoreSCU+File.swift').read_text().replace('import IsiXDICOMNetwork\n', ''))
        (Path(directory) / 'main.swift').write_text(SENDER_DRIVER)
        built = subprocess.run(['xcrun', '--sdk', 'macosx', 'swiftc', '-swift-version', '5', '-o', str(Path(directory) / 'sender'), str(report),
                                str(root / 'Modules/IsiXDICOMNetwork/Sources/StoreRules.swift'), str(sender),
                                str(Path(directory) / 'main.swift')], capture_output=True, text=True)
        if built.returncode != 0:
            failures.append('the sender does not compile:\n%s' % built.stderr[-2500:])
        else:
            run = subprocess.run([str(Path(directory) / 'sender')], capture_output=True, text=True)
            wrong = [line for line in run.stdout.splitlines() if line.startswith('WRONG ')]
            if run.returncode != 0 or wrong:
                failures.append('the send of each file: %s' % ('; '.join(wrong) or run.stderr[-800:]))

if results:
    expected = {
        # All three leave the association usable, so the send goes on.
        'afterRejected.fileLevel': 'yes',
        'afterNegotiation.fileLevel': 'yes',
        'afterIdentity.fileLevel': 'yes',
        # A failed transmission does not.
        'transport.fileLevel': 'no',
        'sent': '1', 'failed': '3', 'complete': 'no',
        'failedPaths': '/db/2.dcm,/db/3.dcm,/db/4.dcm',
        'clean.summary': '1 of 1 sent.', 'clean.complete': 'yes',
    }
    for key, value in expected.items():
        if results.get(key) != value:
            failures.append('%s is %r, expected %r' % (key, results.get(key), value))

    summary = results.get('summary', '')
    for fragment in ('1 of 4 sent', '3 failed',
                     'the node refused the C-STORE',
                     'the node accepted no presentation context',
                     'could not be read or names no SOP Instance'):
        if fragment not in summary:
            failures.append('the summary does not count %r: %r' % (fragment, summary))

    detail = results.get('detail', '')
    for fragment in ('2.dcm: the node answered the C-STORE with status 0xa700',
                     '3.dcm: the node accepted no presentation context for '
                     '1.2.840.10008.5.1.4.1.1.6.1 (US) in LittleEndianExplicit',
                     '4.dcm: the file has no SOP Class and SOP Instance UID'):
        if fragment not in detail:
            failures.append('the detail does not say %r: %r' % (fragment, detail))
    if 'C-ECHO' not in detail:
        failures.append('the negotiation failure does not say a C-ECHO proves nothing about it')
    if '/db/' in detail:
        failures.append('the detail prints whole database paths: %r' % detail)
    # Without a catalog of the language the alert says the log's English;
    # with one, each sentence the catalog has in its language.
    if results.get('shown') != detail:
        failures.append('without a catalog the alert of a send does not say the detail: %r' % results.get('shown'))
    shown = results.get('pt-BR shown', '')
    for fragment in ('Enviados: 1 de 4; com falha: 3 — ', 'C-STORE recusado pelo nó: 1',
                     '2.dcm: o nó respondeu ao C-STORE com status 0xa700 (Refused: OutOfResources).'):
        if fragment not in shown:
            failures.append('the alert of a send does not say %r in the language of the user: %r' % (fragment, shown))
    if results.get('pt-BR detail') != detail:
        failures.append('the detail of the log is said in the language of the user: %r' % results.get('pt-BR detail'))
    if 'and 2 more' not in results.get('bounded', ''):
        failures.append('the detail is not bounded: %r' % results.get('bounded'))
    if 'the transmission failed — DUL peer aborted' not in results.get('transport.detail', ''):
        failures.append('a failed transmission is not explained: %r' % results.get('transport.detail'))
    other = results.get('other.detail', '')
    if 'could not be read as DICOM — Invalid stream header' not in other:
        failures.append('an unreadable file is not explained: %r' % other)
    if 'is not a storage SOP class' not in other:
        failures.append('a non-storage SOP class is not explained: %r' % other)

# --- the send -----------------------------------------------------------------
for expected, missing in (
        ('report.recordUnreadable(path:', 'a file that cannot be read is not recorded'),
        ('report.recordWithoutIdentity(path:', 'a file with no SOP Class UID is not recorded'),
        ('report.recordNoPresentationContext(path:', 'a refused negotiation is not recorded'),
        ('report.recordOnlyLossyContext(path:', 'a segmentation the node takes only with loss is not recorded'),
        ('report.recordUnconvertible(path:', 'a file that cannot be converted is not recorded'),
        ('report.recordWithoutCopy(path:', 'a file with no folder for its converted copy is not recorded'),
        ('report.recordRejected(path:', 'a C-STORE the node refused is not recorded'),
        ('report.recordTransportFailure(path:', 'a failed transmission is not recorded'),
        ('report.recordSent(path:', 'a successful store is not recorded')):
    if expected not in scu:
        failures.append(missing)

# One file the node will not take no longer ends the send.
at = scu.find('condition = sender.send(path)')
if at < 0:
    failures.append('the send loop is gone')
else:
    loop = scu[at - 400:at + 1600]
    if re.search(r'if condition != nil \{\s*break', loop):
        failures.append('the send still stops at the first failure of any kind')
    if 'lastFailureIsFileLevel' not in loop:
        failures.append('the send does not ask whether the failure was about the file')
    if 'associationLost' not in loop:
        failures.append('the send does not stop when the association is gone')

# And the user is told what happened, not where to go looking.
# Look at the code rather than the prose: a comment quotes the old sentence,
# and an older version of the line is commented out below it.
code = '\n'.join(re.sub(r'//.*$', '', line) for line in scu.splitlines())
if re.search(r'reason:\s*"Unsuccessful Store Encountered', code):
    failures.append('the failure still tells the user to open Console.app')
if not re.search(r'recorded = StoreSendFailure\(category: \.store, reason: report\.localizedDetail\(limit: 5\)[,)]', code):
    failures.append('the exception the user sees does not carry the per-file detail')
if 'NSException(name: NSExceptionName(failure.category.rawValue), reason: failure.reason' not in code:
    failures.append('the send no longer raises its failure to the caller')

for failure in failures:
    print('FAIL: %s' % failure)
if failures:
    sys.exit(1)
print('ok: each file that does not arrive is named with which of the three things happened, '
      'and only a failed transmission stops the send')
