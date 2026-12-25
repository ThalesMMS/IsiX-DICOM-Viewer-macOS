#!/usr/bin/env python3
"""Every frame of an MPEG-4 AVC instance decodes, and is the frame it should be.

Reads the encapsulated H.264 stream out of the fixture, decodes each frame with
the same Swift decoder the viewer uses, and compares it against ffmpeg's decode
of the same stream. A frame has to be closer to its own reference than to the
frames beside it: that is what catches a decoder handing back pictures in the
order they were coded rather than the order they are shown, which is a different
sequence as soon as the stream has B pictures and which VideoToolbox does not
correct for.

Two streams encoded here say what a frame costs. A group of pictures can be the
whole video, so a frame asked for in the middle of one keeps in memory itself
and what the decoder gives back ahead of it, not everything decoded on the way.
A frame that does not decode costs no more than its own group, leaves nothing
of another group behind, and the frames outside the damage come out as those of
the intact stream.

The fixture and ffmpeg are not in this repository. Without a fixture only the
streams encoded here are checked. Make one with

    python3 tools/generate-mpeg4-fixture.py <dir> [--b-frames 3]

Usage: python test-mpeg4-avc-frames.py [MPEG4_FIXTURE...]
       each being a directory holding one instance written by that generator
"""
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
from python_with import prefer  # noqa: E402
if len(sys.argv) > 1:
    prefer('import pydicom')
if shutil.which('ffmpeg') is None:
    print('skipped: needs ffmpeg to decode the reference frames: MPEG4_FIXTURE', file=sys.stderr)
    raise SystemExit(2)
if len(sys.argv) > 1:
    try:
        import pydicom
    except ImportError:
        print('skipped: needs pydicom to read the fixture: MPEG4_FIXTURE', file=sys.stderr)
        raise SystemExit(2)
if ' libx264 ' not in subprocess.run(['ffmpeg', '-v', 'error', '-encoders'], capture_output=True, text=True).stdout:
    print('skipped: needs ffmpeg with libx264 to encode the streams: MPEG4_FIXTURE', file=sys.stderr)
    raise SystemExit(2)

root = Path(__file__).resolve().parents[1]

harness = r'''
import Foundation

// Writes each frame, in the order the frames are shown, as raw RGB.
let arguments = CommandLine.arguments
let stream = FileManager.default.contents(atPath: arguments[1])!
guard let decoder = H264StreamDecoder(encapsulatedStream: stream) else {
    FileHandle.standardError.write(Data("the stream was refused\n".utf8))
    exit(1)
}
let out = URL(fileURLWithPath: arguments[2])
try! FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
print("\(decoder.frameCount) \(decoder.width) \(decoder.height) \(decoder.displayOrderIsFromTheStream)")

// Out of order on purpose for half of them: a viewer drags the slider, and a
// decoder that only works forwards would pass a sequential test.
var order = Array(0..<decoder.frameCount)
if arguments.count > 3, arguments[3] == "--shuffled" {
    order = order.filter { $0 % 2 == 1 }.reversed() + order.filter { $0 % 2 == 0 }
}
for index in order {
    guard let rgb = decoder.rgbFrame(at: index) else {
        FileHandle.standardError.write(Data("frame \(index) did not decode\n".utf8))
        exit(1)
    }
    try rgb.write(to: out.appendingPathComponent(String(format: "%04d.rgb", index)))
}
// Past the end is nothing, not the last frame again.
precondition(decoder.rgbFrame(at: decoder.frameCount) == nil)
precondition(decoder.rgbFrame(at: -1) == nil)
'''

# Compiled with a decoder that also counts, in `decodes` and `mostHeld`, the
# access units it submits and the most pictures it keeps at once.
cost_harness = r'''
import Foundation

// STREAM INDEX...: for each frame asked for, its hash (or "lost"), the access
// units submitted for it, the most pictures kept meanwhile, and those of other
// groups still kept after it.
let decoder = H264StreamDecoder(encapsulatedStream: FileManager.default.contents(atPath: CommandLine.arguments[1])!)!
let asked = CommandLine.arguments.count > 2 ? CommandLine.arguments[2...].map { Int($0)! } : Array(0..<decoder.frameCount)
for index in asked {
    decoder.decodes = 0
    decoder.mostHeld = 0
    let rgb = decoder.rgbFrame(at: index)
    let hash = rgb.map { data in String(data.reduce(UInt64(14695981039346656037)) { ($0 ^ UInt64($1)) &* 1099511628211 }) }
    print(index, hash ?? "lost", decoder.decodes, decoder.mostHeld, decoder.heldOfOtherGroups(than: index))
}
'''


