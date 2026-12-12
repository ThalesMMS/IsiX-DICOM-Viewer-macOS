#!/usr/bin/env python3
"""The host's DCMTK JPEG XL codec moves frames between DCMTK and its library exactly, and fails safely.

Compiles Horos/Sources/Adapters/DCMTK/IsiXJPEGXLCodec.cpp with the DCMTK archives
of a current build and a driver under AddressSanitizer and UndefinedBehavior-
Sanitizer. The JPEG XL library is replaced by C stubs that read and write a
small test format: the bare JPEG XL signature FF 0A, "FAKE", a mode, the frame
shape and a payload, which is either the frame's samples or a JPEG stream. That
checks the codec's plumbing, not JPEG XL itself:

- before any function is registered DCMTK refuses .110 and leaves the dataset
  as it was; a table with a NULL function is refused; registering again keeps
  the first functions;
- decoding, frame by frame through getUncompressedFrame (an even buffer, a
  larger one, and the codec's own frame-sized odd one) and as a whole through
  chooseRepresentation: 8-bit frames of odd size, several frames with and
  without a Basic Offset Table, frames split over several fragments (located
  by the offset table or by the next codestream's signature), 16-bit, signed
  12-bit, MONOCHROME1, RGB of 8 and 16 bits with the Planar Configuration
  rewritten to 0, and XYB rewritten to RGB; the colour model DCMTK predicts
  before decoding is the one the frames decode to;
- a .111 frame, and a .112 frame with JPEG reconstruction data, for which the
  stub returns a real baseline JPEG made by DCMTK's own encoder: decoded by
  DCMTK's 8-bit JPEG decoder to the same samples and colour model as DCMTK's
  JPEG codec gives the same stream (YBR to RGB, grey), with the JFIF marker
  deciding the colour while UseJPEGColorSpace is on; a .111 decode, and one
  rebuilt as JPEG, records Lossy Image Compression 01, the others leave it;
- refusals leave the dataset unchanged and say why: the library's unsupported,
  mismatch and malformed answers, a JPEG stream that does not match the image,
  a second frame that fails after the first decoded, an empty fragment, and
  shapes the codec refuses before calling the library (32-bit, PALETTE COLOR,
  YBR .110, 16-bit .111, signed colour, a buffer smaller than the frame), and
  an XYB frame that comes back as JPEG;
- encoding native data to .110, with NULL parameters (the registered lossless
  default) and with the codec's parameter: one fragment per frame and a filled
  offset table, samples brought within Bits Stored and interleaved for the
  library, Lossy Image Compression left as it was, and the round trip back to
  Explicit VR Little Endian pixel-exact, in memory and through a file; shapes
  the library does not encode, and a refusal of the library, are
  EC_CannotChangeRepresentation with the native data kept, as is a Number of
  Frames whose product with the frame size wraps to the pixel data's length;
- which pairs of syntaxes the codec converts, and its cleanup.

Every buffer the stubs allocate is given back.
"""
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from dcmtk_build import ROOT, dcmtk_flags  # noqa: E402

flags = dcmtk_flags('dcmjpeg', 'ijg8', 'ijg12', 'ijg16', 'dcmimage', 'dcmimgle')

