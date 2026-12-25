#!/usr/bin/env python3
"""The Modality Worklist window's C-FIND, against a local worklist SCP.

tools/serve-worklist-fixture.py answers the Modality Worklist Information
Model - FIND (1.2.840.10008.5.1.4.31) on 127.0.0.1 with five synthetic
scheduled steps relative to today; nothing leaves the machine. A driver is
compiled with the pieces the window's query runs through:
- IsiXDICOMNetwork, which makes the identifier's keys for the days, modality
  and station asked for (ModalityWorklistQuery), reads the answers into
  ScheduledProcedure values, merges them in start order, and matches them with
  received studies (ModalityWorklistMatching);
- IsiXDICOMFile, which reads text in the character sets an answer declares;
- Horos/Sources/CFindKeysCoding.swift, the app's writing of those keys into a
  DCMTK identifier, the scheduled step's keys in the first item of the
  Scheduled Procedure Step Sequence, and its reading of the matches;
- the DCMTK adapter of the query nodes (IsiXDCMTKQueryRetrieveSCU.mm and the
  dataset and error files), whose C-FIND takes the information model to ask in,
  compiled against the DCMTK and OpenSSL of the Debug build.

The driver asks for today, today's CT, one station, the next seven days and
any date, and checks the steps, their order, a name outside ASCII answered in
ISO_IR 192, and the marks of steps whose studies have arrived by Study Instance
UID, Accession Number and Patient ID on the scheduled day. A node that is asked
in the Study Root model finds no presentation context, since the fixture only
offers the worklist. Answers made of synthetic bytes in Korean, Japanese and
Chinese with ISO 2022 escape sequences, and in the sets without them, are read
at the root and in the item of the sequence. The fixture's record of the
identifiers is then read: each was a Modality Worklist C-FIND with no
Query/Retrieve Level and with the date, modality and station in the item of the
sequence.

Skipped (exit 2) without a Python that has pynetdicom (local-validation's
dicom-venv or fixture-venv, or HOROS_TEST_PYTHON), or without the DCMTK and
OpenSSL archives of a Debug build. The C-MOVE and C-GET loops of the adapter
are stubbed, as in test-dcmtk-query-retrieve-adapter.py.
"""
import json
import os
import subprocess
import sys
import tempfile
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from dcmtk_build import BUILD, ROOT, dcmtk_flags
from isix_modules import module_flags


def fixture_python():
    """A Python with pydicom and pynetdicom, or None."""
    from python_with import interpreter
    candidates = [os.environ.get('HOROS_TEST_PYTHON'), interpreter('import pydicom', 'import pynetdicom')]
    candidates += [str(ROOT / 'local-validation' / name / 'bin/python') for name in ('work/dicom-venv', 'fixture-venv')]
    for candidate in candidates:
        if candidate and Path(candidate).is_file() and subprocess.run(
                [candidate, '-c', 'import pydicom, pynetdicom'], capture_output=True).returncode == 0:
            return candidate
    return None


python = fixture_python()
if not python:
    print('skipped: needs a Python with pydicom and pynetdicom for tools/serve-worklist-fixture.py, such as '
          'local-validation/work/dicom-venv, or HOROS_TEST_PYTHON')
    raise SystemExit(2)
library = BUILD / 'OpenSSL.build/Install/lib'
openssl = [library / 'libssl.a', library / 'libcrypto.a']
if not all(path.is_file() for path in openssl):
    print('skipped: needs a current build from script/build_and_run.sh --verify: ' + str(openssl[0]))
    raise SystemExit(2)
dcmtk = dcmtk_flags('dcmnet', 'dcmtls')
dcmtk_includes = [flag for flag in dcmtk if flag.startswith('-I')]
dcmtk_links = [flag for flag in dcmtk if not flag.startswith('-I')]

ADAPTERS = ROOT / 'Horos/Sources/Adapters/DCMTK'
SOURCES = [ADAPTERS / name for name in ('IsiXDCMTKError.mm', 'IsiXDCMTKDataset.mm', 'IsiXDCMTKQueryRetrieveSCU.mm')]
TARGET = ['-target', 'arm64-apple-macos15.0']

