#!/usr/bin/env python3
"""A document the application writes for a study is filed in that study after the computer changes time zone.

A study keeps its patient's date of birth as an instant: midnight of that day
where the computer was when the study was imported. Read where the computer is
now, further west, that instant is the day before. The report, the annotations
and the windows state archived as DICOM took the date from the study that way,
so they named a patient born a day earlier; the import files a document by
Study Instance UID and patient identifier (name, Patient ID, date of birth),
refused the study the document was written for and made a study of its own,
with no images, holding the report.

What must stay true:

* the SR takes the day of birth from the rule (PatientUIDRule.documentBirthDate):
  the day a file of the study states, then the day the study's patient
  identifier keeps, and never the stored instant;
* the file's day is read from the reference file, with the patient's name;
* the DICOM PDF of a validated report, written with no file of the study to
  copy from, carries the day of birth too, the stored instant last;
* the rule's own tests pass: an instant read west of the import's zone is not
  the day written.
"""
import private_tmpdir  # noqa: F401
from pathlib import Path
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
from sources import source_text  # noqa: E402

root = Path(__file__).resolve().parents[1]
failures = []


def check(condition, message):
    if not condition:
        failures.append(message)


annotation = source_text('SRAnnotation')
write = annotation[annotation.index('func writeToFile(atPath path: String!) -> Bool'):]
write = write[:write.index('// MARK: - Identity')]
check('birthDateInFile = dataset.string(forTag: 0x0010_0030).map { String(cString: $0) }' in write,
      'the SR does not read the day of birth its reference file states')
check('PatientUIDRule.documentBirthDate(inFile: birthDateInFile, studyUID: study?.value(forKey: "patientUID") as? String)' in write,
      'the SR does not take the day of birth the study is filed under')
check(write.count('of: .patientBirthDate') == 1 and 'document.setValue((birthDate as NSString).utf8String, of: .patientBirthDate)' in write,
      'the SR writes a day of birth other than the rule\'s')
check('dateOfBirth' not in write and 'DICOMCalendarDate.string(from:' not in write,
      'the SR reads the stored instant, where the time zone decides the day')

report = source_text('DicomStudy+Report')
encapsulate = report[report.index('func encapsulateReportPDF(atPath pdfPath: String?, toDicomAtPath outDicomPath: String?) throws'):]
encapsulate = encapsulate[:encapsulate.index('func saveReportAsDicom(atPath path: String!)')]
check('fallback["PatientsBirthDate"] = PatientUIDRule.documentBirthDate(inFile: nil, studyUID: self.patientUID)' in encapsulate,
      'a report PDF written with no file of the study to copy from has no day of birth')

run = subprocess.run(['swift', 'test', '--package-path', str(root / 'Modules'), '--filter',
                      'aDocumentOfAStudyKeepsTheDayOfBirthTheStudyIsFiledUnder'], capture_output=True, text=True)
output = run.stdout + run.stderr
if run.returncode or 'aDocumentOfAStudyKeepsTheDayOfBirthTheStudyIsFiledUnder() passed' not in output:
    sys.stderr.write(output[-4000:])
    failures.append('the rule\'s test did not pass')

if failures:
    print('FAIL:')
    for failure in failures:
        print(' -', failure)
    sys.exit(1)
print('ok')
