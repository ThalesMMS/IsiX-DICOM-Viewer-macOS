#!/usr/bin/env python3
"""An object whose Pixel Data is a whole video is recognised as one.

Transfer syntaxes 1.2.840.10008.1.2.4.100 and up carry the entire stream in one
encapsulated value rather than one compressed frame per fragment, so asking the
framework for a frame of one hands back the compressed bytes for every index -
and the colour conversion after it then read a compressed stream as though it
were pixels. This checks the three things that decide where such an object goes:
which syntaxes are treated as video, which of them are decoded here, and that
the video SOP classes are listed among the ones the browser will display.
"""
import os
from pathlib import Path
import subprocess
import tempfile
from sources import class_text

root = Path(__file__).resolve().parents[1]

# Three video SOP classes exist; only the endoscopic one was listed, so a video
# recorded by a camera or a microscope was in the database and in no window.
# The displayable classes are IsiXDICOMFile's defaultImageSyntaxes.
syntaxes = (root / 'Modules/IsiXDICOMFile/Sources/DICOMSOPClass.swift').read_text(encoding='utf-8')
listed = syntaxes[syntaxes.index('static let defaultImageSyntaxes = ['):]
listed = listed[:listed.index('\n    ]\n')]
for name in ('videoEndoscopicImageStorage', 'videoMicroscopicImageStorage',
             'videoPhotographicImageStorage'):
    assert name in listed, '%s is not displayable, so its series is not shown' % name

# Both MPEG-2 syntaxes, not just Main Level: the viewer decodes neither, and the
# one that was not recognised reached it instead of the external player.
assert 'MediaScanRules.fileType(forTransferSyntax:' in (root / 'Horos/Sources/DicomFile+DICOMReading.swift').read_text()
rules = (root / 'Modules/IsiXDatabase/Sources/MediaScanRules.swift').read_text()
for uid in ('100', '101', '100.1', '101.1'):
    assert f'"1.2.840.10008.1.2.4.{uid}"' in rules

# The fragment decoder must not be asked for a frame of a video, and an object
# whose stream cannot be decoded must say so rather than show whatever came back.
pix = class_text('DCMPix')
assert 'let carriesAVideoStream = H264StreamDecoder.isVideo(transferSyntax: syntax)' in pix, \
    'DCMPix does not recognise a video stream'
assert ('if carriesAVideoStream {\n            pixData = videoFrame(' in pix and
        '} else {\n            pixData = pixelAttr?.decodeFrame(at: Int32(clamping: imageNb), shortIndices: &shortIndices)\n        }' in pix), \
    'a video stream still reaches the per-fragment decoder'
assert 'reasonForUndecodableVideoStream' in pix and 'reasonForVideoSizeMismatch' in pix, \
    'a stream that cannot be decoded no longer names the reason'
assert 'decoder.frameCount == Int(count)' in pix and 'horos_cachedFileKey' in pix
# An empty or short frame of a colour object: the frame loading, in the
# IsiXImaging module, reads only the bytes the frame carries and leaves the rest
# of the image black; at two bytes a pixel, or unzeroed, the leftover was drawn.
# tests/test-dcmpix-frame-loading.py checks those pixels.
loader = (root / 'Modules/IsiXImaging/Sources/FrameLoader.swift').read_text()
colour = loader[loader.index('func loadColour('):loader.index('func loadGrey(')]
assert 'pixels = frame.count / 3' in colour and 'memset(image + pixels &* 4, 0,' in colour, \
    'the RGB buffer is not zeroed past a short frame, so it draws uninitialised memory'