STUBS = r'''
#import <Foundation/Foundation.h>
#import "IsiXDCMTKQueryRetrieveSCU.h"
#include "IsiXDCMTKRetrieveLoops.hpp"

extern "C" BOOL HorosDIMSEAssociationPDUIsValid(const unsigned char *, ptrdiff_t) noexcept { return YES; }
OFCondition HorosDIMSEGetUser(T_ASC_Association*, T_ASC_PresentationContextID, T_DIMSE_C_GetRQ*, DcmDataset*,
    DIMSE_GetUserCallback, void*, T_DIMSE_BlockingMode, int, T_ASC_Network*, DIMSE_SubOpProviderCallback, void*,
    T_DIMSE_C_GetRSP*, DcmDataset**, DcmDataset**, IsiXDCMTKIncomingCallback, void*, id<IsiXDCMTKSCPDatabase>) { return EC_IllegalCall; }
OFCondition HorosDIMSEMoveUser(T_ASC_Association*, T_ASC_PresentationContextID, T_DIMSE_C_MoveRQ*, DcmDataset*,
    DIMSE_MoveUserCallback, void*, T_DIMSE_BlockingMode, int, T_ASC_Network*, DIMSE_SubOpProviderCallback, void*,
    T_DIMSE_C_MoveRSP*, DcmDataset**, DcmDataset**, OFBool, NSUInteger (NS_NOESCAPE ^)(void), int) { return EC_IllegalCall; }
'''

BRIDGE = '''
#import "IsiXDCMTKError.h"
#import "IsiXDCMTKDataset.h"
#import "IsiXDCMTKQueryRetrieveSCU.h"
'''

