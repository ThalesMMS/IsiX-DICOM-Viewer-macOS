#!/usr/bin/env python3
"""Write small synthetic DICOM files for Finder preview acceptance.

The supported files are Explicit and Implicit VR Little Endian 32x32
monochrome images with grayscale steps that a pixel test can measure.
The unsupported file declares JPEG-LS lossless and does not need a real
JPEG-LS payload: the extension must refuse the transfer syntax before it
treats the bytes as pixels. Nothing here is a clinical image.
"""
import argparse
import hashlib
import struct
from pathlib import Path

IMPLICIT = '1.2.840.10008.1.2'
EXPLICIT = '1.2.840.10008.1.2.1'
BIG_ENDIAN = '1.2.840.10008.1.2.2'
JPEG_LS = '1.2.840.10008.1.2.4.80'
SC = '1.2.840.10008.5.1.4.1.1.7'
CT = '1.2.840.10008.5.1.4.1.1.2'
IMPLEMENTATION = '2.25.141'


def uid(name):
    digest = hashlib.sha256(('horos-finder-preview-' + name).encode()).hexdigest()
    return '2.25.' + str(int(digest[:32], 16))


def even(blob):
    return blob if len(blob) % 2 == 0 else blob + b'\x00'


def explicit(group, element, vr, value):
    tag = struct.pack('<HH', group, element)
    if vr in ('OB', 'OW', 'OF', 'SQ', 'UT', 'UN', 'OD', 'OL', 'UC', 'UR'):
        return tag + vr.encode('ascii') + b'\x00\x00' + struct.pack('<I', len(value)) + value
    return tag + vr.encode('ascii') + struct.pack('<H', len(value)) + value


def implicit(group, element, value):
    return struct.pack('<HH', group, element) + struct.pack('<I', len(value)) + value


def explicit_big(group, element, vr, value):
    """The same element in Explicit VR Big Endian, from a little endian value."""
    if vr in ('US', 'OW'):
        value = b''.join(value[i:i + 2][::-1] for i in range(0, len(value), 2))
    tag = struct.pack('>HH', group, element) + vr.encode('ascii')
    if vr in ('OB', 'OW', 'UN', 'SQ'):
        return tag + b'\x00\x00' + struct.pack('>I', len(value)) + value
    return tag + struct.pack('>H', len(value)) + value


def undefined_item(content):
    return (struct.pack('<HHI', 0xFFFE, 0xE000, 0xFFFFFFFF) + content
            + struct.pack('<HHI', 0xFFFE, 0xE00D, 0))


def unknown_sequence(items, big=False):
    """A private sequence an archive rewrote as UN with undefined length: the
    header follows the file, the items are always Implicit VR Little Endian."""
    order = '>' if big else '<'
    return (struct.pack(order + 'HH', 0x0021, 0x1001) + b'UN\x00\x00' + struct.pack(order + 'I', 0xFFFFFFFF)
            + items + struct.pack('<HHI', 0xFFFE, 0xE0DD, 0))


def ui(text):
    return even(text.encode('ascii'))


def step_pixels(rows=32, columns=32, left=40, right=200):
    return bytes(left if x < columns // 2 else right
                 for y in range(rows) for x in range(columns))


def file_meta(sop, instance, transfer):
    payload = b''.join([
        explicit(0x0002, 0x0001, 'OB', b'\x00\x01'),
        explicit(0x0002, 0x0002, 'UI', ui(sop)),
        explicit(0x0002, 0x0003, 'UI', ui(instance)),
        explicit(0x0002, 0x0010, 'UI', ui(transfer)),
        explicit(0x0002, 0x0012, 'UI', ui(IMPLEMENTATION)),
    ])
    return explicit(0x0002, 0x0000, 'UL', struct.pack('<I', len(payload))) + payload


def image_elements(instance, rows, columns, pixels, syntax, *, sop=SC, allocated=8, stored=None,
                   high=None, signed=False, photometric='MONOCHROME2', window=None,
                   rescale=None, function=None, private=b''):
    def put(group, element, vr, value):
        if syntax == BIG_ENDIAN:
            return explicit_big(group, element, vr, value)
        return explicit(group, element, vr, value) if syntax != IMPLICIT else implicit(group, element, value)

    def decimal(element, number):
        value = str(number).encode('ascii')
        return put(0x0028, element, 'DS', value.ljust(len(value) + len(value) % 2))

    if stored is None:
        stored = allocated
    if high is None:
        high = stored - 1
    attributes = []
    if window:
        attributes.extend([decimal(0x1050, window[0]), decimal(0x1051, window[1])])
    if rescale:
        attributes.extend([decimal(0x1052, rescale[0]), decimal(0x1053, rescale[1])])
    if function:
        attributes.append(put(0x0028, 0x1056, 'CS', function.encode('ascii')))
    return b''.join([
        put(0x0008, 0x0016, 'UI', ui(sop)),
        put(0x0008, 0x0018, 'UI', ui(instance)),
        put(0x0008, 0x0060, 'CS', b'CT' if sop == CT else b'OT'),
        put(0x0010, 0x0010, 'PN', even(b'QA^FinderPreview')),
        put(0x0010, 0x0020, 'LO', even(b'LOCAL-FINDER-PREVIEW')),
        put(0x0020, 0x000D, 'UI', ui(uid('study'))),
        put(0x0020, 0x000E, 'UI', ui(uid('series-' + syntax))),
        private,
        put(0x0028, 0x0002, 'US', struct.pack('<H', 1)),
        put(0x0028, 0x0004, 'CS', photometric.encode('ascii').ljust(12)),
        put(0x0028, 0x0010, 'US', struct.pack('<H', rows)),
        put(0x0028, 0x0011, 'US', struct.pack('<H', columns)),
        put(0x0028, 0x0100, 'US', struct.pack('<H', allocated)),
        put(0x0028, 0x0101, 'US', struct.pack('<H', stored)),
        put(0x0028, 0x0102, 'US', struct.pack('<H', high)),
        put(0x0028, 0x0103, 'US', struct.pack('<H', signed)),
        *attributes,
        put(0x7FE0, 0x0010, 'OW' if allocated == 16 else 'OB', even(pixels)),
    ])


