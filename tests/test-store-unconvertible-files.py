#!/usr/bin/env python3
"""A file nothing can convert does not stop the C-STORE of the files around it.

A video, or a compressed image whose stream does not decode, cannot go to a
node that takes its SOP class only uncompressed. DCMTK refuses the C-STORE
before it writes anything, with the condition of a transmission that failed,
and the send used to end there, abort an association that still worked and stop
at the same file on every new try.

A node on the loopback (pynetdicom) receives what the application's own code
sends: the plan of the presentation contexts (IsiXDICOMNetwork), the send of
each file (DCMTKStoreSCU+File.swift), its report, the folder of the copies and
the DCMTK adapter, linked with the DCMTK of the Debug build. Synthetic files:
- CT, H.264 video, CT to a node that takes only uncompressed syntaxes: both CTs
  arrive, the association is released and only the video is reported;
- the same with a JPEG 2000 CT cut to a third of its stream;
- the video to a node that takes H.264: it arrives in H.264, as it was;
- a CT the send cannot compress, beside one it can, in JPEG 2000: both arrive.

Skipped (exit 2) without a Python that has pydicom and pynetdicom, or without
the DCMTK, OpenSSL and OpenJPEG of a Debug build.
"""
import subprocess
import sys
import tempfile
import threading
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import python_with  # noqa: E402

python_with.require('import pydicom', 'import pynetdicom', packages="'pydicom>=3,<4' pynetdicom")
from pydicom.dataset import Dataset, FileMetaDataset  # noqa: E402
from pydicom.encaps import encapsulate, generate_frames  # noqa: E402
from pydicom.filereader import dcmread  # noqa: E402
from pydicom.uid import (CTImageStorage, ExplicitVRBigEndian, ExplicitVRLittleEndian, ImplicitVRLittleEndian,  # noqa: E402
                         JPEG2000Lossless, MPEG4HP41, VideoEndoscopicImageStorage)
from pynetdicom import AE, evt  # noqa: E402

from dcmtk_build import BUILD, ROOT, dcmtk_flags  # noqa: E402
from isix_modules import module_flags  # noqa: E402

SOURCES = ROOT / 'Horos/Sources'
ADAPTERS = SOURCES / 'Adapters/DCMTK'
TARGET = ['-target', 'arm64-apple-macos15.0']
UNCOMPRESSED = [ExplicitVRLittleEndian, ExplicitVRBigEndian, ImplicitVRLittleEndian]

flags = dcmtk_flags('dcmnet', 'dcmtls', 'dcmjpls', 'dcmtkcharls', 'dcmjpeg', 'ijg8', 'ijg12', 'ijg16', 'dcmimage', 'dcmimgle')
archives = [BUILD / 'OpenSSL.build/Install/lib/libssl.a', BUILD / 'OpenSSL.build/Install/lib/libcrypto.a',
            BUILD / 'OpenJPEG.build/Install/lib/libopenjp2.a']
missing = [path for path in archives if not path.is_file()]
if missing:
    print('skipped: needs a current build from script/build_and_run.sh --verify: ' + str(missing[0]))
    raise SystemExit(2)
includes = [flag for flag in flags if flag.startswith('-I')]
links = [flag for flag in flags if not flag.startswith('-I')]
openjpeg = ['-I' + str(BUILD / 'OpenJPEG.build/Install/include'),
            *['-I' + str(path) for path in sorted((BUILD / 'OpenJPEG.build/Install/include').glob('openjpeg-*'))]]

