#!/usr/bin/env python3
"""The WADO page of the portal, asked for images of a small database.

- A frame is the one DICOM means by its number, which counts from 1. The page
  took the number as an index, and answered the next frame, or an empty image
  for the last one and for frame 1 of an object without frames.
- What the portal holds of an image is not answered once its study is deleted:
  the page looked in its caches first, and in the database only for the rest.
- With "Only accept WADO request from identified user", an image goes only to
  the token of a session, or to who signed in, and only when the account sees
  its study. Whoever named the study, the series and the image got the file.
  The portal that only answers WADO has no accounts and keeps that rule.
- An image whose file is missing, or cannot be read, is an error and is not
  held: the page answered a gradient of its size with a 200, and a frame of a
  movie was the same gradient. The frame is black now and says so.
- An image whose file is read, but whose frame the codec refused, is the same
  error and the same frame of a movie: it was a black image with a 200. An
  image that is black is answered.
- A study whose archive could not be made whole is an error of the server: the
  page sent whatever zip had left, or a 404.
- A movie that lacks images is made again once the file of one of them is
  there, and not before: it was kept, with its black frames, until the
  application quit.
- The movie of a series was Motion JPEG for every browser but those of iPhone
  and iPad, and some browsers do not play it. Every browser gets one file,
  H.264 in an MPEG-4 container with its content type, with the frames in the
  order of the page that shows them one by one.
- A series with more images than a movie may have loses every other one, and the
  movie went twice as fast as the exam. It lasts as long.
- A WADO movie asked with a size was made again for each request, and thrown
  away for the one that was there. It is made once for each size, no larger than
  the preference for the movies of the pages.
- A request with anonymize=yes got the original file, or the archive of them,
  with a 200. It is refused with the reason, for an object, a series and a
  study; with another value it is answered.
- The frames and the size of a movie of the pages are in the proportions of the
  viewer, and those of a WADO answer have the pixels of the files.

The page is compiled as it is, with its caches and helpers and the making of a
movie, from WebPortalConnection+Data.swift, and the real
WADOImageRendering.swift, WADOImageCache.swift and WebPortalSession.swift, with
the session registry of WebPortal.swift, over a
disposable SQLite store. The DCMPix is a double: its picture has the value of
the frame it was made for, black when the file says "black", and it has none when the
file says "unreadable" or "refused". Every request is a new connection, with a context of
its own, as another visitor's is.
"""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

import harness_defaults  # the harness's preferences stay in its own process
import isix_modules
import process_graph_stand_in

if shutil.which('xcrun') is None:
    print('skipped: needs xcrun (swiftc)', file=sys.stderr)
    sys.exit(2)

root = Path(__file__).resolve().parents[1]
sources = root / 'Horos/Sources'


def between(text, start, end):
    at = text.index(start)
    return text[at:text.index(end, at + len(start))]


data = (sources / 'WebPortalConnection+Data.swift').read_text()
connection = (sources / 'WebPortalConnection.swift').read_text()
portal = (sources / 'WebPortal.swift').read_text()
SLICES = {
    'MOVIE_WORKERS': between(data, 'private final class PortalMovieFrames', '// +tmpDirPath'),
    'MOVIE_FRAMES': between(data, '    @objc(getWidth:height:fromImagesArray:)', '    // MARK: HTML\n'),
    'CONSTANTS': between(data, 'private let uniqueInc', '\n') + '\n' + between(data, 'private let GenerateMovieOutFileParamKey', 'private let MAX_Thumb'),
    'PAGE': between(data, '    // MARK: WADO\n', '    // MARK: Weasis\n') + between(data, '    /// [parameters objectForKey:key]\n', '\n}\n'),
    'PERMISSIONS': between(data, '    @objc(federatedUser:mayAccessStudy:)', '    @objc(objectWithXID:)'),
    'SESSIONS': between(portal, '    private func expired(', '    // MARK: Notifications'),
    'HELPERS': data[data.index('// MARK: - The Objective-C semantics'):data.index('private func objcPixelBuffer(')]
               + between(data, '/// NSMakeSize(wh)', '/// C conversions from')
               + between((root / 'Modules/IsiXDatabase/Sources/ExportRules.swift').read_text(), 'public struct MovieTiming', '// The rules of')
               + between(data, 'private func cInt32(', 'private func cQuotient(').rsplit('\n}\n', 1)[0] + '\n}\n',
    'MOVIE_PAGE': between(data, '    func moviePage() throws', '    // MARK: - The request'),
    'PAGE_ERROR': between(connection, 'enum WebPortalPageError', '// MARK: - Objective-C messaging'),
}

