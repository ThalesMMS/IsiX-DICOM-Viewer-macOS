/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation,  version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE.  See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos.  If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program:   OsiriX
  Copyright (c) OsiriX Team
  All rights reserved.
  Distributed under GNU - LGPL
  
  See http://www.osirix-viewer.com/copyright.html for details.
     This software is distributed WITHOUT ANY WARRANTY; without even
     the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
     PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

// Compiled with ARC.

#import "IsiXDCMTKAnonymizer.h"
#import "IsiXDCMTKInternal.hpp"

#include <dcmtk/dcmdata/dctk.h>
#include <dcmtk/dcmdata/dcdicent.h>
#include <dcmtk/dcmdata/dcfcache.h>
#include <dcmtk/dcmdata/dcpixseq.h>
#include <dcmtk/dcmdata/dcpxitem.h>
#include <dcmtk/dcmdata/dcspchrs.h>
#include "HorosDCMTKSeekableInput.h"
#include "HorosSelectedAnonymizationCatalog.h"
#include <algorithm>
#include <cstring>
#include <memory>
#include <set>
#include <string>
#include <vector>
#include <sys/stat.h>
#include <unistd.h>

#if !__has_feature(objc_arc)
#error "IsiXDCMTKAnonymizer.mm is compiled with ARC (-fobjc-arc)"
#endif

