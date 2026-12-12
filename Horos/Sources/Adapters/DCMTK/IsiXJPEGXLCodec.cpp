//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

#include "IsiXJPEGXLCodec.hpp"
#include "HorosJPEGColourModel.h"

#include <dcmtk/dcmdata/dcdatset.h>
#include <dcmtk/dcmdata/dcdeftag.h>
#include <dcmtk/dcmdata/dcpixseq.h>
#include <dcmtk/dcmdata/dcpxitem.h>
#include <dcmtk/dcmdata/dcvrpobw.h>
#include <dcmtk/dcmdata/dcswap.h>
#include <dcmtk/dcmdata/dcxfer.h>
#include <dcmtk/dcmjpeg/djcparam.h>
#include <dcmtk/dcmjpeg/djdijg8.h>
#include <dcmtk/ofstd/ofstd.h>

#include <cstring>
#include <memory>
#include <mutex>
#include <new>
#include <vector>

OFBool IsiXJPEGXLRepresentationParameter::operator==(const DcmRepresentationParameter& other) const
{
    return strcmp(other.className(), className()) == 0;
}

namespace {

// DCMTK calls the codec and is not written for a C++ exception thrown through
// it: one thrown here (an allocation that fails) becomes the condition the
// conversion fails with.
template <typename Body>
OFCondition guarded(Body&& body)
{
    try { return body(); }
    catch (const std::bad_alloc&) { return EC_MemoryExhausted; }
    catch (...) { return EC_CannotChangeRepresentation; }
}

class CodecParameter : public DcmCodecParameter
{
public:
    DcmCodecParameter* clone() const override { return new CodecParameter(*this); }
    const char* className() const override { return "IsiXJPEGXLCodecParameter"; }
};

// A frame the codec does not decode or encode. It compares equal to
// EC_CannotChangeRepresentation, which is what callers test for (a send then
// tries its next presentation context), and its text says why.
OFCondition refusal(const char* what, const char* reason = NULL)
{
    OFString text("JPEG XL ");
    text += what;
    if (reason && *reason)
    {
        text += ": ";
        text += reason;
    }
    return OFCondition(EC_CannotChangeRepresentation.theModule, EC_CannotChangeRepresentation.theCode,
                       EC_CannotChangeRepresentation.theStatus, text.c_str());
}

// What the library answered with a negative status.
OFCondition libraryRefusal(int status, const char* message)
{
    switch (status)
    {
        case -1: return refusal("unsupported", message);
        case -2: return refusal("stream does not match the image", message);
        default: return refusal("stream is malformed", message);
    }
}

// Gives a buffer the library allocated back to it when the scope ends.
struct LibraryBuffer
{
    void (*release)(void*);
    void* buffer;
    ~LibraryBuffer() { if (buffer && release) release(buffer); }
};

// The number the library's functions take for a syntax: the last component
// of its UID, 1.2.840.10008.1.2.4.110, .111 or .112.
int syntaxNumber(E_TransferSyntax syntax)
{
    switch (syntax)
    {
        case EXS_JPEGXLLossless: return 110;
        case EXS_JPEGXLJPEGRecompression: return 111;
        case EXS_JPEGXL: return 112;
        default: return 0;
    }
}

struct ImageInfo
{
    Uint16 rows = 0, columns = 0, samplesPerPixel = 0;
    Uint16 bitsAllocated = 0, bitsStored = 0, highBit = 0;
    Uint16 pixelRepresentation = 0, planarConfiguration = 0;
    Sint32 frames = 1;
    OFBool framesPresent = OFFalse;
    OFString photometric;
};

OFCondition readInfo(DcmItem* dataset, ImageInfo& info)
{
    if (dataset->findAndGetUint16(DCM_Rows, info.rows).bad() ||
        dataset->findAndGetUint16(DCM_Columns, info.columns).bad() ||
        dataset->findAndGetUint16(DCM_SamplesPerPixel, info.samplesPerPixel).bad() ||
        dataset->findAndGetUint16(DCM_BitsAllocated, info.bitsAllocated).bad() ||
        dataset->findAndGetUint16(DCM_BitsStored, info.bitsStored).bad() ||
        dataset->findAndGetUint16(DCM_HighBit, info.highBit).bad())
        return EC_TagNotFound;
    dataset->findAndGetUint16(DCM_PixelRepresentation, info.pixelRepresentation);
    dataset->findAndGetOFString(DCM_PhotometricInterpretation, info.photometric);
    if (info.samplesPerPixel > 1)
        dataset->findAndGetUint16(DCM_PlanarConfiguration, info.planarConfiguration);
    Sint32 frames = 0;
    if (dataset->findAndGetSint32(DCM_NumberOfFrames, frames).good())
    {
        info.framesPresent = OFTrue;
        info.frames = frames;
    }
    if (info.frames < 1) info.frames = 1;
    if (info.rows < 1 || info.columns < 1) return EC_InvalidValue;
    if (info.samplesPerPixel != 1 && info.samplesPerPixel != 3)
        return refusal("unsupported", "Samples per Pixel must be 1 or 3");
    return EC_Normal;
}

DcmItem* pixelDataParent(const DcmStack& objStack)
{
    DcmStack stack(objStack);
    stack.pop(); // the pixel data element
    DcmObject* parent = stack.pop();
    if (!parent || (parent->ident() != EVR_dataset && parent->ident() != EVR_item)) return NULL;
    return static_cast<DcmItem*>(parent);
}

bool isGrey(const OFString& photometric)
{
    return photometric.empty() || photometric == "MONOCHROME1" || photometric == "MONOCHROME2";
}

// The colour models whose three components a JPEG stream holds as YCbCr.
bool isYBR(const OFString& photometric)
{
    return photometric == "YBR_FULL" || photometric == "YBR_FULL_422" || photometric == "YBR_PARTIAL_422";
}

// Bits Allocated of the decoded frame, 0 for a frame this codec does not decode.
Uint16 decodedBits(Uint16 bitsAllocated, Uint16 bitsStored)
{
    if ((bitsAllocated != 8 && bitsAllocated != 16) || bitsStored < 1 || bitsStored > bitsAllocated) return 0;
    return bitsAllocated;
}

// What the library decodes for this syntax. One sample is grey; three are
// RGB, or, for the syntaxes that may carry a JPEG stream, the YCbCr of that
// stream; .112 also holds XYB, which decodes to RGB.
OFCondition checkDecodable(const ImageInfo& info, E_TransferSyntax syntax)
{
    if (!decodedBits(info.bitsAllocated, info.bitsStored))
        return refusal("unsupported", "Bits Allocated must be 8 or 16 and hold Bits Stored");
    if (info.pixelRepresentation > 1)
        return refusal("unsupported", "Pixel Representation must be 0 or 1");
    if (syntax == EXS_JPEGXLJPEGRecompression &&
        (info.bitsAllocated != 8 || info.bitsStored != 8 || info.pixelRepresentation != 0))
        return refusal("unsupported", "JPEG Recompression holds unsigned 8-bit samples");
    if (info.samplesPerPixel == 1)
    {
        if (!isGrey(info.photometric))
            return refusal("unsupported", "one sample per pixel must be MONOCHROME1 or MONOCHROME2");
        return EC_Normal;
    }
    const bool rgb = info.photometric == "RGB";
    const bool xyb = info.photometric == "XYB" && syntax == EXS_JPEGXL;
    const bool ybr = isYBR(info.photometric) && syntax != EXS_JPEGXLLossless;
    if (!rgb && !xyb && !ybr)
        return refusal("unsupported", "three samples per pixel must be RGB");
    if (info.pixelRepresentation != 0)
        return refusal("unsupported", "colour samples must be unsigned");
    return EC_Normal;
}

// The colour model of the samples the library writes: grey as stated, colour
// always RGB.
OFString pixelColourModel(const ImageInfo& info)
{
    return info.samplesPerPixel == 3 ? OFString("RGB") : info.photometric;
}

// The bare codestream (FF 0A), or the signature box of the container.
const Uint8 ContainerSignature[12] = {0x00, 0x00, 0x00, 0x0C, 0x4A, 0x58, 0x4C, 0x20, 0x0D, 0x0A, 0x87, 0x0A};

OFBool startsCodestream(const Uint8* data, Uint32 length)
{
    if (length >= 2 && data[0] == 0xFF && data[1] == 0x0A) return OFTrue;
    return length >= sizeof(ContainerSignature) && memcmp(data, ContainerSignature, sizeof(ContainerSignature)) == 0;
}

Sint32 framesInSequence(const ImageInfo& info, DcmPixelSequence* sequence)
{
    Sint32 frames = info.frames;
    // The first item is the offset table. More frames than fragments is garbage.
    if (frames >= Sint32(sequence->card())) frames = Sint32(sequence->card()) - 1;
    return frames < 1 ? 1 : frames;
}

// Fragments that hold frame `frame`, starting at item `first`: the rest of the
// sequence for the last frame, one when there is one per frame, then the basic
// offset table, then the next item that opens a codestream.
Uint32 fragmentsForFrame(Sint32 frames, Uint32 frame, Uint32 first, DcmPixelSequence* sequence)
{
    const unsigned long items = sequence->card();
    if (first >= items) return 0;
    if (frames <= 1 || frame + 1 == Uint32(frames)) return Uint32(items - first);
    if (Uint32(frames) + 1 == items) return 1;

    DcmPixelItem* item = NULL;
    Uint8* bytes = NULL;
    if (sequence->getItem(item, 0).good() && item && item->getLength() == Uint32(frames) * 4 &&
        item->getUint8Array(bytes).good() && bytes)
    {
        Uint32 next = 0;
        memcpy(&next, bytes + 4 * (frame + 1), 4);
        swapIfNecessary(gLocalByteOrder, EBO_LittleEndian, &next, 4, 4);
        Uint32 counted = 0;
        for (Uint32 index = 1; index < items && counted < next; ++index)
        {
            if (sequence->getItem(item, index).bad() || !item) break;
            counted += item->getLength() + 8;
            if (counted == next && index + 1 > first) return index + 1 - first;
        }
    }
    for (Uint32 index = first + 1; index < items; ++index)
    {
        if (sequence->getItem(item, index).bad() || !item) break;
        bytes = NULL;
        if (item->getUint8Array(bytes).good() && bytes && startsCodestream(bytes, item->getLength()))
            return index - first;
    }
    return 0;
}

// The frame header of a JPEG stream, before its first scan.
bool jpegFrameHeader(const Uint8* data, size_t length, unsigned& precision, unsigned& height, unsigned& width,
                     unsigned& components)
{
    if (length < 4 || data[0] != 0xFF || data[1] != 0xD8) return false;
    size_t at = 2;
    while (at + 4 <= length)
    {
        if (data[at] != 0xFF) return false;
        const Uint8 marker = data[at + 1];
        if (marker == 0xFF) // fill byte
        {
            at++;
            continue;
        }
        if (marker == 0xDA || marker == 0xD9) return false; // a scan, or the end, before any frame
        const size_t segment = (size_t(data[at + 2]) << 8) | data[at + 3];
        if (segment < 2 || at + 2 + segment > length) return false;
        if (marker >= 0xC0 && marker <= 0xCF && marker != 0xC4 && marker != 0xC8 && marker != 0xCC)
        {
            if (segment < 8) return false;
            const Uint8* header = data + at + 4;
            precision = header[0];
            height = (unsigned(header[1]) << 8) | header[2];
            width = (unsigned(header[3]) << 8) | header[4];
            components = header[5];
            return true;
        }
        at += 2 + segment;
    }
    return false;
}

// Decodes the JPEG stream the library rebuilt from a .111 frame, or from a
// .112 frame with JPEG reconstruction data, with DCMTK's 8-bit JPEG decoder,
// as the JPEG decoders registered beside this codec would: the Photometric
// Interpretation decides whether the three components are YCbCr, to be
// converted to RGB, and with UseJPEGColorSpace a JFIF or Adobe marker that
// contradicts it wins, as it does for the JPEG the frame was made from.
OFCondition decodeJPEG(Uint8* jpeg, size_t length, const ImageInfo& info, Uint8* output, Uint64 frameSize,
                       OFString& colourModel)
{
    if (info.bitsAllocated != 8 || info.bitsStored != 8 || info.pixelRepresentation != 0)
        return refusal("stream does not match the image", "a JPEG stream needs unsigned 8-bit samples");
    unsigned precision = 0, height = 0, width = 0, components = 0;
    if (!jpegFrameHeader(jpeg, length, precision, height, width, components))
        return refusal("stream is malformed", "the rebuilt JPEG stream has no frame header");
    if (precision != 8 || height != info.rows || width != info.columns || components != info.samplesPerPixel)
        return refusal("stream does not match the image",
                       "the rebuilt JPEG stream disagrees with Rows, Columns or Samples per Pixel");
    if (length > 0xFFFFFFFFu || frameSize > 0xFFFFFFFFu)
        return refusal("unsupported", "the rebuilt JPEG stream is too large");

    OFString decoding = info.photometric;
    if (info.samplesPerPixel == 3 && HorosJPEGMarkersDecideColour().load(std::memory_order_relaxed))
    {
        switch (HorosJPEGStreamMarkedColour(jpeg, length))
        {
            case HorosJPEGMarkedYCbCr:
                if (decoding == "RGB") decoding = "YBR_FULL";
                break;
            case HorosJPEGMarkedRGB:
                if (decoding.compare(0, 4, "YBR_") == 0) decoding = "RGB";
                break;
            default:
                break;
        }
    }
    const DJCodecParameter parameters(ECC_lossyYCbCr, EDC_photometricInterpretation, EUC_never, EPC_default);
    DJDecompressIJG8Bit decoder(parameters, isYBR(decoding) ? OFTrue : OFFalse);
    OFCondition result = decoder.init();
    if (result.good()) result = decoder.decode(jpeg, Uint32(length), output, Uint32(frameSize), OFFalse);
    if (result == EJ_Suspension) return refusal("stream is malformed", "the rebuilt JPEG stream ends early");
    if (result.bad()) return refusal("stream is malformed", result.text());
    switch (decoder.getDecompressedColorModel())
    {
        case EPI_Monochrome2: colourModel = "MONOCHROME2"; break;
        case EPI_RGB: colourModel = "RGB"; break;
        case EPI_YBR_Full: colourModel = "YBR_FULL"; break;
        default:
            // Not converted: the stated model, without the subsampling the
            // decoder has undone.
            colourModel = (decoding == "YBR_FULL_422" || decoding == "YBR_PARTIAL_422") ? OFString("YBR_FULL") : decoding;
            break;
    }
    return EC_Normal;
}

// Decodes one frame's codestream into `output`, exactly `frameSize` bytes:
// interleaved samples, little-endian, in the Bits Allocated container.
// `fromJPEG` is set when the frame came back as the JPEG it was made from.
OFCondition decodeCodestream(const IsiXJPEGXLCodecFunctions& functions, E_TransferSyntax syntax, const Uint8* data,
                             size_t length, const ImageInfo& info, Uint8* output, Uint64 frameSize,
                             OFString& colourModel, bool& fromJPEG)
{
    if (!functions.decode || !functions.release) return refusal("unsupported", "no JPEG XL decoder is registered");
    if (!data || length == 0) return refusal("stream is malformed", "the frame is empty");
    char message[512];
    message[0] = '\0';
    unsigned char* jpeg = NULL;
    size_t jpegLength = 0;
    const int status = functions.decode(data, length, syntaxNumber(syntax), info.rows, info.columns,
                                        info.bitsAllocated, info.bitsStored, info.samplesPerPixel,
                                        info.pixelRepresentation == 1 ? 1 : 0, output, size_t(frameSize),
                                        &jpeg, &jpegLength, message, sizeof(message));
    message[sizeof(message) - 1] = '\0';
    LibraryBuffer held = {functions.release, jpeg};
    if (status == 0)
    {
        colourModel = pixelColourModel(info);
        return EC_Normal;
    }
    if (status != 1) return libraryRefusal(status, message);
    if (syntax == EXS_JPEGXLLossless)
        return refusal("stream does not match the image", "a JPEG XL Lossless frame decoded to a JPEG stream");
    // A JPEG holds grey, RGB or YCbCr, never XYB: decoded, its components
    // would be labelled with a model they are not in.
    if (info.photometric == "XYB")
        return refusal("stream does not match the image", "an XYB frame decoded to a JPEG stream");
    if (!jpeg || jpegLength == 0) return refusal("stream is malformed", "no JPEG stream came back");
    const OFCondition result = decodeJPEG(jpeg, jpegLength, info, output, frameSize, colourModel);
    if (result.good()) fromJPEG = true;
    return result;
}

// Decodes frame `frame`, whose first fragment is item `item`, which moves past
// its fragments.
OFCondition decodeFrameAt(const IsiXJPEGXLCodecFunctions& functions, E_TransferSyntax syntax,
                          DcmPixelSequence* sequence, const ImageInfo& info, Sint32 frames, Uint32 frame,
                          Uint32& item, Uint8* output, Uint64 frameSize, OFString& colourModel, bool& fromJPEG)
{
    const Uint32 count = fragmentsForFrame(frames, frame, item, sequence);
    if (count == 0) return refusal("stream is malformed", "no fragment holds the frame");
    DcmPixelItem* fragment = NULL;
    Uint8* bytes = NULL;
    OFCondition result;
    if (count == 1)
    {
        result = sequence->getItem(fragment, item);
        if (result.good() && fragment) result = fragment->getUint8Array(bytes);
        if (result.bad() || !bytes || !fragment)
            return result.bad() ? result : refusal("stream is malformed", "the frame is empty");
        result = decodeCodestream(functions, syntax, bytes, fragment->getLength(), info, output, frameSize, colourModel,
                                  fromJPEG);
        item += 1;
        return result;
    }
    // A frame split over several fragments, which the standard does not
    // allow for JPEG XL but other writers do for other codestreams: joined.
    std::vector<Uint8> joined;
    for (Uint32 index = 0; index < count; ++index)
    {
        result = sequence->getItem(fragment, item + index);
        if (result.good() && fragment) result = fragment->getUint8Array(bytes);
        if (result.bad()) return result;
        if (bytes && fragment) joined.insert(joined.end(), bytes, bytes + fragment->getLength());
    }
    item += count;
    if (joined.empty()) return refusal("stream is malformed", "the frame is empty");
    return decodeCodestream(functions, syntax, joined.data(), joined.size(), info, output, frameSize, colourModel,
                            fromJPEG);
}

class Decoder : public DcmCodec
{
public:
    Decoder(E_TransferSyntax syntax, const IsiXJPEGXLCodecFunctions& functions) : syntax_(syntax), functions_(functions) {}