# The retrieves of the query nodes are not linked; the JPEG 2000 codec is the application's.
SUPPORT = r'''
#import <Foundation/Foundation.h>
#import "IsiXDCMTKQueryRetrieveSCU.h"
#include "IsiXDCMTKRetrieveLoops.hpp"
#include "HorosJPEG2000Codec.hpp"

extern "C" BOOL HorosDIMSEAssociationPDUIsValid(const unsigned char *, ptrdiff_t) noexcept { return YES; }
OFCondition HorosDIMSEGetUser(T_ASC_Association*, T_ASC_PresentationContextID, T_DIMSE_C_GetRQ*, DcmDataset*,
    DIMSE_GetUserCallback, void*, T_DIMSE_BlockingMode, int, T_ASC_Network*, DIMSE_SubOpProviderCallback, void*,
    T_DIMSE_C_GetRSP*, DcmDataset**, DcmDataset**, IsiXDCMTKIncomingCallback, void*, id<IsiXDCMTKSCPDatabase>) { return EC_IllegalCall; }
OFCondition HorosDIMSEMoveUser(T_ASC_Association*, T_ASC_PresentationContextID, T_DIMSE_C_MoveRQ*, DcmDataset*,
    DIMSE_MoveUserCallback, void*, T_DIMSE_BlockingMode, int, T_ASC_Network*, DIMSE_SubOpProviderCallback, void*,
    T_DIMSE_C_MoveRSP*, DcmDataset**, DcmDataset**, OFBool, NSUInteger (NS_NOESCAPE ^)(void), int) { return EC_IllegalCall; }
extern "C" void RegisterCodecs(void) { HorosJPEG2000Registration::registerCodecs(); }
'''

BRIDGE = '''
#import "IsiXDCMTKError.h"
#import "IsiXDCMTKDataset.h"
#import "IsiXDCMTKQueryRetrieveSCU.h"
#import "IsiXDCMTKStoreSCU.h"
void RegisterCodecs(void);
'''

# What DCMTKStoreSCU does around StoreFileSender, without the application: its
# files' classes and videos, the plan, the association, the loop and the release.
DRIVER = r'''
import Foundation
import IsiXDICOMNetwork

struct BrowserDatabaseSource {
    struct Database { func tempDirPath() -> String! { nil } }
    static let process = BrowserDatabaseSource()
    let activeLocalDatabase: Database? = nil
}
extension Error {
    var conditionText: String { (self as NSError).userInfo[IsiXDCMTKConditionTextKey] as? String ?? localizedDescription }
}
func storeSCUDiagnostic(_ message: String) { print(message) }

RegisterCodecs()
let arguments = CommandLine.arguments
if arguments[1] == "compress" {
    let written = try IsiXDCMTKStoreFile(path: arguments[2]).writeCopy(toPath: arguments[3], transferSyntax: TransferSyntaxUID.jpeg2000Lossless, quality: 0)
    exit(written ? 0 : 1)
}

let setting = Int(arguments[2])!, paths = Array(arguments[3...])
var classes: [String] = [], videos: [StoragePresentationPlan.Video] = []
for path in paths {
    var syntax: NSString?
    guard let sopClass = IsiXDCMTKStoreFile.storageSOPClassOfFile(atPath: path, transferSyntax: &syntax) else { fatalError("no class: \(path)") }
    classes.append(sopClass)
    if let syntax = syntax as String?, TransferSyntaxUID.isVideo(syntax) {
        videos.append(StoragePresentationPlan.Video(sopClass: sopClass, transferSyntax: syntax))
    }
}
let network = StoreSendSyntax.network(forSetting: setting)
IsiXDCMTKAssociation.configureForSending(dumpsDatasets: false, deflateLevel: 1, deflated: false)
let parameters = IsiXDCMTKAssociationParameters()
parameters.callingAETitle = "SENDER"
parameters.calledAETitle = "NODE"
parameters.peerHost = "127.0.0.1"
parameters.peerPort = Int32(arguments[1])!
parameters.acseTimeout = 10
parameters.dimseTimeout = 10
parameters.presentationContexts = try StoragePresentationPlan.contexts(
    preferredTransferSyntax: network.transferSyntax, required: classes, videos: videos, optional: IsiXDCMTKUIDs.shortStorageSOPClasses).get().map {
        IsiXDCMTKPresentationContext(identifier: UInt8($0.identifier), abstractSyntax: $0.abstractSyntax, transferSyntaxes: $0.transferSyntaxes)
    }
let association = try IsiXDCMTKAssociation(parameters: parameters)
if let refused = association.request() { fatalError("no association: \(refused)") }
let report = StoreReport(), copies = StoreTemporaryFiles()
let sender = StoreFileSender(association: association, report: report, network: network, temporaryFiles: copies)
for path in paths where sender.send(path) != nil && !report.lastFailureIsFileLevel { break }
copies.remove()
if let failed = association.releaseAssociation() { print("not released: \(failed)") }
_ = association.invalidate()
print("SENT \(report.sentCount) FAILED \(report.failedPaths.map { ($0 as NSString).lastPathComponent }) "
      + "AGAIN \(report.filesToTryAgain(of: paths).map { ($0 as NSString).lastPathComponent })")
print("DETAIL " + report.localizedDetail(limit: 5).replacingOccurrences(of: "\n", with: " | "))
'''


