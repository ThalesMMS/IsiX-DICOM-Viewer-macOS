/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation, version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE. See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos. If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program:  OsiriX
 Copyright (c) OsiriX Team
 All rights reserved.
 Distributed under GNU - LGPL
 
 See http://www.osirix-viewer.com/copyright.html for details.
   This software is distributed WITHOUT ANY WARRANTY; without even
   the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
   PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

// The DICOM tag editing of the metadata editor, the database's entities and
// the merge, through DCMTK: the edits are read into C++ requests, each one is
// resolved against the dataset (its VR decides the text encoding and length
// limit), and each file is published atomically. The entry reader takes the
// loosely typed array those callers build, which is why it lives with the
// requests it fills.

#import "IsiXDCMTKTagEditor.h"
#include "IsiXDCMTKInternal.hpp"
#import "HorosAtomicFileWriter.h"
// The DICOM value types; found in GENERATED_MODULEMAP_DIR, because the
// targets compiling this file build without clang modules.
#import "IsiXDICOMFile-Swift.h"

#include <dcmtk/dcmdata/dctk.h>
#include <dcmtk/dcmdata/dcspchrs.h>
#include <dcmtk/dcmdata/dcuid.h>
#include <string>
#include <vector>

#include "HorosDCMTKTagEditing.h"
#include "HorosDCMTKSeekableInput.h"

// One requested change to one element. Removing an element and emptying it are
// different requests and were not distinguished before: everything became a
// replacement, so a request to delete a tag left it present and empty.
typedef struct
{
    unsigned short group;
    unsigned short element;
    bool removes;
    std::string value; // UTF-8 until the destination leaf is resolved.
    // Empty for a top-level element. Otherwise the sequences to descend,
    // outermost first, before group/element names an element inside the last
    // item.
    std::vector<HorosTagPathStep> path;
} HorosTagEdit;

// KVC paths are an Objective-C boundary: reject nonintegral or out-of-range
// numbers before narrowing them to a tag or sequence item index.
static bool HorosReadEditNumber(id number, uint64_t maximum, uint64_t *result)
{
    if (![number isKindOfClass:[NSNumber class]]) return false;
    uint64_t value = [number unsignedLongLongValue];
    if ([number compare:@0] == NSOrderedAscending || value > maximum ||
        [number compare:@(value)] != NSOrderedSame) return false;
    *result = value;
    return true;
}

// Use the complete address in diagnostics, including zero-based item indices.
static NSString *HorosTagEditAddress(const HorosTagEdit &edit)
{
    NSMutableString *address = [NSMutableString string];
    for (const HorosTagPathStep &step : edit.path)
        [address appendFormat:@"(%04x,%04x)[%u].", step.group, step.element, step.item];
    [address appendFormat:@"(%04x,%04x)", edit.group, edit.element];
    return address;
}

