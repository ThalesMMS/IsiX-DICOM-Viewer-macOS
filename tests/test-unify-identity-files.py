#!/usr/bin/env python3
"""Unify Patient Identity and Merge Studies keep the former identity in the files.

With "Database & DICOM", the files of a study that takes another identity keep
the names and IDs it had in OtherPatientNames and OtherPatientIDs. Two faults:

* the existing values were read crossed (OtherPatientIDs into the names,
  OtherPatientNames into the IDs) and from the file of the study whose identity
  is kept, so a file's own former identities went to the other field or were
  lost;
* a name the file's character set cannot encode was refused by the writer in
  silence: a file without Specific Character Set, read as Latin-1, lost a
  former name such as «Anonˆ» (U+02C6).

The writer now says, per file, which character set the text needs: none when
the file's own encodes it, ISO_IR 192 when the file declares none and holds
only ASCII text, and a refusal otherwise, naming the file's character set for
the alert. Unify declares ISO_IR 192 before
writing, and rejects the whole batch when a file would refuse a value.
The reader returns a date object for the birth date. Verify the editor
requires DA text and accepts the conversion in the date's own time zone.

A merge compares the whole patient, and not the name and the ID alone: a file
of the same name and ID keeps its own Other Patient fields and gets the date of
birth of the study that stays, empty when that study has none.

The files of every class the app keeps take the new identity: a breast
tomosynthesis and an Enhanced PET were refused, and with them the whole batch.
They get the new Patient ID with the pixels and the transfer syntax they had.
So do those of any other class, a vendor's private one or a digital slide, whose
private elements and pixels stay byte for byte. Refused are those that could not
be written again without loss, for an element with a VR DCMTK does not know or an
unknown transfer syntax. Which files of a set these are is known before the first
is written (refusalsOfFiles:): Unify and Merge name them, ask whether to go on
without them, and say in their alert why a file was refused.

The production writer (the DCMTK tag editor adapter, IsiXDCMTKTagEditor.mm:
its static helpers, the NSArray writer and the character-set method) is
compiled against the
build's DCMTK and run on synthetic files; the values read back are the bytes in
the files. The BrowserController wiring is read from the source: Unify and
Merge are Swift (StudyMergeJob.swift), with the rules of the former
identity and the character set in IsiXDatabase (StudyListRowRules.swift), and
reach the writer's character-set method through XMLController+DICOMEditing.swift.
"""
from pathlib import Path
import os
import struct
import subprocess
import sys
import tempfile

import harness_defaults

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tests'))
from dcmtk_build import BUILD, dcmtk_dictionary  # noqa: E402
from isix_modules import dicom_file_flags  # noqa: E402

dcmtk = BUILD / 'DCMTK.build/Install'
archives = [dcmtk / ('lib/lib%s.a' % name) for name in ('dcmdata', 'oflog', 'ofstd', 'oficonv')]
missing = [str(path) for path in [dcmtk / 'include/dcmtk/config/osconfig.h', *archives] if not path.is_file()]
if missing:
    print('skipped: needs a current build from script/build_and_run.sh --verify: ' + missing[0])
    sys.exit(2)

source = (root / 'Horos/Sources/Adapters/DCMTK/IsiXDCMTKTagEditor.mm').read_bytes().decode('latin1')


def between(text, start, end):
    begin = text.index(start)
    return text[begin:text.index(end, begin)]


# The adapter turns a C++ exception of one file into a refusal through its guard
# (IsiXDCMTKInternal.hpp); the harness gives the methods an equivalent, and calls
# them under the selectors the harness has always called.
GUARD = r'''
static NSString * const IsiXDCMTKConditionTextKey = @"IsiXDCMTKConditionText";
template <typename Body>
static BOOL IsiXDCMTKGuard(NSError **error, const char *operation, Body &&body)
{
    NSError *failure = nil;
    try { failure = body(); }
    catch (const std::exception &e) {
        failure = [NSError errorWithDomain:@"IsiXDCMTK" code:1 userInfo:@{IsiXDCMTKConditionTextKey: @(e.what())}];
    }
    if (failure && error) *error = failure;
    return failure == nil;
}
'''
extraction = GUARD + between(source, 'typedef struct', '@implementation IsiXDCMTKTagEditor')
writer = between(source, '+ (BOOL)modifyFiles:(NSArray *)dicomFiles withEntries:(NSArray *)tagAndValues reasons:',
                 '\n\n+ (NSString *)characterSetToDeclareForValues').replace(
    '+ (BOOL)modifyFiles:(NSArray *)dicomFiles withEntries:(NSArray *)tagAndValues reasons:(NSArray **)reasons',
    '+ (BOOL) modifyDicom:(NSArray*) tagAndValues dicomFiles:(NSArray*) dicomFiles reasons:(NSArray**) reasons')
