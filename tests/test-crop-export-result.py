#!/usr/bin/env python3
"""Exercise the viewer command and real crop writer with a deterministic Wait.

A series of one file an image gives one crop a file. A multiframe file, whose
frames are images of the viewer with the same path, gives one crop with every
frame, counted once; the position of each frame of an enhanced object is that
of the crop's first pixel. A series whose images are not those of its files is
refused with the reason, before a folder is asked: one marked post-processed
(another plane, a flip, a rotation, a resampling), one corrected for the gantry
tilt, and slices that all have the first image of the series.
"""
import os
import subprocess
import sys
import tempfile
from pathlib import Path
from dcmtk_build import BUILD, ROOT, dcmtk_flags
import objc_exception_guards
import isix_modules

try:
    import pydicom
    import numpy as np
except ImportError:
    print("requires pydicom 3 and numpy")
    raise SystemExit(2)

sources = ROOT / 'Horos/Sources'
viewer = (sources / 'ViewerController+RetrieveAndView.swift').read_text()
crop = (sources / 'DicomFile+DICOMCrop.swift').read_text()
reading = (sources / 'DicomFile+DICOMReading.swift').read_text()
fields = (sources / 'DicomFile+DCMTKFields.swift').read_text()
baseline = '--baseline' in sys.argv
a = viewer.index('    func exportCroppedSeries(')
command = viewer[a:viewer.index('\n    @objc(changeImageData', a)]
code = r'''
import AppKit

class DicomFile: NSObject {
    @objc(newSeriesUID) static func uid() -> NSString { IsiXDCMTKFile.generateUID(root: .series) as NSString }
}
enum DCMPixParsedFileCache { static let lock = NSRecursiveLock() }
enum Input {
    static let root = URL(fileURLWithPath: CommandLine.arguments[1])
    static let destination = URL(fileURLWithPath: CommandLine.arguments[2])
    static let stop = Int(CommandLine.arguments[3])!
    static let fail = Set(CommandLine.arguments[4].compactMap { Int(String($0)) })
    /// The files the images of the viewer name, one after the other.
    static let names = CommandLine.arguments[5].split(separator: ",").map(String.init)
    /// What was done to the series: "postprocessed", "tilt" or "resliced" (every slice has the first image).
    static let state = CommandLine.arguments[6]
}
final class DicomImage {
    let index: Int
    let numberOfFrames: NSNumber? = 1
    init(_ index: Int) { self.index = index }
    func completePath() -> String? {
        Input.root.appendingPathComponent(Input.fail.contains(index) ? "missing-\(index)" : Input.names[index]).path
    }
}
final class ROI {
    enum Kind { case tROI }
    let type = Kind.tROI
    let rect = CGRect(x: 2, y: 1, width: 4, height: 3)
}
class Panel {
    var canChooseFiles = true, canChooseDirectories = false, canCreateDirectories = true
    var prompt = "", message = ""
    func runModal() -> NSApplication.ModalResponse { print("folder asked"); return .OK }
    var url: URL? { Input.destination }
}
class Wait {
    var count = 0
    var maxValue = 0.0
    init?(string: String, _ value: Bool) {}
    func setCancel(_ value: Bool) {}
    func showWindow(_ owner: Any) {}
    func progress() -> Wait? { self }
    func increment(by: Double) { count += Int(by) }
    func aborted() -> Bool { count == Input.stop }
    func pollCancellation() -> Bool { aborted() }
    func close() { print("attempts=\(count)") }
}
enum HorosAlertPanel {
    static let alternateResponse = 0
    static func run(title: String, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        print("alert=\(message)")
        return alternateResponse
    }
}
struct Workspace {
    static let shared = Workspace()
    func open(_ url: URL) -> Bool {
        precondition(url.path == Input.destination.path)
        print("revealed")
        return true
    }
}
''' + objc_exception_guards.source(log=False) + reading[reading.index('enum DicomFileTag'):reading.index('/// The reading of a DICOM file')] + fields[fields.index('func dicomFileString'):fields.index('/// The values other parts')] + crop[crop.index('@objc(DICOMCrop)'):].replace('@objc(DICOMCrop) @implementation extension', 'extension') + viewer[viewer.index('fileprivate func cInt32'):viewer.index('/// Posts `name`')] + r'''
struct Slice { let gantryTiltDegrees: Float? }
typealias ViewerController = Controller
@MainActor class Controller {
    let horos_curMovieIndex = 0
    func selectedROIs() -> [Any]? { [ROI()] }
    let horos_postprocessed = Input.state == "postprocessed"
    let images = Input.names.indices.map { DicomImage($0) }
    func horos_fileList(at: Int) -> [Any]? { Input.state == "resliced" ? images.map { _ in images[0] } : images }
    func horos_pixArray(_ index: Int) -> [Slice] { images.map { _ in Slice(gantryTiltDegrees: Input.state == "tilt" ? 12 : nil) } }
''' + command.replace('NSOpenPanel()', 'Panel()').replace('NSWorkspace.shared', 'Workspace.shared') + '''
}
MainActor.assumeIsolated { Controller().exportCroppedSeries(nil) }
'''

