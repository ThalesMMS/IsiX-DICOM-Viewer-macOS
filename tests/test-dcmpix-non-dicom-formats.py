#!/usr/bin/env python3
"""DCMPix reads the files that are not DICOM as it always did.

`-[DCMPix CheckLoadIn]` opens what DCMTK does not: 8-, 16- and 32-bit TIFF
(one page or a stack, grey or RGB, interleaved or planar), Olympus FluoView
TIFF, Zeiss LSM, Bio-Rad PIC, NIfTI (`.nii` and `.hdr`/`.img` pairs, every
datatype, the orientations the qform or sform states), the older Analyze,
PNG/JPEG/GIF/BMP/PDF through NSImage, a `.zip` (its icon), a movie, and a file a
plugin decodes; `-ConvertYbrToRgb:::::` turns YBR samples into RGB. Every image
extension the import takes has a reader here.

This test writes such files, synthetic and small, then compiles DCMPix.m of a
revision with the build's own command, links it with the app's objects
(tests/app_object_probe.py), the libtiff the app embeds and the NIfTI library
the build compiled, and loads every file at the frame (and channel) asked.
For each it records the size, colour, every byte of the image, the spacing,
thickness, interval, location, origin, orientation, window, whether the frame
could be read, and what was logged. It checks the plainer values against what
was written, and requires the result to be identical, bit for bit, to that of
the last revision whose DCMPix.m still read these formats itself.

Once DCMPix itself is Swift, no revision of DCMPix.m links with this checkout's
Swift: the reference is then what the probe answered against the last
Objective-C class, kept for each configuration in
tests/fixtures/dcmpix-non-dicom-formats-records.json (HOROS_RECORD_GOLDEN=1 on a checkout
of that class writes them).

The Swift class is run twice, with every screen answering a backing scale of
2, that of the records, then a scale of 1 and Display P3 as its colour space:
AppKit rasterizes an image without a context at the scale of the screen, and a
file, or an NSImage drawn before, must give the same image, pixel for pixel, on
any display.

The NSImage the probe hands over itself is drawn into a bitmap of its own, 14
by 10 pixels in sRGB, and not with -lockFocus: AppKit draws a locked image at
the scale of the main screen and in its colour space, and the half-transparent
rectangle of the picture is mixed in the space it is drawn into. On a screen
whose profile is not sRGB the mixed pixels differed (pixels 6ea82d45e3b3fb33,
which is also what a locked image gives here once the screen answers Display
P3) from the records, made on an sRGB screen - the picture differed, not its
conversion. In an sRGB bitmap the picture is that of the records on any screen,
and is checked against the colours written as well.

Where the Objective-C read a file wrongly, the case is checked against the
values written (CORRECTED): a 16-bit TIFF
whose SampleFormat is signed integer is read with its sign; a floating point
TIFF has the values of the file, not a scale of 0 to 16000; a Bio-Rad PIC's
16-bit samples are unsigned, and its last note is read once; an Analyze float
image in big endian has the values of its little-endian twin, one of 32-bit
integers or doubles those of the file, and one of a datatype that is not read
is refused; a map that is NaN outside its mask, NIfTI or Analyze, shows the
lowest value of the frame there; a PDF page is
drawn on white paper, where it was black wherever the page has no ink; a grey
PNG of 16 bits has the values of the file, not their high bytes as a colour.
NIfTI geometry is checked against each affine, keeping the legacy pixel
reference for all original cases. New calibrated frames have independent
expectations for the complete pixel buffer. The planar TIFFs match their
interleaved counterparts and a volume clips each row. Additional stacks
check every pixel against the written samples, including transformed pages. An
LSM in LZW has the pixels written, as the same one not compressed does; those of
16 bits have no sign.
A grey NIfTI, Analyze, Bio-Rad or LSM image made colour, reverted and read again
is the grey image of the first reading; a colour NIfTI, a PNG and a PDF page made
grey come back in colour.

Usage: test-dcmpix-non-dicom-formats.py [REFERENCE_REVISION]
"""
from pathlib import Path
import json
import math
import os
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import zlib

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'tests'))
sys.path.insert(0, str(ROOT / 'tools'))
import app_object_probe  # noqa: E402
import object_probe  # noqa: E402
import roi_harness  # noqa: E402
from history_reference import before_text_removed, show  # noqa: E402

PIX = 'Horos/Sources/DCMPix.m'
# What DCMPix.m defines while it still reads the formats itself.
OBJC_MARKER = '-(void) LoadLSM'
# The records of the last Objective-C class, in tests/fixtures.
GOLDEN = 'dcmpix-non-dicom-formats'
SKIPPED = 2

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun', file=sys.stderr)
    sys.exit(SKIPPED)
CONFIGURATION = os.environ.get('HOROS_TEST_CONFIGURATION', 'Debug')
OBJECTS = object_probe.app_object('DCMPix', CONFIGURATION)
LIBTIFF = ROOT / 'build/Development/HorosDevelopment.app/Contents/Frameworks/libtiff.6.dylib'
if OBJECTS is None or not LIBTIFF.is_file():
    print('skipped: needs a %s build (script/build_and_run.sh --verify): DCMPix.o and the embedded libtiff' % CONFIGURATION,
          file=sys.stderr)
    sys.exit(SKIPPED)
OBJECTS = OBJECTS.parent
# The FluoView reading is the VTK adapter's, NIfTI-1 its C library's. The
# adapter's errors (IsiXVTKError.o) take VTK's core with them.
from dcmtk_build import BUILD  # noqa: E402
C_LIBRARIES = [OBJECTS / name for name in ('IsiXVTKFluoView.o', 'IsiXVTKTIFF.o', 'IsiXVTKError.o', 'nifti1_io.o', 'znzlib.o')]
C_LIBRARIES.append(BUILD / 'VTK.build/Install/wlib/libVTK.a')
if not all(path.is_file() for path in C_LIBRARIES):
    print('skipped: the build has no VTK adapter objects, nifti1_io.o, znzlib.o or VTK library', file=sys.stderr)
    sys.exit(SKIPPED)

failures = []


# --- files ----------------------------------------------------------------------------------------------------

def tiff(pages, path):
    """A little-endian TIFF whose IFDs come first, from offset 8 (LSM readers expect it).

    A page: width, height, bits (per sample), spp, photometric, planar (1/2), strips (list of bytes),
    and extra tags [(tag, type, count, bytes)], subfile (254)."""
    sizes = {1: 1, 2: 1, 3: 2, 4: 4, 7: 1, 11: 4, 12: 8}

    def entries(page, strip_offsets):
        bits = page['bits']
        spp = page['spp']
        e = [(254, 4, 1, struct.pack('<I', page.get('subfile', 0))),
             (256, 3, 1, struct.pack('<H', page['width'])),
             (257, 3, 1, struct.pack('<H', page['height'])),
             (258, 3, spp, struct.pack('<%dH' % spp, *([bits] * spp))),
             (259, 3, 1, struct.pack('<H', page.get('compression', 1))),
             (262, 3, 1, struct.pack('<H', page['photometric'])),
             (273, 4, len(strip_offsets), struct.pack('<%dI' % len(strip_offsets), *strip_offsets)),
             (277, 3, 1, struct.pack('<H', spp)),
             (278, 3, 1, struct.pack('<H', page['height'])),
             (279, 4, len(page['strips']), struct.pack('<%dI' % len(page['strips']), *map(len, page['strips']))),
             (284, 3, 1, struct.pack('<H', page.get('planar', 1)))]
        if 'tile' in page:
            e = [(324 if tag == 273 else 325 if tag == 279 else tag, kind, count, data)
                 for tag, kind, count, data in e if tag != 278]
            e += [(tag, 4, 1, struct.pack('<I', page['tile'])) for tag in (322, 323)]
        if 'sampleformat' in page:
            e.append((339, 3, spp, struct.pack('<%dH' % spp, *([page['sampleformat']] * spp))))
        e += page.get('tags', [])
        if page.get('no_compression_tag'):
            e = [x for x in e if x[0] != 259]
        return sorted(e)

    def ifd_size(page):
        overflow = sum(len(v) + (len(v) & 1) for _, _, _, v in entries(page, [0] * len(page['strips'])) if len(v) > 4)
        return 2 + 12 * len(entries(page, [0] * len(page['strips']))) + 4 + overflow

    offset = 8
    ifd_offsets = []
    for page in pages:
        ifd_offsets.append(offset)
        offset += ifd_size(page)
    data_offsets = []
    for page in pages:
        strips = []
        for strip in page['strips']:
            strips.append(offset)
            offset += len(strip)
        data_offsets.append(strips)
    out = bytearray(b'II*\x00' + struct.pack('<I', 8))
    for index, page in enumerate(pages):
        assert len(out) == ifd_offsets[index]
        e = entries(page, data_offsets[index])
        overflow_at = ifd_offsets[index] + 2 + 12 * len(e) + 4
        overflow = bytearray()
        out += struct.pack('<H', len(e))
        for tag, kind, count, value in e:
            assert len(value) == sizes[kind] * count
            if len(value) <= 4:
                out += struct.pack('<HHI', tag, kind, count) + value.ljust(4, b'\0')
            else:
                out += struct.pack('<HHII', tag, kind, count, overflow_at + len(overflow))
                overflow += value + (b'\0' if len(value) & 1 else b'')
        out += struct.pack('<I', ifd_offsets[index + 1] if index + 1 < len(pages) else 0)
        out += overflow
    for page in pages:
        for strip in page['strips']:
            out += strip
    path.write_bytes(bytes(out))


def grey_page(w, h, bits, values, **extra):
    form = {8: 'B', 16: 'H', 32: 'f'}[bits]
    page = {'width': w, 'height': h, 'bits': bits, 'spp': 1, 'photometric': 1,
            'strips': [struct.pack('<%d%s' % (len(values), form), *values)]}
    page.update(extra)
    return page


def rgb_page(w, h, bits, triples, planar=1, **extra):
    form = {8: 'B', 16: 'H'}[bits]
    spp = len(triples[0])
    if planar == 1:
        strips = [struct.pack('<%d%s' % (spp * len(triples), form), *[c for t in triples for c in t])]
    else:
        strips = [struct.pack('<%d%s' % (len(triples), form), *[t[k] for t in triples]) for k in range(spp)]
    page = {'width': w, 'height': h, 'bits': bits, 'spp': spp, 'photometric': 2, 'planar': planar, 'strips': strips}
    page.update(extra)
    return page


def ramp(n, start, step, mod):
    return [(start + i * step) % mod for i in range(n)]


def png(path, w, h, rows, colour=2, depth=8):
    def chunk(kind, data):
        return struct.pack('>I', len(data)) + kind + data + struct.pack('>I', zlib.crc32(kind + data))
    raw = b''.join(b'\0' + row for row in rows)
    path.write_bytes(b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', w, h, depth, colour, 0, 0, 0))
                     + chunk(b'IDAT', zlib.compress(raw)) + chunk(b'IEND', b''))


def bmp(path, w, h, triples):
    """A 24-bit bitmap: rows from the bottom up, blue first, each padded to four bytes."""
    rows = [bytes(c for t in triples[y * w:(y + 1) * w] for c in reversed(t)) for y in reversed(range(h))]
    data = b''.join(row + b'\0' * (-len(row) % 4) for row in rows)
    path.write_bytes(struct.pack('<2sIHHI', b'BM', 54 + len(data), 0, 0, 54)
                     + struct.pack('<IiiHHIIiiII', 40, w, h, 1, 24, 0, len(data), 2835, 2835, 0, 0) + data)