before = between(source, '+ (NSDictionary<NSString *, NSString *> *)refusalsOfFiles:', '\n\n+ (BOOL)modifyFiles:')
declare = between(source, '+ (NSString *)characterSetToDeclareForValues:', '\n\n+ (BOOL)replaceStringValues').replace(
    '+ (NSString *)characterSetToDeclareForValues:(NSArray *)values inFileAtPath:(NSString *)path refused:(BOOL *)refused',
    '+ (NSString*) characterSetToDeclareForValues:(NSArray*) values inDicomFile:(NSString*) path refused:(BOOL*) refused').replace(
    'characterSetToDeclareForValues:values inFileAtPath:path refused:refused reason:NULL',
    'characterSetToDeclareForValues:values inDicomFile:path refused:refused reason:NULL')

# The shared code-page table and absent-charset preference: IsiXDICOMFile's.
character_set = """
@interface NSString (HarnessEncoding)
+ (NSStringEncoding)encodingForDICOMCharacterSet:(NSString *)charset;
@end
@implementation NSString (HarnessEncoding)
+ (NSStringEncoding)encodingForDICOMCharacterSet:(NSString *)charset { return [DCMCharacterSet encodingForDICOMCharacterSet:charset]; }
@end
"""


def element(group, number, vr, payload):
    if len(payload) % 2:
        payload += b'\x00' if vr == b'UI' else b' '
    if vr in (b'OB', b'OW', b'SQ', b'UT', b'UN', b'ZZ'):
        return struct.pack('<HH2sHI', group, number, vr, 0, len(payload)) + payload
    return struct.pack('<HH2sH', group, number, vr, len(payload)) + payload


def multiframe(encapsulated):
    """Two frames of 4 x 4 pixels of 16 bits, native, or as the fragments of a
    compressed syntax, which the editor copies without decoding."""
    header = (element(0x0028, 0x0002, b'US', struct.pack('<H', 1)) + element(0x0028, 0x0004, b'CS', b'MONOCHROME2')
              + element(0x0028, 0x0008, b'IS', b'2') + element(0x0028, 0x0010, b'US', struct.pack('<H', 4))
              + element(0x0028, 0x0011, b'US', struct.pack('<H', 4)) + element(0x0028, 0x0100, b'US', struct.pack('<H', 16))
              + element(0x0028, 0x0101, b'US', struct.pack('<H', 16)) + element(0x0028, 0x0102, b'US', struct.pack('<H', 15))
              + element(0x0028, 0x0103, b'US', struct.pack('<H', 0)))
    if not encapsulated:
        return header + element(0x7fe0, 0x0010, b'OW', bytes(range(64)))
    first, second = b'\xff\xd8first frame\xff\xd9\x00', b'\xff\xd8the second\xff\xd9'
    # The offset table, then a fragment for each frame.
    items = b''.join(struct.pack('<HHI', 0xfffe, 0xe000, len(f)) + f for f in (struct.pack('<II', 0, 8 + len(first)), first, second))
    return header + struct.pack('<HH2sHI', 0x7fe0, 0x0010, b'OB', 0, 0xffffffff) + items + struct.pack('<HHI', 0xfffe, 0xe0dd, 0)