    OFCondition decode(const DcmRepresentationParameter*, DcmPixelSequence* sequence,
                       DcmPolymorphOBOW& uncompressed, const DcmCodecParameter*,
                       const DcmStack& objStack, OFBool& removeOldRep) const override
    {
        return guarded([&]() -> OFCondition {
            removeOldRep = OFTrue;
            DcmItem* dataset = pixelDataParent(objStack);
            if (!dataset || !sequence) return EC_InvalidTag;
            ImageInfo info;
            OFCondition result = readInfo(dataset, info);
            if (result.bad()) return result;
            result = checkDecodable(info, syntax_);
            if (result.bad()) return result;
            const Sint32 frames = framesInSequence(info, sequence);
            const Uint64 frameSize = Uint64(info.bitsAllocated / 8) * info.rows * info.columns * info.samplesPerPixel;
            // Compared by division: the product of the two could wrap.
            if (Uint64(frames) > Uint64(0xFFFFFFFEu) / frameSize) return EC_ElemLengthExceeds32BitField;
            Uint64 totalSize = frameSize * Uint64(frames);
            if (totalSize & 1) totalSize++;
            if (totalSize >= 0xFFFFFFFFu) return EC_ElemLengthExceeds32BitField;

            Uint16* words = NULL;
            result = uncompressed.createUint16Array(Uint32(totalSize / 2), words);
            if (result.bad()) return result;
            Uint8* output = reinterpret_cast<Uint8*>(words);
            Uint32 item = 1;
            OFString colourModel, firstModel;
            bool fromJPEG = false;
            for (Sint32 frame = 0; frame < frames && result.good(); ++frame)
            {
                result = decodeFrameAt(functions_, syntax_, sequence, info, frames, Uint32(frame), item,
                                       output + frameSize * Uint64(frame), frameSize, colourModel, fromJPEG);
                if (result.good() && frame == 0) firstModel = colourModel;
                else if (result.good() && colourModel != firstModel)
                    result = refusal("unsupported", "the frames decode to different colour models");
            }
            if (result.bad()) return result;
            if (totalSize > frameSize * Uint64(frames)) output[totalSize - 1] = 0;
            // The library writes little-endian samples, DCMTK keeps them in host order.
            result = swapIfNecessary(gLocalByteOrder, EBO_LittleEndian, words, Uint32(totalSize), sizeof(Uint16));
            if (result.good() && (info.framesPresent || frames > 1))
            {
                char text[20];
                OFStandard::snprintf(text, sizeof(text), "%ld", long(frames));
                result = dataset->putAndInsertString(DCM_NumberOfFrames, text);
            }
            if (result.good() && info.samplesPerPixel == 3)
                result = dataset->putAndInsertUint16(DCM_PlanarConfiguration, 0);
            if (result.good() && firstModel != info.photometric)
                result = dataset->putAndInsertString(DCM_PhotometricInterpretation, firstModel.c_str());
            // A .111 frame, and a .112 frame rebuilt as JPEG, come from a lossy
            // JPEG: recorded (PS3.3 C.7.6.1.1.5) on the main dataset, as
            // DCMTK's JPEG decoder does. Other .112 frames may be lossless, and
            // the library does not say: their record stays as the file wrote it.
            if (result.good() && dataset->ident() == EVR_dataset &&
                (syntax_ == EXS_JPEGXLJPEGRecompression || fromJPEG))
                result = dataset->putAndInsertString(DCM_LossyImageCompression, "01");
            return result;
        });
    }