def pict(path, w, h, triples):
    """A QuickDraw picture: one DirectBitsRect of 32 bits, each row as its red, green and blue planes, packed."""
    rect = struct.pack('>4h', 0, 0, h, w)
    inch = 72 << 16
    body = rect + struct.pack('>HH', 0x0011, 0x02FF) + struct.pack('>HhhII4hI', 0x0C00, -2, 0, inch, inch, 0, 0, h, w, 0)
    body += struct.pack('>HIH', 0x009A, 0xFF, 0x8000 | w * 4) + rect
    body += struct.pack('>HHIIIHHHHIII', 0, 4, 0, inch, inch, 16, 32, 3, 8, 0, 0, 0) + rect + rect + struct.pack('>H', 0)
    for y in range(h):
        planes = bytes(t[k] for k in range(3) for t in triples[y * w:(y + 1) * w])
        body += bytes((len(planes) + 1, len(planes) - 1)) + planes
    body += b'\0' * (len(body) & 1) + struct.pack('>H', 0x00FF)
    path.write_bytes(b'\0' * 512 + struct.pack('>H', len(body) + 2) + body)


def import_extensions():
    """The extensions of the images the import takes (ImportFormats.imageExtensions)."""
    source = (ROOT / 'Modules/IsiXDICOMFile/Sources/ImportFormats.swift').read_bytes().decode('latin1')
    listed = sorted(re.findall(r'"(\w+)"', re.search(r'let imageExtensions: Set<String> = \[(.*?)\]', source, re.S).group(1)))
    assert {'bmp', 'pdf', 'png', 'tif'} <= set(listed), listed
    return listed


def pdf(path, pages):
    """A PDF of `pages` pages, each a filled rectangle of its own grey."""
    objects = ['<< /Type /Catalog /Pages 2 0 R >>',
               '<< /Type /Pages /Kids [%s] /Count %d >>' % (' '.join('%d 0 R' % (3 + 2 * i) for i in range(pages)), pages)]
    for i in range(pages):
        content = '%.2f g 4 6 %d %d re f' % (0.2 + 0.3 * i, 20 + 8 * i, 14 + 6 * i)
        objects.append('<< /Type /Page /Parent 2 0 R /MediaBox [0 0 48 36] /Contents %d 0 R >>' % (4 + 2 * i))
        objects.append('<< /Length %d >>\nstream\n%s\nendstream' % (len(content), content))
    out = '%PDF-1.4\n'
    offsets = []
    for number, body in enumerate(objects, 1):
        offsets.append(len(out))
        out += '%d 0 obj\n%s\nendobj\n' % (number, body)
    xref = len(out)
    out += 'xref\n0 %d\n0000000000 65535 f \n' % (len(objects) + 1) + ''.join('%010d 00000 n \n' % o for o in offsets)
    out += 'trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n' % (len(objects) + 1, xref)
    path.write_bytes(out.encode('latin1'))


def nifti_header(datatype, bitpix, dims, pixdim, magic, endian='<', vox_offset=352.0, qform=0, sform=0,
                 quatern=(0, 0, 0), qoffset=(0, 0, 0), srows=None, units=0, scale=(0, 0)):
    data = bytearray(348)
    put = lambda offset, form, *values: struct.pack_into(endian + form, data, offset, *values)  # noqa: E731
    put(0, 'i', 348)
    put(40, '8h', len(dims), *dims, *([1] * (7 - len(dims))))
    put(70, 'h', datatype)
    put(72, 'h', bitpix)
    put(76, '8f', *pixdim, *([0.0] * (8 - len(pixdim))))
    put(108, 'f', vox_offset)
    put(112, '2f', *scale)
    put(123, 'B', units)
    put(252, 'h', qform)
    put(254, 'h', sform)
    put(256, '3f', *quatern)
    put(268, '3f', *qoffset)
    for row, values in enumerate(srows or ((0, 0, 0, 0),) * 3):
        put(280 + 16 * row, '4f', *values)
    data[344:348] = magic
    return bytes(data)


NIFTI_TYPES = {2: ('B', 8), 256: ('b', 8), 4: ('h', 16), 512: ('H', 16), 8: ('i', 32), 768: ('I', 32),
               1024: ('q', 64), 1280: ('Q', 64), 16: ('f', 32), 64: ('d', 64), 128: (None, 24), 32: ('ff', 64)}


# The voxels that are NaN in the second frame (20 to 39) of the masked NIfTI.
NIFTI_MISSING = (20, 21, 27, 39)


def nifti_volume(datatype, x, y, z):
    form, _ = NIFTI_TYPES[datatype]
    n = x * y * z
    if datatype == 128:
        return [(i * 7 % 256, i * 13 % 256, i * 29 % 256) for i in range(n)]
    if datatype == 32:
        return [(i * 0.5, -i * 0.25) for i in range(n)]
    if form in 'fd':
        return [math.sin(i * 0.37) * 1000.25 for i in range(n)]
    # Low end and span of the values, past 16 bits for the wider integers.
    low, span = {'B': (0, 256), 'b': (-128, 256), 'h': (-32768, 65536), 'H': (0, 65536), 'i': (-1 << 30, 1 << 31),
                 'I': (0, 1 << 32), 'q': (-1 << 40, 1 << 41), 'Q': (0, 1 << 41)}[form]
    return [low + (i * 7919 * 104729) % span for i in range(n)]


def nifti_voxels(datatype, values, endian):
    form, _ = NIFTI_TYPES[datatype]
    if datatype == 128:
        return bytes(c for t in values for c in t)
    if datatype == 32:
        return b''.join(struct.pack(endian + 'ff', *v) for v in values)
    return struct.pack(endian + '%d%s' % (len(values), form), *values)


def write_nifti(folder, name, datatype, dims=(5, 4, 3), pixdim=(1.0, 0.5, 0.75, 3.0), pair=False, endian='<',
                truncate=0, missing=(), **orientation):
    _, bitpix = NIFTI_TYPES[datatype]
    values = nifti_volume(datatype, *dims)
    for i in missing:
        values[i] = math.nan
    voxels = nifti_voxels(datatype, values, endian)
    if pair:
        header = nifti_header(datatype, bitpix, dims, pixdim, b'ni1\0', endian, vox_offset=0.0, **orientation)
        (folder / (name + '.hdr')).write_bytes(header)
        (folder / (name + '.img')).write_bytes(voxels[:len(voxels) - truncate])
        return name + '.hdr', values
    header = nifti_header(datatype, bitpix, dims, pixdim, b'n+1\0', endian, **orientation)
    data = header + b'\0' * 4 + voxels
    (folder / (name + '.nii')).write_bytes(data[:len(data) - truncate])
    return name + '.nii', values


# Two frames of 6 x 4: 32-bit integers past those of 16, of both signs, and doubles.
ANALYZE_32 = [70000 + i * 123457 if i % 3 else -70000 - i * 54321 for i in range(48)]
ANALYZE_DOUBLE = [math.sin(i) * 1e5 for i in range(48)]


