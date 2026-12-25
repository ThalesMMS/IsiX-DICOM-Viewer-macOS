#!/usr/bin/env python3
"""The frames of one compressed file decode side by side, and to the same pixels.

A compressed series is decoded on every processor. All the frames of a
multiframe file share one parsed file and one lock, and the lock used to cover
the whole decode: the processors queued and one worked. It covers now what
DCMTK looks up in the parsed file, and each frame decodes from a header and
fragments of its own.

The driver builds multiframe files with the host's DCMTK - grey and colour,
JPEG Baseline, JPEG Lossless, JPEG-LS, JPEG 2000 and RLE, one fragment per
frame or two with an empty offset table, with a header that contradicts the
frames, with one stream that lacks its end marker, whose frame alone is empty -
and reads each with the reader DCMPix uses:
its frames in order, then all of them at once, twice, from one freshly parsed
object. Both must give the same bytes, and the pixels the file was built from:
exactly in the lossless syntaxes, closely in JPEG Baseline.

Then it times a JPEG 2000 file of 512 x 512 frames, in order, at once, and as
the same frames in separate files read at once. On four processors or more, at
once must take less than 0.7 of the time in order: with the lock over the
decode it takes as long.

Usage: python test-multiframe-parallel-decode.py PRODUCTS_DIR
       PRODUCTS_DIR is build/Build/Products/Debug, of a build that left its DCMTK
"""
from pathlib import Path
import subprocess
import sys
import tempfile
sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from horos_reader import compile_reader, missing

if len(sys.argv) < 2:
    print('skipped: needs the dataset model and DCMTK of the Debug build: PRODUCTS_DIR', file=sys.stderr)
    raise SystemExit(2)
products = Path(sys.argv[1]).resolve()
why = missing(products)
if why:
    print('skipped: %s: PRODUCTS_DIR' % why, file=sys.stderr)
    raise SystemExit(2)