SECONDARY_CAPTURE = b'1.2.840.10008.5.1.4.1.1.7'
EXPLICIT_LITTLE = b'1.2.840.10008.1.2.1'
VENDOR_CLASS = b'1.3.46.670589.11.0.0.12.1'
# A private block: text, numbers, a value of unknown representation and a sequence.
PRIVATE = (element(0x0021, 0x0010, b'LO', b'VENDOR BLOCK') + element(0x0021, 0x1001, b'FD', struct.pack('<d', 1.25))
           + element(0x0021, 0x1002, b'UN', b'\x00\xff\x01\xfe') + element(0x0021, 0x1003, b'SH', b'kept')
           + struct.pack('<HH2sHI', 0x0021, 0x1004, b'SQ', 0, 0xffffffff) + struct.pack('<HHI', 0xfffe, 0xe000, 0xffffffff)
           + element(0x0021, 0x0010, b'LO', b'VENDOR BLOCK') + element(0x0021, 0x1001, b'OB', b'\x07\x08')
           + struct.pack('<HHI', 0xfffe, 0xe00d, 0) + struct.pack('<HHI', 0xfffe, 0xe0dd, 0))


def fixture(number, charset=None, description=b'Unify fixture', other_names=b'', other_ids=b'', storage=SECONDARY_CAPTURE,
            syntax=EXPLICIT_LITTLE, pixels=b''):
    uid = b'1.2.826.0.1.3680043.8.498.1358%d' % number
    meta = (element(0x0002, 0x0002, b'UI', storage) + element(0x0002, 0x0003, b'UI', uid)
            + element(0x0002, 0x0010, b'UI', syntax) + element(0x0002, 0x0012, b'UI', b'1.2.826.0.1.3680043.8.498.1'))
    meta = element(0x0002, 0x0000, b'UL', struct.pack('<I', len(meta))) + meta
    data = ((element(0x0008, 0x0005, b'CS', charset) if charset else b'')
            + element(0x0008, 0x0016, b'UI', storage) + element(0x0008, 0x0018, b'UI', uid)
            + element(0x0008, 0x0060, b'CS', b'OT') + element(0x0008, 0x1030, b'LO', description)
            + element(0x0010, 0x0010, b'PN', b'FORMER^NAME') + element(0x0010, 0x0020, b'LO', b'ID-1358')
            + element(0x0010, 0x0030, b'DA', b'19800101')
            + (element(0x0010, 0x1000, b'LO', other_ids) if other_ids else b'')
            + (element(0x0010, 0x1001, b'PN', other_names) if other_names else b'')
            + element(0x0020, 0x000D, b'UI', b'1.2.826.0.1.3680043.8.498.2') + element(0x0020, 0x000E, b'UI', b'1.2.826.0.1.3680043.8.498.3')
            + pixels)
    return b'\x00' * 128 + b'DICM' + meta + data


