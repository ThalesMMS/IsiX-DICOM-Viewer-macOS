#!/usr/bin/env python3
"""The app's own SR has the names of the exam's file, whatever character set they are in.

The app keeps the ROIs, the report, the annotations and the windows state of a
study in structured reports filed in the study itself. SRAnnotation copies the
patient's name, the referring physician and the study description from the file
of an image, and DCMTK checked them on the way: it refuses a character outside
ASCII when no character set is declared (or ISO_IR 6 is), and the byte 5C, a
separator of values to it, which is the second byte of common characters in
ISO 2022 IR 87 and in GB18030. The refused field stayed empty, without a word:
the report was read as of a patient "No name" and filed as another study.

-[SRAnnotation writeToFileAtPath:] is compiled here as it is written, in a class
with the stored values it reads, with the DCMTK adapter of the reports and the
modules it uses, against the DCMTK of the Debug build (exit 2 without it). The
files it copies from, and the reports it writes, are read back through DCMTK, and
as DicomFile reads them (IsiXDICOMFile's encodings, decoding and patient
identifier):

- the bytes of the three texts are those of the file, in Latin-1 without a
  character set or with ISO_IR 6, in ISO 2022 IR 87, in GB18030, in a term
  DCMTK does not know, and as Windows-1251 when the preference says so;
- the name read and the patient identifier are those of the file;
- a file that declares no character set, or ASCII, and has other characters gives
  a report that declares the one it is read in; one in ASCII alone declares none;
- the patient's ID, the Study ID and the accession number are those of the file too,
  with an accent under ISO_IR 100, without a character set and in UTF-8, and in
  Japanese; the report has the patient identifier of the exam;
- a report written again, also over one declared in UTF-8, has the same;
- the patient is the study's when the file is of another, as after a unification
  or a merge of the index alone: another name, ID or date of birth, or no date,
  also in a report written before; the name is in the character set of the file,
  or the report in UTF-8. Of the same patient, the name stays the file's;
- the study's own texts, taken when the file is of another study, are in the
  character set the report declares, in the term that has them; when none has,
  the report is in UTF-8, with the texts of the file converted;
- a value DCMTK refuses is logged by the name of its field, without the value;
- an annotations SR says the time zone its date is in, and DicomFile reads it as
  the same instant in another one, and as a local date without the attribute;
- ROIs and a report written over with another content are another instance of
  their series, which names the first version and the one before it; written
  over with the same content, of an odd length too, they are the same instance,
  and so is a windows state.

`<git revision>` as an optional argument takes SRAnnotation and the adapters from
that revision, the negative control.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import isix_modules  # noqa: E402
from dcmtk_build import ROOT, dcmtk_flags  # noqa: E402

revision = sys.argv[1] if len(sys.argv) > 1 else None
SOURCES = 'Horos/Sources/'
ADAPTERS = SOURCES + 'Adapters/DCMTK/'
flags = dcmtk_flags('dcmnet', 'dcmsr', 'dcmimage', 'dcmimgle')


def read(path):
    if revision:
        return subprocess.check_output(['git', '-C', str(ROOT), 'show', f'{revision}:{path}']).decode('utf-8')
    return (ROOT / path).read_text(encoding='utf-8')


def cut(text, start, end):
    at = text.index(start)
    return text[at:text.index(end, at) + len(end)]


annotation = read(SOURCES + 'SRAnnotation.swift')
writer = cut(annotation, '    func writeToFile(atPath path: String!) -> Bool {', '\n    }\n') + cut(
    annotation, '    final func reuseOrCreateDocument(', '\n    }\n')
if 'func lineage(ofFileAtPath' in annotation:
    writer += cut(annotation, '    @nonobjc static func lineage(ofFileAtPath', '\n    }\n').replace('@nonobjc ', '')
else:
    writer += '    static func lineage(ofFileAtPath path: String) -> (instance: String, replaced: [String])? { nil }\n'
reading = read(SOURCES + 'DicomFile+DICOMReading.swift')
own_date = '    private final func ownReportDate(dataset: IsiXDCMTKItem) -> Date? {'
reading = cut(reading, 'enum DicomFileTag {', '\n}\n') + 'final class Reader {\n' + (
    cut(reading, own_date, '\n    }\n').replace('private ', '') if own_date in reading else own_date.replace('private ', '') + ' nil }\n') + '}\n'
integer = cut(annotation, 'private func intValue(', '\n}\n')

# The files: written, and their texts read, with DCMTK. The reader of the images
# is IsiXDCMTKFile, of which the report asks one thing, the string of a tag:
# the whole adapter brings the codecs of the pixels with it.
FILES = r'''
#import "Bridge.h"
#include <dcmtk/dcmdata/dcfilefo.h>
#include <dcmtk/dcmdata/dcdeftag.h>
#include <dcmtk/dcmdata/dcuid.h>
#include <memory>

@implementation IsiXDCMTKItem { @public DcmItem *_item; }
- (const char *)stringForTag:(uint32_t)tag
{
    const char *value = NULL;
    return _item->findAndGetString(DcmTagKey(tag >> 16, tag & 0xffff), value).good() ? value : NULL;
}
- (IsiXDCMTKItem *)itemAtIndex:(NSInteger)index ofSequence:(uint32_t)tag
{
    DcmItem *found = NULL;
    if (_item->findAndGetSequenceItem(DcmTagKey(tag >> 16, tag & 0xffff), found, (signed long)index).bad()) return nil;
    IsiXDCMTKItem *item = [IsiXDCMTKItem alloc];
    item->_item = found;
    return item;
}
@end
@implementation IsiXDCMTKFile { std::unique_ptr<DcmFileFormat> _file; IsiXDCMTKItem *_dataset; }
- (instancetype)init { if ((self = [super init])) { _file.reset(new DcmFileFormat()); } return self; }
+ (instancetype)fileAtPath:(NSString *)path error:(NSError **)error
{
    IsiXDCMTKFile *file = [self new];
    if (file->_file->loadFile(path.fileSystemRepresentation).bad()) {
        if (error) *error = [NSError errorWithDomain:@"test" code:1 userInfo:nil];
        return nil;
    }
    file->_dataset = [IsiXDCMTKItem alloc];
    file->_dataset->_item = file->_file->getDataset();
    return file;
}
- (IsiXDCMTKItem *)dataset { return _dataset; }
@end

BOOL writeImage(NSString *path, NSString *study, const char *characterSet, NSData *name, NSData *referring, NSData *description,
                NSArray<NSData *> *identifiers)
{
    DcmFileFormat file;
    DcmDataset *d = file.getDataset();
    d->putAndInsertString(DCM_SOPClassUID, UID_CTImageStorage);
    d->putAndInsertString(DCM_SOPInstanceUID, "1.2.826.0.1.3680043.8.498.2973.1");
    d->putAndInsertString(DCM_StudyInstanceUID, study.UTF8String);
    d->putAndInsertString(DCM_PatientID, (const char *)identifiers[0].bytes);
    d->putAndInsertString(DCM_StudyID, (const char *)identifiers[1].bytes);
    d->putAndInsertString(DCM_AccessionNumber, (const char *)identifiers[2].bytes);
    d->putAndInsertString(DCM_PatientBirthDate, "19700102");
    if (characterSet) d->putAndInsertString(DCM_SpecificCharacterSet, characterSet);
    d->putAndInsertString(DCM_PatientName, (const char *)name.bytes);
    d->putAndInsertString(DCM_ReferringPhysicianName, (const char *)referring.bytes);
    d->putAndInsertString(DCM_StudyDescription, (const char *)description.bytes);
    return file.saveFile(path.fileSystemRepresentation, EXS_LittleEndianExplicit).good();
}
'''

BRIDGE = r'''
#import <Foundation/Foundation.h>
#import "IsiXDCMTKError.h"
#import "IsiXDCMTKFile.h"
#import "IsiXDCMTKStructuredReportReader.h"
#ifdef __cplusplus
extern "C"
#endif
BOOL writeImage(NSString * _Nonnull path, NSString * _Nonnull study, const char * _Nullable characterSet, NSData * _Nonnull name,
                NSData * _Nonnull referring, NSData * _Nonnull description, NSArray<NSData *> * _Nonnull identifiers);
'''

REPORT = 'import CoreData\nimport Foundation\nimport IsiXDatabase\nimport IsiXDICOMFile\n' + integer + reading + r'''
enum DicomFile { static func currentImportSettings() -> ImportSettings { ImportSettings() } }
extension NSString {
    // What an earlier revision asked for the table of the module.
    class func encoding(forDICOMCharacterSet term: String?) -> UInt { DICOMCharacterSet.encoding(forDICOMCharacterSet: term) }
}

/// The stored values of SRAnnotation its writer reads.
final class Report {
    var horos_document = IsiXDCMTKStructuredReport()
    var horos_image: NSObject?
    var horos_newSR = true
    var horos_seriesInstanceUID: String?
    var horos_description: String? = "OsiriX ROI SR"
    var horos_seriesNumber: String? = "5002"
    var horos_dataEncapsulated: NSData? = Data("archive".utf8) as NSData
    var horos_contentDate: NSDate?

    var horos_formerContents: NSData?
    var horos_formerConcept: NSString?

    init(at path: String) {
        reuseOrCreateDocument(path)
        horos_document.addRootContainer(withCode: "1", scheme: "99HUG", meaning: "ROI Annotations")
    }

''' + writer + '}\n'

DRIVER = r'''
import Foundation
import IsiXDatabase
import IsiXDICOMFile

setvbuf(stdout, nil, _IONBF, 0)
let folder = CommandLine.arguments[1] + "/"
let studyUID = "1.2.826.0.1.3680043.8.498.2973"
var failures = 0
@MainActor func check(_ condition: Bool, _ what: String) {
    if !condition { print("FAIL: " + what); failures += 1 }
}

struct Texts: Equatable {
    var characterSet: String?
    var name, referring, description: Data?
    var identifiers: [Data?]
    /// The patient's name and identifier, and the other texts, as DicomFile reads them.
    var patient: String, uid: String
    var id, studyID, accession, referringRead, descriptionRead: String?
}
func texts(_ path: String) -> Texts? {
    guard let file = try? IsiXDCMTKFile.file(atPath: path) else { return nil }
    return withExtendedLifetime(file) {
        func bytes(_ tag: UInt32) -> Data? { file.dataset.string(forTag: tag).map { Data(bytes: $0, count: strlen($0)) } }
        let characterSet = bytes(0x0008_0005).map { String(decoding: $0, as: UTF8.self) }
        let encodings = DICOMCharacterSet.encodings(forSpecificCharacterSet: characterSet)
        func read(_ tag: UInt32) -> NSString? {
            file.dataset.string(forTag: tag).map {
                DICOMTextDecoding.decode($0, encodings: encodings) { DICOMCharacterSet.encoding(forDICOMCharacterSet: $0) }
            }
        }
        let name = read(0x0010_0010) ?? "No name"
        let id = read(0x0010_0020) as String?
        let studyID = file.dataset.string(forTag: 0x0020_0010).flatMap { NSString(cString: $0, encoding: String.Encoding.ascii.rawValue) }
        let birthDate = bytes(0x0010_0030).map { String(decoding: $0, as: UTF8.self) }
        return Texts(characterSet: characterSet, name: bytes(0x0010_0010), referring: bytes(0x0008_0090),
                     description: bytes(0x0008_1030),
                     identifiers: [0x0010_0020, 0x0020_0010, 0x0008_0050].map(bytes), patient: name as String,
                     uid: PatientUIDRule.uid(name: name, patientID: id, birthDate: birthDate, settings: ImportSettings()),
                     id: id, studyID: studyID as String?, accession: read(0x0008_0050) as String?,
                     referringRead: read(0x0008_0090) as String?, descriptionRead: read(0x0008_1030) as String?)
    }
}

/// Writes the report of a study whose index has these values, from the image at `path`.
func write(_ report: String, image path: String, patientUID: String, identifiers: [String] = ["SYNTHETIC", "1", "2"],
           referring: String = "Conceição Ávila", description: String = "Crânio sem contraste", name: String = "João da Silva",
           as fill: (Report) -> Void = { _ in }) -> Bool {
    let study: NSDictionary = ["studyInstanceUID": studyUID, "name": name, "patientID": identifiers[0], "patientSex": "O",
                               "id": identifiers[1], "accessionNumber": identifiers[2], "patientUID": patientUID,
                               "referringPhysician": referring, "studyName": description]
    let image: NSDictionary = ["completePath": path, "sopInstanceUID": "1.2.826.0.1.3680043.8.498.2973.1", "frameID": 1,
                               "series": ["study": study, "seriesSOPClassUID": "1.2.840.10008.5.1.4.1.1.2"] as NSDictionary]
    let made = Report(at: report)
    made.horos_image = image
    fill(made)
    return made.writeToFile(atPath: report)
}

func cf(_ encoding: CFStringEncodings) -> String.Encoding {
    String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(encoding.rawValue)))
}
/// The C string DCMTK is given, terminated.
func encoded(_ text: String, _ encoding: String.Encoding) -> Data {
    // Each component returns to ASCII before its delimiter, as DICOM asks.
    text.components(separatedBy: "^").map { $0.data(using: encoding)! }.reduce(into: Data()) { all, part in
        if !all.isEmpty { all.append(0x5e) }
        all.append(part)
    } + [0]
}

let latin1 = String.Encoding.isoLatin1, japanese = String.Encoding.iso2022JP, chinese = cf(.GB_18030_2000), russian = cf(.windowsCyrillic)
let latinTexts = ["João^da Silva", "Conceição^Ávila", "Crânio sem contraste"], plain = ["SYNTHETIC", "1", "2"]
let accented = ["JOÃO1", "É2", "AÇ3"]
let cases: [(what: String, declared: String?, preference: String?, encoding: String.Encoding, texts: [String], identifiers: [String], expected: String?)] = [
    ("Latin-1 without a character set", nil, nil, latin1, latinTexts, plain, "ISO_IR 100"),
    ("Latin-1 under ISO_IR 6", "ISO_IR 6", nil, latin1, latinTexts, plain, "ISO_IR 100"),
    ("an accent in the description alone", nil, nil, latin1, ["DOE^JOHN", "ROE^JANE", "Crânio"], plain, "ISO_IR 100"),
    ("ISO_IR 100", "ISO_IR 100", nil, latin1, latinTexts, plain, "ISO_IR 100"),
    ("Latin-1 under a term with hyphens", "ISO-IR-100", nil, latin1, latinTexts, plain, "ISO-IR-100"),
    ("山本", "\\ISO 2022 IR 87", nil, japanese, ["山本^太郎", "宮崎^花子", "松本 宮"], plain, "\\ISO 2022 IR 87"),
    ("GB18030", "GB18030", nil, chinese, ["誠^明", "誠", "誠"], plain, "GB18030"),
    ("Windows-1251 by the preference", nil, "WINDOWS-1251", russian, ["Иванов^Иван", "Петров", "Грудь"], plain, "WINDOWS-1251"),
    ("ASCII without a character set", nil, nil, latin1, ["DOE^JOHN", "ROE^JANE", "HEAD"], plain, nil),
    ("identifiers under ISO_IR 100", "ISO_IR 100", nil, latin1, latinTexts, accented, "ISO_IR 100"),
    ("identifiers alone without a character set", nil, nil, latin1, ["DOE^JOHN", "ROE^JANE", "HEAD"], accented, "ISO_IR 100"),
    ("identifiers in UTF-8", "ISO_IR 192", nil, .utf8, latinTexts, accented, "ISO_IR 192"),
    ("identifiers in Japanese", "\\ISO 2022 IR 87", nil, japanese, ["山本^太郎", "宮崎^花子", "松本 宮"], ["宮1", "宮2", "宮3"], "\\ISO 2022 IR 87"),
]
for (index, item) in cases.enumerated() {
    UserDefaults.standard.setVolatileDomain(["DefaultCharacterSetWhenAbsent": item.preference ?? ""], forName: UserDefaults.argumentDomain)
    let image = folder + "image\(index).dcm", report = folder + "report\(index).dcm"
    let bytes = item.texts.map { encoded($0, item.encoding) }
    guard writeImage(image, studyUID, item.declared, bytes[0], bytes[1], bytes[2], item.identifiers.map { encoded($0, item.encoding) }),
          let source = texts(image), source.patient == item.texts[0], source.id == item.identifiers[0],
          let studyID = source.studyID, let accession = source.accession else {
        check(false, "\(item.what): the synthetic file is not what it should be")
        continue
    }
    for round in ["", ", written again"] {
        check(write(report, image: image, patientUID: source.uid, identifiers: [item.identifiers[0], studyID, accession]), "\(item.what)\(round): not written")
        guard let written = texts(report) else { check(false, "\(item.what)\(round): not read"); continue }
        check(written.name == source.name && written.referring == source.referring && written.description == source.description,
              "\(item.what)\(round): the bytes of the texts are not those of the file")
        check(written.identifiers == source.identifiers && written.id == source.id && written.studyID == studyID && written.accession == accession,
              "\(item.what)\(round): the identifiers are \([written.id, written.studyID, written.accession]), not those of the file")
        check(written.patient == item.texts[0] && written.uid == source.uid,
              "\(item.what)\(round): read as the patient '\(written.uid)', the exam's being '\(source.uid)'")
        check(written.characterSet == item.expected,
              "\(item.what)\(round): declares \(written.characterSet ?? "nothing"), expected \(item.expected ?? "nothing")")
    }
}
UserDefaults.standard.setVolatileDomain([:], forName: UserDefaults.argumentDomain)

// First without the file, in UTF-8 from the study's own values, then from the file that declares nothing.
let latin = folder + "image0.dcm", again = folder + "again.dcm", uid = texts(latin)?.uid ?? ""
check(write(again, image: folder + "missing.dcm", patientUID: uid) && texts(again)?.characterSet == "ISO_IR 192" &&
      texts(again)?.uid == uid, "without the file, the report has not the study's own values in UTF-8")
check(write(again, image: latin, patientUID: uid) && texts(again)?.characterSet == "ISO_IR 100" && texts(again)?.uid == uid,
      "a report in UTF-8 written again from a Latin-1 file is not the exam's")

// The file is of another study, one merged into this: the texts are the study's own, in what the report declares.
let merged = folder + "merged.dcm", ofMerged = folder + "report-merged.dcm"
check(writeImage(merged, studyUID + ".9", nil, encoded("DOE^JOHN", latin1), encoded("OTHER", latin1), encoded("OTHER", latin1),
                 plain.map { encoded($0, latin1) }) &&
      write(ofMerged, image: merged, patientUID: texts(merged)?.uid ?? ""), "the report of a merged study is not written")
let own = texts(ofMerged)
check(own?.characterSet == "ISO_IR 100" && own?.referring == "Conceição Ávila".data(using: .isoLatin1) &&
      own?.description == "Crânio sem contraste".data(using: .isoLatin1), "a merged study's own texts are lost or in another character set")

// The same with a Japanese file: its second term has the study's own texts, and UTF-8 has those it does not.
let ofJapanese = folder + "merged-japanese.dcm", japaneseTexts = ["山本^太郎", "OTHER", "OTHER"].map { encoded($0, japanese) }
check(writeImage(ofJapanese, studyUID + ".9", "\\ISO 2022 IR 87", japaneseTexts[0], japaneseTexts[1], japaneseTexts[2],
                 plain.map { encoded($0, latin1) }), "the synthetic Japanese file is not written")
let sourceUID = texts(ofJapanese)?.uid ?? ""
for (referring, description, expected) in [("宮崎 花子", "松本 宮", "\\ISO 2022 IR 87"), ("宮崎 花子", "Crânio", "ISO_IR 192")] {
    let path = folder + "report-\(expected.suffix(3)).dcm"
    check(write(path, image: ofJapanese, patientUID: sourceUID, referring: referring, description: description), "not written in \(expected)")
    let written = texts(path)
    check(written?.characterSet == expected && written?.referringRead == referring && written?.descriptionRead == description &&
          written?.patient == "山本^太郎" && written?.uid == sourceUID,
          "a study merged with a Japanese one: \(String(describing: written)), expected in \(expected)")
}

// The study took another patient in the index alone: the file still says the one it was of, and so did the first report.
let unified: [(String, String, String?, String)] = [("SILVA^JOAO CARLOS", "SYNTHETIC", "19700102", "ISO_IR 100"), ("João^da Silva", "OTHER", "19700102", "ISO_IR 100"),
                                                    ("João^da Silva", "SYNTHETIC", "19800101", "ISO_IR 100"), ("João^da Silva", "SYNTHETIC", nil, "ISO_IR 100"),
                                                    ("José^da Silva", "SYNTHETIC", nil, "ISO_IR 100"), ("Иванов^Иван", "SYNTHETIC", "19700102", "ISO_IR 192")]
for (index, (name, id, birthDate, expected)) in unified.enumerated() {
    let path = folder + "unified\(index).dcm"
    let uid = PatientUIDRule.uid(name: name as NSString, patientID: id, birthDate: birthDate, settings: ImportSettings())
    check(write(path, image: folder + "image3.dcm", patientUID: texts(latin)?.uid ?? "") && texts(path)?.uid != uid, "the scenario has one patient")
    for round in ["written again", "and again"] {
        check(write(path, image: folder + "image3.dcm", patientUID: uid, identifiers: [id, "1", "2"], name: name), "\(uid), \(round): not written")
        let written = texts(path)
        check(written?.uid == uid && written?.patient == name && written?.characterSet == expected && written?.referringRead == "Conceição^Ávila",
              "\(uid), \(round): the report is of \(String(describing: written)), expected in \(expected)")
    }
}
// Its spelling is the file's while the patient is.
let spelled = folder + "spelled.dcm"
check(write(spelled, image: latin, patientUID: uid, name: "JOÃO DA SILVA") && texts(spelled)?.patient == "João^da Silva", "the name lost its components")

// Without the file, the identifiers are in UTF-8 as the other texts are.
let alone = folder + "alone.dcm"
check(write(alone, image: folder + "missing.dcm", patientUID: uid, identifiers: accented) && texts(alone)?.id == accented[0] &&
      texts(alone)?.accession == accented[2], "without the file, the identifiers with an accent are lost")

// An annotations SR written in one time zone and read in another.
func filed(_ path: String) -> Date? {
    guard let file = try? IsiXDCMTKFile.file(atPath: path) else { return nil }
    return withExtendedLifetime(file) { Reader().ownReportDate(dataset: file.dataset) }
}
let clinic = TimeZone(identifier: "America/Sao_Paulo")!, reader = TimeZone(identifier: "America/Rio_Branco")!
let marked = ISO8601DateFormatter().date(from: "2026-07-01T17:00:00Z")!
let annotations = folder + "annotations.dcm"
NSTimeZone.default = clinic
check(write(annotations, image: latin, patientUID: uid) { $0.horos_description = "OsiriX Annotations SR"; $0.horos_contentDate = marked.addingTimeInterval(0.25) as NSDate },
      "the annotations are not written")
NSTimeZone.default = reader
check(filed(annotations) == marked, "annotations made at \(marked) are read as made at \(filed(annotations).map { "\($0)" } ?? "a local time")")
check(filed(latin) == nil, "the date of an image is not read as a local one")

// The document of a report can be of the other half of the year, when the offset was another one.
NSTimeZone.default = TimeZone(identifier: "America/New_York")!
for (season, month) in [("winter", "01"), ("summer", "07")] {
    let path = folder + season + ".dcm", modified = ISO8601DateFormatter().date(from: "2026-\(month)-15T17:00:00Z")!
    check(write(path, image: latin, patientUID: uid) { $0.horos_description = "OsiriX Report SR"; $0.horos_contentDate = modified as NSDate }, "\(season): not written")
    check(filed(path) == modified, "a document of \(season), of \(modified), is read as of \(filed(path).map { "\($0)" } ?? "a local time")")
}
NSTimeZone.default = reader

// The versions of a report.
func bytes(_ path: String, _ tag: UInt32) -> String {
    guard let file = try? IsiXDCMTKFile.file(atPath: path) else { return "" }
    return withExtendedLifetime(file) { file.dataset.string(forTag: tag).map { String(cString: $0) } ?? "" }
}
for (kind, renews) in [("OsiriX ROI SR", true), ("OsiriX Report SR", true), ("OsiriX WindowsState SR", false)] {
    let path = folder + "versions-\(kind).dcm"
    var written: [String] = [], series: Set<String> = []
    for contents in ["one", "one", "second", "second", "third."] {
        check(write(path, image: latin, patientUID: uid) { $0.horos_description = kind; $0.horos_dataEncapsulated = Data(contents.utf8) as NSData }, "\(kind): not written")
        written.append(bytes(path, 0x0008_0018))
        series.insert(bytes(path, 0x0020_000E))
    }
    check(series.count == 1 && !written.contains(""), "\(kind): its versions are in \(series.count) series")
    check(written[0] == written[1] && written[2] == written[3], "\(kind): written over with the same content it is another instance")
    check(Set(written).count == (renews ? 3 : 1), "\(kind): three versions are \(Set(written).count) instances")
    let lineage = Report.lineage(ofFileAtPath: path)
    check(lineage?.instance == written[4] && lineage?.replaced == (renews ? [written[0], written[2]] : []),
          "\(kind): the third version says it takes the place of \(lineage?.replaced ?? []), of \(written)")
}
do { // The document changes and its archive does not, and the other way round.
    let path = folder + "address.dcm"
    check(write(path, image: latin, patientUID: uid), "not written")
    let first = bytes(path, 0x0008_0018)
    check(write(path, image: latin, patientUID: uid) {
        $0.horos_document.clearTree()
        $0.horos_document.addRootContainer(withCode: "1", scheme: "99HUG", meaning: "URL:https://example.invalid/report")
    } && bytes(path, 0x0008_0018) != first, "a report that is another web address is the same instance")
}

// An accession number is one value, not two; the log is read by the test.
let refusing = IsiXDCMTKStructuredReport()
refusing.createNewDocument(.basicText)
let refused: Any = refusing.setValue("REFUSED\\ACCESSION", of: .accessionNumber)
let taken: Any = refusing.setValue("ACCEPTED", of: .accessionNumber)
check(refused as? Bool == false && taken as? Bool == true, "whether DCMTK took a value is not told")

exit(failures == 0 ? 0 : 1)
'''

failures = []
with tempfile.TemporaryDirectory(prefix='isix-sr-names-') as directory:
    work = Path(directory)
    include = ROOT / ADAPTERS
    adapters = work / 'adapters'
    adapters.mkdir()
    for name in ('HorosStructuredReportBridge.cpp', 'HorosStructuredReportBridge.hpp', 'IsiXDCMTKStructuredReportReader.h',
                 'IsiXDCMTKStructuredReportReader.mm'):
        (adapters / name).write_text(read(ADAPTERS + name), encoding='utf-8')
    for name, text in (('Bridge.h', BRIDGE), ('files.mm', FILES), ('report.swift', REPORT), ('main.swift', DRIVER)):
        (work / name).write_text(text, encoding='utf-8')
    target = ['-target', 'arm64-apple-macos15.0']
    objects = []
    for source, language in ((adapters / 'HorosStructuredReportBridge.cpp', 'c++'), (include / 'IsiXDCMTKError.mm', 'objective-c++'),
                             (adapters / 'IsiXDCMTKStructuredReportReader.mm', 'objective-c++'), (work / 'files.mm', 'objective-c++')):
        output = work / (source.stem + '.o')
        # The report adapter as the application compiles it, without a warning.
        warnings = ['-Wall', '-Werror', '-Wno-unused-parameter'] if source.parent == adapters and source.suffix == '.mm' else ['-w']
        built = subprocess.run(['xcrun', 'clang++', '-std=gnu++17', *target, *warnings, '-fobjc-arc', '-I' + str(adapters),
                                '-I' + str(work), '-I' + str(include), '-x', language, '-c', str(source), *flags[:2], '-o', str(output)],
                               capture_output=True, text=True, timeout=300)
        if built.returncode:
            sys.exit(f'FAIL: {source.name} does not compile against the build\'s DCMTK:\n{built.stderr[-4000:]}')
        objects.append(str(output))
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', *target, '-import-objc-header', str(work / 'Bridge.h'),
                            '-Xcc', '-I' + str(adapters), '-Xcc', '-I' + str(include),
                            *isix_modules.module_flags('IsiXDatabase', work / 'modules', target),
                            *isix_modules.module_flags('IsiXDICOMFile', work / 'modules', target),
                            str(work / 'report.swift'), str(work / 'main.swift'), *objects, *flags[2:], '-lc++', '-lxml2',
                            '-o', str(work / 'probe')], capture_output=True, text=True, timeout=600)
    if built.returncode:
        sys.exit(f'FAIL: the writer of SRAnnotation does not compile with the adapter:\n{built.stderr[-4000:]}')
    (work / 'files').mkdir()
    run = subprocess.run([str(work / 'probe'), str(work / 'files')], capture_output=True, text=True, timeout=120)
    failures += [line[len('FAIL: '):] for line in run.stdout.splitlines() if line.startswith('FAIL: ')]
    if run.returncode and not failures:
        failures.append(f'the driver exited with {run.returncode}:\n{run.stderr[-2000:]}')
    logged = [line for line in run.stderr.splitlines() if 'DCMTK refused the value of' in line]
    if len(logged) != 1 or 'AccessionNumber' not in logged[0] or 'REFUSED' in logged[0]:
        failures.append(f'a refused field is not logged once, by its name and without its value: {logged}')

for failure in failures:
    print('FAIL:', failure)
if failures:
    sys.exit(1)
print('PASS: a version of a report is an instance of its own, dated in its time zone; a report has the names, the identifiers and the description of the exam\'s file, byte for byte, declares the character set they '
      'are read in, is of the same patient, and a value DCMTK refuses is logged by its field')
