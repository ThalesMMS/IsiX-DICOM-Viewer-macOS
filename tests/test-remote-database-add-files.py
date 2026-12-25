#!/usr/bin/env python3
"""What is added to a shared database reaches the server.

A RemoteDicomDatabase indexes in a local copy of the server's index, replaced at
each update, so a file that is not sent is gone at the next one and was never
anyone else's. The real -addFilesAtPaths: chain of DicomFileIndexer.swift
(the variants down to the indexer's call, with the read of a batch's headers
side by side, ParsedDICOMFiles, as DicomFile+DICOMReading.swift writes it) and
the real members of RemoteDicomDatabase.swift (the override, the background
sender, the upload and the incoming folder's pass) are compiled here against a
double of the indexer on a Core Data store in memory and a double of the
connection, and it is checked that:

- -addFiles of a generated object sends SENDG, with the file's bytes, from the
  temporary folder, and the image takes the name the server answered;
- -addFiles of anything else sends SENDD, and `importedFiles` reaches the indexer;
- the variants of -addFilesDescribed with fewer arguments send once, not twice;
- an addition that asks for no array sends all the same and answers none;
- an independent database, which has no address, sends through the main one;
- the frames of a multi-frame object send their one file once;
- each image takes the name the server gave its own file, a frame that of its
  multi-frame file, also when files of one frame go in the same request; when the
  answer counts other images nobody takes a name, and neither a sending to a
  DICOM node, which leaves the file out and says so, nor a download asks the
  server for the number the index here gave it;
- the plain DICOM files of one addition, whose headers are read side by side,
  each come to their read with their own header, in order, and are sent once;
- a new index between the addition and the sending does not lose the file;
- an answer that is not whole, which is how a server that refuses the request or
  cannot write the file ends it, is no arrival: the file waits, the person is
  told, and the server is asked again whether it wants a password; a file it
  answers it did not file goes again on its own, three times in all;
- what the server did not get is still on disk once the database and its folder
  are gone, goes to the same server alone, once, when its database opens again,
  and leaves the disk when the server has answered;
- an addition that added nothing sends nothing;
- a volume in two files (.hdr and .img), of which the server would get the
  header alone, is refused with its reason and not sent, whatever the case of
  the names; a single .nii is sent, also with an .img of its name beside it, and
  a local database takes the pair;
- a remote database asks for a pass when its incoming folder holds something, an
  independent one too, and its update timer looks; not when it is empty;
- an upload that fails keeps its files where they are, tells the person once,
  and the next update sends them again, as SENDG or SENDD as they were added;
  of an upload of several requests, only what the server did not answer, and
  a failure again tells nobody a second time;
- the server is asked to take out the image an edited file replaces in another
  study only after it answered that it filed the file: not when the sending
  fails, nor when it filed nothing; a request without an answer goes again at
  the next update, and one answered does not; asking again, without files, is
  not taken for files that arrived, and tells nobody again of those that wait;
- which images those are is known at the next run of the application too, when the
  edited file goes: they stay while its sending fails, and nothing else is taken out;
- a file that is not DICOM goes in a request of its own (SENDN) with the name it
  arrived with, to the real O2DatabaseConnection._saveUploadedFile through the
  real parser: a photo, a PDF and a NIfTI are kept there under a number and
  their own extension, with their name written in them, and the images here take
  those names; one that waited on disk goes the same way; a format the server
  does not take is not filed, and the person is told; a server that closes the
  connection at the question whether it knows the request has the file refused
  before it is indexed, once asked for all of them, and DICOM files are not;
- it goes with the date its file was created too, which the server's file takes,
  as the date of its study is that one;
- a copy to a shared database (the real uploadToSharedDatabase of SourceCopyJob),
  and an upload a plug-in asks for, send DICOM files as they did, and a photo and
  a NIfTI with their name and date; the notice at the end of the copy counts the
  files of a format the server does not take, those it did not file, and those
  of a request it did not answer, but not those a cancelled copy did not come to.
  It says how many files arrived, of how many, and where: also when the server
  closes the connection at the second request, and when a file is not there,
  which does not keep the others from going;
- a copy to a local database (the real fetchFromSharedDatabase of SourceCopyJob)
  made while an object made here is being sent leaves its file, which the server
  gets whole and which is shown here after; a file only fetched goes, and one
  that is gone when it is its turn fails the sending: no file of no bytes goes;
  a volume in two files comes with its voxels or is counted as a failure;
- a file of an archive the user gave (ImportedArchiveTracker) counts as taken
  only once the server answers that it filed it, a repaired copy too: not while
  it is sent, nor when the sending fails, in whole or in part, or the server
  filed nothing, and then the archive names the files; a local database takes
  it at once, and a quit that cuts the sending short asks nothing;
- the index an update replaced stays while a context of an upload or a pass
  still uses its coordinator, which saves in it, and goes at a later update
  once nothing does.

No app, no network and no DICOM file are needed.
"""
import importlib.util
import re
import subprocess
import sys
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tools'))
sys.path.insert(0, str(root / 'tests'))
import isix_modules  # noqa: E402  - the indexer reads the preferences through IsiXPreferences

spec = importlib.util.spec_from_file_location('swift_idiom_indicator', root / 'tools/swift-idiom-indicator.py')
indicator = importlib.util.module_from_spec(spec)
spec.loader.exec_module(indicator)


def member(source, signature):
    """A declaration of Swift, from `signature` through its closing brace."""
    at = source.index(signature)
    code = indicator.swift_code(source)
    depth, index = 0, code.index('{', at)
    while True:
        depth += {'{': 1, '}': -1}.get(code[index], 0)
        index += 1
        if depth == 0:
            return source[at:index]


SUPPORT_H = r'''
#import <Foundation/Foundation.h>
extern NSString * const HorosObjCExceptionKey;
/// The exceptions the double caught: what Core Data raised included.
extern NSInteger HorosCaughtExceptions;
@interface HorosObjCException : NSObject
+ (BOOL)performBlock:(void (NS_NOESCAPE ^)(void))block error:(NSError **)error NS_SWIFT_NAME(perform(_:));
@end
'''

SUPPORT_M = r'''
#import "Support.h"
NSString * const HorosObjCExceptionKey = @"exception";
NSInteger HorosCaughtExceptions = 0;
@implementation HorosObjCException
+ (BOOL)performBlock:(void (NS_NOESCAPE ^)(void))block error:(NSError **)error {
    @try { block(); return YES; }
    @catch (NSException *exception) {
        @synchronized ([HorosObjCException class]) { HorosCaughtExceptions += 1; }
        if (error) *error = [NSError errorWithDomain: @"double" code: 1 userInfo: @{HorosObjCExceptionKey: exception}];
        return NO;
    }
}
@end
'''