    OFCondition decodeFrame(const DcmRepresentationParameter*, DcmPixelSequence* sequence,
                            const DcmCodecParameter*, DcmItem* dataset, Uint32 frameNo,
                            Uint32& startFragment, void* buffer, Uint32 bufSize,
                            OFString& decompressedColorModel) const override
    {
        return guarded([&]() -> OFCondition {
            if (!dataset || !sequence || !buffer) return EC_IllegalCall;
            ImageInfo info;
            OFCondition result = readInfo(dataset, info);
            if (result.bad()) return result;
            result = checkDecodable(info, syntax_);
            if (result.bad()) return result;
            const Sint32 frames = framesInSequence(info, sequence);
            if (frameNo >= Uint32(frames)) return EC_IllegalCall;
            const Uint64 frameSize = Uint64(info.bitsAllocated / 8) * info.rows * info.columns * info.samplesPerPixel;
            if (frameSize > bufSize) return EC_IllegalCall;
            Uint32 item = startFragment;
            if (item == 0) result = firstFragment(sequence, frames, frameNo, item);
            OFString colourModel;
            bool fromJPEG = false;
            if (result.good())
                result = decodeFrameAt(functions_, syntax_, sequence, info, frames, frameNo, item,
                                       static_cast<Uint8*>(buffer), frameSize, colourModel, fromJPEG);
            if (result.good())
            {
                Uint32 swapped = Uint32(frameSize + (frameSize & 1));
                if (swapped > bufSize) swapped = bufSize & ~Uint32(1);
                result = swapIfNecessary(gLocalByteOrder, EBO_LittleEndian, buffer, swapped, sizeof(Uint16));
            }
            if (result.good())
            {
                startFragment = item;
                decompressedColorModel = colourModel;
            }
            return result;
        });
    }

