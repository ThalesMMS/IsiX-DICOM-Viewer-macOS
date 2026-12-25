#!/usr/bin/env python3
"""Next Patient closes the viewers only when it has a patient to open.

-[BrowserController loadNextPatient::::keyImagesOnly:] closed every viewer and
then looked for the exam in the study list: at the end of the list, or with the
exam hidden by a search, an album or a filter, everything closed and nothing
opened. It also counted from the exam of the active window, which can be a
prior one opened to compare. The row to open is PatientNavigation's (IsiXImaging,
with its own tests); checked here is that the browser asks for it with the
studies of every viewer before anything closes, and says why when there is none.
"""
from pathlib import Path

root = Path(__file__).resolve().parents[1]
source = (root / 'Horos/Sources/ViewerOpener+Navigation.swift').read_text(encoding='utf-8')


def member(signature):
    start = source.index(signature)
    return source[start:source.index('\n    }\n', start)]


command = member('    func loadNextPatient(')
change = member('    private func changePatient(')
destination = command.index('PatientNavigation.destination(')
assert command.index('processGraph.viewerRegistry.displayedViewers') < destination and 'shown: shown' in command, \
    'the patient is counted from the active window alone'
assert 'horos_originalOutlineViewArray ?? browser.horos_outlineViewArray' in command, 'the list walked is not the one that was found'
assert not any(closing in command for closing in ('.close()', 'orderOut(', '.save(')), 'the viewers close before there is a patient to open'
cases = command[command.index('switch destination'):]
end, missing, row = (cases.index('case .%s' % name) for name in ('endOfList', 'notListed', 'row('))
assert end < missing < row and 'NSSound.beep()' in cases[end:missing], 'the end of the list makes no sound'
assert 'tellPatientIsNotListed(' in cases[missing:row] and 'reasonForStudyNotListed' in member('    private func tellPatientIsNotListed('), \
    'nothing says that the exam is not in the list'
assert source.count('changePatient(from:') == 1 and 'changePatient(from:' in cases[row:], 'the patient changes without a row to open'
assert change.index('.save(for: .automatic)') < change.index('.close()') < change.index('retrieveComparativeStudy(distant') < change.index('databaseOpenStudy(local)')
print('PASS: Next Patient finds the row to open first, and closes the viewers only for it')
