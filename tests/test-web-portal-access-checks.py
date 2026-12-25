#!/usr/bin/env python3
"""Access checks of the web portal's data handlers.

In WebPortalConnection (Data), Objective-C or Swift:
- changing a password needs the current password's hash: a request without
  sha1 used to pass, because [nil compare:] is NSOrderedSame;
- a federated XID opens only a database the federated search includes, never
  the arbitrary path the request encodes, and images reached through it are
  access-checked like studies and series;
- an identifier of a page sent before a rebuild of the database is not looked up
  through a context over the former index, which would read the study that has its
  number in the new one;
- with "Only accept WADO request from identified user", a WADO request of the
  portal needs a session or its token, whatever UIDs it names, and an account
  gets the studies of its own; the addresses the portal hands out carry the
  token of the session (what the page answers is test-web-portal-wado-page.py);
- the screen capture renders the image whose XID it is given: it used to read
  the request's xid again, which can name a series, and the exception it
  raised on the main thread ended the application;
- what the administrator did not give an account is refused by the route, not
  only hidden in the page: the archives, the reports, the albums, sending by
  DICOM, or to a computer the page does not offer, and deleting, which also
  needs its preference. The rules are PortalAccessRulesTests of the
  IsiXHTTPServer module and PortalSendDestinationTests of IsiXDICOMNetwork.
"""
from pathlib import Path
import re
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
from sources import source_path, source_text  # noqa: E402

name = 'WebPortalConnection+Data'
path = source_path(name)
text = source_text(name)
swift = path.suffix == '.swift'
failures = []


def body(pattern, source=name):
    text = source_text(source)
    match = re.search(pattern, text)
    if not match:
        failures.append(f'{source_path(source).name}: nothing matches {pattern!r}')
        return ''
    opening = text.index('{', match.end() - 1 if text[match.end() - 1] == '{' else match.end())
    depth = 0
    for index in range(opening, len(text)):
        if text[index] == '{':
            depth += 1
        elif text[index] == '}':
            depth -= 1
            if depth == 0:
                return text[opening:index + 1]
    return ''


# 1. Password change.
change = body(r'func changePassword\(', 'WebPortalConnection+Accounts')
if not re.search(r'\[sha1 length\]\s*>\s*0|\bsha1\.length\s*>\s*0|\bsha1(\?)?\.isEmpty\s*==\s*false|!\s*\(?sha1\b[^\n]*\.isEmpty', change):
    failures.append('changePassword does not require a non-empty sha1 before comparing it')

# 2. Federated XIDs.
xid = body(r'objectWithXID' + (r'\([^)]*\)[^{]*\{' if swift else r':\(NSString\*\)xid\s*\{'))
federated = xid[:xid.find('POD:')] if 'POD:' in xid else xid
if 'includedPaths().contains(where: { FederatedSearch.pathsEqual($0, origin) })' not in federated:
    failures.append('objectWithXID opens a federated origin without checking it is an included source')
if federated.find('includedPaths()') > federated.find('DicomDatabase(atPath:') >= 0:
    failures.append('objectWithXID opens the federated database before checking its origin')
if not re.search(r'DicomImage', federated):
    failures.append('objectWithXID does not check access to images reached through a federated XID')

if not 0 <= federated.find('if let idb, WebPortal.isIndexReplaced(under: idb) { return nil }') < federated.find('idb?.object('):
    failures.append('objectWithXID reads a federated study from an index a rebuild replaced, by the number it had there')

local = xid[xid.find('POD:'):]
if not re.search(r'o is DicomStudy \|\| o is DicomSeries \|\| o is DicomImage', local):
    failures.append('local images must pass the same access gate as series')
listed = body(r'func isListed\([^{]*\{')
if 'image.series?.study' not in local or 'guard self.isListed(s, for: user) else { return nil }' not in local \
        or 'WebPortalUser.lists(study, for: user)' not in listed or '!studyUID.isEmpty' not in listed:
    failures.append('a local image requires a permitted study with a persistent identity')