driver = r'''
#include "IsiXJPEGXLCodec.hpp"
#include "HorosJPEGColourModel.h"
#include <dcmtk/dcmdata/dcfilefo.h>
#include <dcmtk/dcmdata/dcdatset.h>
#include <dcmtk/dcmdata/dcdeftag.h>
#include <dcmtk/dcmdata/dccodec.h>
#include <dcmtk/dcmdata/dcpixel.h>
#include <dcmtk/dcmdata/dcpixseq.h>
#include <dcmtk/dcmdata/dcpxitem.h>
#include <dcmtk/dcmdata/dcuid.h>
#include <dcmtk/dcmjpeg/djdecode.h>
#include <dcmtk/dcmjpeg/djencode.h>
#include <dcmtk/dcmjpeg/djrploss.h>
#include <dcmtk/dcmimage/diregist.h> // colour images for DCMTK's JPEG encoder
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

static int failures = 0;
#define CHECK(condition, what) do { if (!(condition)) { std::printf("FAIL: %s: %s\n", name.c_str(), what); ++failures; return; } } while (0)

typedef std::vector<Uint8> Bytes;

// ---- The stub library -----------------------------------------------------------

static int decodeCalls = 0, encodeCalls = 0, allocations = 0, releases = 0;
static int lastSyntax = 0, lastSigned = -1, lastBitsStored = 0;
static bool refuseEncoding = false;
static const size_t HeaderSize = 17;

// FF 0A "FAKE" mode rows(2) columns(2) bitsAllocated(1) samples(1) payload length(4), payload.
static Bytes fake(char mode, int rows, int columns, int bitsAllocated, int samples, const Uint8* payload, size_t length)
{
    Bytes stream = {0xFF, 0x0A, 'F', 'A', 'K', 'E', Uint8(mode), Uint8(rows), Uint8(rows >> 8), Uint8(columns),
                    Uint8(columns >> 8), Uint8(bitsAllocated), Uint8(samples), Uint8(length), Uint8(length >> 8),
                    Uint8(length >> 16), Uint8(length >> 24)};
    stream.insert(stream.end(), payload, payload + length);
    return stream;
}

struct Header { char mode; int rows, columns, bitsAllocated, samples; size_t length; const Uint8* payload; };

static bool parse(const unsigned char* data, size_t length, Header& header)
{
    if (length < HeaderSize || data[0] != 0xFF || data[1] != 0x0A || memcmp(data + 2, "FAKE", 4) != 0) return false;
    header.mode = char(data[6]);
    header.rows = data[7] | (data[8] << 8);
    header.columns = data[9] | (data[10] << 8);
    header.bitsAllocated = data[11];
    header.samples = data[12];
    header.length = size_t(data[13]) | (size_t(data[14]) << 8) | (size_t(data[15]) << 16) | (size_t(data[16]) << 24);
    header.payload = data + HeaderSize;
    // The fragment may carry the byte that pads it to an even length.
    return length - HeaderSize >= header.length && length - HeaderSize <= header.length + 1;
}

static unsigned char* copied(const Uint8* data, size_t length)
{
    unsigned char* copy = static_cast<unsigned char*>(malloc(length));
    memcpy(copy, data, length);
    ++allocations;
    return copy;
}

extern "C" int stubDecode(const unsigned char* codestream, size_t codestreamLength, int syntax, int rows, int columns,
                          int bitsAllocated, int bitsStored, int samplesPerPixel, int isSigned, unsigned char* pixels,
                          size_t pixelsLength, unsigned char** jpeg, size_t* jpegLength, char* message, size_t messageLength)
{
    ++decodeCalls;
    lastSyntax = syntax; lastSigned = isSigned; lastBitsStored = bitsStored;
    *jpeg = NULL; *jpegLength = 0;
    Header header;
    if (!parse(codestream, codestreamLength, header)) { snprintf(message, messageLength, "not a test codestream"); return -3; }
    if (header.mode == 'U') { snprintf(message, messageLength, "unsupported on purpose"); return -1; }
    if (header.mode == 'J')
    {
        *jpeg = copied(header.payload, header.length);
        *jpegLength = header.length;
        return 1;
    }
    if (header.mode != 'P' || header.rows != rows || header.columns != columns ||
        header.bitsAllocated != bitsAllocated || header.samples != samplesPerPixel ||
        pixelsLength != size_t(rows) * columns * samplesPerPixel * (bitsAllocated / 8) || header.length != pixelsLength)
    {
        snprintf(message, messageLength, "the stream holds %dx%d", header.columns, header.rows);
        return -2;
    }
    memcpy(pixels, header.payload, pixelsLength);
    return 0;
}

extern "C" int stubEncode(const unsigned char* pixels, size_t pixelsLength, int rows, int columns, int bitsAllocated,
                          int bitsStored, int samplesPerPixel, int isSigned, unsigned char** codestream,
                          size_t* codestreamLength, char* message, size_t messageLength)
{
    ++encodeCalls;
    *codestream = NULL; *codestreamLength = 0;
    if (refuseEncoding || (samplesPerPixel == 3 && bitsAllocated != 8))
    {
        snprintf(message, messageLength, "not encoded on purpose");
        return -1;
    }
    if (pixelsLength != size_t(rows) * columns * samplesPerPixel * (bitsAllocated / 8)) return -2;
    // As the library: every sample within Bits Stored, signed ones sign-extended.
    const long low = isSigned ? -(1L << (bitsStored - 1)) : 0;
    const long high = isSigned ? (1L << (bitsStored - 1)) - 1 : (1L << bitsStored) - 1;
    for (size_t i = 0; i < pixelsLength / (bitsAllocated / 8); ++i)
    {
        long value = bitsAllocated == 8 ? long(pixels[i]) : long(pixels[2 * i] | (pixels[2 * i + 1] << 8));
        if (isSigned) value = bitsAllocated == 8 ? long(Sint8(value)) : long(Sint16(value));
        if (value < low || value > high)
        {
            snprintf(message, messageLength, "sample %zu is %ld, outside Bits Stored", i, value);
            return -2;
        }
    }
    const Bytes stream = fake('P', rows, columns, bitsAllocated, samplesPerPixel, pixels, pixelsLength);
    *codestream = copied(stream.data(), stream.size());
    *codestreamLength = stream.size();
    return 0;
}

extern "C" void stubRelease(void* buffer) { ++releases; free(buffer); }

extern "C" int failingDecode(const unsigned char*, size_t, int, int, int, int, int, int, int, unsigned char*, size_t,
                             unsigned char**, size_t*, char* message, size_t messageLength)
{
    snprintf(message, messageLength, "the second table");
    return -3;
}

static const IsiXJPEGXLCodecFunctions stubs = {stubDecode, stubEncode, stubRelease};

// ---- Datasets -------------------------------------------------------------------

struct Shape { int rows, columns, bitsAllocated, bitsStored, samples; bool isSigned; const char* photometric; int planar; int frames; };

static void describe(DcmItem* d, const Shape& s, bool framesAttribute = true)
{
    d->putAndInsertString(DCM_SOPClassUID, UID_SecondaryCaptureImageStorage);
    char uid[100]; d->putAndInsertString(DCM_SOPInstanceUID, dcmGenerateUniqueIdentifier(uid));
    d->putAndInsertUint16(DCM_Rows, Uint16(s.rows));
    d->putAndInsertUint16(DCM_Columns, Uint16(s.columns));
    d->putAndInsertUint16(DCM_SamplesPerPixel, Uint16(s.samples));
    d->putAndInsertString(DCM_PhotometricInterpretation, s.photometric);
    if (s.samples == 3) d->putAndInsertUint16(DCM_PlanarConfiguration, Uint16(s.planar));
    d->putAndInsertUint16(DCM_BitsAllocated, Uint16(s.bitsAllocated));
    d->putAndInsertUint16(DCM_BitsStored, Uint16(s.bitsStored));
    d->putAndInsertUint16(DCM_HighBit, Uint16(s.bitsStored - 1));
    d->putAndInsertUint16(DCM_PixelRepresentation, s.isSigned ? 1 : 0);
    if (framesAttribute && s.frames > 1) d->putAndInsertString(DCM_NumberOfFrames, std::to_string(s.frames).c_str());
}

static size_t frameSize(const Shape& s) { return size_t(s.rows) * s.columns * s.samples * (s.bitsAllocated / 8); }

// A frame's samples, interleaved and little-endian, within Bits Stored, signed
// ones sign-extended: what the library writes, and what decoding gives.
static Bytes frameBytes(const Shape& s, int frame)
{
    Bytes bytes;
    const long n = long(s.rows) * s.columns;
    for (long i = 0; i < n; ++i)
        for (int c = 0; c < s.samples; ++c)
        {
            long v = (i * 37 + c * 91 + frame * 53 + (i / s.columns) * 11 + 5) % (1L << s.bitsStored);
            if (s.isSigned) v -= 1L << (s.bitsStored - 1);
            bytes.push_back(Uint8(v));
            if (s.bitsAllocated == 16) bytes.push_back(Uint8(Uint16(v) >> 8));
        }
    return bytes;
}

static void addItem(DcmPixelSequence* sequence, const Uint8* data, size_t length)
{
    DcmPixelItem* item = new DcmPixelItem(DCM_PixelItemTag);
    Bytes even(data, data + length);
    if (even.size() & 1) even.push_back(0);
    if (!even.empty()) item->putUint8Array(even.data(), Uint32(even.size()));
    sequence->insert(item);
}

// Each frame's stream in `pieces` fragments split at even offsets that do not
// open a codestream, after a Basic Offset Table, filled or empty.
static void encapsulate(DcmItem* d, E_TransferSyntax syntax, const std::vector<Bytes>& streams, int pieces, bool table)
{
    DcmPixelSequence* sequence = new DcmPixelSequence(DCM_PixelSequenceTag);
    DcmPixelItem* offsetTable = new DcmPixelItem(DCM_PixelItemTag);
    sequence->insert(offsetTable);
    std::vector<Uint32> offsets;
    Uint32 position = 0;
    for (const Bytes& stream : streams)
    {
        offsets.push_back(position);
        size_t start = 0;
        for (int piece = 0; piece < pieces; ++piece)
        {
            size_t end = stream.size();
            if (piece + 1 < pieces)
            {
                end = (stream.size() * size_t(piece + 1) / size_t(pieces)) & ~size_t(1);
                while (end + 1 < stream.size() && stream[end] == 0xFF && stream[end + 1] == 0x0A) end += 2;
                if (end <= start) end = start + 2;
            }
            addItem(sequence, stream.data() + start, end - start);
            position += Uint32(8 + ((end - start + 1) & ~size_t(1)));
            start = end;
        }
    }
    if (table)
    {
        Bytes raw;
        for (Uint32 offset : offsets)
            for (int b = 0; b < 4; ++b) raw.push_back(Uint8(offset >> (8 * b)));
        offsetTable->putUint8Array(raw.data(), Uint32(raw.size()));
    }
    DcmPixelData* pixel = new DcmPixelData(DCM_PixelData);
    pixel->putOriginalRepresentation(syntax, NULL, sequence);
    d->insert(pixel, OFTrue);
}

static DcmPixelData* pixelData(DcmItem* d)
{
    DcmElement* element = NULL;
    if (d->findAndGetElement(DCM_PixelData, element).bad() || !element) return NULL;
    return static_cast<DcmPixelData*>(element);
}

static OFString text(DcmItem* d, const DcmTagKey& key)
{
    OFString value;
    if (d->findAndGetOFString(key, value).bad()) return "(absent)";
    return value;
}

static bool samePixels(DcmItem* d, const Bytes& expected)
{
    const Uint8* bytes = NULL;
    DcmPixelData* pixel = pixelData(d);
    if (!pixel || pixel->getUint8Array(const_cast<Uint8*&>(bytes)).bad() || !bytes) return false;
    if (pixel->getLength() < expected.size()) return false;
    return memcmp(bytes, expected.data(), expected.size()) == 0;
}

static int syntaxNumber(E_TransferSyntax syntax)
{
    return syntax == EXS_JPEGXLLossless ? 110 : syntax == EXS_JPEGXLJPEGRecompression ? 111 : 112;
}

// ---- Decoding -------------------------------------------------------------------

static void decodes(const std::string& name, const Shape& s, E_TransferSyntax syntax, int pieces, bool table,
                    const char* model, bool framesAttribute = true)
{
    std::vector<Bytes> frames, streams;
    for (int f = 0; f < s.frames; ++f)
    {
        frames.push_back(frameBytes(s, f));
        streams.push_back(fake('P', s.rows, s.columns, s.bitsAllocated, s.samples, frames.back().data(), frames.back().size()));
    }
    DcmDataset d;
    describe(&d, s, framesAttribute);
    encapsulate(&d, syntax, streams, pieces, table);
    DcmPixelData* pixel = pixelData(&d);
    CHECK(pixel, "pixel data");
    OFString predicted;
    CHECK(pixel->getDecompressedColorModel(&d, predicted).good() && predicted == model, "predicted colour model");
    const size_t size = frameSize(s);
    for (int f = s.frames - 1; f >= 0; --f)
    {
        Bytes buffer(size + 1 + 16, 0xEE);
        const Uint32 capacity = Uint32(size + (size & 1) + (f % 2 ? 16 : 0));
        Uint32 start = 0;
        OFString decoded;
        CHECK(pixel->getUncompressedFrame(&d, Uint32(f), start, buffer.data(), capacity, decoded).good(), "decode frame");
        CHECK(memcmp(buffer.data(), frames[size_t(f)].data(), size) == 0, "frame samples");
        CHECK(decoded == model, "decoded colour model");
        CHECK(start == Uint32(1 + (f + 1) * pieces), "next fragment");
        CHECK(lastSyntax == syntaxNumber(syntax) && lastSigned == (s.isSigned ? 1 : 0) && lastBitsStored == s.bitsStored,
              "shape given to the library");
    }
    // The codec itself takes a buffer of exactly the frame, odd or not.
    {
        Bytes buffer(size);
        Uint32 start = 0;
        OFString decoded;
        DcmPixelSequence* sequence = NULL;
        CHECK(pixel->getEncapsulatedRepresentation(syntax, NULL, sequence).good() && sequence, "sequence");
        CHECK(DcmCodecList::decodeFrame(DcmXfer(syntax), NULL, sequence, &d, 0, start, buffer.data(), Uint32(size),
                                        decoded).good(), "decode into the frame's own size");
        CHECK(memcmp(buffer.data(), frames[0].data(), size) == 0, "samples in the frame's own size");
    }
    CHECK(d.chooseRepresentation(EXS_LittleEndianExplicit, NULL).good(), "decode");
    CHECK(d.canWriteXfer(EXS_LittleEndianExplicit), "native representation");
    Bytes all;
    for (const Bytes& frame : frames) all.insert(all.end(), frame.begin(), frame.end());
    CHECK(samePixels(&d, all), "identical pixels");
    CHECK(text(&d, DCM_PhotometricInterpretation) == model, "photometric interpretation");
    if (s.samples == 3) CHECK(text(&d, DCM_PlanarConfiguration) == "0", "planar configuration 0");
    if (s.frames > 1) CHECK(text(&d, DCM_NumberOfFrames) == std::to_string(s.frames).c_str(), "number of frames");
    else if (!framesAttribute) CHECK(text(&d, DCM_NumberOfFrames) == "(absent)", "no number of frames added");
    // .111 always comes from a lossy JPEG; .110 and .112 pixels may be lossless.
    CHECK(text(&d, DCM_LossyImageCompression) == (syntax == EXS_JPEGXLJPEGRecompression ? "01" : "(absent)"),
          "lossy image compression");
    std::printf("ok %s\n", name.c_str());
}

// ---- JPEG streams ---------------------------------------------------------------

struct JPEG { Bytes stream; OFString photometric; Bytes reference; OFString referenceModel; };

// A baseline JPEG made by DCMTK's encoder from a synthetic picture, and what
// DCMTK's JPEG decoder makes of it.
static bool makeJPEG(int rows, int columns, int samples, JPEG& jpeg)
{
    Shape s = {rows, columns, 8, 8, samples, false, samples == 3 ? "RGB" : "MONOCHROME2", 0, 1};
    DcmFileFormat file;
    DcmDataset* d = file.getDataset();
    describe(d, s);
    Bytes picture;
    for (int y = 0; y < rows; ++y)
        for (int x = 0; x < columns; ++x)
            for (int c = 0; c < samples; ++c) picture.push_back(Uint8((x * 13 + y * 7 + c * 70) % 256));
    d->putAndInsertUint8Array(DCM_PixelData, picture.data(), Uint32(picture.size()));
    DJ_RPLossy quality(90);
    if (d->chooseRepresentation(EXS_JPEGProcess1, &quality).bad()) return false;
    DcmPixelData* pixel = pixelData(d);
    E_TransferSyntax current = EXS_Unknown;
    const DcmRepresentationParameter* parameter = NULL;
    pixel->getCurrentRepresentationKey(current, parameter);
    DcmPixelSequence* sequence = NULL;
    DcmPixelItem* item = NULL;
    Uint8* bytes = NULL;
    if (current != EXS_JPEGProcess1 || pixel->getEncapsulatedRepresentation(current, parameter, sequence).bad() ||
        sequence->card() != 2 || sequence->getItem(item, 1).bad() || item->getUint8Array(bytes).bad() || !bytes)
        return false;
    jpeg.stream.assign(bytes, bytes + item->getLength());
    jpeg.photometric = text(d, DCM_PhotometricInterpretation);
    // DCMTK's own decoding of that stream, under the stated photometric interpretation.
    DcmDataset reference;
    describe(&reference, s);
    reference.putAndInsertString(DCM_PhotometricInterpretation, jpeg.photometric.c_str());
    encapsulate(&reference, EXS_JPEGProcess1, {jpeg.stream}, 1, false);
    if (reference.chooseRepresentation(EXS_LittleEndianExplicit, NULL).bad()) return false;
    const Uint8* decoded = NULL;
    if (pixelData(&reference)->getUint8Array(const_cast<Uint8*&>(decoded)).bad() || !decoded) return false;
    jpeg.reference.assign(decoded, decoded + size_t(rows) * columns * samples);
    jpeg.referenceModel = text(&reference, DCM_PhotometricInterpretation);
    return true;
}

static void decodesJPEG(const std::string& name, const JPEG& jpeg, int samples, E_TransferSyntax syntax,
                        const char* stated, bool expectReference)
{
    const int rows = 16, columns = 24;
    Shape s = {rows, columns, 8, 8, samples, false, stated, 0, 1};
    DcmDataset d;
    describe(&d, s);
    encapsulate(&d, syntax, {fake('J', rows, columns, 8, samples, jpeg.stream.data(), jpeg.stream.size())}, 1, false);
    DcmPixelData* pixel = pixelData(&d);
    const size_t size = frameSize(s);
    Bytes buffer(size);
    Uint32 start = 0;
    OFString decoded, predicted;
    CHECK(pixel->getDecompressedColorModel(&d, predicted).good(), "predicted colour model");
    CHECK(pixel->getUncompressedFrame(&d, 0, start, buffer.data(), Uint32(size), decoded).good(), "decode frame");
    CHECK(decoded == jpeg.referenceModel && decoded == predicted, "decoded colour model, as predicted");
    CHECK((memcmp(buffer.data(), jpeg.reference.data(), size) == 0) == expectReference, "frame samples");
    CHECK(text(&d, DCM_LossyImageCompression) == "(absent)", "no lossy record before the whole decode");
    CHECK(d.chooseRepresentation(EXS_LittleEndianExplicit, NULL).good(), "decode");
    CHECK(text(&d, DCM_PhotometricInterpretation) == jpeg.referenceModel, "photometric interpretation");
    CHECK(samePixels(&d, jpeg.reference) == expectReference, "pixels");
    CHECK(text(&d, DCM_LossyImageCompression) == "01", "lossy image compression recorded");
    std::printf("ok %s (%s -> %s)\n", name.c_str(), stated, jpeg.referenceModel.c_str());
}

// ---- Refusals -------------------------------------------------------------------

// The dataset refuses to decode, says why, and is as it was.
static void refuses(const std::string& name, DcmDataset& d, E_TransferSyntax syntax, const char* reason, bool calls,
                    Uint32 frameNo = 0)
{
    const OFString photometric = text(&d, DCM_PhotometricInterpretation);
    const OFString frames = text(&d, DCM_NumberOfFrames), planar = text(&d, DCM_PlanarConfiguration);
    const OFString lossy = text(&d, DCM_LossyImageCompression);
    const int before = decodeCalls;
    DcmPixelData* pixel = pixelData(&d);
    CHECK(pixel, "pixel data");
    Bytes buffer(4096);
    Uint32 start = 0;
    OFString decoded;
    const OFCondition frame = pixel->getUncompressedFrame(&d, frameNo, start, buffer.data(), Uint32(buffer.size()), decoded);
    const OFCondition whole = d.chooseRepresentation(EXS_LittleEndianExplicit, NULL);
    CHECK(frame.bad() && whole.bad(), "refused");
    CHECK(whole == EC_CannotChangeRepresentation, "refused as a representation that cannot change");
    if (reason) CHECK(strstr(whole.text(), reason) != NULL, "the reason is given");
    CHECK((decodeCalls > before) == calls, calls ? "the library was asked" : "refused before asking the library");
    CHECK(!d.canWriteXfer(EXS_LittleEndianExplicit) && d.canWriteXfer(syntax), "compressed pixels kept");
    CHECK(text(&d, DCM_PhotometricInterpretation) == photometric && text(&d, DCM_NumberOfFrames) == frames &&
          text(&d, DCM_PlanarConfiguration) == planar && text(&d, DCM_LossyImageCompression) == lossy,
          "attributes unchanged");
    std::printf("ok %s: %s\n", name.c_str(), whole.text());
}

static void refusesStream(const std::string& name, const Shape& s, E_TransferSyntax syntax, const std::vector<Bytes>& streams,
                          const char* reason, bool calls = true)
{
    DcmDataset d;
    describe(&d, s);
    encapsulate(&d, syntax, streams, 1, true);
    refuses(name, d, syntax, reason, calls, Uint32(streams.size() - 1));
}

static Bytes good(const Shape& s, int frame = 0)
{
    const Bytes samples = frameBytes(s, frame);
    return fake('P', s.rows, s.columns, s.bitsAllocated, s.samples, samples.data(), samples.size());
}

static void refusals(const JPEG& colour)
{
    const Shape grey = {6, 5, 8, 8, 1, false, "MONOCHROME2", 0, 1};
    const Bytes ok = good(grey);
    const Bytes unsupported = fake('U', 6, 5, 8, 1, ok.data() + HeaderSize, ok.size() - HeaderSize);
    refusesStream("library-unsupported", grey, EXS_JPEGXLLossless, {unsupported}, "unsupported on purpose");
    refusesStream("library-malformed", grey, EXS_JPEGXL, {Bytes{0xFF, 0x0A, 1, 2, 3, 4}}, "not a test codestream");
    const Shape taller = {8, 5, 8, 8, 1, false, "MONOCHROME2", 0, 1};
    refusesStream("library-mismatch", taller, EXS_JPEGXLLossless, {ok}, "holds 5x6");
    const Shape two = {6, 5, 8, 8, 3, false, "XYB", 0, 2};
    refusesStream("second-frame", two, EXS_JPEGXL, {good(two, 0), fake('U', 6, 5, 8, 3, ok.data(), 2)},
                  "unsupported on purpose");
    refusesStream("empty-fragment", grey, EXS_JPEGXLLossless, {Bytes()}, "empty", false);
    refusesStream("jpeg-in-lossless", {16, 24, 8, 8, 3, false, "RGB", 0, 1}, EXS_JPEGXLLossless,
                  {fake('J', 16, 24, 8, 3, colour.stream.data(), colour.stream.size())}, "JPEG stream");
    refusesStream("jpeg-other-size", {18, 24, 8, 8, 3, false, "YBR_FULL_422", 0, 1}, EXS_JPEGXLJPEGRecompression,
                  {fake('J', 18, 24, 8, 3, colour.stream.data(), colour.stream.size())}, "disagrees with Rows");
    refusesStream("jpeg-garbage", {16, 24, 8, 8, 3, false, "YBR_FULL_422", 0, 1}, EXS_JPEGXLJPEGRecompression,
                  {fake('J', 16, 24, 8, 3, colour.stream.data(), 40)}, "malformed");
    refusesStream("jpeg-in-xyb", {16, 24, 8, 8, 3, false, "XYB", 0, 1}, EXS_JPEGXL,
                  {fake('J', 16, 24, 8, 3, colour.stream.data(), colour.stream.size())}, "XYB frame decoded to a JPEG");
    // Refused before the library is asked.
    refusesStream("bits-32", {6, 5, 32, 32, 1, false, "MONOCHROME2", 0, 1}, EXS_JPEGXLLossless, {ok}, "Bits Allocated", false);
    refusesStream("palette", {6, 5, 8, 8, 1, false, "PALETTE COLOR", 0, 1}, EXS_JPEGXLLossless, {ok}, "MONOCHROME", false);
    refusesStream("ybr-lossless", {6, 5, 8, 8, 3, false, "YBR_FULL", 0, 1}, EXS_JPEGXLLossless, {ok}, "RGB", false);
    refusesStream("recompression-16", {6, 5, 16, 12, 1, false, "MONOCHROME2", 0, 1}, EXS_JPEGXLJPEGRecompression,
                  {ok}, "8-bit", false);
    refusesStream("signed-colour", {6, 5, 8, 8, 3, true, "RGB", 0, 1}, EXS_JPEGXL, {ok}, "unsigned", false);

    std::string name = "small-buffer";
    DcmDataset d;
    describe(&d, grey);
    encapsulate(&d, EXS_JPEGXLLossless, {ok}, 1, false);
    DcmPixelSequence* sequence = NULL;
    CHECK(pixelData(&d)->getEncapsulatedRepresentation(EXS_JPEGXLLossless, NULL, sequence).good(), "sequence");
    Bytes buffer(frameSize(grey));
    Uint32 start = 0;
    OFString decoded;
    const int before = decodeCalls;
    CHECK(DcmCodecList::decodeFrame(DcmXfer(EXS_JPEGXLLossless), NULL, sequence, &d, 0, start, buffer.data(),
                                    Uint32(buffer.size() - 1), decoded).bad() && decodeCalls == before,
          "a buffer smaller than the frame is refused before the library is asked");
    std::printf("ok %s\n", name.c_str());
}

// ---- Encoding -------------------------------------------------------------------

// Native samples as stored: the frame's samples in the dataset's planar
// configuration, the bits above Bits Stored set to garbage when `noisy`.
static Bytes stored(const Shape& s, bool noisy)
{
    Bytes all;
    const size_t n = size_t(s.rows) * s.columns;
    const size_t width = size_t(s.bitsAllocated / 8);
    for (int f = 0; f < s.frames; ++f)
    {
        Bytes frame = frameBytes(s, f);
        if (noisy && s.bitsAllocated == 16 && s.bitsStored < 16)
            for (size_t i = 0; i < frame.size() / 2; ++i)
            {
                Uint16 v = Uint16(frame[2 * i] | (frame[2 * i + 1] << 8));
                v = Uint16((v & ((1u << s.bitsStored) - 1)) | (i % 3 == 0 ? 0xA000u & ~((1u << s.bitsStored) - 1) : 0));
                frame[2 * i] = Uint8(v); frame[2 * i + 1] = Uint8(v >> 8);
            }
        if (s.samples == 3 && s.planar == 1)
        {
            Bytes planar(frame.size());
            for (size_t i = 0; i < n; ++i)
                for (size_t c = 0; c < 3; ++c)
                    memcpy(&planar[(c * n + i) * width], &frame[(i * 3 + c) * width], width);
            frame = planar;
        }
        all.insert(all.end(), frame.begin(), frame.end());
    }
    return all;
}

static void putNative(DcmItem* d, const Shape& s, const Bytes& bytes)
{
    if (s.bitsAllocated == 8)
        d->putAndInsertUint8Array(DCM_PixelData, bytes.data(), Uint32(bytes.size()));
    else
    {
        std::vector<Uint16> words(bytes.size() / 2);
        for (size_t i = 0; i < words.size(); ++i) words[i] = Uint16(bytes[2 * i] | (bytes[2 * i + 1] << 8));
        d->putAndInsertUint16Array(DCM_PixelData, words.data(), Uint32(words.size()));
    }
}

static void encodes(const std::string& name, const Shape& s, const std::string& directory, bool noisy,
                    const DcmRepresentationParameter* parameter, const char* lossy)
{
    DcmFileFormat file;
    DcmDataset* d = file.getDataset();
    describe(d, s);
    if (lossy) d->putAndInsertString(DCM_LossyImageCompression, lossy);
    putNative(d, s, stored(s, noisy));
    Bytes expected;
    for (int f = 0; f < s.frames; ++f) { Bytes frame = frameBytes(s, f); expected.insert(expected.end(), frame.begin(), frame.end()); }
    const int before = encodeCalls;
    CHECK(d->chooseRepresentation(EXS_JPEGXLLossless, parameter).good(), "encode");
    CHECK(encodeCalls - before == s.frames, "one call per frame");
    CHECK(d->canWriteXfer(EXS_JPEGXLLossless), "encoded representation");
    DcmPixelData* pixel = pixelData(d);
    E_TransferSyntax current = EXS_Unknown;
    const DcmRepresentationParameter* key = NULL;
    pixel->getCurrentRepresentationKey(current, key);
    DcmPixelSequence* sequence = NULL;
    CHECK(current == EXS_JPEGXLLossless && pixel->getEncapsulatedRepresentation(current, key, sequence).good() && sequence,
          "sequence");
    CHECK(sequence->card() == unsigned(s.frames + 1), "one fragment per frame and an offset table");
    DcmPixelItem* item = NULL;
    Uint8* bytes = NULL;
    CHECK(sequence->getItem(item, 0).good() && item->getLength() == Uint32(4 * s.frames), "a filled offset table");
    for (int f = 1; f <= s.frames; ++f)
    {
        CHECK(sequence->getItem(item, Uint32(f)).good() && item->getUint8Array(bytes).good() && bytes, "fragment");
        CHECK((item->getLength() & 1) == 0 && bytes[0] == 0xFF && bytes[1] == 0x0A, "an even fragment opening a codestream");
    }
    CHECK(text(d, DCM_LossyImageCompression) == (lossy ? lossy : "(absent)"), "lossy image compression as it was");
    if (s.samples == 3) CHECK(text(d, DCM_PlanarConfiguration) == "0", "planar configuration 0");

    const std::string path = directory + "/" + name + ".dcm";
    CHECK(file.saveFile(path.c_str(), EXS_JPEGXLLossless).good(), "save");
    CHECK(d->chooseRepresentation(EXS_LittleEndianExplicit, NULL).good(), "decode in memory");
    CHECK(samePixels(d, expected), "identical pixels in memory");

    DcmFileFormat loaded;
    CHECK(loaded.loadFile(path.c_str()).good(), "load");
    DcmDataset* e = loaded.getDataset();
    CHECK(e->getOriginalXfer() == EXS_JPEGXLLossless, "stored syntax");
    const size_t size = frameSize(s);
    Bytes buffer(size + 1);
    const int last = s.frames - 1;
    Uint32 start = 0;
    OFString model;
    CHECK(pixelData(e)->getUncompressedFrame(e, Uint32(last), start, buffer.data(), Uint32(size + (size & 1)), model).good(),
          "decode the last frame");
    CHECK(memcmp(buffer.data(), expected.data() + size * size_t(last), size) == 0, "last frame samples");
    CHECK(e->chooseRepresentation(EXS_LittleEndianExplicit, NULL).good(), "decode the file");
    CHECK(samePixels(e, expected), "identical pixels through a file");
    CHECK(text(e, DCM_PhotometricInterpretation) == s.photometric, "photometric interpretation kept");
    std::printf("ok %s\n", name.c_str());
}

// Not encoded: EC_CannotChangeRepresentation, the native pixels kept.
static void notEncoded(const std::string& name, const Shape& s, bool asksLibrary, int highBit = -1)
{
    DcmDataset d;
    describe(&d, s);
    if (highBit >= 0) d.putAndInsertUint16(DCM_HighBit, Uint16(highBit));
    const Bytes native = stored(s, false);
    putNative(&d, s, native);
    const int before = encodeCalls;
    const OFCondition result = d.chooseRepresentation(EXS_JPEGXLLossless, NULL);
    CHECK(result == EC_CannotChangeRepresentation, "refused as a representation that cannot change");
    CHECK((encodeCalls > before) == asksLibrary, asksLibrary ? "the library was asked" : "refused before asking the library");
    CHECK(!d.canWriteXfer(EXS_JPEGXLLossless) && d.canWriteXfer(EXS_LittleEndianExplicit), "native pixels kept");
    CHECK(samePixels(&d, native), "pixels unchanged");
    std::printf("ok %s: %s\n", name.c_str(), result.text());
}

// A Number of Frames whose product with a frame of about 11.8 GB wraps, modulo
// 2^64, to the 512 bytes the pixel data holds: refused by length before the
// library sees a byte.
static void framesThatWrap()
{
    std::string name = "encode-frames-wrap";
    DcmDataset d;
    describe(&d, {60104, 65362, 8, 8, 3, false, "RGB", 0, 1});
    d.putAndInsertString(DCM_NumberOfFrames, "1565199712");
    const Bytes native(512, 7);
    d.putAndInsertUint8Array(DCM_PixelData, native.data(), Uint32(native.size()));
    const int before = encodeCalls;
    const OFCondition result = d.chooseRepresentation(EXS_JPEGXLLossless, NULL);
    CHECK(result == EC_CannotChangeRepresentation, "refused as a representation that cannot change");
    CHECK(strstr(result.text(), "shorter than its frames") != NULL, "the reason is given");
    CHECK(encodeCalls == before, "refused before asking the library");
    CHECK(!d.canWriteXfer(EXS_JPEGXLLossless) && d.canWriteXfer(EXS_LittleEndianExplicit), "native pixels kept");
    CHECK(samePixels(&d, native), "pixels unchanged");
    std::printf("ok %s: %s\n", name.c_str(), result.text());
}

static void coding()
{
    std::string name = "coding";
    struct Pair { E_TransferSyntax from, to; bool expected; };
    const Pair pairs[] = {
        {EXS_LittleEndianExplicit, EXS_JPEGXLLossless, true}, {EXS_LittleEndianImplicit, EXS_JPEGXLLossless, true},
        {EXS_LittleEndianExplicit, EXS_JPEGXLJPEGRecompression, false}, {EXS_LittleEndianExplicit, EXS_JPEGXL, false},
        {EXS_JPEGXLLossless, EXS_LittleEndianExplicit, true}, {EXS_JPEGXLJPEGRecompression, EXS_LittleEndianImplicit, true},
        {EXS_JPEGXL, EXS_BigEndianExplicit, true}, {EXS_JPEGXLLossless, EXS_JPEGXL, false},
        {EXS_JPEGXL, EXS_JPEGXLLossless, false}, {EXS_JPEG2000LosslessOnly, EXS_JPEGXLLossless, false},
    };
    for (const Pair& pair : pairs)
        CHECK(DcmCodecList::canChangeCoding(pair.from, pair.to) == pair.expected, DcmXfer(pair.to).getXferName());
    std::printf("ok coding\n");
}

// ---- Registration ---------------------------------------------------------------

static void unregistered()
{
    std::string name = "unregistered";
    CHECK(!IsiXJPEGXLRegistration::isRegistered() &&
          !DcmCodecList::canChangeCoding(EXS_JPEGXLLossless, EXS_LittleEndianExplicit), "nothing registered");
    const Shape grey = {6, 5, 8, 8, 1, false, "MONOCHROME2", 0, 1};
    DcmDataset d;
    describe(&d, grey);
    encapsulate(&d, EXS_JPEGXLLossless, {good(grey)}, 1, true);
    refuses("unregistered-decoder", d, EXS_JPEGXLLossless, NULL, false);
    notEncoded("unregistered-encoder", grey, false);
    const IsiXJPEGXLCodecFunctions incomplete = {NULL, stubEncode, stubRelease};
    CHECK(IsiXJPEGXLRegistration::registerCodecs(incomplete) == EC_IllegalParameter &&
          !IsiXJPEGXLRegistration::isRegistered(), "a table without its decoder is refused");
    std::printf("ok unregistered\n");
}

// The same stream with a JFIF APP0 segment after SOI, unless it has one.
static Bytes withJFIF(const Bytes& stream)
{
    if (HorosJPEGStreamMarkedColour(stream.data(), stream.size()) == HorosJPEGMarkedYCbCr) return stream;
    static const Uint8 app0[] = {0xFF, 0xE0, 0x00, 0x10, 'J', 'F', 'I', 'F', 0x00, 0x01, 0x01, 0x00, 0x00, 0x01, 0x00,
                                 0x01, 0x00, 0x00};
    Bytes marked(stream.begin(), stream.begin() + 2);
    marked.insert(marked.end(), app0, app0 + sizeof app0);
    marked.insert(marked.end(), stream.begin() + 2, stream.end());
    return marked;
}

static void run(const std::string& directory)
{
    std::string name = "main";
    DJDecoderRegistration::registerCodecs();
    DJEncoderRegistration::registerCodecs();

    unregistered();
    CHECK(IsiXJPEGXLRegistration::registerCodecs(stubs).good() && IsiXJPEGXLRegistration::isRegistered(), "registered");
    const IsiXJPEGXLCodecFunctions second = {failingDecode, stubEncode, stubRelease};
    CHECK(IsiXJPEGXLRegistration::registerCodecs(second).good(), "registering again");
    coding();

    decodes("grey8-odd-3f-table", {5, 7, 8, 8, 1, false, "MONOCHROME2", 0, 3}, EXS_JPEGXLLossless, 1, true, "MONOCHROME2");
    decodes("grey8-odd-3f-no-table", {5, 7, 8, 8, 1, false, "MONOCHROME2", 0, 3}, EXS_JPEGXLLossless, 1, false, "MONOCHROME2");
    decodes("grey8-split-table", {9, 11, 8, 8, 1, false, "MONOCHROME2", 0, 3}, EXS_JPEGXL, 3, true, "MONOCHROME2");
    decodes("grey8-split-no-table", {9, 11, 8, 8, 1, false, "MONOCHROME2", 0, 3}, EXS_JPEGXL, 2, false, "MONOCHROME2");
    decodes("grey8-split-single", {9, 11, 8, 8, 1, false, "MONOCHROME1", 0, 1}, EXS_JPEGXLLossless, 3, false, "MONOCHROME1", false);
    decodes("grey16", {4, 6, 16, 16, 1, false, "MONOCHROME2", 0, 2}, EXS_JPEGXLLossless, 1, true, "MONOCHROME2");
    decodes("signed12", {3, 5, 16, 12, 1, true, "MONOCHROME2", 0, 2}, EXS_JPEGXLLossless, 1, false, "MONOCHROME2");
    decodes("signed8", {3, 5, 8, 8, 1, true, "MONOCHROME2", 0, 1}, EXS_JPEGXL, 1, false, "MONOCHROME2");
    decodes("rgb8-planar1", {3, 5, 8, 8, 3, false, "RGB", 1, 2}, EXS_JPEGXLLossless, 1, true, "RGB");
    decodes("rgb16", {3, 4, 16, 12, 3, false, "RGB", 0, 1}, EXS_JPEGXLLossless, 1, false, "RGB");
    decodes("xyb", {4, 4, 8, 8, 3, false, "XYB", 0, 1}, EXS_JPEGXL, 1, false, "RGB", false);
    decodes("recompression-pixels", {4, 6, 8, 8, 1, false, "MONOCHROME2", 0, 1}, EXS_JPEGXLJPEGRecompression, 1, false,
            "MONOCHROME2", false);

    JPEG colour, grey;
    name = "jpeg";
    CHECK(makeJPEG(16, 24, 3, colour) && makeJPEG(16, 24, 1, grey), "JPEG fixtures from DCMTK's encoder");
    CHECK(colour.photometric.compare(0, 4, "YBR_") == 0 && colour.referenceModel == "RGB", "DCMTK's colour JPEG is YBR");
    decodesJPEG("jpeg-111-colour", colour, 3, EXS_JPEGXLJPEGRecompression, colour.photometric.c_str(), true);
    decodesJPEG("jpeg-112-colour", colour, 3, EXS_JPEGXL, colour.photometric.c_str(), true);
    decodesJPEG("jpeg-111-grey", grey, 1, EXS_JPEGXLJPEGRecompression, "MONOCHROME2", true);
    // Labelled RGB, marked JFIF: converted while UseJPEGColorSpace is on, as the JPEG it came from would be.
    JPEG marked = colour;
    marked.stream = withJFIF(colour.stream);
    CHECK(HorosJPEGStreamMarkedColour(marked.stream.data(), marked.stream.size()) == HorosJPEGMarkedYCbCr, "JFIF marker");
    decodesJPEG("jpeg-111-jfif-under-rgb", marked, 3, EXS_JPEGXLJPEGRecompression, "RGB", true);
    HorosJPEGMarkersDecideColour().store(false);
    decodesJPEG("jpeg-111-jfif-under-rgb-policy-off", marked, 3, EXS_JPEGXLJPEGRecompression, "RGB", false);
    HorosJPEGMarkersDecideColour().store(true);

    refusals(colour);

    encodes("encode-grey8-odd", {5, 7, 8, 8, 1, false, "MONOCHROME2", 0, 3}, directory, false, NULL, NULL);
    const IsiXJPEGXLRepresentationParameter lossless;
    encodes("encode-grey16-parameter", {4, 6, 16, 16, 1, false, "MONOCHROME2", 0, 2}, directory, false, &lossless, "01");
    encodes("encode-signed12-noisy", {3, 5, 16, 12, 1, true, "MONOCHROME2", 0, 2}, directory, true, NULL, "00");
    encodes("encode-unsigned12-noisy", {3, 5, 16, 12, 1, false, "MONOCHROME1", 0, 1}, directory, true, NULL, NULL);
    encodes("encode-signed8", {3, 5, 8, 8, 1, true, "MONOCHROME2", 0, 1}, directory, false, NULL, NULL);
    encodes("encode-rgb8-planar1", {3, 5, 8, 8, 3, false, "RGB", 1, 2}, directory, false, NULL, NULL);
    encodes("encode-rgb8", {4, 4, 8, 8, 3, false, "RGB", 0, 1}, directory, false, NULL, NULL);
    notEncoded("encode-rgb16", {3, 4, 16, 12, 3, false, "RGB", 0, 1}, false);
    notEncoded("encode-ybr", {3, 4, 8, 8, 3, false, "YBR_FULL", 0, 1}, false);
    notEncoded("encode-palette", {3, 4, 8, 8, 1, false, "PALETTE COLOR", 0, 1}, false);
    notEncoded("encode-high-bit", {3, 4, 16, 12, 1, false, "MONOCHROME2", 0, 1}, false, 15);
    framesThatWrap();
    refuseEncoding = true;
    notEncoded("encode-library-refuses", {3, 4, 8, 8, 1, false, "MONOCHROME2", 0, 2}, true);
    refuseEncoding = false;

    IsiXJPEGXLRegistration::cleanup();
    name = "cleanup";
    CHECK(!IsiXJPEGXLRegistration::isRegistered() &&
          !DcmCodecList::canChangeCoding(EXS_JPEGXLLossless, EXS_LittleEndianExplicit) &&
          !DcmCodecList::canChangeCoding(EXS_LittleEndianExplicit, EXS_JPEGXLLossless), "removed");
    IsiXJPEGXLRegistration::cleanup();
    CHECK(IsiXJPEGXLRegistration::registerCodecs(stubs).good(), "registered again after cleanup");
    decodes("after-cleanup", {5, 7, 8, 8, 1, false, "MONOCHROME2", 0, 1}, EXS_JPEGXLLossless, 1, false, "MONOCHROME2");
    IsiXJPEGXLRegistration::cleanup();
    std::printf("ok cleanup\n");

    DJDecoderRegistration::cleanup();
    DJEncoderRegistration::cleanup();
    name = "buffers";
    CHECK(allocations > 0 && allocations == releases, "every buffer the library allocated was given back");
    std::printf("%d decodes, %d encodes, %d buffers given back\n", decodeCalls, encodeCalls, releases);
}

int main(int argc, char** argv)
{
    if (argc < 2) return 2;
    run(argv[1]);
    std::printf("%d failures\n", failures);
    return failures ? 1 : 0;
}
'''