code = r'''
#import <Foundation/Foundation.h>
#include <string>
#include <vector>
#include <dcmtk/dcmdata/dctk.h>
#include <dcmtk/dcmdata/dcspchrs.h>
#include "HorosDCMTKSeekableInput.h"
#include "HorosDCMTKTagEditing.h"

// The DICOM value types, IsiXDICOMFile's, which the editor uses.
#import "IsiXDICOMFile-Swift.h"
@interface TagStep : NSObject
@end
@implementation TagStep
@end
@interface TagPath : NSObject
@end
@implementation TagPath
@end

CHARACTER_SET

EXTRACTION

@interface DicomFile : NSObject
+ (NSArray *)getEncodingArrayForFile:(NSString *)path;
@end
@implementation DicomFile
+ (NSArray *)getEncodingArrayForFile:(NSString *)path { return @[@"ISO_IR 100"]; }
@end
#import "HorosAtomicFileWriter.h"

@interface XMLController : NSObject
@end
@implementation XMLController
BEFORE

WRITER

DECLARE
@end

static int failures;
#define check(...) do { if (!(__VA_ARGS__)) { printf("FAIL %s:%d %s\n", __FILE__, __LINE__, #__VA_ARGS__); failures++; } } while (0)

// The bytes of a top-level element, as the file holds them.
static std::string bytesOf(NSString *path, unsigned short g, unsigned short e) {
    DcmFileFormat file;
    if (file.loadFile(path.fileSystemRepresentation).bad()) return "<unreadable>";
    const char *value = nullptr;
    if (file.getDataset()->findAndGetString(DcmTagKey(g, e), value).bad() || !value) return "<absent>";
    return value;
}
static std::string syntaxOf(NSString *path) {
    DcmFileFormat file;
    OFString value;
    if (file.loadFile(path.fileSystemRepresentation).bad() || file.getMetaInfo()->findAndGetOFString(DCM_TransferSyntaxUID, value).bad()) return "";
    return value.c_str();
}
static std::string utf8(NSString *s) { return std::string(s.UTF8String); }
static std::string latin1(NSString *s) { NSData *d = [s dataUsingEncoding:NSISOLatin1StringEncoding]; return std::string((const char *)d.bytes, d.length); }
static NSArray *edit(NSString *tag, NSString *value) { return @[[DCMAttributeTag tagWithTagString:tag], value]; }

int main(int argc, char **argv) { @autoreleasepool {
    NSString *folder = [NSString stringWithUTF8String:argv[1]];
    NSString *former = @"Anonˆ";                       // not in Latin-1
    NSString *names = [@"OLDER^NAME - " stringByAppendingString:former];
    NSArray *values = @[@"KEPT^NAME", names, @"OLDER-ID - ID-1358"];
    BOOL refused = YES;

    // A: no Specific Character Set, ASCII text: it declares ISO_IR 192 and
    // keeps the name the Latin-1 default would have refused.
    NSString *a = [folder stringByAppendingPathComponent:@"ascii.dcm"];
    check([[XMLController characterSetToDeclareForValues:values inDicomFile:a refused:&refused] isEqualToString:@"ISO_IR 192"] && !refused);
    check([XMLController characterSetToDeclareForValues:@[@"KEPT^NAME", @"OLDER-ID"] inDicomFile:a refused:&refused] == nil && !refused);
    DCMCalendarDate *birth = [DCMCalendarDate dateWithYear:1980 month:1 day:3 hour:0 minute:0 second:0
                                                  timeZone:[NSTimeZone timeZoneForSecondsFromGMT:14*3600]];
    NSArray *reasons = nil;
    NSArray *raw = @[[DCMAttributeTag tagWithTagString:@"(0010,0030)"], birth];
    check(![XMLController modifyDicom:@[raw] dicomFiles:@[a] reasons:&reasons]);
    check(bytesOf(a, 0x0010, 0x0030) == "19800101");
    NSString *birthDate = [DCMCalendarDate stringFromDate:birth calendarFormat:@"%Y%m%d"];
    NSArray *edits = @[edit(@"(0008,0005)", @"ISO_IR 192"), edit(@"(0010,0020)", @"KEPT-ID"), edit(@"(0010,0010)", @"KEPT^NAME"),
                       edit(@"(0010,0030)", birthDate), edit(@"(0010,1000)", @"OLDER-ID - ID-1358"), edit(@"(0010,1001)", names)];
    check([XMLController modifyDicom:edits dicomFiles:@[a] reasons:&reasons]);
    check(bytesOf(a, 0x0008, 0x0005) == "ISO_IR 192");
    check(bytesOf(a, 0x0010, 0x1001) == utf8(names));
    check(bytesOf(a, 0x0010, 0x1000) == "OLDER-ID - ID-1358");
    check(bytesOf(a, 0x0010, 0x0010) == "KEPT^NAME");
    check(bytesOf(a, 0x0010, 0x0030) == "19800103");
    check(bytesOf(a, 0x0008, 0x1030) == "Unify fixture");

    // Without the declaration, the same write loses the former name: the fault.
    NSString *silent = [folder stringByAppendingPathComponent:@"ascii-again.dcm"];
    check(![XMLController modifyDicom:[edits subarrayWithRange:NSMakeRange(1, edits.count - 1)] dicomFiles:@[silent] reasons:&reasons]);
    check(bytesOf(silent, 0x0010, 0x1001) == "OLDER^NAME");

    // A file merged into a study of the same name and ID, and of another date of
    // birth or of none: only the date changes.
    NSString *merged = [folder stringByAppendingPathComponent:@"same-patient.dcm"];
    for (NSString *day in @[@"19700101", @""]) {
        check([XMLController modifyDicom:@[edit(@"(0010,0020)", @"ID-1358"), edit(@"(0010,0010)", @"FORMER^NAME"), edit(@"(0010,0030)", day)]
                              dicomFiles:@[merged] reasons:&reasons]);
        std::string written = bytesOf(merged, 0x0010, 0x0030);
        check(day.length ? written == day.UTF8String : written == "<absent>" || written.empty());
        check(bytesOf(merged, 0x0010, 0x1001) == "OLDER^NAME" && bytesOf(merged, 0x0010, 0x1000) == "OLDER-ID");
    }

    // B: ISO_IR 100 declared: a Latin-1 name fits as it is, U+02C6 is refused
    // (its other text would have to be re-encoded).
    NSString *b = [folder stringByAppendingPathComponent:@"latin1.dcm"];
    check([XMLController characterSetToDeclareForValues:@[@"Müller^Jan"] inDicomFile:b refused:&refused] == nil && !refused);
    check([XMLController characterSetToDeclareForValues:values inDicomFile:b refused:&refused] == nil && refused);

    // C: no declaration, but Latin-1 text already in the file: declaring
    // ISO_IR 192 would change how that text reads, so it is refused.
    NSString *c = [folder stringByAppendingPathComponent:@"latin1-undeclared.dcm"];
    check([XMLController characterSetToDeclareForValues:values inDicomFile:c refused:&refused] == nil && refused);
    check([XMLController characterSetToDeclareForValues:@[@"Müller^Jan"] inDicomFile:c refused:&refused] == nil && !refused);
    check(bytesOf(c, 0x0008, 0x1030) == latin1(@"Étude"));

    // E: ISO 2022, for which there is no encoder: ASCII is written as it is, and
    // a name that is not is refused with the character set as the reason.
    NSString *e = [folder stringByAppendingPathComponent:@"japanese.dcm"], *why = nil;
    NSData *before = [NSData dataWithContentsOfFile:e];
    check([XMLController characterSetToDeclareForValues:values inDicomFile:e refused:&refused reason:&why] == nil && refused);
    check([why containsString:@"\\ISO 2022 IR 87"]);
    NSArray *kept = @[edit(@"(0010,0020)", @"KEPT-ID"), edit(@"(0010,0010)", @"KEPT^NAME"), edit(@"(0010,0030)", birthDate),
                      edit(@"(0010,1000)", @"ID-1358"), edit(@"(0010,1001)", @"FORMER^NAME"), edit(@"(0020,000D)", @"1.2.3.4")];
    NSArray *keptValues = @[@"KEPT-ID", @"KEPT^NAME", birthDate, @"ID-1358", @"FORMER^NAME", @"1.2.3.4"];
    check([before isEqual:[NSData dataWithContentsOfFile:e]]);
    check([XMLController characterSetToDeclareForValues:keptValues inDicomFile:e refused:&refused reason:&why] == nil && !refused && why == nil);
    check([XMLController modifyDicom:kept dicomFiles:@[e] reasons:&reasons]);
    check(bytesOf(e, 0x0010, 0x0010) == "KEPT^NAME" && bytesOf(e, 0x0010, 0x1001) == "FORMER^NAME" && bytesOf(e, 0x0020, 0x000D) == "1.2.3.4");
    check(bytesOf(e, 0x0008, 0x0005) == "\\ISO 2022 IR 87" && bytesOf(e, 0x0008, 0x1030) == "\x1b$B8!::\x1b(B");

    // F: the classes the app keeps, multi-frame ones too: a new Patient ID and
    // the pixels, native or compressed, as they were.
    NSString *tomosynthesis = [folder stringByAppendingPathComponent:@"tomosynthesis.dcm"], *pet = [folder stringByAppendingPathComponent:@"enhanced-pet.dcm"];
    for (NSString *file in @[tomosynthesis, pet]) {
        NSData *whole = [NSData dataWithContentsOfFile:file];
        NSRange pixels = [whole rangeOfData:[NSData dataWithBytes:"\xe0\x7f\x10\x00" length:4] options:NSDataSearchBackwards range:NSMakeRange(0, whole.length)];
        std::string syntax = syntaxOf(file);
        check(pixels.location != NSNotFound);
        if (![XMLController modifyDicom:kept dicomFiles:@[file] reasons:&reasons]) printf("%s\n", [reasons componentsJoinedByString:@"\n"].UTF8String);
        NSData *edited = [NSData dataWithContentsOfFile:file], *element = [whole subdataWithRange:NSMakeRange(pixels.location, whole.length - pixels.location)];
        check(bytesOf(file, 0x0010, 0x0020) == "KEPT-ID" && bytesOf(file, 0x0010, 0x0010) == "KEPT^NAME");
        check(syntaxOf(file) == syntax && !syntax.empty());
        check(edited.length > element.length && [[edited subdataWithRange:NSMakeRange(edited.length - element.length, element.length)] isEqual:element]);
    }

    // G: a class the app does not know takes the edits too, with all that comes
    // after the patient and the study, private elements and pixels, as it was.
    NSString *slide = [folder stringByAppendingPathComponent:@"whole-slide.dcm"], *vendor = [folder stringByAppendingPathComponent:@"vendor.dcm"];
    check([XMLController refusalsOfFiles:@[slide, vendor]].count == 0);
    for (NSString *file in @[slide, vendor]) {
        NSData *whole = [NSData dataWithContentsOfFile:file];
        NSRange creator = [whole rangeOfData:[NSData dataWithBytes:"\x21\x00\x10\x00LO" length:6] options:0 range:NSMakeRange(0, whole.length)];
        std::string syntax = syntaxOf(file);
        check(creator.location != NSNotFound);
        if (![XMLController modifyDicom:kept dicomFiles:@[file] reasons:&reasons]) printf("%s\n", [reasons componentsJoinedByString:@"\n"].UTF8String);
        NSData *edited = [NSData dataWithContentsOfFile:file], *rest = [whole subdataWithRange:NSMakeRange(creator.location, whole.length - creator.location)];
        check(bytesOf(file, 0x0010, 0x0020) == "KEPT-ID" && bytesOf(file, 0x0010, 0x0010) == "KEPT^NAME" && syntaxOf(file) == syntax);
        check(edited.length > rest.length && [[edited subdataWithRange:NSMakeRange(edited.length - rest.length, rest.length)] isEqual:rest]);
    }

    // H: what could not be written again without loss is known before anything is
    // written, with the file in the reason, and so is a file that is not DICOM.
    NSString *lossy = [folder stringByAppendingPathComponent:@"unknown-vr.dcm"], *syntaxless = [folder stringByAppendingPathComponent:@"unknown-syntax.dcm"];
    NSString *text = [folder stringByAppendingPathComponent:@"text.dcm"];
    NSDictionary *refusals = [XMLController refusalsOfFiles:@[tomosynthesis, lossy, pet, syntaxless, vendor, text, a]];
    check([[NSSet setWithArray:refusals.allKeys] isEqual:([NSSet setWithObjects:lossy, syntaxless, text, nil])]);
    check([refusals[lossy] containsString:@"unknown-vr.dcm"] && [refusals[lossy] containsString:@"1.3.46.670589.11.0.0.12.1"]);
    for (NSString *file in @[lossy, syntaxless]) {
        printf("%s\n", [refusals[file] UTF8String]);
        NSData *whole = [NSData dataWithContentsOfFile:file];
        check(![XMLController modifyDicom:kept dicomFiles:@[file] reasons:&reasons] && [reasons.lastObject isEqual:refusals[file]]);
        check([whole isEqual:[NSData dataWithContentsOfFile:file]]);
    }
    check([XMLController refusalsOfFiles:@[tomosynthesis, pet, a, b, c, e]].count == 0);

    // D: an unreadable file is refused, not taken for one that fits.
    check([XMLController characterSetToDeclareForValues:values inDicomFile:[folder stringByAppendingPathComponent:@"none.dcm"] refused:&refused] == nil && refused);

    if (failures) { printf("%d failure(s)\n", failures); return 1; }
    printf("PASS: the files take the former identity, declaring ISO_IR 192 where needed, and refuse only what they cannot hold\n");
    return 0;
} }
'''
code = (code.replace('CHARACTER_SET', character_set).replace('EXTRACTION', extraction)
        .replace('BEFORE', before).replace('WRITER', writer).replace('DECLARE', declare))