def image(sop_class, number, bits=16):
    """A synthetic image of one frame, uncompressed."""
    dataset = Dataset()
    dataset.SOPClassUID = sop_class
    dataset.SOPInstanceUID = '1.2.826.0.1.3680043.8.498.77.%d' % number
    dataset.PatientName, dataset.PatientID = 'SEND^SYNTHETIC', 'SEND'
    dataset.StudyInstanceUID, dataset.SeriesInstanceUID = '1.2.826.0.1.3680043.8.498.78', '1.2.826.0.1.3680043.8.498.79'
    dataset.Modality = 'CT' if sop_class == CTImageStorage else 'ES'
    dataset.Rows = dataset.Columns = 64
    dataset.SamplesPerPixel, dataset.PhotometricInterpretation = 1, 'MONOCHROME2'
    dataset.BitsAllocated = dataset.BitsStored = bits
    dataset.HighBit, dataset.PixelRepresentation = bits - 1, 0
    dataset.PixelData = b''.join(((x * y * number) % (256 if bits == 8 else 4096)).to_bytes(bits // 8, 'little') for y in range(64) for x in range(64))
    return dataset


def save(dataset, path, syntax=ExplicitVRLittleEndian):
    dataset.file_meta = FileMetaDataset()
    dataset.file_meta.TransferSyntaxUID = syntax
    dataset.save_as(path, enforce_file_format=True)
    return path


class Node:
    """A node that takes a CT and a video in the syntaxes given, and keeps what came and how it ended."""

    def __init__(self, ct, video):
        self.stored, self.ended, self.over = [], [], threading.Event()
        entity = AE(ae_title='NODE')
        entity.add_supported_context(CTImageStorage, ct)
        entity.add_supported_context(VideoEndoscopicImageStorage, video)

        def store(event):
            self.stored.append((str(event.request.AffectedSOPInstanceUID), str(event.context.transfer_syntax),
                                event.request.DataSet.getvalue()))
            return 0x0000

        def end(how):
            def handler(event):
                self.ended.append(how)
                self.over.set()
            return handler

        self.server = entity.start_server(('127.0.0.1', 0), block=False, evt_handlers=[
            (evt.EVT_C_STORE, store), (evt.EVT_RELEASED, end('released')), (evt.EVT_ABORTED, end('aborted')),
            (evt.EVT_CONN_CLOSE, end('closed'))])
        self.port = self.server.server_address[1]

    def finish(self):
        self.over.wait(10)
        self.server.shutdown()


failures = []


def check(condition, what):
    print('%s: %s' % ('PASS' if condition else 'FAIL', what))
    if not condition:
        failures.append(what)


def run(command, what):
    done = subprocess.run(list(map(str, command)), capture_output=True, text=True, timeout=600)
    if done.returncode:
        print(done.stdout[-2000:] + done.stderr[-4000:])
        print('FAIL: ' + what)
        sys.exit(1)
    return done


with tempfile.TemporaryDirectory(prefix='isix-store-unconvertible-') as temporary:
    folder = Path(temporary)
    objects = []
    (folder / 'support.mm').write_text(SUPPORT)
    for source in [*(ADAPTERS / name for name in ('IsiXDCMTKError.mm', 'IsiXDCMTKDataset.mm', 'IsiXDCMTKQueryRetrieveSCU.mm',
                                                  'IsiXDCMTKStoreSCU.mm', 'HorosJPEG2000Codec.cpp')), folder / 'support.mm']:
        target = folder / (source.stem + '.o')
        language = ['-x', 'c++'] if source.suffix == '.cpp' else ['-x', 'objective-c++', '-fobjc-arc']
        run(['xcrun', 'clang++', '-c', '-std=gnu++17', *language, '-w', '-mmacosx-version-min=15.0', '-I' + str(ADAPTERS), *includes, *openjpeg,
             source, '-o', target], '%s does not compile against the build\'s DCMTK' % source.name)
        objects.append(target)
    send = (SOURCES / 'DCMTKStoreSCU.swift').read_text(encoding='utf-8')
    (folder / 'copies.swift').write_text('import Foundation\n' + send[send.index('final class StoreTemporaryFiles {'):], encoding='utf-8')
    (folder / 'bridge.h').write_text(BRIDGE)
    (folder / 'main.swift').write_text(DRIVER)
    run(['xcrun', 'swiftc', '-swift-version', '5', *TARGET, '-module-name', 'StoreDriver', '-import-objc-header', folder / 'bridge.h',
         '-Xcc', '-I' + str(ADAPTERS), *module_flags('IsiXDICOMNetwork', folder / 'modules', TARGET), SOURCES / 'DCMTKStoreSCU+File.swift',
         SOURCES / 'StoreReport.swift', folder / 'copies.swift', folder / 'main.swift', *objects, *links, *archives, '-lc++',
         '-framework', 'Foundation', '-o', folder / 'send'], 'the send does not compile or link')

    first, last = save(image(CTImageStorage, 1), folder / 'first.dcm'), save(image(CTImageStorage, 2), folder / 'last.dcm')
    stream = b'\x00\x00\x00\x01\x67\x64\x00\x29' + bytes(range(256)) * 8  # an H.264 header and noise: nothing here decodes it
    video = image(VideoEndoscopicImageStorage, 3, bits=8)
    video.NumberOfFrames, video.PixelData = 1, encapsulate([stream])
    video['PixelData'].VR, video['PixelData'].is_undefined_length = 'OB', True
    save(video, folder / 'video.dcm', MPEG4HP41)
    run([folder / 'send', 'compress', save(image(CTImageStorage, 4), folder / 'whole.dcm'), folder / 'cut.dcm'], 'no JPEG 2000 copy was written')
    cut = dcmread(folder / 'cut.dcm')
    frame = next(generate_frames(cut.PixelData, number_of_frames=1))
    cut.PixelData = encapsulate([frame[:len(frame) // 6 * 2]])
    cut['PixelData'].is_undefined_length = True
    cut.save_as(folder / 'cut.dcm')
    # 12 bits stored in the high part of 16, which the JPEG 2000 encoder does not take.
    high = image(CTImageStorage, 5)
    high.BitsStored = 12
    save(high, folder / 'high.dcm')

    def sending(node, setting, *names):
        done = run([folder / 'send', node.port, setting, *(folder / name for name in names)], 'the send of %s did not end' % ', '.join(names))
        node.finish()
        print('  ' + '\n  '.join(done.stdout.strip().splitlines()))
        return done.stdout, [uid.rsplit('.', 1)[1] for uid, _, _ in node.stored]

    for name in ('video.dcm', 'cut.dcm'):
        node = Node(UNCOMPRESSED, UNCOMPRESSED)
        said, arrived = sending(node, 0, 'first.dcm', name, 'last.dcm')
        check(arrived == ['1', '2'], '%s: the CTs before and after it arrive (%s)' % (name, arrived))
        check(node.ended[:1] == ['released'], '%s: the association ends with a release (%s)' % (name, node.ended))
        check('SENT 2 FAILED ["%s"] AGAIN []' % name in said, '%s: only it is reported, and not tried again' % name)
        check('%s: not sent, because it is in ' % name in said and 'could not be converted to a transfer syntax the node accepts' in said,
              '%s: the alert names it and says why' % name)

    node = Node(UNCOMPRESSED, UNCOMPRESSED + [MPEG4HP41])
    said, arrived = sending(node, 0, 'first.dcm', 'video.dcm', 'last.dcm')
    check(arrived == ['1', '3', '2'] and 'SENT 3 FAILED []' in said, 'a node that takes H.264 gets the video too (%s)' % arrived)
    check(any(syntax == MPEG4HP41 and stream in data for _, syntax, data in node.stored), 'in H.264, its stream as it was')

    node = Node(UNCOMPRESSED + [JPEG2000Lossless], UNCOMPRESSED)
    said, arrived = sending(node, 1, 'first.dcm', 'high.dcm')
    syntaxes = [syntax for _, syntax, _ in node.stored]
    check(arrived == ['1', '5'] and syntaxes[:1] == [JPEG2000Lossless] and syntaxes[1] in UNCOMPRESSED,
          'an image the encoder does not take still goes uncompressed (%s)' % syntaxes)

if failures:
    sys.exit(1)
print('PASS: a file nothing can convert costs only itself')