MAIN = r'''
import AppKit
import AVFoundation
import CoreData
import CoreMedia
import CoreVideo
import IsiXHTTPServer
import IsiXPreferences
import Synchronization

// What the page uses of the application.
func N2ManagedObjectContextPerformAndWait(_ context: NSManagedObjectContext?, _ body: () -> Void) { context?.performAndWait(body) }
func _N2LogExceptionImpl(_ exception: NSException, _ stack: Bool, _ function: String) {}
func N2LogStackTraceMessage(_ message: String) {}
struct UncheckedSendableBox<Value>: @unchecked Sendable { let value: Value; init(_ value: Value) { self.value = value } }
enum ActivityThread {
    static func startUnlisted(name: String, _ body: @escaping @Sendable (@Sendable () -> Void) -> Void) { Thread.detachNewThread { body {} } }
}
/// The picture of a frame of a movie, as large as the movie.
private func objcPixelBuffer(from image: NSImage) -> CVPixelBuffer? {
    var made: CVPixelBuffer?
    CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32ARGB, nil, &made)
    guard let made, let drawn = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
    CVPixelBufferLockBaseAddress(made, [])
    defer { CVPixelBufferUnlockBaseAddress(made, []) }
    CGContext(data: CVPixelBufferGetBaseAddress(made), width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(made),
              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue)?.draw(drawn, in: CGRect(x: 0, y: 0, width: 64, height: 64))
    return made
}
extension NSString {
    func xmlEscapedString() -> String { self as String }
    func filenameString() -> String! { self as String }
    func appendingPathExtension(_ x: String) -> String? { (self as String) + "." + x }
}
extension NSImage { func imageByScalingProportionally(toSize size: NSSize) -> NSImage! { self } }
extension FileManager { func confirmDirectory(atPath path: String!) {} }
enum DCMCompressionQuality: Int32 { case lossless, high, medium, low }
final class DCMTransferSyntax: NSObject {
    let name: String! = nil, transferSyntax: String! = nil
    init?(ts: String?) { return nil }
    func isEqual(to other: DCMTransferSyntax?) -> Bool { false }
    static func jpeg2000LosslessTransferSyntax() -> DCMTransferSyntax? { nil }
    static func jpeg2000LossyTransferSyntax() -> DCMTransferSyntax? { nil }
    static func jpegBaselineTransferSyntax() -> DCMTransferSyntax? { nil }
    static func jpegLossless14TransferSyntax() -> DCMTransferSyntax? { nil }
    static func jpeglsLosslessTransferSyntax() -> DCMTransferSyntax? { nil }
    static func jpeglsLossyTransferSyntax() -> DCMTransferSyntax? { nil }
    static func explicitVRLittleEndianTransferSyntax() -> DCMTransferSyntax? { nil }
}
enum ArchiveImport { static func file(_ path: String?, inSyntax: String?, quality: Int32) -> Data? { nil } }
final class BrowserController: NSObject {
    @objc(replaceNotAdmitted:) static func replaceNotAdmitted(_ name: NSMutableString) {
        name.replaceOccurrences(of: ".", with: "", range: NSRange(location: 0, length: name.length))
    }
}
struct ProtectedZipArchiver {
    static let refuses = Mutex(false)
    func archiveFlat(files: [String], to archive: String, password: String?) -> Result<Void, any Error> {
        // As the module's: a file that is not there refuses the archive.
        guard files.allSatisfy({ FileManager.default.fileExists(atPath: $0) }) else { return .failure(CocoaError(.fileReadNoSuchFile)) }
        FileManager.default.createFile(atPath: archive, contents: Data("archive of \(files.count)".utf8))
        return Self.refuses.withLock { $0 } ? .failure(CocoaError(.fileWriteUnknown)) : .success(())
    }
}
enum WebPortalEncryptedArchive { static let refusal = "encrypted" }
struct WebPortalArchiveFormat {
    let pathExtension = "zip", mimeType = "application/zip"
    static func format(forRequestedPath: String?, parameters: [String: Any]?, clientIsMacOS: Bool) -> Self { Self() }
    func contentDisposition(forStudyName name: String?) -> String { "attachment" }
}
/// The window kept for an image: tests/test-delivered-image.py checks how it is shown.
enum SelectionMovieExport {
    static func keptWindow(of image: DicomImage) -> (width: Float, storedLevel: Float)? {
        image.series?.windowWidth.map { ($0.floatValue, image.series?.windowLevel?.floatValue ?? 0) }
    }
    static func applyKeptWindow(_ pix: DCMPix, of image: DicomImage) {}
}
/// One value for each frame, in every pixel.
public final class DCMPix: NSObject {
    static let made = Mutex<[Int]>([])
    let savedWW: Float = 300, savedWL: Float = 50, frame: Int
    let pwidth = 8, pheight = 8, notAbleToLoadImage: Bool, missingPixelsReason: String!, isBlack: Bool
    init?(path: String?, _ pos: Int, _ tot: Int, _ ptr: UnsafeMutablePointer<Float>?, _ frame: Int, _ series: Int, isBonjour: Bool, imageObj: NSManagedObject?) {
        guard let path, let file = FileManager.default.contents(atPath: path) else { return nil }
        notAbleToLoadImage = file == Data("unreadable".utf8)
        missingPixelsReason = file == Data("refused".utf8) ? "Frame \(frame + 1) carries no pixels" : nil
        isBlack = notAbleToLoadImage || missingPixelsReason != nil || file == Data("black".utf8)
        self.frame = frame
        Self.made.withLock { $0.append(frame) }
    }
    init(data: UnsafeMutablePointer<Float>, _ size: Int, _ width: Int, _ height: Int, _ a: Float, _ b: Float, _ c: Float, _ d: Float, _ e: Float) {
        fatalError("a picture made up for an image that could not be read")
    }
    func calibratedWindowLevel(forStoredLevel level: Float) -> Float { level }
    func cineRate() -> Float { 0 }
    func changeWLWW(_ level: Float, _ width: Float) {}
    /// How many times a pixel is as high as wide: tests/test-delivered-image.py checks what is made of it.
    static let ratio = Mutex(1)
    var pixelRatio: Double { Double(Self.ratio.withLock { $0 }) }
    static func deliveredSize(_ size: NSSize, pixelRatio: Double) -> NSSize { NSSize(width: size.width, height: size.height * pixelRatio) }
    func deliveredImage() -> NSImage? { picture(rows: 8 * Self.ratio.withLock { $0 }) }
    func image() -> NSImage! { picture(rows: 8) }
    private func picture(rows: Int) -> NSImage {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: rows, bitsPerSample: 8, samplesPerPixel: 1, hasAlpha: false,
                                   isPlanar: false, colorSpaceName: .deviceWhite, bytesPerRow: 8, bitsPerPixel: 8)!
        memset(rep.bitmapData!, isBlack ? 0 : Int32(10 + frame * 50), 8 * rows)
        let image = NSImage()
        image.addRepresentation(rep)
        return image
    }
}

// The database: studies of one series, with an image for each frame.
@objc(DicomStudy) public final class DicomStudy: NSManagedObject {
    @NSManaged var name: String?, studyInstanceUID: String?, patientUID: String?, series: Set<DicomSeries>
}
@objc(DicomSeries) public final class DicomSeries: NSManagedObject {
    @NSManaged var id: NSNumber?, seriesDICOMUID: String?, seriesInstanceUID: String?, windowWidth: NSNumber?, windowLevel: NSNumber?, study: DicomStudy?, images: Set<DicomImage>
    /// By the frame, which the page of the frames goes by where the numbers of the instances go another way.
    func sortedImages() -> [Any]! { images.sorted { ($0.frameID?.intValue ?? 0, $0.instanceNumber.intValue) < ($1.frameID?.intValue ?? 0, $1.instanceNumber.intValue) } }
}
@objc(DicomImage) public final class DicomImage: NSManagedObject {
    @NSManaged var compressedSopInstanceUID: Data?, frameID: NSNumber!, instanceNumber: NSNumber!, path: String?, series: DicomSeries?
    static func sopInstanceUIDEncode(_ uid: String) -> Data? { Data(uid.utf8) }
    func sopInstanceUID() -> String! { compressedSopInstanceUID.map { String(decoding: $0, as: UTF8.self) } }
    @objc func completePath() -> String! { path }
    func completePathResolved() -> String! { path }
    @objc func width() -> NSNumber! { 8 }
    @objc func height() -> NSNumber! { 8 }
}
let DicomDatabaseImageEntityName = "Image"
func attribute(_ name: String, _ type: NSAttributeType) -> NSAttributeDescription {
    let made = NSAttributeDescription(); (made.name, made.attributeType, made.isOptional) = (name, type, true); return made
}
func relation(_ parent: NSEntityDescription, _ children: String, _ child: NSEntityDescription, _ up: String) {
    let down = NSRelationshipDescription(), back = NSRelationshipDescription()
    (down.name, down.destinationEntity, down.inverseRelationship, down.deleteRule) = (children, child, back, .cascadeDeleteRule)
    (back.name, back.destinationEntity, back.inverseRelationship, back.maxCount) = (up, parent, down, 1)
    parent.properties.append(down)
    child.properties.append(back)
}
let entities = ["Study", "Series", "Image"].map { name in
    let made = NSEntityDescription(); (made.name, made.managedObjectClassName) = (name, "Dicom" + name); return made
}
entities[0].properties = ["name", "studyInstanceUID", "patientUID"].map { attribute($0, .stringAttributeType) }
entities[1].properties = [attribute("id", .integer32AttributeType), attribute("seriesDICOMUID", .stringAttributeType),
                          attribute("seriesInstanceUID", .stringAttributeType),
                          attribute("windowWidth", .floatAttributeType), attribute("windowLevel", .floatAttributeType)]
entities[2].properties = [attribute("compressedSopInstanceUID", .binaryDataAttributeType), attribute("path", .stringAttributeType),
                          attribute("frameID", .integer32AttributeType), attribute("instanceNumber", .integer32AttributeType)]
relation(entities[0], "series", entities[1], "study")
relation(entities[1], "images", entities[2], "series")
let model = NSManagedObjectModel()
model.entities = entities
let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
let folder = URL(fileURLWithPath: CommandLine.arguments[1])
_ = try! coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: folder.appendingPathComponent("Database.sql"), options: nil)

final class DicomDatabase: NSObject {
    let managedObjectContext: NSManagedObjectContext!
    override init() {
        managedObjectContext = NSManagedObjectContext(concurrencyType: Thread.isMainThread ? .mainQueueConcurrencyType : .privateQueueConcurrencyType)
        managedObjectContext.persistentStoreCoordinator = coordinator
    }
    func objects(forEntity name: String, predicate: NSPredicate?) -> [Any]? {
        let request = NSFetchRequest<NSFetchRequestResult>(entityName: name)
        request.predicate = predicate
        return try? managedObjectContext.fetch(request)
    }
    func privateQueueIndependentDatabase() -> Any? { DicomDatabase() }
    func objects(withIDs ids: [Any]?) -> [Any]? { ids?.compactMap { object(withID: $0) } }
    func object(withID id: Any?) -> Any? { (id as? NSManagedObjectID).flatMap { try? managedObjectContext.existingObject(with: $0) } }
}
let database = DicomDatabase()
/// A study of one object, with a file and its frames numbered as the acquisition did.
func makeStudy(_ uid: String, object: String, frames: [Int?], patient: String? = nil) {
    let context = database.managedObjectContext!
    func insert(_ name: String) -> NSManagedObject { NSEntityDescription.insertNewObject(forEntityName: name, into: context) }
    let study = insert("Study") as! DicomStudy, series = insert("Series") as! DicomSeries
    (study.name, study.studyInstanceUID, study.patientUID) = ("Doe", uid, patient ?? "patient " + uid)
    (series.seriesDICOMUID, series.study) = (uid + ".1", study)
    let file = folder.appendingPathComponent(object + ".dcm")
    try! Data("file of \(object)".utf8).write(to: file)
    for (frame, number) in frames.enumerated() {
        let image = insert("Image") as! DicomImage
        (image.compressedSopInstanceUID, image.path, image.series) = (Data(object.utf8), file.path, series)
        (image.frameID, image.instanceNumber) = (number == nil ? nil : NSNumber(value: frame), NSNumber(value: number ?? 1))
    }
    try! context.save()
}

/// An account, and the studies given to it by name; the real listings are in
/// test-web-portal-session-lifetime.py.
public final class WebPortalStudy: NSObject {
    let studyInstanceUID: String!, patientUID: String!
    init(_ uid: String, _ patient: String) { (studyInstanceUID, patientUID) = (uid, patient) }
}
@objc(WebPortalUser) public final class WebPortalUser: NSManagedObject {
    @NSManaged var name: String!, studyPredicate: String!, canAccessPatientsOtherStudies: NSNumber!
    var encryptedZIP: NSNumber? { NSNumber(value: name == "encrypted") }
    static let given = ["given": NSSet(object: WebPortalStudy("2", "patient 2"))]
    @objc var studies: NSSet { WebPortalUser.given[name] ?? NSSet() }
    static func existing(_ id: NSManagedObjectID, in context: NSManagedObjectContext) -> WebPortalUser? {
        let request = NSFetchRequest<WebPortalUser>(entityName: "User")
        request.predicate = NSPredicate(format: "SELF == %@", id)
        return try! context.fetch(request).first
    }
    static func lists(_ study: DicomStudy, for user: WebPortalUser?) -> Bool {
        !WebPortalUser.studies(for: user, predicate: NSPredicate(format: "studyInstanceUID == %@", study.studyInstanceUID ?? "")).isEmpty
    }
    static func studies(for user: WebPortalUser!, predicate: NSPredicate!) -> [Any]! {
        let all = DicomDatabase().objects(forEntity: "Study", predicate: nil) as! [DicomStudy]
        let own = all.filter { NSPredicate(format: user.studyPredicate).evaluate(with: $0) }
        let patients = own.map(\.patientUID)
        return (user.canAccessPatientsOtherStudies.boolValue ? all.filter { patients.contains($0.patientUID) } : own).filter { predicate.evaluate(with: $0) }
    }
}
enum FederatedSearch { static func isUnrestrictedPermission(_ predicate: String?) -> Bool { (predicate ?? "").isEmpty } }
extension DicomDatabase { static func predicate(forSmartAlbumFilter filter: String?) -> NSPredicate? { NSPredicate(format: filter ?? "") } }
let userEntity = NSEntityDescription()
(userEntity.name, userEntity.managedObjectClassName) = ("User", "WebPortalUser")
userEntity.properties = [attribute("name", .stringAttributeType), attribute("studyPredicate", .stringAttributeType), attribute("canAccessPatientsOtherStudies", .booleanAttributeType)]
let userModel = NSManagedObjectModel()
userModel.entities = [userEntity]
let accountStore = NSPersistentStoreCoordinator(managedObjectModel: userModel)
_ = try! accountStore.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: folder.appendingPathComponent("WebUsers.sql"), options: nil)
final class WebPortalDatabase: NSObject {
    let managedObjectContext: NSManagedObjectContext!
    override init() {
        managedObjectContext = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        managedObjectContext.persistentStoreCoordinator = accountStore
    }
}
let SessionTokensDictKey = "tokens", SessionChallengeKey = "challenge", SessionLastActivityDateKey = "last"
let SessionUsernameKey = "name", SessionUserIDKey = "id"
final class WebPortalResponse: NSObject {
    var data: Data?, mimeType: String!, status: Int32 = 0
    let mutableHTTPHeaders: NSMutableDictionary! = NSMutableDictionary()
    func setStatusCode(_ code: Int32) { status = code }
    func setDataWith(_ text: String?) { data = text.map { Data($0.utf8) } }
}
final class WebPortal: NSObject {
    let wadoEnabled = true, dicomDatabase: DicomDatabase? = DicomDatabase()
    let cache: NSMutableDictionary? = NSMutableDictionary(), locks: NSMutableDictionary? = NSMutableDictionary()
    let wadoImages = WADOImageCache()
    var isWADOOnly = false, authenticationRequired = true
    var sessions: NSMutableArray! = NSMutableArray()
    private var sessionsByID: [String: WebPortalSession] = [:]
    private var nextSessionSweep = Date.distantPast
    var sessionsArrayLock: NSLock? = NSLock()
    var sessionCreateLock: NSLock? = NSLock()
SESSIONS
    func updateLogEntry(forStudy study: DicomStudy?, withMessage message: String, forUser name: String?, ip: String?) {}
}
PAGE_ERROR
CONSTANTS
MOVIE_WORKERS
final class WebPortalConnection: NSObject {
    let response: WebPortalResponse! = WebPortalResponse()
    let portal: WebPortal?
    let independentDicomDatabase: DicomDatabase? = DicomDatabase()
    let independentWebDatabase: WebPortalDatabase? = WebPortalDatabase()
    var session: WebPortalSession?
    let peerAddress: String? = nil, requestedPath: String? = "/wado"
    var user: WebPortalUser?
    let parameters: NSDictionary!
    init(_ portal: WebPortal, _ parameters: [String: String]) { (self.portal, self.parameters) = (portal, parameters as NSDictionary) }
    class func tmpDirPath() -> String { folder.path }
    func requestIsMacOS() -> Bool { false }
    var isIOS = false
    func requestIsIOS() -> Bool { isIOS }
    func objectWithXID(_ xid: NSString?) -> Any? {
        independentDicomDatabase!.objects(forEntity: "Series", predicate: NSPredicate(format: "study.studyInstanceUID == %@", xid ?? ""))?.first
    }
    func raisingForObjectiveC<Answer>(_ page: () throws -> Answer) -> Answer { try! page() }
    func studyForStudyInstanceUID(_ uid: NSString?, server: NSDictionary?) -> DicomStudy? {
        independentDicomDatabase!.objects(forEntity: "Study", predicate: NSPredicate(format: "studyInstanceUID == %@", uid ?? ""))?.first as? DicomStudy
    }
PERMISSIONS
MOVIE_FRAMES
PAGE
MOVIE_PAGE
}
HELPERS

var failed = false
func check(_ condition: Bool, _ message: String) {
    if !condition { print("FAIL: " + message); failed = true }
}
let portal = WebPortal()
UserDefaults.standard.register(defaults: ["wadoRequestRequireValidToken": false, "WebServerTimeOut": 1800, "webPortalRequiresSecondFactor": false,
                                          "WebServerMinWidthForMovie": 64, "WebServerMaxWidthForMovie": 64, "WebServerMaxWidthForStillImage": 64])
/// What the router sends: the status, and the body of a success.
func ask(_ parameters: [String: String], signedIn: WebPortalUser? = nil, of portal: WebPortal = portal) -> (status: Int32, body: Data) {
    autoreleasepool {
        let connection = WebPortalConnection(portal, parameters.merging(["requestType": "WADO"]) { $1 })
        connection.user = signedIn
        try! connection.wadoPage()
        let body = connection.response.data ?? Data()
        let status = connection.response.status == 0 ? (body.isEmpty ? 404 : 200) : connection.response.status
        return (status, body)
    }
}
func address(_ study: String, _ object: String, _ more: [String: String] = ["contentType": "image/png"]) -> [String: String] {
    ["studyUID": study, "seriesUID": study + ".1", "objectUID": object].merging(more) { $1 }
}
/// The frame a picture is of, by its value; -1 when it is no picture.
func frame(_ answer: (status: Int32, body: Data)) -> Int {
    guard answer.status == 200, let rep = NSBitmapImageRep(data: answer.body), let color = rep.colorAt(x: 4, y: 4) else { return -1 }
    return Int(((color.usingColorSpace(.deviceGray) ?? color).whiteComponent * 255 - 10) / 50 + 0.5)
}

// The acquisition numbered the frames of the first object backwards.
makeStudy("1", object: "1.9", frames: [30, 20, 10])
makeStudy("2", object: "2.9", frames: [nil])
for _ in 0..<2 {
    for (number, index) in [("1", 0), ("2", 1), ("3", 2), ("0", 0), (nil, 0)] as [(String?, Int)] {
        var asked = address("1", "1.9")
        asked["frameNumber"] = number
        let answer = frame(ask(asked))
        check(answer == index, "frame number \(number ?? "none") answers frame \(answer), counted from 0")
    }
    for number in ["4", "99999", "-1"] {
        check(ask(address("1", "1.9", ["contentType": "image/jpeg", "frameNumber": number])).status == 404, "frame number \(number) of 3 is not refused")
    }
}
check(frame(ask(address("2", "2.9", ["contentType": "image/png", "frameNumber": "1"]))) == 0, "frame number 1 of an object without frames is not its image")
check(ask(address("2", "2.9", ["contentType": "image/png", "frameNumber": "2"])).status == 404, "frame number 2 of an object without frames is not refused")
check(ask(address("1", "1.9", ["contentType": "application/dicom", "frameNumber": "4"])).body == Data("file of 1.9".utf8), "a whole object is not its file")
check(ask(address("1", "1.8")).status == 404, "an object the database does not have is answered")

// Asked again, an image is answered from what is held of it, by a visitor whose
// context has it since the first time as well; not once its study is deleted.
let made = DCMPix.made.withLock { $0.count }
check(made == 4, "\(made) images were made for the 4 frames asked for")
let first = WebPortalConnection(portal, address("1", "1.9").merging(["requestType": "WADO"]) { $1 })
try! first.wadoPage()
let keeping = first.independentDicomDatabase!.objects(forEntity: "Image", predicate: nil)!
let file = address("1", "1.9", ["contentType": "application/dicom"])
check(!first.response.data!.isEmpty && ask(file).status == 200, "an image held is not answered again")
check(DCMPix.made.withLock { $0.count } == made, "an image held is made again")
database.managedObjectContext.delete(database.objects(forEntity: "Study", predicate: NSPredicate(format: "studyInstanceUID == '1'"))!.first as! NSManagedObject)
try! database.managedObjectContext.save()
first.response.data = nil
try! first.wadoPage()
check(keeping.count == 4 && first.response.data!.isEmpty, "an image of a deleted study is answered to who asked for it before")
check(ask(address("1", "1.9")).status == 404, "an image of a deleted study is answered")
check(ask(file).status == 404, "a file of a deleted study is answered")
check(frame(ask(address("2", "2.9"))) == 0, "an image of another study is no longer answered")

// An image whose file is not there, is not one or has a frame the codec refuses, and then is.
makeStudy("5", object: "5.9", frames: [1, 2, 3, 4])
let whole = folder.appendingPathComponent("5.9.dcm"), away = folder.appendingPathComponent("away")
try! FileManager.default.moveItem(at: whole, to: away)
for content in [nil, "unreadable", "refused"] {
    if let content { try! Data(content.utf8).write(to: whole) }
    for type in ["image/png", "image/jpeg", "image/png"] {
        let answer = ask(address("5", "5.9", ["contentType": type, "frameNumber": "2"]))
        check(answer.status == 404 && answer.body.isEmpty, "\(type) of a file that is \(content ?? "missing") answers \(answer.status) and \(answer.body.count) bytes")
    }
}
try! FileManager.default.removeItem(at: whole)
try! FileManager.default.moveItem(at: away, to: whole)
check(frame(ask(address("5", "5.9", ["contentType": "image/png", "frameNumber": "2"]))) == 1, "an image whose file is back is not answered")
try! FileManager.default.moveItem(at: whole, to: away)
check(frame(ask(address("5", "5.9", ["contentType": "image/png", "frameNumber": "2"]))) == 1, "an image held is not answered while its file is away")
try! FileManager.default.moveItem(at: away, to: whole)

// An image that is black.
makeStudy("6", object: "6.9", frames: [1])
try! Data("black".utf8).write(to: folder.appendingPathComponent("6.9.dcm"))
let dark = ask(address("6", "6.9"))
check(dark.status == 200 && NSBitmapImageRep(data: dark.body)?.colorAt(x: 4, y: 4)?.usingColorSpace(.deviceGray)?.whiteComponent == 0, "an image that is black is answered \(dark.status)")

// The frames of a movie: the second has no file, the third is unreadable, the codec refuses the fourth.
let clips = (DicomDatabase().objects(forEntity: "Image", predicate: NSPredicate(format: "series.study.studyInstanceUID == '5'")) as! [DicomImage])
    .sorted { $0.instanceNumber.intValue < $1.instanceNumber.intValue }
clips[1].path = folder.appendingPathComponent("nowhere.dcm").path
clips[2].path = folder.appendingPathComponent("bad.dcm").path
clips[3].path = folder.appendingPathComponent("refused.dcm").path
try! Data("unreadable".utf8).write(to: folder.appendingPathComponent("bad.dcm"))
try! Data("refused".utf8).write(to: folder.appendingPathComponent("refused.dcm"))
try! clips[0].managedObjectContext!.save()
private let staging = PortalMovieFrames(under: folder.path)!
let side = 160
WebPortalConnection(portal, [:]).movieDCMPixLoad(["location": 0, "length": 4, "width": side, "height": side, "frames": staging, "DicomImageArray": clips.map(\.objectID)])
/// The greys of a frame, from black to white, below the number written on it.
func greys(_ index: Int) -> [Int] {
    guard let rep = NSBitmapImageRep(data: (try? Data(contentsOf: URL(fileURLWithPath: staging.directory + String(format: "/%6.6d.tiff", index)))) ?? Data()) else { return [] }
    return (24..<max(rep.pixelsHigh, 24)).flatMap { y in (0..<rep.pixelsWide).map { x in
        Int((rep.colorAt(x: x, y: y)!.usingColorSpace(.deviceGray)!.whiteComponent * 255).rounded())
    } }
}
for index in 1...3 {
    let shown = greys(index)
    let black = shown.filter { $0 == 0 }.count, white = shown.filter { $0 > 200 }.count
    check(shown.count == side * (side - 24) && black > shown.count * 3 / 4 && white > 20, "frame \(index) of the movie, which cannot be read, is not black with a sentence: \(black) black and \(white) white of \(shown.count)")
}
check(NSBitmapImageRep(data: (try? Data(contentsOf: URL(fileURLWithPath: staging.directory + "/000000.tiff"))) ?? Data())?.colorAt(x: 7, y: 7) != nil, "the frame that can be read is not in the movie")

// Pixels twice as high as wide: the frames, and the size, of a movie of the pages and of a WADO answer.
makeStudy("8", object: "8.9", frames: [1, 2])
DCMPix.ratio.withLock { $0 = 2 }
for square in [true, false] {
    let staged = PortalMovieFrames(under: folder.path)!
    WebPortalConnection(portal, [:]).movieDCMPixLoad(["location": 0, "length": 1, "width": 8, "height": 16, "frames": staged, "squarePixels": square, "DicomImageArray": clips.map(\.objectID)])
    let frame = NSBitmapImageRep(data: (try? Data(contentsOf: URL(fileURLWithPath: staged.directory + "/000000.tiff"))) ?? Data())
    check(frame?.pixelsWide == 8 && frame?.pixelsHigh == (square ? 16 : 8), "a frame \(square ? "of a movie of the pages" : "of a WADO movie") has \(frame?.pixelsHigh ?? 0) rows")
    let connection = WebPortalConnection(portal, square ? ["xid": "8"] : address("8", "8.9", ["contentType": "video/mpeg", "requestType": "WADO"]))
    try! square ? connection.moviePage() : connection.wadoPage()
    let file = folder.appendingPathComponent("proportions.mp4"), done = DispatchSemaphore(value: 0), size = Mutex(CGSize.zero)
    try! (connection.response.data ?? Data()).write(to: file)
    let asset = AVURLAsset(url: file)
    Task.detached {
        defer { done.signal() }
        guard let track = try? await asset.loadTracks(withMediaType: .video).first, let natural = try? await track.load(.naturalSize) else { return }
        size.withLock { $0 = natural }
    }
    done.wait()
    let shown = size.withLock { $0 }
    check(shown.width > 0 && shown.height == shown.width * (square ? 2 : 1), "\(square ? "a movie of the pages" : "a WADO movie") is \(shown.width) × \(shown.height)")
}
DCMPix.ratio.withLock { $0 = 1 }

// The movie of the series, asked for again: made once, and once more for each file that comes. The first image is read
// once more, for the proportions.
func movie() -> (data: Data?, read: Int) {
    let before = DCMPix.made.withLock { $0.count }
    let connection = WebPortalConnection(portal, ["xid": "5"])
    let series = connection.independentDicomDatabase!.objects(forEntity: "Series", predicate: NSPredicate(format: "study.studyInstanceUID == '5'"))!.first as! DicomSeries
    let data = try! connection.movieData(for: series, fileURL: "/movie.mov")
    return (data, DCMPix.made.withLock { $0.count } - before)
}
var latest = movie()
check(!(latest.data ?? Data()).isEmpty && latest.read == 4, "there is no movie of a series that lacks images: \(latest.data?.count ?? 0) bytes, \(latest.read) images read")
for missing in ["nowhere", "bad", "refused"] {
    let again = movie()
    check(again.data == latest.data && again.read == 0, "a movie is made again with the same images missing")
    try! Data("back".utf8).write(to: folder.appendingPathComponent(missing + ".dcm"))
    let filled = movie()
    check(!(filled.data ?? Data()).isEmpty && filled.data != latest.data && filled.read == 5, "the movie is not made again when the image \(missing) is back: \(filled.read) images read")
    latest = filled
}
try! Data("other".utf8).write(to: folder.appendingPathComponent("bad.dcm"))
check(movie().read == 0, "a movie that lacks no image is made again")

// The movie a browser gets, and the one an iPhone gets, of a series numbered backwards.
makeStudy("7", object: "7.9", frames: [40, 30, 20, 10])
func moviePage(iOS: Bool, wado: Bool) -> (body: Data, type: String?) {
    let connection = WebPortalConnection(portal, wado ? address("7", "7.9", ["contentType": "video/mpeg", "requestType": "WADO"]) : ["xid": "7"])
    connection.isIOS = iOS
    try! wado ? connection.wadoPage() : connection.moviePage()
    return (connection.response.data ?? Data(), connection.response.mimeType)
}
for wado in [false, true] {
    let name = wado ? "the movie of a WADO request" : "the movie of a series"
    let browser = moviePage(iOS: false, wado: wado), read = DCMPix.made.withLock { $0.count }
    let phone = moviePage(iOS: true, wado: wado)
    check(!browser.body.isEmpty && browser.body == phone.body && DCMPix.made.withLock { $0.count } == read, "\(name) is made once for each kind of browser")
    check(browser.type == "video/mp4" && phone.type == "video/mp4", "\(name) is sent as \(browser.type ?? "nothing")")
    check(String(decoding: browser.body.dropFirst(4).prefix(4), as: UTF8.self) == "ftyp" && browser.body.dropFirst(8).prefix(4) != Data("qt  ".utf8), "\(name) is not in an MPEG-4 container")
    let file = folder.appendingPathComponent("answered.mp4")
    try! browser.body.write(to: file)
    let asset = AVURLAsset(url: file), done = DispatchSemaphore(value: 0)
    let seen = Mutex<(codec: FourCharCode, greys: [Int])>((0, []))
    Task.detached {
        defer { done.signal() }
        guard let track = try? await asset.loadTracks(withMediaType: .video).first, let format = try? await track.load(.formatDescriptions).first,
              let reader = try? AVAssetReader(asset: asset) else { return }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(output)
        reader.startReading()
        var greys = [Int]()
        while let sample = output.copyNextSampleBuffer() {
            guard let picture = CMSampleBufferGetImageBuffer(sample) else { continue }
            CVPixelBufferLockBaseAddress(picture, .readOnly)
            // At the left edge, where the number written on the frame does not reach.
            let row = CVPixelBufferGetBaseAddress(picture)! + CVPixelBufferGetHeight(picture) / 2 * CVPixelBufferGetBytesPerRow(picture)
            greys.append(Int(row.load(fromByteOffset: 2 * 4, as: UInt8.self)))
            CVPixelBufferUnlockBaseAddress(picture, .readOnly)
        }
        seen.withLock { $0 = (CMFormatDescriptionGetMediaSubType(format), greys) }
    }
    done.wait()
    let (codec, greys) = seen.withLock { $0 }
    check(codec == kCMVideoCodecType_H264, "\(name) is not H.264")
    check(greys.count == 4, "\(name) has \(greys.count) frames of 4")
    check(zip(greys, greys.dropFirst()).allSatisfy { $0 + 20 < $1 }, "\(name) is not in the order of the page of the frames: \(greys)")
}

// A series with more images than a movie may have: one in two, each shown for twice as long.
/// The width, the height, the seconds and the frames of a movie.
func measured(_ body: Data) -> [Double] {
    let file = folder.appendingPathComponent("measured.mp4"), done = DispatchSemaphore(value: 0), seen = Mutex<[Double]>([])
    try! body.write(to: file)
    let asset = AVURLAsset(url: file)
    Task.detached {
        defer { done.signal() }
        guard let track = try? await asset.loadTracks(withMediaType: .video).first, let size = try? await track.load(.naturalSize),
              let range = try? await track.load(.timeRange), let reader = try? AVAssetReader(asset: asset) else { return }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        reader.add(output)
        reader.startReading()
        var frames = 0
        while let sample = output.copyNextSampleBuffer() { frames += CMSampleBufferGetNumSamples(sample) }
        seen.withLock { $0 = [size.width, size.height, range.duration.seconds, Double(frames)] }
    }
    done.wait()
    return seen.withLock { $0 }
}
UserDefaults.standard.register(defaults: ["quicktimeExportRateValue": 10, "MaxNumberOfFramesForWebPortalMovies": 6])
for (study, images, frames) in [("9", 12, 6.0), ("10", 5, 5.0)] {
    makeStudy(study, object: study + ".9", frames: Array(1...images))
    for wado in [false, true] {
        let connection = WebPortalConnection(portal, wado ? address(study, study + ".9", ["contentType": "video/mpeg", "requestType": "WADO"]) : ["xid": study])
        try! wado ? connection.wadoPage() : connection.moviePage()
        let shown = measured(connection.response.data ?? Data())
        check(shown.count == 4 && abs(shown[2] - Double(images) / 10) < 0.001 && shown[3] == frames, "a movie of \(images) images at 10 per second is \(shown)")
    }
}

// The size a WADO movie is asked with: made once for each, and no larger than the pages show a movie.
var sized: [String: Data] = [:]
for (rows, columns, width, height, isNew) in [("64", "64", 64.0, 64.0, true), ("64", "64", 64, 64, false), ("32", "64", 64, 32, true),
                                              ("4096", "4096", 64, 64, false), ("2048", "4096", 64, 32, false)] {
    let before = DCMPix.made.withLock { $0.count }
    let body = ask(address("10", "10.9", ["contentType": "video/mpeg", "rows": rows, "columns": columns])).body
    let shown = measured(body), key = "\(width) × \(height)", read = DCMPix.made.withLock { $0.count } - before
    check(shown.prefix(2) == [width, height], "a movie asked with \(rows) rows and \(columns) columns is \(shown)")
    check(read == (isNew ? 5 : 0), "\(read) images are read for a movie of \(rows) × \(columns)\(isNew ? "" : ", which is there")")
    check(isNew || body == sized[key], "the movie of \(rows) × \(columns) is not the one that is there")
    sized[key] = body
}

// Images for identified users only.
makeStudy("3", object: "3.9", frames: [nil])
makeStudy("4", object: "4.9", frames: [nil], patient: "patient 3")
let accounts = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
accounts.persistentStoreCoordinator = accountStore
func signIn(_ name: String, sees filter: String, others: Bool = false) -> WebPortalSession {
    let account = NSEntityDescription.insertNewObject(forEntityName: "User", into: accounts) as! WebPortalUser
    (account.name, account.studyPredicate, account.canAccessPatientsOtherStudies) = (name, filter, NSNumber(value: others))
    try! accounts.save()
    let session = portal.newSession()!
    session.setObject(account.objectID, forKey: SessionUserIDKey)
    session.setObject(name, forKey: SessionUsernameKey)
    return session
}
/// The status for the file of a study, for its picture and for its archive.
func statuses(_ study: String, _ token: String?, signedIn: WebPortalUser? = nil, of portal: WebPortal = portal) -> [Int32] {
    var requests = [address(study, study + ".9", ["contentType": "application/dicom"]), address(study, study + ".9"), ["studyUID": study]]
    for index in requests.indices { requests[index]["token"] = token }
    return requests.map { ask($0, signedIn: signedIn, of: portal).status }
}
check(statuses("2", nil) == [200, 200, 200] && statuses("2", "x") == [200, 200, 200], "with the option off a request needs no token")
ProtectedZipArchiver.refuses.withLock { $0 = true }
let refused = ask(["studyUID": "2"])
check(refused.status == 500 && refused.body.isEmpty, "an archive that was not made whole is answered: \(refused)")
ProtectedZipArchiver.refuses.withLock { $0 = false }
check(ask(["studyUID": "2"]).body == Data("archive of 1".utf8), "the archive is not the one made")
// A study with an image whose file is gone, or which has no path, has no archive with the others alone.
makeStudy("partial", object: "partial.9", frames: [1, 2])
let partial = database.objects(forEntity: "Image", predicate: NSPredicate(format: "series.study.studyInstanceUID == 'partial'")) as! [DicomImage]
let kept = partial[0].path
for path in [folder.appendingPathComponent("gone.dcm").path, nil] {
    partial[0].path = path
    try! database.managedObjectContext.save()
    let answer = ask(["studyUID": "partial"])
    check(answer.status == 500 && answer.body.isEmpty, "the archive of a study without the file \(path ?? "nil") is answered: \(answer)")
}
partial[0].path = kept
try! database.managedObjectContext.save()
check(ask(["studyUID": "partial"]).body == Data("archive of 2".utf8), "the archive of a study with all its files is not answered")
database.managedObjectContext.delete(partial[0].series!.study!)
try! database.managedObjectContext.save()
for (name, plain) in [("an object", address("2", "2.9", ["contentType": "application/dicom"])), ("a series", ["studyUID": "2", "seriesUID": "2.1"]),
                      ("a study", ["studyUID": "2"])] {
    let whole = ask(plain)
    for value in ["no", ""] {
        let answer = ask(plain.merging(["anonymize": value]) { $1 })
        check(whole.status == 200 && answer == whole, "\(name) asked with anonymize=\(value) is answered \(answer.status)")
    }
    for value in ["yes", "YES"] {
        let answer = ask(plain.merging(["anonymize": value]) { $1 })
        check(answer.status == 501 && String(decoding: answer.body, as: UTF8.self).contains("does not anonymize"), "\(name) asked with anonymize=\(value) is answered \(answer.status), \(answer.body.count) bytes")
    }
}
UserDefaults.standard.set(true, forKey: "wadoRequestRequireValidToken")
let all = signIn("all", sees: ""), own = signIn("own", sees: "studyInstanceUID == '3'"), given = signIn("given", sees: "NO == YES")
let others = signIn("others", sees: "studyInstanceUID == '3'", others: true)
for token in [nil, "", "x", portal.newSession()!.wadoToken] {
    check(statuses("2", token) == [401, 401, 401], "the study, the series and the image are enough: \(statuses("2", token))")
}
for (name, session, seen) in [("all", all, "234"), ("own", own, "3"), ("given", given, "2"), ("others", others, "34")] {
    for study in ["2", "3", "4"] {
        let expected: Int32 = seen.contains(study) ? 200 : 403
        for token in [session.wadoToken, session.createToken()] {
            check(statuses(study, token) == [expected, expected, expected], "the account \(name) gets \(statuses(study, token)) for the study \(study)")
        }
    }
}
let account = WebPortalUser.existing(own.object(forKey: SessionUserIDKey) as! NSManagedObjectID, in: accounts)!
check(statuses("3", nil, signedIn: account) == [200, 200, 200] && statuses("2", nil, signedIn: account) == [403, 403, 403], "who signed in is not identified")
let encrypted = signIn("encrypted", sees: "studyInstanceUID == '3'")
let protected = WebPortalUser.existing(encrypted.object(forKey: SessionUserIDKey) as! NSManagedObjectID, in: accounts)!
check(statuses("3", nil, signedIn: protected) == [200, 200, 403] && ask(["studyUID": "3"], signedIn: protected).body == Data("encrypted".utf8),
      "an account whose archives are encrypted is not told why it gets none: \(statuses("3", nil, signedIn: protected))")
check(statuses("3", encrypted.wadoToken) == [200, 200, 200], "the application no longer opens the studies of an account whose archives are encrypted")

// The session ends, and then the account.
let link = own.createToken()!
own.setObject(Date(timeIntervalSinceNow: -3600), forKey: SessionLastActivityDateKey)
check(statuses("3", own.wadoToken) == [401, 401, 401] && statuses("3", link) == [401, 401, 401], "an address works after its session")
accounts.delete(WebPortalUser.existing(all.object(forKey: SessionUserIDKey) as! NSManagedObjectID, in: accounts)!)
try! accounts.save()
check(statuses("3", all.wadoToken) == [401, 401, 401], "an address works after its account is deleted")

// A portal without sign-in, and the one that answers WADO only.
portal.authenticationRequired = false
check(statuses("3", portal.newSession()!.wadoToken) == [200, 200, 200] && statuses("3", nil) == [401, 401, 401], "a portal without sign-in does not go by its tokens")
let only = WebPortal()
only.isWADOOnly = true
check(statuses("3", nil, of: only) == [200, 200, 401], "the portal that only answers WADO changed: \(statuses("3", nil, of: only))")
UserDefaults.standard.removeObject(forKey: "wadoRequestRequireValidToken")
exit(failed ? 1 : 0)
'''
for marker, text in SLICES.items():
    MAIN = MAIN.replace(f'\n{marker}\n', f'\n{text}\n', 1)

