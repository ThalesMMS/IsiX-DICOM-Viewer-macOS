#!/usr/bin/env python3
"""A study that will not open says why, instead of answering success in silence.

Every order from outside the application - an XML-RPC `DisplaySeries` or
`DisplayStudy`, a `horos://` link from a worklist, a plugin - ends at
`-[BrowserController displayStudy:object:command:]`, which begins by selecting
the study in the database list. `selectThisStudy:` had five ways to return `NO`
and a sixth for an exception, logged nothing on any of them, and every caller
threw the answer away. The
XML-RPC reply said `error 0`. The link handler set `succeeded = YES` before
asking. No viewer appeared and nothing anywhere said why - which is what "the 2D
viewer never opened" reports are made of.

The reasons are distinct sentences, they name the study, and each refusal is
reported where it happens.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tests'))
from sources import source_text, class_text  # noqa: E402
failures = []


def strip(text):
    text = re.sub(r'//[^\n]*', '', text)
    return re.sub(r'/\*.*?\*/', '', text, flags=re.S)


def swift_block(text, at):
    """From `at` to the brace closing the first block that opens after it,
    outside comments and string literals."""
    index, depth, opened = at, 0, False
    while index < len(text):
        if text.startswith('//', index):
            index = text.find('\n', index)
            if index < 0:
                break
            continue
        if text.startswith('/*', index):
            index = text.index('*/', index) + 2
            continue
        if text[index] == '"':
            index += 1
            while text[index] != '"':
                index += 2 if text[index] == '\\' else 1
        elif text[index] == '{':
            depth, opened = depth + 1, True
        elif text[index] == '}':
            depth -= 1
            if opened and depth == 0:
                return text[at:index + 1]
        index += 1
    return ''


browser = class_text('BrowserController')
# The XML-RPC interface is Swift: XMLRPCInterface.swift and its extensions.
rpc = class_text('XMLRPCInterface')
# AppController is Swift.
application = class_text('AppController')

# --- the browser records a reason rather than a bare NO -----------------------
# The class is Swift: the property is BrowserController.swift's, kept with the
# state of opening viewers.
if '@objc public nonisolated dynamic var lastStudyNotOpenedReason: String! {' not in browser \
        or '@objc var lastStudyNotOpenedReason: String?' not in (root / 'Horos/Sources/BrowserState.swift').read_text():
    failures.append('the browser has nowhere to record why the last study did not open')

# The study selection is BrowserController+DatabaseSwitching.swift.
switching = strip((root / 'Horos/Sources/BrowserController+DatabaseSwitching.swift').read_text())
at = switching.find('@objc(selectThisStudy:)')
end = switching.find('private func rowOfListedStudy(', at)
body = switching[at:end] if at >= 0 and end > at else ''
if not body:
    failures.append('selectThisStudy: is gone')
else:
    # selectThisStudy: and the listing step it delegates to.
    bare = re.findall(r'return false\b', body)
    if bare:
        failures.append('selectThisStudy: still has %d silent refusal(s)' % len(bare))
    for reason in ('reasonForNoDatabase', 'reasonForNoStudy', 'reasonForUnknownDatabase',
                   'reasonForStudyOutsideAnyDatabase', 'reasonForStudyNotListed',
                   'reasonForErrorWhileSelecting'):
        if reason not in body:
            failures.append('selectThisStudy: never reports %s' % reason)
    # A study of the database is looked for in all of it when a filter hides it,
    # the modality included (BrowserStudySelection decides, in its module).
    if not re.search(r'listsEntireDatabase\(requested: switchingDatabase,.*?modality: horos_modalityFilterForQueries != nil\) \{\s*showEntireDatabase\(\)',
                     body, re.S):
        failures.append('selectThisStudy: refuses a study that only the modality menu hides')
    # The study that was found has to clear the last reason, or the next caller
    # to ask would be handed a stale one and report a failure that did not happen.
    if 'lastStudyNotOpenedReason = nil' not in body:
        failures.append('a study that does open leaves the previous reason in place')

refuse = switching.find('@objc(refuseToSelectStudy:reason:)')
if refuse < 0 or 'NSLog' not in switching[refuse:refuse + 400]:
    failures.append('the refusal is recorded on the browser and never logged')

# --- the XML-RPC opener acts on the answer -----------------------------------
for entry in ('_onMainThreadOpenObjectsWithIDs:', '_onMainThreadSelectObjectsWithIDs:'):
    at = strip(rpc).find('@objc(%s)' % entry)
    opener = strip(rpc)[at:at + 2500] if at >= 0 else ''
    if not opener:
        failures.append('%s is gone' % entry)
        continue
    if 'reportStudyNotOpened' not in opener:
        failures.append('%s does not say when nothing opened' % entry)
    # A reason left over from an older refusal would silence this one.
    if 'lastStudyNotOpenedReason = nil' not in opener:
        failures.append('%s does not clear the previous reason before trying' % entry)
    if not re.search(r'if browser\?\.display\(study, object: object, command: "\w+"\) \?\? false \{', opener):
        failures.append('%s still discards the answer from displayStudy:' % entry)

# --- and the link handler stops claiming success before it has it ------------
# From the image handler's flag to its end: getUrl:withReplyEvent: hands an
# image= link to ExternalRequestHandler.openImage (ExternalRequestHandler.swift).
get_url_at = application.find('    private func openImage(_ imageSpecifier: String) {')
get_url = swift_block(application, get_url_at) if get_url_at >= 0 else ''
at = get_url.find('var succeeded = false')
handler = get_url[at:] if at >= 0 else ''
if not handler:
    failures.append('the horos:// image handler is gone')
else:
    if re.search(r'succeeded = true\b', handler):
        failures.append('the link handler still records success before asking whether the study '
                        'opened, which also skips the whole-database search that follows')
    if handler.count('succeeded = self.browser?.display(') != 2:
        failures.append('the link handler does not take its answer from displayStudy: in both '
                        'searches')
    if 'HorosAlertPanel.run(' not in handler or 'lastStudyNotOpenedReason' not in handler:
        failures.append('somebody who clicked a link is still told nothing when no viewer opens')
    # Nothing may have matched at all, in which case the browser was never asked
    # and logged nothing: this line has to carry the reason and what was asked for.
    if not re.search(r'NSLog\([^\n]*\breason\b[^\n]*\bsopInstanceUID\b', handler):
        failures.append('the line the link handler logs does not carry both the reason and the '
                        'image the link asked for')
    if handler.count('lastStudyNotOpenedReason = nil') != 1:
        failures.append('the link handler does not clear the previous reason before searching')

for failure in failures:
    print('FAIL: %s' % failure)

main = r'''import Foundation

let uid = "1.2.826.0.1.3680043.8.498.102"
let reasons = [
    StudyNotOpenedReason.reasonForNoDatabase(),
    StudyNotOpenedReason.reasonForNoStudy(),
    StudyNotOpenedReason.reasonForStudyOutsideAnyDatabase(uid),
    StudyNotOpenedReason.reasonForUnknownDatabase(uid),
    StudyNotOpenedReason.reasonForStudyNotListed(uid),
    StudyNotOpenedReason.reasonForNoImageSeries(uid),
    StudyNotOpenedReason.reasonForErrorWhileSelecting(),
]
assert(Set(reasons).count == reasons.count, "the reasons have to be told apart")
for reason in reasons {
    assert(!reason.isEmpty && reason.count < 90, reason)
}

// The four that are about one study name it, so a log line is enough to go on.
for named in reasons[2..<6] {
    assert(named.contains(uid), named)
}
// An exception while searching does not claim the study is missing.
let raised = StudyNotOpenedReason.reasonForErrorWhileSelecting()
assert(!raised.lowercased().contains("no longer") && !raised.contains(uid), raised)
// And they read as a sentence without it, when the study has no UID to give.
assert(StudyNotOpenedReason.reasonForStudyNotListed(nil)
       == "That study is not in the database list")
assert(StudyNotOpenedReason.reasonForStudyNotListed("   ")
       == "That study is not in the database list")
assert(StudyNotOpenedReason.reasonForNoImageSeries(" 1.2.3 ").contains("(1.2.3)"))

// One word in front of every reason, so a search of the log finds them all.
assert(StudyNotOpenedReason.logPrefix().lowercased().contains("not opened"))

print("PASS: seven distinct reasons, the study named, one prefix in front of each")
'''

with tempfile.TemporaryDirectory(prefix='horos-study-not-opened-') as tmp:
    p = Path(tmp)
    (p / 'main.swift').write_text(main)
    subprocess.run(['swiftc', str(root / 'Horos/Sources/StudyNotOpenedReason.swift'),
                    str(p / 'main.swift'), '-o', str(p / 'test')], check=True)
    subprocess.run([str(p / 'test')], check=True)

if failures:
    sys.exit(1)
print('ok: every refusal to open a study is named, recorded and acted on by its caller')
