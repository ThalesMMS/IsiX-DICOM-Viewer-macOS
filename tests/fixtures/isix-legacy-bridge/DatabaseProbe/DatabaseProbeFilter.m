//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

// A legacy database plugin written the way Horos plugins were, for the kit's
// test: it goes through the database part of IsiXLegacyBridge - the browser's
// selection, key-value coding, NSFetchRequest and NSPredicate, the fields
// the user edits, albums, DCMObject and DICOMExport, adding files - and
// writes what it saw to the property list named by ISIX_LEGACY_PROBE_OUTPUT.
// Its second and third commands make changes the database must refuse. The
// test compiles it with manual reference counting and with ARC.

#import <Foundation/Foundation.h>
#import "PluginFilter.h"
#import "BrowserController.h"
#import "DicomDatabase.h"
#import "DicomStudy.h"
#import "DicomSeries.h"
#import "DicomImage.h"
#import "DicomAlbum.h"
#import "DICOMExport.h"
#import <OsiriX/DCMObject.h>

@interface DatabaseProbeFilter : PluginFilter
@end

@implementation DatabaseProbeFilter

- (DicomStudy*) selectedStudy
{
    return [[[BrowserController currentBrowser] databaseSelection] objectAtIndex: 0];
}

/// An explicit VR little endian file with these elements, a character set
/// (unless nil) and a patient's name, whose bytes are those of the C strings.
static NSData *PatientFile(const char *characterSet, const char *name)
{
    NSMutableData *file = [NSMutableData dataWithLength: 128];
    [file appendBytes: "DICM" length: 4];
    void (^element)(unsigned short, unsigned short, const char*, const char*, char) =
        ^(unsigned short group, unsigned short number, const char *vr, const char *value, char padding) {
        unsigned short length = (unsigned short) (strlen(value) + strlen(value) % 2);
        [file appendBytes: &group length: 2];
        [file appendBytes: &number length: 2];
        [file appendBytes: vr length: 2];
        [file appendBytes: &length length: 2];
        [file appendBytes: value length: strlen(value)];
        if (strlen(value) % 2) [file appendBytes: &padding length: 1];
    };
    element(0x0002, 0x0010, "UI", "1.2.840.10008.1.2.1", 0);
    if (characterSet) element(0x0008, 0x0005, "CS", characterSet, ' ');
    element(0x0008, 0x0018, "UI", "1.2.826.0.1.3680043.9.1544.7", 0);
    element(0x0010, 0x0010, "PN", name, ' ');
    return file;
}

/// An explicit VR little endian file of `frames` frames of side x side pixels
/// of 8 bits, with `extra` bytes after them; or, compressed, one that says it
/// is JPEG and has its pixels in a fragment.
static NSData *PixelFile(unsigned short side, int frames, int extra, BOOL compressed)
{
    NSMutableData *file = [PatientFile("ISO_IR 192", "FRAMES^PROBE") mutableCopy];
    void (^element)(unsigned short, unsigned short, const char*, const void*, unsigned short) =
        ^(unsigned short group, unsigned short number, const char *vr, const void *value, unsigned short length) {
        [file appendBytes: &group length: 2];
        [file appendBytes: &number length: 2];
        [file appendBytes: vr length: 2];
        [file appendBytes: &length length: 2];
        [file appendBytes: value length: length];
    };
    if (compressed)
    {
        // The Transfer Syntax UID of PatientFile, replaced after its header.
        const char jpeg[24] = "1.2.840.10008.1.2.4.50";
        unsigned short length = 22;
        [file replaceBytesInRange: NSMakeRange(138, 2) withBytes: &length];
        [file replaceBytesInRange: NSMakeRange(140, 20) withBytes: jpeg length: 22];
    }
    unsigned short one = 1, bits = 8;
    char count[8];
    snprintf(count, sizeof count, "%-4d", frames);
    element(0x0028, 0x0002, "US", &one, 2);
    element(0x0028, 0x0008, "IS", count, 4);
    element(0x0028, 0x0010, "US", &side, 2);
    element(0x0028, 0x0011, "US", &side, 2);
    element(0x0028, 0x0100, "US", &bits, 2);
    unsigned short reserved = 0;
    if (compressed)
    {
        element(0x7FE0, 0x0010, "OB", "", 0);
        const unsigned int undefined = 0xFFFFFFFF;
        const unsigned char fragments[] = {0xFE, 0xFF, 0x00, 0xE0, 0, 0, 0, 0, 0xFE, 0xFF, 0x00, 0xE0, 4, 0, 0, 0, 0xFF, 0xD8, 0xFF, 0xD9,
                                           0xFE, 0xFF, 0xDD, 0xE0, 0, 0, 0, 0};
        [file appendBytes: &undefined length: 4];
        [file appendBytes: fragments length: sizeof fragments];
        return file;
    }
    unsigned int size = (unsigned int) (side * side * frames + extra), padded = size + size % 2;
    element(0x7FE0, 0x0010, "OB", &reserved, 0);
    [file appendBytes: &padded length: 4];
    for (unsigned int i = 0; i < padded; i++)
    {
        unsigned char value = i < size ? (unsigned char) (i % 251 + 1) : 0;
        [file appendBytes: &value length: 1];
    }
    return file;
}