// Reads the loosely typed argument several callers build: an entry of one
// element removes that tag, an entry of two replaces it with the second, and an
// empty string is a legitimate replacement value. NSNull in the second position
// is a removal too, because that is how the metadata editor already marks a row
// as "to be deleted". Entries that are not shaped like that are counted and
// skipped rather than raising, because the argument arrives from callers that
// assemble it by hand.
static std::vector<HorosTagEdit> HorosTagEditsFromEntries( NSArray *entries, NSUInteger *rejected, NSMutableArray *refusals = nil)
{
    std::vector<HorosTagEdit> edits;
    
    for( id entry in entries)
    {
        @try
        {
            if( [entry isKindOfClass: [NSArray class]] == NO || [(NSArray*) entry count] == 0)
            {
                if( rejected) (*rejected)++;
                [refusals addObject:@"An edit has no readable element address."];
                continue;
            }
        
            NSArray *fields = (NSArray*) entry;
            id first = [fields objectAtIndex: 0];
        
            HorosTagEdit edit = {};
        
            // A tag names an element at the top level. A path names one inside a
            // sequence, which the metadata editor addresses as
            // (0054,0016)[0].(0018,1074): reading only its first tag sent the edit
            // to the sequence element instead of to the value.
            if( [first respondsToSelector: NSSelectorFromString(@"steps")] && [first respondsToSelector: @selector(group)])
            {
                id path = first;
                uint64_t group = 0, element = 0;
                id steps = [path valueForKey:@"steps"];
                bool readable = [steps isKindOfClass:[NSArray class]] &&
                    HorosReadEditNumber([path valueForKey:@"group"], UINT16_MAX, &group) &&
                    HorosReadEditNumber([path valueForKey:@"element"], UINT16_MAX, &element);
                edit.group = (unsigned short)group;
                edit.element = (unsigned short)element;
                if (readable) for (id step in steps)
                {
                    uint64_t item = 0;
                    if (!HorosReadEditNumber([step valueForKey:@"item"], UINT32_MAX, &item) ||
                        !HorosReadEditNumber([step valueForKey:@"group"], UINT16_MAX, &group) ||
                        !HorosReadEditNumber([step valueForKey:@"element"], UINT16_MAX, &element))
                    {
                        readable = false;
                        break;
                    }
                    HorosTagPathStep descent;
                    descent.group = (unsigned short)group;
                    descent.element = (unsigned short)element;
                    descent.item = (unsigned int)item;
                    edit.path.push_back(descent);
                }

                if( !readable)
                {
                    if( rejected) (*rejected)++;
                    [refusals addObject:[NSString stringWithFormat:@"%@: the address or value could not be read.", HorosTagEditAddress(edit)]];
                    continue;
                }
            }
            else if( [first isKindOfClass: [DCMAttributeTag class]])
            {
                DCMAttributeTag *tag = (DCMAttributeTag*) first;
                edit.group = tag.group;
                edit.element = tag.element;
            }
            else
            {
                if( rejected) (*rejected)++;
                [refusals addObject:@"An edit has no readable element address."];
                continue;
            }

            edit.removes = (fields.count < 2) || [[fields objectAtIndex: 1] isKindOfClass: [NSNull class]];
        
            if( edit.removes == false)
            {
                id value = [fields objectAtIndex: 1];
            
                if( [value isKindOfClass: [NSString class]] == NO)
                {
                    if( rejected) (*rejected)++;
                    [refusals addObject:[NSString stringWithFormat:@"%@: the address or value could not be read.", HorosTagEditAddress(edit)]];
                    continue;
                }

                // Preserve the Unicode value until the file/item charset is known.
                // A C string would silently truncate an embedded NUL.
                NSData *bytes = [(NSString*) value dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:NO];
                if (!bytes || bytes.length > UINT32_MAX - 1 ||
                    (bytes.length && memchr(bytes.bytes, 0, bytes.length)))
                {
                    if (rejected) (*rejected)++;
                    [refusals addObject:[NSString stringWithFormat:@"%@: the value contains NUL, invalid Unicode, or exceeds the DICOM value length.", HorosTagEditAddress(edit)]];
                    continue;
                }
                if (bytes.length) edit.value.assign((const char *)bytes.bytes, bytes.length);

            }
        
            edits.push_back( edit);
        }
        @catch (NSException *exception)
        {
            if (rejected) (*rejected)++;
            [refusals addObject:@"An edit has no readable element address or value."];
        }
    }
    
    return edits;
}

// An item's declaration overrides its parent; an absent declaration inherits.
// Only the root's absence uses the same preference and Latin-1 fallback as the
// reader. Read the already loaded dataset rather than opening another file.
static NSString *HorosEffectiveCharacterSet(DcmItem &dataset, NSString *inherited)
{
    DcmElement *element = nullptr;
    if (dataset.findAndGetElement(DCM_SpecificCharacterSet, element, OFFalse).bad() || !element)
    {
        if (inherited) return inherited;
        NSString *chosen = [DCMCharacterSet characterSetWhenAbsent];
        return chosen.length ? chosen : @"ISO_IR 100";
    }
    OFString bytes;
    if (element->getOFStringArray(bytes).bad()) return @"<invalid charset>";
    NSString *charset = [[NSString alloc] initWithBytes:bytes.data() length:bytes.size()
                                               encoding:NSASCIIStringEncoding];
    return charset ? [charset stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]] : @"<invalid charset>";
}