# What the real members ask of the parts of the application not brought here.
STAGE = r'''
import CoreData
import Foundation
import IsiXDICOMFile
import IsiXDICOMNetwork
import IsiXDatabase
import IsiXPreferences
import Synchronization

/// The double of the alert: it counts what would have been shown, from the
/// main run loop, which the double of that does not run.
func onMainRunLoop(_ body: @escaping @MainActor @Sendable () -> Void) {
    RemoteDicomDatabase.sentLock.lock()
    Stage.warnings += 1
    RemoteDicomDatabase.sentLock.unlock()
}

@MainActor
enum HorosAlertPanel {
    static func run(title: String?, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int { 1 }
}

extension Thread {
    @objc var status: String? { get { nil } set {} }
    @objc var progress: CGFloat { get { 0 } set {} }
    @objc func enterOperation() {}
    @objc func exitOperation() {}
    @objc func enterOperationIgnoringLowerLevels() {}
}

final class ThreadsManager {
    private static let shared = ThreadsManager()
    class func `default`() -> ThreadsManager { shared }
    func addThreadAndStart(_ thread: Thread) {}
}

extension NSArray {
    func splitArrayIntoChunks(ofMinSize minSize: UInt, maxChunks: UInt) -> NSArray {
        [NSValue(range: NSRange(location: 0, length: count))]
    }
}

func N2ManagedObjectContextPerformAndWait(_ context: NSManagedObjectContext?, _ body: () -> Void) {
    if let context { context.performAndWait(body) } else { body() }
}

func _N2LogExceptionImpl(_ exception: NSException, _ stack: Bool, _ place: String) {}


// The guards Swift puts where Objective-C had @try or @synchronized, around
// code that can raise an NSException (Core Data, KVC, DCMTK adapters, plugins,
// Foundation): Swift cannot catch one, and an exception crossing Swift frames
// would end the process. Every guard names HorosObjCException, so each one
// is counted where it stands.
extension HorosObjCException {

    /// The NSException that a failed perform(_:) carries in its error.
    static func exception(in error: Error) -> NSException? {
        return (error as NSError).userInfo[HorosObjCExceptionKey] as? NSException
    }

    /// Runs `body` as an @try block and answers the NSException it raised, or nil.
    @inline(__always)
    @discardableResult
    static func caught(_ body: () -> Void) -> NSException? {
        do {
            try perform(body)
            return nil
        } catch {
            return exception(in: error)
        }
    }

    /// Runs `body` as an @try block whose @catch calls `handler` with the
    /// NSException it raised.
    static func caught(_ body: () -> Void, catch handler: (NSException) -> Void) {
        if let raised = caught(body) {
            handler(raised)
        }
    }

    @discardableResult
    static func logged(_ function: String, stack: Bool = false, _ body: () -> Void) -> Bool {
        guard let raised = caught(body) else { return false }
        _N2LogExceptionImpl(raised, stack, function)
        return true
    }



    /// `@synchronized (object) { … }`: the same recursive lock on the same
    /// object, nothing locked when it is nil. An exception raised inside is
    /// caught, the lock is left, and the exception is raised again for the
    /// caller, as @synchronized does.
    @inline(__always)
    @discardableResult
    static func synchronized<T>(_ object: AnyObject?, _ body: () -> T) -> T {
        guard let object else { return body() }
        objc_sync_enter(object)
        var result: T?
        let raised = caught { result = body() }
        objc_sync_exit(object)
        if let raised { raised.raise() }
        return result!
    }

    /// Runs `body`, whose NSException goes on to the caller: it is caught where
    /// it was raised and raised again here, so that it does not unwind the Swift
    /// frames of `body`.
    @discardableResult
    static func raisingToCaller<T>(_ body: () -> T) -> T {
        var result: T?
        if let raised = caught({ result = body() }) {
            raised.raise()
        }
        return result!
    }

    /// Runs `body`, which may throw or raise: its error is thrown on, and an
    /// NSException it raised is thrown as `failure(exception)`.
    static func throwing<T, Failure: Error>(_ failure: (NSException) -> Failure, _ body: () throws -> T) throws -> T {
        var result: T?
        var thrown: Error?
        do {
            try perform {
                do { result = try body() } catch { thrown = error }
            }
        } catch {
            throw failure(exception(in: error)
                          ?? NSException(name: .genericException, reason: (error as NSError).localizedDescription, userInfo: nil))
        }
        if let thrown { throw thrown }
        return result!
    }
}


enum DicomDatabaseObjC {
    static func attempt(_ body: () -> Void) -> NSException? {
        do { try HorosObjCException.perform(body) } catch { return (error as NSError).userInfo[HorosObjCExceptionKey] as? NSException }
        return nil
    }
    static func log(_ exception: NSException, stack: Bool, _ place: String) {}
    static func localizedFileCount(_ count: Int) -> String { "\(count)" }
}

final class ImportRefusals {
    var count = 0
    var summary = "", damagedFiles: [String] = [], sources: [String: String] = [:]
    init(considered: Int, sources: [String: String] = [:]) {}
    func include(_ others: ImportRefusals) { count += others.count }
    func refuse(unreadable path: String, reason: String) { refuse(path, reason: reason) }
    /// The double of the read of one file refuses none; a read that raises is refused.
    func refuse(_ path: String) { count += 1; summary = path }
    func refuse(_ path: String, reason: String) { count += 1; summary = (path as NSString).lastPathComponent + " " + reason }
}

// The remote double hands the indexer plain files, with no repair candidates.
final class DICOMImportRecovery {
    let interruptedPath: String? = nil
    func cancel(_ fields: NSDictionary) -> String? { nil }
    func finish(in database: DicomDatabase, stopped: Bool) {}
}

/// Closed by a quit.
final class IncomingImportGate {
    nonisolated(unsafe) static let shared = IncomingImportGate()
    var isStopped = false
}

enum ActivityProgressCount { static func set(done: Int, total: Int, on thread: Thread) {} }
enum ImportShortfall { static func progressDone(index: Int, total: Int) -> Int { index } }

/// The double of the read of one file's header, which is what the read of a
/// batch's headers side by side makes of each plain DICOM file.
final class DicomFile {
    let path: String?
    init!(_ f: String!, dicomOnly DICOMOnly: Bool) { path = f }
    static func isDICOMFile(_ path: String) -> Bool {
        let ext = (path as NSString).pathExtension
        return !ImportFormats.isTakenFromClient(ext) && ext != "xyz"
    }
    class func nSreplaceBadCharacter(_ name: String) -> String! { name.replacingOccurrences(of: "/", with: "_") }
}

/// No plugin reads a format of its own here.
enum PluginManager {
    static func fileFormatPlugins() -> NSMutableDictionary! { nil }
}

@PARSED_FILES@

enum DCMTKStoreSCU { static func sendSyntax(forListenerSyntax syntax: Int32) -> Int32 { syntax } }

final class DicomImage: NSManagedObject {
    var storedPath: String? {
        get { value(forKey: "path") as? String }
        set { setValue(newValue, forKey: "path") }
    }
    @nonobjc func path() -> String! { storedPath }
    @nonobjc func fileType() -> String! { (storedPath ?? "").hasSuffix(".hdr") ? "ANALYZE" : "DICOM" }
    @nonobjc func width() -> NSNumber? { 512 }
    @nonobjc func height() -> NSNumber? { 512 }
    @NSManaged var inDatabaseFolder: NSNumber?
    @NSManaged var sopInstanceUID: String?
    @NSManaged var instanceNumber: NSNumber?
    @NSManaged var numberOfFrames: NSNumber?
    /// A path the image already answered, as the application's cache keeps it.
    var remembered: String?

    override func value(forUndefinedKey key: String) -> Any? {
        switch key {
        case "extension": return ((storedPath ?? "") as NSString).pathExtension.lowercased()
        case "series": return ["study": ["patientUID": "PATIENT"]]
        default: return nil
        }
    }

    /// As in the application: the folder of the database first, then the cache.
    func completePath() -> String! {
        if let remembered { return remembered }
        guard let path = storedPath, inDatabaseFolder?.boolValue == true else { return storedPath }
        let stored = path.hasPrefix("/") ? path : (Stage.dataDirectory as NSString).appendingPathComponent(path)
        return FileManager.default.fileExists(atPath: stored) ? stored : Stage.cachedPath(self)
    }
    func completePathOfAddedFile() -> String! { inDatabaseFolder?.boolValue == true ? completePath() : storedPath }
}

enum Stage {
    nonisolated(unsafe) static var dataDirectory = ""
    /// The folder of the files that wait for a server.
    nonisolated(unsafe) static var uploads = ""
    nonisolated(unsafe) static var cachedPath: (DicomImage) -> String? = { _ in nil }
    /// What the double of the indexer was told, one line per call.
    nonisolated(unsafe) static var indexed: [(generated: Bool, imported: Bool, returnArray: Bool)] = []
    /// The files that came to their read with a header already read, and the
    /// file that header was read from.
    nonisolated(unsafe) static var headers: [(path: String, header: String?)] = []
    /// What the window would say of the files refused.
    nonisolated(unsafe) static var refused: [String] = []
    /// The alerts that would have been shown.
    nonisolated(unsafe) static var warnings = 0

    static func coordinator() -> NSPersistentStoreCoordinator {
        let entity = NSEntityDescription()
        entity.name = "Image"
        entity.managedObjectClassName = NSStringFromClass(DicomImage.self)
        func attribute(_ name: String, _ type: NSAttributeType) -> NSAttributeDescription {
            let description = NSAttributeDescription()
            description.name = name
            description.attributeType = type
            description.isOptional = true
            return description
        }
        entity.properties = [attribute("path", .stringAttributeType), attribute("inDatabaseFolder", .booleanAttributeType),
                             attribute("sopInstanceUID", .stringAttributeType), attribute("instanceNumber", .integer32AttributeType),
                             attribute("numberOfFrames", .integer32AttributeType)]
        let model = NSManagedObjectModel()
        model.entities = [entity]
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        try! coordinator.addPersistentStore(ofType: NSInMemoryStoreType, configurationName: nil, at: nil, options: nil)
        return coordinator
    }
}

class DicomDatabase: NSObject {
    var managedObjectContext: NSManagedObjectContext!
    var main: DicomDatabase?
    let folder: String

    init(folder: String, main: DicomDatabase? = nil) {
        self.folder = folder
        self.main = main
        super.init()
        if main == nil {
            let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
            context.persistentStoreCoordinator = Stage.coordinator()
            managedObjectContext = context
        } else {
            managedObjectContext = main!.privateQueueIndependentContext()
        }
    }

    var mainDatabase: Any! { main }
    var name: String! { "shared database" }
    convenience init?(atPath path: String?, name: String?) { self.init(folder: path ?? "") }
    func privateQueueIndependentDatabase() -> Any? { self }
    func uniquePathForNewDataFile(withExtension ext: String) -> String? { folder + "/copy-" + UUID().uuidString + "." + ext }
    func isMainDatabase() -> Bool { main == nil }
    func privateQueueIndependentContext() -> NSManagedObjectContext! {
        let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        context.persistentStoreCoordinator = (main ?? self).managedObjectContext.persistentStoreCoordinator
        return context
    }
    func dataDirPath() -> String! { folder + "/DATABASE.noindex" }
    func reportsDirPath() -> String! { folder + "/REPORTS" }
    func errorsDirPath() -> String! { folder + "/NOT READABLE" }
    func tempDirPath() -> String! { folder + "/TEMP.noindex" }
    func incomingDirPath() -> String! { folder + "/INCOMING.noindex" }
    func hasFilesToImport() -> Bool {
        !((try? FileManager.default.contentsOfDirectory(atPath: incomingDirPath())) ?? []).isEmpty
    }
    func objects(withIDs objectIDs: [Any]!) -> [Any]! {
        var images: [Any] = []
        managedObjectContext.performAndWait {
            images = (objectIDs ?? []).compactMap { $0 as? NSManagedObjectID }.map { managedObjectContext.object(with: $0) }
        }
        return images
    }
    func initiateImportFilesFromIncomingDirUnlessAlreadyImporting() {}
    func setLastImportRefusalSummary(_ summary: String?) {}
    /// Refusals that damage nothing, told of all the same.
    struct FeedbackLog { func addRefusals(_ summary: String, ofDICOM: Bool) { Stage.refused.append(summary) } }
    let importFeedbackLog = FeedbackLog()
    func addImportRefusalSummary(_ summary: String) { Stage.refused.append(summary) }
    func isLocal() -> Bool { true }
    func checkForCorrectContextThreadIfDeclared() {}
    func checkForCorrectContextThread() {}

    /// The read of one file: the double of what it finds in a real one, whether
    /// or not its header came already read.
    func readFile(_ path: String?, parsed: DicomFile?, dicomOnly: Bool, dataDirPath: String?, errorsDirPath: String?, deleteFileListener: Bool,
                  refusals: ImportRefusals, into dicomFilesArray: NSMutableArray) {
        guard let path else { return }
        if let parsed { Stage.headers.append((path, parsed.path)) }
        dicomFilesArray.add(["filePath": path, "frames": (path as NSString).lastPathComponent.hasPrefix("frames") ? 3 : 1,
                             "fileType": DicomFile.isDICOMFile(path) ? "DICOM" : "IMAGE"] as NSDictionary)
    }

@IMPORT_MEMBERS@

    /// The indexer of the real database: the images of each file, one per frame, saved as it saves them.
    func addFilesDescribed(inDictionaries dicomFilesArray: [Any]!, postNotifications: Bool, rereadExistingItems: Bool, generatedByOsiriX: Bool, importedFiles: Bool, returnArray: Bool) -> [Any]! {
        Stage.indexed.append((generatedByOsiriX, importedFiles, returnArray))
        var objectIDs: [Any] = []
        managedObjectContext.performAndWait {
            var made: [DicomImage] = []
            for case let file as NSDictionary in dicomFilesArray ?? [] {
                let path = file["filePath"] as! String
                let inFolder = DatabaseCopyRule.isManagedFile(path, in: dataDirPath())
                let uid = UUID().uuidString
                let frames = file["frames"] as! Int
                for frame in 0..<frames {
                    let image = NSEntityDescription.insertNewObject(forEntityName: "Image", into: managedObjectContext) as! DicomImage
                    image.storedPath = inFolder ? (path as NSString).lastPathComponent : path
                    image.inDatabaseFolder = NSNumber(value: inFolder)
                    image.sopInstanceUID = uid
                    image.instanceNumber = NSNumber(value: frame + 1)
                    image.numberOfFrames = NSNumber(value: frames)
                    if (path as NSString).lastPathComponent.hasPrefix("frames-kept") { image.remembered = path }
                    made.append(image)
                }
            }
            try! managedObjectContext.save()
            objectIDs = made.map(\.objectID)
        }
        return returnArray ? objectIDs : nil
    }
}

/// What the real database's forwarders give the indexer.
final class ProcessGraph {
    static let process = ProcessGraph()
}

/// The indexer as a type of its own: its read of the files, pasted, over the
/// double of the read of one file.
struct DicomFileIndexer {
@SOURCE_KEY@
    let database: DicomDatabase
@ANSWER@
    let preferences = UserDefaults.standard
    /// Set by a rebuild and by the copy of a source, neither of a shared
    /// database: their batches go to the index without the override that sends.
    let rebuilding = false
    let sourceCopyBatch = false
    /// Set by the scan of a medium, which has a database of its own.
    let appliesRoutingRules: Bool? = nil
    var importRefusals: ImportRefusals?
    init(database: DicomDatabase, processGraph: ProcessGraph) { self.database = database }
    func addDescribedFiles(_ dicomFilesArray: [Any]?, postNotifications: Bool, rereadExistingItems: Bool, generatedByOsiriX: Bool,
                           importedFiles: Bool, returnArray: Bool) -> [Any]? {
        fatalError("an addition to a shared database went past the override that sends it")
    }
    func readFile(_ path: String?, parsed: DicomFile?, dicomOnly: Bool, dataDirPath: String?, errorsDirPath: String?, deleteFileListener: Bool,
                  refusals: ImportRefusals, recovery: DICOMImportRecovery, into dicomFilesArray: NSMutableArray) {
        if let refusal = refusalOfPairInSharedDatabase(path) {
            refusals.refuse(path ?? "", reason: refusal)
            return
        }
        if let path, !DicomFile.isDICOMFile(path), let refusal = (database as? RemoteDicomDatabase)?.refusalOfNamedFile(path, serverTakesNamedFiles) {
            refusals.refuse(path, reason: refusal)
            return
        }
        database.readFile(path, parsed: parsed, dicomOnly: dicomOnly, dataDirPath: dataDirPath, errorsDirPath: errorsDirPath,
                          deleteFileListener: deleteFileListener, refusals: refusals, into: dicomFilesArray)
    }

@INDEXER_MEMBERS@
}

/// `schedulePass(over:)`, which is what the real override asks of the single entry.
struct DatabaseIngest {
    static let process = DatabaseIngest()
    nonisolated(unsafe) static var passes: [DicomDatabase] = []
    func schedulePass(over database: DicomDatabase) { Self.passes.append(database) }
}

enum O2Interrupt: Error { case exception(NSException) }

/// A connection of the server, whose folder is `folder`: the real way it keeps the
/// files, and as many answers as it kept.
final class O2DatabaseConnection {
    nonisolated(unsafe) static var folder = ""
    /// A server of an earlier version closes the connection.
    nonisolated(unsafe) static var knowsNames = true
    nonisolated(unsafe) static var questions = 0
    /// A file it keeps and cannot read, which its answer has no image of.
    nonisolated(unsafe) static var unreadable: Data?
    /// How many images it finds in a PDF.
    nonisolated(unsafe) static var pages = 1
    struct Folder {
        func uniquePathForNewDataFile(withExtension ext: String) -> String? {
            RemoteDicomDatabase.sentLock.lock()
            defer { RemoteDicomDatabase.sentLock.unlock() }
            RemoteDicomDatabase.nextPathNumber += 1
            return O2DatabaseConnection.folder + "/\(RemoteDicomDatabase.nextPathNumber).\(ext)"
        }
    }
    let address = "client"
    var _savedFiles: [String] = []
    func _database() throws -> Folder? { Folder() }
    static func nilObject() -> O2Interrupt { .exception(NSException(name: .genericException, reason: nil, userInfo: nil)) }

    /// The bytes of each file it keeps, and the answer; nil when it closes the connection.
    func answer(to request: Data) -> (files: [Data], reply: Data)? {
        guard Self.knowsNames else { return nil }
        var parser = SharedDatabaseRequestParser(), files: [Data] = [], at = 0
        while true {
            let unread = Data(request.dropFirst(at))
            let (event, consumed) = unread.withUnsafeBytes { parser.next($0) { .init(isPasswordProtected: false, password: nil) } }
            at += consumed
            switch event {
            case .namedFile(let range, let name):
                files.append(unread.subdata(in: range))
                unread.withUnsafeBytes { try! _saveUploadedFile(UnsafeRawBufferPointer(rebasing: $0[range]), named: name) }
            case .complete(.upload(_, let count)):
                if count == 0 { Self.questions += 1 }
                return (files, SharedDatabaseReply.upload(pathNumbers: _savedFiles.filter { FileManager.default.contents(atPath: $0) != Self.unreadable }
                    .flatMap { path in Array(repeating: ((path as NSString).lastPathComponent as NSString).intValue, count: path.hasSuffix(".pdf") ? Self.pages : 1) }))
            default: return nil
            }
        }
    }
@SAVE@
}

class RemoteDicomDatabase: DicomDatabase {
    var address: String?
    /// What reached the connection: the address, the command, the files in it.
    struct Sent { let address: String?; let command: String; let files: [Data] }
    nonisolated(unsafe) static var sent: [Sent] = []
    nonisolated(unsafe) static var sentLock = NSLock()
    nonisolated(unsafe) static var nextPathNumber: UInt32 = 7000
    /// The requests that reached the double, answered or not.
    nonisolated(unsafe) static var attempts = 0
    /// Whether each next request is answered: false is a failure, which the
    /// real connection logs and answers nil. Answered once this is empty.
    nonisolated(unsafe) static var outcomes: [Bool] = []
    /// What happens while a request that fails is on its way.
    nonisolated(unsafe) static var beforeFailing: (() -> Void)?
    /// How many bytes of the answer to each next request arrive: 0 is a
    /// connection the server closed without one. All of them once this is empty.
    nonisolated(unsafe) static var bytesAnswered: [Int] = []
    /// Whether what the server asks for is known: its question for a password.
    var authenticationKnown = true
    /// How many images the server says it filed, when not one a file.
    nonisolated(unsafe) static var filed: Int?
    /// The paths the server was asked for the files of.
    nonisolated(unsafe) static var fetched: [String] = []
    func download(_ remotePaths: [Any]?, to localPaths: [Any]?) throws -> Bool {
        Self.fetched += (remotePaths ?? []).compactMap { $0 as? String }
        return false
    }
    /// The files the server gives when asked for them by their name.
    nonisolated(unsafe) static var given: [String: String] = [:]
    func downloadRemotePaths(_ remotePaths: [Any]?, toLocalPaths localPaths: [Any]?) -> Bool {
        zip(remotePaths as! [String], localPaths as! [String]).allSatisfy { name, path in
            guard let content = Self.given[name] else { return false }
            return (try? Data(content.utf8).write(to: URL(fileURLWithPath: path))) != nil
        }
    }
    func hasFiles(of images: [DicomImage]) -> Bool { false }
    /// The file here; one the server has comes from it first.
    func cacheData(for image: DicomImage, maxFiles: Int) -> String? {
        guard let path = localPath(for: image) else { return nil }
        if !FileManager.default.fileExists(atPath: path) { try? Data("fetched".utf8).write(to: URL(fileURLWithPath: path)) }
        return path
    }

@WAITING_PROPERTY@
@REPLACED_PROPERTY@
@IMAGES_PROPERTY@
@NAMES_PROPERTY@

    func initiateUpdate(ifChanged: Bool = false) -> Thread? { nil }
    override func isLocal() -> Bool { false }
    /// The destination of a copy.
    nonisolated(unsafe) static var destination: RemoteDicomDatabase?
    static func database(forLocation location: String?, port: UInt, name: String?, update: Bool) -> RemoteDicomDatabase? { destination }
    /// As the opening of the database of the server at `port`.
    func open(port: Int) {
        waitingUploads = .opened(address: "server", port: port, root: URL(fileURLWithPath: Stage.uploads))
        replacedImages = .opened(in: waitingUploads.directory, waiting: waitingUploads.origins)
    }
    /// The rows added are those with a name awaited here.
    func isAddedHere(_ row: NSManagedObject) -> Bool { false }

    /// The double of the connection: reads the request as the server does, and
    /// answers the name of each file.
    func sendRequest(_ request: NSData?, urgent: Bool) throws -> NSData? {
        synchronousRequest(request, urgent: urgent)
    }

    func synchronousRequest(_ request: NSData?, urgent now: Bool) -> NSData? {
        Self.sentLock.lock()
        Self.attempts += 1
        let answered = Self.outcomes.isEmpty ? true : Self.outcomes.removeFirst()
        Self.sentLock.unlock()
        if !answered {
            Self.beforeFailing?()
            return nil
        }
        let data = (request ?? NSData()) as Data
        if data.starts(with: Data("RMIMG".utf8)) {
            Self.sentLock.lock()
            Self.sent.append(Sent(address: address, command: "RMIMG", files: [data]))
            Self.sentLock.unlock()
            return SharedDatabaseReply.answer(true) as NSData
        }
        func integer(_ at: Int) -> Int {
            Int(data[data.startIndex + at]) << 24 | Int(data[data.startIndex + at + 1]) << 16 |
                Int(data[data.startIndex + at + 2]) << 8 | Int(data[data.startIndex + at + 3])
        }
        if data.starts(with: Data("DCMSE".utf8)) {
            // Four strings, and the paths.
            var at = 6, strings: [Data] = []
            while at < data.count {
                if strings.count == 4 { at += 4 }
                let length = integer(at)
                strings.append(data.dropFirst(at + 4).prefix(length - 1))
                at += 4 + length
            }
            Self.sentLock.lock()
            Self.sent.append(Sent(address: address, command: "DCMSE", files: strings.dropFirst(4).map { Data($0) }))
            Self.sentLock.unlock()
            return NSData()
        }
        if data.starts(with: Data("SENDN".utf8)) {
            guard let (files, reply) = O2DatabaseConnection().answer(to: data) else { return NSData() }
            guard !files.isEmpty else { return reply as NSData }
            Self.sentLock.lock()
            Self.sent.append(Sent(address: address, command: "SENDN", files: files))
            Self.sentLock.unlock()
            return reply as NSData
        }
        Self.sentLock.lock()
        let arrives = Self.bytesAnswered.isEmpty ? nil : Self.bytesAnswered.removeFirst()
        Self.sentLock.unlock()
        // Refused, or not all written: the server files none of them.
        if let arrives { return Data([0, 0, 0, 1, 0, 0, 27, 88].prefix(arrives)) as NSData }
        let count = integer(6)
        var at = 10
        var files: [Data] = []
        for _ in 0..<count {
            let length = integer(at)
            at += 4
            files.append(data[(data.startIndex + at)..<(data.startIndex + at + length)])
            at += length
        }
        let command = String(decoding: data.prefix(5), as: UTF8.self)
        Self.sentLock.lock()
        Self.sent.append(Sent(address: address, command: command, files: files))
        let answer = NSMutableData()
        // As the server: a number for each image, that of its file.
        let images = Self.filed.map { Array(repeating: 1, count: $0) } ?? files.map { $0.starts(with: Data("frames".utf8)) ? 3 : 1 }
        RemoteDicomDatabase._data(answer, appendInt: UInt32(images.reduce(0, +)))
        for frames in images {
            for _ in 0..<frames { RemoteDicomDatabase._data(answer, appendInt: Self.nextPathNumber) }
            Self.nextPathNumber += 1
        }
        Self.sentLock.unlock()
        return answer
    }

    /// An update: the index is another store, as in -updateOnMainThread:.
    func replaceIndex() {
        let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        context.persistentStoreCoordinator = Stage.coordinator()
        managedObjectContext = context
    }

@REMOTE_MEMBERS@
}

@REMOTE_FUNCTIONS@

/// The copy of images of the shared database to a local one.
func status(_ format: String, files count: Int) -> String { "" }
enum BrowserObjC { static func log(_ exception: NSException, stack: Bool, _ place: String) {} }
enum DatabaseFileCopy {
    static func copy(_ path: String, to destination: String, readOnly: Bool) throws { try FileManager.default.copyItem(atPath: path, toPath: destination) }
    /// As the application's, whose tests are those of IsiXDatabase.
    static func copyPair(header: String, image: String?, to storedHeader: String, beside storedImage: String, readOnly: Bool) throws {
        guard let image else { throw CocoaError(.fileNoSuchFile) }
        try copy(image, to: storedImage, readOnly: readOnly)
        try copy(header, to: storedHeader, readOnly: readOnly)
    }
}
struct SourceCopyJob {
    struct Databases { let source: DicomDatabase? }
    struct Destination { var location: String?; var port: UInt = 0; var name: String? }
    final class Copies { var files: [String] = []; func add(_ path: String) { files.append(path) } }
    let databases: Databases
    let images: [DicomImage]
    var imageIDs: [NSManagedObjectID]? { images.map(\.objectID) }
    let destination: Destination
    nonisolated(unsafe) static var failures = 0
    nonisolated(unsafe) static var copied: [String] = []
    func images(in database: DicomDatabase?) -> [DicomImage] { images }
    func distinctFiles(of images: [DicomImage]) -> [(image: DicomImage, path: String?)] { images.map { ($0, $0.remembered) } }
    func reportFailures(_ count: Int) { Self.failures = count }
    /// What the person is told, and the files it says did not arrive: "...: 1 of 3."
    nonisolated(unsafe) static var told: [String] = []
    func tell(_ message: String) {
        Self.told.append(message)
        let numbers = message.components(separatedBy: CharacterSet.decimalDigits.inverted).compactMap { Int($0) }
        Self.failures = numbers[1] - numbers[0]
    }
@TELL@
    func copiesAwaitingIndex(in database: DicomDatabase?) -> Copies { Copies() }
    enum Preset { case sourceCopy }
@UPLOAD@
    func indexCopies(_ copied: Copies, preset: Preset, in database: DicomDatabase?) -> Int { Self.copied = copied.files; return 0 }
@FETCH@
@VOXELS@
}
'''