def write_dicom(path, transfer, pixels=None, **attributes):
    instance = uid(path.name)
    body = file_meta(attributes.get('sop', SC), instance, transfer)
    body += image_elements(instance, 32, 32, pixels if pixels is not None else step_pixels(),
                           transfer, **attributes)
    path.write_bytes(b'\x00' * 128 + b'DICM' + body)


def generate(output):
    output.mkdir(parents=True, exist_ok=True)
    if any(output.iterdir()):
        raise ValueError('Use an empty output directory')
    write_dicom(output / 'supported-explicit.dcm', EXPLICIT)
    write_dicom(output / 'supported-implicit.dcm', IMPLICIT)

    def bands(name, values, transfer=EXPLICIT, allocated=8, **attributes):
        fmt = '<H' if allocated == 16 else 'B'
        row = b''.join(struct.pack(fmt, value) * 8 for value in values)
        write_dicom(output / (name + '.dcm'), transfer, row * 32, allocated=allocated, **attributes)

    for name, syntax in [('ct-explicit', EXPLICIT), ('ct-implicit', IMPLICIT)]:
        bands(name, [864, 1024, 1064, 1263], syntax, sop=CT, allocated=16, stored=12,
              rescale=(-1024, 1), window=(40, 400))
    bands('signed12', [0x0F60, 0xF000, 0x1028, 0x80EF], allocated=16,
          stored=12, signed=True, window=(40, 400))
    bands('signed7', [0x40, 0xFF, 0x80, 0x3F], stored=7, signed=True)
    bands('shifted', [3, 7, 11, 15], stored=2, high=3)
    bands('linear', range(4), function='LINEAR', window=(2, 4))
    bands('exact', range(4), function='LINEAR_EXACT', window=(2, 4))
    bands('threshold', range(4), rescale=(1, 0.5), window=(2, 1), photometric='MONOCHROME1')
    bands('invalid-bits', range(4), stored=9)
    leaf = implicit(0x0021, 0x1002, b'PRIVATE ')
    nested = leaf + (struct.pack('<HHI', 0x0021, 0x1003, 0xFFFFFFFF) + undefined_item(leaf)
                     + struct.pack('<HHI', 0xFFFE, 0xE0DD, 0))
    write_dicom(output / 'unknown-sequence.dcm', EXPLICIT, private=unknown_sequence(undefined_item(leaf)))
    write_dicom(output / 'unknown-nested.dcm', EXPLICIT, private=unknown_sequence(undefined_item(nested)))
    ct = dict(sop=CT, allocated=16, stored=12, rescale=(-1024, 1), window=(40, 400))
    bands('unknown-big-endian', [864, 1024, 1064, 1263], BIG_ENDIAN,
          private=unknown_sequence(undefined_item(nested), big=True), **ct)
    # The file ends inside the sequence: in an element of the item, and
    # between the item and the delimiter of the sequence.
    whole = (output / 'unknown-nested.dcm').read_bytes()
    first = whole.index(leaf)
    (output / 'unknown-cut-element.dcm').write_bytes(whole[:first + 10])
    (output / 'unknown-cut-sequence.dcm').write_bytes(whole[:first + len(nested) + 8])
    # Encapsulated-looking payload so a naive reader cannot treat it as 8-bit.
    bogus = struct.pack('<HH I', 0xFFFE, 0xE000, 0) + struct.pack('<HH I', 0xFFFE, 0xE000, 4) + b'NOPE'
    write_dicom(output / 'unsupported-jpegls.dcm', JPEG_LS, bogus)
    (output / 'not-dicom.dcm').write_bytes(b'this is not a dicom file')
    (output / 'README.txt').write_text(
        'Synthetic Finder preview fixtures. Not clinical images.\n', encoding='utf-8')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('output', type=Path)
    generate(parser.parse_args().output)