// Whether the ASCII `text` reads as itself in a value of `vr` declaring
// `charset`: DCMTK's own reading of it, which also refuses a declaration it
// does not understand.
static bool HorosReadsAsItself(const std::string &text, DcmEVR vr, NSString *charset)
{
    DcmSpecificCharacterSet decoder;
    if (decoder.selectCharacterSet(charset.UTF8String, "ISO_IR 192").bad() ||
        decoder.setConversionFlags(OFCharacterEncoding::AbortTranscodingOnIllegalSequence).bad()) return false;
    const OFString delimiters = vr == EVR_PN ? "\\^=" :
        (vr == EVR_ST || vr == EVR_LT || vr == EVR_UT ? "" : "\\");
    const OFString written(text.data(), text.size());
    OFString read;
    return decoder.convertString(written, read, delimiters).good() && read == written;
}

// Whether the text of a value of `vr` is in the Specific Character Set.
static bool HorosUsesCharacterSet(DcmEVR vr)
{
    return vr == EVR_PN || vr == EVR_LO || vr == EVR_LT ||
        vr == EVR_SH || vr == EVR_ST || vr == EVR_UC || vr == EVR_UT || vr == EVR_UN;
}

// Foundation's single-code-page table is not an ISO 2022 DICOM encoder. Never
// select just the first term of a declaration with code extensions: ASCII is
// written there, as the anonymization does, and nothing else. ASCII VRs
// are independent of (0008,0005); emptying/removing needs no encoder.
static bool HorosEncodeEditValue(const std::string &utf8, DcmEVR vr, NSString *charset,
                                 std::string *encoded, std::string *reason)
{
    if (utf8.empty()) { encoded->clear(); return true; }
    NSString *value = [[NSString alloc] initWithBytes:utf8.data() length:utf8.size()
                                             encoding:NSUTF8StringEncoding];
    if (!value || utf8.find('\0') != std::string::npos)
    {
        if (reason) *reason = "the value contains NUL or invalid Unicode";
        return false;
    }
    NSStringEncoding encoding = NSASCIIStringEncoding;
    const bool usesCharset = HorosUsesCharacterSet(vr);
    if (usesCharset)
    {
        NSString *normalized = [[[charset stringByReplacingOccurrencesOfString:@"_" withString:@" "]
                                 stringByReplacingOccurrencesOfString:@"-" withString:@" "] uppercaseString];
        NSArray *safe = @[@"ISO IR 6", @"ISO IR 100", @"ISO IR 101", @"ISO IR 109", @"ISO IR 110",
                          @"ISO IR 144", @"ISO IR 127", @"ISO IR 126", @"ISO IR 138", @"ISO IR 148",
                          @"ISO IR 166", @"ISO IR 192", @"UTF 8", @"GB18030", @"GBK",
                          @"WINDOWS 1250", @"WINDOWS 1251", @"WINDOWS 1252", @"WINDOWS 1253",
                          @"WINDOWS 1254", @"WINDOWS 1255", @"WINDOWS 1256", @"WINDOWS 1257", @"WINDOWS 1258",
                          @"CP1250", @"CP1251", @"CP1252", @"CP1253", @"CP1254", @"CP1255", @"CP1256", @"CP1257", @"CP1258"];
        const bool onlyASCII = charset.length && [DCMCharacterSet writesOnlyASCIIDeclaring:charset];
        if (onlyASCII)
        {
            if (![DCMCharacterSet isASCII:value inTextDeclaring:charset])
            {
                if (reason) *reason = std::string("only plain ASCII text can be written in effective character set ") + charset.UTF8String;
                return false;
            }
            if (!HorosReadsAsItself(utf8, vr, charset))
            {
                if (reason) *reason = std::string("the text does not read back in effective character set ") + charset.UTF8String;
                return false;
            }
        }
        else if (normalized.length && ![safe containsObject:normalized])
        {
            if (reason) *reason = std::string("no safe text encoder for effective character set ") + charset.UTF8String;
            return false;
        }
        if (!onlyASCII && normalized.length && ![normalized isEqualToString:@"ISO IR 6"])
            encoding = [DCMCharacterSet encodingForDICOMCharacterSet:charset];
    }
    NSData *bytes = [value dataUsingEncoding:encoding allowLossyConversion:NO];
    if (!bytes)
    {
        if (reason) *reason = std::string("the value is not representable in effective character set ") +
            (usesCharset ? charset.UTF8String : "ASCII (this VR does not use Specific Character Set)");
        return false;
    }
    // Leave room for even-length padding, and for the explicit VR length field.
    const NSUInteger maximum = DcmVR(vr).usesExtendedLengthEncoding() ? UINT32_MAX - 1 : UINT16_MAX - 1;
    if (bytes.length > maximum || (bytes.length && memchr(bytes.bytes, 0, bytes.length)))
    {
        if (reason) *reason = "the encoded value contains NUL or exceeds the DICOM value length";
        return false;
    }
    encoded->assign((const char *)bytes.bytes, bytes.length);
    return true;
}

