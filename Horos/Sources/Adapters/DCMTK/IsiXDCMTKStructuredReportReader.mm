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

#import "IsiXDCMTKStructuredReportReader.h"
#include "IsiXDCMTKInternal.hpp"
#include <dcmtk/dcmdata/dcfilefo.h>
#include "HorosStructuredReportBridge.hpp"
#include "HorosDCMTKCompatibility.h"
#include "HorosAtomicFileWriter.h"
#include <dcmtk/dcmdata/dcdeftag.h>
#include <cstring>
#include <memory>

// Loads the file and reads it as a report; the document is nil when either
// step fails, with the condition DCMTK gave.
static NSError *IsiXDCMTKReadReport(NSString *path, DcmFileFormat &file, std::unique_ptr<HorosSRDocument> &document)
{
    const char *fileSystemPath = path.length ? path.fileSystemRepresentation : NULL;
    if (!fileSystemPath) return IsiXDCMTKFailure(@"The structured report has no usable path");
    OFCondition status = file.loadFile(fileSystemPath);
    if (status.bad()) return IsiXDCMTKErrorFromCondition(status);
    std::unique_ptr<HorosSRDocument> read(new HorosSRDocument());
    status = read->read(*file.getDataset());
    if (status.bad()) return IsiXDCMTKErrorFromCondition(status);
    document = std::move(read);
    return nil;
}

@implementation IsiXDCMTKStructuredReportReader

+ (BOOL)canReadReportAtPath:(NSString *)path error:(NSError **)error
{
    return IsiXDCMTKGuard(error, "HorosSRDocument::read", [&]() -> NSError * {
        DcmFileFormat file;
        std::unique_ptr<HorosSRDocument> document;
        return IsiXDCMTKReadReport(path, file, document);
    });
}

+ (NSString *)titleMeaningOfReportAtPath:(NSString *)path error:(NSError **)error
{
    NSString *meaning = nil;
    BOOL read = IsiXDCMTKGuard(error, "HorosSRDocument::read", [&]() -> NSError * {
        DcmFileFormat file;
        std::unique_ptr<HorosSRDocument> document;
        if (NSError *failure = IsiXDCMTKReadReport(path, file, document)) return failure;
        OFString codeMeaning = document->getTree().getCurrentContentItem().getConceptName().getCodeMeaning();
        meaning = [NSString stringWithUTF8String:codeMeaning.c_str()];
        return nil;
    });
    return read ? meaning : nil;
}

+ (NSArray<NSString *> *)titleCodeOfReportAtPath:(NSString *)path error:(NSError **)error
{
    NSArray<NSString *> *code = nil;
    BOOL read = IsiXDCMTKGuard(error, "HorosSRDocument::read", [&]() -> NSError * {
        DcmFileFormat file;
        std::unique_ptr<HorosSRDocument> document;
        if (NSError *failure = IsiXDCMTKReadReport(path, file, document)) return failure;
        DSRCodedEntryValue title = document->getTree().getCurrentContentItem().getConceptName();
        code = @[[NSString stringWithUTF8String:title.getCodeValue().c_str()] ?: @"",
                 [NSString stringWithUTF8String:title.getCodingSchemeDesignator().c_str()] ?: @"",
                 [NSString stringWithUTF8String:title.getCodeMeaning().c_str()] ?: @""];
        return nil;
    });
    return read ? code : nil;
}

+ (NSArray<NSString *> *)referencedImageInstancesOfReportAtPath:(NSString *)path
{
    NSMutableArray<NSString *> *references = [NSMutableArray array];
    [self enumerateImageReferencesOfReportAtPath:path usingBlock:^(NSString *uid, NSArray<NSNumber *> *frames) {
        [references addObject:uid];
    }];
    return references;
}