if swift:
    if 'try volumeResponse(operation as String)' not in body(r'func seriesPage\(\) throws \{'):
        failures.append('the series page must dispatch volume requests to the volume response handler')
    volume = body(r'func volumeResponse\([^)]*\) throws \{', 'WebPortalResponse')
    slice_info = body(r'func volumeSlice\([^)]*\) -> RegularCTStack.Slice\? \{', 'WebPortalResponse')
    gate = volume.find('let series = objectWithXID(xid) as? DicomSeries')
    if not 0 <= volume.find('isAuthenticated(), user != nil') < gate < volume.find('if operation == "grid"'):
        failures.append('volume metadata must require a signed-in user with access to the series')
    before_pixels = volume.split('DCMPix(', 1)[0]
    for check in ('private, no-store', 'objectWithXID(key as NSString) as? DicomImage',
                  'image.series == series', 'slice.key == id'):
        if check not in before_pixels:
            failures.append('volume frame missing a check before decoding: ' + check)
    if 'value("0020,000E") == series.seriesDICOMUID' not in slice_info:
        failures.append('the file must belong to the DICOM series, independently of its display sort key')

# 2b. WADO.
wado = body(r'func wadoPage\(\) throws \{')
gate = wado.find('(allowed, account) = self.wadoReader()')
if not 0 <= wado.find('if self.portal?.isWADOOnly ?? false {') < wado.find('allowed = ["studyUID", "seriesUID", "objectUID"]') < gate < wado.find('if !allowed {') < wado.find('let studyUID'):
    failures.append('only the portal that has no accounts may answer WADO by the three UIDs alone')
archive = wado.find('self.archivedFiles(')
if not 0 <= wado.find('if let account, let study, !self.mayRead(study, as: account)') < archive \
        or not 0 <= wado.find('!self.mayRead(image.series?.study, as: account)') < wado.find('image.completePath()'):
    failures.append('WADO sends a study without asking whether the account may read it')
if 'let token = self.wadoAddressToken' not in body(r'func studyPage\(_ xid: NSString\?\) throws \{') or '"&useOrig=true" + token' not in text:
    failures.append('the addresses of a .dcmURLs file carry no token')
if 'additionnalParameters=' not in body(r'func weasisXmlPage\(\) throws \{') or 'objcHTML(self.wadoAddressToken)' not in text:
    failures.append('the manifest of the Java viewer carries no token')

# 3. Screen capture.
capture = body(r'saveImageAsScreenCapture' + (r'\([^)]*\)[^{]*\{' if swift else r':\s*\(NSString\*\)\s*XID\s*\{'))
if re.search(r'objectWithXID[:(]\s*\[?\s*parameters', capture) or 'parameters' in capture.split('objectWithXID', 1)[-1][:80]:
    failures.append('saveImageAsScreenCapture reads the request xid instead of the XID it is given')
if not re.search(r'isKindOfClass[:(]\s*\[?DicomImage|as\?\s*DicomImage', capture):
    failures.append('saveImageAsScreenCapture does not check it was given an image')

# 4. What the administrator did not give the account. Each route asks before
# it reads or does anything, with the answer the page hides its button by.
def asks_first(where, code, permission, *actions):
    gate = re.search(r'guard PortalPermissions\(of: (self\.)?user\)\.' + permission + r' else \{ return self\.refuse\("', code)
    if not gate:
        failures.append(f'{where} does not ask for {permission}')
    for action in actions:
        if action not in code:
            failures.append(f'{where}: {action!r} is not where the test expects it')
        elif gate and gate.start() > code.index(action):
            failures.append(f'{where} asks for {permission} after {action!r}')


study_page = body(r'func studyPage\(_ xid: NSString\?\) throws \{')
list_page = body(r'func studyListPage\(\) throws \{')
asks_first('/report', body(r'func processReport\(\) \{'), 'readsReports', 'saveReportAsPdfInTmp()')
asks_first('.zip and .osirixzip', body(r'func processZip\(\) \{'), 'downloadsArchives', 'self.archivedFiles(')
asks_first('/albums.json', body(r'func processAlbumsJson\(\) \{'), 'seesAlbums', '.albums()')
asks_first('the send of a study', study_page, 'sendsImages', 'PortalSendDestination.named(by:', 'self.sendImages(')
asks_first('the deletion in a study', study_page, 'deletesImages', 'self.processDeleteObject(')
asks_first('the deletion in the list', list_page, 'deletesImages', 'self.processDeleteObject(')
for where, code in (('/studyList', list_page), ('/studyList.json', body(r'func processStudyListJson\(\) \{'))):
    if not 0 <= code.find('if self.studyList_requestsDeniedAlbum() { return self.refuse(') < code.find('self.studyList_requestedStudies('):
        failures.append(where + ' opens an album without asking whether the account may')
