#!/usr/bin/env python3
"""Synthetic JPEG XL objects, each next to the uncompressed or JPEG object it came from.

The JPEG XL streams are made by libjxl's own cjxl (and cjpeg for the JPEG
sources), not by the codec the app links, so a decode in the app is checked
against an encoder written by someone else. Every value is written by this file;
nothing comes from a person.

    python3 tools/generate-jpegxl-fixture.py <empty dir> [--slices 24] [--size 256]

needs pydicom 3 and numpy, and cjxl and cjpeg on the PATH. It writes:

    native/            CT, 12 bits in 16, unsigned, Rescale Intercept -1024 (Explicit VR LE)
    jxl-lossless/      the same slices as 1.2.840.10008.1.2.4.110, another series
    rgb-native/        an 8-bit RGB secondary capture (Explicit VR LE)
    rgb-jxl-lossless/  the same image as .110
    frames-native/     a 4-frame, 16-bit grey secondary capture (Explicit VR LE)
    frames-jxl-lossless/ the same frames as .110, one fragment per frame
    jpeg/              8-bit grey and YBR_FULL_422 colour JPEG Baseline (.50) objects
    jxl-recompression/ the same two JPEG streams recompressed by cjxl as .111
    jxl-lossy/         the CT slices as lossy .112 (cjxl -d 1)

and prints, for each pair, what the decode must give: the same pixels for
.110 and .111 (a .111 frame decodes to the pixels of its JPEG), and close
values for .112.
"""
import argparse
import shutil
import subprocess
import tempfile
from pathlib import Path

import numpy
from pydicom.dataset import Dataset, FileMetaDataset
from pydicom._uid_dict import UID_dictionary
from pydicom.encaps import encapsulate
from pydicom.uid import (CTImageStorage, ExplicitVRLittleEndian, JPEGBaseline8Bit,
                         MultiFrameGrayscaleWordSecondaryCaptureImageStorage,
                         SecondaryCaptureImageStorage, generate_uid)

JXL_LOSSLESS = '1.2.840.10008.1.2.4.110'
JXL_RECOMPRESSION = '1.2.840.10008.1.2.4.111'
JXL = '1.2.840.10008.1.2.4.112'
# pydicom 3.0 predates the JPEG XL transfer syntaxes; name them so it writes them.
for _uid, _name, _keyword in ((JXL_LOSSLESS, 'JPEG XL Lossless', 'JPEGXLLossless'),
                              (JXL_RECOMPRESSION, 'JPEG XL JPEG Recompression', 'JPEGXLJPEGRecompression'),
                              (JXL, 'JPEG XL', 'JPEGXL')):
    UID_dictionary.setdefault(_uid, (_name, 'Transfer Syntax', '', '', _keyword))

parser = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
parser.add_argument('destination', type=Path)
parser.add_argument('--slices', type=int, default=24)
parser.add_argument('--size', type=int, default=256)
arguments = parser.parse_args()

for tool in ('cjxl', 'cjpeg'):
    if shutil.which(tool) is None:
        raise SystemExit('%s is not on the PATH' % tool)
arguments.destination.mkdir(parents=True, exist_ok=True)
if any(arguments.destination.iterdir()):
    raise SystemExit('%s is not empty' % arguments.destination)

work = Path(tempfile.mkdtemp(prefix='jxl-fixture-'))
study_uid = generate_uid()
random = numpy.random.RandomState(110)