+ (void)enumerateImageReferencesOfReportAtPath:(NSString *)path
                                   usingBlock:(void (NS_NOESCAPE ^)(NSString *, NSArray<NSNumber *> *))visit
{
    IsiXDCMTKGuard(NULL, "HorosSRDocument::read", [&]() -> NSError * {
        DcmFileFormat file;
        std::unique_ptr<HorosSRDocument> document;
        if (NSError *failure = IsiXDCMTKReadReport(path, file, document)) return failure;
        HorosSRTree tree = document->getTree();
        do {
            OFString instance = tree.currentImageSOPInstanceUID();
            if (instance.empty()) continue;
            NSString *uid = [NSString stringWithUTF8String:instance.c_str()];
            OFVector<Sint32> numbers;
            if (!uid || tree.getCurrentContentItem().getImageReference().getFrameList().getItems(numbers).bad()) continue;
            NSMutableArray<NSNumber *> *frames = [NSMutableArray arrayWithCapacity:numbers.size()];
            for (Sint32 number : numbers) [frames addObject:@(number)];
            visit(uid, frames);
        } while (tree.iterate());
        return nil;
    });
}

@end

namespace {

DSRTypes::E_DocumentType IsiXDCMTKDocumentType(IsiXDCMTKReportType type)
{
    switch (type) {
        case IsiXDCMTKReportTypeComprehensive: return DSRTypes::DT_ComprehensiveSR;
        case IsiXDCMTKReportTypeKeyObjectSelection: return DSRTypes::DT_KeyObjectSelectionDocument;
        default: return DSRTypes::DT_BasicTextSR;
    }
}

DSRCodedEntryValue IsiXDCMTKCodedEntry(NSString *code, NSString *scheme, NSString *meaning)
{
    return DSRCodedEntryValue(code.UTF8String ?: "", scheme.UTF8String ?: "", meaning.UTF8String ?: "");
}

NSData *IsiXDCMTKCStringData(const char *value)
{
    return value ? [NSData dataWithBytes:value length:strlen(value)] : [NSData data];
}

// What the report's guarded calls do when DCMTK throws: nothing.
template <typename Body>
void IsiXDCMTKReportCall(const char *operation, Body &&body)
{
    IsiXDCMTKGuard(NULL, operation, [&]() -> NSError * { body(); return nil; });
}

} // namespace

@implementation IsiXDCMTKStructuredReport
{
    std::unique_ptr<HorosSRDocument> _document;
    std::unique_ptr<DcmFileFormat> _prepared;
    NSString *_versionDate, *_versionTime, *_versionTimezoneOffset;
}

- (instancetype)init
{
    if ((self = [super init])) {
        try { _document.reset(new HorosSRDocument()); }
        catch (...) { return nil; }
    }
    return self;
}

- (BOOL)readFileAtPath:(NSString *)path loaded:(BOOL *)loaded encapsulatedDocument:(NSData **)encapsulatedDocument
{
    BOOL read = NO;
    if (loaded) *loaded = NO;
    IsiXDCMTKReportCall("HorosSRDocument::read", [&]() {
        DcmFileFormat file;
        OFCondition status = file.loadFile(path.UTF8String);
        if (loaded) *loaded = status.good();
        if (status.good()) status = _document->read(*file.getDataset());
        read = status.good();
        const Uint8 *buffer = NULL;
        unsigned long length = 0;
        if (encapsulatedDocument &&
            file.getDataset()->findAndGetUint8Array(DCM_EncapsulatedDocument, buffer, &length, OFFalse).good())
            *encapsulatedDocument = buffer ? [NSData dataWithBytes:buffer length:length] : [NSData data];
    });
    return read;
}

+ (NSData *)archivedDataOfFileAtPath:(NSString *)path
{
    NSData *archive = nil;
    IsiXDCMTKReportCall("DcmFileFormat::loadFile", [&]() {
        DcmFileFormat file;
        if (file.loadFile(path.UTF8String) != EC_Normal) return;
        const Uint8 *buffer = NULL;
        unsigned long length = 0;
        if (file.getDataset()->findAndGetUint8Array(DCM_EncapsulatedDocument, buffer, &length, OFFalse).good())
            archive = [NSData dataWithBytes:buffer length:(unsigned)length];
        else if (file.getDataset()->findAndGetUint8Array(DCM_OsirixROI, buffer, &length, OFFalse).good())
            archive = [NSData dataWithBytes:buffer length:(unsigned)length];
    });
    return archive;
}