failures = []
with tempfile.TemporaryDirectory(prefix='horos-unify-identity-') as directory:
    path = Path(directory)
    (path / 'ascii.dcm').write_bytes(fixture(1, other_names=b'OLDER^NAME', other_ids=b'OLDER-ID'))
    (path / 'ascii-again.dcm').write_bytes(fixture(2, other_names=b'OLDER^NAME', other_ids=b'OLDER-ID'))
    (path / 'same-patient.dcm').write_bytes(fixture(5, other_names=b'OLDER^NAME', other_ids=b'OLDER-ID'))
    (path / 'latin1.dcm').write_bytes(fixture(3, charset=b'ISO_IR 100'))
    (path / 'latin1-undeclared.dcm').write_bytes(fixture(4, description='Étude'.encode('latin-1')))
    (path / 'japanese.dcm').write_bytes(fixture(5, charset=b'\\ISO 2022 IR 87', description='検査'.encode('iso2022_jp')))
    (path / 'tomosynthesis.dcm').write_bytes(fixture(6, storage=b'1.2.840.10008.5.1.4.1.1.13.1.3', syntax=b'1.2.840.10008.1.2.4.70',
                                                     pixels=multiframe(encapsulated=True)))
    (path / 'enhanced-pet.dcm').write_bytes(fixture(7, storage=b'1.2.840.10008.5.1.4.1.1.130', pixels=multiframe(encapsulated=False)))
    (path / 'whole-slide.dcm').write_bytes(fixture(8, storage=b'1.2.840.10008.5.1.4.1.1.77.1.6', syntax=b'1.2.840.10008.1.2.4.50',
                                                   pixels=PRIVATE + multiframe(encapsulated=True)))
    (path / 'vendor.dcm').write_bytes(fixture(9, storage=VENDOR_CLASS, pixels=PRIVATE))
    (path / 'unknown-vr.dcm').write_bytes(fixture(10, storage=VENDOR_CLASS, pixels=PRIVATE + element(0x0021, 0x1005, b'ZZ', b'new value')))
    (path / 'unknown-syntax.dcm').write_bytes(fixture(11, storage=VENDOR_CLASS, syntax=b'1.3.46.670589.33.1.4.1', pixels=PRIVATE))
    (path / 'text.dcm').write_bytes(b'not a DICOM file\n')
    (path / 'main.mm').write_text(code + harness_defaults.OBJC)
    module_includes, module_links = dicom_file_flags(path / 'modules')
    build = subprocess.run(['xcrun', 'clang++', '-fno-objc-arc', '-std=c++17', '-w', '-O0',
                            '-I' + str(dcmtk / 'include'), '-I' + str(root / 'Horos/Sources'), *module_includes,
                            str(path / 'main.mm'), *map(str, archives), *module_links, '-lz', '-liconv',
                            '-framework', 'Foundation', '-framework', 'CoreFoundation', '-o', str(path / 'test')],
                           capture_output=True, text=True)
    if build.returncode:
        print('FAIL: the writer does not compile\n' + build.stderr[-3000:])
        sys.exit(1)
    env = dict(os.environ)
    if 'DCMDICTPATH' not in env:
        # The external dictionary of the pinned DCMTK source, as the build ships it.
        env['DCMDICTPATH'] = str(dcmtk_dictionary())
    run = subprocess.run([str(path / 'test'), str(path)], capture_output=True, text=True, env=env, timeout=120)
    print(run.stdout.strip())
    if run.returncode:
        failures.append('the writer: ' + run.stderr[-1500:])