    OFCondition encode(const Uint16*, const Uint32, const DcmRepresentationParameter*, DcmPixelSequence*&,
                       const DcmCodecParameter*, DcmStack&, OFBool&) const override { return EC_IllegalCall; }
    OFCondition encode(const E_TransferSyntax, const DcmRepresentationParameter*, DcmPixelSequence*,
                       const DcmRepresentationParameter*, DcmPixelSequence*&, const DcmCodecParameter*,
                       DcmStack&, OFBool&) const override { return EC_IllegalCall; }

    OFBool canChangeCoding(const E_TransferSyntax oldRepType, const E_TransferSyntax newRepType) const override
    {
        return oldRepType == syntax_ && DcmXfer(newRepType).usesNativeFormat();
    }

    Uint16 decodedBitsAllocated(Uint16 bitsAllocated, Uint16 bitsStored) const override
    {
        return decodedBits(bitsAllocated, bitsStored);
    }

    OFCondition determineDecompressedColorModel(const DcmRepresentationParameter*, DcmPixelSequence*,
                                                const DcmCodecParameter*, DcmItem* dataset,
                                                OFString& decompressedColorModel) const override
    {
        if (!dataset) return EC_IllegalCall;
        Uint16 samplesPerPixel = 0;
        OFString photometric;
        OFCondition result = dataset->findAndGetUint16(DCM_SamplesPerPixel, samplesPerPixel);
        if (result.good()) result = dataset->findAndGetOFString(DCM_PhotometricInterpretation, photometric);
        if (result.good()) decompressedColorModel = samplesPerPixel == 3 ? OFString("RGB") : photometric;
        return result;
    }

private:
    // The item that opens frame `frameNo`: DCMTK's answer for one fragment per
    // frame or a usable offset table, else found by walking the frames before it.
    static OFCondition firstFragment(DcmPixelSequence* sequence, Sint32 frames, Uint32 frameNo, Uint32& item)
    {
        Uint32 found = 0;
        if (determineStartFragment(frameNo, frames, sequence, found).good() && found > 0)
        {
            item = found;
            return EC_Normal;
        }
        Uint32 at = 1;
        for (Uint32 frame = 0; frame < frameNo; ++frame)
        {
            const Uint32 count = fragmentsForFrame(frames, frame, at, sequence);
            if (count == 0) return refusal("stream is malformed", "the frame's first fragment cannot be found");
            at += count;
        }
        item = at;
        return EC_Normal;
    }