DRIVER = r'''
import Foundation
import IsiXDICOMNetwork

struct Fixture: Decodable {
    struct Step: Decodable {
        let PatientID: String
        let AccessionNumber: String
        let StudyInstanceUID: String
        let StepID: String
    }
    let today: String
    let steps: [Step]
}

var failures = 0

@MainActor func check(_ condition: Bool, _ what: String) {
    print("\(condition ? "PASS" : "FAIL"): \(what)")
    if !condition { failures += 1 }
}

let port = Int32(CommandLine.arguments[1]) ?? 0
let calledAETitle = CommandLine.arguments[2]
let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[3])))

/// One C-FIND as the window sends it: the module's keys, the app's identifier
/// coding and the adapter's association, then the answers as the window reads them.
@MainActor func ask(_ filter: ModalityWorklistQuery.Filter,
                    model: String = ModalityWorklistQuery.abstractSyntax) -> (steps: [ScheduledProcedure], failure: String?) {
    let keys: [PluginQueryKeys.Key]
    let identifier: IsiXDCMTKDataset
    do {
        keys = try ModalityWorklistQuery.keys(for: filter)
        identifier = try CFindKeysCoding.identifier(for: keys)
    } catch {
        return ([], "the identifier: \(error)")
    }
    let parameters = IsiXDCMTKAssociationParameters()
    parameters.callingAETitle = "MWLTEST"
    parameters.calledAETitle = calledAETitle
    parameters.peerHost = "127.0.0.1"
    parameters.peerPort = port
    parameters.abstractSyntax = model
    parameters.acseTimeout = 10
    parameters.dimseTimeout = 10
    let association: IsiXDCMTKAssociation
    do {
        association = try IsiXDCMTKAssociation(parameters: parameters)
    } catch {
        return ([], "the association parameters: \(error)")
    }
    defer { _ = association.invalidate() }
    if let failure = association.request() { return ([], "the association: \(failure.localizedDescription)") }
    guard association.acceptsAbstractSyntax(model) else {
        _ = association.releaseAssociation()
        return ([], "no presentation context")
    }
    var matches: [IsiXDCMTKDataset] = []
    let result = association.find(withIdentifier: identifier, abstractSyntax: model) { match in
        matches.append(match)
        return true
    }
    _ = association.releaseAssociation()
    if let failure = result.condition { return ([], "the C-FIND: \(failure.localizedDescription)") }
    guard result.status == 0 else { return ([], "the C-FIND ended with \(result.statusText)") }
    let steps = matches.map { ScheduledProcedure(values: CFindKeysCoding.values(of: $0, keys: keys), node: "Fixture") }
    return (ScheduledProcedure.merged([steps]), nil)
}

let today = ask(.init(dateWindow: .today))
check(today.failure == nil, "today's steps are asked for (\(today.failure ?? "answered"))")
check(today.steps.map(\.stepID) == ["SPS1", "SPS2", "SPS3"], "today's three steps, in start order: \(today.steps.map(\.stepID))")
if let first = today.steps.first, let step = fixture.steps.first {
    check(first.displayPatientName == "MWL ALPHA" && first.patientID == step.PatientID, "the patient is read")
    check(first.accessionNumber == step.AccessionNumber && first.studyInstanceUID == step.StudyInstanceUID,
          "the Accession Number and the Study Instance UID are read")
    check(first.modality == "CT" && first.stationAETitle == "CT1" && first.stationName == "CT ROOM 1",
          "the step's modality and station come from the item of the sequence")
    check(first.procedureDescription == "CT HEAD STEP" && first.requestedProcedureDescription == "CT HEAD",
          "the step's description, and the requested procedure's")
    check(first.startDate == fixture.today && first.scheduledStart().map { Calendar.current.component(.hour, from: $0) } == 8,
          "the scheduled start is today at 08:00")
}
check(today.steps.last?.displayPatientName == "MWL JOÃO", "a name outside ASCII is read in ISO_IR 192: \(today.steps.last?.patientName ?? "")")

let computedTomography = ask(.init(dateWindow: .today, modality: "CT"))
check(computedTomography.steps.map(\.stepID) == ["SPS1", "SPS3"], "today's CT steps: \(computedTomography.steps.map(\.stepID))")
let station = ask(.init(dateWindow: .today, stationAETitle: "MR1"))
check(station.steps.map(\.stepID) == ["SPS2"], "the steps of one station: \(station.steps.map(\.stepID))")
let week = ask(.init(dateWindow: .nextSevenDays))
check(week.steps.map(\.stepID) == ["SPS1", "SPS2", "SPS3", "SPS4"], "the next seven days: \(week.steps.map(\.stepID))")
let all = ask(.init(dateWindow: .anyDate))
check(all.steps.count == 5 && all.steps.last?.stepID == "SPS5", "any date: \(all.steps.map(\.stepID))")
var shift = ModalityWorklistQuery.Filter(modality: "CT", stationAETitle: "CT1")
shift.period = .afternoon
shift.field = .accessionNumber
shift.text = " MWL-A3 "
check(ask(shift).steps.map(\.stepID) == ["SPS3"], "one order on the afternoon shift")
var search = ModalityWorklistQuery.Filter()
search.text = "MWL ALP"
check(ask(search).steps.map(\.stepID) == ["SPS1"], "patient name components")
search.field = .patientID
search.text = "MWL-P2"
check(ask(search).steps.map(\.stepID) == ["SPS2"], "patient identifier")
search.field = .procedure
search.text = "CHEST"
check(ask(search).steps.map(\.stepID) == ["SPS3"], "scheduled step description")
check(ask(.init(dateWindow: .tomorrow)).steps.map(\.stepID) == ["SPS4"], "tomorrow's ultrasound")
let studyRoot = ask(.init(dateWindow: .today), model: QueryRetrieveService.findStudyRoot.rawValue)
check(studyRoot.failure == "no presentation context", "a worklist SCP does not answer the Study Root model: \(studyRoot.failure ?? "answered")")

// Answers in the character sets of a node, made of their bytes: the patient's
// name at the root, the step's description and stations in the sequence.
let toKorean: [UInt8] = [0x1B, 0x24, 0x29, 0x43], toChinese: [UInt8] = [0x1B, 0x24, 0x29, 0x41]
let toKanji: [UInt8] = [0x1B, 0x24, 0x42], toASCII: [UInt8] = [0x1B, 0x28, 0x42], toRoman: [UInt8] = [0x1B, 0x28, 0x4A]
let caret: [UInt8] = [0x5E]
/// 山田^太郎, and 顎関, whose first character has the byte of the backslash.
func japaneseName(_ back: [UInt8]) -> [UInt8] {
    toKanji + [0x3B, 0x33, 0x45, 0x44] + back + caret + toKanji + [0x42, 0x40, 0x4F, 0x3A] + back
}
func jaw(_ back: [UInt8]) -> [UInt8] { toKanji + [0x33, 0x5C, 0x34, 0x58] + back + Array(" CT".utf8) }
let koreanName = toKorean + [0xC8, 0xAB] + caret + toKorean + [0xB1, 0xE6, 0xB5, 0xBF]
let chineseName = toChinese + [0xD5, 0xC5] + caret + toChinese + [0xD0, 0xA1, 0xB6, 0xAB]
let answers: [(declared: String?, name: [UInt8], step: [UInt8], readName: String, readStep: String)] = [
    ("\\ISO 2022 IR 149", koreanName, koreanName, "홍^길동", "홍^길동"),
    ("ISO 2022 IR 6\\ISO 2022 IR 87", japaneseName(toASCII), jaw(toASCII), "山田^太郎", "顎関 CT"),
    ("ISO_IR 100\\ISO 2022 IR 87", japaneseName(toASCII), jaw(toASCII), "山田^太郎", "顎関 CT"),
    ("ISO 2022 IR 13\\ISO 2022 IR 87", japaneseName(toRoman), jaw(toRoman), "山田^太郎", "顎関 CT"),
    ("\\ISO 2022 IR 87", japaneseName(toASCII), jaw(toASCII), "山田^太郎", "顎関 CT"),
    ("\\ISO 2022 IR 58", chineseName, chineseName, "张^小东", "张^小东"),
    // Without escape sequences, as before.
    ("ISO 2022 IR 149", [0xC8, 0xAB], [0xC8, 0xAB], "홍", "홍"),
    // From nodes that leave them out.
    ("\\ISO 2022 IR 149", [0xC8, 0xAB, 0x5E, 0xB1, 0xE6, 0xB5, 0xBF], [0xC8, 0xAB], "홍^길동", "홍"),
    ("\\ISO 2022 IR 149", koreanName, [0xC8, 0xAB], "홍^길동", "홍"),
    ("\\ISO 2022 IR 58", [0xD5, 0xC5, 0x5E, 0xD0, 0xA1, 0xB6, 0xAB], [0xD0, 0xA1], "张^小东", "小"),
    ("ISO_IR 100", [0x4A, 0x4F, 0xC3, 0x4F], [0xC9, 0x50], "JOÃO", "ÉP"),
    (nil, [0x4A, 0x4F, 0xC3, 0x4F], [0xC9, 0x50], "JOÃO", "ÉP"),
    ("ISO_IR 192", Array("山田^太郎".utf8), Array("顎関 CT".utf8), "山田^太郎", "顎関 CT"),
    ("\\ISO_IR 192", Array("홍^길동".utf8), Array("顎関 CT".utf8), "홍^길동", "顎関 CT"),
    ("GB18030", [0xD5, 0xC5, 0x5E, 0xD0, 0xA1, 0xB6, 0xAB], [0xD0, 0xA1], "张^小东", "小"),
]
let worklistKeys = try ModalityWorklistQuery.keys(for: .init(dateWindow: .anyDate))
for answer in answers {
    let match = IsiXDCMTKDataset()
    if let declared = answer.declared { try match.putValue(Data(declared.utf8), forTag: DICOMTag.specificCharacterSet.rawValue) }
    for key in worklistKeys {
        let sequence = PluginQueryKeys.scheduledProcedureStepSequence.rawValue
        switch key.keyword {
        case "PatientName": try match.putValue(Data(answer.name), forTag: key.tag.rawValue)
        case "ScheduledProcedureStepDescription": try match.putValue(Data(answer.step), forTag: key.tag.rawValue, inItemOfSequence: sequence)
        case "ScheduledStationAETitle": try match.putValue(Data("CT1\\CT2".utf8), forTag: key.tag.rawValue, inItemOfSequence: sequence)
        default: break
        }
    }
    let values = CFindKeysCoding.values(of: match, keys: worklistKeys)
    check(values == ["PatientName": answer.readName, "ScheduledProcedureStepDescription": answer.readStep, "ScheduledStationAETitle": "CT1"],
          "an answer in \(answer.declared ?? "no Specific Character Set") is read: \(values)")
}

// The studies of the database, as the window reads them: one with the Study
// Instance UID of SPS2 under another Accession Number, one with the Accession
// Number of SPS1, and one of SPS3's patient made today.
let steps = Dictionary(uniqueKeysWithValues: fixture.steps.map { ($0.StepID, $0) })
let now = Date()
let received = [
    ReceivedStudy(studyInstanceUID: steps["SPS2"]?.StudyInstanceUID, accessionNumber: "ELSEWHERE", patientID: "OTHER", date: now),
    ReceivedStudy(studyInstanceUID: "2.25.1", accessionNumber: steps["SPS1"]?.AccessionNumber, patientID: steps["SPS1"]?.PatientID,
                  date: now.addingTimeInterval(-86_400 * 3)),
    ReceivedStudy(studyInstanceUID: "2.25.2", accessionNumber: "", patientID: steps["SPS3"]?.PatientID, date: now),
    ReceivedStudy(studyInstanceUID: "2.25.3", accessionNumber: "", patientID: steps["SPS4"]?.PatientID,
                  date: now.addingTimeInterval(-86_400 * 30)),
]
let marks = Dictionary(uniqueKeysWithValues: all.steps.map { ($0.stepID, ModalityWorklistMatching.match($0, among: received)) })
check(marks["SPS1"] == .accessionNumber, "SPS1 has arrived by its Accession Number")
check(marks["SPS2"] == .studyInstanceUID, "SPS2 has arrived by its Study Instance UID")
check(marks["SPS3"] == .patientIDOnScheduledDay, "SPS3 has arrived by its Patient ID on the scheduled day")
check(marks["SPS4"] == .some(nil) && marks["SPS5"] == .some(nil), "SPS4 and SPS5 have not arrived")
exit(failures == 0 ? 0 : 1)
'''