def counting(source):
    """The decoder's source with its counters added to the two fields they read."""
    for field, counter in (
            ('    private var submitted = 0 ', '    var decodes = 0\n    private var submitted = 0 { didSet { '
             'if submitted == oldValue + 1 { decodes += 1 } } } '),
            ('    private var held: [Int: Data] = [:] ', '    var mostHeld = 0\n    private var held: [Int: Data] = [:] '
             '{ didSet { mostHeld = max(mostHeld, held.count) } } ')):
        assert source.count(field) == 1, 'the decoder no longer declares %r' % field.strip()
        source = source.replace(field, counter)
    return source + '''
extension H264StreamDecoder {
    func heldOfOtherGroups(than index: Int) -> Int {
        held.keys.filter { order.groupOfDisplay[order.decodeToDisplay[$0]] != order.groupOfDisplay[index] }.count
    }
}
'''


def encode(path, frames, group, b_frames):
    subprocess.run(['ffmpeg', '-v', 'error', '-f', 'lavfi', '-i', 'testsrc2=size=320x240:rate=30',
                    '-frames:v', str(frames), '-c:v', 'libx264', '-pix_fmt', 'yuv420p', '-bf', str(b_frames),
                    '-g', str(group), '-keyint_min', str(group), '-sc_threshold', '0', '-threads', '1',
                    '-x264-params', 'slices=1:open-gop=0:b-pyramid=none', '-f', 'h264', '-y', str(path)], check=True)