    E_TransferSyntax syntax_;
    IsiXJPEGXLCodecFunctions functions_;
};

// ---- Encoding -----------------------------------------------------------------

// What the library encodes: grey of 1 to 16 bits in an 8- or 16-bit
// container, signed or not, and unsigned 8-bit RGB. Anything else is left to
// the next presentation context of a send.
OFCondition checkEncodable(const ImageInfo& info)
{
    if (!decodedBits(info.bitsAllocated, info.bitsStored) || info.highBit + 1 != info.bitsStored)
        return refusal("unsupported", "Bits Allocated must be 8 or 16, with High Bit one below Bits Stored");
    if (info.pixelRepresentation > 1)
        return refusal("unsupported", "Pixel Representation must be 0 or 1");
    if (info.samplesPerPixel == 1)
    {
        if (!isGrey(info.photometric))
            return refusal("unsupported", "one sample per pixel must be MONOCHROME1 or MONOCHROME2");
        return EC_Normal;
    }
    if (info.photometric != "RGB" || info.bitsAllocated != 8 || info.bitsStored != 8 || info.pixelRepresentation != 0)
        return refusal("unsupported", "colour is encoded as unsigned 8-bit RGB only");
    return EC_Normal;
}

// One frame as the library takes it: interleaved, each sample within Bits
// Stored, signed samples sign-extended to their container, little-endian.
// `source` is the frame in file order (little-endian).
void prepareFrame(const Uint8* source, const ImageInfo& info, Uint8* target)
{
    const Uint64 pixels = Uint64(info.rows) * info.columns;
    const Uint16 samples = info.samplesPerPixel;
    const bool planar = samples == 3 && info.planarConfiguration == 1;
    const Uint32 mask = (Uint32(1) << info.bitsStored) - 1;
    const Uint32 signBit = Uint32(1) << (info.bitsStored - 1);
    const Uint32 container = info.bitsAllocated == 8 ? 0xFFu : 0xFFFFu;
    const bool isSigned = info.pixelRepresentation == 1;
    for (Uint64 pixel = 0; pixel < pixels; ++pixel)
        for (Uint16 sample = 0; sample < samples; ++sample)
        {
            const Uint64 from = planar ? sample * pixels + pixel : pixel * samples + sample;
            const Uint64 to = pixel * samples + sample;
            Uint32 value = info.bitsAllocated == 8 ? source[from]
                : (Uint32(source[2 * from]) | (Uint32(source[2 * from + 1]) << 8));
            value &= mask;
            if (isSigned && (value & signBit)) value |= container & ~mask;
            if (info.bitsAllocated == 8)
                target[to] = Uint8(value);
            else
            {
                target[2 * to] = Uint8(value);
                target[2 * to + 1] = Uint8(value >> 8);
            }
        }
}

class Encoder : public DcmCodec
{
public:
    explicit Encoder(const IsiXJPEGXLCodecFunctions& functions) : functions_(functions) {}