if text.count('self.processDeleteObject(') != 2 or text.count('self.sendImages(') != 1:
    failures.append('images are deleted or sent from a place this test does not read')
if '!PortalPermissions(of: self.user).seesAlbums' not in body(r'func studyList_requestsDeniedAlbum\(\) -> Bool \{'):
    failures.append('an album of the study list is not refused by the permission')
refusal = body(r'func refuse\(_ attempt: String\) \{')
if 'setStatusCode(403)' not in refusal or 'updateLogEntry(' not in refusal:
    failures.append('a refused request is not answered 403 and logged')
if not re.search(r'if let destination = PortalSendDestination\.named\(by: [^\n]*, among: self\.dicomSendDestinations\(\)\) \{', study_page):
    failures.append('a study is sent to a destination the page does not offer')
# A node that uses TLS is sent to with its settings: PortalSendDestinationTests
# says the entry holds them.
if 'self.sendImages(selectedImages, toDicomNode: destination.entry as NSDictionary)' not in study_page \
        or 'NSMutableDictionary(dictionary: dicomNodeDescription ?? [:])' not in body(r'func sendImages\([^{]*\{'):
    failures.append('a send does not take the whole entry of its node')
send = body(r'func sendFiles\(of todo: NSDictionary\?\) -> Bool \{')
if 'NSMutableDictionary(dictionary: todo ?? [:])' not in send or 'extraParameters: node as? [AnyHashable: Any])' not in send:
    failures.append('the TLS settings of the node do not reach the send')
if 'arrived = failure == nil' not in send or not re.search(r'log\(message \+ \([^\n]*sendFiles\(of: [^\n]*\) \? ": completed" : ": failed"\)\)', text):
    failures.append("the portal's log does not say how a send ended")
if 'self.dicomSendDestinations().map' not in study_page:
    failures.append('the page offers other destinations than the route accepts')
pages = source_text('WebPortalResponse')
for button, permission in (('proposeReport', 'readsReports'), ('proposeDicomSend', 'sendsImages'),
                           ('proposeZipDownload', 'downloadsArchives'), ('proposeDelete', 'deletesImages')):
    if f'PortalPermissions(of: user).{permission}' not in pages.split(f'matches("{button}")')[1].split('\n        }\n')[0]:
        failures.append(f'the button of {button} goes by another rule than its route')
for flag in ('isAdmin', 'downloadZIP', 'downloadReport', 'sendDICOMtoSelfIP', 'sendDICOMtoAnyNodes', 'canSeeAlbums'):
    if f'account.{flag} = user.{flag}?.boolValue ?? false' not in pages:
        failures.append(f'the permissions do not read {flag} of the account')

connection = source_text('WebPortalConnection')
held = body(r'public var independentDicomDatabase: DicomDatabase! \{', 'WebPortalConnection')
if 'return WebPortal.isIndexReplaced(under: database) ? nil : database' not in held \
        or 'return Self.isIndexReplaced(under: database) ? nil : database' not in body(r'public func threadDicomDatabase\(\) -> DicomDatabase\? \{', 'WebPortal'):
    failures.append('a request goes on with the database of its connection once a rebuild replaced the index')
session = source_text('WebPortalSession')
for method in ('createToken', 'containsToken', 'consumeToken'):
    assert 'requiresSecondFactor' in session.split('func ' + method + '(')[1][:210], method
assert 'requiresSecondFactor' in session.split('var wadoToken: String? {')[1][:120]
assert 'if !requiresSecondFactor && method?.isEqual(to: "GET")' in connection
assert 'WebPortalServer.secondFactor.isCurrent(grant' in connection
assert 'if requiresSecondFactor && server?.tlsIdentity == nil' in connection
assert 'if answeredFactor { return }' in connection
assert 'guard server?.tlsIdentity != nil, isAuthenticated(), user?.uploadDICOM?.boolValue == true' in connection
assert 'PortalFormRules.cookieAttributes(tls: wpc?.server?.tlsIdentity != nil)' in source_text('WebPortalResponse')

for failure in failures:
    print('FAIL: ' + failure)
if failures:
    sys.exit(1)
print(f'PASS: {path.name} checks the current password, federated origins and image access, and captures the image it is given, '
      'and refuses what the account was not given')