namespace {

DcmTagKey Key(uint32_t tag)
{
    return DcmTagKey((Uint16)(tag >> 16), (Uint16)(tag & 0xffff));
}

// Bytes as they are: a UID is ASCII, and anything else must still compare
// equal to itself on the way back.
NSString *Text(const OFString &value)
{
    return [[NSString alloc] initWithBytes:value.data() length:value.length() encoding:NSISOLatin1StringEncoding];
}

OFString Bytes(NSString *value)
{
    NSData *data = [value dataUsingEncoding:NSISOLatin1StringEncoding] ?: [NSData data];
    return OFString(static_cast<const char *>(data.bytes), data.length);
}

bool rootUID(DcmItem &item, const DcmTagKey &key, OFString &value)
{
    DcmElement *element = nullptr;
    return item.findAndGetElement(key, element, OFFalse).good() &&
        element->getVR() == EVR_UI && element->getLengthField() > 0 &&
        element->getLengthField() <= 64 && element->getOFStringArray(value).good() && !value.empty();
}

E_TransferSyntax sourceTransferSyntax(DcmFileFormat &file)
{
    // A deflated source is read through an Explicit LE backing dataset. Its
    // original serialization syntax remains in the retained file meta.
    OFString syntax;
    if (rootUID(*file.getMetaInfo(), DCM_TransferSyntaxUID, syntax))
        return DcmXfer(syntax.c_str()).getXfer();
    return file.getDataset()->getOriginalXfer(); // Dataset without file meta.
}

unsigned publicPolicy(const DcmTagKey &key)
{
    if (key.getElement() == 0) return 2; // Generic group length.
    uint32_t group = key.getGroup();
    if ((group & 0xff00) == 0x5000 || (group & 0xff00) == 0x6000 || (group & 0xff00) == 0x7f00)
        group &= 0xff00; // Retired repeating groups in the frozen catalog.
    uint64_t needle = uint64_t((group << 16) | key.getElement()) << 8;
    auto begin = std::begin(HorosSelectedPublicFields), end = std::end(HorosSelectedPublicFields);
    auto found = std::lower_bound(begin, end, needle);
    return found != end && (*found >> 8) == (needle >> 8) ? unsigned(*found & 255) : 0;
}

// Capture serialized leaf sizes and tree boundaries before writing. DCMTK can
// turn an inaccessible deferred value into an empty element while reporting a
// successful header write. A fresh full parse must still have this shape.
using Shape = std::vector<uint64_t>;
bool elementShape(DcmElement &element, E_TransferSyntax xfer, Shape &shape);
bool itemShape(DcmItem &item, E_TransferSyntax xfer, Shape &shape)
{
    shape.push_back(0x100000000ULL);
    for (unsigned long i = 0; i < item.card(); ++i) {
        DcmElement *element = item.getElement(i);
        if (element->getTag().getElement() == 0 || element->getTag() == DCM_DataSetTrailingPadding) continue;
        if (!elementShape(*element, xfer, shape)) return false;
    }
    shape.push_back(0x200000000ULL);
    return true;
}

bool elementShape(DcmElement &element, E_TransferSyntax xfer, Shape &shape)
{
    shape.push_back((uint32_t(element.getTag().getGroup()) << 16) | element.getTag().getElement());
    if (element.ident() == EVR_SQ) {
        auto &sequence = static_cast<DcmSequenceOfItems &>(element);
        shape.push_back(sequence.card());
        for (unsigned long i = 0; i < sequence.card(); ++i)
            if (!itemShape(*sequence.getItem(i), xfer, shape)) return false;
        return true;
    }
    if (element.ident() == EVR_PixelData) {
        auto &pixels = static_cast<DcmPixelData &>(element);
        E_TransferSyntax representation;
        const DcmRepresentationParameter *parameters = nullptr;
        pixels.getOriginalRepresentationKey(representation, parameters);
        if (DcmXfer(representation).usesEncapsulatedFormat()) {
            DcmPixelSequence *sequence = nullptr;
            if (pixels.getEncapsulatedRepresentation(representation, parameters, sequence).bad() || !sequence) return false;
            shape.push_back(sequence->card());
            for (unsigned long i = 0; i < sequence->card(); ++i) {
                DcmPixelItem *fragment = nullptr;
                if (sequence->getItem(fragment, i).bad() || !fragment || !elementShape(*fragment, xfer, shape)) return false;
            }
            return true;
        }
    }
    const Uint32 length = element.getLength(xfer, EET_UndefinedLength);
    shape.push_back(length);
    if (!element.valueLoaded() && length) {
        // A skipped value may extend past EOF even when loadFile succeeds.
        // Probe its final byte without loading its payload into memory.
        Uint8 byte;
        if (element.getPartialValue(&byte, length - 1, 1).bad()) return false;
    }
    return true;
}

bool sameSource(const char *path, const struct stat &before)
{
    struct stat now;
    return stat(path, &now) == 0 && S_ISREG(now.st_mode) && (now.st_mode & 0444) &&
        access(path, R_OK) == 0 && now.st_dev == before.st_dev && now.st_ino == before.st_ino &&
        now.st_size == before.st_size && now.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec &&
        now.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec &&
        now.st_ctimespec.tv_sec == before.st_ctimespec.tv_sec && now.st_ctimespec.tv_nsec == before.st_ctimespec.tv_nsec;
}

// What the file's guarded calls answer when DCMTK throws.
template <typename Body>
bool Guarded(const char *operation, Body &&body)
{
    bool answer = false;
    IsiXDCMTKGuard(NULL, operation, [&]() -> NSError * { answer = body(); return nil; });
    return answer;
}

// Avoid passing an exception from the input stream (which can contain a
// filename) to the application's normal diagnostic path for a teaching job.
template <typename Body>
bool teachingGuard(Body &&body)
{
    try { return body(); }
    catch (...) { return false; }
}

// A private element comes as bytes of an unknown representation from a file in
// Implicit VR, which DCMTK tells apart from one written as UN; `unknown` reads
// both as text too.
NSString *shortASCII(DcmElement &element, bool unknown = false)
{
    const Uint32 length = element.getLengthField();
    const DcmEVR vr = element.getVR();
    const bool bytesAlone = vr == EVR_UN || vr == EVR_UNKNOWN || vr == EVR_UNKNOWN2B;
    if (!(DcmVR(vr).isaString() || (unknown && bytesAlone)) || length > 4096) return nil;
    if (!length) return @"";
    std::string bytes(length, 0);
    if (element.getPartialValue(&bytes[0], 0, length).bad()) return nil;
    // Many files pad any text with a NUL, and DCMTK turns the trailing spaces
    // of an element in memory into NULs when it counts its values.
    while (!bytes.empty() && (bytes.back() == ' ' || bytes.back() == 0)) bytes.pop_back();
    for (unsigned char c : bytes)
        if (c < 0x20 || c > 0x7e) return nil;
    return [[NSString alloc] initWithBytes:bytes.data() length:bytes.size() encoding:NSASCIIStringEncoding];
}

// A binary numeric value with extra words can carry unreviewed data even
// though its tag and VR match the dictionary. Check the multiplicity too.
bool teachingMultiplicity(DcmElement &element)
{
    if (!element.getLengthField() || element.ident() == EVR_SQ || element.ident() == EVR_PixelData) return true;
    const DcmVR vr(element.getVR());
    if (!vr.isaString() && element.getVR() != EVR_OV) {
        const size_t width = element.getVR() == EVR_AT ? 4 : vr.getValueWidth();
        if (!width || element.getLengthField() % width != 0) return false;
    }
    const unsigned long count = element.getVM();
    const auto &dictionary = dcmDataDict.rdlock();
    const auto *entry = dictionary.findEntry(element.getTag(), nullptr);
    const bool ok = entry && int64_t(count) >= entry->getVMMin() &&
        (entry->getVMMax() == DcmVariableVM || int64_t(count) <= entry->getVMMax());
    dcmDataDict.rdunlock();
    return ok;
}

// The offsets are themselves binary attributes. Never copy arbitrary data
// under those tags. A nonempty table must address actual fragment starts.
bool teachingFragments(DcmPixelData &pixels, E_TransferSyntax xfer, Uint32 frames,
                       DcmElement *offsets, DcmElement *lengths)
{
    DcmPixelSequence *sequence = nullptr;
    DcmPixelItem *table = nullptr;
    if (pixels.getEncapsulatedRepresentation(xfer, nullptr, sequence).bad() || !sequence ||
        sequence->card() <= frames || sequence->getItem(table, 0).bad() || !table) return false;
    const Uint32 size = table->getLengthField();
    if (offsets || lengths) {
        if (!offsets || !lengths || size || sequence->card() != frames + 1 ||
            offsets->getVR() != EVR_OV || lengths->getVR() != EVR_OV ||
            offsets->getLengthField() != uint64_t(frames) * 8 ||
            lengths->getLengthField() != uint64_t(frames) * 8) return false;
    } else if (size && size != uint64_t(frames) * 4) return false;
    uint64_t position = 0;
    Uint32 next = 0;
    DcmFileCache cache;
    for (unsigned long i = 1; i < sequence->card(); ++i) {
        DcmPixelItem *fragment = nullptr;
        if (sequence->getItem(fragment, i).bad() || !fragment) return false;
        const Uint32 bytes = fragment->getLengthField();
        if (!bytes || bytes % 2) return false;
        if (offsets) {
            Uint64 offset = 0, length = 0;
            if (offsets->getUint64(offset, i - 1).bad() || offset != position ||
                lengths->getUint64(length, i - 1).bad() ||
                (length != bytes && length != bytes - 1)) return false;
        } else if (size && next < frames) {
            Uint32 offset = 0;
            if (table->getPartialValue(&offset, next * 4, 4, &cache).bad() ||
                offset < position || (i == 1 && offset != 0)) return false;
            if (offset == position) ++next;
        }
        position += uint64_t(bytes) + 8;
    }
    return !size || next == frames;
}

bool teachingPixels(DcmDataset &dataset, DcmPixelData &pixels, E_TransferSyntax xfer)
{
    Uint16 rows, columns, samples, bits, stored, high;
    Sint32 frames = 1;
    // Use the same unmodified bytes as the recursive policy. DCMTK's text
    // getters may convert a trailing space to a NUL in the source element.
    DcmElement *code = nullptr, *count = nullptr;
    if (dataset.findAndGetElement(DCM_PhotometricInterpretation, code, OFFalse).bad() || !code) return false;
    NSString *model = shortASCII(*code);
    if (!model) return false;
    if (dataset.findAndGetElement(DCM_NumberOfFrames, count, OFFalse).good()) {
        const char *text = count ? shortASCII(*count).UTF8String : nullptr;
        char *end = nullptr;
        const long value = text ? strtol(text, &end, 10) : 0;
        if (value < 1 || value > INT32_MAX || !end || *end) return false;
        frames = Sint32(value);
    }
    if (dataset.findAndGetUint16(DCM_Rows, rows).bad() || !rows ||
        dataset.findAndGetUint16(DCM_Columns, columns).bad() || !columns ||
        dataset.findAndGetUint16(DCM_SamplesPerPixel, samples).bad() ||
        samples != (([model isEqualToString:@"MONOCHROME1"] || [model isEqualToString:@"MONOCHROME2"]) ? 1 : 3) ||
        dataset.findAndGetUint16(DCM_BitsAllocated, bits).bad() ||
        (bits != 1 && bits != 8 && bits != 16 && bits != 32 && bits != 64) ||
        dataset.findAndGetUint16(DCM_BitsStored, stored).bad() || !stored || stored > bits ||
        dataset.findAndGetUint16(DCM_HighBit, high).bad() || high >= bits || high + 1 < stored) return false;
    DcmSequenceOfItems *groups = nullptr;
    if (dataset.tagExists(DCM_PerFrameFunctionalGroupsSequence) &&
        (dataset.findAndGetSequence(DCM_PerFrameFunctionalGroupsSequence, groups).bad() ||
         !groups || groups->card() != static_cast<unsigned long>(frames))) return false;
    DcmElement *offsets = nullptr, *lengths = nullptr;
    dataset.findAndGetElement(DCM_ExtendedOffsetTable, offsets, OFFalse);
    dataset.findAndGetElement(DCM_ExtendedOffsetTableLengths, lengths, OFFalse);
    if (DcmXfer(xfer).usesEncapsulatedFormat())
        return teachingFragments(pixels, xfer, Uint32(frames), offsets, lengths);
    if (offsets || lengths) return false;
    // Native multiframe data has one padding boundary, after the last frame.
    // Check the product before multiplication and disallow trailing payloads.
    if ([model isEqualToString:@"YBR_FULL_422"] || [model isEqualToString:@"YBR_PARTIAL_422"]) samples = 2;
    const uint64_t frameBits = uint64_t(rows) * columns * samples * bits;
    if (frameBits > uint64_t(0xfffffffe) * 8 / uint64_t(frames)) return false;
    const uint64_t bytes = (frameBits * frames + 7) / 8;
    return pixels.getLengthField() == bytes + (bytes & 1);
}

// Visit each element, including the ones following the pixels. Iterate in
// reverse to let the policy discard an element without skipping its neighbor.
bool filterTeachingItem(DcmItem &item, IsiXDCMTKTeachingRule rule, unsigned depth,
                        std::set<DcmTagKey> &kept, std::set<DcmTagKey> &pointers)
{
    if (depth > 16) return false;
    for (unsigned long i = item.card(); i > 0; --i) @autoreleasepool {
        DcmElement *element = item.getElement(i - 1);
        if (!element) return false;
        const DcmTagKey key = element->getTag();
        const Uint32 tag = (Uint32(key.getGroup()) << 16) | key.getElement();
        NSString *replacement = nil;
        NSString *vr = @(DcmVR(element->getVR()).getVRName());
        NSString *ascii = key.isPrivate() ? nil : shortASCII(*element);
        auto action = rule(tag, vr, ascii, depth == 0, &replacement);
        if (action == IsiXDCMTKTeachingActionRemove) {
            if (item.remove(i - 1) != element) return false;
            delete element;
            continue;
        }
        if (action == IsiXDCMTKTeachingActionRefuse ||
            !DcmVR(element->getVR()).isEquivalent(DcmVR(DcmTag(key).getEVR()))) return false;
        if (action == IsiXDCMTKTeachingActionKeep && !teachingMultiplicity(*element)) return false;
        if (element->getLengthField()) kept.insert(key);
        if (element->getVR() == EVR_AT) {
            for (unsigned long j = 0; j < element->getVM(); ++j) {
                DcmTagKey target;
                if (element->getTagVal(target, j).bad() || target.isPrivate()) return false;
                pointers.insert(target);
            }
        }
        if (action == IsiXDCMTKTeachingActionKeep && element->getVR() == EVR_UI &&
            (!ascii || !dcmFindNameOfUID(ascii.UTF8String))) return false;
        if (element->ident() == EVR_SQ) {
            if (action != IsiXDCMTKTeachingActionKeep) return false;
            auto &sequence = static_cast<DcmSequenceOfItems &>(*element);
            for (unsigned long j = 0; j < sequence.card(); ++j) {
                DcmItem *child = sequence.getItem(j);
                if (!child || !filterTeachingItem(*child, rule, depth + 1, kept, pointers)) return false;
            }
        } else if (action == IsiXDCMTKTeachingActionReplace) {
            if (!replacement || !DcmVR(element->getVR()).isaString() ||
                ![replacement canBeConvertedToEncoding:NSASCIIStringEncoding] ||
                element->putString(replacement.UTF8String).bad()) return false;
        } else if (action != IsiXDCMTKTeachingActionKeep) return false;
    }
    return true;
}

// DcmItem::compare materializes both pixel arrays. Compare their bytes
// separately, keeping only a pair of small buffers even for multiframe CT.
bool verifyTeachingData(DcmDataset &expected, DcmDataset &actual, E_TransferSyntax xfer)
{
    std::unique_ptr<DcmElement> a(expected.remove(DCM_PixelData)), b(actual.remove(DCM_PixelData));
    if (!a || !b || a->ident() != EVR_PixelData || b->ident() != EVR_PixelData ||
        expected.compare(actual) != 0) return false;
    std::vector<Uint8> left(128 * 1024), right(left.size());
    auto equal = [&](DcmElement &first, DcmElement &second) {
        const Uint32 length = first.getLengthField();
        if (length == DCM_UndefinedLength || length != second.getLengthField()) return false;
        DcmFileCache firstFile, secondFile;
        for (Uint32 position = 0; position < length;) {
            const Uint32 count = std::min<Uint32>(length - position, Uint32(left.size()));
            if (first.getPartialValue(left.data(), position, count, &firstFile).bad() ||
                second.getPartialValue(right.data(), position, count, &secondFile).bad() ||
                memcmp(left.data(), right.data(), count)) return false;
            position += count;
        }
        return true;
    };
    if (!DcmXfer(xfer).usesEncapsulatedFormat()) return equal(*a, *b);
    DcmPixelSequence *source = nullptr, *copy = nullptr;
    if (static_cast<DcmPixelData &>(*a).getEncapsulatedRepresentation(xfer, nullptr, source).bad() ||
        static_cast<DcmPixelData &>(*b).getEncapsulatedRepresentation(xfer, nullptr, copy).bad() ||
        !source || !copy || source->card() < 2 || source->card() != copy->card()) return false;
    for (unsigned long i = 0; i < source->card(); ++i) {
        DcmPixelItem *first = nullptr, *second = nullptr;
        if (source->getItem(first, i).bad() || copy->getItem(second, i).bad() ||
            !first || !second || !equal(*first, *second)) return false;
    }
    return true;
}

} // namespace

