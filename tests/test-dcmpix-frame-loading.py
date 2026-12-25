#!/usr/bin/env python3
"""DCMPix turns a decoded frame into its image as it always did.

The frame loading of `-[DCMPix loadDICOMWithDCMTK]` - the photometric
interpretation, the sign extension of 12-bit samples, 8 to 16 bits, RGB to
ARGB, the modality LUT to float, 32-bit integers, short and empty frames and an object without Pixel Data - moved from DCMPix.m to the
IsiXImaging module, with DCMPix delegating to it. The decoders stay where
they are: the module is handed the frame they decoded.

tests/dcmpix_frame_harness.py cuts that loading out of a revision of DCMPix.m
and runs it on synthetic frames of every kind. This test

* checks what the loading of this checkout produces against values worked out
  by hand for the plainer cases, and
* when this checkout delegates to the module, runs the Objective-C loading of
  the revision before the move on the same input and requires every pixel, the
  flags, the short frames reported, the VOI LUT step's input, the exceptions
  and the log to be identical - floating-point values to the bit - except where
  this checkout corrects that loading on purpose (CORRECTED below): there the
  reference has to show the fault and this checkout the correction.

Usage: test-dcmpix-frame-loading.py [REFERENCE_REVISION]
"""
from pathlib import Path
import random
import shutil
import struct
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import dcmpix_frame_harness as harness  # noqa: E402
from history_reference import before_text_removed, show  # noqa: E402
from isix_modules import build_module  # noqa: E402


def committed(path):
    """`path` as HEAD has it, or nothing once HEAD no longer has the file."""
    try:
        return show('HEAD', path).decode('latin1')
    except subprocess.CalledProcessError:
        return ''


ROOT = Path(__file__).resolve().parents[1]
PIX = 'Horos/Sources/DCMPix.m'

if shutil.which('xcrun') is None:
    sys.stderr.write('needs xcrun (Xcode command line tools)\n')
    sys.exit(2)

random.seed(1413)
W, H = 8, 6


def pack(fmt, values):
    return struct.pack('<%d%s' % (len(values), fmt), *values).hex()


def u16(values):
    return pack('H', values)


def s16(values):
    return pack('h', values)


def ramp(n, start, step, mod):
    return [(start + i * step) % mod for i in range(n)]


def fixture(name, dataset, w=W, h=H, globals_=None, **state):
    base = {'width': w, 'height': h, 'bitsAllocated': 16, 'bitsStored': 16, 'isSigned': False, 'slope': 1, 'offset': 0}
    base.update(state)
    return {'name': name, 'dataset': dataset, 'state': base, 'globals': globals_ or {}}


def frames(*hexes, syntax=None):
    value = {'frames': list(hexes)}
    if syntax:
        value['syntax'] = syntax
    return value


N = W * H
GREY12 = ramp(N, 0, 97, 4096)
SIGNED12 = [v & 0x0FFF for v in ramp(N, -2048, 89, 4096)]
VOI_BYTES = ramp(N, 0, 37, 256)
VOI_CHECKSUM = 0
for sample in VOI_BYTES:
    VOI_CHECKSUM = (VOI_CHECKSUM * 31 + sample) & 0xFFFFFFFFFFFFFFFF