- (void)createNewDocument:(IsiXDCMTKReportType)type
{
    IsiXDCMTKReportCall("HorosSRDocument::createNewDocument", [&]() {
        _document->createNewDocument(IsiXDCMTKDocumentType(type));
    });
}

- (void)clearTree
{
    IsiXDCMTKReportCall("HorosSRTree::clear", [&]() { _document->getTree().clear(); });
}

- (void)addRootContainerWithCode:(NSString *)code scheme:(NSString *)scheme meaning:(NSString *)meaning
{
    IsiXDCMTKReportCall("HorosSRTree::addContentItem", [&]() {
        _document->getTree().addContentItem(DSRTypes::RT_isRoot, DSRTypes::VT_Container);
        _document->getTree().getCurrentContentItem().setConceptName(IsiXDCMTKCodedEntry(code, scheme, meaning));
    });
}

- (void)addTextWithCode:(NSString *)code scheme:(NSString *)scheme meaning:(NSString *)meaning value:(NSString *)value
{
    if (!value.length) return;
    IsiXDCMTKReportCall("HorosSRTree::addContentItem", [&]() {
        HorosSRTree tree = _document->getTree();
        if (!tree.addContentItem(DSRTypes::RT_contains, DSRTypes::VT_Text, DSRTypes::AM_belowCurrent)) return;
        tree.getCurrentContentItem().setConceptName(IsiXDCMTKCodedEntry(code, scheme, meaning));
        tree.getCurrentContentItem().setStringValue(value.UTF8String ?: "");
        // A following IMAGE belongs to the same container as the TEXT.
        tree.goUp();
    });
}

- (void)addImageReferenceWithCode:(NSString *)code scheme:(NSString *)scheme meaning:(NSString *)meaning
                         SOPClass:(NSString *)sopClass instance:(NSString *)instance frames:(NSString *)frames
{
    IsiXDCMTKReportCall("HorosSRTree::addContentItem", [&]() {
        if (!_document->getTree().addContentItem(DSRTypes::RT_contains, DSRTypes::VT_Image, DSRTypes::AM_belowCurrent)) return;
        _document->getTree().getCurrentContentItem().setConceptName(IsiXDCMTKCodedEntry(code, scheme, meaning));
        HorosSRImageReference reference(OFString(sopClass.UTF8String ?: ""), OFString(instance.UTF8String ?: ""));
        reference.getFrameList().putString(frames.UTF8String);
        _document->getTree().getCurrentContentItem().setImageReference(reference);
        _document->getTree().goUp(); // go up to the root element
    });
}

- (BOOL)setRootTemplateIdentifier:(NSString *)identifier mappingResource:(NSString *)mappingResource
{
    BOOL set = NO;
    IsiXDCMTKReportCall("HorosSRItem::setTemplateIdentification", [&]() {
        OFCondition status = _document->getTree().getCurrentContentItem().setTemplateIdentification(
            identifier.UTF8String ?: "", mappingResource.UTF8String ?: "");
        set = status.good();
    });
    return set;
}

- (BOOL)addSelectedImageWithSOPClass:(NSString *)sopClass instance:(NSString *)instance frames:(NSString *)frames
{
    BOOL added = NO;
    IsiXDCMTKReportCall("HorosSRTree::addContentItem", [&]() {
        HorosSRImageReference reference(OFString(sopClass.UTF8String ?: ""), OFString(instance.UTF8String ?: ""));
        if (frames.length && reference.getFrameList().putString(frames.UTF8String).bad()) return;
        // Checked before the item is added: an IMAGE item left without its
        // reference would make the whole document invalid.
        if (!reference.isValidImage()) return;
        HorosSRTree tree = _document->getTree();
        if (!tree.addContentItem(DSRTypes::RT_contains, DSRTypes::VT_Image, DSRTypes::AM_belowCurrent)) return;
        added = tree.getCurrentContentItem().setImageReference(reference).good();
        tree.goUp(); // back to the root, which the next image is added below
    });
    return added;
}