with tempfile.TemporaryDirectory(prefix='portal-wado-page-') as tmp:
    work = Path(tmp)
    (work / 'store').mkdir()
    (work / 'bridging.h').write_text('#import <Foundation/Foundation.h>\n#import "HorosObjCException.h"\n')
    subprocess.run(['xcrun', 'clang', '-c', '-fno-objc-arc', '-I', str(sources), str(sources / 'HorosObjCException.m'),
                    '-o', str(work / 'HorosObjCException.o')], check=True)
    (work / 'main.swift').write_text(harness_defaults.SWIFT + MAIN)
    flags = process_graph_stand_in.swift_flags(work / 'modules') + isix_modules.module_flags('IsiXHTTPServer', work / 'modules')
    build = subprocess.run(['xcrun', 'swiftc', '-module-name', 'Horos', '-import-objc-header', str(work / 'bridging.h'),
                            '-Xcc', '-I' + str(sources), str(work / 'main.swift'), str(sources / 'WADOImageRendering.swift'), str(sources / 'WADOImageCache.swift'),
                            str(sources / 'WebPortalSession.swift'), str(sources / 'WebPortalIdentifier.swift'),
                            str(sources / 'HorosObjCException+Guards.swift'), str(sources / 'OwnColorSpaceBitmap.swift'),
                            str(sources / 'MissingPixelsReason.swift'), str(sources / 'FileRevision.swift'), str(sources / 'PortalMovieGap.swift'), *flags,
                            str(work / 'HorosObjCException.o'), '-o', str(work / 'page')], capture_output=True, text=True)
    if build.returncode:
        print('\n'.join(line for line in build.stderr.splitlines() if 'error:' in line) or build.stderr[-4000:])
        print('FAIL: the page does not compile')
        sys.exit(1)
    run = subprocess.run([str(work / 'page'), str(work / 'store')], capture_output=True, text=True, timeout=120)
print(run.stdout.strip())
if run.returncode:
    print(run.stderr[-2000:])
    sys.exit(1)
print('PASS: WADO answers the frame its number means, no image of a deleted study or without its pixels, and an account only its own; a movie is made again when an image it lacks is there, and is the same H.264 file for every browser, in the order of the frames, as long as the exam and of the size asked for')