merge = (root / 'Horos/Sources/StudyMergeJob.swift').read_text()
rules = (root / 'Modules/IsiXDatabase/Sources/StudyListRowRules.swift').read_text()
editing = (root / 'Horos/Sources/XMLController+DICOMEditing.swift').read_text(encoding='utf-8')
former = between(merge, 'private func formerIdentity(of study: Any?)', '\n}\n')
if ('otherNames: own?.attributeValue(withName: "OtherPatientNames")' not in former
        or 'otherIDs: own?.attributeValue(withName: "OtherPatientIDs")' not in former):
    failures.append('the former names and IDs are not read each from its own field')
rule = between(rules, 'public static func formerIdentity(', '\n    }\n')
if 'prefix(otherNames) + ((name as? String)' not in rule or 'prefix(otherIDs) + ((patientID as? String)' not in rule:
    failures.append('the former names and IDs are not kept each in its own field')
if 'firstPath(of: study)' not in former or 'paths(of: study)' not in between(merge, 'private func firstPath(of study', '\n}\n') \
        or '.paths()' not in between(merge, 'private func paths(of study', '\n}\n'):
    failures.append("the former identity is not read from the study's own files")
if 'otherNames: own?.attributeValue(withName: "OtherPatientIDs")' in merge:
    failures.append('a crossed read of OtherPatientIDs into the names is left')
