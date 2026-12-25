#!/usr/bin/env python3
"""Text the web portal did not write reaches a page as text.

A patient's or a user's name, a DICOM node, what was typed in a form or put in
an address may hold markup. In the sources and the templates:

- a template token without an escape (%X: for HTML, %U: for an address) is one
  of the list below, each with what makes it safe; a new one fails here until
  it is escaped or its value is accounted for. The list was made by following
  every such token to the code that sets it;
- an error or a message is HTML the application writes, shown as it is: what it
  is formatted with goes through objcHTML, and one that is not the
  application's own string through objcHTMLString;
- the page number the study list writes in a script is a number;
- a predicate is never made of typed text: its format is a literal;
- a page is public by its path, decoded and without the query, and the pages
  the router knows by a beginning or an end are pages for that rule too;
- an upload is refused before its file is made.

How the escape itself reads is tests/test-web-portal-template-tokens.py, and
which paths are public is PortalAccessRulesTests of the IsiXHTTPServer module.
"""
from pathlib import Path
import re
import sys

root = Path(__file__).resolve().parents[1]
failures = []


def check(condition, message):
    if not condition:
        failures.append(message)


# What makes each raw token safe. An XID is a Core Data URI, or a federated one
# in base 64; Info's parameters are percent-encoded one by one.
RAW = {
    r'\w+(\.\w+)*\.XID': 'an identifier the application makes',
    r'Info\.(getParameters|allParameters)(\(.*\))?': 'percent-encoded by FormatParams',
    r'Info\.(newToken|SID)': 'random hexadecimal of the session',
    r'Info\.(WADOBaseURL|baseJnlpUrl|baseUrl)': 'the address of the portal',
    r'Session\.(Page|NumberOfPages|NumberOfStudies|FetchLimitPerPage)': 'a number',
    r'\w+\.count|\w+_Index2?': 'a number',
    r'Defaults\.temporaryUserDuration': 'a number of the preferences',
    r'\w+(\.\w+)*\.DateTime(\.Spanned)?': 'a date the application formats',
    r'(\w+\.)*[sS]eriesExtension': 'one of the application\'s own extensions',
    r'WebServerURL': 'the address of the portal, in an email',
    r'predicate': 'a query the application writes, in an email',
    r'Error|Message': 'HTML of the application: see below',
}
COMMAND = re.compile(r'^(\[|\]|IF\b|ELSE\b|FOREACH\b|INCLUDE\b|X:|XMLENC:|U:|URLENC:|LOCNUM:|#)')
raw_tokens = 0
templates = sorted(p for p in (root / 'Horos/Resources/WebServicesHTML').rglob('*') if p.suffix in ('.html', '.jnlp', '.xml'))
for path in templates:
    text = path.read_text(encoding='utf-8')
    # The engine's own reading: % opens a token that the next % closes.
    for number, line in enumerate(text.split('\n'), 1):
        for token in re.findall(r'%([^%\s][^%]*)%', line):
            if COMMAND.match(token) or not re.fullmatch(r'[A-Za-z][\w.]*(\([^)]*\))?', token):
                continue
            raw_tokens += 1
            check(any(re.fullmatch(pattern, token) for pattern in RAW),
                  f'{path.name}:{number}: %{token}% is written without an escape')
check(templates and raw_tokens > 20, f'only {raw_tokens} raw tokens found in {len(templates)} templates: they were not read')

data = (root / 'Horos/Sources/WebPortalConnection+Data.swift').read_text()
accounts = (root / 'Horos/Sources/WebPortalConnection+Accounts.swift').read_text()
messages = [line.strip() for line in (data + accounts).split('\n') if re.search(r'tokens\.add(Error|Message)\(', line)]
check(len(messages) > 25, f'only {len(messages)} messages found: they were not read')
for line in messages:
    argument = re.search(r'add(?:Error|Message)\((.*)\)$', line).group(1)
    if argument.startswith('NSLocalizedString('):
        continue
    if argument.startswith('String(format: NSLocalizedString('):
        after = re.sub(r'"(?:\\.|[^"\\])*"', '""', argument).split('comment: "")', 1)[-1]
        check(after == ')' or after.startswith(', objcHTML('), f'a message is formatted with raw text: {line}')
    else:
        check(argument.startswith('objcHTMLString('), f'a message is raw text: {line}')
check('.setObject(pageParameter' not in data, 'the page number is what the address says, not a number')

for name in ('WebPortalConnection+Data', 'WebPortalConnection', 'WebPortalUserLookup', 'WebPortal+Email+Log', 'WebPortalStudy'):
    source = (root / f'Horos/Sources/{name}.swift').read_text()
    for made in re.findall(r'NSPredicate\(format: ([^\n]*)', source):
        check(made.startswith('"') or made.startswith('format, arguments: $0)'), f'{name}: a predicate is made of text: {made}')
    check(not re.search(r"""(WITH|LIKE|CONTAINS|MATCHES)(\[\w+\])? '%@'|== '%@'""", source), f'{name}: a predicate is formatted with its value')

connection = (root / 'Horos/Sources/WebPortalConnection.swift').read_text()
rules = (root / 'Modules/IsiXHTTPServer/Sources/PortalPublicPaths.swift').read_text()
protected = connection[connection.index('func isPasswordProtected('):connection.index('func useDigestAccessAuthentication')]
check('HorosWebRequestPath(path?.components(separatedBy: "?").first), PortalPublicPaths.contains(page)' in protected,
      'a page is not judged by the path the router serves')
check('hasSuffix' not in protected and 'hasPrefix' not in protected, 'isPasswordProtected exempts by itself')
route = connection[connection.index('private func route('):connection.index('public override func supportsMethod')]
for kind, listed in (('prefix', 'pagePrefixes'), ('suffix', 'pageSuffixes')):
    known = set(re.findall(r'"([^"]+)"', re.search(listed + r' = \[(.*)\]', rules).group(1)))
    routed = set(re.findall(r'\b' + kind + r'\("([^"]+)"\)', route))
    check(routed and routed <= known, f'the router serves pages the public paths do not know: {sorted(routed - known)}')

piece = connection[connection.index('private func processDataChunkUnguarded('):connection.index('private func createUploadFile(')]
check(0 < piece.index('self.uploadSender().refusal') < piece.index('self.createUploadFile('), 'an upload is not judged before its file is made')
check('PortalBodyRules.refusal(length: contentLength)' in connection, 'a body is read whatever its size')

for failure in failures:
    print('FAIL:', failure)
if failures:
    sys.exit(1)
print(f'PASS: {raw_tokens} raw tokens accounted for in {len(templates)} templates, {len(messages)} messages, predicates, public paths and uploads')