// The VR an edited element has: its own, or the dictionary's for a new one.
static DcmEVR HorosEditedVR(DcmItem &item, const DcmTagKey &key, bool *existed = nullptr)
{
    DcmElement *element = nullptr;
    item.findAndGetElement(key, element, OFFalse);
    if (existed) *existed = element != nullptr;
    if (element) return element->getVR();
    if ((key.getGroup() & 1) && key.getElement() >= 0x0010 && key.getElement() <= 0x00ff) return EVR_LO;
    return DcmTag(key).getEVR();
}

// Resolve only existing sequence items, then encode for the destination leaf.
// Cloning/replacing that leaf belongs to the dcmdata adapter; no dictionary
// path creation or recursive search for the final tag is used here.
static bool HorosWriteInDataSet(DcmItem &dataset, const HorosTagEdit &edit,
                                bool *existed, std::string *reason)
{
    std::vector<DcmItem *> ancestors;
    DcmItem *item = HorosDICOMEditingResolveItem(dataset, edit.path, ancestors, reason);
    if (!item) return false;
    const DcmTagKey key(edit.group, edit.element);
    const DcmEVR vr = HorosEditedVR(*item, key, existed);
    if (edit.removes)
        return HorosDICOMEditingWriteElement(*item, key, true, "", !edit.path.empty(), reason);
    NSString *charset = nil;
    for (DcmItem *ancestor : ancestors)
        charset = HorosEffectiveCharacterSet(*ancestor, charset);
    std::string encoded;
    if (!HorosEncodeEditValue(edit.value, vr, charset, &encoded, reason)) return false;
    return HorosDICOMEditingWriteElement(*item, key, false, encoded, !edit.path.empty(), reason);
}

// Whether every text value of the dataset, at any depth, is ASCII. A dataset
// that declares no character set reads its text in the one chosen when it is
// absent; with only ASCII text it can declare ISO_IR 192 and every other value
// reads the same.
static bool HorosDataSetTextIsASCII(DcmItem &dataset)
{
    DcmStack stack;
    while (dataset.nextObject(stack, OFTrue).good())
    {
        DcmObject *object = stack.top();
        const DcmEVR vr = object->ident();
        if (vr != EVR_PN && vr != EVR_LO && vr != EVR_LT && vr != EVR_SH && vr != EVR_ST &&
            vr != EVR_UC && vr != EVR_UT)
            continue;
        OFString value;
        if (OFstatic_cast(DcmElement *, object)->getOFStringArray(value).bad()) return false;
        for (size_t i = 0; i < value.length(); i++)
            if ((unsigned char) value[i] >= 0x80) return false;
    }
    return true;
}