DRIVER = r'''
import CoreData
import Foundation
import IsiXDICOMNetwork
import IsiXDatabase

func check(_ ok: Bool, _ message: String) { if !ok { print("FAIL: " + message); exit(1) } }

let work = CommandLine.arguments[1]
let files = FileManager.default
O2DatabaseConnection.folder = work + "/server"
try! files.createDirectory(atPath: O2DatabaseConnection.folder, withIntermediateDirectories: true)

func sentNow() -> [RemoteDicomDatabase.Sent] {
    RemoteDicomDatabase.sentLock.lock()
    defer { RemoteDicomDatabase.sentLock.unlock() }
    return RemoteDicomDatabase.sent
}

/// The sender runs on a thread of its own: what it sent, after it had the time to
/// send `count` requests and, when that is what is expected, nothing more.
func waitForSends(_ count: Int) -> [RemoteDicomDatabase.Sent] {
    let deadline = Date().addingTimeInterval(10)
    while sentNow().count < count && Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
    Thread.sleep(forTimeInterval: 0.1)
    return sentNow()
}

func reset() {
    RemoteDicomDatabase.sentLock.lock()
    RemoteDicomDatabase.sent = []
    RemoteDicomDatabase.attempts = 0
    RemoteDicomDatabase.outcomes = []
    Stage.warnings = 0
    RemoteDicomDatabase.sentLock.unlock()
    Stage.indexed = []
    Stage.headers = []
    Stage.refused = []
    DatabaseIngest.passes = []
}

func counted() -> (attempts: Int, warnings: Int) {
    RemoteDicomDatabase.sentLock.lock()
    defer { RemoteDicomDatabase.sentLock.unlock() }
    return (RemoteDicomDatabase.attempts, Stage.warnings)
}

/// The sender after it made `attempts` requests and had the time to note what
/// they did not send.
func waitForAttempts(_ attempts: Int) {
    let deadline = Date().addingTimeInterval(10)
    while counted().attempts < attempts && Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
    Thread.sleep(forTimeInterval: 0.2)
}

var databases = 0
/// The database of the server at `port`, one of its own when none is said.
func newDatabase(port: Int? = nil) -> RemoteDicomDatabase {
    databases += 1
    let database = RemoteDicomDatabase(folder: work + "/db\(databases)")
    database.address = "server"
    Stage.uploads = work + "/uploads"
    database.open(port: port ?? databases)
    for folder in [database.dataDirPath()!, database.tempDirPath()!, database.incomingDirPath()!] {
        try! files.createDirectory(atPath: folder, withIntermediateDirectories: true)
    }
    Stage.dataDirectory = database.dataDirPath()
    Stage.cachedPath = { database.localPath(for: $0) }
    return database
}

func write(_ name: String, in folder: String) -> String {
    let path = folder + "/" + name
    try! Data(name.utf8).write(to: URL(fileURLWithPath: path))
    return path
}

func add(_ database: DicomDatabase, _ paths: [String], generated: Bool = false, imported: Bool = false, returnArray: Bool = true) -> [Any]? {
    var added: [Any]?
    database.managedObjectContext.performAndWait {
        added = database.addFiles(atPaths: paths, postNotifications: true, dicomOnly: true, rereadExistingItems: true,
                                  generatedByOsiriX: generated, importedFiles: imported, returnArray: returnArray)
    }
    return added
}

// --- another run of the application, which opens the database of the server at port 950 ------
if CommandLine.arguments.count > 2 {
    databases = 1000
    let database = newDatabase(port: 950), expected = Int(CommandLine.arguments[2])!
    // A server that is away for one that expects nothing of the files that wait.
    if expected == 0 { RemoteDicomDatabase.outcomes = [false] }
    database._updateTimerCallback()
    _ = waitForSends(expected)
    Thread.sleep(forTimeInterval: 0.3)
    print(sentNow().map { $0.command + " " + $0.files.map { $0.base64EncodedString() }.joined(separator: ",") }.joined(separator: ";"))
    exit(0)
}

// --- a generated object, written in the database's folder ---------------------
let one = newDatabase()
let capture = write("100.dcm", in: one.dataDirPath())
let ids = add(one, [capture], generated: true)
var sent = waitForSends(1)
check(sent.count == 1, "the generated file reached no send: \(sent.count)")
check(sent[0].command == "SENDG" && sent[0].address == "server", "a generated file went as \(sent[0].command) to \(sent[0].address ?? "nobody")")
check(sent[0].files == [Data("100.dcm".utf8)], "the request does not hold the file")
check(ids?.count == 1, "the addition lost its answer")
check(!files.fileExists(atPath: capture), "the file stayed in the database folder of a remote database")
var cached: String?
var named: String?
let answered = one.objects(withIDs: ids)!.first as! DicomImage
for _ in 0..<500 {
    one.managedObjectContext.performAndWait {
        one.managedObjectContext.refreshAllObjects()
        named = answered.path()
    }
    if named == "7000.dcm" { break }
    Thread.sleep(forTimeInterval: 0.01)
}
one.managedObjectContext.performAndWait { cached = one.localPath(for: answered) }
check(cached != nil && files.fileExists(atPath: cached!), "the file is not in the cache of the remote database")
check(named == "7000.dcm", "the image did not take the name the server answered: \(named ?? "nil")")

// --- anything else ------------------------------------------------------------------
reset()
let elsewhere = write("dropped.dcm", in: work)
_ = add(one, [elsewhere], imported: true)
sent = waitForSends(1)
check(sent.count == 1 && sent[0].command == "SENDD", "a file that was not generated went as \(sent.first?.command ?? "nothing")")
check(Stage.indexed.count == 1 && Stage.indexed[0].imported && !Stage.indexed[0].generated, "the indexer was not told what was asked: \(Stage.indexed)")
check(files.fileExists(atPath: elsewhere), "a file outside the database folder was taken from where it was")

reset()
let backup = one.dataDirPath() + "-backup"
try! files.createDirectory(atPath: backup, withIntermediateDirectories: true)
let sibling = write("original.dcm", in: backup)
_ = add(one, [sibling], imported: true)
sent = waitForSends(1)
check(sent.count == 1 && sent[0].files == [Data("original.dcm".utf8)], "the sibling folder upload lost its original path")
check(files.fileExists(atPath: sibling), "the remote cache took a file from a sibling folder")

// --- the variants with fewer arguments send once --------------------------------------
reset()
let other = write("other.dcm", in: work)
one.managedObjectContext.performAndWait {
    _ = one.addFilesDescribed(inDictionaries: [["filePath": other, "frames": 1] as NSDictionary], postNotifications: true, rereadExistingItems: true,
                              generatedByOsiriX: true, returnArray: true)
}
sent = waitForSends(1)
check(sent.count == 1 && Stage.indexed.count == 1, "the variant of five arguments sent \(sent.count) times and indexed \(Stage.indexed.count)")
reset()
one.managedObjectContext.performAndWait {
    _ = one.addFilesDescribed(inDictionaries: [["filePath": other, "frames": 1] as NSDictionary], postNotifications: true, rereadExistingItems: true,
                              generatedByOsiriX: false)
}
sent = waitForSends(1)
check(sent.count == 1 && Stage.indexed.count == 1, "the variant of four arguments sent \(sent.count) times and indexed \(Stage.indexed.count)")

// --- no array asked for ---------------------------------------------------------------
reset()
let quiet = add(one, [other], returnArray: false)
sent = waitForSends(1)
check(sent.count == 1, "an addition that asked for no array sent nothing")
check(Stage.indexed.first?.returnArray == true, "the override does not ask for what it needs to send")
check(quiet == nil, "an addition that asked for no array got one")
reset()
var direct: [Any]? = []
one.managedObjectContext.performAndWait {
    direct = one.addFilesDescribed(inDictionaries: [["filePath": other, "frames": 1] as NSDictionary], postNotifications: true, rereadExistingItems: true,
                                   generatedByOsiriX: false, importedFiles: false, returnArray: false)
}
check(direct == nil && waitForSends(1).count == 1, "the indexer asked directly for no array got one, or sent nothing")

// --- a volume in two files, and one in a single file --------------------------------------
reset()
let header = write("brain.hdr", in: work), upperHeader = write("SCAN.HDR", in: work), nifti = write("single.nii", in: work)
_ = write("brain.img", in: work)
_ = write("SCAN.IMG", in: work)
_ = write("single.img", in: work)
let volumes = add(one, [header, nifti, upperHeader])
sent = waitForSends(1)
check(sent.count == 1 && sent[0].command == "SENDN" && sent[0].files == [Data("single.nii".utf8)], "of a pair and a single file, the server got \(sent.map { $0.files.map { String(decoding: $0, as: UTF8.self) } })")
check(volumes?.count == 1, "a pair the server would not have whole is in the list: \(volumes?.count ?? 0) images")
check(Stage.refused.count == 1 && Stage.refused[0].hasPrefix("SCAN.HDR is an image in two files (.hdr and .img)"), "the pair was refused without its reason: \(Stage.refused)")
reset()
check(add(one, [header])?.isEmpty == true && waitForSends(0).isEmpty, "a pair alone reached the server")
check(files.fileExists(atPath: header), "a refused header is gone from where the user has it")
reset()
let localDatabase = DicomDatabase(folder: work + "/local")
check(add(localDatabase, [header])?.count == 1 && Stage.refused.isEmpty, "a local database refused a pair: \(Stage.refused)")

// --- an independent database has no address --------------------------------------------
reset()
let worker = RemoteDicomDatabase(folder: one.folder, main: one)
check(worker.address == nil, "the double of an independent database has an address")
let imported = write("101.dcm", in: one.dataDirPath())
_ = add(worker, [imported])
sent = waitForSends(1)
check(sent.count == 1 && sent[0].address == "server", "an independent database sent to \(sent.first?.address ?? "nobody")")

// --- one file, many frames ----------------------------------------------------------
reset()
let frames = write("frames.dcm", in: work)
_ = add(one, [frames], generated: true)
sent = waitForSends(1)
check(sent.count == 1 && sent[0].files.count == 1, "a file of three frames went \(sent.first?.files.count ?? 0) times")
reset()
let framesInFolder = write("frames-in.dcm", in: one.dataDirPath())
let framesIDs = add(one, [framesInFolder], generated: true)
sent = waitForSends(1)
check(sent.count == 1 && sent[0].files == [Data("frames-in.dcm".utf8)],
      "a file of three frames in the database folder went as \(sent.first?.files.map(\.count) ?? []) of \(sent.count) requests")
var framesCached: String?
one.managedObjectContext.performAndWait { framesCached = one.localPath(for: one.objects(withIDs: framesIDs)!.first as? DicomImage) }
check(framesCached != nil && files.fileExists(atPath: framesCached!), "the next frame removed the file the first moved to the cache")
reset()
let framesKept = write("frames-kept.dcm", in: one.dataDirPath())
let keptIDs = add(one, [framesKept], generated: true)
sent = waitForSends(1)
check(sent.count == 1 && sent[0].files == [Data("frames-kept.dcm".utf8)],
      "frames that remember the path before the move went as \(sent.first?.files.map(\.count) ?? []) of \(sent.count) requests")
var keptCached: String?
one.managedObjectContext.performAndWait { keptCached = one.localPath(for: one.objects(withIDs: keptIDs)!.first as? DicomImage) }
check(keptCached != nil && files.fileExists(atPath: keptCached!), "a frame that remembered the path before the move removed the file the first moved")

// --- the names of the server, a file's frames all with that of their file --------------
/// The names the images of `ids` have in the index, once they are `count` names of the server or the time is over.
func names(_ ids: [Any]?, in database: RemoteDicomDatabase, given count: Int) -> [String] {
    var names: [String] = []
    for _ in 0..<300 {
        database.managedObjectContext.performAndWait {
            database.managedObjectContext.refreshAllObjects()
            names = database.objects(withIDs: ids).map { ($0 as! DicomImage).path() ?? "nil" }
        }
        if Set(names).filter({ Int(($0 as NSString).deletingPathExtension) ?? 0 >= 7000 }).count == count { break }
        Thread.sleep(forTimeInterval: 0.01)
    }
    return names
}
reset()
let named3 = newDatabase()
RemoteDicomDatabase.nextPathNumber = 8000
let mixedIDs = add(named3, [write("803.dcm", in: named3.dataDirPath()), write("frames-804.dcm", in: named3.dataDirPath()), write("805.dcm", in: named3.dataDirPath())], generated: true)
check(waitForSends(1).count == 1, "the mixed files went in \(sentNow().count) requests")
check(names(mixedIDs, in: named3, given: 3) == ["8000.dcm", "8001.dcm", "8001.dcm", "8001.dcm", "8002.dcm"],
      "the images of a mixed request took the names \(names(mixedIDs, in: named3, given: 3))")
func toNode(_ ids: [Any]?, _ database: RemoteDicomDatabase) -> [String] {
    let before = sentNow().count
    database.managedObjectContext.performAndWait {
        database.storeScuImages(database.objects(withIDs: ids), toDestinationAETitle: "NODE", address: "node", port: 104, transferSyntax: 0)
    }
    return sentNow().dropFirst(before).filter { $0.command == "DCMSE" }.flatMap { $0.files.map { String(decoding: $0, as: UTF8.self) } }
}
check(toNode(mixedIDs, named3) == ["8000.dcm", "8001.dcm", "8002.dcm"] && counted().warnings == 0, "the server was asked to send \(sentNow().last?.files.map { String(decoding: $0, as: UTF8.self) } ?? [])")
// The answer counts other images than the request has: nobody knows whose the names are.
reset()
RemoteDicomDatabase.filed = 2
let unnamedIDs = add(named3, [write("806.dcm", in: named3.dataDirPath()), write("frames-807.dcm", in: named3.dataDirPath())], generated: true)
_ = waitForSends(1)
RemoteDicomDatabase.filed = nil
check(names(unnamedIDs, in: named3, given: 2) == ["806.dcm", "frames-807.dcm", "frames-807.dcm", "frames-807.dcm"],
      "with an answer of another count the images took the names \(names(unnamedIDs, in: named3, given: 0))")
var before = counted().warnings
check(toNode((unnamedIDs ?? []) + (mixedIDs ?? []).prefix(1), named3) == ["8000.dcm"], "the server was asked to send a number it did not give: \(sentNow().last?.files.map { String(decoding: $0, as: UTF8.self) } ?? [])")
check(counted().warnings == before + 1, "the person was not told of the files left out of the sending")
before = sentNow().count
check(toNode(unnamedIDs, named3).isEmpty && sentNow().count == before, "a sending without a file the server knows was asked for")
named3.managedObjectContext.performAndWait {
    /// Whether the server was there to be asked to send the images of `ids` on.
    func asked(_ ids: [Any]?) -> Bool? {
        named3.requestStoreSCU(named3.objects(withIDs: ids), toDestinationAETitle: "NODE", address: "node", port: 104, transferSyntax: 0)
    }
    RemoteDicomDatabase.outcomes = [false, true]
    let answers = [asked(mixedIDs), asked(mixedIDs), asked(unnamedIDs)]
    check(answers == [false, true, nil], "a server that did not answer, one that did and one that was not asked: \(answers)")
}
named3.managedObjectContext.performAndWait {
    let images = named3.objects(withIDs: unnamedIDs) as! [DicomImage]
    for image in images { if let copy = named3.localPath(for: image) { try? files.removeItem(atPath: copy) } }
    check(named3.refreshCacheData(for: images[1]) == nil && !named3.downloadFiles(of: images) && RemoteDicomDatabase.fetched.isEmpty,
          "the server was asked for the files \(RemoteDicomDatabase.fetched), which it did not name")
    let known = named3.objects(withIDs: mixedIDs).last as! DicomImage
    if let copy = named3.localPath(for: known) { try? files.removeItem(atPath: copy) }
    _ = named3.refreshCacheData(for: known)
    check(RemoteDicomDatabase.fetched == ["8002.dcm"], "the file the server named was asked for as \(RemoteDicomDatabase.fetched)")
}

// --- plain DICOM files, whose headers are read side by side ---------------------------
reset()
let plain = (1...5).map { number -> String in
    let path = work + "/plain-\(number).dcm"
    try! (Data(count: 128) + Data("DICM plain-\(number)".utf8)).write(to: URL(fileURLWithPath: path))
    return path
}
_ = add(one, plain)
sent = waitForSends(1)
check(Stage.headers.map(\.path) == plain && Stage.headers.allSatisfy { $0.header == $0.path },
      "the files of a batch did not each come with their own header, in order: \(Stage.headers.map { ($0.header ?? "none") as NSString }.map(\.lastPathComponent))")
check(sent.count == 1 && Set(sent[0].files) == Set(plain.map { try! Data(contentsOf: URL(fileURLWithPath: $0)) }) && sent[0].files.count == plain.count,
      "the files of a batch whose headers were read side by side went as \(sent.map { $0.files.map(\.count) })")

// --- a new index meanwhile -----------------------------------------------------------
reset()
let second = newDatabase()
let late = write("late.dcm", in: work)
var lateIDs: [Any]?
second.managedObjectContext.performAndWait {
    lateIDs = second.addFilesDescribed(inDictionaries: [] as [Any], postNotifications: true, rereadExistingItems: true, generatedByOsiriX: false, importedFiles: false, returnArray: true)
}
check(lateIDs?.isEmpty == true && waitForSends(0).isEmpty, "an addition of nothing sent something")
let stale = second.managedObjectContext.persistentStoreCoordinator!
let context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
context.persistentStoreCoordinator = stale
var staleID: NSManagedObjectID!
context.performAndWait {
    let image = NSEntityDescription.insertNewObject(forEntityName: "Image", into: context) as! DicomImage
    try! context.save()
    staleID = image.objectID
}
second.replaceIndex()
let caughtBefore = HorosCaughtExceptions
RemoteDicomDatabase._uploadFilesAtPathsGeneratedByOsiriX(NSArray(objects: [late] as NSArray, [[staleID!]] as NSArray, NSNumber(value: false), second))
check(sentNow().count == 1, "a new index lost the file")
check(HorosCaughtExceptions == caughtBefore, "the images of the replaced index were looked up in the new one, and Core Data raised")

// --- the incoming folder -----------------------------------------------------------------
reset()
let third = newDatabase()
third.initiateImportFilesFromIncomingDirUnlessAlreadyImporting()
third._updateTimerCallback()
check(DatabaseIngest.passes.isEmpty, "an empty folder asked for a pass")
_ = write("url-1.zip", in: third.incomingDirPath())
third.initiateImportFilesFromIncomingDirUnlessAlreadyImporting()
check(DatabaseIngest.passes.count == 1 && DatabaseIngest.passes[0] === third, "what waits in the folder asked for no pass")
RemoteDicomDatabase(folder: third.folder, main: third).initiateImportFilesFromIncomingDirUnlessAlreadyImporting()
check(DatabaseIngest.passes.count == 2, "an independent database asked for no pass")
third._updateTimerCallback()
check(DatabaseIngest.passes.count == 3, "the update timer does not look at the folder")

// --- an upload that fails, and the next update ------------------------------------------
reset()
let fourth = newDatabase()
RemoteDicomDatabase.outcomes = [false]
let refusedIDs = add(fourth, [write("200.dcm", in: fourth.dataDirPath())], generated: true)
waitForAttempts(1)
check(sentNow().isEmpty && counted().warnings == 1, "a failed upload sent \(sentNow().count) and told the person \(counted().warnings) times")
var waiting: String?
fourth.managedObjectContext.performAndWait { waiting = fourth.localPath(for: fourth.objects(withIDs: refusedIDs)!.first as? DicomImage) }
check(waiting != nil && files.fileExists(atPath: waiting!), "the file of a failed upload is not where the next attempt looks")
check(fourth.waitingUploads.isPending(fileAt: waiting ?? ""), "a file the server does not have is not said to be here alone")
fourth._updateTimerCallback()
sent = waitForSends(1)
check(sent.count == 1 && sent[0].command == "SENDG" && sent[0].files == [Data("200.dcm".utf8)],
      "the next update sent \(sent.map(\.command)) with \(sent.first?.files.count ?? 0) files")
fourth._updateTimerCallback()
Thread.sleep(forTimeInterval: 0.3)
check(sentNow().count == 1 && counted().warnings == 1, "what arrived was sent again, or the person was told again")
check(!fourth.waitingUploads.isPending(fileAt: waiting ?? ""), "a file that arrived is said to be here alone")

// --- an edited file, whose image leaves its study ----------------------------------------
reset()
let edited = write("300.dcm", in: work), uids = SharedDatabaseReplacedImages.Image.Identifiers(series: "1.2.1", instance: "1.2.9.300")
let former = SharedDatabaseReplacedImagesQueue.Image(path: edited, image: .init(former: uids, new: uids), studyInstanceUID: "1.2", patientUID: "A")
let removal = SharedDatabaseReplacedImages(studyInstanceUID: "1.2", patientUID: "A", images: [former.image]).request
fourth.replace(former, with: .init(studyInstanceUID: "1.2", patientUID: "B"))
RemoteDicomDatabase.outcomes = [false]
_ = add(fourth, [edited])
waitForAttempts(1)
check(sentNow().isEmpty, "an image was to be taken out although the file that replaces it did not arrive: \(sentNow().map(\.command))")
// The file arrives at the next update; the request that follows gets no answer, and goes again at the one after.
RemoteDicomDatabase.sentLock.lock()
RemoteDicomDatabase.outcomes = [true, false]
RemoteDicomDatabase.sentLock.unlock()
fourth._updateTimerCallback()
waitForAttempts(3)
check(sentNow().map(\.command) == ["SENDD"], "sent \(sentNow().map(\.command))")
fourth._updateTimerCallback()
sent = waitForSends(2)
check(sent.map(\.command) == ["SENDD", "RMIMG"] && sent[1].files == [removal], "after the file arrived the server got \(sent.map(\.command))")
fourth._updateTimerCallback()
Thread.sleep(forTimeInterval: 0.3)
check(sentNow().count == 2, "an image already taken out was asked for again")
// A request asked again while files that wait are being sent, to a server that is away, is not a file that arrived:
// the person is told of them once.
reset()
RemoteDicomDatabase.outcomes = [false]
_ = add(fourth, [write("301.dcm", in: work)])
waitForAttempts(1)
RemoteDicomDatabase.sentLock.lock()
RemoteDicomDatabase.outcomes = [false]
RemoteDicomDatabase.beforeFailing = {
    RemoteDicomDatabase._uploadFilesAtPathsGeneratedByOsiriX(NSArray(objects: [] as NSArray, [] as NSArray, NSNumber(value: false), fourth))
}
RemoteDicomDatabase.sentLock.unlock()
fourth._updateTimerCallback()
waitForAttempts(2)
RemoteDicomDatabase.beforeFailing = nil
check(sentNow().isEmpty && counted().warnings == 1, "the person was told \(counted().warnings) times of a file that waits")
fourth._updateTimerCallback()
check(waitForSends(1).map(\.command) == ["SENDD"], "the file that waited was not sent")
// The server took the file and filed nothing.
reset()
RemoteDicomDatabase.filed = 0
fourth.replace(former, with: .init(studyInstanceUID: "1.2", patientUID: "B"))
_ = add(fourth, [edited])
check(waitForSends(1).map(\.command) == ["SENDD"], "an image was taken out for a file the server did not file: \(sentNow().map(\.command))")
RemoteDicomDatabase.filed = nil
// The person is told once the file waits again, which on a busy computer is well after the answer.
let toldBy = Date().addingTimeInterval(10)
while counted().warnings == 0 && Date() < toldBy { Thread.sleep(forTimeInterval: 0.01) }
fourth._updateTimerCallback()
check(waitForSends(3).map(\.command) == ["SENDD", "SENDD", "RMIMG"], "the file the server did not file went as \(sentNow().map(\.command))")

// --- an answer that is not whole, and one of fewer images --------------------------------
for (bytes, file) in [(0, "310.dcm"), (6, "311.dcm"), (4, "312.dcm")] {
    reset()
    fourth.authenticationKnown = true
    RemoteDicomDatabase.bytesAnswered = [bytes]
    _ = add(fourth, [write(file, in: fourth.dataDirPath())], generated: true)
    waitForAttempts(1)
    check(sentNow().isEmpty && counted().warnings == 1, "after an answer of \(bytes) bytes the person was told \(counted().warnings) times")
    check(!fourth.authenticationKnown, "after an answer of \(bytes) bytes the server is not asked again whether it wants a password")
    fourth._updateTimerCallback()
    check(waitForSends(1).map(\.files) == [[Data(file.utf8)]] && sentNow()[0].command == "SENDG", "a file whose answer was of \(bytes) bytes was not sent again")
    fourth._updateTimerCallback()
    Thread.sleep(forTimeInterval: 0.3)
    check(sentNow().count == 1 && counted().warnings == 1, "a file with a whole answer was sent again")
}
// The server filed one of two: each goes again, alone, and once.
reset()
RemoteDicomDatabase.filed = 1
_ = add(fourth, [write("313.dcm", in: work), write("314.dcm", in: work)])
_ = waitForSends(1)
check(counted().warnings == 1, "the person was told \(counted().warnings) times that the server did not file a file")
RemoteDicomDatabase.filed = nil
fourth._updateTimerCallback()
sent = waitForSends(3)
check(sent.dropFirst().map(\.files) == [[Data("313.dcm".utf8)], [Data("314.dcm".utf8)]], "the files of a request filed in part went as \(sent.dropFirst().map { $0.files.count })")
// A server that never files a file is not sent it for ever, and the person learns it.
reset()
RemoteDicomDatabase.filed = 0
_ = add(fourth, [write("315.dcm", in: work)])
_ = waitForSends(1)
for _ in 0..<4 {
    fourth._updateTimerCallback()
    Thread.sleep(forTimeInterval: 0.3)
}
check(sentNow().count == 3 && counted().warnings == 2, "a file the server never files was sent \(sentNow().count) times, and the person told \(counted().warnings)")
RemoteDicomDatabase.filed = nil

// --- the database goes while a file waits, and its server is opened again ------------------
reset()
/// The files that wait on disk, whatever the server.
func onDisk() -> [String] {
    (files.enumerator(atPath: work + "/uploads")?.compactMap { $0 as? String } ?? []).filter { $0.hasSuffix(".dcm") }
        .map { (try? String(contentsOfFile: work + "/uploads/" + $0, encoding: .utf8)) ?? "unread" }
}
let diskBefore = onDisk()
var gone: RemoteDicomDatabase? = newDatabase(port: 900)
RemoteDicomDatabase.outcomes = [false]
_ = add(gone!, [write("600.dcm", in: gone!.dataDirPath())], generated: true)
waitForAttempts(1)
let goneFolder = gone!.folder
gone = nil
try! files.removeItem(atPath: goneFolder)
check(Set(onDisk()).subtracting(diskBefore) == ["600.dcm"], "the file that waited went with the database: \(onDisk())")
let stranger = newDatabase(port: 901)
stranger._updateTimerCallback()
Thread.sleep(forTimeInterval: 0.3)
check(sentNow().isEmpty, "a file that waits for a server went to another")
let again = newDatabase(port: 900)
again._updateTimerCallback()
sent = waitForSends(1)
check(sent.count == 1 && sent[0].command == "SENDG" && sent[0].files == [Data("600.dcm".utf8)], "the server opened again got \(sent.map(\.command))")
newDatabase(port: 900)._updateTimerCallback()
again._updateTimerCallback()
Thread.sleep(forTimeInterval: 0.3)
check(sentNow().count == 1 && onDisk() == diskBefore, "the file the server has was sent again, or is still on disk: \(onDisk())")

// --- files that are not DICOM --------------------------------------------------------------
/// What the server keeps, by its name there: the bytes and the name written in it.
func onServer() -> [String: String] {
    Dictionary(uniqueKeysWithValues: try! files.contentsOfDirectory(atPath: O2DatabaseConnection.folder).map { name in
        let path = O2DatabaseConnection.folder + "/" + name
        return (name, String(decoding: try! Data(contentsOf: URL(fileURLWithPath: path)), as: UTF8.self) + " " + (ImportedFileOrigin.written(at: path)?.name ?? "-"))
    })
}
for name in onServer().keys { try! files.removeItem(atPath: O2DatabaseConnection.folder + "/" + name) }
reset()
O2DatabaseConnection.questions = 0
let shared = newDatabase()
RemoteDicomDatabase.nextPathNumber = 9000
let photo = write("57.jpg", in: shared.dataDirPath()), report = write("Report.PDF", in: work), volume = write("58.nii", in: shared.dataDirPath())
let origin = ImportedFileOrigin(name: "wound 2.JPG", folderKey: "0a1b")
origin.write(at: photo)
let otherIDs = add(shared, [photo, report, write("59.dcm", in: shared.dataDirPath()), volume])
sent = waitForSends(2)
check(Set(sent.map(\.command)) == ["SENDD", "SENDN"] && sent.first { $0.command == "SENDD" }?.files == [Data("59.dcm".utf8)] && Stage.refused.isEmpty,
      "the server got \(sent.map { "\($0.command) \($0.files.count)" }), and refused here: \(Stage.refused)")
let kept = onServer()
check(Set(kept.map { ($0.key as NSString).pathExtension + " " + $0.value }) == ["jpg 57.jpg wound 2.JPG", "pdf Report.PDF Report.PDF", "nii 58.nii 58.nii"], "the server keeps \(kept)")
let namesThere = Dictionary(uniqueKeysWithValues: kept.map { ($0.value.components(separatedBy: " ")[0], $0.key) })
let namesHere = names(otherIDs, in: shared, given: 4)
check(namesHere[0] == namesThere["57.jpg"] && namesHere[1] == namesThere["Report.PDF"] && namesHere[2].hasSuffix(".dcm") && namesHere[3] == namesThere["58.nii"],
      "the images are \(namesHere) here, and \(namesThere) there")
check(O2DatabaseConnection.questions == 1, "the server was asked \(O2DatabaseConnection.questions) times whether it takes the files")
// One that waited on disk goes with its name.
reset()
let waited = write("60.jpg", in: shared.dataDirPath())
origin.write(at: waited)
RemoteDicomDatabase.outcomes = [true, false]
_ = add(shared, [waited])
waitForAttempts(2)
shared._updateTimerCallback()
check(waitForSends(1).map(\.command) == ["SENDN"] && onServer().values.contains("60.jpg wound 2.JPG"), "a photo that waited went as \(sentNow().map(\.command)): \(onServer())")
// One the server does not take is not kept there, and the person learns it.
reset()
let strange = SharedUpload(path: write("a.jpg", in: work), generatedByViewer: false, name: ImportedFileOrigin(name: "a.sql", folderKey: "0a")), before2 = onServer().count
RemoteDicomDatabase._uploadFilesAtPathsGeneratedByOsiriX(NSArray(objects: [strange.path] as NSArray, [] as NSArray, NSNumber(value: false), shared,
                                                                 RemoteDicomDatabaseSentFiles(uploads: [strange], ofArchives: [nil])))
check(sentNow().count == 1 && onServer().count == before2 && counted().warnings == 1, "of a format it does not take the server keeps \(onServer()), and the person was told \(counted().warnings) times")
for _ in 0..<3 { shared._updateTimerCallback(); Thread.sleep(forTimeInterval: 0.2) }
check(sentNow().count == 3 && counted().warnings == 2, "a file the server does not take went \(sentNow().count) times, and the person was told \(counted().warnings)")
// An earlier version there: refused here, with the reason, and the DICOM file goes.
reset()
O2DatabaseConnection.knowsNames = false
let scans = (1...3).map { write("scan\($0).png", in: work) }
let taken = add(shared, scans + [write("61.dcm", in: work)])
check(taken?.count == 1 && waitForSends(1).map(\.command) == ["SENDD"], "with an earlier version there, \(taken?.count ?? 0) images were added and \(sentNow().map(\.command)) sent")
check(Stage.refused.count == 1 && Stage.refused[0].contains("is not DICOM, and the computer that shares the database cannot take it"), "refused with \(Stage.refused)")
check(counted().attempts == 2, "the server was asked \(counted().attempts - 1) times for the files of one import")
O2DatabaseConnection.knowsNames = true

// --- a copy from a local database to the shared one -----------------------------------------
let local2 = DicomDatabase(folder: work + "/source")
try! files.createDirectory(atPath: local2.dataDirPath(), withIntermediateDirectories: true)
RemoteDicomDatabase.destination = shared
O2DatabaseConnection.pages = 3
let taken2014 = Date(timeIntervalSince1970: 1_400_000_000.5)
/// A file of the source, created years ago.
func old(_ name: String, in folder: String = local2.dataDirPath()) -> String {
    let path = write(name, in: folder)
    try! files.setAttributes([.creationDate: taken2014], ofItemAtPath: path)
    return path
}
/// What the requests of the next copy come to; all are answered when empty.
var outcomesOfCopy: [Bool] = []
/// The copy of the files at `paths`, and how many the notice counts.
func copyToShared(_ paths: [String]) -> Int {
    reset()
    (RemoteDicomDatabase.outcomes, outcomesOfCopy) = (outcomesOfCopy, [])
    for name in onServer().keys { try! files.removeItem(atPath: O2DatabaseConnection.folder + "/" + name) }
    var images: [DicomImage] = []
    local2.managedObjectContext.performAndWait {
        images = paths.map { path in
            let image = NSEntityDescription.insertNewObject(forEntityName: "Image", into: local2.managedObjectContext) as! DicomImage
            image.remembered = path
            return image
        }
    }
    (SourceCopyJob.failures, SourceCopyJob.told) = (0, [])
    SourceCopyJob(databases: .init(source: local2), images: images, destination: .init(location: "server", name: "Ward")).uploadToSharedDatabase()
    return SourceCopyJob.failures
}
let scan = old("71.jpg"), brain = old("Brain.nii", in: work), pages = old("72.pdf"), dicom1 = old("73.dcm"), dicom2 = old("74.dcm")
origin.write(at: scan)
check(copyToShared([dicom1, scan, dicom2, brain, pages]) == 0 && SourceCopyJob.told.isEmpty, "a copy the server took whole counts \(SourceCopyJob.failures) failures")
check(sentNow().map(\.command) == ["SENDD", "SENDN"] && sentNow()[0].files == [Data("73.dcm".utf8), Data("74.dcm".utf8)], "the copy sent \(sentNow().map { "\($0.command) \($0.files.count)" })")
check(Set(onServer().values) == ["71.jpg wound 2.JPG", "Brain.nii Brain.nii", "72.pdf 72.pdf"], "the server keeps \(onServer()) of the copy")
for name in onServer().keys {
    let date = (try! files.attributesOfItem(atPath: O2DatabaseConnection.folder + "/" + name))[.creationDate] as! Date
    check(abs(date.timeIntervalSince(taken2014)) < 0.001, "\(name) has the date \(date) on the server")
}
// The files of a format it does not take, one it kept and could not read, and no answer.
check(copyToShared([dicom1, old("a.xyz"), scan, old("b.xyz")]) == 2 && sentNow().map(\.files.count) == [1, 1], "of two files of a format the server does not take \(SourceCopyJob.failures) are counted")
O2DatabaseConnection.unreadable = Data("Brain.nii".utf8)
check(copyToShared([scan, brain, pages]) == 1, "of a file the server did not file \(SourceCopyJob.failures) are counted")
O2DatabaseConnection.unreadable = nil
O2DatabaseConnection.knowsNames = false
check(copyToShared([dicom1, scan, brain]) == 2 && sentNow().map(\.command) == ["SENDD"], "with an earlier version there \(SourceCopyJob.failures) are counted")
O2DatabaseConnection.knowsNames = true
reset()
RemoteDicomDatabase.outcomes = [false]
check(shared.upload(filesAt: [dicom1, dicom2], imageObjects: nil, generatedByOsiriX: false) == 2, "DICOM files the server did not answer for are not counted")
RemoteDicomDatabase.outcomes = [false]
let cancelled = Thread {
    Thread.current.cancel()
    SourceCopyJob.failures = shared.upload(filesAt: [dicom1, dicom2], imageObjects: nil, generatedByOsiriX: false)
}
SourceCopyJob.failures = -1
cancelled.start()
while !cancelled.isFinished { Thread.sleep(forTimeInterval: 0.01) }
check(SourceCopyJob.failures == 0, "a cancelled copy counts \(SourceCopyJob.failures) of the files it did not come to")
// A file that is not there is one that did not arrive, and the others go.
check(copyToShared([dicom1, work + "/gone.dcm", dicom2]) == 1 && sentNow().map(\.files.count) == [2], "of a copy without a file \(SourceCopyJob.failures) are counted, and the server got \(sentNow().map(\.files.count))")
check(SourceCopyJob.told.count == 1 && SourceCopyJob.told[0].hasPrefix("Files that arrived at Ward: 2 of 3."), "of a copy without a file the person is told \(SourceCopyJob.told)")
check(copyToShared([work + "/gone.dcm"]) == 1 && counted().attempts == 0, "a copy without any file counts \(SourceCopyJob.failures) and asked the server \(counted().attempts) times")
// The server answers the first request, of more than 32 MB, and closes the connection at the second.
let overLimit = work + "/over-limit.dcm"
try! (Data(count: 128) + Data("DICM".utf8) + Data(count: 33 << 20)).write(to: URL(fileURLWithPath: overLimit))
outcomesOfCopy = [true, false]
check(copyToShared([overLimit, dicom1, dicom2]) == 2 && counted().attempts == 2 && sentNow().map(\.files.count) == [1], "of a copy cut at its second request \(SourceCopyJob.failures) are counted, after \(counted().attempts) requests")
check(SourceCopyJob.told.count == 1 && SourceCopyJob.told[0].hasPrefix("Files that arrived at Ward: 1 of 3."), "of a copy cut at its second request the person is told \(SourceCopyJob.told)")
try! files.removeItem(atPath: overLimit)
// Cancelled at the question about the files that are not DICOM, or before the request that then fails.
var unanswered = -1, raising = -1
let stopped = Thread {
    Thread.current.cancel()
    O2DatabaseConnection.knowsNames = false
    unanswered = copyToShared([scan, brain])
    O2DatabaseConnection.knowsNames = true
    outcomesOfCopy = [false]
    raising = copyToShared([dicom1, work + "/gone.dcm"])
}
stopped.start()
while !stopped.isFinished { Thread.sleep(forTimeInterval: 0.01) }
check(unanswered == 0 && raising == 0, "a copy cancelled before the server answered counts \(unanswered) and \(raising) files")
(RemoteDicomDatabase.destination, O2DatabaseConnection.pages) = (nil, 1)
// What a plug-in uploads.
reset()
shared.uploadFiles(atPaths: [scan, dicom1], imageObjects: nil, generatedByOsiriX: true)
check(sentNow().map(\.command) == ["SENDG", "SENDN"], "an upload of a plug-in sent \(sentNow().map(\.command))")
reset()

// --- a correction whose file goes at a later run of the application --------------------------
reset()
let corrected = newDatabase(port: 950), mine = write("700.dcm", in: corrected.dataDirPath()), never = write("701.dcm", in: work)
let leaving = SharedDatabaseReplacedImagesQueue.Image(path: mine, image: former.image, studyInstanceUID: "1.2", patientUID: "A")
var lost = leaving
(lost.path, lost.studyInstanceUID) = (never, "1.3")
for image in [leaving, lost] { corrected.replace(image, with: .init(studyInstanceUID: "1.2", patientUID: "B")) }
RemoteDicomDatabase.outcomes = [false]
RemoteDicomDatabase._uploadFilesAtPathsGeneratedByOsiriX(NSArray(objects: [mine] as NSArray, [] as NSArray, NSNumber(value: false), corrected,
                                                                 RemoteDicomDatabaseSentFiles(uploads: [SharedUpload(path: mine, generatedByViewer: false, isTemporary: true)], ofArchives: [nil])))
try! files.removeItem(atPath: corrected.folder)
/// What the server gets of the next run of the application.
func nextRun(requests: Int) -> String {
    let run = Process(), output = Pipe()
    run.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    (run.arguments, run.standardOutput) = ([work, String(requests)], output)
    try! run.run()
    let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    run.waitUntilExit()
    return text.trimmingCharacters(in: .whitespacesAndNewlines)
}
check(nextRun(requests: 0) == "", "the server was asked for the former image while the edited file has not arrived")
let done = "SENDD " + Data("700.dcm".utf8).base64EncodedString() + ";RMIMG " + removal.base64EncodedString()
let asked = nextRun(requests: 2)
check(asked == done, "after the application opened again the server got \(asked)")
check(nextRun(requests: 0) == "", "what was done was asked for again")

// --- a copy to a local database while an object made here is sent ---------------------------
let copied = newDatabase()
try! files.createDirectory(atPath: work + "/copies", withIntermediateDirectories: true)
/// Copies the images of `ids`, and answers the files that are still here.
func copy(_ ids: [Any]?) -> [Bool] {
    var still: [Bool] = []
    copied.managedObjectContext.performAndWait {
        let images = copied.objects(withIDs: ids) as! [DicomImage]
        SourceCopyJob(databases: .init(source: copied), images: images, destination: .init(location: work + "/copies", name: nil)).fetchFromSharedDatabase()
        still = images.map { files.fileExists(atPath: copied.localPath(for: $0)!) }
    }
    return still
}
reset()
// The 33 MB file goes first, and while it does the copy reads the segmentation, which the sender has not read yet.
let large = copied.dataDirPath() + "/800.dcm"
try! Data(count: 33 * 1024 * 1024).write(to: URL(fileURLWithPath: large))
let segmentation = write("801.dcm", in: copied.dataDirPath())
RemoteDicomDatabase.sentLock.lock()
let madeIDs = add(copied, [large, segmentation], generated: true)
check(copy(madeIDs) == [true, true] && SourceCopyJob.failures == 0 && SourceCopyJob.copied.count == 2, "the copy during the sending took away the file, or failed: \(SourceCopyJob.failures)")
RemoteDicomDatabase.sentLock.unlock()
sent = waitForSends(2)
check(sent.map(\.files).last == [Data("801.dcm".utf8)] && counted().warnings == 0, "the server got \(sent.map { $0.files.map(\.count) }) of an object copied while it was sent")
check(copy(madeIDs) == [true, true] && SourceCopyJob.copied.count == 2, "the object is not here any more after a copy")
var fetchedID: NSManagedObjectID!
copied.managedObjectContext.performAndWait {
    let image = NSEntityDescription.insertNewObject(forEntityName: "Image", into: copied.managedObjectContext) as! DicomImage
    (image.storedPath, image.inDatabaseFolder, image.sopInstanceUID) = ("12.dcm", true, "1.2.12")
    try! copied.managedObjectContext.save()
    fetchedID = image.objectID
}
check(copy([fetchedID!]) == [false] && SourceCopyJob.copied.count == 1, "a file that was only fetched stays here after the copy")
// A volume in two files comes with its voxels, under one name; without them it is not copied and is counted.
var pairs: [NSManagedObjectID] = []
copied.managedObjectContext.performAndWait {
    for number in [13, 14] {
        let image = NSEntityDescription.insertNewObject(forEntityName: "Image", into: copied.managedObjectContext) as! DicomImage
        (image.storedPath, image.inDatabaseFolder, image.sopInstanceUID) = ("\(number).hdr", true, "1.2.\(number)")
        try! copied.managedObjectContext.save()
        pairs.append(image.objectID)
    }
}
RemoteDicomDatabase.given = ["13.img": "voxels"]
let stillHere = copy(pairs)
check(SourceCopyJob.copied.count == 1 && SourceCopyJob.failures == 1, "of two volumes, one without its voxels, \(SourceCopyJob.copied) were copied and \(SourceCopyJob.failures) counted as failed")
check(stillHere[0] == false && files.contents(atPath: HeaderImagePair.imagePath(besideStoredHeader: SourceCopyJob.copied[0])) == Data("voxels".utf8),
      "a volume of a shared database is copied without its voxels beside it")
// The index was updated while the edited file of an image it has is sent: no name is awaited in the new one.
var sending: [SharedUpload] = []
copied.managedObjectContext.performAndWait {
    sending = [SharedUpload(path: copied.localPath(for: copied.objects(withIDs: [fetchedID!])[0] as? DicomImage)!, generatedByViewer: false)]
}
copied.waitingUploads.began(sending)
check(copy([fetchedID!]) == [true], "the copy took away a file that is being sent since before an update of the index")
copied.waitingUploads.ended(sending)
check(copy([fetchedID!]) == [false], "a file whose sending ended stays here after the copy")
// One that goes while the sending is under way.
reset()
RemoteDicomDatabase.sentLock.lock()
_ = add(copied, [write("802.dcm", in: work), large, write("803.dcm", in: work)].map { path in
    guard path == large else { return path }
    let again = work + "/large.dcm"
    try! Data(count: 33 * 1024 * 1024).write(to: URL(fileURLWithPath: again))
    return again
})
Thread.sleep(forTimeInterval: 0.3)
try! files.removeItem(atPath: work + "/803.dcm")
RemoteDicomDatabase.sentLock.unlock()
_ = waitForSends(1)
Thread.sleep(forTimeInterval: 0.3)
check(sentNow().count == 1 && !sentNow().flatMap(\.files).contains(Data()) && counted().warnings == 1, "a file that was gone went as \(sentNow().map { $0.files.map(\.count) })")

// --- several requests: only what the server did not answer, and one alert --------------
reset()
let big = work + "/big.dcm"
try! Data(count: 33 * 1024 * 1024).write(to: URL(fileURLWithPath: big))
let small = write("small.dcm", in: work)
RemoteDicomDatabase.outcomes = [true, false]
_ = add(fourth, [big, small])
check(Stage.headers.isEmpty, "files that are not plainly DICOM came to their read with a header")
waitForAttempts(2)
sent = sentNow()
check(sent.count == 1 && sent[0].files.count == 1 && sent[0].files[0].count == 33 * 1024 * 1024,
      "the first request of the upload did not arrive alone: \(sent.map { $0.files.map(\.count) })")
check(counted().warnings == 1, "the failure of the second request told the person \(counted().warnings) times")
RemoteDicomDatabase.sentLock.lock()
RemoteDicomDatabase.outcomes = [false]
RemoteDicomDatabase.sentLock.unlock()
fourth._updateTimerCallback()
waitForAttempts(3)
check(sentNow().count == 1 && counted().warnings == 1, "a second failure in a row told the person again, or sent something")
fourth._updateTimerCallback()
sent = waitForSends(2)
check(sent.count == 2 && sent[1].command == "SENDD" && sent[1].files == [Data("small.dcm".utf8)],
      "the next update did not send only what had not arrived: \(sent.dropFirst().map { "\($0.command) \($0.files.map(\.count))" })")
fourth._updateTimerCallback()
Thread.sleep(forTimeInterval: 0.3)
check(sentNow().count == 2, "what arrived was sent again")

// --- the archive the files came from ------------------------------------------------------
/// What the archive was told, by any thread.
final class Told: @unchecked Sendable {
    private let lock = NSLock()
    private var outcomes: [ImportedArchiveOutcome] = []
    var all: [ImportedArchiveOutcome] { lock.withLock { outcomes } }
    func add(_ outcome: ImportedArchiveOutcome) { lock.withLock { outcomes.append(outcome) } }
}
/// `names`, files of an archive that the scan of the incoming folder moved to the
/// data folder of `database`, indexed as the scan has them indexed: it then says
/// that the database took them. A name with a second one has a repaired copy
/// under it, which is what is indexed.
func importArchive(_ names: [(came: String, indexed: String, bytes: Int)], into database: DicomDatabase) -> Told {
    let told = Told(), tracker = ImportedArchiveTracker.shared, folder = database.dataDirPath()!
    tracker.follow(names.map(\.came), in: folder) { told.add($0) }
    let described = names.map { name -> NSDictionary in
        let path = folder + "/" + name.indexed
        try! Data(count: name.bytes).write(to: URL(fileURLWithPath: path))
        guard name.came != name.indexed else { return ["filePath": path, "frames": name.came.hasPrefix("frames") ? 3 : 1] }
        return ["filePath": path, "frames": 1, DicomFileIndexer.sourceFileKey: folder + "/" + name.came]
    }
    database.managedObjectContext.performAndWait {
        _ = database.addFilesDescribed(inDictionaries: described, postNotifications: true, rereadExistingItems: true,
                                       generatedByOsiriX: false, importedFiles: false, returnArray: true)
    }
    tracker.accepted(names.map { folder + "/" + $0.came })
    return told
}
let archived = newDatabase()
reset()
RemoteDicomDatabase.sentLock.lock() // the server does not answer yet
var told = importArchive([("400.dcm", "400.dcm", 10), ("401.dcm", "402.dcm", 10)], into: archived)
Thread.sleep(forTimeInterval: 0.2)
check(told.all.isEmpty, "the archive is offered before the server has its files: \(told.all)")
RemoteDicomDatabase.sentLock.unlock()
_ = waitForSends(1)
check(told.all == [ImportedArchiveOutcome(accepted: 2, refused: [])], "after the sending the archive was told \(told.all)")

reset()
RemoteDicomDatabase.outcomes = [false]
told = importArchive([("403.dcm", "403.dcm", 10)], into: archived)
waitForAttempts(1)
check(told.all == [ImportedArchiveOutcome(accepted: 0, refused: ["403.dcm"])], "after a sending that failed the archive was told \(told.all)")
archived._updateTimerCallback()
check(waitForSends(1).count == 1 && told.all.count == 1, "the next attempt told the archive again: \(told.all)")

reset()
RemoteDicomDatabase.outcomes = [true, false]
told = importArchive([("404.dcm", "404.dcm", 33 * 1024 * 1024), ("405.dcm", "405.dcm", 10)], into: archived)
waitForAttempts(2)
check(told.all == [ImportedArchiveOutcome(accepted: 1, refused: ["405.dcm"])], "after a sending cut short the archive was told \(told.all)")

reset()
RemoteDicomDatabase.filed = 0
told = importArchive([("406.dcm", "406.dcm", 10)], into: archived)
_ = waitForSends(1)
check(told.all == [ImportedArchiveOutcome(accepted: 0, refused: ["406.dcm"])], "a file the server did not index was told as \(told.all)")
// One file of three frames and one of an image: three images leave one of them out.
for (filed, outcome) in [(3, ImportedArchiveOutcome(accepted: 0, refused: ["407.dcm", "frames-1.dcm"])), (4, ImportedArchiveOutcome(accepted: 2, refused: []))] {
    reset()
    RemoteDicomDatabase.filed = filed
    told = importArchive([("frames-1.dcm", "frames-1.dcm", 10), ("407.dcm", "407.dcm", 10)], into: archived)
    _ = waitForSends(1)
    check(told.all == [outcome], "two files of four images, of which the server filed \(filed), were told as \(told.all)")
}
RemoteDicomDatabase.filed = nil

reset()
IncomingImportGate.shared.isStopped = true
RemoteDicomDatabase.outcomes = [false]
told = importArchive([("408.dcm", "408.dcm", 10)], into: archived)
waitForAttempts(1)
check(told.all.isEmpty, "a quit told the archive \(told.all)")
IncomingImportGate.shared.isStopped = false

let local = DicomDatabase(folder: work + "/local")
try! files.createDirectory(atPath: local.dataDirPath(), withIntermediateDirectories: true)
reset()
told = importArchive([("1.dcm", "1.dcm", 10), ("2.dcm", "3.dcm", 10)], into: local)
check(told.all == [ImportedArchiveOutcome(accepted: 2, refused: [])], "a local database told the archive \(told.all)")

// --- the index an update replaced, and the contexts that still use it -------------------
let fifth = newDatabase()
let replaced = URL(fileURLWithPath: work + "/file-replaced")
var writer: NSManagedObjectContext? = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
autoreleasepool {
    let coordinator = NSPersistentStoreCoordinator(managedObjectModel: Stage.coordinator().managedObjectModel)
    try! coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: replaced, options: nil)
    let previous = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
    previous.persistentStoreCoordinator = coordinator
    writer!.persistentStoreCoordinator = coordinator
    fifth.retireIndex(of: previous)
}
autoreleasepool { fifth.retireIndex(of: nil) }
check(files.fileExists(atPath: replaced.path), "an index a context still uses was removed at the next update")
var savedInReplaced = false
autoreleasepool {
    writer!.performAndWait {
        _ = NSEntityDescription.insertNewObject(forEntityName: "Image", into: writer!)
        savedInReplaced = (try? writer!.save()) != nil
    }
}
check(savedInReplaced, "a context could not save in the index an update replaced")
autoreleasepool { writer = nil }
var retired = false
for _ in 0..<200 where !retired {
    autoreleasepool { fifth.retireIndex(of: nil) }
    retired = !files.fileExists(atPath: replaced.path)
    if !retired { Thread.sleep(forTimeInterval: 0.01) }
}
check(retired, "the index an update replaced stayed once nothing used it")
print("ok")
'''


