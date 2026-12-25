#!/usr/bin/env python3
"""horos:// parsing is separate from LaunchServices and from the browser.

A worklist link that used to open a study started failing after Chrome 94. The
handler in AppController was already registered; the scheme is in Info.plist.
What was missing is a parser that can be checked on its own, so a blocked
external-protocol prompt is not mistaken for a bad URL, and DisplayStudy is
handed the parameters the query actually carried - including percent-encoded
values.

This compiles HorosSchemeURL.swift and drives it. The LaunchServices and
browser layers are test-horos-scheme-launch.py.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tests'))
from sources import source_text, class_text  # noqa: E402
import isix_modules  # noqa: E402
failures = []

source = root / 'Horos/Sources/HorosSchemeURL.swift'
# AppController is Swift.
application = class_text('AppController')
info = (root / 'Horos/Info.plist').read_text()
# DisplayStudy is Swift (XMLRPCInterface+Display.swift); the identifiers it reads
# are RISRequestRules.StudyIdentifiers of IsiXDICOMNetwork.
display = (root / 'Horos/Sources/XMLRPCInterface+Display.swift').read_text(encoding='utf-8')
display_rules = (root / 'Modules/IsiXDICOMNetwork/Sources/RISRequestRules.swift').read_text(encoding='utf-8')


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

DRIVER = r'''
import Foundation

func emit(_ key: String, _ value: String?) {
    print(key + "\t" + (value ?? "nil").replacingOccurrences(of: "\n", with: " "))
}

func diagnose(_ url: String) -> HorosSchemeDiagnosis {
    return HorosSchemeURL.parse(url)
}

func dump(_ key: String, _ diagnosis: HorosSchemeDiagnosis) {
    emit(key + ".layer", diagnosis.layer)
    emit(key + ".code", diagnosis.code)
    emit(key + ".method", diagnosis.invocation?.methodName)
    let parameters = diagnosis.invocation?.parameters ?? [:]
    let keys = parameters.keys.sorted().joined(separator: ",")
    emit(key + ".keys", keys)
    for name in parameters.keys.sorted() {
        emit(key + ".p." + name, parameters[name])
    }
    emit(key + ".image", diagnosis.invocation?.imageSpecifier)
}

let study = "2.25.287428555831697092999545823839393783259"
dump("display", diagnose("horos://?methodName=DisplayStudy&StudyInstanceUID=" + study))
dump("osirix", diagnose("osirix://?methodName=DisplayStudy&patientID=QA-A&StudyID=1"))
dump("encoded", diagnose("horos://?methodName=DisplayStudy&StudyInstanceUID=1.2.3%261.4"))
dump("quotedQ", diagnose("horos://?methodName=Retrieve&filterValue='a?b'"))
dump("quotedAnd", diagnose("horos://?methodName=Retrieve&filterValue='x&y'"))
// An apostrophe of a name is a character of it, not the start of a quote.
dump("apostrophe", diagnose("isix://?methodName=DisplayStudy&PatientName=O'BRIEN&StudyInstanceUID=1.2.3"))
dump("apostropheRetrieve", diagnose("isix://?methodName=Retrieve&filterKey=PatientName&filterValue=D'ANGELO^MARIA&serverName=PACS&then=Open"))
dump("twoApostrophes", diagnose("isix://?methodName=DisplayStudy&PatientName=N'DIAYE D'ARC&StudyInstanceUID=1.2.3"))
dump("leadingApostrophe", diagnose("isix://?methodName=DisplayStudy&PatientName='T HOOFT&StudyInstanceUID=1.2.3"))
dump("quotedThenMore", diagnose("isix://?methodName=Retrieve&filterValue='x&y'&other='a?b'&empty=''&last=O'NEIL"))
dump("image", diagnose("horos://?image=1.2.840.10008.1.2+1.2.3.4.5"))
dump("missing", diagnose("horos://?methodName=DisplayStudy"))
dump("emptyUID", diagnose("horos://?methodName=DisplayStudy&StudyInstanceUID="))
dump("noQuery", diagnose("horos://open"))
dump("http", diagnose("https://example.invalid/study"))
dump("retrieve", diagnose("horos://?methodName=Retrieve&serverName=WADOFIX&filterKey=StudyInstanceUID&filterValue=1.2.3"))
dump("plusNotSpace", diagnose("horos://?methodName=DisplayStudy&StudyInstanceUID=1.2.3+4"))
dump("methodCase", diagnose("osirix://?MethodName=Retrieve&ServerName=WADOFIX&filterKey=StudyInstanceUID&filterValue=1.2.3"))
dump("retrieveCase", diagnose("osirix://?methodName=Retrieve&retrieveOnlyIfNeeded=yes&ServerName=WADOFIX&filterKey=StudyInstanceUID&filterValue=1.2.3&then=Open"))
// isix:// is read as horos:// is: the same URLs, with the other scheme.
dump("isixDisplay", diagnose("isix://?methodName=DisplayStudy&StudyInstanceUID=" + study))
dump("isixUpper", diagnose("ISIX://?methodName=DisplayStudy&StudyInstanceUID=" + study))
dump("isixRetrieve", diagnose("isix://?methodName=Retrieve&serverName=WADOFIX&filterKey=StudyInstanceUID&filterValue=1.2.3"))
dump("isixImage", diagnose("isix://?image=1.2.840.10008.1.2+1.2.3.4.5"))
dump("isixMissing", diagnose("isix://?methodName=DisplayStudy"))
dump("isixNoQuery", diagnose("isix://open"))
dump("isixEncoded", diagnose("isix://?methodName=DisplayStudy&StudyInstanceUID=1.2.3%261.4"))
emit("isixDisplay.scheme", diagnose("isix://?methodName=DisplayStudy&StudyInstanceUID=" + study).invocation?.scheme)
emit("isixUpper.scheme", diagnose("ISIX://?methodName=DisplayStudy&StudyInstanceUID=" + study).invocation?.scheme)
dump("isixLike", diagnose("isixx://?methodName=DisplayStudy&StudyInstanceUID=" + study))
'''

swiftc = subprocess.run(['xcrun', '--sdk', 'macosx', '-f', 'swiftc'], capture_output=True, text=True)
results = {}
if swiftc.returncode != 0:
    failures.append('no swiftc here: %s' % (swiftc.stderr or '').strip())
elif not source.is_file():
    failures.append('HorosSchemeURL.swift is missing')
else:
    with tempfile.TemporaryDirectory(prefix='horos-scheme-url-') as directory:
        driver = Path(directory) / 'main.swift'
        driver.write_text(DRIVER)
        binary = Path(directory) / 'scheme-url'
        # The parser asks the module of the server's rules which schemes the
        # application declares.
        modules = isix_modules.module_flags('IsiXHTTPServer', Path(directory) / 'modules')
        built = subprocess.run(['xcrun', '--sdk', 'macosx', 'swiftc', '-framework', 'AppKit', *modules,
                                '-o', str(binary), str(source), str(driver)],
                               capture_output=True, text=True)
        if built.returncode != 0:
            failures.append('HorosSchemeURL.swift does not compile:\n%s' % built.stderr[-1500:])
        else:
            run = subprocess.run([str(binary)], capture_output=True, text=True)
            if run.returncode != 0:
                failures.append('the parser driver failed: %s' % run.stderr[-800:])
            for line in run.stdout.splitlines():
                key, _, value = line.partition('\t')
                results[key] = value


def expect(key, value, detail):
    got = results.get(key)
    if got != value:
        failures.append('%s: expected %r, got %r (%s)' % (key, value, got, detail))


if results:
    expect('display.layer', 'accepted', 'a DisplayStudy URL with a UID is valid')
    expect('display.code', 'ok', 'accepted URLs carry a stable code')
    expect('display.method', 'DisplayStudy', 'DisplayStudy must keep its method name')
    expect('display.p.StudyInstanceUID',
           '2.25.287428555831697092999545823839393783259',
           'DisplayStudy must receive the StudyInstanceUID from the query')

    expect('osirix.layer', 'accepted', 'osirix:// is the same handler')
    expect('osirix.p.patientID', 'QA-A', 'case of parameter names is preserved')
    expect('osirix.p.StudyID', '1', 'StudyID is an accepted DisplayStudy key')

    # Decode after splitting, so %26 stays inside the UID instead of becoming
    # a second parameter.
    expect('encoded.layer', 'accepted', 'a percent-encoded ampersand is still one UID')
    expect('encoded.p.StudyInstanceUID', '1.2.3&1.4',
           'percent-decoding must not resplit the query')
    if 'encoded.p.4' in results or results.get('encoded.keys', '').count(',') > 1:
        failures.append('encoded UID was split on the decoded ampersand: %r'
                        % results.get('encoded.keys'))

    expect('quotedQ.layer', 'accepted', 'quoted question marks are part of the value')
    expect('quotedQ.p.filterValue', 'a?b', 'quotes around a value are stripped')
    expect('quotedAnd.p.filterValue', 'x&y', 'quoted ampersands are part of the value')

    # A RIS sends the apostrophe of a name as it is: encodeURIComponent leaves it.
    expect('apostrophe.layer', 'accepted', "O'BRIEN does not take the parameters after it")
    expect('apostrophe.p.PatientName', "O'BRIEN", 'the apostrophe stays in the name')
    expect('apostrophe.p.StudyInstanceUID', '1.2.3', 'the UID after the name arrives')
    expect('apostropheRetrieve.keys', 'filterKey,filterValue,methodName,serverName,then', 'every parameter arrives')
    expect('apostropheRetrieve.p.filterValue', "D'ANGELO^MARIA", 'the apostrophe stays in the filter')
    expect('apostropheRetrieve.p.serverName', 'PACS', 'the server after the filter arrives')
    expect('apostropheRetrieve.p.then', 'Open', 'and so does then')
    expect('twoApostrophes.p.PatientName', "N'DIAYE D'ARC", 'two apostrophes inside a value are no quotes')
    expect('twoApostrophes.p.StudyInstanceUID', '1.2.3', 'the UID after two apostrophes arrives')
    expect('leadingApostrophe.p.PatientName', "'T HOOFT", 'an apostrophe that nothing closes opens no quote')
    expect('leadingApostrophe.p.StudyInstanceUID', '1.2.3', 'the UID after it arrives')
    expect('quotedThenMore.p.filterValue', 'x&y', 'a quoted value followed by others is one value')
    expect('quotedThenMore.p.other', 'a?b', 'a second quoted value is read')
    expect('quotedThenMore.p.empty', '', 'an empty quoted value is empty')
    expect('quotedThenMore.p.last', "O'NEIL", 'a name after quoted values keeps its apostrophe')

    expect('image.layer', 'accepted', 'an image= link is a valid invocation')
    expect('image.image', '1.2.840.10008.1.2+1.2.3.4.5',
           'the SOP Class + SOP Instance separator is a plus, not a space')

    expect('missing.layer', 'parser',
           'DisplayStudy without an identifier is a parser refusal, not a browser block')
    expect('missing.code', 'invalid-parameters',
           'the parser names the refusal')
    expect('emptyUID.layer', 'parser', 'an empty StudyInstanceUID is not an identifier')
    expect('emptyUID.code', 'invalid-parameters', 'empty UID is invalid-parameters')
    expect('noQuery.layer', 'parser', 'a horos URL with no query is a parser error')
    expect('http.layer', 'parser', 'another scheme is not this handler')

    expect('retrieve.layer', 'accepted', 'Retrieve does not need a DisplayStudy identifier')
    expect('retrieve.p.serverName', 'WADOFIX', 'Retrieve keeps its server name')
    expect('plusNotSpace.p.StudyInstanceUID', '1.2.3+4',
           '+ in a query value is not a space; image= uses it as a separator')

    # The parser reads methodName under that exact spelling: it names the
    # method, and is no parameter of it. The parameters keep the case they
    # came in, and the method reads them whatever it is.
    expect('methodCase.layer', 'parser', 'a link that writes methodName in another case names no method')
    expect('methodCase.code', 'missing-query', 'and is refused as a link with no method')
    expect('retrieveCase.layer', 'accepted', 'a Retrieve link with ServerName and then=Open is valid')
    expect('retrieveCase.method', 'Retrieve', 'the method is read from methodName')
    expect('retrieveCase.p.ServerName', 'WADOFIX', 'ServerName reaches the method as it was written')
    expect('retrieveCase.p.then', 'Open', 'then reaches the method as it was written')

    # isix:// is the scheme only this application declares: the same parser,
    # the same refusals.
    expect('isixDisplay.layer', 'accepted', 'an isix:// DisplayStudy URL with a UID is valid')
    expect('isixDisplay.method', 'DisplayStudy', 'isix:// keeps the method name')
    expect('isixDisplay.p.StudyInstanceUID', '2.25.287428555831697092999545823839393783259',
           'isix:// hands DisplayStudy the StudyInstanceUID')
    expect('isixDisplay.scheme', 'isix', 'the invocation names the scheme it came by')
    expect('isixUpper.layer', 'accepted', 'the scheme is read in any case')
    expect('isixUpper.scheme', 'isix', 'and named in lower case')
    expect('isixRetrieve.layer', 'accepted', 'isix:// Retrieve is valid')
    expect('isixRetrieve.p.serverName', 'WADOFIX', 'isix:// Retrieve keeps its server name')
    expect('isixImage.layer', 'accepted', 'an isix:// image= link is a valid invocation')
    expect('isixImage.image', '1.2.840.10008.1.2+1.2.3.4.5', 'with the plus kept')
    expect('isixMissing.layer', 'parser', 'isix:// DisplayStudy without an identifier is refused')
    expect('isixMissing.code', 'invalid-parameters', 'as horos:// is')
    expect('isixNoQuery.code', 'missing-query', 'an isix:// URL with no query is a parser error')
    expect('isixEncoded.p.StudyInstanceUID', '1.2.3&1.4', 'isix:// decodes after splitting')
    expect('isixLike.code', 'unsupported-scheme', 'a scheme that only starts like one is not one')

# --- getUrl uses the parser and still opens an image= link once --------------
# The façade hands the link to ExternalRequestHandler (ExternalRequestHandler.swift).
at = application.find('@objc(getUrl:withReplyEvent:) func getUrl(')
facade = swift_block(application, at) if at >= 0 else ''
if 'externalRequests.open(link:' not in facade:
    failures.append('getUrl: is gone, or no longer hands the link to ExternalRequestHandler')
at = application.find('    func open(link: String?) {')
handler = swift_block(application, at) if at >= 0 else ''
# What is done with a link once it may run.
at = application.find('    private func carryOut(_ invocation: HorosSchemeURL) {')
handler += swift_block(application, at) if at >= 0 else ''
at = application.find('    private func openImage(_ imageSpecifier: String) {')
image = swift_block(application, at) if at >= 0 else ''
at = application.find('struct LinkRequest: Sendable {')
request = swift_block(application, at) if at >= 0 else ''
if not handler or not image or not request:
    failures.append('the link handler is gone')
else:
    if 'HorosSchemeURL' not in handler:
        failures.append('getUrl: still parses the query inline instead of HorosSchemeURL')
    if 'HorosSchemeURL.parse(' not in handler:
        failures.append('getUrl: does not call the parser')
    if '.methodCall(' not in request or 'LinkRequest(' not in handler:
        failures.append('getUrl: no longer dispatches methodName')
    # The method runs off the main thread, in arrival order: DisplayStudy and
    # FindObject with PACS On-Demand wait up to 20 s for the study, which froze
    # the app, the Activity panel and the Dock.
    if 'linkQueue.async { request.run() }' not in handler:
        failures.append('getUrl: runs the XML-RPC method on the main thread')
    if 'private let linkQueue = DispatchQueue(label:' not in application:
        failures.append('the URL request queue is not a serial DispatchQueue')
    if 'invalid-parameters' not in handler and 'URL parser' not in handler:
        failures.append('getUrl: does not log a parser refusal')
    # One XML-RPC dispatch for a methodName URL: do not also treat it as image=.
    if handler.count('LinkRequest(') > 1 or request.count('.methodCall(') > 1:
        failures.append('getUrl: dispatches the XML-RPC method more than once')
    # The image= path that test-study-not-opened-reason.py watches must remain.
    if 'var succeeded = false' not in image:
        failures.append('the horos:// image handler is gone')
    if image.count('self.browser?.display(') < 2:
        failures.append('the image= search no longer asks displayStudy: twice')

# DisplayStudy still reads the keys the parser must populate.
display_at = display.find('private func findStudies(_ paramDict: NSDictionary?')
display_body = display[display_at:display_at + 2500] if display_at >= 0 else ''
rules_at = display_rules.find('public struct StudyIdentifiers')
rules_body = display_rules[rules_at:display_rules.find('public struct SeriesIdentifiers', rules_at)] if rules_at >= 0 else ''
if '@objc(DisplayStudy:error:)' not in display or not display_body:
    failures.append('DisplayStudy: is gone')
elif 'RISRequestRules.StudyIdentifiers { Self.parameter(paramDict, $0) }' not in display_body or not rules_body:
    failures.append('DisplayStudy: no longer reads its identifiers from the request')
else:
    for key in ('StudyInstanceUID', 'PatientID', 'AccessionNumber', 'StudyID'):
        if '"%s"' % key not in rules_body:
            failures.append('DisplayStudy: no longer reads %s' % key)

import plistlib  # noqa: E402
declared = [scheme for entry in plistlib.loads(info.encode()).get('CFBundleURLTypes', [])
            for scheme in entry.get('CFBundleURLSchemes', [])]
if sorted(declared) != ['horos', 'isix', 'osirix']:
    failures.append('Info.plist declares %r, not isix, horos and osirix, once each' % declared)
# The schemes the parser accepts are the ones the application declares.
rules = (root / 'Modules/IsiXHTTPServer/Sources/LinkSchemeHandlers.swift').read_text(encoding='utf-8')
listed = re.search(r'public static let declared = \[([^\]]*)\]', rules)
if not listed or sorted(re.findall(r'"(\w+)"', listed.group(1))) != sorted(declared):
    failures.append('the schemes of LinkSchemeHandlers.declared are not those of Info.plist')
# The alert of a link that arrives with the URL support off names the three.
if '[isix:// , horos:// , osirix://] is currently not activated!' not in application:
    failures.append('the alert of the URL support that is off does not name the three schemes')

for failure in failures:
    print('FAIL: %s' % failure)
if failures:
    sys.exit(1)
print('ok: horos:// parsing accepts DisplayStudy with a UID, keeps encoded '
      'and quoted values, rejects a DisplayStudy with no identifier as a parser '
      'error, and getUrl dispatches the parsed parameters once')