write = between(merge, 'private func writeIdentityEdits(', '\n}\n')
if ('guard !refused.boolValue else { return false }' not in write
        or write.index('guard !refused.boolValue') > write.index('XMLController.refusals(')
        or 'if let refusals = XMLController.refusals(writing: edits, inDicomFiles: batch)' not in write or 'modifyDicom(' in write):
    failures.append('a refusal or partial edit does not abort the batch')
failure = between(merge, 'private func reportFailure(', '\n    }\n')
if ('reason = refusals.dropFirst().prefix(3).joined(separator: "\\n")' not in write or '[failed, refusal]' not in failure
        or merge.count('reportFailure(') < 3):
    failures.append('the alert of Unify and Merge does not say why a file was refused')
if '".bak"' in merge:
    failures.append('the identity editor assumes ownership of a backup beside the file')
declare_bridge = between(editing, 'public nonisolated class func characterSetToDeclare(', '\n    }\n')
if ('StudyMerge.unicodeCharacterSet' not in write or 'public static let unicodeCharacterSet = "ISO_IR 192"' not in rules
        or 'XMLController.characterSetToDeclare(' not in write
        or 'IsiXDCMTKTagEditor.characterSetToDeclare(' not in declare_bridge):
    failures.append('the writes do not declare ISO_IR 192 where a file needs it')
