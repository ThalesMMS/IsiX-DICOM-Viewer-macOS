#!/usr/bin/env python3
"""The fields of an OpenDocument report are filled in the page header and footer too.

An .odt keeps its body in content.xml and its page headers and footers in
styles.xml. Only content.xml was filled in, so a letterhead with the patient's
data came out with the names of the fields. And a value with a character that
XML cannot hold - a control character out of a DICOM attribute - made the
filled document invalid, and the whole report was refused.

The production functions are compiled here and create reports from synthetic
packages made by this test. No editor is opened.
"""
from pathlib import Path
import subprocess
import sys
import tempfile
import zipfile

root = Path(__file__).resolve().parents[1]
failures = []

DRIVER = r'''
#import "HorosReportFields.h"
#import "HorosOpenDocument.h"

int main(int argc, const char **argv)
{
    @autoreleasepool {
        // Half of a surrogate pair cannot be written in a UTF-8 argument.
        unichar half = 0xD83D;
        NSDictionary *values = @{
            @"name": @"Synthetic \u00c9t\u00e9 & <Patient>",
            @"patientID": @"ID\v\x01" "42",
            @"comment": [@"one\ttwo\nthree \U0001F600" stringByAppendingString:[NSString stringWithCharacters:&half length:1]],
        };
        NSError *error = nil;
        BOOL created = HorosCreateOpenDocument(@(argv[1]), @(argv[2]), ^(NSMutableString *xml) {
            HorosFillReportXML(xml, values, ^NSString *(NSString *field) { return [@"DICOM " stringByAppendingString:field]; });
        }, &error);
        return created ? 0 : 1;
    }
}
'''

OFFICE = 'xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0" xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0"'
FIELDS = '\u00abname\u00bb|\u00abpatientID\u00bb|\u00abcomment\u00bb|\u00abDICOM_FIELD:Modality\u00bb|\u00abnot a field\u00bb'
FILLED = 'Synthetic \u00c9t\u00e9 &amp; &lt;Patient&gt;|ID42|one\ttwo\nthree \U0001f600|DICOM Modality|\u00abnot a field\u00bb'
CONTENT = ('<?xml version="1.0" encoding="UTF-8"?>\n<office:document-content %s><office:body><office:text><text:p>%s</text:p>'
           '</office:text></office:body></office:document-content>' % (OFFICE, FIELDS))
STYLES = ('<?xml version="1.0" encoding="UTF-8"?>\n<office:document-styles %s><office:master-styles><style:master-page style:name="Standard">'
          '<style:header><text:p>%s</text:p></style:header><style:footer><text:p>%s</text:p></style:footer>'
          '</style:master-page></office:master-styles></office:document-styles>' % (OFFICE, FIELDS, FIELDS))
OTHERS = {
    'mimetype': b'application/vnd.oasis.opendocument.text',
    'meta.xml': '<meta>\u00abname\u00bb</meta>'.encode(),
    'Pictures/logo.png': bytes(range(256)) * 300,
    'META-INF/manifest.xml': b'<manifest/>\r\n',
}


def package(path, **parts):
    with zipfile.ZipFile(path, 'w', zipfile.ZIP_DEFLATED) as archive:
        for name, data in {**OTHERS, **{part + '.xml': text.encode() for part, text in parts.items()}}.items():
            archive.writestr(name, data)


def contents(path):
    with zipfile.ZipFile(path) as archive:
        return {name: archive.read(name) for name in archive.namelist()}


with tempfile.TemporaryDirectory(prefix='isix-odt-') as directory:
    work = Path(directory)
    (work / 'main.m').write_text(DRIVER, encoding='utf-8')
    built = subprocess.run(['xcrun', 'clang', '-fobjc-arc', '-I', str(root / 'Horos/Sources'), str(work / 'main.m'),
                            '-framework', 'Foundation', '-larchive', '-o', str(work / 'create')], capture_output=True, text=True)
    if built.returncode:
        print('FAIL: the report functions do not compile:\n' + built.stderr[-3000:])
        sys.exit(1)

    def create(name, **parts):
        """The files of the report made from a template of these parts; None when it is refused."""
        template, report = work / (name + '.odt'), work / (name + '-report.odt')
        package(template, **parts)
        ran = subprocess.run([str(work / 'create'), str(template), str(report)], capture_output=True, text=True, timeout=60)
        if ran.returncode not in (0, 1):
            failures.append('%s: the driver ended with %d: %s' % (name, ran.returncode, ran.stderr[-500:]))
        return contents(report) if report.exists() else None

    made = create('letterhead', content=CONTENT, styles=STYLES)
    if made is None:
        failures.append('a value with a control character refused the report')
    else:
        for part, text in (('content.xml', CONTENT), ('styles.xml', STYLES)):
            if made.pop(part) != text.replace(FIELDS, FILLED).encode():
                failures.append('the fields of %s are not all filled in' % part)
        if made != OTHERS:
            failures.append('the other files of the package are not those of the template')

    made = create('without-styles', content=CONTENT)
    if made is None or made.pop('content.xml') != CONTENT.replace(FIELDS, FILLED).encode() or made != OTHERS:
        failures.append('a package without styles.xml is not filled in')

    if create('broken-styles', content=CONTENT, styles=STYLES[:-5]) is not None:
        failures.append('a report was published with a styles.xml that is not XML')

for failure in failures:
    print('FAIL: ' + failure)
if failures:
    sys.exit(1)
print('ok: the body, header and footer of an OpenDocument report are filled in, whatever characters the values have')
