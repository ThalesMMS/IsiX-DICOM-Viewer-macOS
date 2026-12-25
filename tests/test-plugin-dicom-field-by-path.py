#!/usr/bin/env python3
"""Call the path-based DicomFile selectors as an Objective-C plugin does.

The numeric selector answers one field; -valuesForDicomFields:forFile:, which
the export of study metadata reads, answers several, decoded in all the
character sets of the file as the import decodes them: a Japanese or Korean file
leaves the first one empty and changes to the others inside the value, and one
that declares none is read in the set the preferences choose."""
import json
import struct
import tempfile
from pathlib import Path

import isix_modules
import objc_exception_guards
from dicom_export_harness import ADAPTERS, OPENJPEG, ROOT, compile_step, driver, requirements

SOURCES = ROOT / 'Horos/Sources'
BRIDGE = r'''
#import "DicomFileDCMTKCategory.h"
#import "IsiXDCMTKDictionary.h"
#import "IsiXDCMTKFile.h"
#import "HorosObjCException.h"
'''

CALLER = r'''
#import "DicomFileDCMTKCategory.h"
#import <objc/runtime.h>

// The category uses no instance state.
@implementation DicomFile
@end

#define CHECK(expr) do { if (!(expr)) { fprintf(stderr, "Failed: %s\n", #expr); return 1; } } while (0)
int main(int argc, const char **argv) {
    @autoreleasepool {
        SEL query = @selector(getDicomFieldForGroup:element:forFile:);
        NSMethodSignature *signature = [DicomFile methodSignatureForSelector:query];
        CHECK(signature.numberOfArguments == 5);
        CHECK(!strcmp(signature.methodReturnType, @encode(id)));
        CHECK(!strcmp([signature getArgumentTypeAtIndex:2], @encode(int)));
        CHECK(!strcmp([signature getArgumentTypeAtIndex:3], @encode(int)));
        CHECK(!strcmp([signature getArgumentTypeAtIndex:4], @encode(id)));
        NSString *path = @(argv[1]);
        CHECK([[DicomFile getDicomFieldForGroup:0x10 element:0x10 forFile:path] isEqual:@"TEST^FIELD"]);
        CHECK([[DicomFile getDicomFieldForGroup:0x20 element:0x32 forFile:path] isEqual:@"15"]);
        CHECK([[DicomFile getDicomFieldForGroup:0x28 element:0x10 forFile:path] isEqual:@"64"]);
        CHECK([[DicomFile getDicomFieldForGroup:2 element:0x10 forFile:path] isEqual:@"1.2.840.10008.1.2.1"]);
        CHECK([DicomFile getDicomFieldForGroup:0x10 element:0x20 forFile:path] == nil);
        CHECK([DicomFile getDicomFieldForGroup:0x10010 element:0x10 forFile:path] == nil);
        CHECK([DicomFile getDicomFieldForGroup:0x10 element:-65520 forFile:path] == nil);
        CHECK([DicomFile getDicomFieldForGroup:0x10 element:0x10 forFile:@(argv[2])] == nil);
        CHECK([DicomFile getDicomFieldForGroup:0x10 element:0x10 forFile:@(argv[3])] == nil);
        CHECK([DicomFile getDicomFieldForGroup:0x10 element:0x10 forFile:nil] == nil);

        NSString *(^name)(int) = ^(int file) {
            NSDictionary *values = [DicomFile valuesForDicomFields:@[@"PatientName", @"(0008,0060)", @"PatientID"] forFile:@(argv[file])];
            // A field that is absent is absent from the answer.
            return values.count == 2 && [values[@"(0008,0060)"] isEqual:@"CT"]
                ? [values[@"PatientName"] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] : nil;
        };
        CHECK([name(4) isEqual:@"Yamada^Tarou=\u5c71\u7530^\u592a\u90ce"]);
        CHECK([name(5) isEqual:@"Hong^Gildong=\u6d2a^\u5409\u6d1e=\ud64d^\uae38\ub3d9"]);
        CHECK([name(6) isEqual:@"J\u00f6rg^M\u00fcller"]);
        CHECK([name(7) isEqual:@"\u5c71\u7530^J\u00f6rg"]);
        CHECK([name(8) isEqual:@"\u00b8\u00d2\u00d0\u00dd"]);
        [NSUserDefaults.standardUserDefaults registerDefaults:@{@"DefaultCharacterSetWhenAbsent": @"ISO_IR 144"}];
        CHECK([name(8) isEqual:@"\u0418\u0432\u0430\u043d"]);
        CHECK([name(6) isEqual:@"J\u00f6rg^M\u00fcller"]);
    }
    return 0;
}
'''


def element(group, number, vr, data):
    return struct.pack('<HH2sH', group, number, vr, len(data)) + data