@implementation IsiXDCMTKSelectedElement
{
@package
    BOOL _exists, _isPixelData;
    NSString *_valueRepresentation, *_dictionaryValueRepresentation;
    NSInteger _catalogPolicy;
}
- (BOOL)exists { return _exists; }
- (BOOL)isPixelData { return _isPixelData; }
- (NSString *)valueRepresentation { return _valueRepresentation ?: @""; }
- (NSString *)dictionaryValueRepresentation { return _dictionaryValueRepresentation ?: @""; }
- (NSInteger)catalogPolicy { return _catalogPolicy; }
@end

@implementation IsiXDCMTKAnonymizationFile
{
    std::unique_ptr<HorosDCMTKSeekableInput> _input;
    std::string _path, _folder;
    NSString *_folderPath;
    struct stat _source;
    E_TransferSyntax _xfer;
    Shape _shape;
    // The declared character set's converters, prepared at the first text
    // that needs them: the selected-field editor cannot change the declaration
    // without re-encoding every unselected text value, and DCMTK decodes code
    // extensions but does not encode into them.
    std::unique_ptr<DcmSpecificCharacterSet> _encoder, _decoder;
    bool _prepared, _usable;
}

+ (instancetype)stagedFileAtPath:(NSString *)path
{
    return [self fileAtPath:path backingDirectory:path.stringByDeletingLastPathComponent teaching:NO];
}