def cut_slice(stream, picture):
    """The stream with the slice of one coded picture cut short: the picture is still counted."""
    starts = [m.start() for m in re.finditer(b'\x00\x00\x01', stream)] + [len(stream)]
    slices = [i for i in range(len(starts) - 1) if stream[starts[i] + 3] & 0x1f in (1, 5)]
    at = slices[picture]
    begin, end = starts[at], starts[at + 1]
    keep = begin + 3 + max(12, (end - begin) // 8)
    assert keep < end - 4, 'the slice is too short to cut'
    return stream[:keep] + stream[end - (1 if stream[end - 1:end] == b'\x00' and end < len(stream) else 0):]


def cost(program, stream, *indices):
    lines = subprocess.run([str(program), str(stream), *map(str, indices)],
                           check=True, capture_output=True, text=True).stdout.splitlines()
    return [(int(a), b, int(c), int(d), int(e)) for a, b, c, d, e in (line.split() for line in lines)]


def check_cost(work):
    (work / 'cost').mkdir()
    (work / 'cost/main.swift').write_text(cost_harness)
    (work / 'cost/H264StreamDecoder.swift').write_text(
        counting((root / 'Horos/Sources/H264StreamDecoder.swift').read_text()))
    program = work / 'cost/cost'
    subprocess.run(['xcrun', 'swiftc', '-O', str(work / 'cost/H264StreamDecoder.swift'),
                    str(root / 'Horos/Sources/H264PictureOrder.swift'),
                    str(work / 'cost/main.swift'), '-o', str(program)], check=True)

    # One group for the whole video, as many encoders make it.
    for b_frames in (0, 2):
        single = work / ('single-%d.h264' % b_frames)
        encode(single, 200, 1000, b_frames)
        frames = cost(program, single)
        assert len(frames) == 200 and all(f[1] != 'lost' for f in frames)
        middle, = cost(program, single, 100)
        assert middle[1] == frames[100][1], 'the frame in the middle is not the one played'
        assert 100 <= middle[2] <= 110, '%d access units for frame 100 of one group' % middle[2]
        assert middle[3] <= 16, 'frame 100 of one group kept %d pictures' % middle[3]
        print('one group, %d B pictures: frame 100 took %d access units and kept %d pictures'
              % (b_frames, middle[2], middle[3]))

    # A slice cut in the middle of the third of six groups.
    group, count = 30, 180
    intact = work / 'intact.h264'
    encode(intact, count, group, 0)
    damaged = work / 'damaged.h264'
    damaged.write_bytes(cut_slice(intact.read_bytes(), 75))
    good, seen = cost(program, intact), cost(program, damaged)
    assert len(seen) == len(good) == count, 'the damage changed the number of frames'
    lost = [f[0] for f in seen if f[1] == 'lost']
    assert 75 in lost, 'the cut slice decoded: the check measures nothing'
    assert all(75 <= index < 90 for index in lost), 'lost outside the damage: %s' % lost
    for index in [*range(75), *range(90, count)]:
        assert seen[index][1] == good[index][1], 'frame %d differs from the intact stream' % index
    total = sum(f[2] for f in seen)
    assert total < (len(lost) + 1) * group + count, '%d access units for %d frames' % (total, count)
    assert max(f[2] for f in seen) <= group, 'one frame took %d access units' % max(f[2] for f in seen)
    assert max(f[3] for f in seen) <= 16, '%d pictures kept at once' % max(f[3] for f in seen)
    assert not any(f[4] for f in seen), 'pictures of another group are kept'
    # Asked for again, a lost frame costs its group again, no more.
    again = cost(program, damaged, 75, 75, 74, 100)
    assert [f[1] for f in again] == ['lost', 'lost', good[74][1], good[100][1]]
    assert max(f[2] for f in again) <= group
    print('a slice cut: %d of %d frames lost, %d access units, at most %d pictures kept'
          % (len(lost), count, total, max(f[3] for f in seen)))


def blocks(frame, width, height, side=8):
    """Mean of each side x side block, per channel.

    Whole-pixel comparison is dominated by how the two decoders interpolate
    chroma at a hard colour edge, which differs and is not what is being
    measured. Block means keep what the frame is a picture of.
    """
    out = []
    for top in range(0, height - side + 1, side):
        for left in range(0, width - side + 1, side):
            for channel in range(3):
                total = 0
                for y in range(top, top + side):
                    base = (y * width + left) * 3 + channel
                    total += sum(frame[base + x * 3] for x in range(side))
                out.append(total / (side * side))
    return out


def distance(a, b):
    return sum(abs(x - y) for x, y in zip(a, b)) / len(a)


with tempfile.TemporaryDirectory(prefix='horos-mpeg4-frames-') as tmp:
    work = Path(tmp)
    check_cost(work)
    if len(sys.argv) < 2:
        print('PASS: the streams encoded here; no MPEG4_FIXTURE was given to compare with ffmpeg')
        raise SystemExit(0)
    (work / 'main.swift').write_text(harness)
    subprocess.run(['xcrun', 'swiftc', '-O',
                    str(root / 'Horos/Sources/H264StreamDecoder.swift'),
                    str(root / 'Horos/Sources/H264PictureOrder.swift'),
                    str(work / 'main.swift'), '-o', str(work / 'decode')], check=True)

    for number, argument in enumerate(sys.argv[1:]):
        fixture = Path(argument).resolve()
        instances = sorted(fixture.glob('*.dcm'))
        assert len(instances) == 1, '%s holds %d instances' % (fixture, len(instances))
        dataset = pydicom.dcmread(str(instances[0]))
        syntax = str(dataset.file_meta.TransferSyntaxUID)
        assert syntax in {f'1.2.840.10008.1.2.4.{uid}{suffix}' for uid in range(102, 106) for suffix in ('', '.1')}, \
            '%s is not MPEG-4 AVC' % instances[0]

        # Fragments are byte ranges of the complete stream.
        items = list(pydicom.encaps.generate_fragments(dataset.PixelData))
        assert items[0] == b'', 'the basic offset table is not empty'
        fragments = [item for item in items[1:] if item]
        assert len(fragments) > 1 if syntax.endswith('.1') else len(fragments) == 1
        stream = work / ('%d.video' % number)
        stream.write_bytes(b''.join(fragments))

        for shuffled in (False, True):
            frames = work / ('%d-%s' % (number, 'shuffled' if shuffled else 'ordered'))
            reported = subprocess.run(
                [str(work / 'decode'), str(stream), str(frames)]
                + (['--shuffled'] if shuffled else []),
                check=True, capture_output=True, text=True).stdout.split()
            count, width, height = (int(x) for x in reported[:3])
            assert reported[3] == 'true', 'the display order was not read from the stream'
            assert (width, height) == (dataset.Columns, dataset.Rows), \
                'decoded %dx%d, the header says %dx%d' % (width, height,
                                                          dataset.Columns, dataset.Rows)
            assert count == dataset.NumberOfFrames, \
                '%d frames decoded, %d declared' % (count, dataset.NumberOfFrames)

            raw = work / ('%d.raw' % number)
            subprocess.run(['ffmpeg', '-v', 'error', '-i', str(stream),
                            '-pix_fmt', 'rgb24', '-f', 'rawvideo', '-y', str(raw)], check=True)
            size = width * height * 3
            data = raw.read_bytes()
            assert len(data) == size * count, 'ffmpeg decoded %d frames' % (len(data) / size)
            reference = [blocks(data[i * size:(i + 1) * size], width, height)
                         for i in range(count)]

            worst = 0.0
            for index in range(count):
                mine = blocks((frames / ('%04d.rgb' % index)).read_bytes(), width, height)
                own = distance(mine, reference[index])
                worst = max(worst, own)
                for other in (index - 1, index + 1):
                    if 0 <= other < count:
                        assert own < distance(mine, reference[other]), (
                            'frame %d of %s is closer to frame %d: the frames are '
                            'not in the order they are shown' % (index, fixture.name, other))
            print('%-34s %2d frames %dx%d %s, worst block difference %.2f of 255'
                  % (fixture.name, count, width, height,
                     'out of order' if shuffled else 'in order', worst))
            assert worst < 12, 'the frames do not match ffmpeg'

print('PASS: every frame decodes to the picture it should, asked for in order and out of it')