def run(command, **options):
    done = subprocess.run(command, capture_output=True, text=True, **options)
    if done.returncode:
        print(done.stdout[-3000:] + done.stderr[-4000:])
        print('FAIL: ' + ' '.join(map(str, command[:3])) + ' ... did not compile')
        sys.exit(1)
    return done


failures = []
with tempfile.TemporaryDirectory(prefix='isix-worklist-') as temporary:
    folder = Path(temporary)
    modules = [*module_flags('IsiXDICOMNetwork', folder / 'modules', TARGET), *module_flags('IsiXDICOMFile', folder / 'modules', TARGET)]
    objects = []
    (folder / 'stubs.mm').write_text(STUBS)
    for source in [*SOURCES, folder / 'stubs.mm']:
        target = folder / (source.stem + '.o')
        run(['xcrun', 'clang++', '-c', '-std=gnu++17', '-fobjc-arc', '-mmacosx-version-min=15.0', '-Wall', '-Werror',
             '-Wno-unused-parameter', '-I' + str(ADAPTERS), *dcmtk_includes, str(source), '-o', str(target)])
        objects.append(target)
    (folder / 'bridge.h').write_text(BRIDGE)
    (folder / 'main.swift').write_text(DRIVER)
    run(['xcrun', 'swiftc', '-swift-version', '6', *TARGET, '-module-name', 'WorklistDriver',
         '-import-objc-header', str(folder / 'bridge.h'), '-Xcc', '-I' + str(ADAPTERS), *modules,
         str(ROOT / 'Horos/Sources/CFindKeysCoding.swift'), str(folder / 'main.swift'), *map(str, objects),
         *dcmtk_links, *map(str, openssl), '-lc++', '-framework', 'Foundation', '-o', str(folder / 'check')])

    evidence = folder / 'evidence'
    server = subprocess.Popen([python, str(ROOT / 'tools/serve-worklist-fixture.py'), str(evidence), '--port', '0'],
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    try:
        line = server.stdout.readline()
        if 'listening on port' not in line:
            server.kill()
            print(line + server.stderr.read()[-3000:])
            print('FAIL: the worklist fixture did not start')
            sys.exit(1)
        port = line.split()[-1]
        try:
            driven = subprocess.run([str(folder / 'check'), port, 'MWLFIX', str(evidence / 'worklist-steps.json')],
                                    capture_output=True, text=True, timeout=120)
        except subprocess.TimeoutExpired:
            print('FAIL: the driver did not end within 120 s')
            sys.exit(1)
        print(''.join(line for line in driven.stdout.splitlines(keepends=True) if line.startswith(('PASS', 'FAIL'))), end='')
        if driven.returncode:
            print(driven.stderr[-3000:])
            failures.append('the driver failed (exit %d)' % driven.returncode)
        for _ in range(50):
            if (evidence / 'worklist-queries.json').is_file():
                break
            time.sleep(0.1)
        record = json.loads((evidence / 'worklist-queries.json').read_text())
    finally:
        server.terminate()
        try:
            server.wait(10)
        except subprocess.TimeoutExpired:
            server.kill()


def check(condition, what):
    print('%s: %s' % ('PASS' if condition else 'FAIL', what))
    if not condition:
        failures.append(what)


queries = record['queries']
check(len(queries) == 10, 'the fixture answered ten worklist queries (%d)' % len(queries))
check(all(query['model'] == '1.2.840.10008.5.1.4.31' for query in queries), 'each was a Modality Worklist C-FIND')
check(all('QueryRetrieveLevel' not in query['elements'] for query in queries), 'with no Query/Retrieve Level')


def item(query):
    sequence = query['elements'].get('ScheduledProcedureStepSequence') or [[{}]]
    return sequence[0][0] if sequence[0] else {}


if queries:
    first = queries[0]
    check(item(first).get('ScheduledProcedureStepStartDate') == [record['today']], "today's date is in the item of the sequence")
    check(all(first['elements'].get(key) == [] for key in ('PatientName', 'PatientID', 'AccessionNumber', 'StudyInstanceUID')),
          'the patient and order keys are asked for empty')
    check({'ScheduledStationAETitle', 'ScheduledStationName', 'ScheduledProcedureStepID', 'Modality'} <= set(item(first)),
          'the step keys are asked for in the item')
if len(queries) > 2:
    check(item(queries[1]).get('Modality') == ['CT'], 'the modality filter is in the item')
    check(item(queries[2]).get('ScheduledStationAETitle') == ['MR1'], 'the station filter is in the item')
if len(queries) > 4:
    check('-' in (item(queries[3]).get('ScheduledProcedureStepStartDate') or [''])[0], 'seven days are a date range')
    check(item(queries[4]).get('ScheduledProcedureStepStartDate') == [], 'any date asks for the date empty')
if len(queries) >= 10:
    check(queries[5]['elements'].get('AccessionNumber') == ['MWL-A3'], 'accession number at the root')
    shift = item(queries[5])
    check(shift.get('ScheduledProcedureStepStartTime') == ['120000-'] and shift.get('Modality') == ['CT']
          and shift.get('ScheduledStationAETitle') == ['CT1'], 'time, modality and station in the scheduled step')
    check(queries[6]['elements'].get('PatientName') == ['*MWL*ALP*'], 'partial patient name')
    check(queries[7]['elements'].get('PatientID') == ['MWL-P2'], 'patient ID at the root')
    check(item(queries[8]).get('ScheduledProcedureStepDescription') == ['*CHEST*'], 'procedure in the step')

if failures:
    print('FAIL: %d check(s) of the Modality Worklist query failed' % len(failures))
    sys.exit(1)
print('PASS: the Modality Worklist C-FIND of the window reads the scheduled steps of a local worklist SCP and marks those received')