program = r'''
#import <Foundation/Foundation.h>
#import <DCM/DCM.h>
#import "HorosDCMTKObject.h"
#undef verify
#include <dcmtk/dcmdata/dctk.h>
#include <dcmtk/dcmjpeg/djrploss.h>
#include <dcmtk/dcmjpeg/djrplol.h>
#include "HorosDICOMRepresentation.h"
#include <atomic>
#include <vector>
extern "C" void HorosTestRegisterDecoders(void);

enum Variant { Plain, TwoFragments, GreySaysRGB, EightBitsInSixteen, ThirdFrameWithoutItsEnd };
struct Shape { Uint16 columns, rows, samples, bits; int frames; };
struct Case { const char *name; E_TransferSyntax xfer; Shape shape; Variant variant; int tolerance; };

static std::vector<Uint8> picture(const Shape &shape, bool noisy)
{
    // Each frame and each sample differs, so that one taken for another shows.
    std::vector<Uint8> pixels;
    unsigned seed = 1;
    for (int f = 0; f < shape.frames; f++)
        for (int y = 0; y < shape.rows; y++)
            for (int x = 0; x < shape.columns; x++)
                for (int s = 0; s < shape.samples; s++)
                {
                    seed = seed * 1103515245u + 12345u;
                    const unsigned value = 20 + 2 * x + y + 30 * s + 5 * f + (noisy ? (seed >> 16) % 24 : 0);
                    pixels.push_back((Uint8) value);
                    if (shape.bits > 8) pixels.push_back((Uint8) ((value >> 8) & 0x0F));
                }
    return pixels;
}

static BOOL refragment(DcmDataset *dataset, E_TransferSyntax xfer, Variant variant)
{
    DcmElement *element = NULL;
    DcmPixelSequence *sequence = NULL;
    if (dataset->findAndGetElement(DCM_PixelData, element).bad()) return NO;
    DcmPixelData *pixels = static_cast<DcmPixelData *>(element);
    E_TransferSyntax current = EXS_Unknown;
    const DcmRepresentationParameter *parameter = NULL;
    pixels->getCurrentRepresentationKey(current, parameter);
    if (pixels->getEncapsulatedRepresentation(xfer, parameter, sequence).bad() || !sequence) return NO;
    DcmPixelSequence *made = new DcmPixelSequence(DCM_PixelSequenceTag);
    made->insert(new DcmPixelItem(DCM_PixelItemTag));
    for (unsigned long i = 1; i < sequence->card(); i++)
    {
        DcmPixelItem *item = NULL;
        Uint8 *bytes = NULL;
        if (sequence->getItem(item, i).bad() || item->getUint8Array(bytes).bad()) return NO;
        Uint32 length = item->getLength(), half = (length / 4) * 2;
        if (variant == ThirdFrameWithoutItsEnd && i == 3) length -= bytes[length - 1] ? 2 : 4; // FF D9, or FF D9 00 and what is before
        const Uint32 cut = variant == TwoFragments ? half : length;
        DcmPixelItem *part = new DcmPixelItem(DCM_PixelItemTag);
        part->putUint8Array(bytes, cut);
        made->insert(part);
        if (cut == length) continue;
        part = new DcmPixelItem(DCM_PixelItemTag);
        part->putUint8Array(bytes + cut, length - cut);
        made->insert(part);
    }
    DcmPixelData *replacement = new DcmPixelData(DCM_PixelData);
    replacement->putOriginalRepresentation(xfer, NULL, made);
    return dataset->insert(replacement, OFTrue).good();
}

static BOOL write(const Case &c, const Shape &shape, const Uint8 *pixels, size_t length, NSString *path)
{
    DcmFileFormat file;
    DcmDataset *dataset = file.getDataset();
    char uid[100];
    dataset->putAndInsertString(DCM_SOPClassUID, UID_SecondaryCaptureImageStorage);
    dataset->putAndInsertString(DCM_SOPInstanceUID, dcmGenerateUniqueIdentifier(uid, SITE_INSTANCE_UID_ROOT));
    dataset->putAndInsertString(DCM_StudyInstanceUID, dcmGenerateUniqueIdentifier(uid, SITE_STUDY_UID_ROOT));
    dataset->putAndInsertString(DCM_SeriesInstanceUID, dcmGenerateUniqueIdentifier(uid, SITE_SERIES_UID_ROOT));
    dataset->putAndInsertString(DCM_Modality, "OT");
    dataset->putAndInsertUint16(DCM_Rows, shape.rows);
    dataset->putAndInsertUint16(DCM_Columns, shape.columns);
    dataset->putAndInsertUint16(DCM_SamplesPerPixel, shape.samples);
    dataset->putAndInsertString(DCM_PhotometricInterpretation, shape.samples == 3 ? "RGB" : "MONOCHROME2");
    if (shape.samples == 3) dataset->putAndInsertUint16(DCM_PlanarConfiguration, 0);
    if (shape.frames > 1) dataset->putAndInsertString(DCM_NumberOfFrames, [[NSString stringWithFormat: @"%d", shape.frames] UTF8String]);
    dataset->putAndInsertUint16(DCM_BitsAllocated, shape.bits > 8 ? 16 : 8);
    dataset->putAndInsertUint16(DCM_BitsStored, shape.bits);
    dataset->putAndInsertUint16(DCM_HighBit, shape.bits - 1);
    dataset->putAndInsertUint16(DCM_PixelRepresentation, 0);
    OFCondition result = shape.bits > 8
        ? dataset->putAndInsertUint16Array(DCM_PixelData, (const Uint16 *) pixels, (unsigned long) length / 2)
        : dataset->putAndInsertUint8Array(DCM_PixelData, pixels, (unsigned long) length);

    DJ_RPLossy lossy(95);
    DJ_RPLossless lossless;
    const DcmRepresentationParameter *parameters = c.xfer == EXS_JPEGProcess1 ? (const DcmRepresentationParameter *) &lossy
        : (c.xfer == EXS_JPEGProcess14SV1 ? (const DcmRepresentationParameter *) &lossless : NULL);
    if (result.good()) result = HorosChooseDICOMRepresentation(file, c.xfer, parameters, c.xfer == EXS_JPEGProcess1 ? 1 : 0);
    if (result.good() && (c.variant == TwoFragments || c.variant == ThirdFrameWithoutItsEnd) && !refragment(dataset, c.xfer, c.variant))
        return NO;
    if (c.variant == GreySaysRGB) dataset->putAndInsertString(DCM_PhotometricInterpretation, "RGB");
    if (c.variant == EightBitsInSixteen) dataset->putAndInsertUint16(DCM_BitsAllocated, 16);
    if (result.good()) result = file.saveFile(path.fileSystemRepresentation, c.xfer);
    if (result.bad()) fprintf(stderr, "%s not written: %s\n", c.name, result.text());
    return result.good();
}

static DCMPixelDataAttribute *open(NSString *path, DCMObject **object)
{
    *object = [HorosDCMTKObject objectWithContentsOfFile: path];
    return (DCMPixelDataAttribute *) [*object attributeWithName: @"PixelData"];
}

static NSArray *atOnce(size_t count, NSData *(^frame)(size_t))
{
    std::vector<NSData *> found(count, (NSData *) nil);
    NSData **slots = found.data();
    dispatch_apply(count, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^(size_t i) {
        @autoreleasepool { slots[i] = [frame(i) retain]; }
    });
    NSMutableArray *frames = [NSMutableArray array];
    for (NSData *data : found) { [frames addObject: data ?: [NSData data]]; [data release]; }
    return frames;
}

static int failures = 0;
#define FAIL(...) do { printf("FAIL: " __VA_ARGS__); printf("\n"); failures++; } while (0)

int main(int argc, char **argv) { @autoreleasepool {
    HorosTestRegisterDecoders();
    NSString *folder = [NSString stringWithUTF8String: argv[1]];
    const Shape grey8 = {40, 33, 1, 8, 24}, grey12 = {40, 33, 1, 12, 24}, colour = {40, 33, 3, 8, 24};
    const Case cases[] = {
        {"jpeg-baseline", EXS_JPEGProcess1, grey8, Plain, 6},
        {"jpeg-lossless", EXS_JPEGProcess14SV1, grey12, Plain, 0},
        {"jpeg-lossless-colour", EXS_JPEGProcess14SV1, colour, Plain, 0},
        {"jpeg-ls", EXS_JPEGLSLossless, grey12, Plain, 0},
        {"jpeg-2000", EXS_JPEG2000LosslessOnly, grey12, Plain, 0},
        {"jpeg-2000-colour", EXS_JPEG2000LosslessOnly, colour, Plain, 0},
        {"rle", EXS_RLELossless, grey12, Plain, 0},
        {"rle-colour", EXS_RLELossless, colour, Plain, 0},
        {"jpeg-lossless-two-fragments", EXS_JPEGProcess14SV1, grey12, TwoFragments, 0},
        {"jpeg-ls-two-fragments", EXS_JPEGLSLossless, grey12, TwoFragments, 0},
        {"jpeg-2000-two-fragments", EXS_JPEG2000LosslessOnly, grey12, TwoFragments, 0},
        {"jpeg-lossless-grey-says-rgb", EXS_JPEGProcess14SV1, grey8, GreySaysRGB, 0},
        {"jpeg-lossless-eight-in-sixteen", EXS_JPEGProcess14SV1, grey8, EightBitsInSixteen, 0},
        {"jpeg-baseline-without-its-end", EXS_JPEGProcess1, grey8, ThirdFrameWithoutItsEnd, 6} };
    int frames = 0;
    for (const Case &c : cases)
    {
        @autoreleasepool {
            const std::vector<Uint8> pixels = picture(c.shape, false);
            const size_t frameSize = pixels.size() / c.shape.frames;
            NSString *path = [folder stringByAppendingPathComponent: [NSString stringWithFormat: @"%s.dcm", c.name]];
            if (!write(c, c.shape, pixels.data(), pixels.size(), path)) { FAIL("%s is not written", c.name); continue; }
            DCMObject *object = nil, *shared = nil;
            DCMPixelDataAttribute *attribute = open(path, &object);
            NSMutableArray *ordered = [NSMutableArray array];
            for (int f = 0; f < c.shape.frames; f++) [ordered addObject: [attribute decodeFrameAtIndex: f] ?: [NSData data]];
            DCMPixelDataAttribute *sharedAttribute = open(path, &shared);
            const int count = c.shape.frames;
            NSArray *parallel = atOnce(2 * count, ^NSData *(size_t i) { return [sharedAttribute decodeFrameAtIndex: (int) (i % count)]; });
            unsigned long digest = 5381;
            for (NSUInteger i = 0; i < parallel.count; i++)
                if (![parallel[i] isEqual: ordered[i % count]]) FAIL("%s frame %d read with the others is not the frame read in order", c.name, (int) (i % count));
            for (int f = 0; f < count; f++)
            {
                NSData *data = ordered[f];
                frames++;
                for (NSUInteger i = 0; i < data.length; i++) digest = digest * 33 + ((const Uint8 *) data.bytes)[i];
                if (c.variant == ThirdFrameWithoutItsEnd && f == 2)
                {
                    if (data.length) FAIL("%s frame %d is a picture of a stream cut short", c.name, f);
                    continue;
                }
                if (data.length != frameSize) { FAIL("%s frame %d: %lu bytes, %lu expected", c.name, f, (unsigned long) data.length, (unsigned long) frameSize); continue; }
                const Uint8 *decoded = (const Uint8 *) data.bytes;
                // DCMTK's lossy encoder stores a grey image from its lowest value.
                int shift = 0, worst = 0;
                if (c.tolerance)
                {
                    int lowest = 255, lowestDecoded = 255;
                    for (size_t i = 0; i < frameSize; i++)
                    {
                        lowest = MIN(lowest, (int) pixels[f * frameSize + i]);
                        lowestDecoded = MIN(lowestDecoded, (int) decoded[i]);
                    }
                    shift = lowest - lowestDecoded;
                }
                for (size_t i = 0; i < frameSize; i++) worst = MAX(worst, abs((int) decoded[i] + shift - (int) pixels[f * frameSize + i]));
                if (worst > c.tolerance) FAIL("%s frame %d differs by %d, at most %d allowed", c.name, f, worst, c.tolerance);
            }
            printf("digest %s %016lx\n", c.name, digest);
        }
    }

    @autoreleasepool {
        const Case timed = {"timed", EXS_JPEG2000LosslessOnly, {512, 512, 1, 12, 48}, Plain, 0};
        Shape one = timed.shape;
        one.frames = 1;
        const std::vector<Uint8> pixels = picture(timed.shape, true);
        const size_t frameSize = pixels.size() / timed.shape.frames;
        NSString *path = [folder stringByAppendingPathComponent: @"timed.dcm"];
        NSMutableArray *paths = [NSMutableArray array];
        BOOL written = write(timed, timed.shape, pixels.data(), pixels.size(), path);
        for (int f = 0; f < timed.shape.frames; f++)
        {
            [paths addObject: [folder stringByAppendingPathComponent: [NSString stringWithFormat: @"timed-%d.dcm", f]]];
            written = written && write(timed, one, pixels.data() + f * frameSize, frameSize, paths[f]);
        }
        if (!written) FAIL("the timed files are not written");
        double inOrder = 1e9, together = 1e9, separate = 1e9;
        for (int round = 0; round < 3 && written; round++) @autoreleasepool {
            DCMObject *object = nil;
            CFAbsoluteTime start = CFAbsoluteTimeGetCurrent();
            DCMPixelDataAttribute *attribute = open(path, &object);
            for (int f = 0; f < timed.shape.frames; f++) @autoreleasepool { [attribute decodeFrameAtIndex: f]; }
            inOrder = MIN(inOrder, CFAbsoluteTimeGetCurrent() - start);
            start = CFAbsoluteTimeGetCurrent();
            DCMPixelDataAttribute *shared = open(path, &object);
            NSArray *found = atOnce(timed.shape.frames, ^NSData *(size_t i) { return [shared decodeFrameAtIndex: (int) i]; });
            together = MIN(together, CFAbsoluteTimeGetCurrent() - start);
            for (int f = 0; f < timed.shape.frames; f++)
                if ([found[f] length] != frameSize || memcmp([found[f] bytes], pixels.data() + f * frameSize, frameSize))
                    FAIL("timed frame %d is not the frame written", f);
            start = CFAbsoluteTimeGetCurrent();
            atOnce(timed.shape.frames, ^NSData *(size_t i) { DCMObject *own = nil; return [open(paths[i], &own) decodeFrameAtIndex: 0]; });
            separate = MIN(separate, CFAbsoluteTimeGetCurrent() - start);
        }
        printf("timed: 48 frames of 512 x 512 in JPEG 2000: %.0f ms in order, %.0f ms at once, %.0f ms at once from separate files\n",
               inOrder * 1000, together * 1000, separate * 1000);
        if (NSProcessInfo.processInfo.activeProcessorCount >= 4 && together > 0.7 * inOrder)
            FAIL("the frames of one file decode one after the other");
    }
    printf("%d frames, %d failures\n", frames, failures);
    return failures ? 1 : 0;
}}
'''

with tempfile.TemporaryDirectory(prefix='horos-parallel-frames-') as tmp:
    work = Path(tmp)
    (work / 'bin').mkdir()
    (work / 'files').mkdir()
    (work / 'Frameworks').symlink_to(products)
    (work / 'read.m').write_text(program)
    compile_reader(products, work / 'read.m', work / 'bin/read', work)
    result = subprocess.run([str(work / 'bin/read'), str(work / 'files')], capture_output=True, text=True, timeout=600)
    shown = ('FAIL', 'timed', 'digest') if '--digests' in sys.argv else ('FAIL', 'timed')
    print('\n'.join(line for line in result.stdout.splitlines() if line.startswith(shown) or line.endswith('failures')))
    if result.returncode:
        print(result.stderr[-2000:], file=sys.stderr)
        raise SystemExit('FAIL: the frames of a multiframe file do not decode side by side to the pixels written')
print('PASS: the frames of one compressed file decode side by side, to the pixels they give in order')
