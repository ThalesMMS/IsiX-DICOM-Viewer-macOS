#!/usr/bin/env python3
"""Drawing a row of the database list neither writes to the database nor reads the disk.

Scrolling the list asks every visible cell for its value at every redraw, and
several columns answered with far more work than showing a value needs:

- the report date called -[DicomStudy reportImage], which merges duplicate
  report series, deletes objects and saves the context before sorting images;
- the report icon checked the file on disk, and cleared `reportURL` on the
  study, from inside -willDisplayCell:;
- the age ran one or two calendar computations per row;
- the number of series sorted the series of the study to count them;
- the bold font searched an array for every row;
- the origin of a federated row canonicalised two paths for every row.

The age cache and the report date are compiled from the sources and run here
against direct computation and against the latest-report rule; the
rest is checked in source. DicomStudy is Swift: its age code is
compiled into a library, with the calendar difference it keeps in
DicomStudy+CAPI.m, and the same Objective-C driver runs against it. The
cells of the list are Swift too (StudyListCellStyler.swift, over the rows of
BrowserController+OutlineDataSource.swift, and the federated name of
FederatedStudySearch.swift), with their rules in IsiXDatabase
(StudyListRowRules.swift): the report date is the module's cell value with
the app's latest report image.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

from sources import source_text, class_text
from isix_modules import build_module

root = Path(__file__).resolve().parents[1]
failures = []
study = source_text('DicomStudy')
capi = source_text('DicomStudy+CAPI')
browser = class_text('BrowserController')
outline = (root / 'Horos/Sources/BrowserController+OutlineDataSource.swift').read_text()
cells = (root / 'Horos/Sources/StudyListCellStyler.swift').read_text()
federated = (root / 'Horos/Sources/FederatedStudySearch.swift').read_text()
rules = (root / 'Modules/IsiXDatabase/Sources/StudyListRowRules.swift').read_text()
# The rules read the former titles of the columns, and the day a study was born, from these files of the same module.
helpers = [str(root / 'Modules/IsiXDatabase/Sources' / name) for name in ('StudyListColumnTitles.swift', 'StoredBirthDate.swift')]


def between(text, start, end):
    a = text.find(start)
    if a < 0:
        return None
    b = text.find(end, a + len(start))
    return text[a:b] if b >= 0 else None


def compile_library_and_run(name, swift, helper, code):
    """The Swift source, its Objective-C helper and production calendar in one library, and the
    Objective-C driver `code` linked against it and run."""
    with tempfile.TemporaryDirectory(prefix='horos-row-drawing-') as folder:
        folder = Path(folder)
        (folder / 'bridge.h').write_text('#import <Foundation/Foundation.h>\n'
                                         '#import "IsiXDICOMFile-Swift.h"\n'
                                         'void HorosDicomStudyYearsMonthsDays(NSDate *later, NSDate *sinceDate, '
                                         'NSInteger *years, NSInteger *months, NSInteger *days);\n')
        (folder / 'helper.m').write_text('#import "bridge.h"\n' + helper, encoding='utf-8')
        (folder / 'ages.swift').write_text('import IsiXDICOMFile\n' + swift, encoding='utf-8')
        (folder / (name + '.m')).write_text(code, encoding='latin1')
        library = folder / 'libages.dylib'
        # The production calendar: the DICOM date type of IsiXDICOMFile.
        modules = folder / 'modules'
        build_module('IsiXImaging', modules)
        build_module('IsiXDICOMFile', modules, ['-I', str(modules)])
        calendar_include = ['-I', str(modules)]
        steps = [['xcrun', 'clang', '-c', '-fno-objc-arc', '-fmodules', '-Wno-deprecated-declarations', *calendar_include, str(folder / 'helper.m'),
                  '-o', str(folder / 'helper.o')],
                 ['xcrun', 'swiftc', '-emit-library', '-module-name', 'AgeProbe', '-import-objc-header',
                  str(folder / 'bridge.h'), *calendar_include, str(folder / 'ages.swift'),
                  str(folder / 'helper.o'), str(modules / 'libIsiXDICOMFile.a'), str(modules / 'libIsiXImaging.a'),
                  '-o', str(library),
                  '-Xlinker', '-install_name', '-Xlinker', str(library)],
                 ['xcrun', 'clang', '-fno-objc-arc', '-Wno-deprecated-declarations', '-framework', 'Foundation',
                  str(folder / (name + '.m')), str(library), '-o', str(folder / name)]]
        for step in steps:
            built = subprocess.run(step, capture_output=True, text=True)
            if built.returncode != 0:
                failures.append('%s does not compile:\n%s' % (name, built.stderr[-2000:]))
                return None
        run = subprocess.run([str(folder / name)], capture_output=True, text=True)
        if run.returncode != 0:
            failures.append('%s failed:\n%s%s' % (name, run.stdout[-1500:], run.stderr[-1500:]))
            return None
        return run.stdout


# --- the age ------------------------------------------------------------------
# The cache and the computation, from DicomStudy.swift: the file-level cache and
# age, and the class methods; the calendar difference from DicomStudy+CAPI.m.
cache = between(study, '/// The database list asks for an age', '\n/// Core Data entity for a study.')
ages = between(study, '    @objc(yearOldFromDateOfBirth:)', '    @objc(displaySeriesWithSOPClassUID:andSeriesDescription:containingOnlyPixels:)')
calendar = between(capi, 'void HorosDicomStudyYearsMonthsDays(NSDate *later, NSDate *sinceDate, NSInteger *years, NSInteger *months, NSInteger *days)\n{', '\n}\n')
if cache is None or ages is None or calendar is None:
    failures.append('the age cache is gone from DicomStudy.swift')
else:
    AGE = r'''
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#define check(c) do { if (!(c)) { printf("FAIL: %s (line %d)\n", #c, __LINE__); return 1; } } while (0)
@interface DicomStudy : NSObject
+ (NSString*) yearOldAcquisition:(NSDate*) acquisitionDate FromDateOfBirth: (NSDate*) dateOfBirth;
+ (NSString*) computeYearOldAcquisition:(NSDate*) acquisitionDate FromDateOfBirth: (NSDate*) dateOfBirth;
+ (NSString*) yearOldFromDateOfBirth: (NSDate*) dateOfBirth;
+ (NSString*) computeYearOldFromDateOfBirth: (NSDate*) dateOfBirth;
@end
static int computed;
@implementation DicomStudy (Counted)
+ (NSString*) countedAcquisition:(NSDate*) a FromDateOfBirth: (NSDate*) b { computed++; return [self countedAcquisition: a FromDateOfBirth: b]; }
+ (NSString*) countedToday: (NSDate*) b { computed++; return [self countedToday: b]; }
@end
static void count(SEL original, SEL counted) {
    Class meta = object_getClass([DicomStudy class]);
    method_exchangeImplementations(class_getClassMethod(meta, original), class_getClassMethod(meta, counted));
}
int main(void) { @autoreleasepool {
    count(@selector(computeYearOldAcquisition:FromDateOfBirth:), @selector(countedAcquisition:FromDateOfBirth:));
    count(@selector(computeYearOldFromDateOfBirth:), @selector(countedToday:));
    NSDate *now = [NSDate date];
    NSMutableArray *births = [NSMutableArray array];
    // Newborns in days, months, the second year, adults, and a birth after the study.
    for (NSNumber *days in @[@0, @1, @6, @29, @31, @45, @200, @364, @366, @400, @700, @731, @4000, @20000, @-3])
        [births addObject: [now dateByAddingTimeInterval: -86400. * days.doubleValue]];
    [births addObject: [NSDate dateWithTimeIntervalSinceReferenceDate: -30. * 365.25 * 86400. + 43200.]];
    for (NSString *zone in @[@"America/Sao_Paulo", @"UTC", @"Asia/Tokyo"]) {
        [NSTimeZone setDefaultTimeZone: [NSTimeZone timeZoneWithName: zone]];
        for (NSDate *birth in births) {
            double minute = floor([NSDate timeIntervalSinceReferenceDate] / 60.);
            NSString *today = [DicomStudy yearOldFromDateOfBirth: birth];
            int before = computed;
            // Asked again, it is the kept answer, not a new computation - unless
            // the minute turned in between, which is when it is asked anew.
            check([[DicomStudy yearOldFromDateOfBirth: birth] isEqualToString: today]);
            check(computed == before || floor([NSDate timeIntervalSinceReferenceDate] / 60.) != minute);
            check([today isEqualToString: [DicomStudy computeYearOldFromDateOfBirth: birth]]);
            for (NSNumber *after in @[@0, @3, @40, @400, @9000]) {
                NSDate *acquired = [birth dateByAddingTimeInterval: 86400. * after.doubleValue + 3600.];
                NSString *age = [DicomStudy yearOldAcquisition: acquired FromDateOfBirth: birth];
                before = computed;
                check([[DicomStudy yearOldAcquisition: acquired FromDateOfBirth: birth] isEqualToString: age]);
                check(computed == before);
                check([age isEqualToString: [DicomStudy computeYearOldAcquisition: acquired FromDateOfBirth: birth]]);
            }
        }
    }
    // The time zone is part of the key: the same dates asked in another zone
    // are computed again, and agree with direct computation there.
    NSDate *birth = [NSDate dateWithTimeIntervalSinceReferenceDate: 3600.];
    NSDate *acquired = [birth dateByAddingTimeInterval: 29. * 86400. + 1800.];
    [NSTimeZone setDefaultTimeZone: [NSTimeZone timeZoneWithName: @"UTC"]];
    [DicomStudy yearOldAcquisition: acquired FromDateOfBirth: birth];
    int before = computed;
    [NSTimeZone setDefaultTimeZone: [NSTimeZone timeZoneWithName: @"America/Sao_Paulo"]];
    NSString *local = [DicomStudy yearOldAcquisition: acquired FromDateOfBirth: birth];
    check(computed == before + 1);
    check([local isEqualToString: [DicomStudy computeYearOldAcquisition: acquired FromDateOfBirth: birth]]);
    check([[DicomStudy yearOldAcquisition: nil FromDateOfBirth: birth] isEqualToString: @""]);
    check([[DicomStudy yearOldAcquisition: acquired FromDateOfBirth: nil] isEqualToString: @""]);
    check([[DicomStudy yearOldFromDateOfBirth: nil] isEqualToString: @""]);
    printf("ages ok\n");
    return 0;
}}
'''
    SWIFT = ('import Foundation\n\n' + cache +
             '\n@objc(DicomStudy)\npublic final class DicomStudy: NSObject {\n' + ages + '}\n')
    compile_library_and_run('ages', SWIFT, calendar + '\n}\n', AGE)

# --- the report date ----------------------------------------------------------
def swift_function(text, signature):
    """A top-level function of the file, without its isolation and access."""
    found = re.search(r'(?:@MainActor )?(?:private )?func ' + re.escape(signature) + r'.*?\n}\n', text, re.S)
    if not found:
        return None
    return found.group(0).replace('@MainActor ', '').replace('private func', 'func')


report_parts = [swift_function(outline, name) for name in ('rowValue(', 'objcElements(', 'latestReportImageDate(of item')]
if None in report_parts:
    failures.append('the report date column is gone from BrowserController+OutlineDataSource.swift')
else:
    REPORT = r'''
import Foundation

final class DICOMSOPClass: NSObject {
    static func isStructuredReport(_ uid: String?) -> Bool { uid?.hasPrefix("1.2.840.10008.5.1.4.1.1.88.") ?? false }
}

PARTS

func value(_ item: NSDictionary) -> Any? {
    let row = StudyListCell.Row(value: { item.object(forKey: $0) }, isDistant: { false }, isStudyObject: { false },
                                reportPluginDate: { nil }, latestReportDate: { latestReportImageDate(of: item) }, note: { nil },
                                displayName: { $0 }, numberOfImageSeries: { 0 }, localized: { $0 })
    return StudyListCell.objectValue(identifier: "reportURL", reportsMode: 0, hidePatientName: { false }, ageDisplay: { 0 }, row: row)
}
func check(_ condition: Bool, _ line: Int = #line) { if !condition { print("FAIL: line \\(line)"); exit(1) } }
func at(_ seconds: Double) -> NSDate { NSDate(timeIntervalSinceReferenceDate: seconds) }
func image(_ date: NSDate?) -> NSDictionary { date.map { ["date": $0] } ?? [:] }
func series(_ number: Int, _ name: String, _ sop: String, _ images: [NSDictionary]) -> NSDictionary {
    ["id": number, "name": name, "seriesSOPClassUID": sop, "images": NSSet(array: images)]
}
let sr = "1.2.840.10008.5.1.4.1.1.88.33", ct = "1.2.840.10008.5.1.4.1.1.2"
// Two report series, as a crash or a second machine leaves them: the latest image of either.
let twoReports: NSDictionary = ["type": "Study", "reportURL": "/r.docx", "series": NSSet(array: [
    series(5003, "OsiriX Report SR", sr, [image(at(100)), image(at(300))]),
    series(5003, "OsiriX Report SR", sr, [image(at(200)), image(nil)]),
    series(5003, "OsiriX ROI SR", sr, [image(at(900))]),
    series(1, "OsiriX Report SR", sr, [image(at(800))]),
    series(5003, "OsiriX Report SR", ct, [image(at(700))]),
    series(2, "Axial", ct, [image(at(1000))])])]
check((value(twoReports) as? NSDate) == at(300))
let undated: NSDictionary = ["type": "Study", "reportURL": "/r.docx", "series": NSSet(array: [series(5003, "OsiriX Report SR", sr, [image(nil)])])]
check(value(undated) == nil)
let noReport: NSDictionary = ["type": "Study", "series": NSSet(array: [series(5003, "OsiriX Report SR", sr, [image(at(5))])])]
check(value(noReport) == nil)
let aSeries: NSDictionary = ["type": "Series", "reportURL": "/r.docx"]
check(value(aSeries) == nil)
print("report ok")
'''.replace('PARTS', '\n'.join(report_parts))
    with tempfile.TemporaryDirectory(prefix='horos-row-drawing-') as folder:
        (Path(folder) / 'main.swift').write_text(REPORT)
        (Path(folder) / 'Rules.swift').write_text(rules)
        built = subprocess.run(['xcrun', 'swiftc', str(Path(folder) / 'Rules.swift'), *helpers, str(Path(folder) / 'main.swift'),
                                '-o', str(Path(folder) / 'report')], capture_output=True, text=True)
        if built.returncode != 0:
            failures.append('report does not compile:\n%s' % built.stderr[-2000:])
        else:
            run = subprocess.run([str(Path(folder) / 'report')], capture_output=True, text=True)
            if run.returncode != 0:
                failures.append('report failed:\n%s%s' % (run.stdout[-1500:], run.stderr[-1500:]))


# --- what drawing a row may do ------------------------------------------------
# The value of a cell: the cells' objectValue(identifier:item:), which
# -intOutlineView:... hands over to, with the module's StudyListCell and the
# hooks it reads (the report plugin, the latest report image, the note, the
# federated name, through the row the module reads); the display: the cells'
# willDisplay(_:column:item:outlineView:), which
# -outlineView:willDisplayCell:... hands over to, and the styling it calls,
# with the module's StudyListRowStyle.
value_method = between(cells, '    func objectValue(identifier: String, item: Any?) -> Any? {', '    /// The tool tip')
latest = swift_function(outline, 'latestReportImageDate(of item')
row_source = between(outline, 'extension StudyListRow: @MainActor StudyListRowSource {', '\n}\n')
list_name = between(federated, '    @MainActor static func listName(', '\n    }\n')
# The name asks which database the row comes from; that answer is part of it.
if list_name and 'Self.origin(of: item, besides: shown)' in list_name:
    origin = between(federated, '    @MainActor static func origin(of item', '\n    }\n')
    list_name = list_name + origin if origin else None
if value_method and latest and row_source and list_name and 'studyListCells.objectValue(identifier: identifier, item: item)' in \
        (between(outline, '    @objc(intOutlineView:objectValueForTableColumn:byItem:)', '    @objc(outlineView:objectValueForTableColumn:byItem:)') or ''):
    value_method += latest + row_source + list_name
else:
    value_method = None
display_method = between(cells, '    func willDisplay(', '\n}\n')
if 'studyListCells.willDisplay(cell, column: tableColumn, item: item, outlineView: outlineView)' not in outline:
    display_method = None
for name, body in (('the value of a cell', value_method), ('the display of a cell', display_method), ('the module', rules)):
    if body is None:
        failures.append('%s: the method is gone' % name)
        continue
    for forbidden, why in (('reportImage', 'merges report series and saves'),
                           ('fileExists', 'reads the disk'),
                           ('forKey: "reportURL"', 'edits the study'),
                           ('.save(', 'saves the database'),
                           ('originalOutlineViewArray', 'searches an array for every row')):
        if forbidden in body:
            failures.append('%s %s (%s)' % (name, why, forbidden))
if value_method and 'numberOfImageSeries()' not in value_method:
    failures.append('the number of series is not counted without sorting')
if value_method and 'origin !== shown' not in value_method:
    failures.append('the origin of every row is compared by canonical path')
if display_method and 'horos_originalOutlineViewStudiesContains(item)' not in display_method:
    failures.append('the bold font no longer asks the set of original studies')

# The set follows the array: nothing assigns the array except the one method
# that rebuilds both.
# Both are assigned by setOriginalOutlineViewArray(_:) of the study list's
# state (BrowserState.swift), whose setters are private, through
# horos_setOriginalOutlineViewArray(_:), which -rememberOriginalOutlineViewArray:
# calls; the Swift has no other way to set them.
assigning = browser + (root / 'Horos/Sources/BrowserState.swift').read_text()
swift_list = (root / 'Horos/Sources/BrowserController+StudyList.swift').read_text()
if assigning.count('originalOutlineViewArray = ') != 1 or assigning.count('originalOutlineViewStudies = ') != 1 \
        or 'horos_setOriginalOutlineViewArray(array)' not in swift_list:
    failures.append('originalOutlineViewArray can be assigned without rebuilding its set')

# The unsorted count is the sorted one's predicate.
count = between(study, 'func numberOfImageSeries() -> UInt', '\n    }\n')
if count is None or 'DicomStudy.displaySeries(withSOPClassUID: series.seriesSOPClassUID, andSeriesDescription: series.name)' not in count:
    failures.append('numberOfImageSeries does not count what imageSeries lists')
# The value the «# series» column sorts by is that count too.
if 'NSNumber(value: Int32(truncatingIfNeeded: self.numberOfImageSeries()))' not in (between(study, 'func noSeries() -> NSNumber!', '\n    }\n') or ''):
    failures.append('the «# series» column does not sort by what numberOfImageSeries counts')
if 'return self.imageSeriesContainingPixels(false)' not in study or \
        'return self.displaySeries(withSOPClassUID: uid, andSeriesDescription: description, containingOnlyPixels: false)' not in study:
    failures.append('imageSeries no longer lists what numberOfImageSeries counts')

for failure in failures:
    print('FAIL: %s' % failure)
if failures:
    sys.exit(1)
print('ok: drawing a row of the database list neither saves, edits nor reads the disk; the age '
      'is kept per input, time zone and minute, and the report date is the latest report')
