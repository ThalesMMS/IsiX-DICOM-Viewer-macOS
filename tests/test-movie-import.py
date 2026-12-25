#!/usr/bin/env python3
"""Importing a movie reads no more of it than the database keeps.

A movie is imported as one image a frame, 1200 at most, and its frames are
counted by decoding them. The reader went on to the end of the movie and the
count was cut afterwards: an hour of video was decoded for its first 40 seconds.
And a database that indexes only DICOM, as it does unless told otherwise,
decoded the movie whole before refusing it.

DicomFile's movieFrames is compiled as written and reads a movie of 1300 frames
and one of 40, made here. DicomFileIndexer's read of one file is compiled as
written over a double of the reader that counts the files it is asked to read.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tests'))
import isix_modules  # noqa: E402


def member(source, signature):
    start = source.index(signature)
    opening = source.index('{\n', start)
    depth = 0
    for index in range(opening, len(source)):
        depth += {'{': 1, '}': -1}.get(source[index], 0)
        if depth == 0:
            return source[start:index + 1]
    raise ValueError(signature)


readers = (root / 'Horos/Sources/DicomFile+NonDICOMReaders.swift').read_text(encoding='utf-8')
indexer = (root / 'Horos/Sources/DicomFileIndexer.swift').read_text(encoding='utf-8')

MOVIES = r'''
import AVFoundation
import Foundation
import IsiXDICOMFile

func check(_ ok: Bool, _ message: String) { if !ok { print("FAIL: \(message)"); exit(1) } }

enum Movies {
@FRAMES@
}

func write(_ frames: Int, to path: String) throws {
    let writer = try AVAssetWriter(outputURL: URL(fileURLWithPath: path), fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.jpeg, AVVideoWidthKey: 64, AVVideoHeightKey: 48])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
    writer.add(input)
    writer.startWriting()
    writer.startSession(atSourceTime: .zero)
    var buffer: CVPixelBuffer?
    CVPixelBufferCreate(nil, 64, 48, kCVPixelFormatType_32ARGB, nil, &buffer)
    for frame in 0..<frames {
        while !input.isReadyForMoreMediaData { usleep(500) }
        check(adaptor.append(buffer!, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30)), "a frame was not written")
    }
    input.markAsFinished()
    let done = DispatchSemaphore(value: 0)
    writer.finishWriting { done.signal() }
    done.wait()
    check(writer.status == .completed, "the movie was not written")
}

let folder = CommandLine.arguments[1]
for (frames, kept) in [(40, 40), (1300, 1200)] {
    let path = folder + "/\(frames).mov"
    try write(frames, to: path)
    let read = Movies.movieFrames(path)
    check(read?.frames == kept, "\(read?.frames ?? -1) of \(frames) frames were read, not \(kept)")
    check(read?.first?.width == 64 && read?.first?.height == 48, "the size of the movie is \(String(describing: read?.first))")
}
check(Movies.movieFrames(folder + "/none.mov") == nil, "a movie that is not there has frames")
print("PASS: a movie is read up to the frames the database keeps")
'''

REFUSAL = r'''
import Foundation
import IsiXDatabase
import IsiXDICOMFile

func check(_ ok: Bool, _ message: String) { if !ok { print("FAIL: \(message)"); exit(1) } }

final class DicomFile {
    static let importNoteKey = "note"
    nonisolated(unsafe) static var read: [String] = []
    let elements: NSMutableDictionary
    init?(_ path: String?) {
        guard let path else { return nil }
        Self.read.append((path as NSString).lastPathComponent)
        elements = ["filePath": path, "fileType": path.hasSuffix(".dcm") ? "DICOM" : "IMAGE"]
    }
    func dicomElements() -> NSMutableDictionary! { elements }
@MOVIE@
}
enum HorosObjCException { static func caught(_ body: () -> Void) -> NSException? { body(); return nil } }
enum DicomDatabaseObjC { static func log(_ exception: NSException, stack: Bool, _ function: String) {} }
struct DicomDatabase {
    func addImportRefusalSummary(_ summary: String!) {}
    var managedObjectContext: NSObject? { nil }
    func isLocal() -> Bool { true }
    func uniquePathForNewDataFile(withExtension: String) -> String? { nil }
}
final class DICOMImportRecovery {
    struct Record { let copy: String }
    static let recordKey = "record"
    var interruptedPath: String?
    func read(_ source: String, parsed: DicomFile?, database: DicomDatabase) throws -> DicomFile? { parsed }
    func refuse(_ error: Error, source: String) {}
}
enum DICOMTrailingDataRepair {
    static func intactLength(ofFileAt path: String) -> Int64? { nil }
    static func writeIntactCopy(ofFileAt path: String, to copy: String) -> Int64 { -1 }
}
func N2ManagedObjectContextPerformAndWait(_ context: NSObject?, _ body: () -> Void) { body() }
func DicomDatabaseQuarantineUnindexedImport(_ context: NSObject?, _ file: String?, _ data: String?, _ errors: String?) -> String? { nil }
func DicomDatabaseRetireImportedFileAfterSave(_ context: NSObject?, _ former: String?, _ new: String?) {}
func objcLength(_ object: Any?) -> Int { (object as? NSString)?.length ?? 0 }
enum ImportedFileNames {
    static func name(forPath path: String?) -> String? { nil }
    static func rememberInPlace(_ path: String) {}
}
enum HeaderImagePair { static func imagePath(forHeader path: String?) -> String? { nil } }
struct ImportDisposal {
    static func readFailure(_ path: String) -> String? { nil }
    func disposeOfUnreadable(_ path: String, dataDirPath: String?, errorsDirPath: String?, deleteFileListener: Bool) {
        disposed.append((path as NSString).lastPathComponent)
    }
}
nonisolated(unsafe) var disposed: [String] = []

/// No shared database here.
final class RemoteDicomDatabase {
    final class NamedFilesAnswer {}
    func refusalOfNamedFile(_ path: String?, _ answer: NamedFilesAnswer) -> String? { nil }
}

struct Indexer {
    static let sourceFileKey = "source"
    let database = DicomDatabase(), disposal = ImportDisposal(), rebuilding = false
    var importRefusals: ImportRefusals?
@READ@
@PAIR@
    let serverTakesNamedFiles = RemoteDicomDatabase.NamedFilesAnswer()
}

func read(_ name: String, dicomOnly: Bool) -> (taken: Int, summary: String) {
    let refusals = ImportRefusals(considered: 1), taken = NSMutableArray()
    Indexer().readFile("/none/" + name, parsed: nil, dicomOnly: dicomOnly, dataDirPath: "/none", errorsDirPath: nil, deleteFileListener: true,
                       refusals: refusals, recovery: DICOMImportRecovery(), into: taken)
    return (taken.count, refusals.summary)
}
let refused = read("exam.MOV", dicomOnly: true)
check(DicomFile.read.isEmpty, "the movie was read before it was refused")
check(refused.taken == 0 && disposed == ["exam.MOV"], "the refused movie was not disposed of")
check(refused.summary.contains("exam.MOV is IMAGE, and this database indexes only DICOM"), refused.summary)
check(read("exam.mov", dicomOnly: false).taken == 1, "a database that takes anything refused a movie")
check(read("1.dcm", dicomOnly: true).taken == 1, "a DICOM file was refused")
check(read("1.png", dicomOnly: true).summary.contains("indexes only DICOM") && DicomFile.read == ["exam.mov", "1.dcm", "1.png"], "\(DicomFile.read)")
print("PASS: a database that indexes only DICOM refuses a movie without reading it")
'''

with tempfile.TemporaryDirectory(prefix='isix-movie-import-') as temporary:
    folder = Path(temporary)
    flags = [flag for module in ('IsiXDICOMFile', 'IsiXDatabase') for flag in isix_modules.module_flags(module, folder / 'modules')]
    programs = {
        'movies': (MOVIES.replace('@FRAMES@', member(readers, 'static func movieFrames(')), []),
        'refusal': (REFUSAL.replace('@MOVIE@', member(readers, 'static func isMovieFile('))
                    .replace('@READ@', member(indexer, 'private func readFile(').replace('private func', 'func'))
                    .replace('@PAIR@', member(indexer, 'private func refusalOfPairInSharedDatabase(')),
                    [str(root / 'Horos/Sources/ImportRefusals.swift')])}
    for name, (text, sources) in programs.items():
        (folder / name).mkdir()
        main = folder / name / 'main.swift'
        main.write_text(text, encoding='utf-8')
        built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', *flags, *sources, str(main), '-o', str(folder / name / 'check')],
                               capture_output=True, text=True, timeout=600)
        if built.returncode:
            sys.exit('FAIL: %s does not compile:\n%s' % (name, built.stderr[-6000:]))
        run = subprocess.run([str(folder / name / 'check'), str(folder)], capture_output=True, text=True, timeout=300)
        print(run.stdout.strip() or run.stderr[-2000:])
        if run.returncode:
            sys.exit(1)