+ (instancetype)teachingFileAtPath:(NSString *)path
{
    return [self fileAtPath:path backingDirectory:NSTemporaryDirectory() teaching:YES];
}

+ (instancetype)fileAtPath:(NSString *)path backingDirectory:(NSString *)folderPath teaching:(BOOL)teaching
{
    IsiXDCMTKAnonymizationFile *file = [[self alloc] initPrivately];
    const char *filename = path.fileSystemRepresentation;
    const char *folder = folderPath.fileSystemRepresentation;
    if (!filename || !folder) return nil;
    file->_folderPath = folderPath;
    auto load = [&]() {
        file->_path = filename;
        file->_folder = folder;
        file->_input.reset(new HorosDCMTKSeekableInput());
        file->_input->fileFormat().setMaxNestingDepth(16);
        if (stat(filename, &file->_source) != 0 || !S_ISREG(file->_source.st_mode) ||
            !(file->_source.st_mode & 0444) || access(filename, R_OK) != 0 ||
            file->_input->load(filename, folder).bad()) return false;
        file->_xfer = sourceTransferSyntax(file->_input->fileFormat());
        return true;
    };
    const bool loaded = teaching ? teachingGuard(load) : Guarded("DcmFileFormat::loadFile", load);
    return loaded ? file : nil;
}