COLOUR_WITH_WINDOW = {
    'window-rgb': {'PhotometricInterpretation': 'RGB', 'SamplesperPixel': 3},
    'window-ybr': {'PhotometricInterpretation': 'YBR_FULL', 'SamplesperPixel': 3},
    'window-palette': {'PhotometricInterpretation': 'PALETTE COLOR', 'SamplesperPixel': 1},
}
PALETTE_HALF = ramp(N // 2 * 3, 2, 5, 256) + [0] * (N // 2 * 3)
FIXTURES = [
    fixture('ct-unsigned', {'PhotometricInterpretation': 'MONOCHROME2', 'SamplesperPixel': 1, 'PixelData': frames(u16(GREY12))},
            bitsStored=12, slope=1, offset=-1024, savedWL=40, savedWW=400),
    fixture('ct-signed-12', {'PhotometricInterpretation': 'MONOCHROME2', 'PixelData': frames(u16(SIGNED12))},
            bitsStored=12, isSigned=True, slope=1, offset=0),
    fixture('high-bit-15', {'PhotometricInterpretation': 'MONOCHROME2', 'HighBit': 15, 'PixelData': frames(u16([v << 4 for v in GREY12]))},
            bitsStored=12, offset=-1024),
    fixture('ct-signed-16', {'PhotometricInterpretation': 'MONOCHROME2', 'PixelData': frames(s16([v - 30000 for v in ramp(N, 0, 1201, 60000)]))},
            isSigned=True, slope=0.5, offset=-10.25),
    fixture('mr-rescale', {'PhotometricInterpretation': 'MONOCHROME2', 'PixelData': frames(u16(ramp(N, 3, 1013, 65536)))},
            slope=1.7182818, offset=3.14159),
    fixture('monochrome1', {'PhotometricInterpretation': 'MONOCHROME1', 'Modality': 'CR', 'PixelData': frames(u16(GREY12))}, bitsStored=12),
    fixture('monochrome1-pet', {'PhotometricInterpretation': 'MONOCHROME1', 'Modality': 'PT', 'PixelData': frames(u16(GREY12))}),
    fixture('monochrome1-nm-opacity', {'PhotometricInterpretation': 'MONOCHROME1', 'Modality': 'NM', 'PixelData': frames(u16(GREY12))},
            globals_={'opacityTableNM': True}),
    fixture('monochrome1-nm', {'PhotometricInterpretation': 'MONOCHROME1', 'Modality': 'NM', 'PixelData': frames(u16(GREY12))}),
    fixture('grey-8', {'PhotometricInterpretation': 'MONOCHROME2', 'PixelData': frames(pack('B', ramp(N, 0, 37, 256)))},
            bitsAllocated=8, bitsStored=8, slope=2, offset=1),
    fixture('grey-8-short', {'PhotometricInterpretation': 'MONOCHROME2', 'PixelData': frames(pack('B', ramp(N - 10, 0, 37, 256)))},
            bitsAllocated=8, bitsStored=8),
    fixture('declared-16-carries-8', {'PhotometricInterpretation': 'MONOCHROME2', 'PixelData': frames(pack('B', ramp(N, 5, 41, 256)))}),
    fixture('declared-16-short', {'PhotometricInterpretation': 'MONOCHROME2', 'PixelData': frames(u16(ramp(N - 7, 5, 41, 4096)))}),
    fixture('signed-12-carries-8', {'PhotometricInterpretation': 'MONOCHROME2', 'PixelData': frames(pack('B', ramp(N, 5, 41, 256)))},
            bitsStored=12, isSigned=True),
    fixture('rgb-888', {'PhotometricInterpretation': 'RGB', 'SamplesperPixel': 3, 'PixelData': frames(pack('B', ramp(N * 3, 1, 7, 256)))},
            bitsAllocated=8, bitsStored=8),
    fixture('rgb-888-short', {'PhotometricInterpretation': 'RGB', 'SamplesperPixel': 3, 'PixelData': frames(pack('B', ramp(N * 3 - 11, 1, 7, 256)))},
            bitsAllocated=8, bitsStored=8),
    fixture('rgb-16', {'PhotometricInterpretation': 'RGB', 'SamplesperPixel': 3, 'PixelData': frames(u16(ramp(N * 3, 300, 911, 65536)))}),
    fixture('rgb-12', {'PhotometricInterpretation': 'RGB', 'SamplesperPixel': 3, 'PixelData': frames(u16(ramp(N * 3, 300, 911, 4096)))},
            bitsStored=12),
    fixture('rgb-16-short', {'PhotometricInterpretation': 'RGB', 'SamplesperPixel': 3,
                             'PixelData': frames(u16(ramp(N * 3, 300, 911, 65536)) + '00' * 0)}, h=H + 1),
    fixture('ybr', {'PhotometricInterpretation': 'YBR_FULL_422', 'SamplesperPixel': 3, 'PixelData': frames(pack('B', ramp(N * 3, 9, 13, 256)))},
            bitsAllocated=8, bitsStored=8, planar=1),
    fixture('palette', {'PhotometricInterpretation': 'PALETTE COLOR', 'SamplesperPixel': 1, 'PixelData': frames(pack('B', ramp(N * 3, 2, 5, 256)))}),
    # The parser looks the indices up into a whole frame, black past the last of them.
    fixture('palette-short', {'PhotometricInterpretation': 'PALETTE COLOR', 'SamplesperPixel': 1,
                              'PixelData': dict(frames(pack('B', PALETTE_HALF)), shortIndices=[N // 2, N])}, bitsAllocated=8, bitsStored=8),
    fixture('palette-empty', {'PhotometricInterpretation': 'PALETTE COLOR', 'SamplesperPixel': 1,
                              'PixelData': dict(frames('00' * (N * 3)), shortIndices=[0, N])}, bitsAllocated=8, bitsStored=8),
    fixture('rgb-says-one-sample', {'PhotometricInterpretation': 'RGB', 'SamplesperPixel': 1, 'PixelData': frames(u16(GREY12))}),
    fixture('no-photometric', {'SamplesperPixel': 1, 'PixelData': frames(u16(GREY12))}),
    fixture('no-photometric-no-samples', {'PixelData': frames(u16(GREY12))}),
    # A window is for grey values: what the object states of a colour frame is
    # dropped, and what a header that contradicts itself states of a grey one kept.
    *[fixture(name, dict(dataset, PixelData=frames(pack('B', ramp(N * 3, 1, 7, 256)))), bitsAllocated=8, bitsStored=8, savedWL=40, savedWW=400)
      for name, dataset in COLOUR_WITH_WINDOW.items()],
    fixture('window-rgb-one-sample', {'PhotometricInterpretation': 'RGB', 'SamplesperPixel': 1, 'PixelData': frames(u16(GREY12))},
            savedWL=40, savedWW=400),
    fixture('window-monochrome1', {'PhotometricInterpretation': 'MONOCHROME1', 'PixelData': frames(u16(GREY12))}, savedWL=40, savedWW=400),
    fixture('int32-signed', {'PhotometricInterpretation': 'MONOCHROME2', 'PixelRepresentation': 1,
                             'PixelData': frames(pack('i', [v - 4000000 for v in ramp(N, 0, 170001, 8000000)]))},
            bitsAllocated=32, bitsStored=32, isSigned=True, slope=0.001, offset=-3),
    fixture('int32-unsigned', {'PhotometricInterpretation': 'MONOCHROME2', 'PixelRepresentation': 0,
                               'PixelData': frames(pack('I', ramp(N, 0, 83333, 4000000)))}, bitsAllocated=32, bitsStored=32),
    fixture('float32', {'PhotometricInterpretation': 'MONOCHROME2', 'PixelData': frames(pack('f', [i * 0.37 - 5 for i in range(N)]))},
            bitsAllocated=32, bitsStored=32),
    fixture('float32-always-integers', {'PhotometricInterpretation': 'MONOCHROME2', 'PixelData': frames(pack('I', ramp(N, 1, 999, 70000)))},
            bitsAllocated=32, bitsStored=32, globals_={'alwaysIntegers': True}),
    fixture('float32-rescaled', {'PhotometricInterpretation': 'MONOCHROME2', 'PixelData': frames(pack('I', ramp(N, 1, 999, 70000)))},
            bitsAllocated=32, bitsStored=32, slope=2),
    fixture('empty-frame', {'PhotometricInterpretation': 'MONOCHROME2', 'PixelData': frames('')}, bitsStored=12),
    fixture('empty-frame-rgb', {'PhotometricInterpretation': 'RGB', 'SamplesperPixel': 3, 'PixelData': frames('')}, bitsAllocated=8, bitsStored=8),
    fixture('missing-frame', {'PhotometricInterpretation': 'MONOCHROME2', 'PixelData': frames(u16(GREY12))}, frame=3),
    fixture('video-undecodable', {'PhotometricInterpretation': 'YBR_PARTIAL_420', 'SamplesperPixel': 3,
                                  'PixelData': frames('00', syntax='1.2.840.10008.1.2.4.102')}, bitsAllocated=8, bitsStored=8),
    fixture('video-frame', {'PhotometricInterpretation': 'YBR_PARTIAL_420', 'SamplesperPixel': 3,
                            'PixelData': frames(pack('B', ramp(N * 3, 4, 3, 256)), pack('B', ramp(N * 3, 40, 3, 256)),
                                                syntax='1.2.840.10008.1.2.4.102')}, bitsAllocated=8, bitsStored=8, frame=1),
    fixture('external-grey', {'PhotometricInterpretation': 'MONOCHROME2', 'PixelData': frames(u16(GREY12))}, external=True, offset=-5),
    fixture('external-rgb', {'PhotometricInterpretation': 'RGB', 'SamplesperPixel': 3, 'PixelData': frames(pack('B', ramp(N * 3, 1, 7, 256)))},
            bitsAllocated=8, bitsStored=8, external=True),
    fixture('external-int32', {'PhotometricInterpretation': 'MONOCHROME2', 'PixelRepresentation': 0,
                               'PixelData': frames(pack('I', ramp(N, 0, 83333, 4000000)))}, bitsAllocated=32, bitsStored=32, external=True),
    fixture('overlay-grey', {'PhotometricInterpretation': 'MONOCHROME2', 'PixelData': frames(u16(GREY12))}, bitsStored=12, slope=2, offset=-7,
            overlays=[{'index': 0, 'rows': 3, 'columns': 4, 'x': 2, 'y': 1, 'set': [0, 5, 11]},
                      {'index': 3, 'rows': 2, 'columns': 2, 'x': 7, 'y': 5, 'set': [0, 1, 2, 3]}]),
    fixture('overlay-inverse', {'PhotometricInterpretation': 'MONOCHROME1', 'PixelData': frames(u16(GREY12))}, bitsStored=12, offset=-9,
            overlays=[{'index': 1, 'rows': 2, 'columns': 2, 'x': -1, 'y': 0, 'set': [0, 3]}]),
    fixture('overlay-rgb', {'PhotometricInterpretation': 'RGB', 'SamplesperPixel': 3, 'PixelData': frames(pack('B', ramp(N * 3, 1, 7, 256)))},
            bitsAllocated=8, bitsStored=8, overlays=[{'index': 15, 'rows': 2, 'columns': 3, 'x': 1, 'y': 1, 'set': [1, 2, 4]}]),
    fixture('overlay-off', {'PhotometricInterpretation': 'MONOCHROME2', 'PixelData': frames(u16(GREY12))}, globals_={'overlays': False},
            overlays=[{'index': 0, 'rows': 2, 'columns': 2, 'x': 0, 'y': 0, 'set': [0]}]),
    fixture('voi-lut', {'PhotometricInterpretation': 'MONOCHROME2', 'PixelData': frames(u16(GREY12))}, bitsStored=12, globals_={'voiLUT': True}),
    fixture('voi-lut-signed', {'PhotometricInterpretation': 'MONOCHROME2', 'PixelData': frames(u16(SIGNED12))}, bitsStored=12, isSigned=True,
            globals_={'voiLUT': True}),
    fixture('voi-lut-8', {'PhotometricInterpretation': 'MONOCHROME2', 'PixelData': frames(pack('B', VOI_BYTES))},
            bitsAllocated=8, bitsStored=8, globals_={'voiLUT': True}),
    fixture('voi-lut-short', {'PhotometricInterpretation': 'MONOCHROME2', 'PixelData': frames(u16(GREY12[:-3]))}, globals_={'voiLUT': True}),
    fixture('misaligned-ct', {'PhotometricInterpretation': 'MONOCHROME2', 'PixelData': dict(frames(u16(GREY12)), misaligned=True)},
            bitsStored=12, offset=-1024),
    fixture('misaligned-signed', {'PhotometricInterpretation': 'MONOCHROME2', 'PixelData': dict(frames(u16(SIGNED12)), misaligned=True)},
            bitsStored=12, isSigned=True, globals_={'voiLUT': True}),
    fixture('misaligned-rgb-16', {'PhotometricInterpretation': 'RGB', 'SamplesperPixel': 3,
                                  'PixelData': dict(frames(u16(ramp(N * 3, 300, 911, 65536))), misaligned=True)}),
    fixture('misaligned-int32', {'PhotometricInterpretation': 'MONOCHROME2', 'PixelRepresentation': 1,
                                 'PixelData': dict(frames(pack('i', [v - 4000000 for v in ramp(N, 0, 170001, 8000000)])), misaligned=True)},
            bitsAllocated=32, bitsStored=32, isSigned=True, slope=0.001, offset=-3),
    # The Objective-C loading copied a 32-bit frame of any length as though it
    # were whole, reading past the end of its copy; these are only checked
    # against what they must be now.
    fixture('int32-short', {'PhotometricInterpretation': 'MONOCHROME2', 'PixelRepresentation': 0,
                            'PixelData': frames(pack('I', ramp(N - 5, 7, 83333, 4000000)))}, bitsAllocated=32, bitsStored=32),
    fixture('int32-empty', {'PhotometricInterpretation': 'MONOCHROME2', 'PixelRepresentation': 0, 'PixelData': frames('')},
            bitsAllocated=32, bitsStored=32, external=True),
    fixture('rtdose', {'PhotometricInterpretation': 'MONOCHROME2', 'Modality': 'RTDOSE', 'GridFrameOffsetVector': ['0', '2.5', '5.25'],
                       'PixelData': frames(u16(GREY12), u16(GREY12[::-1]))}, frame=1, originZ=-30.5, numberOfFrames=2),
    fixture('rtdose-missing-offset', {'PhotometricInterpretation': 'MONOCHROME2', 'Modality': 'RTDOSE', 'GridFrameOffsetVector': ['0'],
                                      'PixelData': frames(u16(GREY12), u16(GREY12))}, frame=1),
    fixture('photometric-number', {'PhotometricInterpretation': 7, 'PixelData': frames(u16(GREY12))}),
    fixture('no-pixel-data', {'PhotometricInterpretation': 'MONOCHROME2'}),
    fixture('no-pixel-data-external', {'PhotometricInterpretation': 'MONOCHROME2'}, external=True),
    fixture('large', {'PhotometricInterpretation': 'MONOCHROME2', 'PixelData': frames(u16([random.randrange(0, 4096) for _ in range(64 * 48)]))},
            w=64, h=48, bitsStored=12, slope=1.25, offset=-1024),
    fixture('large-signed', {'PhotometricInterpretation': 'MONOCHROME2', 'PixelData': frames(u16([random.randrange(0, 4096) for _ in range(64 * 48)]))},
            w=64, h=48, bitsStored=12, isSigned=True, offset=-1000),
    fixture('large-rgb', {'PhotometricInterpretation': 'RGB', 'SamplesperPixel': 3,
                          'PixelData': frames(pack('B', [random.randrange(0, 256) for _ in range(64 * 48 * 3)]))},
            w=64, h=48, bitsAllocated=8, bitsStored=8),
    # A multiframe object's frame 32 768: the decoder is asked for that index,
    # not for the one a 16-bit copy of it made (-32 768). Only the frames the
    # loading may ask for carry pixels, the others are empty.
    fixture('frame-32768', {'PhotometricInterpretation': 'MONOCHROME2',
                            'PixelData': frames(u16(GREY12[::-1]), *([''] * 32767), u16(GREY12))},
            bitsStored=12, frame=32768, numberOfFrames=32769),
]

# The fixtures whose Objective-C result depended on memory past the frame.
UNDEFINED_BEFORE = {'int32-short', 'int32-empty'}

def hexf(v):
    text = float.hex(float(v))
    mantissa, exponent = text.split('p')
    if '.' in mantissa:
        mantissa = mantissa.rstrip('0').rstrip('.')
    return mantissa + 'p' + exponent


def single(v):
    return struct.unpack('f', struct.pack('f', float(v)))[0]


# Where this checkout corrects the Objective-C loading on purpose: the fields
# allowed to differ, each with a check of the reference's value and this
# checkout's; the reference has to show the fault the case covers. The log of
# a corrected fixture may differ as well.
CORRECTED = {
    # The full byte frame used to skip VOI because the length check counted
    # the two bytes per sample after widening, rather than the one on disk.
    'voi-lut-8': {
        'buffer': lambda old, new: old == [hexf(v) for v in VOI_BYTES] and new == [hexf(v ^ 5) for v in VOI_BYTES],
        'voi': lambda old, new: old == [] and new == [VOI_CHECKSUM],
    },
    # The frame index was copied into a short: frame 32 768 was asked for as
    # -32 768, which the decoder has not, and the frame was shown empty.
    'frame-32768': {
        'buffer': lambda old, new: old == [hexf(0)] * N and new == [hexf(v) for v in GREY12],
        'reason': lambda old, new: old == 'empty frame -32768' and new is None,
    },
}

# A colour of more than eight bits was shown by its low byte, which begins
# again every 256 levels; it is shown by its most significant one.
RGB16 = ramp(N * 3, 300, 911, 65536)
RGB12 = ramp(N * 3, 300, 911, 4096)


def argb(samples, shift):
    return ''.join('ff%02x%02x%02x' % tuple(v >> shift & 0xFF for v in samples[3 * i:3 * i + 3]) for i in range(N))


for name, samples, shift in (('rgb-16', RGB16, 8), ('misaligned-rgb-16', RGB16, 8), ('rgb-12', RGB12, 4)):
    CORRECTED[name] = {'buffer': lambda old, new, samples=samples, shift=shift: old == argb(samples, 0) and new == argb(samples, shift)}

# A palette frame with fewer indices than pixels was black past them, or all of
# it, and nothing said so.
CORRECTED['palette-short'] = {'reason': lambda old, new: old is None and new == 'short %d of %d' % (N // 2, N)}
CORRECTED['palette-empty'] = {'reason': lambda old, new: old is None and new == 'empty frame 0'}

# High Bit was not read: samples stored in the high part of their words were
# shown as the whole words.
CORRECTED['high-bit-15'] = {
    'buffer': lambda old, new: old == [hexf(v * 16 - 1024) for v in GREY12] and new == [hexf(v - 1024) for v in GREY12],
}

# The window a colour object states was given to each of its channels.
for name in COLOUR_WITH_WINDOW:
    CORRECTED[name] = {'flags': lambda old, new: old[6:] == [hexf(40), hexf(400)] and new == old[:6] + [hexf(0), hexf(0)],
                       'replacedWindow': lambda old, new: old is None and new == [hexf(40), hexf(400)]}


def overlaid(plain, places, value):
    """`plain`, one item a pixel, with `value` at each (x, y) of `places`."""
    pixels = list(plain)
    for x, y in places:
        pixels[y * W + x] = value
    return pixels


# The overlays were written in the image's own samples, at the top of the
# stored range, and measured there as tissue. The image holds the values of the
# file now, and the overlays are a layer over it (OverlayLayer).
OVERLAID = {
    'overlay-grey': ([hexf(single(v * 2 - 7)) for v in GREY12], [(2, 1), (3, 2), (5, 3), (7, 5)], hexf(4096 * 2 - 7)),
    'overlay-inverse': ([hexf(v - 9) for v in GREY12], [(0, 1)], hexf(-9)),
    'overlay-rgb': (['ff%02x%02x%02x' % tuple(ramp(N * 3, 1, 7, 256)[3 * i:3 * i + 3]) for i in range(N)], [(2, 1), (3, 1), (2, 2)], 'ffffffff'),
}


def values_of_the_file(plain, places, value):
    joined = (lambda pixels: ''.join(pixels)) if value == 'ffffffff' else list
    return {'buffer': lambda old, new: old == joined(overlaid(plain, places, value)) and new == joined(plain)}


for name, case in OVERLAID.items():
    CORRECTED[name] = values_of_the_file(*case)

failures = []


def without_corrected(logs):
    """The log lines, without those of the corrected fixtures."""
    kept, skipping = [], False
    for line in logs:
        if line.startswith('=== '):
            skipping = line.split()[1] in CORRECTED
        if not skipping:
            kept.append(line)
    return kept


def state(states, name):
    return next(s['state'] for s in states if s['fixture'] == name)


def expect(condition, message):
    if not condition:
        failures.append(message)


def check_expectations(states, delegates):
    ct = state(states, 'ct-unsigned')
    expect(ct['buffer'] == [hexf(v - 1024) for v in GREY12], 'the unsigned CT is %r' % ct['buffer'][:4])
    expect(ct['flags'][:2] == [0, 0] and ct['flags'][6:] == [hexf(40), hexf(400)], 'the CT flags are %r' % ct['flags'])
    if delegates:
        high = state(states, 'high-bit-15')
        expect(high['buffer'] == ct['buffer'], 'the CT stored in the high bits is %r' % high['buffer'][:4])
    signed = state(states, 'ct-signed-12')
    expect(signed['buffer'] == [hexf(v - 4096 if v >= 2048 else v) for v in SIGNED12], 'the 12-bit signed CT is %r' % signed['buffer'][:4])
    mono1 = state(states, 'monochrome1')
    expect(mono1['flags'][1] == 1 and mono1['buffer'] == [hexf(v) for v in GREY12], 'MONOCHROME1 changed its values: %r' % mono1['flags'])
    expect(state(states, 'monochrome1-pet')['flags'][1] == 0, 'a PET MONOCHROME1 was inverted')
    expect(state(states, 'monochrome1-nm-opacity')['flags'][1] == 0 and state(states, 'monochrome1-nm')['flags'][1] == 1,
           'the NM opacity preference does not decide the polarity')
    grey8 = state(states, 'grey-8')
    expect(grey8['buffer'] == [hexf(single(v * 2 + 1)) for v in ramp(N, 0, 37, 256)], 'the 8-bit grey is %r' % grey8['buffer'][:4])
    expect(state(states, 'grey-8-short')['reason'] == 'short %d of %d' % (N - 10, N), 'a short 8-bit frame was not reported')
    carries8 = state(states, 'declared-16-carries-8')
    expect(carries8['buffer'] == [hexf(v) for v in ramp(N, 5, 41, 256)], 'a 16-bit frame of bytes is %r' % carries8['buffer'][:4])
    expect(state(states, 'declared-16-short')['buffer'] == [hexf(0)] * N, 'a short 16-bit frame was not blank')
    rgb = state(states, 'rgb-888')
    source = ramp(N * 3, 1, 7, 256)
    expect(rgb['flags'][0] == 1 and rgb['buffer'] == ''.join('ff%02x%02x%02x' % tuple(source[3 * i:3 * i + 3]) for i in range(N)),
           'the RGB frame is %r' % rgb['buffer'][:24])
    for name, samples, shift in (('rgb-16', RGB16, 8), ('rgb-12', RGB12, 4)):
        expect(state(states, name)['buffer'] == argb(samples, shift if delegates else 0),
               'the %s frame is %r' % (name, state(states, name)['buffer'][:24]))
    expect(state(states, 'ybr')['flags'][5] == 0, 'YBR kept its planar configuration')
    expect(state(states, 'palette')['flags'][0] == 1 and state(states, 'palette')['flags'][2] == 8, 'a palette frame is not colour')
    expect(state(states, 'palette')['reason'] is None, 'a whole palette frame is called %r' % state(states, 'palette')['reason'])
    if delegates:
        for name, samples, reason in (('palette-short', PALETTE_HALF, 'short %d of %d' % (N // 2, N)), ('palette-empty', [0] * (N * 3), 'empty frame 0')):
            palette = state(states, name)
            expect(palette['flags'][0] == 1 and palette['buffer'] == argb(samples, 0) and palette['reason'] == reason,
                   '%s is %r %r %r' % (name, palette['flags'][0], palette['buffer'][:24], palette['reason']))
    expect(state(states, 'rgb-says-one-sample')['flags'][0] == 0, 'one sample per pixel was read as colour')
    if delegates:
        for name in COLOUR_WITH_WINDOW:
            colour = state(states, name)
            expect(colour['flags'][0] == 1 and colour['flags'][6:] == [hexf(0), hexf(0)] and colour['buffer'] == rgb['buffer'],
                   '%s is shown through the window of its header: %r' % (name, colour['flags']))
            expect(colour.get('replacedWindow') == [hexf(40), hexf(400)], '%s does not say which window of its file was left out' % name)
    for name in ('window-rgb-one-sample', 'window-monochrome1'):
        grey = state(states, name)
        expect('replacedWindow' not in grey, '%s says its window was left out' % name)
        expect(grey['flags'][0] == 0 and grey['flags'][6:] == [hexf(40), hexf(400)], '%s lost its window: %r' % (name, grey['flags']))
    int32 = state(states, 'int32-signed')
    expect(int32['buffer'] == [hexf(single(v * single(0.001) - 3)) for v in [v - 4000000 for v in ramp(N, 0, 170001, 8000000)]], 'the 32-bit integers are %r'
           % int32['buffer'][:3])
    floats = state(states, 'float32')
    expect(floats['buffer'] == [hexf(single(i * 0.37 - 5)) for i in range(N)], 'the 32-bit floats are %r' % floats['buffer'][:3])
    expect(state(states, 'empty-frame')['reason'] == 'empty frame 0' and state(states, 'empty-frame')['buffer'] == [hexf(0)] * N,
           'an empty frame is not empty and named')
    expect(state(states, 'video-undecodable')['reason'] == 'the video stream cannot be decoded', 'an undecodable video was not named')
    expect(state(states, 'external-grey')['external'] and state(states, 'external-rgb')['external'], 'the series buffer was not used')
    for name, (plain, _, value) in OVERLAID.items():
        expect(state(states, name)['buffer'] == (''.join(plain) if value == 'ffffffff' else plain),
               '%s: the image does not hold the values of the file: %r' % (name, state(states, name)['buffer'][W:2 * W]))
    expect(state(states, 'overlay-off')['buffer'][0] == hexf(GREY12[0]), 'overlays were burnt in when turned off')
    expect(len(state(states, 'voi-lut')['voi']) == 1 and state(states, 'voi-lut')['buffer'][0] == hexf(GREY12[0] ^ 5),
           'the VOI LUT step did not run on the samples')
    expect(state(states, 'voi-lut-short')['voi'] == [], 'the VOI LUT ran on a short frame')
    if delegates:
        byte_frame = state(states, 'voi-lut-8')
        expect(byte_frame['voi'] == [VOI_CHECKSUM] and byte_frame['buffer'] == [hexf(v ^ 5) for v in VOI_BYTES],
               'the VOI LUT did not run on the widened byte frame')
    expect(state(states, 'rtdose')['originZ'] == hexf(-28.0), 'the RT dose frame is at %r' % state(states, 'rtdose')['originZ'])
    expect(state(states, 'rtdose-missing-offset')['raised'] == 'NSRangeException', 'a missing grid offset did not raise')
    expect(state(states, 'photometric-number')['raised'] == 'NSInvalidArgumentException', 'a photometric number did not raise')
    for name, aligned in (('misaligned-ct', 'ct-unsigned'), ('misaligned-signed', 'voi-lut-signed'),
                          ('misaligned-rgb-16', 'rgb-16'), ('misaligned-int32', 'int32-signed')):
        expect(state(states, name)['buffer'] == state(states, aligned)['buffer'], '%s differs from %s' % (name, aligned))
    if delegates:
        short = state(states, 'int32-short')['buffer']
        expect(short[:N - 5] == [hexf(v) for v in ramp(N - 5, 7, 83333, 4000000)] and short[N - 5:] == [hexf(0)] * 5,
               'a short 32-bit frame is %r' % short[-6:])
        expect(state(states, 'int32-empty')['buffer'] == [hexf(0)] * N and state(states, 'int32-empty')['external'],
               'an empty 32-bit frame is not black')
    big = state(states, 'frame-32768')
    expect(big['buffer'] == [hexf(v) for v in GREY12] and big['reason'] is None,
           'frame 32768 is not the 32 769th frame: %r, %r' % (big['buffer'][:4], big['reason']))
    expect(state(states, 'no-pixel-data')['reason'] == 'no pixel data' and state(states, 'no-pixel-data')['buffer'] == [hexf(0)] * N,
           'an object without Pixel Data is not empty and named')


with tempfile.TemporaryDirectory(prefix='horos-dcmpix-frames-') as directory:
    work = Path(directory)
    # Once DCMPix is Swift, its frame loading (DCMPix+FrameLoading.swift) is
    # compiled as it stands, over the same stand-ins.
    swift_class = not (ROOT / PIX).is_file()
    current = '' if swift_class else (ROOT / PIX).read_bytes().decode('latin1')

    if harness.is_objc(current):
        reference = None
    elif len(sys.argv) > 1:
        reference = sys.argv[1]
    elif harness.is_objc(committed(PIX)):
        reference = 'HEAD'  # the move is not committed yet
    else:
        reference = before_text_removed(PIX, harness.OBJC_MARKER)

    modules = work / 'modules'
    build_module('IsiXImaging', modules)
    if swift_class:
        binary, error = harness.compile_swift_class(work, 'current', modules)
    else:
        binary, error = harness.compile_revision(current, work, 'current', modules)
    if binary is None:
        print('FAIL: the frame loading of this checkout does not compile\n' + error[-4000:])
        sys.exit(1)
    states, logs = harness.run(binary, FIXTURES, work)
    check_expectations(states, not harness.is_objc(current))

    compared = False
    if reference is None and not harness.is_objc(current):
        print('note: the history does not reach the Objective-C frame loading; only the expectations were checked')
    elif reference is not None:
        old = show(reference, PIX).decode('latin1')
        old_binary, error = harness.compile_revision(old, work, 'reference', modules, header=show(reference, 'Horos/Sources/DCMPix.h'))
        if old_binary is None:
            print('FAIL: the Objective-C frame loading of %s does not compile\n%s' % (reference, error[-4000:]))
            sys.exit(1)
        old_states, old_logs = harness.run(old_binary, FIXTURES, work)
        compared = True
        for new, before in zip(states, old_states):
            if new['fixture'] in UNDEFINED_BEFORE:
                continue
            corrected = CORRECTED.get(new['fixture'], {})
            differing = sorted(k for k in new['state'] if new['state'][k] != before['state'].get(k) and k not in corrected)
            if differing:
                failures.append('%s differs from %s in %s: %r against %r' % (
                    new['fixture'], reference[:12], differing,
                    {k: str(new['state'][k])[:300] for k in differing}, {k: str(before['state'][k])[:300] for k in differing}))
            for key, check in corrected.items():
                if not check(before['state'].get(key), new['state'].get(key)):
                    failures.append('%s: the correction of %s does not hold against %s: %s, then %s' % (
                        new['fixture'], key, reference[:12], str(before['state'].get(key))[:200], str(new['state'].get(key))[:200]))
        if len(states) != len(old_states):
            failures.append('%d states against %d' % (len(states), len(old_states)))
        logs, old_logs = without_corrected(logs), without_corrected(old_logs)
        if logs != old_logs:
            import difflib
            failures.append('the log differs:\n' + '\n'.join(list(difflib.unified_diff(old_logs, logs, 'before', 'after', lineterm=''))[:60]))

for failure in failures:
    print('FAIL: %s' % failure)
if failures:
    sys.exit(1)
print('ok: %d frames loaded%s' % (len(states), ', identical to the Objective-C loading of %s, with the log, but for %d corrected cases'
                                  ' that show its fault' % (reference[:12], len(CORRECTED))
                                  if compared else ' by the Objective-C loading, as expected'))