with tempfile.TemporaryDirectory(prefix='isix-jpegxl-codec-') as work:
    work = Path(work)
    (work / 'driver.cpp').write_text(driver)
    adapters = ROOT / 'Horos/Sources/Adapters/DCMTK'
    built = subprocess.run(['xcrun', 'clang++', '-std=c++17', '-g', '-fsanitize=address,undefined',
                            '-fno-sanitize-recover=undefined', '-Wall', '-Wno-unused-parameter',
                            *flags[:2], '-I' + str(adapters),
                            str(work / 'driver.cpp'), str(adapters / 'IsiXJPEGXLCodec.cpp'),
                            *flags[2:], '-o', str(work / 'driver')], capture_output=True, text=True, timeout=600)
    if built.returncode:
        print(built.stderr[-6000:])
        print('FAIL: the codec or its driver does not compile against the build\'s DCMTK')
        raise SystemExit(1)
    output = work / 'files'
    output.mkdir()
    try:
        result = subprocess.run([str(work / 'driver'), str(output)], capture_output=True, text=True, timeout=300)
    except subprocess.TimeoutExpired:
        print('FAIL: the driver did not end within 300 s')
        raise SystemExit(1)
    print(result.stdout, end='')
    if result.returncode or 'runtime error' in result.stderr or 'AddressSanitizer' in result.stderr:
        print(result.stderr[-6000:], end='')
        print('FAIL: the driver exited with %d' % result.returncode)
        raise SystemExit(1)
print('PASS')
