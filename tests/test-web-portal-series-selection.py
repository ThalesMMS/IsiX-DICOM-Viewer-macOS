#!/usr/bin/env python3
"""The page of a study in the web portal sends by DICOM the series marked in it.

The checkboxes were in one form and the destination and Send in another, so the
request never said which series were marked and the whole study went:
- in study.html the checkboxes, the destination, Send and the anti-forgery
  proof are fields of one form, and no two forms have the same id;
- the script of the page, run here, disables Send while no series is marked,
  and leaves it enabled in a study of one series, which has no checkbox;
- the server sends the series marked, one or more; none when the page offers
  the choice and none is marked, which answers the error; and the whole study
  for a request without the field that says the choice was offered.

seriesToSend(of:selected:) is compiled as it is from WebPortalConnection+Data
with stand-ins for the study and its series.
"""
from html.parser import HTMLParser
from pathlib import Path
import json
import re
import shutil
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
page = (root / 'Horos/Resources/WebServicesHTML/English/study.html').read_text()
data = (root / 'Horos/Sources/WebPortalConnection+Data.swift').read_text()
failures = []


class Forms(HTMLParser):
    """The forms of a page: the id of each and the names of its fields."""

    def __init__(self):
        super().__init__()
        self.forms, self.open = [], None

    def handle_starttag(self, tag, attributes):
        attributes = dict(attributes)
        if tag == 'form':
            if self.open is not None:
                failures.append('a form is inside another, which no browser reads')
            self.open = (attributes.get('id'), [])
            self.forms.append(self.open)
        elif tag in ('input', 'button', 'select', 'textarea') and self.open is not None:
            self.open[1].append((attributes.get('name'), attributes.get('value'), attributes.get('class')))

    def handle_endtag(self, tag):
        if tag == 'form':
            self.open = None


# The template marks around the elements are no part of the page sent.
forms = Forms()
forms.feed(re.sub(r'%[\[\]](IF|FOREACH):[^%]*%|%ELSE:[^%]*%', '', page))
ids = [form for form, _ in forms.forms]
if len(ids) < 3 or None in ids or len(set(ids)) != len(ids):
    failures.append(f'the forms of the page are not told apart by their ids: {ids}')
sending = [(form, fields) for form, fields in forms.forms if any(name == 'dicomSend' for name, _, _ in fields)]
if len(sending) != 1:
    failures.append(f'{len(sending)} forms send by DICOM')
else:
    form, fields = sending[0]
    if not {'selected', 'dicomDestination', 'choosesSeries', 'formToken'} <= {name for name, _, _ in fields}:
        failures.append(f'the form that sends has only the fields {[name for name, _, _ in fields]}')
    if ('selected', '%Series.XID%', 'checkbox') not in fields or ('dicomSend', 'dicomSend', 'if_selection') not in fields:
        failures.append('the checkboxes of the series and Send are not of one form')
    if f"checkboxChanged(document.getElementById('{form}'));" not in page:
        failures.append('Send is not set when the page opens')
choice = '%[IF:Study.imageSeries.count>1%'
if choice + '<input type="hidden" name="choosesSeries"' not in page \
        or not re.search(re.escape(choice) + r'\s*<td[^>]*>\s*<input type="checkbox" class="checkbox" name="selected"', page):
    failures.append('the page offers the choice of series when it shows no checkbox')
studies = data[data.index('func studyPage(_ xid'):data.index('public func processLogsListHtml')]
if 'let sentSeries = self.seriesToSend(of: study, selected: selectedSeries)' not in studies or 'for series in sentSeries {' not in studies \
        or not re.search(r'if selectedImages\.count > 0 \{.*?\} else \{\s*response\.tokens\.addError\(NSLocalizedString\("Dicom send failed: no images selected', studies, re.S):
    failures.append('the images sent are not those of the series chosen, or none is no error')

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(2)


def between(text, start, end):
    at = text.index(start)
    return text[at:text.index(end, at) + len(end)]


MAIN = r'''
import Foundation
import JavaScriptCore

final class DicomSeries: NSObject {
    let name: String
    init(_ name: String) { self.name = name }
}
final class DicomStudy: NSObject {
    @objc let series: NSSet
    init(_ series: [DicomSeries]) { self.series = NSSet(array: series) }
}
func objcSet(_ object: AnyObject, _ selector: String) -> NSSet { object.value(forKey: selector) as! NSSet }
final class WebPortalConnection {
    let parameters: [String: Any]
    init(_ parameters: [String: Any]) { self.parameters = parameters }
    func parameter(_ key: String) -> Any? { parameters[key] }
SERIES_TO_SEND
    func sent(_ study: DicomStudy, _ selected: [Any]) -> [String] {
        seriesToSend(of: study, selected: selected as NSArray).map(\.name).sorted()
    }
}
var failed = false
func check(_ condition: Bool, _ what: String) { if !condition { print("FAIL: " + what); failed = true } }

let ct = DicomSeries("CT"), pet = DicomSeries("PET"), notes = DicomSeries("NOTES")
let study = DicomStudy([ct, pet, notes])
let page = WebPortalConnection(["choosesSeries": "1"]), other = WebPortalConnection([:])
check(page.sent(study, [ct]) == ["CT"], "one series marked")
check(page.sent(study, [ct, pet]) == ["CT", "PET"], "two series marked")
check(page.sent(study, []) == [], "none marked in a page that offers the choice")
check(page.sent(study, [study]) == [], "what is marked is no series")
check(other.sent(study, [pet]) == ["PET"], "one series named by another program")
check(other.sent(study, []) == ["CT", "NOTES", "PET"], "a request that names no series")

let script = JSContext()!
script.evaluateScript(CHECKBOX_CHANGED)
/// Whether Send is disabled in a form with these checkboxes; nil for one without any.
func isSendDisabled(_ marks: [Bool]?) -> Bool {
    let boxes = marks.map { "[" + $0.map { "{checked: \($0)}" }.joined(separator: ",") + "]" } ?? "undefined"
    return script.evaluateScript("""
        var send = {disabled: false};
        checkboxChanged({selected: \(boxes), getElementsByClassName: function(name) { return name == 'if_selection' ? [send] : []; }});
        send.disabled
        """).toBool()
}
check(isSendDisabled([false, false]), "Send is enabled without a series marked")
check(!isSendDisabled([false, true]), "Send is disabled with a series marked")
check(!isSendDisabled(nil), "Send is disabled in a study of one series")
script.evaluateScript("checkboxChanged(null)")
check(script.exception == nil, "the script fails: \(script.exception.map { "\($0)" } ?? "")")
exit(failed ? 1 : 0)
'''.replace('SERIES_TO_SEND', between(data, '    private func seriesToSend(', '\n    }\n')) \
   .replace('CHECKBOX_CHANGED', json.dumps(between(page, 'function checkboxChanged(', '\n}\n')))

with tempfile.TemporaryDirectory(prefix='horos-portal-series-') as tmp:
    folder = Path(tmp)
    (folder / 'main.swift').write_text(MAIN)
    build = subprocess.run(['xcrun', 'swiftc', str(folder / 'main.swift'), '-o', str(folder / 'probe')], capture_output=True, text=True)
    if build.returncode != 0:
        print(build.stderr[-4000:])
        failures.append('the harness did not compile')
    else:
        run = subprocess.run([str(folder / 'probe')], capture_output=True, text=True, timeout=120)
        print(run.stdout.strip())
        if run.returncode != 0:
            failures.append('the choice of the series')

for failure in failures:
    print('FAIL:', failure)
if failures:
    sys.exit(1)
print('PASS: a study is sent by DICOM with the series marked in its page')
