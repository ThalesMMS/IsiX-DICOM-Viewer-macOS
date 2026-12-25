// Compiled under manual retain and release, in the application and in the
// Decompress service.

#import "HorosDCMTKObject.h"
#import "IsiXDCMTKFile.h"
#import "IsiXDCMTKInternal.hpp"
#import "HorosDICOMServices.h"

#include <dcmtk/dcmdata/dcfilefo.h>
#include <dcmtk/dcmdata/dcmetinf.h>
#include <dcmtk/dcmdata/dcdatset.h>
#include <dcmtk/dcmdata/dcdeftag.h>
#include <dcmtk/dcmdata/dcpixel.h>
#include <dcmtk/dcmdata/dcpixseq.h>
#include <dcmtk/dcmdata/dcpxitem.h>
#include <dcmtk/dcmdata/dcsequen.h>
#include <dcmtk/dcmdata/dcxfer.h>
#include <dcmtk/dcmdata/dcistrmb.h>
#include <memory>
#include <mutex>
#include "HorosJPEGColourModel.h"

#if __has_feature(objc_arc)
#error "HorosDCMTKObject.mm is compiled under manual retain and release"
#endif

typedef std::shared_ptr<DcmFileFormat> HorosDCMTKFile;

// ---- Values ---------------------------------------------------------------------
//
// Each VR becomes what DCMAttribute -valuesForVR:length:data: made of it, so the
// callers' isKindOfClass: checks and conversions keep working: text as strings
// (trimmed as a whole, then split at backslashes), DA/TM/DT as DCMCalendarDate,
// binary numbers as NSNumber and everything else as the raw bytes.