- (instancetype)initPrivately
{
    if ((self = [super init])) {
        _xfer = EXS_Unknown;
        _prepared = _usable = false;
    }
    return self;
}

- (DcmFileFormat &)file
{
    return _input->fileFormat();
}

- (BOOL)supportsTeachingImage
{
    return teachingGuard([&]() {
        DcmDataset *dataset = [self file].getDataset();
        DcmMetaInfo *meta = [self file].getMetaInfo();
        OFString storage, instance, metaValue;
        DcmElement *pixels = nullptr;
        return _xfer != EXS_Unknown && dataset->canWriteXfer(_xfer) &&
            rootUID(*dataset, DCM_SOPClassUID, storage) && dcmIsImageStorageSOPClassUID(storage.c_str()) &&
            rootUID(*dataset, DCM_SOPInstanceUID, instance) &&
            (!meta->tagExists(DCM_MediaStorageSOPClassUID, OFFalse) ||
             (rootUID(*meta, DCM_MediaStorageSOPClassUID, metaValue) && metaValue == storage)) &&
            (!meta->tagExists(DCM_MediaStorageSOPInstanceUID, OFFalse) ||
             (rootUID(*meta, DCM_MediaStorageSOPInstanceUID, metaValue) && metaValue == instance)) &&
            dataset->findAndGetElement(DCM_PixelData, pixels, OFFalse).good() &&
            pixels->ident() == EVR_PixelData && pixels->getLengthField() != 0 &&
            teachingPixels(*dataset, static_cast<DcmPixelData &>(*pixels), _xfer);
    });
}

- (NSString *)teachingValueForTag:(uint32_t)tag
{
    NSString *value = nil;
    teachingGuard([&]() {
        DcmElement *element = nullptr;
        if ([self file].getDataset()->findAndGetElement(Key(tag), element, OFFalse).bad()) return false;
        value = shortASCII(*element, Key(tag).isPrivate());
        return true;
    });
    return value;
}

- (NSArray<NSString *> *)teachingValuesForTag:(uint32_t)tag inItemsOfSequence:(uint32_t)sequence
{
    NSMutableArray<NSString *> *values = [NSMutableArray array];
    teachingGuard([&]() {
        DcmSequenceOfItems *items = nullptr;
        if ([self file].getDataset()->findAndGetSequence(Key(sequence), items).bad() || !items) return false;
        for (unsigned long i = 0; i < items->card(); ++i) {
            DcmElement *element = nullptr;
            DcmItem *item = items->getItem(i);
            const bool found = item && item->findAndGetElement(Key(tag), element, OFFalse).good() && element;
            [values addObject:(found ? shortASCII(*element) : nil) ?: @""];
        }
        return true;
    });
    return values;
}