def write_analyze(folder, name, datatype, values, w, h, endian='<', pixdim=(0, 0.8, 0.9, 2.5), truncate=0):
    data = bytearray(348)
    put = lambda offset, form, *v: struct.pack_into(endian + form, data, offset, *v)  # noqa: E731
    put(0, 'i', 348)
    put(40, '8h', 4, w, h, len(values) // (w * h), 1, 0, 0, 0)
    put(70, 'h', datatype)
    put(72, 'h', {2: 8, 4: 16, 8: 32, 16: 32, 32: 64, 64: 64, 128: 24}[datatype])
    put(76, '4f', *pixdim)
    (folder / (name + '.hdr')).write_bytes(bytes(data))
    form = {2: 'B', 4: 'h', 8: 'i', 16: 'f', 32: 'f', 64: 'd', 128: 'B'}[datatype]
    body = struct.pack(endian + '%d%s' % (len(values), form), *values)
    (folder / (name + '.img')).write_bytes(body[:len(body) - truncate])
    return name + '.hdr'


def write_biorad(folder, name, w, h, frames, sixteen, notes, tail=b'', values=None):
    header = bytearray(76)
    struct.pack_into('<3h', header, 0, w, h, frames)
    struct.pack_into('<i', header, 10, 1)
    struct.pack_into('<h', header, 14, 0 if sixteen else 1)
    struct.pack_into('<h', header, 54, 12345)
    n = w * h * frames
    values = values or (ramp(n, 100, 4099, 30000) if sixteen else ramp(n, 3, 37, 256))
    pixels = struct.pack('<%dH' % n, *values) if sixteen else bytes(values)
    body = b''
    for text in notes:
        body += b'\0' * 16 + text.encode('latin1').ljust(80, b'\0')[:80]
    (folder / (name + '.pic')).write_bytes(bytes(header) + pixels + body + tail)
    return name + '.pic'


def lsm_info(datatype, channels, z, voxel=(0.3e-6, 0.4e-6, 1.5e-6), w=6, h=5):
    info = bytearray(224)
    struct.pack_into('<I', info, 0, 0x00494C2B)
    struct.pack_into('<I', info, 4, len(info))
    struct.pack_into('<6I', info, 8, w, h, z, channels, 1, datatype)
    struct.pack_into('<3d', info, 40, *voxel)
    struct.pack_into('<H', info, 88, 0)
    return bytes(info)


def lzw(data):
    """`data` as a TIFF strip of LZW: every byte a code of its own, 9 bits wide, and
    a Clear before the table would need codes of 10."""
    codes = [code for i in range(0, len(data), 200) for code in (256, *data[i:i + 200])] + [257]
    bits = ''.join(format(code, '09b') for code in codes)
    bits += '0' * (-len(bits) % 8)
    return bytes(int(bits[i:i + 8], 2) for i in range(0, len(bits), 8))


def lsm_values(datatype, frame, channel, n=30):
    """The samples write_lsm writes."""
    bits = {1: 8, 2: 16, 5: 32}[datatype]
    values = ramp(n, 11 * frame + 50 * channel, 23 + channel, 1 << min(bits, 15))
    return [v * 0.125 - 40 for v in values] if bits == 32 else values


# Samples of 16 bits on both sides of the largest a signed one has.
LSM_HIGH = [0, 32767, 32768, 65535]


def compressed_lsm(folder, add):
    """Each arrangement of an LSM in LZW and the same one not compressed: the expected
    size and pixels, those written. What is not read is None, an unreadable frame."""
    expected = {}
    w, h = 6, 5
    n = w * h
    for name, datatype, channels, options in (
            ('8', 1, 1, {}), ('8-rgb', 1, 3, {'photometric': 2}), ('8-rgb-pixels', 1, 3, {'photometric': 2, 'planar': 1}),
            ('8-black', 1, 3, {'photometric': 2, 'black': True}), ('8-two', 1, 2, {}),
            ('16', 2, 1, {}), ('16-high', 2, 1, {'samples': LSM_HIGH}), ('16-rgb', 2, 3, {'photometric': 2}), ('float', 5, 1, {})):
        for packed in (True, False):
            if not packed and options.get('planar') == 1:
                continue
            path = write_lsm(folder, 'lsm-%s-%s' % (name, 'lzw' if packed else 'plain'), datatype, channels, packed=packed, **options)
            for channel in range(channels):
                case = '%s-ch%d' % (path[:-4], channel)
                add(case, path, 1, channel)
                values = ([0] * n if options.get('black') else (options['samples'] * n)[:n] if 'samples' in options
                          else lsm_values(datatype, 1, channel))
                expected[case] = ([w, h], False, pixels(values))
    # In a place of the volume smaller than the page, the start of each row.
    add('lsm-16-lzw-in-volume', 'lsm-16-lzw.lsm', 1, external=True, savedWidth=4, savedHeight=5)
    expected['lsm-16-lzw-in-volume'] = ([4, 5], False, pixels([v for i, v in enumerate(lsm_values(2, 1, 0)) if i % 6 < 4]))
    # 8 bits a sample where the file says 16, and a strip cut short.
    add('lsm-lzw-mismatch', write_lsm(folder, 'lsm-lzw-mismatch', 1, packed=True, declared=2), 1)
    add('lsm-lzw-cut', write_lsm(folder, 'lsm-lzw-cut', 2, frames=1, thumbnails=False, packed=True), 0)
    cut = folder / 'lsm-lzw-cut.lsm'
    cut.write_bytes(cut.read_bytes()[:-20])
    expected['lsm-lzw-mismatch'] = expected['lsm-lzw-cut'] = None
    return expected


def write_lsm(folder, name, datatype, channels=1, frames=2, thumbnails=True, compression=True, w=6, h=5,
              packed=False, photometric=1, planar=2, black=False, declared=None, samples=None):
    """An LSM: for each frame a main IFD (one strip per channel, or one of whole pixels
    with `planar` 1) and, after it, a thumbnail. `packed` in LZW; `declared` is another
    datatype for its CZ_LSMINFO; `samples` are repeated over every strip."""
    info = lsm_info(declared or datatype, channels, frames, w=w, h=h)
    bits = {1: 8, 2: 16, 5: 32}[datatype]
    pages = []
    for frame in range(frames):
        strips = []
        for channel in range(channels):
            values = ([0] * (w * h) if black else (samples * (w * h))[:w * h] if samples
                      else lsm_values(datatype, frame, channel, w * h))
            strips.append(struct.pack('<%d%s' % (w * h, {8: 'B', 16: 'H', 32: 'f'}[bits]), *values))
        if planar == 1 and channels > 1:
            size = bits // 8
            strips = [b''.join(strip[i:i + size] for i in range(0, len(strips[0]), size) for strip in strips)]
        page = {'width': w, 'height': h, 'bits': bits, 'spp': channels, 'photometric': photometric,
                'planar': planar if channels > 1 else 1,
                'strips': [lzw(strip) for strip in strips] if packed else strips, 'compression': 5 if packed else 1,
                'no_compression_tag': not compression}
        if bits == 32:
            page['sampleformat'] = 3
        if frame == 0:
            page['tags'] = [(34412, 7, len(info), info)]
        pages.append(page)
        if thumbnails:
            pages.append({'width': 2, 'height': 2, 'bits': 8, 'spp': 1, 'photometric': 1, 'strips': [bytes([9, 8, 7, 6])],
                          'subfile': 1, 'no_compression_tag': not compression})
    tiff(pages, folder / (name + '.lsm'))
    return name + '.lsm'


def fv_header(dimensions):
    """The FluoView MM header: the fields FV_Read_MM_HEAD reads, then ten packed dimensions of 100 bytes."""
    head = bytearray(2 + 1 + 1 + 256 + 4 * 6)
    struct.pack_into('<h', head, 0, len(head))
    for name, size, origin, resolution in dimensions + [('', 0, 0.0, 0.0)] * (10 - len(dimensions)):
        record = bytearray(100)
        record[0:16] = name.encode().ljust(16, b'\0')
        struct.pack_into('<Idd', record, 16, size, origin, resolution)
        head += record
    return bytes(head)


def write_fluoview(folder, name, w=4, h=3, z=2, channels=2):
    header = fv_header([('X', w, 1500.0, 250.0), ('Y', h, -750.0, 500.0), ('Z', z, 3000.0, 2000.0), ('Ch', channels, 0, 0)])
    pages = []
    for channel in range(channels):
        for frame in range(z):
            page = grey_page(w, h, 16, ramp(w * h, 1000 * channel + 100 * frame, 77, 4000))
            page['tags'] = [(34361, 1, len(header), header)]
            pages.append(page)
    tiff(pages, folder / (name + '.fv.tif'))
    return name + '.fv.tif'


def tiff_stacks(folder, add):
    """Expected displayed size, colour and complete pixels for each synthetic page."""
    expected = {}
    w, h = 16, 8
    n = w * h

    def stack(name, pages, results):
        path = name + '.tif'
        tiff(pages, folder / path)
        for frame, result in enumerate(results):
            case = f'tiff-{name}-{frame}'
            add(case, path, frame)
            expected[case] = result

    for form, values in [('B', (128, 255, 0, 1)), ('b', (-128, -1, 0, 127)),
                         ('H', (32768, 65535, 0, 1)), ('h', (-32768, -1, 0, 32767)),
                         ('I', (1000000, 4000000, 16777216, 2**32 - 1)),
                         ('i', (-1000000, -1, 1000000, -2**31)), ('f', (-1024, 0.0008, 3071, 0))]:
        bits = 8 * struct.calcsize(form)
        kind = 3 if form == 'f' else 2 if form.islower() else 1
        pages, results = [], []
        for frame in range(2):
            samples = [values[(i + frame) % len(values)] for i in range(n)]
            pages.append(dict(width=w, height=h, bits=bits, spp=1, photometric=1, sampleformat=kind,
                              strips=[struct.pack(f'<{n}{form}', *samples)]))
            results.append(([w, h], False, pixels(samples)))
        stack(f'samples-{kind}-{bits}', pages, results)

    for orientation in range(1, 9):
        pages, results = [], []
        for frame in range(2):
            raw = [1 + i + 32 * frame for i in range(n)]
            pages.append(grey_page(w, h, 8, raw, tags=[(274, 3, 1, struct.pack('<H', orientation))]))
            rows = [raw[i:i + w] for i in range(0, n, w)]
            if orientation in (3, 4, 6, 7):
                rows.reverse()
            if orientation in (2, 3, 7, 8):
                rows = [row[::-1] for row in rows]
            if orientation > 4:
                rows = list(zip(*rows))
            results.append(([len(rows[0]), len(rows)], False, pixels([v for row in rows for v in row])))
        stack(f'orientation-{orientation}', pages, results)

    for planar in (1, 2):
        for bits in (8, 16):
            for alpha in (False, True):
                pages, results = [], []
                tags = [(338, 3, 1, struct.pack('<H', 2))] if alpha else []
                for frame in range(2):
                    colours = [(1 + i + 32 * frame, 225 - i, 88 + i) for i in range(n)]
                    stored = [tuple(v * (257 if bits == 16 else 1) for v in rgb + ((255,) if alpha else ()))
                              for rgb in colours]
                    pages.append(rgb_page(w, h, bits, stored, planar, tags=tags))
                    argb = b''.join(bytes((sum(rgb) // 3, *rgb)) for rgb in colours)
                    results.append(([w, h], True, hashed(argb)))
                stack(f'colour-{planar}-{bits}-{int(alpha)}', pages, results)

    # Four tiles, with padded columns and rows at both edges.
    pages, results = [], []
    for frame in range(2):
        raw = ramp(19 * 17, frame, 131, 65536)
        tiles = []
        for y in (0, 16):
            for x in (0, 16):
                block = [raw[j * 19 + i] if i < 19 and j < 17 else 65535
                         for j in range(y, y + 16) for i in range(x, x + 16)]
                tiles.append(struct.pack('<256H', *block))
        pages.append(dict(width=19, height=17, bits=16, spp=1, photometric=1, tile=16, strips=tiles))
        results.append(([19, 17], False, pixels(raw)))
    stack('tiles', pages, results)

    add('tiff-absent', 'samples-1-8.tif', 2)
    expected['tiff-absent'] = None
    for name in ('samples-1-16', 'colour-2-8-1', 'tiles'):
        truncated = name + '-truncated.tif'
        (folder / truncated).write_bytes((folder / (name + '.tif')).read_bytes()[:-32])
        for frame in range(2):
            case = f'tiff-{name}-truncated-{frame}'
            add(case, truncated, frame)
            expected[case] = None if frame else expected[f'tiff-{name}-0']
    return expected


def fixtures(folder):
    """(name, file, frame, serie, options) for every case."""
    cases = []
    add = lambda name, path, frame=0, serie=0, **options: cases.append((name, path, frame, serie, options))  # noqa: E731
    W, H = 6, 4
    n = W * H

    # TIFF read by libtiff: a stack, 8/16 bits grey, 32-bit float, RGB interleaved or planar.
    tiff([grey_page(W, H, 16, ramp(n, 0, 2777, 65536)), grey_page(W, H, 16, ramp(n, 9, 1001, 65536))], folder / 'grey16.tif')
    add('tiff-16-frame0', 'grey16.tif')
    add('tiff-16-frame1', 'grey16.tif', 1)
    signed = ramp(n, 0, 2777, 65536)
    tiff([grey_page(W, H, 16, signed, sampleformat=2)], folder / 'signed16.tif')
    add('tiff-16-signed', 'signed16.tif')
    # Negative from its second sample on.
    tiff([grey_page(W, H, 16, ramp(n, 30000, 2777, 65536), sampleformat=2)], folder / 'signed16-negative.tif')
    add('tiff-16-signed-negative', 'signed16-negative.tif')
    tiff([grey_page(W, H, 8, ramp(n, 5, 41, 256))], folder / 'grey8.tif')
    add('tiff-8', 'grey8.tif')
    floats = [math.cos(i * 0.4) * 75.5 - 3 for i in range(n)]
    tiff([grey_page(W, H, 32, floats, sampleformat=3)], folder / 'float32.tif')
    add('tiff-32-float', 'float32.tif')
    colour = [(i * 9 % 256, i * 31 % 256, (255 - i * 5) % 256) for i in range(n)]
    grey3 = [(v, v, v) for v in ramp(n, 4, 23, 256)]
    tiff([rgb_page(W, H, 8, colour), rgb_page(W, H, 8, grey3)], folder / 'rgb8.tif')
    add('tiff-rgb8-contig', 'rgb8.tif')
    add('tiff-rgb8-contig-grey', 'rgb8.tif', 1)
    tiff([rgb_page(W, H, 8, colour, planar=2), rgb_page(W, H, 8, grey3, planar=2)], folder / 'rgb8-planar.tif')
    add('tiff-rgb8-planar', 'rgb8-planar.tif')
    add('tiff-rgb8-planar-grey', 'rgb8-planar.tif', 1)
    colour16 = [(i * 2311 % 65536, i * 4099 % 65536, (65535 - i * 997) % 65536) for i in range(n)]
    grey16 = [(v, v, v) for v in ramp(n, 300, 2501, 65536)]
    tiff([rgb_page(W, H, 16, colour16), rgb_page(W, H, 16, grey16)], folder / 'rgb16.tif')
    add('tiff-rgb16-contig', 'rgb16.tif')
    add('tiff-rgb16-contig-grey', 'rgb16.tif', 1)
    tiff([rgb_page(W, H, 16, colour16, planar=2), rgb_page(W, H, 16, grey16, planar=2)], folder / 'rgb16-planar.tif')
    add('tiff-rgb16-planar', 'rgb16-planar.tif')
    shutil.copyfile(folder / 'grey16.tif', folder / 'grey16.stk')
    add('tiff-stk', 'grey16.stk', 1)
    add('tiff-16-in-volume', 'grey16.tif', external=True, savedWidth=W - 2, savedHeight=H - 1)
    add('tiff-16-larger-than-database', 'grey16.tif', savedWidth=W + 3, savedHeight=H + 2)
    # Retain the reference for a single RGB page formerly read through NSImage.
    tiff([rgb_page(W, H, 8, colour)], folder / 'rgb8-single.tif')
    add('tiff-rgb8-nsimage', 'rgb8-single.tif')
    (folder / 'broken.tif').write_bytes(b'II*\x00' + b'\xff' * 20)
    add('tiff-broken', 'broken.tif')

    # FluoView: the directory of frame and channel, origin and spacing from the MM header.
    add('fluoview-ch0-z1', write_fluoview(folder, 'stack'), 1, 0)
    add('fluoview-ch1-z0', 'stack.fv.tif', 0, 1)

    # LSM.
    add('lsm-8-compressed-z1', write_lsm(folder, 'lsm8', 1), 1)
    add('lsm-8-two-channels-ch1', write_lsm(folder, 'lsm8c', 1, channels=2, compression=False), 1, 1)
    add('lsm-8-channel-too-high', 'lsm8c.lsm', 0, 2)
    add('lsm-16-z0', write_lsm(folder, 'lsm16', 2, thumbnails=False), 0)
    add('lsm-16-z1', 'lsm16.lsm', 1)
    add('lsm-float', write_lsm(folder, 'lsmf', 5, frames=1, compression=False), 0)
    add('lsm-16-in-volume', 'lsm16.lsm', 1, external=True, savedWidth=4, savedHeight=5)

    # Bio-Rad PIC.
    notes = ['AXIS_2 001 0.000000e+00 2.500000e-01 microns', 'AXIS_3 001 0.000000e+00 3.750000e-01 microns',
             '  AXIS_4 001 0.000000e+00 1.200000e+00 microns', 'Z_CORRECT_FACTOR = 0.950000 -2.821782',
             'LENS_MAGNIFICATION = 60.0', '\x01\x02 control first']
    add('biorad-8-z1', write_biorad(folder, 'bio8', W, H, 2, False, notes), 1)
    add('biorad-16-z0', write_biorad(folder, 'bio16', W, H, 2, True, notes[:3], tail=b'\0' * 16 + b'AXIS_3 0 0 9.9 x'), 0)
    add('biorad-no-notes', write_biorad(folder, 'bionotes', W, H, 1, False, []), 0)
    # A note too short to name its axis stops the reading (an exception -CheckLoad caught).
    add('biorad-short-axis', write_biorad(folder, 'bioshort', W, H, 1, False, [notes[0], 'AXIS_']), 0)
    add('biorad-in-volume', 'bio16.pic', 1, external=True, savedWidth=W - 1, savedHeight=H)
    # Unsigned 16-bit samples above 32767, and a last note that sets the Z correction.
    add('biorad-16-high', write_biorad(folder, 'bio16high', W, H, 1, True, notes[:2] + [notes[3]],
                                       values=ramp(n, 40000, 997, 65536)), 0)

    # NIfTI: every datatype, both layouts, both byte orders, the orientations.
    for datatype in sorted(NIFTI_TYPES):
        # RGB ignores calibration. A zero slope disables the intercept on scalar samples.
        scale = (2, -1024) if datatype == 128 else (0, 100)
        add('nifti-type-%d' % datatype, write_nifti(folder, 'type%d' % datatype, datatype, qform=1, scale=scale)[0], 1)
    add('nifti-pair-big-endian', write_nifti(folder, 'pairbe', 4, pair=True, endian='>', qform=1,
                                             pixdim=(1, 500, 750, 3000), units=11, qoffset=(8000, -6000, 10000))[0], 2)
    add('nifti-pair', write_nifti(folder, 'pair', 16, pair=True, qform=1)[0], 0)
    add('nifti-no-transform', write_nifti(folder, 'plain', 4, pixdim=(1, 500, 750, 3000), units=11)[0], 1)
    add('nifti-negative-pair', write_nifti(folder, 'negative', 16, pair=True, endian='>', qform=1,
                                          scale=(-0.5, 10), pixdim=(1, 0.0005, 0.00075, 0.003), units=9)[0], 1)
    add('nifti-scaled-oblique', write_nifti(folder, 'oblique', 4, sform=1, units=10, scale=(2, -1024),
                                           srows=((-0.5, 0, 0, 8), (0, -0.6, 1.8, -6), (0, 0.45, 2.4, 10)))[0], 2)
    add('nifti-qfac-negative', write_nifti(folder, 'qfac', 4, pixdim=(-1.0, 0.5, 0.75, 3.0), qform=1)[0], 2)
    add('nifti-sagittal', write_nifti(folder, 'sag', 4, sform=1, srows=((0, 0, 3, 0), (0.5, 0, 0, 0), (0, -0.75, 0, 0)))[0], 1)
    add('nifti-coronal', write_nifti(folder, 'cor', 4, sform=1, srows=((-0.5, 0, 0, 0), (0, 0, 3, 0), (0, 0.75, 0, 0)))[0], 1)
    add('nifti-coronal-flipped', write_nifti(folder, 'cor2', 4, sform=1, srows=((0.5, 0, 0, 0), (0, 0, -3, 0), (0, -0.75, 0, 0)))[0], 2)
    add('nifti-axial-turned', write_nifti(folder, 'turn', 4, qform=1, quatern=(0, 0, 0.70710678))[0], 0)
    add('nifti-i-superior', write_nifti(folder, 'isup', 4, sform=1, srows=((0, 0.5, 0, 0), (0, 0, 3, 0), (-0.75, 0, 0, 0)))[0], 0)
    add('nifti-truncated', write_nifti(folder, 'cut', 4, qform=1, truncate=7)[0], 0)
    add('nifti-pair-truncated', write_nifti(folder, 'cutpair', 4, pair=True, qform=1, truncate=5)[0], 0)
    add('nifti-in-volume', 'type4.nii', 2, external=True)
    # The second frame of a map that is NaN outside its mask, and its last frame, all outside.
    masked = write_nifti(folder, 'masked', 16, qform=1, missing=(*NIFTI_MISSING, *range(40, 60)))[0]
    add('nifti-missing', masked, 1)
    add('nifti-all-missing', masked, 2)

    # Analyze.
    add('analyze-8', write_analyze(folder, 'an8', 2, ramp(2 * n, 1, 19, 256), W, H), 1)
    add('analyze-16', write_analyze(folder, 'an16', 4, [v - 30000 for v in ramp(2 * n, 0, 2777, 60000)], W, H), 1)
    add('analyze-16-big-endian', write_analyze(folder, 'an16be', 4, [v - 30000 for v in ramp(2 * n, 0, 2777, 60000)], W, H, '>'), 0)
    add('analyze-32', write_analyze(folder, 'an32', 8, ANALYZE_32, W, H), 1)
    add('analyze-32-big-endian', write_analyze(folder, 'an32be', 8, ANALYZE_32, W, H, '>'), 0)
    add('analyze-double', write_analyze(folder, 'and', 64, ANALYZE_DOUBLE, W, H), 1)
    add('analyze-double-big-endian', write_analyze(folder, 'andbe', 64, ANALYZE_DOUBLE, W, H, '>'), 0)
    add('analyze-missing', write_analyze(folder, 'annan', 16, [math.nan, math.inf, 2.5, -1.5] * (n // 4), W, H), 0)
    add('analyze-complex', write_analyze(folder, 'ancplx', 32, [1.0] * (2 * n), W, H), 0)
    add('analyze-float', write_analyze(folder, 'anf', 16, [math.sin(i) * 300 for i in range(2 * n)], W, H), 1)
    add('analyze-float-big-endian', write_analyze(folder, 'anfbe', 16, [math.sin(i) * 300 for i in range(2 * n)], W, H, '>'), 0)
    add('analyze-rgb', write_analyze(folder, 'anrgb', 128, ramp(3 * n, 0, 7, 256), W, H), 0)
    add('analyze-truncated', write_analyze(folder, 'ancut', 4, ramp(2 * n, 0, 3, 3000), W, H, truncate=3), 1)
    (folder / 'short.hdr').write_bytes(b'\0' * 100)
    (folder / 'short.img').write_bytes(b'\0' * 100)
    add('analyze-short-header', 'short.hdr')

    # Through NSImage: PNG (grey 16, RGB, RGBA), JPEG, GIF, PDF pages.
    png(folder / 'rgb.png', W, H, [bytes(c for x in range(W) for c in colour[y * W + x]) for y in range(H)])
    add('png-rgb', 'rgb.png')
    png(folder / 'grey16.png', W, H, [struct.pack('>%dH' % W, *ramp(W, 3000 * y, 9001, 65536)) for y in range(H)], 0, 16)
    add('png-grey16', 'grey16.png')
    # A radiograph: 0 to 4095 in 16 bits.
    png(folder / 'grey12.png', 64, 64, [struct.pack('>64H', *range(64 * y, 64 * y + 64)) for y in range(64)], 0, 16)
    add('png-grey12', 'grey12.png')
    # 8 bits, and 16 with an opaque transparency channel, stay colour images.
    png(folder / 'grey8.png', W, H, [bytes(ramp(W, 30 * y, 41, 256)) for y in range(H)], 0)
    add('png-grey8', 'grey8.png')
    png(folder / 'grey16-alpha.png', W, H,
        [struct.pack('>%dH' % (2 * W), *[c for v in ramp(W, 3000 * y, 9001, 65536) for c in (v, 65535)]) for y in range(H)], 4, 16)
    add('png-grey16-alpha', 'grey16-alpha.png')
    png(folder / 'rgba.png', W, H, [bytes(c for x in range(W) for c in (*colour[y * W + x], (x * 40) % 256)) for y in range(H)], 6)
    add('png-rgba', 'rgba.png')
    add('png-in-volume', 'rgb.png', external=True, savedWidth=W - 2, savedHeight=H - 1)
    for kind, extension in (('jpeg', 'jpg'), ('gif', 'gif')):
        subprocess.run(['sips', '-s', 'format', kind, str(folder / 'rgb.png'), '--out', str(folder / ('rgb.' + extension))],
                       check=True, capture_output=True)
        add(extension, 'rgb.' + extension)
    shutil.copyfile(folder / 'rgb.jpg', folder / 'rgb.jpeg')
    add('jpeg', 'rgb.jpeg')
    # Every image extension the import takes shows the picture written. A PNG
    # stands for the compressed formats, told by its contents under any of their
    # names; the PDF pages are cases below.
    written = {'bmp': bmp, 'pct': pict}
    shown = ([W, H], True, hashed(b''.join(bytes((sum(t) // 3, *t)) for t in colour)))
    importable = {}
    for extension in import_extensions():
        if extension != 'pdf':
            if extension in written:
                written[extension](folder / ('import.' + extension), W, H, colour)
            else:
                shutil.copyfile(folder / ('rgb8-single.tif' if extension in ('tiff', 'tif', 'stk') else 'rgb.png'),
                                folder / ('import.' + extension))
            add('import-' + extension, 'import.' + extension)
            importable['import-' + extension] = shown
    pdf(folder / 'pages.pdf', 2)
    add('pdf-page0', 'pages.pdf', 0)
    add('pdf-page1', 'pages.pdf', 1)

    # Other: a zip (its icon), a plugin's format, an unknown extension, a movie.
    (folder / 'archive.zip').write_bytes(b'PK\x05\x06' + b'\0' * 18)
    add('zip', 'archive.zip')
    (folder / 'image.probefmt').write_bytes(b'plugin')
    add('plugin-format', 'image.probefmt')
    (folder / 'notes.xyz').write_bytes(b'nothing')
    add('unknown-extension', 'notes.xyz')
    add('unknown-in-volume', 'notes.xyz', external=True, savedWidth=7, savedHeight=3)
    if shutil.which('ffmpeg'):
        subprocess.run(['ffmpeg', '-v', 'error', '-f', 'lavfi', '-i', 'testsrc=size=32x24:rate=4', '-frames:v', '3',
                        '-c:v', 'libx264', '-pix_fmt', 'yuv420p', str(folder / 'clip.mov')], check=True)
        add('movie-frame1', 'clip.mov', 1)
    stack_expectations = tiff_stacks(folder, add) | compressed_lsm(folder, add) | importable
    return cases, stack_expectations


# --- probe ----------------------------------------------------------------------------------------------------

PROBE = r'''
#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>
#include <stdio.h>

// The FluoView tags, registered with libtiff as the application does at launch.
extern "C" void HorosTIFFInitialize(void);

@interface DCMPix : NSObject
- (id) initWithPath:(NSString*) s :(long) pos :(long) tot :(float*) ptr :(long) f :(long) ss isBonjour:(BOOL) hello imageObj: (id) iO;
- (void) CheckLoad;
- (unsigned char *) ConvertYbrToRgb: (unsigned char *) ybrImage :(int) w :(int) h :(long) theKind :(char) planarConfig;
- (void) getDataFromNSImage:(NSImage*) otherImage;
- (void) ConvertToRGB:(long) mode :(long) cwl :(long) cww;
- (void) ConvertToBW:(long) mode;
- (void) revert:(BOOL) reloadAnnotations;
@end

// What CheckLoadIn asks of the app around the reading itself.
@interface DicomFile : NSObject @end
@implementation DicomFile
+ (BOOL) isDICOMFile:(NSString*) file { return NO; }
+ (BOOL) isFVTiffFile:(NSString*) file { return [file rangeOfString: @".fv."].location != NSNotFound; }
@end
@interface ProbeDecoder : NSObject @end
@implementation ProbeDecoder
- (float*) checkLoadAtPath:(NSString*) path
{
    float *f = (float*) malloc( 5 * 3 * sizeof( float));
    for( int i = 0; i < 15; i++) f[ i] = i * 2.5f - 7;
    return f;
}
- (NSNumber*) width { return @5; }
- (NSNumber*) height { return @3; }
- (BOOL) isRGB { return NO; }
@end
@interface ProbeBundle : NSObject @end
@implementation ProbeBundle
- (Class) principalClass { return [ProbeDecoder class]; }
@end
@interface PluginManager : NSObject @end
@implementation PluginManager
+ (NSDictionary*) fileFormatPlugins { return @{ @"probefmt": [[ProbeBundle new] autorelease]}; }
+ (void) startProtectForCrashWithFilter:(id) filter {}
+ (void) endProtectForCrash {}
@end
// STAND-INS
@interface HorosFileRevision : NSObject @end
@implementation HorosFileRevision
- (id) initWithPath:(NSString*) path { return [super init]; }
@end
@interface HorosMissingPixelsReason : NSObject @end
@implementation HorosMissingPixelsReason
+ (NSString*) reasonForUnreadableFrame { return @"unreadable"; }
@end
// END OF STAND-INS

static void *ivar( id o, const char *name)
{
    Ivar v = class_getInstanceVariable( [o class], name);
    if( !v)
    {
        // The Swift class keeps them under horos_ and the name, and the
        // orientation, an array inside the object, under horos_orientationArray.
        BOOL orientation = !strcmp( name, "orientation");
        char prefixed[ 256];
        snprintf( prefixed, sizeof prefixed, orientation ? "horos_%sArray" : "horos_%s", name);
        v = class_getInstanceVariable( [o class], prefixed);
    }
    if( !v) { fprintf( stderr, "no ivar %s\n", name); exit( 3); }
    return (char*) o + ivar_getOffset( v);
}
#define IV(type, name) (*(type*) ivar( pix, #name))

static NSString *hexd( double v) { return [NSString stringWithFormat: @"%a", v]; }
static NSString *fnv( const void *data, long count)
{
    const unsigned char *b = (const unsigned char*) data;
    unsigned long long h = 1469598103934665603ULL;
    for( long i = 0; b && i < count; i++) { h ^= b[ i]; h *= 1099511628211ULL; }
    return [NSString stringWithFormat: @"%016llx", h];
}

static void emit( NSDictionary *record)
{
    NSData *json = [NSJSONSerialization dataWithJSONObject: record options: NSJSONWritingSortedKeys error: nil];
    printf( "%s\n", [[[[NSString alloc] initWithData: json encoding: NSUTF8StringEncoding] autorelease] UTF8String]);
    fflush( stdout);
}

static NSDictionary *state( DCMPix *pix, float *external)
{
    long w = IV( long, width), h = IV( long, height);
    float *f = IV( float*, fImage);
    NSMutableArray *orientation = [NSMutableArray array];
    for( int i = 0; i < 9; i++) [orientation addObject: hexd( ((double*) ivar( pix, "orientation"))[ i])];
    NSMutableArray *head = [NSMutableArray array];
    for( long i = 0; f && i < MIN( 6, w * h); i++)
        [head addObject: IV( BOOL, isRGB) ? [NSString stringWithFormat: @"%08x", ((unsigned int*) f)[ i]] : hexd( f[ i])];
    return @{ @"size": @[@(w), @(h)], @"rgb": @(IV( BOOL, isRGB)), @"pixels": f ? fnv( f, w * h * 4) : @"none", @"head": head,
              @"external": @(f != nil && f == external), @"notAbleToLoad": @(IV( BOOL, notAbleToLoadImage)),
              @"spacing": @[hexd( IV( double, pixelSpacingX)), hexd( IV( double, pixelSpacingY)), hexd( IV( double, pixelRatio))],
              @"slice": @[hexd( IV( double, sliceThickness)), hexd( IV( double, sliceInterval)), hexd( IV( double, sliceLocation))],
              @"origin": @[hexd( IV( double, originX)), hexd( IV( double, originY)), hexd( IV( double, originZ)), @(IV( BOOL, isOriginDefined))],
              @"orientation": orientation,
              @"window": @[hexd( IV( float, wl)), hexd( IV( float, ww)), hexd( IV( float, savedWL)), hexd( IV( float, savedWW))]};
}

static void ybr( void)
{
    DCMPix *pix = [[DCMPix alloc] initWithPath: nil :0 :1 :nil :0 :0 isBonjour: NO imageObj: nil];
    int w = 6, h = 4;
    unsigned char in[ 6 * 4 * 3], partial[ 6 * 4 * 3];
    for( int i = 0; i < 6 * 4 * 3; i++) in[ i] = (unsigned char) (i * 37 + 11);
    // YBR_PARTIAL_422 within range: Y 100...199 (two a pair), Cb and Cr below 40.
    for( int i = 0; i < 6 * 4 * 3; i++) partial[ i] = (unsigned char) (i % 4 < 2 ? 100 + (i * 37) % 100 : (i * 13) % 40);
    for( long kind = 6; kind <= 10; kind++)
        for( char planar = 0; planar <= 2; planar++)
        {
            unsigned char *out = [pix ConvertYbrToRgb: kind == 9 ? partial : in :w :h :kind :planar];
            emit( @{ @"name": [NSString stringWithFormat: @"ybr-%ld-%d", kind, planar], @"rgb": out ? fnv( out, w * h * 3) : @"null"});
            free( out);
        }
    // Out of range, where the Objective-C's Debug and Release builds disagreed.
    unsigned char *wide = [pix ConvertYbrToRgb: in :w :h :9 :0];
    NSMutableString *bytes = [NSMutableString string];
    for( int i = 0; i < w * h * 3; i++) [bytes appendFormat: @"%02x", wide[ i]];
    emit( @{ @"name": @"ybr-partial-wide", @"bytes": bytes});
    free( wide);
    [pix release];
}

static void fromImage( void)
{
    // 7 by 5 points at 2 pixels a point, in sRGB whatever the screen: the
    // second colour is laid half-transparent over the first, and the two are
    // mixed in the colour space of what is drawn into.
    NSBitmapImageRep *bitmap = [[[NSBitmapImageRep alloc] initWithBitmapDataPlanes: NULL pixelsWide: 14 pixelsHigh: 10
        bitsPerSample: 8 samplesPerPixel: 4 hasAlpha: YES isPlanar: NO colorSpaceName: NSCalibratedRGBColorSpace
        bytesPerRow: 0 bitsPerPixel: 0] autorelease];
    bitmap = [bitmap bitmapImageRepByRetaggingWithColorSpace: [NSColorSpace sRGBColorSpace]];
    [bitmap setSize: NSMakeSize( 7, 5)];
    [NSGraphicsContext saveGraphicsState];
    [NSGraphicsContext setCurrentContext: [NSGraphicsContext graphicsContextWithBitmapImageRep: bitmap]];
    [[NSColor colorWithCalibratedRed: 0.2 green: 0.6 blue: 0.9 alpha: 1] set];
    NSRectFill( NSMakeRect( 0, 0, 7, 5));
    [[NSColor colorWithCalibratedRed: 1 green: 0.1 blue: 0.3 alpha: 0.5] set];
    NSRectFillUsingOperation( NSMakeRect( 2, 1, 3, 2), NSCompositingOperationSourceOver);
    [[NSGraphicsContext currentContext] flushGraphics];
    [NSGraphicsContext restoreGraphicsState];
    NSImage *image = [[[NSImage alloc] initWithSize: NSMakeSize( 7, 5)] autorelease];
    [image addRepresentation: bitmap];
    // What a locked image would have been drawn into here: the control that
    // says which screen this run saw.
    NSImage *locked = [[[NSImage alloc] initWithSize: NSMakeSize( 1, 1)] autorelease];
    [locked lockFocus];
    NSRectFill( NSMakeRect( 0, 0, 1, 1));
    [locked unlockFocus];
    CGImageRef snapshot = [locked CGImageForProposedRect: NULL context: nil hints: nil];
    NSString *space = snapshot ? [(NSString*) CGColorSpaceCopyName( CGImageGetColorSpace( snapshot)) autorelease] : nil;
    emit( @{ @"name": @"screen", @"lockFocus": @[@(snapshot ? CGImageGetWidth( snapshot) : 0), space ?: @"unnamed"]});
    for( NSImage *candidate in @[image, [[[NSImage alloc] initWithSize: NSMakeSize( 0, 0)] autorelease]])
    {
        DCMPix *pix = [[DCMPix alloc] initWithPath: nil :0 :1 :nil :0 :0 isBonjour: NO imageObj: nil];
        [pix getDataFromNSImage: candidate];
        NSMutableDictionary *record = [[state( pix, nil) mutableCopy] autorelease];
        record[ @"name"] = candidate == image ? @"nsimage-direct" : @"nsimage-empty";
        emit( record);
        [pix release];
    }
}

int main( int argc, char **argv)
{
    @autoreleasepool
    {
        [NSApplication sharedApplication];
        HorosTIFFInitialize();
        NSArray *cases = [NSJSONSerialization JSONObjectWithData: [NSData dataWithContentsOfFile: [NSString stringWithUTF8String: argv[ 1]]] options: 0 error: nil];
        for( NSDictionary *c in cases)
        {
            @autoreleasepool
            {
                fprintf( stderr, "\n@@CASE %s\n", [c[ @"name"] UTF8String]);
                float *external = nil;
                if( [c[ @"external"] boolValue])
                {
                    external = (float*) malloc( 4096 * 4);
                    for( int i = 0; i < 4096; i++) external[ i] = -12345.5f;
                }
                DCMPix *pix = [[DCMPix alloc] initWithPath: c[ @"path"] :0 :1 :external :[c[ @"frame"] longValue] :[c[ @"serie"] longValue] isBonjour: NO imageObj: nil];
                if( c[ @"savedWidth"]) IV( int, savedWidthInDB) = [c[ @"savedWidth"] intValue];
                if( c[ @"savedHeight"]) IV( int, savedHeightInDB) = [c[ @"savedHeight"] intValue];
                [pix CheckLoad];
                NSMutableDictionary *record = [[state( pix, external) mutableCopy] autorelease];
                record[ @"name"] = c[ @"name"];
                emit( record);
                if( [c[ @"revert"] boolValue])
                {
                    // As the viewer's commands: grey to colour, or colour to grey, then Revert Series.
                    // What the second reading logs is its own case's.
                    fprintf( stderr, "\n@@CASE reverted-%s\n", [c[ @"name"] UTF8String]);
                    BOOL colour = IV( BOOL, isRGB);
                    if( colour) [pix ConvertToBW: 3];
                    else [pix ConvertToRGB: 3 :127 :256];
                    BOOL converted = IV( BOOL, isRGB) != colour;
                    [pix revert: NO];
                    [pix CheckLoad];
                    record = [[state( pix, external) mutableCopy] autorelease];
                    record[ @"name"] = [@"reverted-" stringByAppendingString: c[ @"name"]];
                    record[ @"converted"] = @(converted);
                    emit( record);
                }
                [pix release];
            }
        }
        fprintf( stderr, "\n@@CASE ybr\n");
        ybr();
        fprintf( stderr, "\n@@CASE nsimage\n");
        fromImage();
    }
    return 0;
}
'''


def compile_pix(source_text, folder):
    command = object_probe.compile_command(PIX, CONFIGURATION)
    folder.mkdir(parents=True, exist_ok=True)
    source = folder / 'DCMPix.m'
    # A DCMPix.m from before the Swift extensions, against the headers of today.
    source.write_bytes(app_object_probe.dcmpix_source_for_current_headers(source_text))
    obj = folder / 'DCMPix.o'
    built = subprocess.run(command + ['-c', str(source), '-o', str(obj)], capture_output=True, text=True)
    if built.returncode:
        raise RuntimeError('DCMPix.m does not compile:\n' + built.stderr[-3000:])
    return obj


# Makes every screen answer Display P3 as its colour space, which is what a
# locked image is then drawn in, as on a display with a profile of its own.
DISPLAY_P3_SCREEN = r'''
static NSColorSpace *ProbeScreenColourSpace( id self, SEL _cmd) { return [NSColorSpace displayP3ColorSpace]; }
__attribute__((constructor)) static void ProbePinScreenColourSpace( void)
{
    method_setImplementation( class_getInstanceMethod( [NSScreen class], @selector( colorSpace)), (IMP) ProbeScreenColourSpace);
}
'''


def run_probe(obj, folder, cases_file, swift_class=False, backing_scale=2, display_p3=False):
    """The records of every case, with every screen answering `backing_scale`:
    2, that of the records, unless asked otherwise. With `display_p3`, every
    screen also answers that colour space instead of its own."""
    probe, stand_ins = PROBE, ('HorosFileRevision', 'HorosMissingPixelsReason')
    if swift_class:
        # The Swift class asks the app's Swift for the file revision and the
        # sentences, which are linked with it: no stand-ins for them.
        probe = probe[:probe.index('// STAND-INS\n')] + probe[probe.index('// END OF STAND-INS\n'):]
        stand_ins = ()
    pinned = roi_harness.RECORDED_BACKING_SCALE
    assert 'return 2.0;' in pinned
    (folder / 'probe.mm').write_text(probe + pinned.replace('return 2.0;', 'return %r;' % float(backing_scale))
                                     + (DISPLAY_P3_SCREEN if display_p3 else ''))
    frameworks = LIBTIFF.parent
    run = app_object_probe.link_and_run(
        folder, [folder / 'probe.mm'], [obj, *C_LIBRARIES, LIBTIFF], [cases_file],
        probe_classes=('DicomFile', 'PluginManager', *stand_ins, 'ProbeDecoder', 'ProbeBundle'),
        flags=('-Wl,-rpath,' + str(frameworks),), timeout=600)
    if run.returncode:
        done = [json.loads(line)['name'] for line in run.stdout.splitlines() if line.startswith('{')]
        raise RuntimeError('the probe failed (exit %d) after %s:\n%s' % (run.returncode, done[-1:], run.stderr[-3000:]))
    records = {}
    for line in run.stdout.splitlines():
        if line.startswith('{'):
            record = json.loads(line)
            records[record.pop('name')] = record
    # What each case logged, without the time, process and thread NSLog puts first.
    logs, name = {}, None
    for line in run.stderr.splitlines():
        if line.startswith('@@CASE '):
            name = line[len('@@CASE '):]
            logs[name] = []
        elif name and line.strip():
            text = line.split('] ', 1)[1] if line[:4].isdigit() and '] ' in line else line
            logs[name].append(text)
    for name, lines in logs.items():
        if name in records:
            records[name]['log'] = lines
    # Buffers the reading allocates and never writes: their bytes are whatever
    # malloc gave, so only their presence is compared. The YBR conversion of a
    # kind it does not know, or of a planar configuration past 1.
    for name, record in records.items():
        if name.startswith('ybr-') and name != 'ybr-partial-wide':
            kind, planar = map(int, name.split('-')[1:])
            if record['rgb'] != 'null' and (planar > 1 or kind not in (7, 8, 9)):
                record['rgb'] = 'unwritten'
    return records


def partial_wide():
    """YBR_PARTIAL_422 of the probe's wide input by the Release rule: each product
    of Y fused into the sum before it, the double cut to an int, its low byte."""
    source = [(i * 37 + 11) % 256 for i in range(6 * 4 * 3)]

    def byte(d):
        return int(max(min(d, 2147483647), -2147483648)) & 0xFF

    out = []
    for pair in range(6 * 4 // 2):
        y0, y1, b, r = source[4 * pair:4 * pair + 4]
        for y in (y0, y1):
            out.append(byte(math.fma(1.596, r, math.fma(1.1685, y, 0.0389 * b))))
            out.append(byte(math.fma(-0.813, r, math.fma(1.1685, y, -(0.401 * b)))))
            out.append(byte(math.fma(1.1685, y, 2.024 * b)))
    return bytes(out).hex()


def fl(text):
    return float.fromhex(text)


def f32(value):
    return struct.unpack('<f', struct.pack('<f', value))[0]


def hashed(data):
    """The probe's hash of the bytes of an image."""
    h = 1469598103934665603
    for byte in data:
        h = ((h ^ byte) * 1099511628211) & 0xFFFFFFFFFFFFFFFF
    return '%016x' % h


def pixels(values):
    """The probe's hash of an image of float `values`."""
    return hashed(struct.pack('<%df' % len(values), *values))


def signed16(values):
    return [v - 65536 if v >= 32768 else v for v in values]


# Read again after a conversion between grey and colour: whether each is colour.
# The revision of the last Objective-C class has no such records.
REVERTED = {'nifti-type-4': False, 'analyze-16': False, 'biorad-8-z1': False, 'lsm-16-z1': False, 'lsm-8-compressed-z1': False,
            'nifti-type-128': True, 'png-rgb': True, 'pdf-page1': True}


def check_reverted(records):
    """Takes the records of the images read again out of `records` and checks them against the first readings."""
    for name, colour in REVERTED.items():
        first, again = records[name], records.pop('reverted-' + name)
        if not again['converted']:
            failures.append('%s was not converted, so reverting it says nothing' % name)
        if bool(again['rgb']) != colour or any(again[field] != first[field] for field in ('size', 'rgb', 'head', 'pixels')):
            failures.append('%s converted and reverted is %s, not the image first read, %s' % (
                name, *({k: record[k] for k in ('size', 'rgb', 'head', 'pixels')} for record in (again, first))))
        if again['log'] != first['log']:
            failures.append('%s read again logs %s, and %s the first time' % (name, again['log'], first['log']))


# The cases the Objective-C read wrongly, checked by check_expectations instead
# of against its records: a 16-bit TIFF whose SampleFormat is signed integer
# was read as unsigned; a floating point TIFF was stretched to 0...16000, page
# by page; Bio-Rad 16-bit samples above 32767 came out negative and
# the last note was read twice; a big-endian Analyze float image was not swapped.
CORRECTED = ('tiff-16-signed', 'tiff-16-signed-negative', 'tiff-32-float', 'nifti-negative-pair', 'nifti-scaled-oblique',
             # Bio-Rad: 16-bit samples were read signed, and the last note twice.
             'biorad-16-high',
             # Analyze floats in the other byte order were not swapped.
             'analyze-float-big-endian',
             # 32-bit integers were cut to 16, and what is not read was an image of
             # zeros, colour among it; the others have no record.
             'analyze-32', 'analyze-32-big-endian', 'analyze-rgb',
             'analyze-double', 'analyze-double-big-endian', 'analyze-missing', 'analyze-complex',
             # A PDF page had no paper: black wherever nothing was drawn.
             'pdf-page0', 'pdf-page1',
             # A NaN left the window without a value, and the image black; they have no record.
             'nifti-missing', 'nifti-all-missing',
             # A grey PNG of 16 bits was cut to its high bytes, as a colour; the others have no record.
             'png-grey16', 'png-grey12', 'png-grey8', 'png-grey16-alpha')


# Expected LPS position, orientation including the normal, signed interval,
# slice location and in-plane spacing. All distances are in millimetres.
AXIAL = (-1, 0, 0, 0, -1, 0, 0, 0, 1)
NIFTI_GEOMETRY = {
    **{f'nifti-type-{t}': ((0, 0, 3), AXIAL, 3, 3) for t in NIFTI_TYPES},
    'nifti-pair': ((0, 0, 0), AXIAL, 3, 0),
    'nifti-pair-big-endian': ((-8, 6, 16), AXIAL, 3, 16),
    'nifti-in-volume': ((0, 0, 6), AXIAL, 3, 6),
    'nifti-qfac-negative': ((0, 0, -6), AXIAL, -3, -6),
    'nifti-sagittal': ((-3, 0, 0), (0, -1, 0, 0, 0, -1, 1, 0, 0), -3, -3),
    'nifti-coronal': ((0, -3, 0), (1, 0, 0, 0, 0, 1, 0, -1, 0), 3, -3),
    'nifti-coronal-flipped': ((0, 6, 0), (-1, 0, 0, 0, 0, -1, 0, -1, 0), -3, 6),
    'nifti-axial-turned': ((0, 0, 0), (0, -1, 0, 1, 0, 0, 0, 0, 1), 3, 0),
    'nifti-i-superior': ((0, 0, 0), (0, 0, -1, -1, 0, 0, 0, 1, 0), -3, 0),
    'nifti-negative-pair': ((0, 0, 3), AXIAL, 3, 3),
    'nifti-scaled-oblique': ((-8, 2.4, 14.8), (1, 0, 0, 0, 0.8, 0.6, 0, -0.6, 0.8), 3, 15.475),
}


TIFF_PLANAR = ('tiff-rgb8-planar', 'tiff-rgb8-planar-grey', 'tiff-rgb16-planar')


def reference_fields(name, record):
    if record is not None and (name in TIFF_PLANAR or name == 'tiff-16-in-volume'):
        # All fields except these two still have to match the historical records.
        return {k: v for k, v in record.items() if k not in ('head', 'pixels')}
    if name not in NIFTI_GEOMETRY or record is None:
        return record
    return {k: v for k, v in record.items() if k not in ('origin', 'orientation', 'slice', 'spacing')}


def check_expectations(records, cases_folder, stack_expectations):
    def expect(condition, message):
        if not condition:
            failures.append(message)

    def floats(name):
        return records[name]

    expect(len(records) > 60, 'only %d records' % len(records))
    for name, record in records.items():
        if name.startswith('ybr'):
            continue
        expect('size' in record, '%s has no state' % name)
    t16 = records['tiff-16-frame1']
    expect(t16['size'] == [6, 4] and not t16['rgb'] and [fl(v) for v in t16['head']] == ramp(6, 9, 1001, 65536),
           'the second page of a 16-bit TIFF is %r' % t16['head'])
    # A 16-bit TIFF with a signed SampleFormat, every sample read with its sign.
    for name, start in (('tiff-16-signed', 0), ('tiff-16-signed-negative', 30000)):
        expected = signed16(ramp(24, start, 2777, 65536))
        s16 = records[name]
        expect([fl(v) for v in s16['head']] == expected[:6] and s16['pixels'] == pixels(expected),
               '%s is %r (%s), not read signed' % (name, s16['head'], s16['pixels']))
    # A floating point TIFF keeps the values of the file.
    written, f32tiff = [f32(math.cos(i * 0.4) * 75.5 - 3) for i in range(24)], records['tiff-32-float']
    expect(f32tiff['size'] == [6, 4] and not f32tiff['rgb'] and [fl(v) for v in f32tiff['head']] == written[:6]
           and f32tiff['pixels'] == pixels(written),
           'tiff-32-float is %r (%s), not the floats written' % (f32tiff['head'], f32tiff['pixels']))
    expect([fl(v) for v in records['tiff-8']['head']] == ramp(6, 5, 41, 256), 'an 8-bit TIFF is %r' % records['tiff-8']['head'])
    expect(records['tiff-rgb8-contig']['rgb'] and not records['tiff-rgb8-contig-grey']['rgb'],
           'RGB pages are not told from grey ones')
    for name in TIFF_PLANAR:
        interleaved = records[name.replace('planar', 'contig')]
        expect(all(records[name][field] == interleaved[field] for field in ('head', 'pixels', 'rgb', 'size')),
               f'{name} differs from the interleaved raster')
    for name, expected in stack_expectations.items():
        record = records[name]
        if expected is None:
            expect(record['notAbleToLoad'], f'{name} returned a missing or incomplete page')
        else:
            actual = (record['size'], record['rgb'], record['pixels'])
            expect(not record['notAbleToLoad'] and actual == expected, f'{name} is {actual}, expected {expected}')
    expect(records['tiff-16-in-volume']['size'] == [4, 3] and records['tiff-16-in-volume']['external'],
           'a TIFF in a volume is not clamped to the database size: %r' % records['tiff-16-in-volume']['size'])
    cropped = [v for i, v in enumerate(ramp(18, 0, 2777, 65536)) if i % 6 < 4]
    expect(records['tiff-16-in-volume']['pixels'] == pixels(cropped), 'the volume crop lost the TIFF row stride')
    expect(records['tiff-broken']['notAbleToLoad'], 'a broken TIFF was read')
    fv = records['fluoview-ch0-z1']
    expect([fl(v) for v in fv['origin'][:3]] == [1.5, -0.75, (3000 + 2000) / 1000] and [fl(v) for v in fv['spacing'][:2]] == [0.25, 0.5],
           'the FluoView geometry is %r %r' % (fv['origin'], fv['spacing']))
    expect([fl(v) for v in records['fluoview-ch1-z0']['head']] == ramp(6, 1000, 77, 4000),
           'the FluoView directory of channel 1 is not the third page: %r' % records['fluoview-ch1-z0']['head'])
    l16 = records['lsm-16-z1']
    expect([fl(v) for v in l16['head']] == ramp(6, 11, 23, 1 << 15) and [fl(v) for v in l16['spacing'][:2]] == [0.3e-6 * 1000, 0.4e-6 * 1000],
           'the LSM 16-bit frame is %r %r' % (l16['head'], l16['spacing']))
    expect([fl(v) for v in records['lsm-8-two-channels-ch1']['head']] == ramp(6, 11 + 50, 24, 256),
           'the second LSM channel is %r' % records['lsm-8-two-channels-ch1']['head'])
    expect(records['lsm-8-channel-too-high']['notAbleToLoad'], 'a channel past the last was read')
    b8 = records['biorad-8-z1']
    expect([fl(v) for v in b8['head']] == ramp(48, 3, 37, 256)[24:30], 'the Bio-Rad frame is %r' % b8['head'])
    expect([fl(v) for v in b8['spacing'][:2]] == [0.25, 0.375] and fl(b8['slice'][0]) == f32(1.2) / f32(0.95),
           'the Bio-Rad notes gave %r %r' % (b8['spacing'], b8['slice']))
    expect([fl(v) for v in b8['window']] == [127, 256, 127, 256], 'the Bio-Rad window is %r' % b8['window'])
    high, values = records['biorad-16-high'], ramp(24, 40000, 997, 65536)
    expect([fl(v) for v in high['head']] == values[:6] and high['pixels'] == pixels(values),
           'Bio-Rad 16-bit samples above 32767 are %r (%s), not read unsigned' % (high['head'], high['pixels']))
    expect(high['log'] == ['Set zCorrection factor = 0.950000'], 'the last Bio-Rad note was not read once: %r' % high['log'])
    n4 = records['nifti-type-4']
    expect(n4['size'] == [5, 4] and [fl(v) for v in n4['spacing'][:2]] == [0.5, 0.75] and fl(n4['slice'][1]) == 3.0,
           'a NIfTI frame is %r %r %r' % (n4['size'], n4['spacing'], n4['slice']))
    for name, (origin, orientation, interval, location) in NIFTI_GEOMETRY.items():
        record = records[name]
        spacing = (0.75, 0.5) if name == 'nifti-i-superior' else (0.5, 0.75)
        expect(record['origin'][3], f'{name} has no origin')
        for field, expected in [('origin', origin), ('orientation', orientation), ('slice', (3, interval, location)),
                                ('spacing', (*spacing, 1))]:
            actual = list(map(fl, record[field][:len(expected)]))
            expect(len(actual) == len(expected) and all(abs(a - b) < 1e-5 for a, b in zip(actual, expected)),
                   f'{name} {field} is {actual}, expected {expected}')
    expect(records['nifti-type-128']['rgb'], 'RGB24 NIfTI is not colour')
    expect(records['nifti-type-32']['notAbleToLoad'], 'a complex NIfTI was shown')
    expect(records['nifti-truncated']['notAbleToLoad'] and records['nifti-pair-truncated']['notAbleToLoad'],
           'a NIfTI cut short was shown')
    raw = nifti_volume(4, 5, 4, 3)[40:]
    expect(records['nifti-pair-big-endian']['pixels'] == pixels(raw), 'the big-endian NIfTI lost its frame')
    expect(records['nifti-scaled-oblique']['pixels'] == pixels([v * 2 - 1024 for v in raw]),
           'the oblique NIfTI lost the calibrated samples of its third frame')
    floating = nifti_volume(16, 5, 4, 3)[20:40]
    expect(records['nifti-negative-pair']['pixels'] == pixels([f32(v) * -0.5 + 10 for v in floating]),
           'the big-endian float NIfTI lost the calibrated samples of its second frame')
    # Where a map has no value it shows the lowest one of the frame.
    present = [f32(v) for i, v in enumerate(floating, 20) if i not in NIFTI_MISSING]
    shown = [min(present) if i in NIFTI_MISSING else f32(v) for i, v in enumerate(floating, 20)]
    expect(records['nifti-missing']['pixels'] == pixels(shown) and not records['nifti-missing']['notAbleToLoad'],
           'a NIfTI frame with NaN is %r, not its values over the lowest' % records['nifti-missing']['head'])
    expect(records['nifti-all-missing']['pixels'] == pixels([0] * 20) and not records['nifti-all-missing']['notAbleToLoad'],
           'a NIfTI frame of nothing but NaN is %r' % records['nifti-all-missing'])
    a16 = records['analyze-16-big-endian']
    expect([fl(v) for v in a16['head']] == [v - 30000 for v in ramp(6, 0, 2777, 60000)],
           'a big-endian Analyze image is %r' % a16['head'])
    # Analyze floats: frame 1 little endian, frame 0 big endian, the values written.
    sines = [f32(math.sin(i) * 300) for i in range(48)]
    for name, frame in (('analyze-float', 1), ('analyze-float-big-endian', 0)):
        values = sines[frame * 24:(frame + 1) * 24]
        expect([fl(v) for v in records[name]['head']] == values[:6] and records[name]['pixels'] == pixels(values),
               '%s is %r (%s), not the floats written' % (name, records[name]['head'], records[name]['pixels']))
    for name, frame, written in (('analyze-32', 1, ANALYZE_32), ('analyze-32-big-endian', 0, ANALYZE_32),
                                 ('analyze-double', 1, ANALYZE_DOUBLE), ('analyze-double-big-endian', 0, ANALYZE_DOUBLE)):
        values = [f32(v) for v in written[frame * 24:(frame + 1) * 24]]
        expect(records[name]['pixels'] == pixels(values), '%s is %r, not the values written, %r' % (name, records[name]['head'], values[:6]))
    expect(records['analyze-missing']['pixels'] == pixels([-1.5, -1.5, 2.5, -1.5] * 6),
           'an Analyze frame with NaN is %r, not its values over the lowest' % records['analyze-missing']['head'])
    for name, datatype in (('analyze-rgb', 128), ('analyze-complex', 32)):
        expect(records[name]['notAbleToLoad'] and any('holds datatype %d, which is not shown' % datatype in line for line in records[name]['log']),
               '%s is not refused as unreadable: %r' % (name, records[name]))
    expect(records['analyze-truncated']['notAbleToLoad'], 'an Analyze image cut short was read')
    expect(records['png-rgb']['rgb'] and records['png-rgb']['size'] == [6, 4], 'a PNG is %r' % records['png-rgb']['size'])
    expect(records['png-in-volume']['size'] == [4, 3], 'a PNG in a volume is %r' % records['png-in-volume']['size'])
    rows = [v for y in range(4) for v in ramp(6, 3000 * y, 9001, 65536)]
    bytes8 = [v for y in range(4) for v in ramp(6, 30 * y, 41, 256)]
    for name, expected in (
            ('png-grey16', ([6, 4], False, pixels(rows))),
            ('png-grey12', ([64, 64], False, pixels(range(4096)))),
            ('png-grey8', ([6, 4], True, hashed(b''.join(bytes((v, v, v, v)) for v in bytes8))))):
        actual = tuple(records[name][field] for field in ('size', 'rgb', 'pixels'))
        expect(actual == expected, '%s is %r, not the values written, %r' % (name, actual, expected))
    expect(records['png-grey16-alpha']['rgb'] and records['png-grey16-alpha']['size'] == [6, 4],
           'a grey PNG with transparency is no longer a colour image: %r' % records['png-grey16-alpha'])
    expect(records['pdf-page0']['pixels'] != records['pdf-page1']['pixels'], 'the two PDF pages are the same image')
    # The pages paint one rectangle away from the top: the first row is paper,
    # white and opaque, at 2 pixels a point.
    for name in ('pdf-page0', 'pdf-page1'):
        page = records[name]
        expect(page['rgb'] and page['size'] == [96, 72] and page['head'] == ['ffffffff'] * 6,
               '%s is %r %r, not a page of 96 x 72 on white paper' % (name, page['size'], page['head']))
    expect(records['plugin-format']['size'] == [5, 3] and [fl(v) for v in records['plugin-format']['head']] == [i * 2.5 - 7 for i in range(6)],
           'the plugin image is %r' % records['plugin-format'])
    expect(records['unknown-extension']['notAbleToLoad'] and records['unknown-extension']['size'] == [128, 128],
           'an unknown file is %r' % records['unknown-extension']['size'])
    expect(records['unknown-in-volume']['size'] == [7, 3], 'an unknown file in a volume is %r' % records['unknown-in-volume']['size'])
    expect(records['zip']['rgb'] and records['zip']['size'][0] > 0, 'the zip icon is %r' % records['zip'])
    # The NSImage handed over as it is: 7 x 5 points drawn at 2 pixels a point
    # in sRGB, every pixel opaque. The first colour, calibrated (0.2, 0.6, 0.9),
    # is (61, 171, 235) in sRGB; the second, calibrated (1, 0.1, 0.3), is
    # (255, 55, 94), laid half over the first on the 3 x 2 points at (2, 1):
    # rows 4 to 7 from the top, columns 4 to 9, each sample midway to within
    # the rounding of the mixing. The whole picture, not only its first pixels.
    first, second, mixed = (61, 171, 235), (255, 55, 94), (0x9e, 0x70, 0xa4)
    expect(all(abs(m - (a + b) / 2) <= 1.5 for m, a, b in zip(mixed, first, second)), 'the mixed colour is not midway')
    picture = b''.join(bytes((255, *(mixed if 4 <= y < 8 and 4 <= x < 10 else first))) for y in range(10) for x in range(14))
    direct = records['nsimage-direct']
    expect(direct['rgb'] and direct['size'] == [14, 10] and direct['head'] == ['ebab3dff'] * 6 and direct['pixels'] == hashed(picture),
           'the NSImage handed over is %r %r %s, not the picture drawn (%s)' % (direct['size'], direct['head'], direct['pixels'], hashed(picture)))
    if 'movie-frame1' in records:
        expect(records['movie-frame1']['rgb'] and records['movie-frame1']['size'] == [32, 24], 'the movie frame is %r' % records['movie-frame1'])
    expect(records['ybr-7-0']['rgb'] != 'null' and records['ybr-8-1']['rgb'] == 'null', 'YBR planar rules: %r' % (records['ybr-8-1'],))


with tempfile.TemporaryDirectory(prefix='horos-non-dicom-') as directory:
    work = Path(directory)
    files = work / 'files'
    files.mkdir()
    cases, stack_expectations = fixtures(files)
    cases_file = work / 'cases.json'
    entries = []
    for name, path, frame, serie, options in cases:
        entry = {'name': name, 'path': str(files / path), 'frame': frame, 'serie': serie}
        entry.update(options)
        if not roi_harness.objc_class() and name in REVERTED:
            entry['revert'] = True
        entries.append(entry)
    cases_file.write_text(json.dumps(entries))

    swift_class = not roi_harness.objc_class()
    current = b'' if swift_class else (ROOT / PIX).read_bytes()
    current_text = current.decode('latin1')
    delegates = OBJC_MARKER not in current_text
    if swift_class:
        # No revision of DCMPix.m links with the Swift class: the reference is
        # what this test recorded against the last Objective-C class.
        reference = None
    elif len(sys.argv) > 1:
        reference = sys.argv[1]
    elif not delegates:
        reference = None
    elif OBJC_MARKER in show('HEAD', PIX).decode('latin1'):
        reference = 'HEAD'
    else:
        reference = before_text_removed(PIX, OBJC_MARKER)

    try:
        if swift_class:
            (work / 'current').mkdir()
            records = run_probe(OBJECTS / 'DCMPix.o', work / 'current', cases_file, swift_class=True)
            # The same files on a display of scale 1 and of another colour
            # profile: an image, and a PDF page above all, must not change
            # size nor pixels with the screen.
            (work / 'current-1x').mkdir()
            at_1x = run_probe(OBJECTS / 'DCMPix.o', work / 'current-1x', cases_file, swift_class=True, backing_scale=1,
                              display_p3=True)
            # The control: what a locked image is drawn into did follow the
            # screen in each run, or the second run has shown nothing.
            screen, other = records.pop('screen', {}).get('lockFocus'), at_1x.pop('screen', {}).get('lockFocus')
            if not screen or screen[0] != 2 or other != [1, 'kCGColorSpaceDisplayP3']:
                failures.append('the screens the two runs saw are %s and %s, not one of scale 2 and one of scale 1 in Display P3' % (screen, other))
            for name in sorted(set(records) | set(at_1x)):
                if records.get(name) != at_1x.get(name):
                    new, old = at_1x.get(name) or {}, records.get(name) or {}
                    keys = sorted(k for k in set(new) | set(old) if new.get(k) != old.get(k))
                    failures.append('%s changes with the screen in %s: %s at scale 1 in Display P3 against %s at scale 2' % (
                        name, keys, str({k: new.get(k) for k in keys})[:300], str({k: old.get(k) for k in keys})[:300]))
        else:
            records = run_probe(compile_pix(current, work / 'current'), work / 'current', cases_file)
            records.pop('screen', None)
    except RuntimeError as error:
        print('FAIL: %s' % error)
        sys.exit(1)
    if swift_class:
        check_reverted(records)
    check_expectations(records, files, stack_expectations)
    # This checkout converts an out-of-range YBR to a byte in every configuration as the
    # Objective-C's Release build did; its Debug build saturated at zero instead.
    wide = records.pop('ybr-partial-wide', {}).get('bytes')
    if delegates and wide != partial_wide():
        failures.append('YBR_PARTIAL_422 out of range is %s, not the Release rule %s' % (wide, partial_wide()))
    # A Bio-Rad note too short to name its axis: the Objective-C raised NSRangeException,
    # which -CheckLoad caught, leaving the image without pixels and not marked unreadable.
    # This checkout stops at the same note and the image is the one shown for a file not read.
    short = records.pop('biorad-short-axis', {})
    if delegates and not (short.get('notAbleToLoad') and short.get('pixels') != 'none'
                          and any('note too short to name its axis (AXIS_)' in line for line in short.get('log', []))):
        failures.append('a Bio-Rad note too short for its axis is not refused as unreadable: %s' % str(short)[:400])
    if os.environ.get('HOROS_NON_DICOM_RECORDS'):
        Path(os.environ['HOROS_NON_DICOM_RECORDS']).write_text(json.dumps(records, indent=1, sort_keys=True))
    if swift_class:
        reference = 'the records of the last Objective-C class'
        try:
            golden = roi_harness.golden(GOLDEN, CONFIGURATION)
        except LookupError as error:
            print('FAIL: %s' % error)
            sys.exit(1)
        # The log names the files in this run's temporary folder, and the
        # records the folder of the run that wrote them.
        records, golden = (json.loads(re.sub(r'/[^"]*?/horos-non-dicom-[^/"]+/', '<work>/', json.dumps(r)))
                           for r in (records, golden))
        for name in sorted(set(records) | set(golden)):
            if name in CORRECTED or name in stack_expectations:
                continue
            if reference_fields(name, records.get(name)) != reference_fields(name, golden.get(name)):
                new, old = records.get(name) or {}, golden.get(name) or {}
                keys = sorted(k for k in set(new) | set(old) if new.get(k) != old.get(k))
                failures.append('%s differs from %s in %s: %s against %s' % (
                    name, reference, keys, str({k: new.get(k) for k in keys})[:500], str({k: old.get(k) for k in keys})[:500]))
    elif reference:
        try:
            source = show(reference, PIX)
            previous = run_probe(compile_pix(source, work / 'reference'), work / 'reference', cases_file)
            previous.pop('screen', None)
        except RuntimeError as error:
            print('FAIL: the reference probe: %s' % error)
            sys.exit(1)
        previous.pop('ybr-partial-wide', None)
        before = previous.pop('biorad-short-axis', {})
        if before.get('pixels') != 'none' or not any('CheckLoad Exception' in line for line in before.get('log', [])):
            failures.append('the reference no longer stops on a Bio-Rad note too short for its axis: %s' % str(before)[:400])
        for name in sorted(set(records) | set(previous)):
            if name in CORRECTED or name in stack_expectations:
                continue
            if reference_fields(name, records.get(name)) != reference_fields(name, previous.get(name)):
                new, old = records.get(name) or {}, previous.get(name) or {}
                keys = sorted(k for k in set(new) | set(old) if new.get(k) != old.get(k))
                failures.append('%s differs from %s in %s: %s against %s' % (
                    name, reference[:12], keys, str({k: new.get(k) for k in keys})[:500], str({k: old.get(k) for k in keys})[:500]))
    elif delegates:
        print('note: the history does not reach the Objective-C reading; only the expectations were checked')

for failure in failures:
    print('FAIL: %s' % failure)
if failures:
    sys.exit(1)
if roi_harness.recording_golden():
    roi_harness.golden(GOLDEN, CONFIGURATION, records)
print('PASS: %d non-DICOM cases (TIFF, FluoView, LSM, Bio-Rad, NIfTI, Analyze, NSImage formats, zip, plugin, movie, YBR)%s%s'
      % (len(records), ', checked against %s and synthetic pixels' % (reference if swift_class else reference[:12]) if reference else '',
         ', the same on a screen of scale 2 and on one of scale 1 in Display P3' if swift_class else ''))