    OFCondition encode(const Uint16* pixelData, const Uint32 length, const DcmRepresentationParameter*,
                       DcmPixelSequence*& pixSeq, const DcmCodecParameter*, DcmStack& objStack,
                       OFBool& removeOldRep) const override
    {
        return guarded([&]() -> OFCondition {
            pixSeq = NULL;
            removeOldRep = OFTrue;
            DcmItem* dataset = pixelDataParent(objStack);
            if (!dataset || !pixelData) return EC_InvalidTag;
            ImageInfo info;
            OFCondition result = readInfo(dataset, info);
            if (result.bad()) return result;
            result = checkEncodable(info);
            if (result.bad()) return result;
            if (!functions_.encode || !functions_.release)
                return refusal("unsupported", "no JPEG XL encoder is registered");

            const Uint64 frameSize =
                Uint64(info.bitsAllocated / 8) * info.rows * info.columns * info.samplesPerPixel;
            // Compared by division: Number of Frames comes from the file, and
            // its product with a frame of gigabytes could wrap to a length
            // that passes, sending the library past the end of the samples.
            if (frameSize > length || Uint64(info.frames) > Uint64(length) / frameSize)
                return refusal("unsupported", "the pixel data is shorter than its frames");

            // OW pixel data is in host order; the library reads file order.
            const Uint8* bytes = reinterpret_cast<const Uint8*>(pixelData);
            std::vector<Uint8> fileOrder;
            if (gLocalByteOrder == EBO_BigEndian)
            {
                fileOrder.assign(bytes, bytes + (length & ~Uint32(1)));
                swapIfNecessary(EBO_LittleEndian, gLocalByteOrder, fileOrder.data(), Uint32(fileOrder.size()),
                                sizeof(Uint16));
                bytes = fileOrder.data();
            }
            // Samples that are interleaved and fill their container go as they
            // are; the others are interleaved and brought within Bits Stored.
            std::vector<Uint8> prepared;
            if (info.bitsStored < info.bitsAllocated || (info.samplesPerPixel == 3 && info.planarConfiguration == 1))
                prepared.resize(size_t(frameSize));

            std::unique_ptr<DcmPixelSequence> sequence(new DcmPixelSequence(DCM_PixelSequenceTag));
            DcmPixelItem* offsetTable = new DcmPixelItem(DCM_PixelItemTag);
            result = sequence->insert(offsetTable);
            if (result.bad())
            {
                delete offsetTable;
                return result;
            }
            DcmOffsetList offsets;
            std::vector<Uint8> codestream;
            for (Sint32 frame = 0; frame < info.frames && result.good(); ++frame)
            {
                const Uint8* source = bytes + frameSize * Uint64(frame);
                if (!prepared.empty())
                {
                    prepareFrame(source, info, prepared.data());
                    source = prepared.data();
                }
                result = encodeFrame(source, frameSize, info, codestream);
                if (result.good())
                    result = sequence->storeCompressedFrame(offsets, codestream.data(), Uint32(codestream.size()), 0);
            }
            if (result.good()) result = offsetTable->createOffsetTable(offsets);
            if (result.bad()) return result;
            pixSeq = sequence.release();
            // Lossless: Lossy Image Compression and its ratio stay as they were.
            if (info.samplesPerPixel == 3) result = dataset->putAndInsertUint16(DCM_PlanarConfiguration, 0);
            return result;
        });
    }