- (BOOL)applyTeachingRule:(NS_NOESCAPE IsiXDCMTKTeachingRule)rule
{
    return teachingGuard([&]() {
        std::set<DcmTagKey> kept, pointers;
        return [self supportsTeachingImage] && filterTeachingItem(*[self file].getDataset(), rule, 0, kept, pointers) &&
            std::includes(kept.begin(), kept.end(), pointers.begin(), pointers.end());
    });
}

- (BOOL)writeTeachingCopyToPath:(NSString *)destination
                     rootValues:(NSDictionary<NSNumber *, NSString *> *)values
                           rule:(NS_NOESCAPE IsiXDCMTKTeachingRule)rule
{
    const char *output = destination.fileSystemRepresentation;
    NSString *directory = destination.stringByDeletingLastPathComponent;
    const char *folder = directory.fileSystemRepresentation;
    std::string temporary;
    bool created = false;
    const bool written = output && folder && teachingGuard([&]() {
        DcmDataset *dataset = [self file].getDataset();
        if (![self applyTeachingRule:rule]) return false;
        for (NSNumber *key in values) {
            NSString *value = values[key];
            DcmTag tag(Key(key.unsignedIntValue));
            if (!DcmVR(tag.getEVR()).isaString() || ![value canBeConvertedToEncoding:NSASCIIStringEncoding] ||
                dataset->putAndInsertString(tag, value.UTF8String, OFTrue).bad()) return false;
        }
        // A fresh container prevents the original preamble and private file
        // meta (including implementation, AE and application data) surviving.
        DcmFileFormat clean([self file].getAndRemoveDataset(), OFFalse);
        Shape expected;
        OFString storage, instance;
        if (!itemShape(*dataset, _xfer, expected) ||
            !rootUID(*dataset, DCM_SOPClassUID, storage) ||
            !rootUID(*dataset, DCM_SOPInstanceUID, instance)) return false;
        temporary = std::string(folder) + "/.teaching-XXXXXX";
        int fd = mkstemp(&temporary[0]);
        if (fd < 0) return false;
        created = true;
        if (close(fd) != 0 || clean.saveFile(temporary.c_str(), _xfer, EET_UndefinedLength,
            EGL_withoutGL, EPD_withoutPadding, 0, 0, EWM_createNewMeta).bad()) return false;
        HorosDCMTKSeekableInput check;
        DcmFileFormat &verified = check.fileFormat();
        verified.setMaxNestingDepth(16);
        Shape actual;
        OFString metaClass, metaInstance;
        if (check.load(temporary.c_str(), folder).bad() || sourceTransferSyntax(verified) != _xfer ||
            !rootUID(*verified.getMetaInfo(), DCM_MediaStorageSOPClassUID, metaClass) || storage != metaClass ||
            !rootUID(*verified.getMetaInfo(), DCM_MediaStorageSOPInstanceUID, metaInstance) || instance != metaInstance ||
            !itemShape(*verified.getDataset(), _xfer, actual) || expected != actual ||
            !verifyTeachingData(*dataset, *verified.getDataset(), _xfer) ||
            !sameSource(_path.c_str(), _source)) return false;
        if (renamex_np(temporary.c_str(), output, RENAME_EXCL) == 0) return true;
        // exFAT and FAT have no exclusive rename: look at the name just before.
        struct stat existing;
        return (errno == ENOTSUP || errno == EINVAL) && lstat(output, &existing) != 0 && errno == ENOENT &&
            rename(temporary.c_str(), output) == 0;
    });
    if (created && !written) unlink(temporary.c_str());
    return written;
}

- (NSString *)UIDForTag:(const DcmTagKey &)key inMeta:(BOOL)meta
{
    NSString *uid = nil;
    Guarded("DcmItem::findAndGetElement", [&]() {
        OFString value;
        DcmItem *item = meta ? (DcmItem *)[self file].getMetaInfo() : (DcmItem *)[self file].getDataset();
        if (rootUID(*item, key, value)) uid = Text(value);
        return true;
    });
    return uid;
}

- (NSString *)datasetSOPClassUID { return [self UIDForTag:DCM_SOPClassUID inMeta:NO]; }
- (NSString *)datasetSOPInstanceUID { return [self UIDForTag:DCM_SOPInstanceUID inMeta:NO]; }
- (NSString *)metaStorageSOPClassUID { return [self UIDForTag:DCM_MediaStorageSOPClassUID inMeta:YES]; }
- (NSString *)metaStorageSOPInstanceUID { return [self UIDForTag:DCM_MediaStorageSOPInstanceUID inMeta:YES]; }