source = r'''
import Foundation

// The syntaxes that carry a video rather than frames, and the ones decoded here.
for uid in ["1.2.840.10008.1.2.4.100", "1.2.840.10008.1.2.4.101",
            "1.2.840.10008.1.2.4.102", "1.2.840.10008.1.2.4.103",
            "1.2.840.10008.1.2.4.104", "1.2.840.10008.1.2.4.105",
            "1.2.840.10008.1.2.4.106", "1.2.840.10008.1.2.4.107",
            "1.2.840.10008.1.2.4.108"] {
    precondition(H264StreamDecoder.isVideo(transferSyntax: uid), uid)
}
// H.264, one view. MPEG-2 is another codec, HEVC another parameter-set layout,
// and the stereo syntax carries two views per picture.
for uid in ["1.2.840.10008.1.2.4.102", "1.2.840.10008.1.2.4.103",
            "1.2.840.10008.1.2.4.104", "1.2.840.10008.1.2.4.105"] {
    precondition(H264StreamDecoder.handles(transferSyntax: uid), uid)
}
for uid in ["1.2.840.10008.1.2.4.100", "1.2.840.10008.1.2.4.101",
            "1.2.840.10008.1.2.4.106", "1.2.840.10008.1.2.4.107",
            "1.2.840.10008.1.2.4.108"] {
    precondition(!H264StreamDecoder.handles(transferSyntax: uid), uid)
}
// Fragmentable video UIDs retain their codec and view restrictions.
for i in 100...106 {
    let uid = "1.2.840.10008.1.2.4.\(i).1"
    precondition(H264StreamDecoder.isVideo(transferSyntax: uid), uid)
    precondition(H264StreamDecoder.handles(transferSyntax: uid) == (102...105).contains(i), uid)
}
precondition(!H264StreamDecoder.isVideo(transferSyntax: "1.2.840.10008.1.2.4.102.1.1"))
for uid in ["1.2.840.10008.1.2.1", "1.2.840.10008.1.2.4.70", "1.2.840.10008.1.2.4.80",
            "1.2.840.10008.1.2.4.90", "1.2.840.10008.1.2.5", "1.2.840.10008.1.2.4.1000"] {
    precondition(!H264StreamDecoder.isVideo(transferSyntax: uid), uid)
}
precondition(!H264StreamDecoder.isVideo(transferSyntax: nil))
precondition(!H264StreamDecoder.isVideo(transferSyntax: ""))
// A UID read off the wire keeps its padding to an even length.
precondition(H264StreamDecoder.handles(transferSyntax: "1.2.840.10008.1.2.4.102\0"))
precondition(H264StreamDecoder.handles(transferSyntax: " 1.2.840.10008.1.2.4.102 "))

// Bytes that are not an H.264 stream are refused rather than decoded to noise.
precondition(H264StreamDecoder(annexBStream: Data()) == nil)
precondition(H264StreamDecoder(annexBStream: Data(repeating: 0, count: 4096)) == nil)
precondition(H264StreamDecoder(annexBStream: Data("not a stream".utf8)) == nil)
// A start code and a slice, but no parameter sets: nothing says the frame size.
precondition(H264StreamDecoder(annexBStream: Data([0, 0, 0, 1, 0x65, 0x88, 0x84])) == nil)
// A partial movie header or a single malformed transport packet must not
// fall back to interpreting the compressed bytes as an elementary stream.
precondition(H264StreamDecoder(encapsulatedStream: Data([0, 0, 0, 20]) + Data("ftypisom".utf8)) == nil)
precondition(H264StreamDecoder(encapsulatedStream: Data([0x47]) + Data(repeating: 0, count: 187)) == nil)

print("PASS: the video transfer syntaxes are named, only H.264 is claimed, and bytes that are not a stream are refused")
'''
with tempfile.TemporaryDirectory(prefix='horos-mpeg4-syntaxes-') as tmp:
    p = Path(tmp)
    (p / 'main.swift').write_text(source)
    subprocess.run(['xcrun', 'swiftc',
                    str(root / 'Horos/Sources/H264StreamDecoder.swift'),
                    str(root / 'Horos/Sources/H264PictureOrder.swift'),
                    str(p / 'main.swift'), '-o', str(p / 'test')], check=True)
    scratch = p / 'containers'
    scratch.mkdir()
    subprocess.run([str(p / 'test')], check=True, env=dict(os.environ, TMPDIR=str(scratch)))
    assert not any(scratch.rglob('video.*')), 'the decoder left a video file on disk'