static NSString *HorosLatin1Text(const OFString &raw)
{
    NSString *text = [[[NSString alloc] initWithBytes: raw.c_str() length: raw.length()
                                             encoding: NSISOLatin1StringEncoding] autorelease];
    text = [text stringByTrimmingCharactersInSet: [NSCharacterSet controlCharacterSet]];
    return [text stringByTrimmingCharactersInSet: [NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

// Text in ASCII, with no escape, reads the same under every character set but
// JIS X 0201 (ISO_IR 13), where 5C and 7E are the yen sign and the overline.
// It needs no converter: each one opens an iconv descriptor, and opening and
// closing them take a global lock that the viewer's loading threads queue on.
static BOOL HorosIsPlainASCII(const OFString &raw, NSString *characterSet)
{
    for (size_t i = 0; i < raw.length(); i++)
    {
        const unsigned char c = (unsigned char) raw[i];
        if (c >= 0x80 || c == 0x1B)
            return NO;
    }
    for (NSString *term in [characterSet componentsSeparatedByString: @"\\"])
    {
        NSString *trimmed = [term stringByTrimmingCharactersInSet: [NSCharacterSet whitespaceCharacterSet]];
        if ([trimmed isEqualToString: @"ISO_IR 13"] || [trimmed isEqualToString: @"ISO 2022 IR 13"])
            return NO;
    }
    return YES;
}

// `vr` is the one the attribute is given, which is not always the element's:
// DCMTK has types of its own (US or SS, OB or OW), and writes them as others.
// It is asked for every element of every file read, so by number, not by name.
static NSMutableArray *HorosValues(DcmElement *element, DcmEVR vr, DCMCharacterSet *characterSet)
{
    NSMutableArray *values = [NSMutableArray array];
    const Uint32 length = element->getLength();
    if (length == 0)
        return values;
    const unsigned long count = element->getVM();

    switch (vr)
    {
    // Text under the Specific Character Set.
    case EVR_LO: case EVR_LT: case EVR_PN: case EVR_SH: case EVR_ST: case EVR_UT:
    {
        OFString raw;
        if (element->getOFStringArray(raw, OFFalse).bad())
            break;
        // DCMTK converts under the declared character set; a term it
        // does not know ("WINDOWS-1251") keeps the DCM Framework's table.
        NSString *text = HorosIsPlainASCII(raw, characterSet.characterSet) ?
            [[[NSString alloc] initWithBytes: raw.c_str() length: raw.length() encoding: NSASCIIStringEncoding] autorelease] :
            [HorosDICOMCharacterSets stringWithBytes: raw.c_str() length: raw.length()
                                        characterSet: characterSet.characterSet];
        if (text == nil)
            text = [DCMCharacterSet stringWithBytes: (char *) raw.c_str() length: (unsigned) raw.length()
                                          encodings: [characterSet encodings]];
        text = [text stringByTrimmingCharactersInSet: [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        text = [text stringByTrimmingCharactersInSet: [NSCharacterSet controlCharacterSet]];
        if (text)
            [values addObjectsFromArray: [text componentsSeparatedByString: @"\\"]];
        break;
    }
    case EVR_AE: case EVR_AS: case EVR_CS: case EVR_DS: case EVR_IS: case EVR_UI:
    {
        OFString raw;
        if (element->getOFStringArray(raw, OFFalse).good())
            [values addObjectsFromArray: [HorosLatin1Text(raw) componentsSeparatedByString: @"\\"]];
        break;
    }
    case EVR_DA: case EVR_TM: case EVR_DT:
    {
        OFString raw;
        if (element->getOFStringArray(raw, OFFalse).bad())
            break;
        NSString *text = HorosLatin1Text(raw);
        // A zero date is absent. A TM with a zero integer part can be
        // midnight or a fraction of a second after it.
        if (vr == EVR_DA && [text intValue] == 0)
            break;
        for (NSString *component in [text componentsSeparatedByString: @"\\"])
        {
            DCMCalendarDate *date = nil;
            if (vr == EVR_DA) date = [DCMCalendarDate dicomDate: component];
            else if (vr == EVR_TM) date = [DCMCalendarDate dicomTime: component];
            else date = [DCMCalendarDate dicomDateTime: component];
            if (date)
                [values addObject: date];
        }
        break;
    }
    case EVR_US:
        for (unsigned long i = 0; i < count; i++) { Uint16 v = 0; if (element->getUint16(v, i).good()) [values addObject: @(int(v))]; }
        break;
    case EVR_SS:
        for (unsigned long i = 0; i < count; i++) { Sint16 v = 0; if (element->getSint16(v, i).good()) [values addObject: @(int(v))]; }
        break;
    case EVR_UL:
        for (unsigned long i = 0; i < count; i++) { Uint32 v = 0; if (element->getUint32(v, i).good()) [values addObject: [NSNumber numberWithUnsignedLong: v]]; }
        break;
    case EVR_SL:
        for (unsigned long i = 0; i < count; i++) { Sint32 v = 0; if (element->getSint32(v, i).good()) [values addObject: [NSNumber numberWithLong: v]]; }
        break;
    case EVR_FL:
        for (unsigned long i = 0; i < count; i++) { Float32 v = 0; if (element->getFloat32(v, i).good()) [values addObject: [NSNumber numberWithFloat: v]]; }
        break;
    case EVR_FD:
        for (unsigned long i = 0; i < count; i++) { Float64 v = 0; if (element->getFloat64(v, i).good()) [values addObject: [NSNumber numberWithDouble: v]]; }
        break;
    case EVR_AT:
        // The DCM Framework read an AT value as one little-endian 32-bit word:
        // the element number in the high half, the group in the low one.
        for (unsigned long i = 0; i < count; i++)
        {
            DcmTagKey key;
            if (element->getTagVal(key, i).good())
                [values addObject: [NSNumber numberWithUnsignedLong: (unsigned long) key.getElement() << 16 | key.getGroup()]];
        }
        break;
    default:
    {
        NSMutableData *bytes = [NSMutableData dataWithLength: length];
        if (element->getPartialValue(bytes.mutableBytes, 0, length).good())
            [values addObject: bytes];
        break;
    }
    }
    return values;
}

// ---- Pixel Data -----------------------------------------------------------------
//
// The frames of the top-level Pixel Data, decoded from the parsed file, which
// the source keeps alive: the attribute's stored values point into it.
//
// The frames of one file are asked for by several threads at once. What DCMTK
// looks up in the parsed file moves cursors in it, and a codec may write in the
// dataset it is given, so a frame decodes from a header and fragments of its
// own: the lock covers their copy, and the codecs run side by side.

/// What a codec, or the size of a decoded frame, reads of the dataset.
static const DcmTagKey HorosPixelModule[] = {
    DCM_SOPClassUID, DCM_SamplesPerPixel, DCM_PhotometricInterpretation, DCM_PlanarConfiguration, DCM_NumberOfFrames,
    DCM_Rows, DCM_Columns, DCM_BitsAllocated, DCM_BitsStored, DCM_HighBit, DCM_PixelRepresentation
};

static void HorosCopyPixelModule(DcmItem *dataset, DcmItem &header)
{
    for (const DcmTagKey &tag : HorosPixelModule)
    {
        DcmElement *element = NULL;
        if (dataset->findAndGetElement(tag, element).bad() || element == NULL)
            continue;
        DcmElement *copy = static_cast<DcmElement *>(element->clone());
        if (header.insert(copy).bad())
            delete copy;
    }
}

/// The items first..<end of `sequence`, copied behind an empty offset table as
/// the pixels of a single frame; false when one of them cannot be read.
static bool HorosCopyFragments(DcmPixelSequence *sequence, unsigned long first, unsigned long end,
                               E_TransferSyntax syntax, DcmPixelData &pixel)
{
    std::unique_ptr<DcmPixelSequence> single(new DcmPixelSequence(DCM_PixelSequenceTag));
    std::unique_ptr<DcmPixelItem> table(new DcmPixelItem(DCM_PixelItemTag));
    if (single->insert(table.get()).bad())
        return false;
    table.release();
    for (unsigned long i = first; i < end; i++)
    {
        DcmPixelItem *item = NULL;
        Uint8 *bytes = NULL, *copied = NULL;
        if (sequence->getItem(item, i).bad() || item == NULL || item->getUint8Array(bytes).bad() || bytes == NULL)
            return false;
        const Uint32 length = item->getLength();
        std::unique_ptr<DcmPixelItem> fragment(new DcmPixelItem(DCM_PixelItemTag));
        if (fragment->createUint8Array(length, copied).bad() || copied == NULL)
            return false;
        memcpy(copied, bytes, length);
        if (single->insert(fragment.get()).bad())
            return false;
        fragment.release();
    }
    pixel.putOriginalRepresentation(syntax, NULL, single.release());
    return true;
}

@interface HorosDCMTKFrameSource : NSObject <IsiXDCMPixelFrameSource>
{
    HorosDCMTKFile _file;
    DcmPixelData *_pixel;
    std::mutex _decoding;
    NSArray<NSNumber *> *_jpegFrameStarts;
    BOOL _encapsulated;
}
@end

@implementation HorosDCMTKFrameSource

- (void)dealloc
{
    [_jpegFrameStarts release];
    [super dealloc];
}

// The source and the Pixel Data attribute of `object`, whose values are what
// -values gave: the whole native value, or the offset table followed by every
// fragment. The bytes stay in DCMTK's memory, which the source keeps alive.
+ (DCMPixelDataAttribute *)attributeWithFile:(HorosDCMTKFile)file pixel:(DcmPixelData *)pixel tag:(DCMAttributeTag *)tag
                                      object:(DCMObject *)object transferSyntax:(DCMTransferSyntax *)syntax
{
    HorosDCMTKFrameSource *source = [[[HorosDCMTKFrameSource alloc] init] autorelease];
    source->_file = file;
    source->_pixel = pixel;
    const int bitsAllocated = [[object attributeValueWithName: @"BitsAllocated"] intValue];
    NSString *vr = nil;
    NSMutableArray *values = [NSMutableArray array];
    DcmXfer original(file->getDataset()->getOriginalXfer());
    DcmPixelSequence *sequence = NULL;
    source->_encapsulated = (original.usesEncapsulatedFormat() && original.isPixelDataCompressed()) &&
        pixel->getEncapsulatedRepresentation(original.getXfer(), NULL, sequence).good() && sequence;
    if (source->_encapsulated)
    {
        vr = @"OB";
        for (unsigned long i = 0; i < sequence->card(); i++)
        {
            DcmPixelItem *item = NULL;
            Uint8 *bytes = NULL;
            if (sequence->getItem(item, i).good() && item && item->getUint8Array(bytes).good() && bytes)
                [values addObject: [NSData dataWithBytesNoCopy: bytes length: item->getLength() freeWhenDone: NO]];
            else
                [values addObject: [NSData data]];
        }
    }
    else
    {
        vr = bitsAllocated <= 8 ? @"OB" : @"OW";
        Uint8 *bytes = NULL;
        // DcmPolymorphOBOW hands 16-bit data out as little-endian bytes, which
        // is host order here, as the frames always were.
        if (pixel->getUint8Array(bytes).good() && bytes)
            [values addObject: [NSData dataWithBytesNoCopy: bytes length: pixel->getLength() freeWhenDone: NO]];
    }
    DCMPixelDataAttribute *attribute = [[[DCMPixelDataAttribute alloc] initWithAttributeTag: tag vr: vr values: values object: object
                                                 transferSyntax: syntax frameSource: source] autorelease];
    if (source->_encapsulated)
        source->_jpegFrameStarts = [[attribute jpegFrameStarts] retain];
    return attribute;
}

- (NSData *)frameAtIndex:(int)index ofAttribute:(DCMPixelDataAttribute *)attribute
             colourModel:(NSString **)colourModel interleaved:(BOOL *)interleaved
{
    NSData *frame = nil;
    IsiXDCMTKGuard(NULL, "DcmPixelData::getUncompressedFrame", [&]() -> NSError * {
        frame = [self decodeFrameThroughDCMTKAtIndex: index ofAttribute: attribute colourModel: colourModel
                                          interleaved: interleaved];
        return nil;
    });
    return frame;
}

- (NSData *)decodeFrameThroughDCMTKAtIndex:(int)index ofAttribute:(DCMPixelDataAttribute *)attribute
                               colourModel:(NSString **)colourModel interleaved:(BOOL *)interleaved
{
    const int _numberOfFrames = attribute.numberOfFrames;
    *colourModel = @"";
    *interleaved = NO;

    if (_encapsulated == NO)
    {
        NSData *whole = [attribute.values objectAtIndex: 0];
        if (_numberOfFrames <= 1)
            return [NSData dataWithData: whole]; // a short frame is kept, and reported by the loader
        return [attribute nativeFrameAtIndex: index inData: whole];
    }
    if (_jpegFrameStarts && (NSUInteger)index >= _jpegFrameStarts.count)
    {
        NSLog(@"DCMTK cannot decode frame %d (%@): inconsistent fragment boundaries", index, attribute.transferSyntax.transferSyntax);
        return nil;
    }

    DcmDataset header;
    DcmPixelData pixel(DCM_PixelData);
    std::unique_ptr<HorosJPEGDecodingColour> colour;
    bool separate = false;
    NSData *data = nil;
    OFCondition result;
    E_TransferSyntax syntax = EXS_Unknown;
    {
        std::lock_guard<std::mutex> guard(_decoding); // DcmItem lookups are not thread-safe
        DcmDataset *dataset = _file->getDataset();
        syntax = DcmXfer(dataset->getOriginalXfer()).getXfer();
        HorosCopyPixelModule(dataset, header);
        // The JPEG and JPEG-LS codecs hand the samples out as Planar
        // Configuration says, and JPEG refuses a colour frame without it. The
        // compressed stream has nothing to do with that value, which some files
        // keep from before the compression: every codec but RLE is asked for
        // interleaved samples.
        Uint16 samples = 0;
        if (syntax != EXS_RLELossless && header.findAndGetUint16(DCM_SamplesPerPixel, samples).good() && samples > 1)
            header.putAndInsertUint16(DCM_PlanarConfiguration, 0);
        DcmPixelSequence *sequence = NULL;
        _pixel->getEncapsulatedRepresentation(syntax, NULL, sequence);
        // A lossy JPEG stream whose JFIF or Adobe marker contradicts the
        // Photometric Interpretation decodes by the marker while
        // UseJPEGColorSpace is on. The first frame of the file decides for all.
        colour.reset(new HorosJPEGDecodingColour(&header, syntax, sequence));
        // The fragments of the frame, when they are known without asking the
        // codec: all of them, those between two verified starts, or the one of
        // each frame.
        const unsigned long items = sequence ? sequence->card() : 0;
        unsigned long first = 0, end = 0;
        if (_numberOfFrames <= 1)
        {
            first = 1;
            end = items;
        }
        else if (_jpegFrameStarts)
        {
            first = _jpegFrameStarts[index].unsignedLongValue;
            end = (NSUInteger)index + 1 < _jpegFrameStarts.count ? _jpegFrameStarts[index + 1].unsignedLongValue : items;
        }
        else if (items == (unsigned long)_numberOfFrames + 1)
        {
            first = (unsigned long)index + 1;
            end = first + 1;
        }
        separate = first > 0 && first < end && end <= items && HorosCopyFragments(sequence, first, end, syntax, pixel);
    }
    if (separate)
    {
        if (_numberOfFrames > 1)
            header.putAndInsertString(DCM_NumberOfFrames, "1");
        data = [self decodeFrame: 0 from: &pixel startingAt: 1 header: &header ofAttribute: attribute
                     colourModel: colourModel result: &result];
    }
    else
    {
        // Fragments only the codec can tell apart: it reads the file's own
        // sequence, one thread at a time.
        std::lock_guard<std::mutex> guard(_decoding);
        data = [self decodeFrame: index from: _pixel startingAt: _jpegFrameStarts ? _jpegFrameStarts[index].unsignedIntValue : 0
                          header: &header ofAttribute: attribute colourModel: colourModel result: &result];
    }
    if (data == nil)
        NSLog(@"DCMTK cannot decode frame %d (%@): %s", index, attribute.transferSyntax.transferSyntax, result.text());
    else // Every codec was asked for interleaved samples but RLE, which follows the file's Planar Configuration.
        *interleaved = syntax != EXS_RLELossless;
    return data;
}

// Frame `index` of `pixel`, whose fragments start at item `first` (0 when the
// codec has to find them), described by `header`, which the attempts correct.
- (NSData *)decodeFrame:(Uint32)index from:(DcmPixelData *)pixel startingAt:(Uint32)first header:(DcmDataset *)header
            ofAttribute:(DCMPixelDataAttribute *)attribute colourModel:(NSString **)colourModel result:(OFCondition *)outcome
{
    const int _rows = attribute.rows, _columns = attribute.columns, _samplesPerPixel = attribute.samplesPerPixel;
    const int _bitsAllocated = attribute.bitsAllocated;
    OFString model;
    Uint32 frameSize = 0;
    // The decoder advances this in/out argument. Each attempt must start
    // at the requested frame, including retries with a corrected header.
    Uint32 startFragment = first;
    // DCMTK refuses to size a frame whose header contradicts itself (RGB
    // with one sample per pixel); the codecs decode it from the attributes.
    if (pixel->getUncompressedFrameSize(header, frameSize, OFFalse).bad() || frameSize == 0)
        frameSize = (Uint32) ((long) _rows * _columns * MAX(_samplesPerPixel, 1) *
                              (_bitsAllocated <= 8 ? 1 : (_bitsAllocated <= 16 ? 2 : 4)));
    if (frameSize == 0)
    {
        *outcome = EC_IllegalCall;
        return nil;
    }
    // DCMTK decodes a frame only into a buffer of an even number of
    // bytes: one more than the frame when the frame is odd, as an
    // eight-bit image of odd width and height is. Given the frame's
    // own size it refused every such frame (EC_IllegalCall), whatever
    // the codec, and the image was shown empty.
    Uint32 decoded = frameSize;
    const Uint32 capacity = frameSize + (frameSize & 1);
    NSMutableData *buffer = [NSMutableData dataWithLength: capacity];
    OFCondition result = pixel->getUncompressedFrame(header, index, startFragment, buffer.mutableBytes,
                                                     capacity, model, NULL);
    OFString stated;
    if (result.bad() && _samplesPerPixel == 1 &&
        header->findAndGetOFString(DCM_PhotometricInterpretation, stated).good() &&
        (stated.compare(0, 3, "RGB") == 0 || stated.compare(0, 3, "YBR") == 0))
    {
        // A grey picture whose header says colour: DCMTK will not size
        // it. Decode the one sample it has, as the DCM Framework did;
        // the loader reads such a frame as grey.
        header->putAndInsertString(DCM_PhotometricInterpretation, "MONOCHROME2");
        startFragment = first;
        result = pixel->getUncompressedFrame(header, index, startFragment, buffer.mutableBytes,
                                             capacity, model, NULL);
        header->putAndInsertString(DCM_PhotometricInterpretation, stated.c_str());
        model = stated;
    }
    Uint16 allocated = 0, stored = 0, highBit = 0;
    if (result.bad() && header->findAndGetUint16(DCM_BitsAllocated, allocated).good() &&
        header->findAndGetUint16(DCM_BitsStored, stored).good() && stored <= 8 && allocated > 8)
    {
        // Eight stored bits in sixteen allocated: the codecs decode
        // bytes, and DCMTK sizes the frame in words. Decode it as the
        // eight-bit image it is; the loader reads three bytes per pixel.
        header->findAndGetUint16(DCM_HighBit, highBit);
        header->putAndInsertUint16(DCM_BitsAllocated, 8);
        header->putAndInsertUint16(DCM_HighBit, stored - 1);
        const Uint32 bytes = (Uint32) ((long) _rows * _columns * MAX(_samplesPerPixel, 1));
        if (bytes + (bytes & 1) <= capacity)
        {
            startFragment = first;
            result = pixel->getUncompressedFrame(header, index, startFragment, buffer.mutableBytes,
                                                 bytes + (bytes & 1), model, NULL);
            if (result.good())
                decoded = bytes;
        }
        header->putAndInsertUint16(DCM_BitsAllocated, allocated);
        header->putAndInsertUint16(DCM_HighBit, highBit);
    }
    *outcome = result;
    if (result.bad())
        return nil;
    // The colour model the codec decoded into, which the attribute
    // compares with the stated one.
    if (model.length())
        *colourModel = [NSString stringWithUTF8String: model.c_str()];
    // The frame, without the byte that evened the buffer.
    [buffer setLength: decoded];
    return buffer;
}

@end

// ---- Objects ------------------------------------------------------------------------

// The dataset model finds the reader by name and reads through this protocol.
@interface HorosDCMTKObject () <IsiXDCMReading>
@end

@implementation HorosDCMTKObject

+ (DCMObject *)objectWithContentsOfFile:(NSString *)path
{
    return [self objectWithContentsOfFile: path decodingPixelData: NO lastGroup: 0xFFFF];
}

// Reading stops at the first element of the group after `lastGroup`.
static DcmTagKey HorosStopTag(unsigned short lastGroup)
{
    return lastGroup == 0xFFFF ? DCM_UndefinedTagKey : DcmTagKey((Uint16) (lastGroup + 1), 0x0000);
}

+ (DCMObject *)objectWithContentsOfFile:(NSString *)path decodingPixelData:(BOOL)decodePixelData
                              lastGroup:(unsigned short)lastGroup
{
    const char *fileSystemPath = IsiXDCMTKFileSystemPath(path);
    if (fileSystemPath == NULL)
        return nil;
    DCMObject *object = nil;
    IsiXDCMTKGuard(NULL, "DcmFileFormat::loadFileUntilTag", [&]() -> NSError * {
        HorosDCMTKFile file = std::make_shared<DcmFileFormat>();
        OFCondition result = file->loadFileUntilTag(fileSystemPath, EXS_Unknown, EGL_noChange,
                                                    DCM_MaxReadLength, ERM_autoDetect, HorosStopTag(lastGroup));
        if (result.good())
            result = file->loadAllDataIntoMemory();
        if (result.bad())
        {
            NSLog(@"DCMTK cannot read %@: %s", path.lastPathComponent, result.text());
            return nil;
        }
        object = [self objectWithFile: file decodingPixelData: decodePixelData];
        return nil;
    });
    return object;
}

+ (DCMObject *)objectWithData:(NSData *)data transferSyntax:(NSString *)transferSyntax
            decodingPixelData:(BOOL)decodePixelData lastGroup:(unsigned short)lastGroup
{
    if (data.length == 0)
        return nil;
    DCMObject *object = nil;
    IsiXDCMTKGuard(NULL, "DcmFileFormat::readUntilTag", [&]() -> NSError * {
        object = [self objectReadingData: data transferSyntax: transferSyntax decodingPixelData: decodePixelData
                               lastGroup: lastGroup];
        return nil;
    });
    return object;
}

+ (DCMObject *)objectReadingData:(NSData *)data transferSyntax:(NSString *)transferSyntax
               decodingPixelData:(BOOL)decodePixelData lastGroup:(unsigned short)lastGroup
{
    HorosDCMTKFile file = std::make_shared<DcmFileFormat>();
    DcmInputBufferStream stream;
    stream.setBuffer(data.bytes, (offile_off_t) data.length);
    stream.setEos();
    OFCondition result;
    if (transferSyntax.length)
    {
        // A bare dataset, as a network peer sends it: no preamble, no meta header.
        const E_TransferSyntax syntax = DcmXfer(transferSyntax.UTF8String).getXfer();
        if (syntax == EXS_Unknown)
            return nil;
        DcmDataset *dataset = file->getDataset();
        dataset->transferInit();
        result = dataset->readUntilTag(stream, syntax, EGL_noChange, DCM_MaxReadLength, HorosStopTag(lastGroup));
        dataset->transferEnd();
    }
    else
    {
        file->transferInit();
        result = file->readUntilTag(stream, EXS_Unknown, EGL_noChange, DCM_MaxReadLength, HorosStopTag(lastGroup));
        file->transferEnd();
    }
    // A stream stopped at `lastGroup` ends in the middle, which is not an error here.
    if (result == EC_StreamNotifyClient && lastGroup != 0xFFFF)
        result = EC_Normal;
    if (result.bad())
    {
        NSLog(@"DCMTK cannot read %lu bytes of DICOM: %s", (unsigned long) data.length, result.text());
        return nil;
    }
    return [self objectWithFile: file decodingPixelData: decodePixelData];
}

+ (DCMObject *)objectWithFile:(IsiXDCMTKFile *)file
{
    HorosDCMTKFile storage = IsiXDCMTKFileStorage(file);
    if (storage == nullptr)
        return nil;
    DCMObject *object = nil;
    IsiXDCMTKGuard(NULL, "DcmItem::getElement", [&]() -> NSError * {
        object = [self objectWithFile: storage decodingPixelData: NO];
        return nil;
    });
    return object;
}

// Called inside a guard: an exception thrown while the elements are read
// releases the half-made object on its way out.
+ (DCMObject *)objectWithFile:(HorosDCMTKFile)file decodingPixelData:(BOOL)decodePixelData
{
    DCMObject *object = nil;
    try
    {
        object = [self newObjectWithFile: file item: file->getDataset() characterSet: nil transferSyntax: nil];
    }
    catch (...)
    {
        [object release];
        throw;
    }
    [object autorelease];
    if (decodePixelData)
        [object decodePixelDataAttribute];
    return object;
}

// An object (+1) for `item`: the top-level dataset with the meta header, or an
// item of a sequence, which inherits the character set and transfer syntax.
+ (DCMObject *)newObjectWithFile:(HorosDCMTKFile)file item:(DcmItem *)item
                    characterSet:(DCMCharacterSet *)inherited transferSyntax:(DCMTransferSyntax *)inheritedSyntax
{
    const BOOL topLevel = inherited == nil;
    DCMTransferSyntax *syntax = topLevel ?
        [[[DCMTransferSyntax alloc] initWithTS: [NSString stringWithUTF8String:
            DcmXfer(file->getDataset()->getOriginalXfer()).getXferID()]] autorelease] : inheritedSyntax;

    // An item may state its own Specific Character Set; otherwise it inherits
    // the one of what contains it, and a file that states none is ISO_IR 100.
    OFString code;
    DCMCharacterSet *characterSet = nil;
    if (item->findAndGetOFStringArray(DCM_SpecificCharacterSet, code).good() && code.length())
        characterSet = [[[DCMCharacterSet alloc] initWithCode: HorosLatin1Text(code)] autorelease];
    else
        characterSet = inherited ? inherited : [[[DCMCharacterSet alloc] initWithCode: @"ISO_IR 100"] autorelease];

    DCMObject *object = [[DCMObject alloc] initWithTransferSyntax: syntax characterSet: characterSet
                                                       isSequence: !topLevel];
    try
    {
        if (topLevel)
            [self addElementsOf: file->getMetaInfo() file: file to: object];
        [self addElementsOf: item file: file to: object];
    }
    catch (...)
    {
        [object release];
        throw;
    }
    return object;
}

+ (void)addElementsOf:(DcmItem *)item file:(HorosDCMTKFile)file to:(DCMObject *)object
{
    DCMCharacterSet *specificCharacterSet = object.specificCharacterSet;
    DCMTransferSyntax *transferSyntax = object.transferSyntax;
    for (unsigned long i = 0; i < item->card(); i++)
    {
        DcmElement *element = item->getElement(i);
        if (element == NULL)
            continue;
        const DcmTag &key = element->getTag();
        DCMAttributeTag *tag = [DCMAttributeTag tagWithGroup: key.getGTag() element: key.getETag()];
        const DcmVR valid(DcmVR(element->getVR()).getValidEVR());
        NSString *vr = [NSString stringWithUTF8String: valid.getVRName()];
        tag.vr = vr;
        DCMAttribute *attribute = nil;
        if (element->ident() == EVR_SQ)
        {
            DcmSequenceOfItems *sequence = static_cast<DcmSequenceOfItems *>(element);
            DCMSequenceAttribute *sequenceAttribute = [[[DCMSequenceAttribute alloc] initWithAttributeTag: tag] autorelease];
            for (unsigned long j = 0; j < sequence->card(); j++)
            {
                DCMObject *itemObject = [self newObjectWithFile: file item: sequence->getItem(j)
                                                   characterSet: specificCharacterSet transferSyntax: transferSyntax];
                [sequenceAttribute addItem: itemObject];
                [itemObject release];
            }
            attribute = sequenceAttribute;
        }
        else if (element->ident() == EVR_PixelData && object.isSequence == NO && key == DCM_PixelData)
        {
            attribute = [HorosDCMTKFrameSource attributeWithFile: file pixel: static_cast<DcmPixelData *>(element)
                                                             tag: tag object: object transferSyntax: transferSyntax];
        }
        else if (element->ident() == EVR_PixelData)
        {
            // Pixel Data inside an item (an icon image): the raw value, or the
            // fragments of an encapsulated one, as bytes.
            DcmXfer original(file->getDataset()->getOriginalXfer());
            DcmPixelSequence *fragments = NULL;
            NSMutableArray *values = [NSMutableArray array];
            if ((original.usesEncapsulatedFormat() && original.isPixelDataCompressed()) &&
                static_cast<DcmPixelData *>(element)->getEncapsulatedRepresentation(original.getXfer(), NULL, fragments).good() && fragments)
            {
                for (unsigned long j = 0; j < fragments->card(); j++)
                {
                    DcmPixelItem *fragment = NULL;
                    Uint8 *bytes = NULL;
                    if (fragments->getItem(fragment, j).good() && fragment && fragment->getUint8Array(bytes).good() && bytes)
                        [values addObject: [NSData dataWithBytes: bytes length: fragment->getLength()]];
                }
            }
            else
                values = HorosValues(element, valid.getEVR(), specificCharacterSet);
            attribute = [[[DCMAttribute alloc] initWithAttributeTag: tag vr: vr values: values] autorelease];
        }
        else
            attribute = [[[DCMAttribute alloc] initWithAttributeTag: tag vr: vr
                                                             values: HorosValues(element, valid.getEVR(), specificCharacterSet)] autorelease];
        [object setAttribute: attribute];
    }
}

@end