- (BOOL)canKeepTransferSyntax
{
    return Guarded("DcmDataset::canWriteXfer", [&]() {
        return _xfer != EXS_Unknown && [self file].getDataset()->canWriteXfer(_xfer);
    });
}

- (BOOL)recordShape
{
    return Guarded("DcmItem::getLength", [&]() {
        Shape shape;
        if (!itemShape(*[self file].getDataset(), _xfer, shape) || !sameSource(_path.c_str(), _source)) return false;
        _shape = std::move(shape);
        return true;
    });
}

- (NSData *)characterSet
{
    NSData *declared = [NSData data];
    Guarded("DcmItem::findAndGetOFStringArray", [&]() {
        OFString charset;
        [self file].getDataset()->findAndGetOFStringArray(DCM_SpecificCharacterSet, charset, OFFalse);
        declared = [NSData dataWithBytes:charset.data() length:charset.length()];
        return true;
    });
    return declared;
}

- (IsiXDCMTKSelectedElement *)elementForTag:(uint32_t)tag
{
    IsiXDCMTKSelectedElement *facts = [IsiXDCMTKSelectedElement new];
    Guarded("DcmItem::findAndGetElement", [&]() {
        const DcmTagKey key = Key(tag);
        DcmElement *existing = nullptr;
        [self file].getDataset()->findAndGetElement(key, existing, OFFalse); // Only the dataset root.
        facts->_exists = existing != nullptr;
        facts->_isPixelData = existing && existing->ident() == EVR_PixelData;
        facts->_valueRepresentation = existing ? @(DcmVR(existing->getVR()).getVRName()) : @"";
        facts->_dictionaryValueRepresentation = @(DcmVR(DcmTag(key).getEVR()).getVRName());
        facts->_catalogPolicy = publicPolicy(key);
        return true;
    });
    return facts;
}

- (NSData *)encodeUTF8:(NSData *)utf8Data valueRepresentation:(NSString *)valueRepresentation
        codeExtensions:(BOOL)extensions
{
    NSData *encodedData = nil;
    Guarded("DcmSpecificCharacterSet::convertString", [&]() {
        OFString declaration;
        [self file].getDataset()->findAndGetOFStringArray(DCM_SpecificCharacterSet, declaration, OFFalse);
        if (!_prepared) {
            _prepared = true;
            const OFString charset = declaration == "ISO_IR 6" ? "" : declaration;
            _decoder.reset(new DcmSpecificCharacterSet());
            _usable = _decoder->selectCharacterSet(charset, "ISO_IR 192").good() &&
                _decoder->setConversionFlags(OFCharacterEncoding::AbortTranscodingOnIllegalSequence).good();
            if (_usable && !extensions) {
                _encoder.reset(new DcmSpecificCharacterSet());
                _usable = _encoder->selectCharacterSet("ISO_IR 192", charset).good() &&
                    _encoder->setConversionFlags(OFCharacterEncoding::AbortTranscodingOnIllegalSequence).good();
            }
        }
        if (!_usable) return false;
        const OFString utf8(static_cast<const char *>(utf8Data.bytes), utf8Data.length);
        const DcmEVR vr = DcmVR(valueRepresentation.UTF8String).getEVR();
        const OFString delimiters = vr == EVR_PN ? "\\^=" :
            (vr == EVR_ST || vr == EVR_LT || vr == EVR_UT ? "" : "\\");
        OFString encoded, decoded;
        if (extensions) encoded = utf8; // ASCII needs no escape; prove its declared meaning below.
        else if (!_encoder || _encoder->convertString(utf8, encoded, delimiters).bad()) return false;
        if (encoded.find('\0') != OFString_npos || encoded.find('\x1b') != OFString_npos ||
            _decoder->convertString(encoded, decoded, delimiters).bad() || decoded != utf8) return false;
        encodedData = [NSData dataWithBytes:encoded.data() length:encoded.length()];
        return true;
    });
    return encodedData;
}