/// The frames of a file read, whether the last one has its own bytes, what
/// the file written from a copy of the object says, and whether that has the
/// same pixels.
- (NSArray*) rewriteFrames: (int) frames ofSide: (unsigned short) side extra: (int) extra
{
    NSData *file = PixelFile(side, frames, extra, NO);
    DCMObject *object = [DCMObject objectWithData: file decodingPixelData: NO];
    DCMPixelDataAttribute *pixels = (DCMPixelDataAttribute*) [object attributeWithName: @"PixelData"];
    NSUInteger length = (NSUInteger) side * side, all = length * frames + extra;
    all += all % 2;
    NSData *stored = [file subdataWithRange: NSMakeRange([file length] - all, all)];
    BOOL last = [[pixels decodeFrameAtIndex: frames - 1] isEqualToData: [stored subdataWithRange: NSMakeRange(length * (frames - 1), length)]];
    [object setAttributeValues: [NSMutableArray arrayWithObject: @"rewritten"] forName: @"SeriesDescription"];
    NSString *path = [[DicomDatabase activeLocalDatabase] uniquePathForNewDataFileWithExtension: @"dcm"];
    BOOL written = [[DCMObject objectFromObject: object] writeToFile: path withTransferSyntax: [DCMTransferSyntax ExplicitVRLittleEndianTransferSyntax] quality: 0 atomically: YES];
    NSData *again = [NSData dataWithContentsOfFile: path];
    BOOL same = [again length] > all && [[again subdataWithRange: NSMakeRange([again length] - all, all)] isEqualToData: stored];
    return @[@([pixels numberOfFrames]), @(last), @(written),
             [[DCMObject objectWithContentsOfFile: path decodingPixelData: NO] attributeValueWithName: @"NumberOfFrames"] ?: @0, @(same)];
}

/// The dates and times written for attributes set in each way a plugin has.
- (NSDictionary*) writeDates
{
    NSDate *moment = [NSDate dateWithTimeIntervalSince1970: 1700000000];
    DCMCalendarDate *both = [DCMCalendarDate dateWithDate: moment];
    NSDictionary *values = @{@"StudyDate": both, @"StudyTime": moment, @"AcquisitionDateTime": moment, @"ContentDate": moment, @"ContentTime": both,
                             @"SeriesDate": [DCMCalendarDate dicomDate: @"20260102"], @"SeriesTime": [DCMCalendarDate dicomTime: @"1011"]};
    DCMObject *object = [DCMObject secondaryCaptureObjectWithBitDepth: 8 samplesPerPixel: 1 numberOfFrames: 1];
    for (NSString *name in values) [object setAttributeValues: [NSMutableArray arrayWithObject: [values objectForKey: name]] forName: name];
    DCMObject *reread = [DCMObject objectWithData: [object writeDatasetWithTransferSyntax: [DCMTransferSyntax ExplicitVRLittleEndianTransferSyntax] quality: 0]
                                decodingPixelData: NO];
    NSMutableDictionary *written = [NSMutableDictionary dictionary];
    for (NSString *name in values) [written setObject: [[reread attributeWithName: name] valuesAsString] ?: @"" forKey: name];
    return written;
}