    OFCondition encode(const E_TransferSyntax, const DcmRepresentationParameter*, DcmPixelSequence*,
                       const DcmRepresentationParameter*, DcmPixelSequence*&, const DcmCodecParameter*,
                       DcmStack&, OFBool&) const override { return EC_IllegalCall; }
    OFCondition decode(const DcmRepresentationParameter*, DcmPixelSequence*, DcmPolymorphOBOW&,
                       const DcmCodecParameter*, const DcmStack&, OFBool&) const override { return EC_IllegalCall; }
    OFCondition decodeFrame(const DcmRepresentationParameter*, DcmPixelSequence*, const DcmCodecParameter*,
                            DcmItem*, Uint32, Uint32&, void*, Uint32, OFString&) const override { return EC_IllegalCall; }

    OFBool canChangeCoding(const E_TransferSyntax oldRepType, const E_TransferSyntax newRepType) const override
    {
        return newRepType == EXS_JPEGXLLossless && DcmXfer(oldRepType).usesNativeFormat();
    }

    Uint16 decodedBitsAllocated(Uint16, Uint16) const override { return 0; }

    OFCondition determineDecompressedColorModel(const DcmRepresentationParameter*, DcmPixelSequence*,
                                                const DcmCodecParameter*, DcmItem*, OFString&) const override
    {
        return EC_IllegalCall;
    }

private:
    // One frame's codestream, padded to an even length.
    OFCondition encodeFrame(const Uint8* pixels, Uint64 frameSize, const ImageInfo& info,
                            std::vector<Uint8>& codestream) const
    {
        char message[512];
        message[0] = '\0';
        unsigned char* encoded = NULL;
        size_t encodedLength = 0;
        const int status = functions_.encode(pixels, size_t(frameSize), info.rows, info.columns, info.bitsAllocated,
                                             info.bitsStored, info.samplesPerPixel,
                                             info.pixelRepresentation == 1 ? 1 : 0, &encoded, &encodedLength,
                                             message, sizeof(message));
        message[sizeof(message) - 1] = '\0';
        LibraryBuffer held = {functions_.release, encoded};
        if (status != 0)
        {
            const OFCondition result = libraryRefusal(status, message);
            DCMDATA_WARN(result.text());
            return result;
        }
        if (!encoded || encodedLength == 0) return refusal("stream is malformed", "the encoder returned no codestream");
        if (encodedLength > 0xFFFFFFF0u) return EC_ElemLengthExceeds32BitField;
        codestream.assign(encoded, encoded + encodedLength);
        if (codestream.size() & 1) codestream.push_back(0);
        return EC_Normal;
    }