change = between(merge, 'private func changeIdentity(', '\n    }\n')
stated = between(merge, 'private func statedPatient(_ header: DCMObject)', '\n}\n')
if ('DICOMCalendarDate.string(from: birthDate, calendarFormat: "%Y%m%d")' not in stated or 'patient = statedPatient(header)' not in change
        or 'values: [patient.patientID, patient.name, patient.birthDate]' not in change):
    failures.append('the identity editor passes a raw date object instead of DA text')
if 'StudyMerge.changesPatient(from: former, to: keptPatient)' not in change or 'keptPatient = StudyMerge.PatientIdentity(of: destination)' not in change:
    failures.append('a merge does not compare the date of birth and the identifier of the patients')
if ('former: formerIdentity(of: study))' not in change or 'StudyIdentityTransaction.run(' not in change
        or 'writeIdentityEdits(copies, edits[index], reason: &refusal)' not in change):
    failures.append('the former identity is not applied to private copies through the transaction')
if not (change.index('XMLController.filesTakingAnotherPatient(among: groups.flatMap') < change.index('StudyIdentityTransaction.run(')
        and 'givenUp = true' in change and 'guard !givenUp else { return }' in failure):
    failures.append('Unify and Merge do not ask, before the first file is changed, whether to go on without those that cannot be')
merging = merge[merge.index('func mergeSelectedStudies()'):]
if ('changeIdentity(of: others, to: dest, merging: false' not in merge
        or 'changeIdentity(of: merging, to: destStudy, merging: true' not in merging):
    failures.append('Unify and Merge do not share the batch identity editor')
if not merging.index('guard confirm ==') < merging.index('changeIdentity(') < merging.index('context.delete(study)'):
    failures.append('the merge must collect every confirmation before editing files and then moving series')

if failures:
    print('FAIL')
    for failure in failures:
        print(' -', failure)
    sys.exit(1)
print('PASS: Unify and Merge keep the former names and IDs, each in its field, and reject partial edits')