- (BOOL)addEvidenceInStudy:(NSString *)study series:(NSString *)series SOPClass:(NSString *)sopClass
                  instance:(NSString *)instance error:(NSError **)error
{
    return IsiXDCMTKGuard(error, "DSRSOPInstanceReferenceList::addItem", [&]() -> NSError * {
        const OFString studyUID(study.UTF8String ?: ""), seriesUID(series.UTF8String ?: "");
        const OFString classUID(sopClass.UTF8String ?: ""), instanceUID(instance.UTF8String ?: "");
        if (studyUID.empty() || seriesUID.empty() || classUID.empty() || instanceUID.empty())
            return IsiXDCMTKErrorFromCondition(EC_IllegalParameter);
        DSRSOPInstanceReferenceList &evidence = _document->getCurrentRequestedProcedureEvidence();
        OFCondition status = evidence.addItem(studyUID, seriesUID, classUID, instanceUID);
        if (status.bad())
            status = evidence.addItem(studyUID, seriesUID, classUID, instanceUID, OFFalse);
        return IsiXDCMTKErrorFromCondition(status);
    });
}

- (BOOL)readStudyOfFileAtPath:(NSString *)path error:(NSError **)error
{
    return IsiXDCMTKGuard(error, "HorosSRDocument::readStudyData", [&]() -> NSError * {
        const char *fileSystemPath = path.length ? path.fileSystemRepresentation : NULL;
        if (!fileSystemPath) return IsiXDCMTKFailure(@"The image has no usable path");
        DcmFileFormat file;
        OFCondition status = file.loadFile(fileSystemPath);
        if (status.bad()) return IsiXDCMTKErrorFromCondition(status);
        DcmDataset *dataset = file.getDataset();
        status = _document->readStudyData(*dataset);
        if (status.bad()) return IsiXDCMTKErrorFromCondition(status);
        OFString characterSet;
        if (dataset->findAndGetOFStringArray(DCM_SpecificCharacterSet, characterSet).good() && !characterSet.empty())
            _document->setSpecificCharacterSet(characterSet);
        return nil;
    });
}

- (NSString *)currentConceptMeaning
{
    NSString *meaning = nil;
    IsiXDCMTKReportCall("HorosSRItem::getConceptName", [&]() {
        OFString value = _document->getTree().getCurrentContentItem().getConceptName().getCodeMeaning();
        meaning = [NSString stringWithUTF8String:value.c_str()];
    });
    return meaning;
}

- (NSData *)referencedInstanceOfItemWithCode:(NSString *)code scheme:(NSString *)scheme meaning:(NSString *)meaning
{
    NSData *instance = nil;
    IsiXDCMTKReportCall("HorosSRTree::gotoNamedNode", [&]() {
        if (_document->getTree().gotoNamedNode(IsiXDCMTKCodedEntry(code, scheme, meaning), OFTrue, OFTrue) > 0) {
            HorosSRImageReference reference = _document->getTree().getCurrentContentItem().getImageReference();
            instance = IsiXDCMTKCStringData(reference.getSOPInstanceUID().c_str());
        }
    });
    return instance;
}