// The character set a dataset has to declare before text values are written
// into it: nil when its own encodes them; ISO_IR 192 when it declares none (or
// plain ASCII) and holds only ASCII text; nil and *refused when neither, as a
// file declaring another character set would need all its text re-encoded.
// *reason then says which character set does not take them.
static NSString *HorosCharacterSetToDeclare(DcmItem &dataset, NSArray *values, bool *refused, NSString **reason)
{
    *refused = false;
    NSString *charset = HorosEffectiveCharacterSet(dataset, nil);
    bool fits = true;
    for (NSString *value in values)
    {
        if (![value isKindOfClass:[NSString class]] || value.length == 0) continue;
        NSData *utf8 = [value dataUsingEncoding:NSUTF8StringEncoding];
        std::string encoded;
        if (!utf8 || !HorosEncodeEditValue(std::string((const char *) utf8.bytes, utf8.length), EVR_PN, charset, &encoded, nullptr))
        {
            fits = false;
            break;
        }
    }
    if (fits) return nil;
    NSString *why = [NSString stringWithFormat:NSLocalizedString(@"The new text has characters that cannot be written in the character set of the DICOM files, %@.", nil),
                     charset.length ? charset : @"ISO_IR 6"];
    DcmElement *declared = nullptr;
    if (dataset.findAndGetElement(DCM_SpecificCharacterSet, declared, OFFalse).good() && declared)
    {
        OFString terms;
        declared->getOFStringArray(terms);
        NSString *name = [[NSString alloc] initWithBytes:terms.data() length:terms.size() encoding:NSASCIIStringEncoding];
        name = [name stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (name.length && ![name isEqualToString:@"ISO_IR 6"]) { *refused = true; if (reason) *reason = why; return nil; }
    }
    if (!HorosDataSetTextIsASCII(dataset)) { *refused = true; if (reason) *reason = why; return nil; }
    return @"ISO_IR 192";
}

// Declares the character set the texts of the edits need, where the dataset can
// take another (HorosCharacterSetToDeclare). Edits that write the declaration
// themselves decide it; a dataset that cannot take the texts is left as it is,
// and refuses them one by one.
static void HorosDeclareCharacterSetForEdits(DcmDataset &dataset, const std::vector<HorosTagEdit> &edits)
{
    NSMutableArray *texts = [NSMutableArray array];
    for (const HorosTagEdit &requested : edits)
    {
        const DcmTagKey key(requested.group, requested.element);
        if (requested.path.empty() && key == DCM_SpecificCharacterSet) return;
        if (requested.removes) continue;
        std::vector<DcmItem *> ancestors;
        DcmItem *item = HorosDICOMEditingResolveItem(dataset, requested.path, ancestors, nullptr);
        NSString *text = [NSString stringWithUTF8String:requested.value.c_str()];
        if (item && text && HorosUsesCharacterSet(HorosEditedVR(*item, key))) [texts addObject:text];
    }
    bool refused = false;
    NSString *declared = HorosCharacterSetToDeclare(dataset, texts, &refused, nil);
    if (declared) dataset.putAndInsertString(DCM_SpecificCharacterSet, declared.UTF8String);
}

// The storage class a file says it is of, empty when it says none. The dataset
// may be read up to its SOP Class UID alone.
static std::string HorosStorageClass(DcmFileFormat &file)
{
    OFString storage;
    file.getDataset()->findAndGetOFStringArray(DCM_SOPClassUID, storage, OFFalse);
    if (storage.empty())
    {
        OFString metaStorage;
        file.getMetaInfo()->findAndGetOFStringArray(DCM_MediaStorageSOPClassUID, metaStorage, OFFalse);
        if (metaStorage == UID_MediaStorageDirectoryStorage) storage = metaStorage;
    }
    return std::string(storage.data(), storage.size());
}

// Whether a file is of one of the classes the application keeps (IsiXDICOMFile).
static bool HorosIsKnownStorage(DcmFileFormat &file)
{
    return file.getDataset()->card() && [DCMAbstractSyntaxUID isEditableStorage:[NSString stringWithUTF8String:HorosStorageClass(file).c_str()]];
}

// The transfer syntax a file is to be written in again. Deflated input is parsed
// from Explicit LE backing but retains the source's meta header: its declared
// syntax is used, never a fallback.
static E_TransferSyntax HorosDeclaredSyntax(DcmFileFormat &file)
{
    OFString syntaxUID;
    file.getMetaInfo()->findAndGetOFStringArray(DCM_TransferSyntaxUID, syntaxUID, OFFalse);
    return syntaxUID.empty() ? file.getDataset()->getOriginalXfer() : DcmXfer(syntaxUID.c_str()).getXfer();
}

// Whether every element of the dataset, at any depth, is written again as it was
// read. DCMTK writes an element whose explicit VR it does not know with another
// one, UN, which says less of the value than the file did.
static bool HorosKeepsEveryElement(DcmDataset &dataset)
{
    // Implicit VR names none, and is written again without one.
    if (!DcmXfer(dataset.getOriginalXfer()).isExplicitVR()) return true;
    DcmStack stack;
    while (dataset.nextObject(stack, OFTrue).good())
    {
        const DcmEVR vr = stack.top()->getVR();
        if (vr == EVR_UNKNOWN || vr == EVR_UNKNOWN2B || vr == EVR_invalid) return false;
    }
    return true;
}

// Why no edit can be written into a file, which has been read whole; nil when
// edits can be. Its transfer syntax has to be one that is written. A class the
// application does not know, as a vendor's private one, says nothing against its
// files: what is written is the dataset that was read, and those that are written
// again without loss take edits too.
static NSString *HorosStorageRefusal(DcmFileFormat &file, NSString *path)
{
    DcmDataset &dataset = *file.getDataset();
    const std::string storage = HorosStorageClass(file);
    const bool known = HorosIsKnownStorage(file);
    if (known || (dataset.card() && !storage.empty()))
    {
        const E_TransferSyntax syntax = HorosDeclaredSyntax(file);
        if (syntax == EXS_Unknown || !file.canWriteXfer(syntax))
            return [NSString stringWithFormat:NSLocalizedString(@"%@: the original transfer syntax cannot be preserved; no edits were saved.", nil), path.lastPathComponent];
        if (known || HorosKeepsEveryElement(dataset)) return nil;
    }
    return [NSString stringWithFormat:NSLocalizedString(@"%@: invalid or unsupported media storage (%s); no edits were saved.", nil), path.lastPathComponent, storage.c_str()];
}

@implementation IsiXDCMTKTagEditor

+ (NSDictionary<NSString *, NSString *> *)refusalsOfFiles:(NSArray<NSString *> *)dicomFiles
{
    NSMutableDictionary<NSString *, NSString *> *refusals = [NSMutableDictionary dictionary];
    for (NSString *f in dicomFiles) @autoreleasepool
    {
        NSError *thrown = nil;
        BOOL completed = IsiXDCMTKGuard(&thrown, "XML tag editing", [&]() -> NSError * {
            // Read as the edit reads it, so that a file cut short is known too;
            // large values, the pixels, stay on the disk.
            HorosDCMTKSeekableInput input;
            OFCondition loaded = input.load(f.fileSystemRepresentation, NSTemporaryDirectory().fileSystemRepresentation);
            NSString *refusal = loaded.good() ? HorosStorageRefusal(input.fileFormat(), f)
                : [NSString stringWithFormat:NSLocalizedString(@"%@: the file could not be read (%s); no edits were saved.", nil), f.lastPathComponent, loaded.text()];
            if (refusal) refusals[f] = refusal;
            return nil;
        });
        if (!completed)
        {
            NSString *what = thrown.userInfo[IsiXDCMTKConditionTextKey] ?: thrown.localizedDescription;
            refusals[f] = [NSString stringWithFormat:NSLocalizedString(@"%@: the file could not be read (%s); no edits were saved.", nil), f.lastPathComponent, what.UTF8String];
        }
    }
    return refusals;
}

+ (BOOL)modifyFiles:(NSArray *)dicomFiles withEntries:(NSArray *)tagAndValues reasons:(NSArray **)reasons
{
    return [self modifyFiles:dicomFiles withEntries:tagAndValues declaresCharacterSet:NO reasons:reasons];
}

+ (BOOL)modifyFiles:(NSArray *)dicomFiles withEntries:(NSArray *)tagAndValues declaresCharacterSet:(BOOL)declares
            reasons:(NSArray **)reasons
{
    BOOL modifySuccess = YES;
    NSUInteger savedEdits = 0, savedFiles = 0;
    NSMutableArray *refusals = reasons ? [NSMutableArray array] : nil;

    // Bound parser/charset/staging temporaries to one file even when a caller
    // applies many files or calls repeatedly in the same pool. The outer array
    // retains diagnostics until the caller reads them.
    for (NSString *f in dicomFiles) @autoreleasepool
    {
        NSError *thrown = nil;
        BOOL completed = IsiXDCMTKGuard(&thrown, "XML tag editing", [&]() -> NSError * {
            // The owner keeps deferred values (including deflated backing) alive
            // until saveFile has finished and closed the staged output.
            HorosDCMTKSeekableInput input;
            OFCondition loaded = input.load(f.fileSystemRepresentation, NSTemporaryDirectory().fileSystemRepresentation);
            if (loaded.bad())
            {
                [refusals addObject:[NSString stringWithFormat:NSLocalizedString(@"%@: the file could not be read (%s); no edits were saved.", nil), f.lastPathComponent, loaded.text()]];
                modifySuccess = NO;
                return nil;
            }
            DcmFileFormat &file = input.fileFormat();
            DcmDataset &dataset = *file.getDataset();
            const bool hasMeta = file.getMetaInfo()->card() != 0;
            if (NSString *refusal = HorosStorageRefusal(file, f))
            {
                [refusals addObject:refusal];
                modifySuccess = NO;
                return nil;
            }
            const E_TransferSyntax syntax = HorosDeclaredSyntax(file);

            NSUInteger rejected = 0;
            NSMutableArray *fileRefusals = [NSMutableArray array];
            std::vector<HorosTagEdit> edits = HorosTagEditsFromEntries(tagAndValues, &rejected, fileRefusals);
            NSUInteger changed = 0;
            bool changedClass = false, changedInstance = false;
            if (declares) HorosDeclareCharacterSetForEdits(dataset, edits);
            for (const HorosTagEdit &edit : edits)
            {
                std::string reason;
                bool existed = false;
                bool applied = HorosWriteInDataSet(dataset, edit, &existed, &reason);
                if (!applied)
                    [fileRefusals addObject:[NSString stringWithFormat:@"%@: %s", HorosTagEditAddress(edit), reason.c_str()]];
                else if (!edit.removes || existed || !edit.path.empty())
                {
                    ++changed;
                    if (edit.path.empty())
                    {
                        const DcmTagKey key(edit.group, edit.element);
                        changedClass |= key == DCM_SOPClassUID;
                        changedInstance |= key == DCM_SOPInstanceUID;
                    }
                }
            }
            if (rejected || fileRefusals.count) modifySuccess = NO;
            for (NSString *refusal in fileRefusals)
                [refusals addObject:[NSString stringWithFormat:@"%@: %@", f.lastPathComponent, refusal]];

            // Refusals alone must not normalize or rewrite an otherwise untouched file.
            if (!changed) return nil;
            std::string identityReason;
            if ((changedClass && !HorosDICOMEditingSynchronizeUID(file, DCM_SOPClassUID, &identityReason)) ||
                (changedInstance && !HorosDICOMEditingSynchronizeUID(file, DCM_SOPInstanceUID, &identityReason)) ||
                !file.canWriteXfer(syntax))
            {
                [refusals addObject:[NSString stringWithFormat:NSLocalizedString(@"%@: identity or original transfer syntax could not be preserved (%s); no edits were saved.", nil), f.lastPathComponent, identityReason.c_str()]];
                modifySuccess = NO;
                return nil;
            }
            __block OFCondition written = EC_Normal;
            BOOL published = HorosWriteFileAtomically(f, ^BOOL(NSString *prepared) {
                // saveFile propagates write and fclose errors. Do not choose a
                // pixel representation, decode/re-encode, or load all data eagerly.
                written = file.saveFile(prepared.fileSystemRepresentation, syntax,
                    EET_UndefinedLength, EGL_recalcGL, EPD_noChange, 0, 0,
                    hasMeta ? EWM_dontUpdateMeta : EWM_dataset);
                return written.good();
            });
            if (!published)
            {
                [refusals addObject:[NSString stringWithFormat:NSLocalizedString(@"%@: writing or publishing failed (%s); the original file is unchanged and no edits were saved.", nil), f.lastPathComponent, written.text()]];
                modifySuccess = NO;
            }
            else
            {
                savedEdits += changed;
                ++savedFiles;
            }
            return nil;
        });
        if (!completed)
        {
            NSString *what = thrown.userInfo[IsiXDCMTKConditionTextKey] ?: thrown.localizedDescription;
            [refusals addObject:[NSString stringWithFormat:NSLocalizedString(@"%@: writing or publishing failed (%s); the original file is unchanged and no edits were saved.", nil), f.lastPathComponent, what.UTF8String]];
            modifySuccess = NO;
        }
    }
    if (reasons)
    {
        if (!modifySuccess)
            [refusals insertObject:[NSString stringWithFormat:NSLocalizedString(@"Saved %lu edits in %lu files. Refused fields retain their original values; files that could not be written retain their original bytes.", nil), (unsigned long)savedEdits, (unsigned long)savedFiles] atIndex:0];
        *reasons = refusals;
    }
    return modifySuccess;
}

+ (NSString *)characterSetToDeclareForValues:(NSArray *)values inFileAtPath:(NSString *)path refused:(BOOL *)refused
{
    return [self characterSetToDeclareForValues:values inFileAtPath:path refused:refused reason:NULL];
}

+ (NSString *)characterSetToDeclareForValues:(NSArray *)values inFileAtPath:(NSString *)path refused:(BOOL *)refused
                                      reason:(NSString **)reason
{
    if (refused) *refused = NO;
    if (reason) *reason = nil;
    NSString *declared = nil, *why = nil;
    BOOL read = IsiXDCMTKGuard(NULL, "HorosCharacterSetToDeclare", [&]() -> NSError * {
        DcmFileFormat file;
        if (file.loadFileUntilTag(path.fileSystemRepresentation, EXS_Unknown, EGL_noChange, DCM_MaxReadLength,
                                  ERM_autoDetect, DCM_PixelData).bad())
        {
            if (refused) *refused = YES;
            return nil;
        }
        bool refusal = false;
        declared = HorosCharacterSetToDeclare(*file.getDataset(), values, &refusal, &why);
        if (refused) *refused = refusal;
        return nil;
    });
    // A file DCMTK throws on cannot take the values either.
    if (!read)
    {
        if (refused) *refused = YES;
        return nil;
    }
    if (reason) *reason = why;
    return declared;
}

+ (BOOL)replaceStringValues:(NSDictionary<NSNumber *, NSString *> *)values inFileAtPath:(NSString *)path
                      error:(NSError **)error
{
    return IsiXDCMTKGuard(error, "DcmFileFormat::saveFile", [&]() -> NSError * {
        const char *fileSystemPath = path.length ? path.fileSystemRepresentation : NULL;
        if (!fileSystemPath) return IsiXDCMTKFailure(@"The file has no usable path");
        DcmFileFormat file;
        OFCondition condition = file.loadFile(fileSystemPath);
        if (condition.bad()) return IsiXDCMTKErrorFromCondition(condition);
        file.loadAllDataIntoMemory();
        DcmDataset *dataset = file.getDataset();
        for (NSNumber *tag in values) {
            const uint32_t key = tag.unsignedIntValue;
            dataset->putAndInsertString(DcmTagKey((Uint16)(key >> 16), (Uint16)(key & 0xffff)),
                                        values[tag].UTF8String);
        }
        condition = file.saveFile(fileSystemPath);
        return condition.good() ? nil : IsiXDCMTKErrorFromCondition(condition);
    });
}

@end