/// For each character set: the name read, what the file written from the
/// object declares, the name read back from it, and whether the file has the
/// very bytes of the first one.
- (NSDictionary*) readNames
{
    const struct { const char *key, *characterSet, *name; } files[] = {
        {"cyrillic", "ISO_IR 144", "\xB8\xD2\xD0\xDD\xDE\xD2^\xB8\xD2\xD0\xDD"},
        {"greek", "ISO_IR 126", "\xC4\xE9\xEF\xED\xF5\xF3\xE9\xEF\xF2"},
        {"japanese", "\\ISO 2022 IR 87", "Yamada^Tarou=\x1B$B;3ED\x1B(B^\x1B$BB@O:\x1B(B=\x1B$B$d$^$@\x1B(B^\x1B$B$?$m$&\x1B(B"},
        {"katakana", "ISO 2022 IR 13\\ISO 2022 IR 87", "\xD4\xCF\xC0\xDE^\xC0\xDB\xB3=\x1B$B;3ED\x1B(J^\x1B$BB@O:\x1B(J"},
        {"korean", "\\ISO 2022 IR 149", "Hong^Gildong=\x1B$)C\xFB\xF3^\x1B$)C\xD1\xCE\xD4\xD7=\x1B$)C\xC8\xAB^\x1B$)C\xB1\xE6\xB5\xBF"},
        {"chinese", "GB18030", "Wang^XiaoDong=\xCD\xF5^\xD0\xA1\xB6\xAB"},
        {"latin1", "ISO_IR 100", "Buc^J\xE9r\xF4me"},
        {"utf8", "ISO_IR 192", "Buc^J\xC3\xA9r\xC3\xB4me"},
        {"undeclared", NULL, "Buc^J\xE9r\xF4me"},
        {"ascii", "ISO_IR 144", "Buc^Jerome"},
    };
    NSMutableDictionary *names = [NSMutableDictionary dictionary];
    for (size_t i = 0; i < sizeof files / sizeof files[0]; i++)
    {
        DCMObject *object = [DCMObject objectWithData: PatientFile(files[i].characterSet, files[i].name) decodingPixelData: NO];
        NSString *path = [[DicomDatabase activeLocalDatabase] uniquePathForNewDataFileWithExtension: @"dcm"];
        [object writeToFile: path withTransferSyntax: [DCMTransferSyntax ExplicitVRLittleEndianTransferSyntax] quality: 0 atomically: YES];
        DCMObject *reread = [DCMObject objectWithContentsOfFile: path decodingPixelData: NO];
        NSData *bytes = [NSData dataWithBytes: files[i].name length: strlen(files[i].name)], *written = [NSData dataWithContentsOfFile: path];
        BOOL same = [written rangeOfData: bytes options: 0 range: NSMakeRange(0, [written length])].location != NSNotFound;
        NSString *declared = [[reread attributeWithName: @"SpecificCharacterSet"] valuesAsString];
        [names setObject: @[[object attributeValueWithName: @"PatientName"] ?: @"", declared ?: @"",
                            [reread attributeValueWithName: @"PatientName"] ?: @"", @(same)]
                  forKey: [NSString stringWithUTF8String: files[i].key]];
    }
    return names;
}

