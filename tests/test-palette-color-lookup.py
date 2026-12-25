#!/usr/bin/env python3
"""PALETTE COLOR: the blue table was read out of the green attribute.

`-[DCMPixelDataAttribute convertPaletteToRGB:]` built its three lookup tables in
three separate blocks, and the blue one read the green attribute's bytes:

    DCMAttribute *blueCLUT = [_dcmObject attributeWithName:@"BluePalette…Data"];
    if (blueCLUT) {
        …
        else{
            unsigned char *ptrs = (unsigned char*) [[greenCLUT value] bytes];

So every paletted image came back with blue equal to green - and an object with a
blue table and no green one dereferenced a null pointer. Beside it, a 16-bit
entry was turned into 8 bits by dividing by 256, which is only right when the
entries really use all sixteen; nuclear medicine equipment that stores 0-255 in
16-bit words produced black. The pixel loop for 16-bit images byte-swapped the
index, so a pixel of 1 asked for entry 256 - past the end of a 256-entry palette
- and neither loop applied the descriptor's first mapped value or clamped the
index to the table.

Measured on five fixtures whose palette is red rising, green falling and blue a
constant 96, as the largest distance between the thumbnail the application wrote
and the table the file carries:

    series                                        red   green    blue
    8-bit palette, 8-bit entries                 11.0     7.0   144.0
    16-bit palette holding 8-bit values         240.0   240.0    96.0
    16-bit palette using all sixteen bits       240.0   240.0    96.0
    12-bit index ramp over 4096 entries         239.0   232.0    96.0
    first entry stands for pixel value 1000     240.0   234.0    97.0

240 out of 255 is the whole picture: black. Afterwards every channel of every
variant is within 11 levels, which is the thumbnail's own rescale and JPEG.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
from isix_modules import module_driver  # noqa: E402

root = Path(__file__).resolve().parents[1]
failures = []
# The palette conversion of the dataset model (IsiXDICOMDataset).
source = (root / 'Modules/IsiXDICOMDataset/Sources/DCMPixelDataAttribute+Colour.swift').read_text(encoding='utf-8')


def body(signature, text):
    at = text.find(signature)
    if at < 0:
        return ''
    opening = text.index('{', at)
    depth, index = 0, opening
    while index < len(text):
        if text[index] == '{':
            depth += 1
        elif text[index] == '}':
            depth -= 1
            if depth == 0:
                return text[opening:index + 1]
        index += 1
    return ''


convert = body('private func paletteToRGB(', source)
if not convert:
    failures.append('-convertPaletteToRGB: is gone')
else:
    # Comments describe the defect; they must not be mistaken for it.
    code = re.sub(r'//[^\n]*', '', convert)
    code = re.sub(r'/\*.*?\*/', '', code, flags=re.S)

    # The three tables are read by one loop over the three colours, each from
    # the attribute that names it.
    if ('["Red", "Green", "Blue"].enumerated()' not in code
            or 'withName: "\\(name)PaletteColorLookupTableData"' not in code):
        failures.append('the three lookup tables are no longer read alike, each from its own '
                        'attribute, so blue can be read from the green one again')
    if re.search(r'(?<!Segmented)GreenPaletteColorLookupTableData', code):
        failures.append('a table is read from the green attribute by name, outside the loop')

    if 'Self.element(descriptor, 1)' not in code:
        failures.append('the descriptor\'s first mapped value is ignored, so a palette whose '
                        'first entry stands for a pixel value other than zero is read from the '
                        'wrong end')
    if 'Self.paletteEntry(for:' not in code:
        failures.append('the pixel value is not turned into a table entry in one place, so the '
                        'offset and the clamp can differ between the loops')
    if 'byteSwapped' in code or 'bigEndian:' in code:
        failures.append('a 16-bit palette index is still byte-swapped, which asks for entry 256 '
                        'when the pixel is 1')
    if code.count('/256') or code.count('/ 256'):
        failures.append('a 16-bit table entry is still narrowed by dividing by 256 whatever it '
                        'holds, which turns an 8-bit nuclear medicine palette black')
    if 'largest' not in code:
        failures.append('nothing looks at what the tables actually hold to decide how wide an '
                        'entry is')

# --- the entry lookup itself ---------------------------------------------------
at = source.find('static func paletteEntry(')
if at < 0:
    failures.append('the entry lookup is gone')
else:
    DRIVER = '''
import Foundation

// value, first mapped, entries -> entry
for (value, first, entries) in [(0, 0, 256),         // the bottom
                                (255, 0, 256),       // the top
                                (256, 0, 256),       // past the top, clamped
                                (1000, 1000, 256),   // the first mapped value
                                (1255, 1000, 256),   // the last it maps
                                (999, 1000, 256),    // below it, clamped
                                (4095, 0, 4096),     // a 12-bit index
                                (7, 0, 0)] {         // no table at all
    print(DCMPixelDataAttribute.paletteEntry(for: value, first: first, entries: entries))
}

// Segmented tables, and the entries they stand for (PS 3.3 C.7.9.2).
for segments in [
    // Two values, a ramp of four, both again, the ramp once more, one value.
    [0, 2, 1000, 2000,  1, 4, 6000,  2, 2, 0, 0,  0, 1, 500,  2, 1, 8, 0,  0, 1, 9],
    // The same table written out.
    [0, 13, 1000, 2000, 3000, 4000, 5000, 6000, 1000, 2000, 3000, 4000, 5000, 6000, 500,  1, 4, 6000,  0, 1, 9],
    // More than the table can take.
    [0, 2, 1, 2,  2, 1, 0, 0,  0, 60, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3],
] as [[UInt16]] {
    var table = [UInt16](repeating: 0, count: 24)
    let filled = DCMPixelDataAttribute.expandSegmentedPalette(segments.withUnsafeBytes { Data($0) } as NSData, into: &table)
    print(([filled] + table.prefix(filled).map(Int.init)).map(String.init).joined(separator: ","))
}
'''
    with tempfile.TemporaryDirectory(prefix='horos-clut-') as directory:
        binary = Path(directory) / 'clut'
        try:
            module_driver('IsiXDICOMDataset', DRIVER, binary)
        except subprocess.CalledProcessError as error:
            failures.append('the entry lookup does not compile:\n%s' % error.stderr[-800:])
        else:
            run = subprocess.run([str(binary)], capture_output=True, text=True, timeout=60)
            got = run.stdout.split()
            want = ['0', '255', '255', '0', '255', '0', '4095', '0']
            if got[:len(want)] != want:
                failures.append('the entry lookup answers %r, expected %r' % (got[:len(want)], want))
            repeated = '18,1000,2000,3000,4000,5000,6000,1000,2000,3000,4000,5000,6000,500,1875,3250,4625,6000,9'
            expanded = [repeated, repeated, ','.join(['24', '1', '2', '1', '2'] + ['3'] * 20)]
            if got[len(want):] != expanded:
                failures.append('the segmented tables expand to %r, expected %r' % (got[len(want):], expanded))

for failure in failures:
    print('FAIL: %s' % failure)
if failures:
    sys.exit(1)
print('ok: each palette table is read from its own attribute, an entry is as wide as its values '
      'are, and a pixel becomes an entry through the descriptor with the clamp the standard asks '
      'for')
