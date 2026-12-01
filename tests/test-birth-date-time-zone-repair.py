#!/usr/bin/env python3
"""A database opened in another time zone keeps every date of birth on its day.

A study stores its patient's date of birth as an instant, midnight of that day
where the computer was when the file was read, and every reader formats it where
the computer is now. Once the computer was further west, the list of studies,
the age, a query sent to a server and the patient identifier made again from the
date all had the day before.

What must stay true:

* a local database, when it opens, compares the time zone its folder names with
  the computer's, and reads its studies only when they differ;
* each date that reads as another day is stored again by the rule
  (StoredBirthDate, whose tests cover the journey west, east and back, the day
  whose midnight daylight saving time skipped, and a database that names no
  time zone, which goes by the day the patient identifier keeps);
* the time zone is recorded only once the dates were read and saved;
* the stored form stays an instant at midnight where the computer is: nothing
  else reads or writes it differently.
"""
import private_tmpdir  # noqa: F401
from pathlib import Path
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
from sources import source_text  # noqa: E402

root = Path(__file__).resolve().parents[1]
failures = []


def body(text, signature):
    start = text.index(signature)
    depth = 0
    for end in range(text.index('{', start), len(text)):
        depth += {'{': 1, '}': -1}.get(text[end], 0)
        if depth == 0:
            return text[start:end + 1]
    raise ValueError(signature)


def check(condition, message):
    if not condition:
        failures.append(message)


repairs = source_text('DatabaseStartupRepairs')
database = source_text('DicomDatabase')
check('DatabaseStartupRepairs(database: self).repairPatients()' in database, 'a database that opens does not look at its dates of birth')
patients = body(repairs, 'func repairPatients()')
check('Self.repairFabricatedPatientIdentifiers(in: database.managedObjectContext)' in patients,
      'the identifiers with an invented date are no longer put right when a database opens')
check('repairBirthDatesOfAnotherTimeZone()' in patients, 'the dates of birth are not looked at when a database opens')

opening = body(repairs, 'func repairBirthDatesOfAnotherTimeZone()')
check('guard database.isLocal()' in opening, 'the dates of a database that is not local are stored again')
compared = opening.find('guard recorded?.identifier != current.identifier,')
read = opening.find('Self.repairBirthDates(in: database.managedObjectContext, writtenIn: recorded, current: current) else { return }')
written = opening.find('current.identifier.write(toFile: record')
check(0 <= compared < read < written, 'the studies are read while the time zone is the one recorded, or the zone is recorded whatever the repair did')
check('NSTimeZone.default' in opening, 'the time zone compared is not the one the dates are read and formatted in')

repair = body(repairs, 'static func repairBirthDates(in context: NSManagedObjectContext!, writtenIn recorded: TimeZone?, current: TimeZone) -> Bool')
check('NSPredicate(format: "dateOfBirth != nil")' in repair, 'studies without a date of birth are read')
check('StoredBirthDate.instant(replacing: stored, identifierDay: PatientUIDRule.birthDate(inUID: study.patientUID)' in repair
      and 'writtenIn: recorded, current: current)' in repair, 'the instant stored again is not the rule\'s')
check(repair.find('try context.save()') < repair.find('done = true') and repair.count('done = true') == 1,
      'the repair answers that it was done before its changes are saved')

rule = (root / 'Modules/IsiXDatabase/Sources/StoredBirthDate.swift').read_text(encoding='utf-8')
check('text(of: stored, in: current) != day else { return nil }' in rule, 'a date that reads as its own day is stored again')

run = subprocess.run(['swift', 'test', '--package-path', str(root / 'Modules'), '--filter', 'StoredBirthDateTests'],
                     capture_output=True, text=True)
output = run.stdout + run.stderr
if run.returncode or 'Suite StoredBirthDateTests passed' not in output:
    sys.stderr.write(output[-4000:])
    failures.append('StoredBirthDateTests did not pass')

if failures:
    print('FAIL:')
    for failure in failures:
        print(' -', failure)
    sys.exit(1)
print('ok')