- (long) filterImage: (NSString*) menuName
{
    if ([menuName isEqualToString: @"Database Probe Refused State"])
    {
        // A state the database does not have: refused, and nothing changes.
        [[self selectedStudy] setValue: [NSNumber numberWithInt: 9] forKey: @"stateText"];
        return 0;
    }
    if ([menuName isEqualToString: @"Database Probe Read-only Attribute"])
    {
        // The patient's name is the database's to keep.
        [[self selectedStudy] setValue: @"RENAMED^PATIENT" forKey: @"name"];
        return 0;
    }

    if ([menuName isEqualToString: @"Database Probe Viewer Export"])
    {
        // The image shown, exported twice under one name (one series), then added;
        // a capture of the viewer as drawn is refused.
        BrowserController *browser = [BrowserController currentBrowser];
        NSDictionary *first = [viewerController exportDICOMFileInt: 0 withName: @"Legacy viewer export" allViewers: NO];
        NSDictionary *second = [viewerController exportDICOMFileInt: 0 withName: @"Legacy viewer export" allViewers: NO];
        [viewerController adjustSlider];
        NSArray *files = [NSArray arrayWithObjects: [first objectForKey: @"file"], [second objectForKey: @"file"], nil];
        [BrowserController addFiles: files toContext: [browser managedObjectContext] toDatabase: browser onlyDICOM: YES
                   notifyAddedFiles: YES parseExistingObject: YES dbFolder: [browser documentsDirectory] generatedByOsiriX: YES];
        return [viewerController exportDICOMFileInt: 1 withName: @"Legacy capture" allViewers: NO] == nil ? 0 : -1;
    }

    if ([menuName isEqualToString: @"Database Probe Compressed Object"])
    {
        // The kit does not decompress: refused, and no file is left.
        DCMObject *object = [DCMObject objectWithData: PixelFile(4, 1, 0, YES) decodingPixelData: NO];
        NSString *path = [[DicomDatabase activeLocalDatabase] uniquePathForNewDataFileWithExtension: @"dcm"];
        BOOL written = [object writeToFile: path withTransferSyntax: [DCMTransferSyntax ExplicitVRLittleEndianTransferSyntax] quality: 0 atomically: YES];
        NSDictionary *report = @{@"read": @(object != nil), @"written": @(written), @"file": @([[NSFileManager defaultManager] fileExistsAtPath: path])};
        [report writeToFile: [[[[NSProcessInfo processInfo] environment] objectForKey: @"ISIX_LEGACY_PROBE_OUTPUT"] stringByAppendingString: @"-compressed.plist"] atomically: YES];
        return 0;
    }

    if ([menuName isEqualToString: @"Database Probe File List"])
    {
        // Each image as the plugin sees it: the database's, by its identifiers, or the kit's dictionary of one it lacks.
        NSMutableArray *list = [NSMutableArray array];
        for (id file in [viewerController fileList])
            [list addObject: [file isKindOfClass: [DicomImage class]]
                ? [NSString stringWithFormat: @"%@ %@", [file valueForKey: @"sopInstanceUID"], [file valueForKey: @"frameID"]]
                : [NSString stringWithFormat: @"slice %@ of phase %@: %@", [file objectForKey: @"slice"], [file objectForKey: @"phase"], [file objectForKey: @"sopInstanceUID"]]];
        [list writeToFile: [[[[NSProcessInfo processInfo] environment] objectForKey: @"ISIX_LEGACY_PROBE_OUTPUT"] stringByAppendingString: @"-filelist.plist"] atomically: YES];
        return 0;
    }

    if ([menuName isEqualToString: @"Database Probe Export To Files"])
    {
        // Two images written where the plugin says, one where it cannot be
        // (no such folder), and one left in the kit's hands.
        DicomSeries *series = [[[[self selectedStudy] imageSeries] filteredArrayUsingPredicate: [NSPredicate predicateWithFormat: @"modality == 'CT'"]] lastObject];
        NSString *folder = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
        [[NSFileManager defaultManager] createDirectoryAtPath: folder withIntermediateDirectories: YES attributes: nil error: NULL];
        DICOMExport *exporter = [[DICOMExport alloc] init];
        [exporter setSourceFile: [[[series sortedImages] objectAtIndex: 0] completePath]];
        [exporter setSeriesDescription: @"Legacy files"];
        unsigned char samples[4] = {1, 2, 3, 4};
        [exporter setPixelData: samples samplesPerPixel: 1 bitsPerSample: 8 width: 2 height: 2];
        int written = 0;
        for (NSString *name in @[@"first.dcm", @"second.dcm"])
        {
            NSString *path = [folder stringByAppendingPathComponent: name];
            if ([[exporter writeDCMFile: path] isEqualToString: path] && [[NSFileManager defaultManager] fileExistsAtPath: path]) written++;
        }
        [exporter writeDCMFile: nil];
        BOOL refused = [exporter writeDCMFile: [folder stringByAppendingPathComponent: @"missing/third.dcm"]] == nil;
        [[NSFileManager defaultManager] removeItemAtPath: folder error: NULL];
#if !__has_feature(objc_arc)
        [exporter release];
#endif
        return written == 2 && refused ? 0 : -1;
    }

    NSMutableDictionary *report = [NSMutableDictionary dictionary];
    report[@"arc"] = @(__has_feature(objc_arc) ? YES : NO);
    BrowserController *browser = [BrowserController currentBrowser];

    // The selection and key-value coding of the legacy attribute names.
    NSArray *selection = [browser databaseSelection];
    report[@"selection"] = [selection valueForKey: @"type"];
    DicomStudy *study = [selection objectAtIndex: 0];
    report[@"patient"] = [study valueForKey: @"name"];
    report[@"studyName"] = study.studyName;
    report[@"seriesCount"] = [study valueForKeyPath: @"series.@count"];
    report[@"entity"] = [[study entity] name];
    // The study's CT series: the application adds its own SR series to a study
    // whose comments, state or report change.
    DicomSeries *series = [[[study imageSeries] filteredArrayUsingPredicate: [NSPredicate predicateWithFormat: @"modality == 'CT'"]] lastObject];
    report[@"seriesStudyIsSame"] = @([series study] == study);
    NSArray *images = [series sortedImages];
    report[@"instanceNumbers"] = [images valueForKey: @"instanceNumber"];
    report[@"imagePatientID"] = [[images objectAtIndex: 0] valueForKeyPath: @"series.study.patientID"];

    // A fetch of the kit's context, with a predicate and sort descriptors.
    NSManagedObjectContext *context = [browser managedObjectContext];
    NSFetchRequest *request = [[NSFetchRequest alloc] init];
    [request setEntity: [NSEntityDescription entityForName: @"Study" inManagedObjectContext: context]];
    [request setPredicate: [NSPredicate predicateWithFormat: @"name CONTAINS[cd] %@ AND ANY series.modality == %@", @"legacy", @"CT"]];
    NSError *error = nil;
    report[@"fetchedStudies"] = [[context executeFetchRequest: request error: &error] valueForKey: @"studyInstanceUID"];
#if !__has_feature(objc_arc)
    [request release];
#endif
    NSFetchRequest *imageRequest = [NSFetchRequest fetchRequestWithEntityName: @"Image"];
    imageRequest.predicate = [NSPredicate predicateWithFormat: @"series.study.studyInstanceUID == %@ AND instanceNumber >= 2", study.studyInstanceUID];
    imageRequest.sortDescriptors = @[[NSSortDescriptor sortDescriptorWithKey: @"instanceNumber" ascending: NO]];
    report[@"fetchedImages"] = [[context executeFetchRequest: imageRequest error: &error] valueForKey: @"instanceNumber"];
    report[@"countedSeries"] = @([context countForFetchRequest: [NSFetchRequest fetchRequestWithEntityName: @"Series"] error: &error]);
    DicomDatabase *database = [DicomDatabase activeLocalDatabase];
    report[@"objectsForEntity"] = @([[database objectsForEntity: @"Series" predicate: [NSPredicate predicateWithFormat: @"modality == 'CT'"]] count]);

    // The fields the user edits.
    [study setComment: @"from a legacy plugin"];
    [study setValue: [NSNumber numberWithInt: 2] forKey: @"stateText"];
    [study setValue: @"http://reports.example/legacy" forKey: @"reportURL"];
    [series setValue: @"series note" forKey: @"comment2"];
    [[images objectAtIndex: 1] setIsKeyImage: [NSNumber numberWithBool: YES]];
    report[@"comment"] = study.comment;
    report[@"state"] = study.stateText;
    report[@"report"] = study.reportURL;
    report[@"seriesComment2"] = series.comment2;
    report[@"keyImages"] = [[[study keyImages] allObjects] valueForKey: @"instanceNumber"];

    // Albums.
    DicomAlbum *album = [database newAlbumWithName: @"Legacy album"];
    [album addStudiesObject: study];
    report[@"albumStudies"] = [[[album studies] allObjects] valueForKey: @"studyInstanceUID"];
    report[@"studyAlbums"] = [[[study albums] allObjects] valueForKey: @"name"];

    // A DICOM object written, read back and added to the database.
    DCMObject *object = [DCMObject secondaryCaptureObjectWithBitDepth: 16 samplesPerPixel: 1 numberOfFrames: 1];
    [object setAttributeValues: [NSMutableArray arrayWithObject: @"PROBE^OBJECT"] forName: @"PatientsName"];
    [object setAttributeValues: [NSMutableArray arrayWithObject: @"PROBE-1"] forName: @"PatientID"];
    [object setAttributeValues: [NSMutableArray arrayWithObject: [DCMCalendarDate dicomDate: @"20260102"]] forName: @"StudyDate"];
    [object setAttributeValues: [NSMutableArray arrayWithObjects: [NSNumber numberWithFloat: 0.5f], [NSNumber numberWithFloat: 0.75f], nil] forName: @"PixelSpacing"];
    for (NSString *name in @[@"Rows", @"Columns"]) [object setAttributeValues: [NSMutableArray arrayWithObject: [NSNumber numberWithInt: 2]] forName: name];
    for (NSString *name in @[@"BitsAllocated", @"BitsStored"]) [object setAttributeValues: [NSMutableArray arrayWithObject: [NSNumber numberWithInt: 16]] forName: name];
    [object setAttributeValues: [NSMutableArray arrayWithObject: [NSNumber numberWithInt: 15]] forName: @"HighBit"];
    [object setAttributeValues: [NSMutableArray arrayWithObject: [NSNumber numberWithInt: 1]] forName: @"SamplesperPixel"];
    [object setAttributeValues: [NSMutableArray arrayWithObject: @"MONOCHROME2"] forName: @"PhotometricInterpretation"];
    unsigned short samples[4] = {1, 2, 300, 40000};
    DCMPixelDataAttribute *pixels = [[DCMPixelDataAttribute alloc] initWithAttributeTag: [DCMAttributeTag tagWithName: @"PixelData"] vr: @"OW" length: 8 data: nil specificCharacterSet: nil transferSyntax: [DCMTransferSyntax ImplicitVRLittleEndianTransferSyntax] dcmObject: object decodeData: NO];
    [pixels addFrame: [NSMutableData dataWithBytes: samples length: sizeof samples]];
    [object setAttribute: pixels];
    // The same with a second frame, and without it again.
    [pixels addFrame: [NSMutableData dataWithBytes: samples length: sizeof samples]];
    report[@"addedFrames"] = [[DCMObject objectWithData: [object writeDatasetWithTransferSyntax: [DCMTransferSyntax ExplicitVRLittleEndianTransferSyntax] quality: 0]
                                      decodingPixelData: NO] attributeValueWithName: @"NumberOfFrames"];
    [[pixels values] removeLastObject];
#if !__has_feature(objc_arc)
    [pixels release];
#endif
    NSString *objectPath = [[DicomDatabase activeLocalDatabase] uniquePathForNewDataFileWithExtension: @"dcm"];
    report[@"objectWritten"] = @([object writeToFile: objectPath withTransferSyntax: [DCMTransferSyntax ImplicitVRLittleEndianTransferSyntax] quality: 0 atomically: YES]);
    DCMObject *reread = [DCMObject objectWithContentsOfFile: objectPath decodingPixelData: NO];
    report[@"rereadName"] = [reread attributeValueWithName: @"PatientName"];
    report[@"rereadSpacing"] = [[reread attributeWithName: @"PixelSpacing"] values];
    report[@"rereadDate"] = [[reread attributeValueWithName: @"StudyDate"] description];
    report[@"rereadRows"] = [reread attributeValueForKey: @"0028,0010"];
    report[@"rereadPixels"] = [[[reread attributeWithName: @"PixelData"] value] isKindOfClass: [NSData class]] ? @([[[reread attributeWithName: @"PixelData"] value] length]) : @0;
    report[@"tagByString"] = [[DCMAttributeTag tagWithTagString: @"0010,0010"] name];
    report[@"names"] = [self readNames];
    // Frames read apart, of an odd length too; pixels of another length than their attributes say, kept whole.
    report[@"frames"] = @[[self rewriteFrames: 10 ofSide: 4 extra: 0], [self rewriteFrames: 3 ofSide: 3 extra: 0], [self rewriteFrames: 10 ofSide: 4 extra: 6]];
    report[@"dates"] = [self writeDates];
    NSArray *added = [browser addFilesToDatabase: [NSArray arrayWithObject: objectPath]];
    report[@"addedObjectImages"] = @([added count]);
    report[@"addedObjectPatient"] = [[added lastObject] valueForKeyPath: @"series.study.name"];

    // A derived image of the study, written by the application and added.
    DicomImage *source = [images objectAtIndex: 0];
    DICOMExport *exporter = [[DICOMExport alloc] init];
    [exporter setSourceFile: [source completePath]];
    [exporter setSeriesDescription: @"Legacy export"];
    [exporter setSeriesNumber: 7001];
    short raw[24];
    for (int i = 0; i < 24; i++) raw[i] = (short) (i * 3 - 20);
    [exporter setPixelData: (unsigned char*) raw samplesPerPixel: 1 bitsPerSample: 16 width: 6 height: 4];
    [exporter setSigned: YES];
    [exporter setSlope: 0.5f];
    [exporter setPixelSpacing: 0.5f :0.5f];
    NSString *first = [exporter writeDCMFile: nil];
    [exporter setModalityAsSource: YES];
    NSString *second = [exporter writeDCMFile: nil];
#if !__has_feature(objc_arc)
    [exporter release];
#endif
    // The former setter, as BullsEye and Coronary call it: three samples of 8 bits.
    DICOMExport *colour = [[DICOMExport alloc] init];
    [colour setSourceFile: [source completePath]];
    [colour setSeriesDescription: @"Legacy colour"];
    [colour setSeriesNumber: 7002];
    [colour setModalityAsSource: YES];
    unsigned char rgb[2 * 2 * 3] = {255, 0, 0, 0, 255, 0, 0, 0, 255, 10, 20, 30};
    [colour setPixelData: rgb samplePerPixel: 3 bitsPerPixel: 8 width: 2 height: 2];
    report[@"colourWritten"] = @([colour writeDCMFile: nil] != nil);
#if !__has_feature(objc_arc)
    [colour release];
#endif
    NSArray *derived = [BrowserController addFiles: [NSArray arrayWithObjects: first, second, nil] toContext: context toDatabase: browser onlyDICOM: YES notifyAddedFiles: YES parseExistingObject: YES dbFolder: [browser documentsDirectory] generatedByOsiriX: YES];
    report[@"derivedImages"] = @([derived count]);
    report[@"derivedSameSeries"] = @([[derived valueForKeyPath: @"series.seriesDICOMUID"] count] == 2 && [[NSSet setWithArray: [derived valueForKeyPath: @"series.seriesDICOMUID"]] count] == 1);
    report[@"derivedSeriesName"] = [[derived lastObject] valueForKeyPath: @"series.name"];
    report[@"kitFilesLeft"] = @([[NSFileManager defaultManager] fileExistsAtPath: first]);

    NSString *path = [[[NSProcessInfo processInfo] environment] objectForKey: @"ISIX_LEGACY_PROBE_OUTPUT"];
    if (path) [report writeToFile: [path stringByAppendingFormat: @"-database-%@.plist", report[@"arc"]] atomically: YES];
    return 0;
}

@end