- (BOOL)applyReplacement:(IsiXDCMTKSelectedReplacement)replacement toTag:(uint32_t)tag value:(NSData *)valueData
{
    return Guarded("DcmItem::insert", [&]() {
        DcmDataset &dataset = *[self file].getDataset();
        const DcmTagKey key = Key(tag);
        const std::string value(static_cast<const char *>(valueData.bytes), valueData.length);
        DcmElement *existing = nullptr;
        dataset.findAndGetElement(key, existing, OFFalse); // Only the dataset root.
        DcmTag dictionaryTag(key);
        switch (replacement) {
            case IsiXDCMTKSelectedReplacementClearExisting:
                return existing != nullptr && existing->clear().good();
            case IsiXDCMTKSelectedReplacementInsertEmptySequence:
                return dataset.insertEmptyElement(DcmTag(key, EVR_SQ), OFTrue).good();
            case IsiXDCMTKSelectedReplacementEmptyPixelData: {
                if (!existing) return false;
                // clear() inherited from the byte value does not clear encapsulated
                // representations. Replace the selected value with a truly empty one.
                auto &pixels = static_cast<DcmPixelData &>(*existing);
                E_TransferSyntax representation;
                const DcmRepresentationParameter *parameters = nullptr;
                pixels.getOriginalRepresentationKey(representation, parameters);
                std::unique_ptr<DcmPixelData> empty(new DcmPixelData(existing->getTag()));
                if (DcmXfer(representation).usesEncapsulatedFormat()) {
                    std::unique_ptr<DcmPixelSequence> sequence(new DcmPixelSequence(DCM_PixelSequenceTag));
                    std::unique_ptr<DcmPixelItem> offsets(new DcmPixelItem(DCM_PixelItemTag));
                    if (sequence->insert(offsets.get()).bad()) return false;
                    offsets.release();
                    empty->putOriginalRepresentation(representation, parameters, sequence.release());
                }
                if (dataset.insert(empty.get(), OFTrue).bad()) return false;
                empty.release();
                return true;
            }
            case IsiXDCMTKSelectedReplacementInsertEmpty:
                return dataset.insertEmptyElement(dictionaryTag, OFTrue).good();
            case IsiXDCMTKSelectedReplacementPutIntoExisting:
                return existing != nullptr && existing->putString(value.c_str()).good();
            case IsiXDCMTKSelectedReplacementInsertText:
                if (key.isPrivateReservation()) dictionaryTag.setVR(EVR_LO);
                return dataset.putAndInsertString(dictionaryTag, value.c_str(), OFTrue).good();
        }
        return false;
    });
}

- (BOOL)removeContentItemsWithCode:(NSString *)code scheme:(NSString *)scheme
{
    return Guarded("DcmSequenceOfItems::remove", [&]() {
        DcmSequenceOfItems *content = nullptr;
        if ([self file].getDataset()->findAndGetSequence(DCM_ContentSequence, content, OFFalse).bad() || !content) return true;
        const OFString wantedCode = Bytes(code), wantedScheme = Bytes(scheme);
        for (unsigned long i = content->card(); i > 0; --i) {
            DcmItem *item = content->getItem(i - 1);
            DcmSequenceOfItems *names = nullptr;
            if (!item || item->findAndGetSequence(DCM_ConceptNameCodeSequence, names, OFFalse).bad() || !names || !names->card()) continue;
            OFString value, designator;
            names->getItem(0)->findAndGetOFString(DCM_CodeValue, value);
            names->getItem(0)->findAndGetOFString(DCM_CodingSchemeDesignator, designator);
            if (value != wantedCode || designator != wantedScheme) continue;
            DcmItem *removed = content->remove(i - 1);
            if (!removed) return false;
            delete removed;
        }
        return true;
    });
}

- (BOOL)writeVerifiedCopyToPath:(NSString *)outputPath temporaryTemplate:(NSString *)temporaryTemplate
                   storageClass:(NSString *)storageClass instance:(NSString *)instance
{
    const char *output = outputPath.fileSystemRepresentation;
    const char *temporaryPath = [_folderPath stringByAppendingPathComponent:temporaryTemplate].fileSystemRepresentation;
    std::vector<char> name;
    int fd = -1;
    const bool written = output && temporaryPath && Guarded("DcmFileFormat::saveFile", [&]() {
        name.assign(temporaryPath, temporaryPath + strlen(temporaryPath) + 1);
        fd = mkstemp(name.data());
        if (fd < 0 || close(fd) != 0) return false;
        if ([self file].saveFile(name.data(), _xfer, EET_UndefinedLength, EGL_recalcGL,
                                 EPD_noChange, 0, 0, EWM_updateMeta).bad()) return false;
        // A fresh parse of what was written must have the shape recorded and
        // name the identity the dataset had.
        HorosDCMTKSeekableInput verificationInput;
        DcmFileFormat &verified = verificationInput.fileFormat();
        verified.setMaxNestingDepth(16);
        Shape actual;
        OFString metaStorage, metaInstance;
        if (!sameSource(_path.c_str(), _source) ||
            verificationInput.load(name.data(), _folder.c_str()).bad() ||
            sourceTransferSyntax(verified) != _xfer ||
            !itemShape(*verified.getDataset(), _xfer, actual) || _shape != actual ||
            !rootUID(*verified.getMetaInfo(), DCM_MediaStorageSOPClassUID, metaStorage) || metaStorage != Bytes(storageClass) ||
            !rootUID(*verified.getMetaInfo(), DCM_MediaStorageSOPInstanceUID, metaInstance) || metaInstance != Bytes(instance))
            return false;
        return rename(name.data(), output) == 0;
    });
    if (!written && fd >= 0) unlink(name.data());
    return written;
}

@end