    IsiXJPEGXLCodecFunctions functions_;
};

std::mutex& registrationLock()
{
    static std::mutex lock;
    return lock;
}

bool registered = false;
CodecParameter* codecParameter = NULL;
IsiXJPEGXLRepresentationParameter* defaultParameter = NULL;
// Decoders for .110, .111 and .112, then the .110 encoder.
DcmCodec* codecs[4] = {NULL, NULL, NULL, NULL};

} // namespace

OFCondition IsiXJPEGXLRegistration::registerCodecs(const IsiXJPEGXLCodecFunctions& functions)
{
    if (!functions.decode || !functions.encode || !functions.release) return EC_IllegalParameter;
    std::lock_guard<std::mutex> lock(registrationLock());
    if (registered) return EC_Normal;
    std::unique_ptr<CodecParameter> parameter(new CodecParameter());
    std::unique_ptr<IsiXJPEGXLRepresentationParameter> representation(new IsiXJPEGXLRepresentationParameter());
    std::unique_ptr<DcmCodec> made[4] = {
        std::unique_ptr<DcmCodec>(new Decoder(EXS_JPEGXLLossless, functions)),
        std::unique_ptr<DcmCodec>(new Decoder(EXS_JPEGXLJPEGRecompression, functions)),
        std::unique_ptr<DcmCodec>(new Decoder(EXS_JPEGXL, functions)),
        std::unique_ptr<DcmCodec>(new Encoder(functions)),
    };
    // All of them or none: a codec left in the list must not outlive its object.
    int added = 0;
    OFCondition result;
    try
    {
        for (; added < 4; ++added)
        {
            result = DcmCodecList::registerCodec(made[added].get(), representation.get(), parameter.get());
            if (result.bad()) break;
        }
    }
    catch (...)
    {
        while (added > 0) DcmCodecList::deregisterCodec(made[--added].get());
        throw;
    }
    if (result.bad())
    {
        while (added > 0) DcmCodecList::deregisterCodec(made[--added].get());
        return result;
    }
    for (int index = 0; index < 4; ++index) codecs[index] = made[index].release();
    defaultParameter = representation.release();
    codecParameter = parameter.release();
    registered = true;
    return EC_Normal;
}

void IsiXJPEGXLRegistration::cleanup()
{
    std::lock_guard<std::mutex> lock(registrationLock());
    if (!registered) return;
    for (DcmCodec*& codec : codecs)
    {
        DcmCodecList::deregisterCodec(codec);
        delete codec;
        codec = NULL;
    }
    delete defaultParameter;
    delete codecParameter;
    defaultParameter = NULL;
    codecParameter = NULL;
    registered = false;
}

bool IsiXJPEGXLRegistration::isRegistered()
{
    std::lock_guard<std::mutex> lock(registrationLock());
    return registered;
}