arch = 'x86_64' if '--rosetta' in sys.argv else 'arm64'
target = ['-target', 'x86_64-apple-macos15.0'] if arch == 'x86_64' else []
if target:
    import dcmtk_build
    BUILD = ROOT / 'build/x86_64/Intermediates.noindex/Horos.build/Release'
    dcmtk_build.INSTALL = BUILD / 'DCMTK.build/Install'
flags = dcmtk_flags('dcmnet', 'dcmjpls', 'dcmtkcharls', 'dcmjpeg', 'ijg8', 'ijg12', 'ijg16', 'dcmimage', 'dcmimgle')
objdir = BUILD / 'Horos.build/Objects-normal' / arch
objects = [objdir / (name + '.o') for name in ('IsiXDCMTKFile', 'IsiXDCMTKError', 'HorosJPEG2000Codec', 'HorosObjCException')]
if not all(o.is_file() for o in objects):
    print('requires the development app objects')
    raise SystemExit(2)
with tempfile.TemporaryDirectory(prefix='crop-result-') as temp:
    root = Path(temp)
    (root / 'main.swift').write_text(code)
    (root / 'bridge.h').write_text('#import "IsiXDCMTKFile.h"\n#import "HorosObjCException.h"\n')
    modules = []
    if 'CropExportResult' in command:
        modules = isix_modules.module_flags('IsiXDatabase', root / 'modules', target)
        (root / 'main.swift').write_text('import IsiXDatabase\n' + code)
    subprocess.run(['xcrun', 'swiftc', *target, '-import-objc-header', root / 'bridge.h', '-Xcc', '-I' + str(sources),
                    '-Xcc', '-I' + str(sources / 'Adapters/DCMTK'), *modules, sources / 'CroppedImageGeometry.swift',
                    root / 'main.swift', *objects, *flags[2:], BUILD / 'OpenJPEG.build/Install/lib/libopenjp2.a',
                    '-Xlinker', '-lc++', '-framework', 'Cocoa', '-o', root / 'probe'], check=True)
    originals = {}
    study, series = pydicom.uid.generate_uid(), pydicom.uid.generate_uid()
    for i in range(4):
        src = root / f'{i}.dcm'
        data = pydicom.Dataset()
        data.file_meta = pydicom.FileMetaDataset()
        data.file_meta.TransferSyntaxUID = pydicom.uid.ExplicitVRLittleEndian
        data.SOPClassUID = pydicom.uid.CTImageStorage
        data.SOPInstanceUID = pydicom.uid.generate_uid()
        data.StudyInstanceUID, data.SeriesInstanceUID = study, series
        data.ImagePositionPatient = [2, 3, i]
        data.ImageOrientationPatient = [1, 0, 0, 0, 1, 0]
        data.PixelSpacing = [0.5, 0.8]
        data.BitsAllocated = data.BitsStored = 16
        data.HighBit = 15
        data.PixelRepresentation = 0
        data.PhotometricInterpretation = 'MONOCHROME2'
        data.SamplesPerPixel = 1
        data.Rows, data.Columns = 6, 8
        data.PixelData = (np.arange(48, dtype='<u2') + i * 100).tobytes()
        data.save_as(src, enforce_file_format=True)
        originals[src] = src.read_bytes()

    def export(out, stop, fail, names, state=''):
        proc = subprocess.run([root / 'probe', root, out, str(stop), fail, ','.join(names), state], capture_output=True, text=True,
                              env=dict(os.environ, DCMDICTPATH=str(ROOT / 'build/Development/HorosDevelopment.app/Contents/Resources/dicom.dic')))
        assert proc.returncode == 0, (proc.stdout, proc.stderr)
        return proc.stdout

    for stop, fail in [(1, ''), (0, ''), (3, ''), (3, '1'), (-1, '0123'), (-1, '2'), (-1, ''), (4, '')]:
        out = root / f'out-{stop}-{fail}'
        out.mkdir()
        prior = out / 'cropped-0000.dcm'
        collision = stop == 4
        if collision:
            prior.hardlink_to(root / '0.dcm')
        stdout = export(out, stop, fail, [f'{i}.dcm' for i in range(4)])
        attempted = 4 if stop < 0 else stop
        assert f'attempts={attempted}' in stdout
        written = [i for i in range(attempted) if str(i) not in fail]
        outputs = sorted(p for p in out.iterdir() if not (collision and p == prior))
        print(stop, fail, len(outputs), stdout.strip())
        assert len(outputs) == len(written), (outputs, stdout)
        derived = set()
        for dest, index in zip(outputs, written):
            image = pydicom.dcmread(dest)
            source = pydicom.dcmread(root / f'{index}.dcm')
            assert np.array_equal(image.pixel_array, source.pixel_array[1:4, 2:6])
            assert np.allclose(image.ImagePositionPatient, [3.6, 3.5, index])
            assert image.SourceImageSequence[0].ReferencedSOPInstanceUID == source.SOPInstanceUID
            assert image.SOPInstanceUID != source.SOPInstanceUID and image.ImageType[0] == 'DERIVED'
            derived.add(image.SeriesInstanceUID)
        assert len(derived) <= 1 and series not in derived
        for src, before in originals.items():
            assert src.read_bytes() == before
        if baseline:
            assert 'alert=' not in stdout
            print('BASELINE: one file retained, no user-visible summary')
            break
        if attempted == 4 and not fail:
            assert 'alert=' not in stdout
        else:
            assert 'alert=' in stdout and 'revealed' in stdout
            assert str(out) in stdout and f'{len(written)} of 4' in stdout
            assert ('Cancelled' in stdout) == (attempted < 4)
            if attempted < 4:
                assert f'Skipped {4 - attempted}' in stdout
            if fail:
                assert f'Failed {len(fail)}' in stdout
        if collision:
            assert prior.samefile(root / '0.dcm')
        assert [p.name for p in outputs] == [f'cropped-{i+int(collision):04}.dcm' for i in range(len(outputs))]

    if not baseline:
        names = [f'{i}.dcm' for i in range(4)]
        for state, reason in (('postprocessed', 'post processed'), ('resliced', 'post processed'), ('tilt', 'gantry tilt')):
            out = root / f'out-{state}'
            out.mkdir()
            stdout = export(out, -1, '', names, state)
            assert not list(out.iterdir()) and 'folder asked' not in stdout and 'attempts=' not in stdout, (state, stdout)
            assert stdout.count('alert=') == 1 and reason in stdout, (state, stdout)
        out = root / 'out-reversed'
        out.mkdir()
        stdout = export(out, -1, '', names[::-1])
        order = [pydicom.dcmread(path).ImagePositionPatient[2] for path in sorted(out.iterdir())]
        assert 'alert=' not in stdout and order == [3, 2, 1, 0], (stdout, order)

        # Two files of three frames, their images mixed, and one of a frame.
        item = pydicom.Dataset
        frames = np.arange(3 * 48, dtype='<u2').reshape(3, 6, 8)
        for name, offset in (('volume.dcm', 0), ('other.dcm', 500)):
            data = pydicom.dcmread(root / '0.dcm')
            data.file_meta.MediaStorageSOPClassUID = data.SOPClassUID = pydicom.uid.EnhancedMRImageStorage
            data.file_meta.MediaStorageSOPInstanceUID = data.SOPInstanceUID = pydicom.uid.generate_uid()
            for keyword in ('ImagePositionPatient', 'ImageOrientationPatient', 'PixelSpacing'):
                delattr(data, keyword)
            data.NumberOfFrames = 3
            data.PixelData = (frames + offset).tobytes()
            measures, orientation, shared = item(), item(), item()
            measures.PixelSpacing = [0.5, 0.8]
            orientation.ImageOrientationPatient = [1, 0, 0, 0, 1, 0]
            shared.PixelMeasuresSequence, shared.PlaneOrientationSequence = [measures], [orientation]
            data.SharedFunctionalGroupsSequence, groups = [shared], []
            for z in range(3):
                position, group = item(), item()
                position.ImagePositionPatient = [2, 3, z * 5 + offset]
                group.PlanePositionSequence = [position]
                groups.append(group)
            data.PerFrameFunctionalGroupsSequence = groups
            data.save_as(root / name, enforce_file_format=True)
        out = root / 'out-frames'
        out.mkdir()
        stdout = export(out, -1, '', ['volume.dcm', 'other.dcm'] * 3 + ['1.dcm'])
        outputs = sorted(out.iterdir())
        assert 'attempts=3' in stdout and 'alert=' not in stdout and len(outputs) == 3, (stdout, outputs)
        for dest, offset in zip(outputs, (0, 500)):
            image = pydicom.dcmread(dest)
            assert image.NumberOfFrames == 3 and np.array_equal(image.pixel_array, frames[:, 1:4, 2:6] + offset)
            places = [group.PlanePositionSequence[0].ImagePositionPatient for group in image.PerFrameFunctionalGroupsSequence]
            assert np.allclose(places, [[3.6, 3.5, z * 5 + offset] for z in range(3)]), places
        # Without the orientation the position cannot be moved: no file, and the reason.
        data = pydicom.dcmread(root / 'volume.dcm')
        del data.SharedFunctionalGroupsSequence[0].PlaneOrientationSequence
        data.save_as(root / 'unplaced.dcm', enforce_file_format=True)
        out = root / 'out-unplaced'
        out.mkdir()
        stdout = export(out, -1, '', ['unplaced.dcm'] * 3)
        assert not list(out.iterdir()) and '0 of 1' in stdout and 'Failed 1' in stdout and 'orientation' in stdout, stdout

        # An ultrasound image in color planes with two regions, one of them outside the crop, and an overlay.
        data = pydicom.dcmread(root / '1.dcm')
        data.SamplesPerPixel, data.PlanarConfiguration, data.PhotometricInterpretation = 3, 1, 'RGB'
        data.BitsAllocated = data.BitsStored = 8
        data.HighBit = 7
        data.PixelData = np.arange(144, dtype='u1').tobytes()
        regions = []
        for limits in ((0, 0, 4, 5), (6, 0, 7, 5)):
            region = item()
            region.RegionLocationMinX0, region.RegionLocationMinY0, region.RegionLocationMaxX1, region.RegionLocationMaxY1 = limits
            region.ReferencePixelX0, region.ReferencePixelY0 = 1, 2
            region.PhysicalDeltaX = region.PhysicalDeltaY = 0.05
            regions.append(region)
        data.SequenceOfUltrasoundRegions = regions
        data.add_new(0x60000010, 'US', 6)
        data.add_new(0x60003000, 'OW', bytes(6))
        data.save_as(root / 'planes.dcm', enforce_file_format=True)
        out = root / 'out-planes'
        out.mkdir()
        stdout = export(out, -1, '', ['planes.dcm'])
        image = pydicom.dcmread(next(out.iterdir()))
        assert image.PlanarConfiguration == 1 and np.array_equal(image.pixel_array, data.pixel_array[1:4, 2:6])
        assert len(image.SequenceOfUltrasoundRegions) == 1 and 0x60000010 not in image and 0x60003000 not in image
        region = image.SequenceOfUltrasoundRegions[0]
        assert (region.RegionLocationMinX0, region.RegionLocationMinY0, region.RegionLocationMaxX1, region.RegionLocationMaxY1,
                region.ReferencePixelX0, region.ReferencePixelY0) == (0, 0, 2, 2, -1, 1)
        print('PASS: one crop for each file, with every frame in its place')