def run(*command):
    subprocess.run(command, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def pnm(name, pixels, maximum):
    """A binary PGM (2-D) or PPM (3-D, RGB) file; 16-bit samples are big-endian."""
    path = work / name
    kind = b'P6' if pixels.ndim == 3 else b'P5'
    rows, columns = pixels.shape[:2]
    data = pixels.astype('>u2' if maximum > 255 else 'u1').tobytes()
    path.write_bytes(b'%s\n%d %d\n%d\n' % (kind, columns, rows, maximum) + data)
    return path


def jxl(source, *options):
    target = source.with_suffix('.jxl')
    run('cjxl', str(source), str(target), *options)
    return target.read_bytes()


def base(sop_class, series_uid, series_number, description, number):
    sop = generate_uid()
    dataset = Dataset()
    dataset.file_meta = FileMetaDataset()
    dataset.file_meta.MediaStorageSOPClassUID = sop_class
    dataset.file_meta.MediaStorageSOPInstanceUID = sop
    dataset.file_meta.TransferSyntaxUID = ExplicitVRLittleEndian
    dataset.file_meta.ImplementationClassUID = generate_uid()
    dataset.SpecificCharacterSet = 'ISO_IR 100'
    dataset.SOPClassUID = sop_class
    dataset.SOPInstanceUID = sop
    dataset.StudyInstanceUID = study_uid
    dataset.SeriesInstanceUID = series_uid
    dataset.PatientName = 'JPEGXL^PHANTOM'
    dataset.PatientID = 'JXL-PHANTOM-110'
    dataset.PatientBirthDate = '19700101'
    dataset.PatientSex = 'O'
    dataset.StudyDate = '20261210'
    dataset.StudyTime = '120000'
    dataset.AccessionNumber = 'JXL110'
    dataset.StudyID = '110'
    dataset.StudyDescription = 'synthetic JPEG XL objects and their sources'
    dataset.SeriesNumber = series_number
    dataset.SeriesDescription = description
    dataset.InstanceNumber = number
    return dataset


def save(dataset, folder, name, syntax=None, frames=None, lossy=None):
    folder = arguments.destination / folder
    folder.mkdir(exist_ok=True)
    if syntax is not None:
        dataset.file_meta.TransferSyntaxUID = syntax
        dataset.PixelData = encapsulate(frames, has_bot=True)
        dataset['PixelData'].VR = 'OB'
        dataset['PixelData'].is_undefined_length = True
    if lossy is not None:
        dataset.LossyImageCompression = '01'
        dataset.LossyImageCompressionMethod = lossy
    dataset.save_as(str(folder / name), enforce_file_format=True)


# CT: a phantom in Hounsfield units with noise, so a lossless decode has to be exact.
size = arguments.size
grid = numpy.linspace(-1.0, 1.0, size)
x, y = numpy.meshgrid(grid, grid)
radius = numpy.sqrt(x * x + y * y)
series = {key: generate_uid() for key in ('native', 'lossless', 'lossy')}
for index in range(arguments.slices):
    hu = numpy.full((size, size), -1000.0)
    hu[radius < 0.80] = 40.0
    hu[(radius < 0.80) & (radius > 0.72)] = -100.0
    hu[(numpy.abs(x) < 0.10) & (y > 0.42) & (y < 0.60)] = 1000.0
    drift = 0.18 * numpy.sin(2.0 * numpy.pi * index / max(arguments.slices - 1, 1))
    hu[((x - drift) ** 2 + (y + 0.15) ** 2) < 0.0049] = 300.0
    hu += random.normal(0.0, 12.0, hu.shape)
    stored = numpy.clip(numpy.rint(hu + 1024.0), 0, 4095).astype(numpy.uint16)
    source = pnm('ct-%04d.pgm' % index, stored, 4095)
    lossless = jxl(source, '-d', '0', '-e', '7')
    lossy = jxl(source, '-d', '1.0', '-e', '7')
    for key, number, description in (('native', 1, 'CT, uncompressed'),
                                     ('lossless', 2, 'CT, JPEG XL Lossless (cjxl)'),
                                     ('lossy', 3, 'CT, JPEG XL lossy (cjxl -d 1)')):
        dataset = base(CTImageStorage, series[key], number, description, index + 1)
        dataset.Modality = 'CT'
        dataset.ImageType = ['ORIGINAL', 'PRIMARY', 'AXIAL']
        dataset.ImagePositionPatient = [-0.5 * size, -0.5 * size, float(index)]
        dataset.ImageOrientationPatient = [1.0, 0.0, 0.0, 0.0, 1.0, 0.0]
        dataset.SliceLocation = float(index)
        dataset.PixelSpacing = [1.0, 1.0]
        dataset.SliceThickness = 1.0
        dataset.Rows = dataset.Columns = size
        dataset.SamplesPerPixel = 1
        dataset.PhotometricInterpretation = 'MONOCHROME2'
        dataset.BitsAllocated = 16
        dataset.BitsStored = 12
        dataset.HighBit = 11
        dataset.PixelRepresentation = 0
        dataset.WindowCenter = 40.0
        dataset.WindowWidth = 400.0
        dataset.RescaleIntercept = -1024.0
        dataset.RescaleSlope = 1.0
        name = 'ct-%04d.dcm' % index
        if key == 'native':
            dataset.PixelData = stored.tobytes()
            save(dataset, 'native', name)
        elif key == 'lossless':
            save(dataset, 'jxl-lossless', name, JXL_LOSSLESS, [lossless])
        else:
            save(dataset, 'jxl-lossy', name, JXL, [lossy], lossy='ISO_18181_1')

# RGB, 8 bits: gradients and noise.
rows, columns = 64, 96
rgb = numpy.zeros((rows, columns, 3), dtype=numpy.uint8)
rgb[..., 0] = numpy.linspace(0, 255, columns)[None, :]
rgb[..., 1] = numpy.linspace(0, 255, rows)[:, None]
rgb[..., 2] = random.randint(0, 256, (rows, columns))
rgb_jxl = jxl(pnm('rgb.ppm', rgb, 255), '-d', '0', '-e', '7')
for folder, number, syntax in (('rgb-native', 4, None), ('rgb-jxl-lossless', 5, JXL_LOSSLESS)):
    dataset = base(SecondaryCaptureImageStorage, generate_uid(), number,
                   'RGB, ' + ('JPEG XL Lossless (cjxl)' if syntax else 'uncompressed'), 1)
    dataset.Modality = 'OT'
    dataset.ConversionType = 'WSD'
    dataset.Rows, dataset.Columns = rows, columns
    dataset.SamplesPerPixel = 3
    dataset.PhotometricInterpretation = 'RGB'
    dataset.PlanarConfiguration = 0
    dataset.BitsAllocated = dataset.BitsStored = 8
    dataset.HighBit = 7
    dataset.PixelRepresentation = 0
    if syntax is None:
        dataset.PixelData = rgb.tobytes()
        save(dataset, folder, 'rgb.dcm')
    else:
        save(dataset, folder, 'rgb.dcm', syntax, [rgb_jxl])

# Four frames of 16 bits, the whole range, one fragment per frame.
frames = [random.randint(0, 65536, (48, 40)).astype(numpy.uint16) for _ in range(4)]
frames[0][0, :4] = [0, 1, 65534, 65535]
coded = [jxl(pnm('frame-%d.pgm' % k, frame, 65535), '-d', '0', '-e', '7') for k, frame in enumerate(frames)]
for folder, number, syntax in (('frames-native', 6, None), ('frames-jxl-lossless', 7, JXL_LOSSLESS)):
    dataset = base(MultiFrameGrayscaleWordSecondaryCaptureImageStorage, generate_uid(), number,
                   'four frames, ' + ('JPEG XL Lossless (cjxl)' if syntax else 'uncompressed'), 1)
    dataset.Modality = 'OT'
    dataset.NumberOfFrames = len(frames)
    dataset.FrameIncrementPointer = 0x00181063
    dataset.FrameTime = 100.0
    dataset.Rows, dataset.Columns = frames[0].shape
    dataset.SamplesPerPixel = 1
    dataset.PhotometricInterpretation = 'MONOCHROME2'
    dataset.BitsAllocated = dataset.BitsStored = 16
    dataset.HighBit = 15
    dataset.PixelRepresentation = 0
    if syntax is None:
        dataset.PixelData = b''.join(frame.tobytes() for frame in frames)
        save(dataset, folder, 'frames.dcm')
    else:
        save(dataset, folder, 'frames.dcm', syntax, coded)

# JPEG Baseline streams from cjpeg, and the same streams recompressed by cjxl.
jpeg_grid = x[:128, :128]
grey = numpy.clip(numpy.rint(128 + 60 * numpy.sin(6 * jpeg_grid) + random.normal(0, 8, jpeg_grid.shape)), 0, 255).astype(numpy.uint8)
colour = numpy.stack([grey, grey[::-1, :], grey[:, ::-1]], axis=-1)
for name, pixels, photometric, cjpeg_options in (('grey', grey, 'MONOCHROME2', ['-grayscale']),
                                                 ('colour', colour, 'YBR_FULL_422', ['-sample', '2x1'])):
    source = pnm(name + ('.ppm' if pixels.ndim == 3 else '.pgm'), pixels, 255)
    jpeg_path = work / (name + '.jpg')
    run('cjpeg', '-quality', '90', '-baseline', *cjpeg_options, '-outfile', str(jpeg_path), str(source))
    jpeg_stream = jpeg_path.read_bytes()
    recompressed = jxl(jpeg_path, '--lossless_jpeg=1')
    for folder, number, syntax, stream in (('jpeg', 8, str(JPEGBaseline8Bit), jpeg_stream),
                                           ('jxl-recompression', 9, JXL_RECOMPRESSION, recompressed)):
        dataset = base(SecondaryCaptureImageStorage, generate_uid(), number + (0 if name == 'grey' else 10),
                       '%s JPEG Baseline%s' % (name, ', recompressed by cjxl' if syntax == JXL_RECOMPRESSION else ''), 1)
        dataset.Modality = 'OT'
        dataset.ConversionType = 'WSD'
        dataset.Rows, dataset.Columns = pixels.shape[:2]
        dataset.SamplesPerPixel = 3 if pixels.ndim == 3 else 1
        dataset.PhotometricInterpretation = photometric
        if pixels.ndim == 3:
            dataset.PlanarConfiguration = 0
        dataset.BitsAllocated = dataset.BitsStored = 8
        dataset.HighBit = 7
        dataset.PixelRepresentation = 0
        save(dataset, folder, name + '.dcm', syntax, [stream], lossy='ISO_10918_1')

shutil.rmtree(work)
print('study %s in %s' % (study_uid, arguments.destination))
print('.110 and .111 decode to the pixels of native/, rgb-native/, frames-native/ and jpeg/; .112 to close values')