- (NSData *)valueOfField:(IsiXDCMTKReportField)field
{
    NSData *value = [NSData data];
    IsiXDCMTKReportCall("HorosSRDocument::get", [&]() {
        HorosSRDocument &document = *_document;
        const char *text = NULL;
        switch (field) {
            case IsiXDCMTKReportFieldAccessionNumber: text = document.getAccessionNumber(); break;
            case IsiXDCMTKReportFieldContentDate: text = document.getContentDate(); break;
            case IsiXDCMTKReportFieldInstanceNumber: text = document.getInstanceNumber(); break;
            case IsiXDCMTKReportFieldManufacturer: text = document.getManufacturer(); break;
            case IsiXDCMTKReportFieldPatientID: text = document.getPatientID(); break;
            case IsiXDCMTKReportFieldPatientBirthDate: text = document.getPatientsBirthDate(); break;
            case IsiXDCMTKReportFieldPatientName: text = document.getPatientsName(); break;
            case IsiXDCMTKReportFieldSeriesDescription: text = document.getSeriesDescription(); break;
            case IsiXDCMTKReportFieldSeriesInstanceUID: text = document.getSeriesInstanceUID(); break;
            case IsiXDCMTKReportFieldSeriesNumber: text = document.getSeriesNumber(); break;
            case IsiXDCMTKReportFieldSOPClassUID: text = document.getSOPClassUID(); break;
            case IsiXDCMTKReportFieldSOPInstanceUID: text = document.getSOPInstanceUID(); break;
            case IsiXDCMTKReportFieldSpecificCharacterSet: text = document.getSpecificCharacterSet(); break;
            case IsiXDCMTKReportFieldStudyInstanceUID: text = document.getStudyInstanceUID(); break;
            default: break;
        }
        value = IsiXDCMTKCStringData(text);
    });
    return value;
}

- (BOOL)setValue:(const char *)value ofField:(IsiXDCMTKReportField)field
{
    return [self setValue:value ofField:field check:OFTrue];
}

- (BOOL)setUncheckedValue:(const char *)value ofField:(IsiXDCMTKReportField)field
{
    return [self setValue:value ofField:field check:OFFalse];
}

- (BOOL)setValue:(const char *)value ofField:(IsiXDCMTKReportField)field check:(OFBool)check
{
    BOOL set = NO;
    IsiXDCMTKReportCall("HorosSRDocument::set", [&]() {
        HorosSRDocument &document = *_document;
        const OFString text(value ?: "");
        const char *name = "read-only field";
        OFCondition status = EC_IllegalCall;
        switch (field) {
            case IsiXDCMTKReportFieldAccessionNumber: name = "AccessionNumber"; status = document.setAccessionNumber(text, check); break;
            case IsiXDCMTKReportFieldContentDate: name = "ContentDate"; status = document.setContentDate(text); break;
            case IsiXDCMTKReportFieldContentTime: name = "ContentTime"; status = document.setContentTime(text); break;
            case IsiXDCMTKReportFieldInstanceNumber: name = "InstanceNumber"; status = document.setInstanceNumber(text); break;
            case IsiXDCMTKReportFieldManufacturer: name = "Manufacturer"; status = document.setManufacturer(text); break;
            case IsiXDCMTKReportFieldPatientID: name = "PatientID"; status = document.setPatientID(text, check); break;
            case IsiXDCMTKReportFieldPatientBirthDate: name = "PatientBirthDate"; status = document.setPatientsBirthDate(text); break;
            case IsiXDCMTKReportFieldPatientName: name = "PatientName"; status = document.setPatientsName(text, check); break;
            case IsiXDCMTKReportFieldPatientSex: name = "PatientSex"; status = document.setPatientsSex(text); break;
            case IsiXDCMTKReportFieldReferringPhysicianName: name = "ReferringPhysicianName"; status = document.setReferringPhysiciansName(text, check); break;
            case IsiXDCMTKReportFieldSeriesDescription: name = "SeriesDescription"; status = document.setSeriesDescription(text); break;
            case IsiXDCMTKReportFieldSeriesNumber: name = "SeriesNumber"; status = document.setSeriesNumber(text); break;
            case IsiXDCMTKReportFieldSpecificCharacterSet: name = "SpecificCharacterSet"; status = document.setSpecificCharacterSet(text, check); break;
            case IsiXDCMTKReportFieldStudyDescription: name = "StudyDescription"; status = document.setStudyDescription(text, check); break;
            case IsiXDCMTKReportFieldStudyID: name = "StudyID"; status = document.setStudyID(text, check); break;
            default: break;
        }
        set = status.good();
        // The value is the patient's: the log has the field and the reason.
        if (!set) NSLog(@"***** DICOM SR: DCMTK refused the value of %s: %s", name, status.text());
    });
    return set;
}