with tempfile.TemporaryDirectory(prefix='isix-dicom-field-') as folder:
    work = Path(folder)
    answers = json.loads((ROOT / 'Horos/Resources/LaterPluginSDKAnswers.json').read_text())
    assert '+getDicomFieldForGroup:element:forFile:' not in answers['classes']['DicomFile']['neutral']
    flags, _ = requirements()
    (work / 'bridge.h').write_text(BRIDGE)
    (work / 'caller.m').write_text(CALLER)
    reading = (SOURCES / 'DicomFile+DICOMReading.swift').read_text()
    start = reading.index('enum DicomFileTag {')
    end = reading.index('\n}', reading.index('func dicomFileString(')) + 2
    (work / 'support.swift').write_text(objc_exception_guards.source(log=False)
                                        + '\nenum DCMPixParsedFileCache { static let lock = NSRecursiveLock() }\n'
                                        + reading[start:end])
    includes = ['-I' + str(SOURCES), '-I' + str(ADAPTERS)]
    jpeg = ['-I' + str(OPENJPEG / 'include')]
    objects = []
    for source in [ADAPTERS / 'IsiXDCMTKError.mm', ADAPTERS / 'IsiXDCMTKFile.mm',
                   ADAPTERS / 'IsiXDCMTKDictionary.mm', ADAPTERS / 'HorosJPEG2000Codec.cpp',
                   SOURCES / 'HorosObjCException.m', work / 'caller.m']:
        obj = str(work / (source.name + '.o'))
        compiler = ['clang'] if source.suffix == '.m' else ['clang++', '-std=gnu++17']
        compile_step(['xcrun', *compiler, '-mmacosx-version-min=15.0', '-fobjc-arc', '-Wno-incomplete-implementation',
                      *includes, *flags[:2], *jpeg, '-c', str(source), '-o', obj], source.name)
        objects.append(obj)
    swift = [str(SOURCES / name) for name in ('DICOMKeyword.swift', 'DICOMKeyword+Dictionary.swift',
                                              'DicomFile+DCMTKFields.swift')]
    compile_step(['xcrun', 'swiftc', '-swift-version', '6', '-parse-as-library', '-module-name', 'Horos',
                  '-import-objc-header', str(work / 'bridge.h'), *[arg for flag in includes for arg in ('-Xcc', flag)],
                  *isix_modules.module_flags('IsiXDICOMFile', work / 'modules'), *swift, str(work / 'support.swift'),
                  *objects, *flags[2:], str(OPENJPEG / 'lib/libopenjp2.a'), '-lc++', '-framework', 'Cocoa',
                  '-o', str(work / 'check')], 'DicomFile category and plugin caller')
    meta = element(2, 0x10, b'UI', b'1.2.840.10008.1.2.1\0')
    good = work / 'test field.dcm'
    good.write_bytes(bytes(128) + b'DICM' + element(2, 0, b'UL', struct.pack('<I', len(meta))) + meta
                     + element(0x10, 0x10, b'PN', b'TEST^FIELD')
                     + element(0x20, 0x32, b'DS', b'15\\2\\3')
                     + element(0x28, 0x10, b'US', struct.pack('<H', 64)))
    bad = work / 'truncated.dcm'
    bad.write_bytes(b'bad')
    named = []
    for title, declared, name in [
            ('japanese', b'\\ISO 2022 IR 87', b'Yamada^Tarou=\x1b$B;3ED\x1b(B^\x1b$BB@O:\x1b(B'),
            ('korean', b'\\ISO 2022 IR 149',
             b'Hong^Gildong=\x1b$)C\xfb\xf3^\x1b$)C\xd1\xce\xd4\xd7=\x1b$)C\xc8\xab^\x1b$)C\xb1\xe6\xb5\xbf'),
            ('latin', b'ISO_IR 100', 'J\u00f6rg^M\u00fcller'.encode('latin-1')),
            ('utf-8', b'ISO_IR 192', '\u5c71\u7530^J\u00f6rg'.encode()),
            ('undeclared', None, '\u0418\u0432\u0430\u043d'.encode('iso8859-5'))]:
        def even(value):
            return value + b' ' * (len(value) % 2)
        path = work / f'{title}.dcm'
        path.write_bytes(bytes(128) + b'DICM' + element(2, 0, b'UL', struct.pack('<I', len(meta))) + meta
                         + (element(8, 5, b'CS', even(declared)) if declared else b'')
                         + element(8, 0x60, b'CS', b'CT') + element(0x10, 0x10, b'PN', even(name)))
        named.append(path)
    driver(work / 'check', good, bad, work / 'missing.dcm', *named)
    print('PASS: DicomFile numeric selector, dataset, first value, meta header, absent tags and unreadable paths; '
          'several fields in the character sets of the file')