def main():
    remote = ''.join((root / 'Horos/Sources' / name).read_text(encoding='utf-8') for name in ('RemoteDicomDatabase.swift', 'RemoteDicomDatabase+DICOMSend.swift'))
    importer = (root / 'Horos/Sources/DicomFileIndexer.swift').read_text(encoding='utf-8')
    reading = (root / 'Horos/Sources/DicomFile+DICOMReading.swift').read_text(encoding='utf-8')

    overrides = indicator.swift_code(remote).count('override func addFilesDescribed(')
    if overrides != 1:
        print('FAIL: %d overrides of addFilesDescribed: the shorter variants come to the one that takes importedFiles, and a second one sends twice' % overrides)
        return 1

    # The indexer's read of the files is a member of DicomFileIndexer; the
    # selectors of the database forward to it. It reads the headers of a batch
    # through ParsedDICOMFiles, compiled as written over the doubles of the
    # read of one header and of the plugins' formats.
    parsed_files = member(reading, 'struct ParsedDICOMFiles {')
    indexer_members = [member(importer, 'func addFiles(atPaths paths: NSArray?, postNotifications: Bool, dicomOnly: Bool, '
                                        'rereadExistingItems: Bool, generatedByOsiriX: Bool,\n'),
                       member(importer, 'static func process(_ database: DicomDatabase) -> DicomFileIndexer {'),
                       member(importer, 'private func refusalOfPairInSharedDatabase(')]
    # The read of one file is a double here: that the real one asks for the
    # refusal, and drops the fields it read, is in its source.
    if not re.search(r'refusedByPolicy = refusalOfPairInSharedDatabase\(newFile\) \?\? .*?\n\s*if refusedByPolicy != nil \{ curDict = nil \}',
                     member(importer, 'private func readFile('), re.S):
        print('FAIL: the read of a file does not refuse a volume in two files for a shared database')
        return 1
    if ': (database as? RemoteDicomDatabase)?.refusalOfNamedFile(newFile, serverTakesNamedFiles))' not in member(importer, 'private func readFile('):
        print('FAIL: the read of a file does not refuse one the server of a shared database cannot take')
        return 1
    answer = re.search(r'^[ \t]*private let serverTakesNamedFiles = .*$', importer, re.M)
    save = member((root / 'Horos/Sources/BonjourPublisher.swift').read_text(encoding='utf-8'), 'private func _saveUploadedFile(')
    fetch = member((root / 'Horos/Sources/SourceCopyJob.swift').read_text(encoding='utf-8'), 'private func fetchFromSharedDatabase(').replace('private func', 'func', 1)
    voxels = member((root / 'Horos/Sources/SourceCopyJob.swift').read_text(encoding='utf-8'), 'private func fetchVoxels(')
    upload = member((root / 'Horos/Sources/SourceCopyJob.swift').read_text(encoding='utf-8'), 'private func uploadToSharedDatabase(').replace('private func', 'func', 1)
    tell = member((root / 'Horos/Sources/SourceCopyJob.swift').read_text(encoding='utf-8'), 'private func tellNotSent(').replace('private func', 'func', 1)
    import_members = [member(importer, signature) for signature in (
        'func addFiles(atPaths paths: [Any]!, postNotifications: Bool, dicomOnly: Bool, rereadExistingItems: Bool, generatedByOsiriX: Bool, importedFiles: Bool, returnArray: Bool) -> [Any]! {',
        'func addFilesDescribed(inDictionaries dicomFilesArray: [Any]!, postNotifications: Bool, rereadExistingItems: Bool, generatedByOsiriX: Bool) -> [Any]! {',
        'func addFilesDescribed(inDictionaries dicomFilesArray: [Any]!, postNotifications: Bool, rereadExistingItems: Bool, generatedByOsiriX: Bool, returnArray: Bool) -> [Any]! {')]
    remote_members = [member(remote, signature) for signature in (
        '@objc(localPathForImage:)',
        'public override func addFilesDescribed(',
        '@objc(_uploadFilesAtPathsGeneratedByOsiriX:)',
        '@objc(uploadFilesAtPaths:imageObjects:generatedByOsiriX:)',
        'func upload(filesAt paths',
        'private func uploadFiles(atPaths paths: [Any]?, imageObjects images: [[NSObject]]?, generatedByOsiriX: Bool, separately: Bool,',
        'var server: RemoteDicomDatabase {',
        'func isSentFromHere(',
        'final class NamedFilesAnswer',
        'func refusalOfNamedFile(',
        'func serverPath(',
        'private func giveNames(',
        '@objc(refreshCacheDataForImage:)',
        'func downloadFiles(of images',
        '@objc(storeScuImages:toDestinationAETitle:address:port:transferSyntax:)',
        'func requestStoreSCU(',
        'private func tellNotSent(',
        'func send(_ uploads: [SharedUpload]',
        'private func recordUpload(',
        'private class func settle(',
        'private func sendWhatWaits(',
        'private func retireIndex(',
        '@objc(_data:appendInt:)',
        '@objc(_data:appendStringUTF8:)',
        '@objc(data:readInteger:)',
        '@objc func _updateTimerCallback() {',
        'func replace(_ image',
        'func removeReplacedImages(_ replaced',
        'func removeReplacedImages(filed',
        'private func answer(to request',
        'public override func initiateImportFilesFromIncomingDirUnlessAlreadyImporting() {',
        'private func requestPassForFilesThatWait() {')]
    remote_functions = [member(remote, signature) for signature in (
        'private enum SharedDatabaseClientFailure',
        'private func raisingForObjectiveC<',
        'private func remoteDicomDatabaseAdd(',
        'private final class RemoteDicomDatabaseSentFiles',
        'private enum RemoteDicomDatabaseFileName',
        'private struct RemoteDicomDatabaseReplacedIndex')]
    waiting_property = re.search(r'^[ \t]*private\(set\) var waitingUploads = .*$', remote, re.M)
    if 'waitingUploads = .opened(address: self.address, port: port)' not in member(remote, '@objc(initWithHost:port:update:)') \
            or 'self.sendWhatWaits()' not in member(remote, '@objc(updateOnMainThread:)'):
        print('FAIL: a shared database that opens does not send what an earlier opening of its server could not')
        return 1
    if 'replacedImages = .opened(in: waitingUploads.directory, waiting: waitingUploads.origins)' not in member(remote, '@objc(initWithHost:port:update:)'):
        print('FAIL: a shared database that opens does not know the images an earlier opening was to take out')
        return 1
    if not waiting_property:
        print('FAIL: the main database keeps no waitingUploads')
        return 1
    images_property = re.search(r'^[ \t]*private var replacedImages = .*$', remote, re.M)
    if not images_property:
        print('FAIL: the main database does not know the images that edited ones replace')
        return 1
    names_property = re.search(r'^[ \t]*private let fileNames = .*$', remote, re.M)
    if not names_property:
        print('FAIL: the main database does not know the files the server has not named')
        return 1
    replaced_property = re.search(r'^[ \t]*private var _replacedIndexes: .*$', remote, re.M)
    if not replaced_property:
        print('FAIL: the main database keeps no _replacedIndexes')
        return 1
    # And what it notes in the fields of a file: refused, or cut short.
    keys = re.findall(r'^[ \t]*static let (?:sourceFile|interrupted|refused)Key = .*$', importer, re.M)
    if len(keys) != 3:
        print('FAIL: the indexer does not say which file a repaired copy came from, or which it refused or left part way')
        return 1
    # The driver calls the retirement itself, as -updateOnMainThread: does.
    remote_members = [m.replace('private func retireIndex(', 'func retireIndex(') for m in remote_members]
    remote_functions = [f.replace('private final class RemoteDicomDatabaseSentFiles', 'final class RemoteDicomDatabaseSentFiles') for f in remote_functions]

    with tempfile.TemporaryDirectory(prefix='horos-remote-add-') as directory:
        work = Path(directory)
        (work / 'Support.h').write_text(SUPPORT_H)
        (work / 'Support.m').write_text(SUPPORT_M)
        (work / 'stage.swift').write_text(STAGE.replace('@IMPORT_MEMBERS@', '\n\n'.join(import_members))
                                          .replace('@PARSED_FILES@', parsed_files)
                                          .replace('@SOURCE_KEY@', '\n'.join(keys))
                                          .replace('@ANSWER@', answer.group(0)).replace('@SAVE@', save).replace('@FETCH@', fetch).replace('@VOXELS@', voxels).replace('@UPLOAD@', upload).replace('@TELL@', tell)
                                          .replace('@INDEXER_MEMBERS@', '\n\n'.join(indexer_members))
                                          .replace('@REMOTE_MEMBERS@', '\n\n'.join(remote_members))
                                          .replace('@WAITING_PROPERTY@', waiting_property.group(0))
                                          .replace('@IMAGES_PROPERTY@', images_property.group(0))
                                          .replace('@NAMES_PROPERTY@', names_property.group(0))
                                          .replace('@REPLACED_PROPERTY@', replaced_property.group(0))
                                          .replace('@REMOTE_FUNCTIONS@', '\n\n'.join(remote_functions)))
        (work / 'main.swift').write_text(DRIVER)
        subprocess.run(['xcrun', 'clang', '-c', '-fobjc-arc', '-I', str(work), str(work / 'Support.m'), '-o', str(work / 'Support.o')],
                       check=True, timeout=120)
        subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', '-swift-version', '5', '-import-objc-header', str(work / 'Support.h'),
                        *isix_modules.module_flags('IsiXDatabase', work / 'internal'),
                        *isix_modules.module_flags('IsiXDICOMNetwork', work / 'internal'),
                        *isix_modules.module_flags('IsiXDICOMFile', work / 'internal'), str(root / 'Horos/Sources/ImportedFileNames.swift'),
                        str(root / 'Horos/Sources/HeaderImagePair.swift'), str(work / 'stage.swift'), *isix_modules.log_text_sources(), str(work / 'main.swift'),
                        str(work / 'Support.o'), '-o', str(work / 'check')],
                       check=True, timeout=200)
        data = work / 'data'
        data.mkdir()
        run = subprocess.run([str(work / 'check'), str(data)], capture_output=True, text=True, timeout=60)
        if run.returncode or run.stdout.strip() != 'ok':
            print((run.stderr[-1500:] + '\n' + run.stdout).strip() or 'FAIL: the check ended with %d' % run.returncode)
            return 1
    print('remote database: addFiles reaches the upload once, as SENDG or SENDD, through the main database, one file per '
          'multi-frame object, also across a new index; what waits in the incoming folder asks for a pass; a failed upload '
          'waits for the next update, tells the person once and is not sent twice; an archive waits for the server to have its files; a replaced index stays while in use')
    return 0


if __name__ == '__main__':
    sys.exit(main())
