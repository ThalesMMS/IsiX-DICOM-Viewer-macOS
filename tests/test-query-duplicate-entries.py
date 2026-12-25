#!/usr/bin/env python3
"""A response a node sends twice is one entry of the search, at every level.

With QRRemoveDuplicateEntries on, each response of a C-FIND was compared with
all the earlier ones: seconds of CPU for a series of thousands of images. At the
IMAGE level the comparison also asked for the same date, which the listings of a
retrieve do not request, so an instance the node repeated stayed repeated.

The nodes of the four levels are compiled as they are, over the children section
of DCMTKQueryNode.swift and its C-FIND; the rest of that class, the DCMTK
dataset and the association are stand-ins. The former comparisons are kept in the driver: the one of the images
to show what it let through, those of the series and the studies to be equalled.

The studies are listed up to a limit. A node that has more is asked to stop
there, once, its search went through and nothing is said of the C-CANCEL it
answers; the root node knows its list is cut, and logs it once. One that has as
many as the limit, or fewer, is let finish.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'tests'))
from isix_modules import module_flags  # noqa: E402

SOURCES = ROOT / 'Horos/Sources'
NODE = (SOURCES / 'DCMTKQueryNode.swift').read_text(encoding='utf-8')


def between(start, end):
    at = NODE.index(start)
    return NODE[at:NODE.index(end, at)]


CHILDREN = (between('    /// nil until a search ran', '    // MARK: Operation state')
            + between('    @objc func children() -> [Any]! {', '    /// A response of a search of this node, as a child'))

NETWORK = (SOURCES / 'DCMTKQueryNode+Network.swift').read_text(encoding='utf-8')
FIND = '    private func findSCU(on association: IsiXDCMTKAssociation, identifier: IsiXDCMTKDataset)'
FIND = NETWORK[NETWORK.index(FIND):NETWORK.index('\n    }\n', NETWORK.index(FIND)) + 7].replace('private func', 'func', 1)

STUBS = r'''
import Foundation
import IsiXDICOMNetwork
import IsiXDICOMFile
import IsiXPreferences

struct PreferencesSource: Sendable {
    static let process = PreferencesSource()
    let preferences: any PreferenceStore = MemoryPreferences()
}
struct ComparativePatientIdentity: Sendable {}
enum DicomFile { static func patientUID(_ patient: NSDictionary) -> String! { nil } }
enum DicomStudy { static func displayedModalities(forSeries modalities: NSArray?) -> String! { nil } }

/// A response: its values, by tag.
final class IsiXDCMTKDataset: NSObject {
    let values: [DICOMTag: String]
    init(_ values: [DICOMTag: String]) { self.values = values }
    func characterSetEncodings() -> (characterSet: String?, encodings: [UInt]) { (nil, []) }
    func latin1Value(_ tag: DICOMTag) -> String? { values[tag] }
    func text(_ tag: DICOMTag, encodings: [UInt], replaceBadCharacters: Bool = true) -> String? { values[tag] }
    func comparativePatientIdentity(encodings: [UInt], birthDate: Date?) -> ComparativePatientIdentity? { nil }
    func utf8Value(_ tag: DICOMTag) -> String? { values[tag] }
    func rawValue(forTag tag: UInt32) -> Data? { values[DICOMTag(rawValue: tag)].map { Data($0.utf8) } }
    func printToStandardOutput() {}
}

/// A node that has `studies`, and ends a search it is asked to stop with `cancelStatus`.
final class IsiXDCMTKAssociation {
    struct Result {
        let status: UInt16
        var condition: (any Error)? { nil }
        var conditionGood: Bool { true }
        var statusText: String { "status" }
        var statusDetail: String? { nil }
    }
    let studies: [IsiXDCMTKDataset], cancelStatus: UInt16
    var cancels = 0
    init(_ studies: [IsiXDCMTKDataset], cancelStatus: UInt16) { (self.studies, self.cancelStatus) = (studies, cancelStatus) }
    func find(withIdentifier identifier: IsiXDCMTKDataset, response: (IsiXDCMTKDataset) -> Bool) -> Result {
        for study in studies where !response(study) {
            cancels += 1
            return Result(status: cancelStatus)
        }
        return Result(status: 0)
    }
}
struct Notices { func notify(title: String, description: String, name: String) { DCMTKQueryNode.notices.append(title) } }

@objc(DCMTKQueryNode) @usableFromInline class DCMTKQueryNode: NSObject, @unchecked Sendable {
    var uidValue: String?, descriptionValue: String?, nameValue: String?, patientIDValue: String?, referringPhysicianValue: String?
    var performingPhysicianValue: String?, institutionNameValue: String?, commentsValue: String?, interpretationStatusIDValue: String?
    var accessionNumberValue: String?, modalityValue: String?, specificCharacterSet: String?
    var dateValue: DICOMCalendarDate?, birthdateValue: DICOMCalendarDate?, timeValue: DICOMCalendarDate?, numberImagesValue: NSNumber?
    var extraParametersStorage: NSDictionary?
    let _hostname: String?, _port: Int32
    var lastQuerySucceededValue = false, lastQueryNotImplementedValue = false, lastQueryStatus: UInt16?
    var listsForRetrieve = false, showErrorMessageValue = true, _abortAssociation = false, calledAETitle: String? = "PEER"
    static var notices: [String] = []
    static let applicationNotices = Notices()
    static func postNotice(_ title: String, _ text: String) { notices.append(title) }
    func keepQuietly(_ response: String) -> Bool { false }

    required init(dataset: IsiXDCMTKDataset?, callingAET: String?, calledAET: String?, hostname: String?, port: Int32,
                  transferSyntax: Int32, compression: Float, extraParameters: [AnyHashable: Any]?) {
        (_hostname, _port, extraParametersStorage) = (hostname, port, extraParameters as NSDictionary?)
    }
    func child<Node: DCMTKQueryNode>(_ type: Node.Type, from response: IsiXDCMTKDataset) -> Node {
        type.init(dataset: response, callingAET: nil, calledAET: nil, hostname: _hostname, port: _port, transferSyntax: 0, compression: 0,
                  extraParameters: extraParametersStorage as? [AnyHashable: Any])
    }
    static func displayed(_ value: String?) -> String? { value }
    @objc func comment() -> String! { "" }
    @objc func stateText() -> NSNumber! { nil }
    @objc func uid() -> String! { uidValue ?? "" }
    @objc func name() -> String! { nameValue }
    @objc func accessionNumber() -> String! { accessionNumberValue }
    @objc func date() -> DICOMCalendarDate! { dateValue }
    @objc func time() -> DICOMCalendarDate! { timeValue }
    @objc func modality() -> String! { modalityValue }
    @objc func numberImages() -> NSNumber! { numberImagesValue }
    func addChild(_ response: IsiXDCMTKDataset?) {}
    func queryPrototype() -> DICOMQueryIdentifier? { nil }
    func moveIdentifier() -> DICOMQueryIdentifier? { nil }

CHILDREN
FIND
}
'''

MAIN = r'''
import Foundation
import IsiXDICOMNetwork
import IsiXPreferences

var failures = 0
func check(_ condition: Bool, _ what: String) {
    print("\(condition ? "ok  " : "FAIL") \(what)")
    if !condition { failures += 1 }
}
let preferences = PreferencesSource.process.preferences
func leaveOutRepeated(_ on: Bool) { preferences.set(on, for: NetworkPreferences.qrRemoveDuplicateEntries) }
func node<Node: DCMTKQueryNode>(_ type: Node.Type, _ values: [DICOMTag: String] = [:]) -> Node {
    type.init(dataset: IsiXDCMTKDataset(values), callingAET: nil, calledAET: nil, hostname: "peer", port: 104, transferSyntax: 0,
              compression: 0, extraParameters: [:])
}
/// As a listing of a retrieve is answered: no date.
func image(_ uid: String?, series: String?) -> IsiXDCMTKDataset {
    var values: [DICOMTag: String] = [.queryRetrieveLevel: "IMAGE", .studyInstanceUID: "1.2"]
    values[.sopInstanceUID] = uid
    values[.seriesInstanceUID] = series
    return IsiXDCMTKDataset(values)
}
func count(_ responses: [IsiXDCMTKDataset], in parent: DCMTKQueryNode) -> Int {
    responses.forEach(parent.addChild)
    return parent.children()?.count ?? 0
}

// The images.
let twice = [image("1.2.3.1", series: "1.2.3"), image("1.2.3.1", series: "1.2.3")]
let kinds: [DCMTKQueryNode.Type] = [DCMTKStudyQueryNode.self, DCMTKSeriesQueryNode.self]
for kind in kinds {
    leaveOutRepeated(true)
    check(count(twice, in: node(kind)) == 1, "\(kind): an image sent twice is one, without a date")
    check(count([image("1.2.3.1", series: "1.2.3"), image("1.2.3.2", series: "1.2.3"), image("1.2.3.1", series: "1.2.4")], in: node(kind)) == 3,
          "\(kind): others of the series, or of another, are all kept")
    check(count([image(nil, series: "1.2.3"), image(nil, series: "1.2.3"), image("1.2.3.1", series: nil), image("1.2.3.1", series: nil)], in: node(kind)) == 4,
          "\(kind): an image without an identifier is taken for no other")
    leaveOutRepeated(false)
    check(count(twice, in: node(kind)) == 2, "\(kind): with the preference off, it is two")
}
/// The former comparison of two images.
func formerlySame(_ first: DCMTKImageQueryNode, _ second: DCMTKImageQueryNode) -> Bool {
    func same(_ a: String?, _ b: String?) -> Bool { a != nil && a == b }
    guard let date = first.date(), let other = second.date() else { return false }
    return same(first.seriesInstanceUID(), second.seriesInstanceUID()) && same(first.uid(), second.uid()) && date.isEqual(to: other as Date)
}
let former = twice.map { DCMTKImageQueryNode(dataset: $0, callingAET: nil, calledAET: nil, hostname: nil, port: 0, transferSyntax: 0, compression: 0, extraParameters: nil) }
check(!formerlySame(former[0], former[1]), "the former comparison took them for two")

// What the list held before counts, and what left it does not.
leaveOutRepeated(false)
let changing = node(DCMTKStudyQueryNode.self)
changing.addChild(twice[0])
leaveOutRepeated(true)
check(count([twice[1]], in: changing) == 1, "an image listed before the preference was on is known")
check(changing.drainChildren().count == 1 && count(twice, in: changing) == 1, "drained, it is taken again")
let kept = changing.children()
changing.purgeChildren()
check(count(twice, in: changing) == 1, "purged, it is taken again")
changing.setChildren([])
check(count(twice, in: changing) == 1, "replaced, it is taken again")
changing.setChildren(kept)
check(count(twice, in: changing) == 1, "put back, it is known")
changing.purgeChildren()
changing.appendChildren(kept ?? [])
check(count(twice, in: changing) == 1, "appended, it is known")

// The series and the studies: every combination of present, other and absent
// values, against the former comparison with each earlier entry.
func combinations(_ fields: [(DICOMTag, [String?])], _ fixed: [DICOMTag: String]) -> [IsiXDCMTKDataset] {
    fields.reduce([fixed]) { made, field in
        made.flatMap { values in field.1.map { value in var values = values; values[field.0] = value; return values } }
    }.map(IsiXDCMTKDataset.init)
}
func same(_ first: String?, _ second: String?) -> Bool {
    guard let first, let second else { return false }
    return (first as NSString).isEqual(to: second)
}
func formerCount<Node: DCMTKQueryNode>(_ responses: [IsiXDCMTKDataset], _ type: Node.Type, in parent: DCMTKQueryNode, _ same: (Node, Node) -> Bool) -> Int {
    var kept: [Node] = []
    for response in responses {
        let made = parent.child(type, from: response)
        if !kept.contains(where: { same($0, made) }) { kept.append(made) }
    }
    return kept.count
}
let series = combinations([(.studyInstanceUID, [nil, "1.2", "1.3"]), (.seriesInstanceUID, [nil, "1.2.3", "1.2.4"]), (.seriesDate, [nil, "20260101"])],
                          [.queryRetrieveLevel: "SERIES"])
let studies = combinations([(.studyInstanceUID, [nil, "1.2", "1.3"]), (.patientName, [nil, "A^B", "a^b", "J\u{E9}", "Je\u{301}"]), (.accessionNumber, [nil, "7", ""]),
                            (.numberOfStudyRelatedInstances, [nil, "0", "12"]), (.studyDate, [nil, "20260101", "20260102"]), (.studyTime, [nil, "101500"])], [:])
let study = node(DCMTKStudyQueryNode.self, [.studyInstanceUID: "1.2"])
// The series of a study without a UID are told of the study's.
study.extraParametersStorage = ["StudyInstanceUID": "1.2"]
let expectedSeries = formerCount(series + series, DCMTKSeriesQueryNode.self, in: study) { same($0.studyInstanceUID(), $1.studyInstanceUID()) && same($0.uid(), $1.uid()) }
check(count(series + series, in: study) == expectedSeries && expectedSeries < series.count, "the series are told apart as before: \(expectedSeries) of \(2 * series.count)")
preferences.set(0, for: NetworkPreferences.maximumNumberOfCFindObjects)
let root = node(DCMTKRootQueryNode.self)
let expectedStudies = formerCount(studies + studies, DCMTKStudyQueryNode.self, in: root) {
    guard let date = $0.date(), let other = $1.date() else { return false }
    return same($0.studyInstanceUID(), $1.studyInstanceUID()) && same($0.name(), $1.name()) && same($0.accessionNumber(), $1.accessionNumber())
        && ($0.numberImages()?.int32Value ?? 0) == ($1.numberImages()?.int32Value ?? 0) && date.isEqual(to: other as Date)
}
check(count(studies + studies, in: root) == expectedStudies && expectedStudies < 2 * studies.count, "the studies are told apart as before: \(expectedStudies) of \(2 * studies.count)")

// More studies than the list takes.
leaveOutRepeated(false)
let many = (1...9).map { IsiXDCMTKDataset([.studyInstanceUID: "1.2.\($0)"]) }
preferences.set(5, for: NetworkPreferences.maximumNumberOfCFindObjects)
func search(_ studies: ArraySlice<IsiXDCMTKDataset>, cancelStatus: UInt16) -> (cancels: Int, result: String) {
    root.purgeChildren()
    DCMTKQueryNode.notices = []
    let association = IsiXDCMTKAssociation(Array(studies), cancelStatus: cancelStatus)
    let failure = root.findSCU(on: association, identifier: IsiXDCMTKDataset([:]))
    return (association.cancels, "\(root.children()?.count ?? 0) \(root.cutAt.map(String.init) ?? "whole") "
            + "\(root.lastQuerySucceededValue && failure == nil ? "went through" : "failed") \(DCMTKQueryNode.notices)")
}
for status: UInt16 in [0xfe00, 0x0000] {
    let cut = search(many[...], cancelStatus: status)
    check(cut == (1, "5 5 went through []"), "nine studies, five listed: \(cut)")
}
let exact = search(many[..<5], cancelStatus: 0xfe00), fewer = search(many[..<3], cancelStatus: 0xfe00)
check(exact == (0, "5 whole went through []") && fewer == (0, "3 whole went through []"), "as many as the limit, and fewer: \(exact), \(fewer)")
let failed = search(many[...], cancelStatus: 0xa700)
check(failed.result == "5 5 failed [\"Query Failed (2)\"]", "a node that fails is still said: \(failed)")
root.purgeChildren()
FileHandle.standardError.write(Data("ONE LIST\n".utf8))
many.forEach(root.addChild)
check(root.cutAt == 5 && root.children()?.count == 5, "matches that arrive late are let go")

// A series of 4000 images.
let long = (0..<4000).map { image("1.2.840.113619.2.55.3.604688119.971.1234567890.267.\($0)", series: "1.2.840.113619.2.55.3.604688119.971.1234567890.266") }
func time(_ on: Bool) -> Double {
    leaveOutRepeated(on)
    return (0..<3).map { _ in
        let parent = node(DCMTKStudyQueryNode.self), start = ContinuousClock.now
        long.forEach(parent.addChild)
        return (ContinuousClock.now - start) / .milliseconds(1)
    }.min()!
}
let off = time(false), on = time(true)
check(on - off < 200, String(format: "4000 images take %.0f ms more than with the preference off (%.0f ms)", on - off, off))
exit(failures == 0 ? 0 : 1)
'''

with tempfile.TemporaryDirectory(prefix='horos-query-duplicates-') as directory:
    work = Path(directory)
    (work / 'stubs.swift').write_text(STUBS.replace('CHILDREN\n', CHILDREN).replace('FIND\n', FIND))
    (work / 'main.swift').write_text(MAIN)
    flags = []
    for module in ('IsiXDICOMNetwork', 'IsiXDICOMFile', 'IsiXPreferences'):
        flags += [flag for flag in module_flags(module, work / 'modules') if flag not in flags]
    nodes = [str(SOURCES / ('DCMTK%sQueryNode.swift' % level)) for level in ('Root', 'Study', 'Series', 'Image')]
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-O', '-module-name', 'Horos', *flags, *nodes, str(work / 'stubs.swift'),
                    str(work / 'main.swift'), '-o', str(work / 'probe')], check=True)
    run = subprocess.run([str(work / 'probe')], stderr=subprocess.PIPE, text=True, check=False, timeout=120)
    lines = run.stderr.rpartition('ONE LIST')[2].count('maximumNumberOfCFindObjects reached')
    if run.returncode or lines != 1:
        sys.exit('FAIL: exit %d, and a list cut once is logged %d times' % (run.returncode, lines) + '\n' + run.stderr[-1500:])
print('PASS: a response sent twice is one entry, told by its identifiers, and a long series is listed without comparing each with all')