- (BOOL)createNewSeriesInStudy:(NSString *)studyInstanceUID error:(NSError **)error
{
    return IsiXDCMTKGuard(error, "HorosSRDocument::createNewSeriesInStudy", [&]() -> NSError * {
        OFCondition result = _document->createNewSeriesInStudy(studyInstanceUID.UTF8String ?: "");
        return IsiXDCMTKErrorFromCondition(result);
    });
}

- (BOOL)reviseInstance:(NSError **)error
{
    return IsiXDCMTKGuard(error, "HorosSRDocument::reviseInstance", [&]() -> NSError * {
        return IsiXDCMTKErrorFromCondition(_document->reviseInstance());
    });
}

- (void)setVersionDate:(NSString *)date time:(NSString *)time timezoneOffset:(NSString *)timezoneOffset
{
    _versionDate = [date copy];
    _versionTime = [time copy];
    _versionTimezoneOffset = [timezoneOffset copy];
}

- (BOOL)prepareFileWithEncapsulatedDocument:(NSData *)encapsulatedDocument seriesInstanceUID:(NSString *)seriesInstanceUID
                                      error:(NSError **)error
{
    _prepared.reset();
    return IsiXDCMTKGuard(error, "HorosSRDocument::write", [&]() -> NSError * {
        std::unique_ptr<DcmFileFormat> file(new DcmFileFormat());
        DcmDataset *dataset = file->getDataset();
        OFCondition status = EC_Normal;
        // The data the report carries, archived ROIs or the report file.
        if (encapsulatedDocument) {
            const Uint8 *buffer = (const Uint8 *)encapsulatedDocument.bytes;
            if (buffer)
                status = dataset->putAndInsertUint8Array(DCM_EncapsulatedDocument, buffer,
                                                         encapsulatedDocument.length, OFTrue);
        }
        _document->getCodingSchemeIdentification().addPrivateDcmtkCodingScheme();
        if (status.bad()) return IsiXDCMTKErrorFromCondition(status);
        status = _document->write(*dataset);
        if (status.bad()) return IsiXDCMTKErrorFromCondition(status);
        if (_versionDate) {
            status = dataset->putAndInsertString(DCM_InstanceCreationDate, _versionDate.UTF8String, OFTrue);
            if (status.good())
                status = dataset->putAndInsertString(DCM_InstanceCreationTime, _versionTime.UTF8String, OFTrue);
            if (status.good())
                status = dataset->putAndInsertString(DCM_TimezoneOffsetFromUTC, _versionTimezoneOffset.UTF8String, OFTrue);
            if (status.bad()) return IsiXDCMTKErrorFromCondition(status);
        }
        if (seriesInstanceUID)
            status = dataset->putAndInsertString(DCM_SeriesInstanceUID, seriesInstanceUID.UTF8String, OFTrue);
        if (status.bad()) return IsiXDCMTKErrorFromCondition(status);
        _prepared = std::move(file);
        return nil;
    });
}

- (BOOL)writePreparedFileAtomicallyToPath:(NSString *)path
{
    if (!_prepared) return NO;
    DcmFileFormat *prepared = _prepared.get();
    return HorosWriteFileAtomically(path, ^BOOL(NSString *temporary) {
        NSError *failure = nil;
        BOOL saved = IsiXDCMTKGuard(&failure, "DcmFileFormat::saveFile", [&]() -> NSError * {
            const char *fileSystemPath = IsiXDCMTKFileSystemPath(temporary);
            if (!fileSystemPath) return IsiXDCMTKFailure(@"The structured report has no usable path");
            return IsiXDCMTKErrorFromCondition(prepared->saveFile(fileSystemPath, EXS_LittleEndianExplicit));
        });
        if (!saved)
            NSLog(@"Failed to serialize DICOM SR: %@", failure.userInfo[IsiXDCMTKConditionTextKey] ?: failure.localizedDescription);
        return saved;
    });
}

@end
