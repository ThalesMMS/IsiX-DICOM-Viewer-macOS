#!/usr/bin/env python3
"""Run the actual remote-index receiver with controlled transport failures.

The request goes through `HorosDatabaseTransport`, and only a
request the command classification calls idempotent is sent again — after the
partial index has been discarded. Both are modelled here: the fake transport
hands the receiver partial bytes and then fails, exactly as a connection reset
would, and the real retry-with-reset has to produce whole bytes.

RemoteDicomDatabase is Swift: the same methods are then taken from
RemoteDicomDatabase.swift and compiled with swiftc into a Swift stand-in of the
class, against the same Objective-C stand-ins, the same fake transport (behind
a Swift shim with the real DatabaseTransport signature) and the same checks.

A second program runs the updates of the timer, compiled from the same files with
the rules of IsiXDatabase, against a server played here, which gives the date and
the bytes of an index and notes each command:
- while nothing changes there, an update asks for the date alone, and only one in
  so many brings the index, for a server whose date changes with imports alone;
- each save of the server's index has the next update bring it, and so does a
  change made there during a download, or by another client before a value set
  from here gave this one a later date;
- an index that open viewers had dropped is brought by the next update;
- a refused request is left to a whole update, which authenticates again;
- the second update without an answer says since when there is none, and one
  that only asked for the date takes that away;
- the temporary folder emptied under the database, as another copy of the
  application did while opening, is made again by the next update, which shows
  the index; where it cannot be made the update fails like one without an answer.
  The raise of the file manager went past the update and ended the application.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import isix_modules
import objc_exception_guards
root=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(root/'tests'))
from sources import is_swift,source_text  # noqa: E402
source=source_text('RemoteDicomDatabase')
swift=is_swift('RemoteDicomDatabase')
def method(signature):
    start=source.index(signature);opening=source.index('{',start);depth=0
    for end in range(opening,len(source)):
        if source[end]=='{':depth+=1
        elif source[end]=='}':
            depth-=1
            if depth==0:return source[start:end+1]
    raise AssertionError(signature)
constructor=method('@objc(initWithHost:port:update:)' if swift else '-(id)initWithHost:')
assert 'tmpDirectoryPathInTmp' in constructor and 'tmpFilePathInTmp' not in constructor
if swift:
    functions='\n'.join(method(s) for s in (
        'private enum SharedDatabaseClientFailure','private func raisingForObjectiveC<',
        'private func horosSendDatabaseRequest('))
    methods='\n'.join('    '+method(s) for s in (
        '@objc(synchronousRequest:urgent:dataHandlerTarget:selector:context:)','private func sendRequest(',
        '@objc func requestDatabasePasswordOnMainThread()','@objc func prepareAuthentication()','private func authenticate()',
        '@objc func fetchDatabaseIndex()','private func downloadDatabaseIndex()',
        '@objc(_connection:handleData_fetchDatabaseIndex:context:)'))
else:
    methods='\n'.join(method(s) for s in (
        'static NSData *HorosSendDatabaseRequest(',
        '-(NSData*)synchronousRequest:(NSData*)request urgent:(BOOL)urgent',
        '- (void)requestDatabasePasswordOnMainThread', '- (BOOL)prepareAuthentication {', '- (NSString *)fetchDatabaseIndex',
        '-(NSInteger)_connection:(N2Connection*)connection handleData_fetchDatabaseIndex:'))
code=r'''
#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <dispatch/dispatch.h>
typedef int OSStatus;
#define noErr 0
#define N2LogExceptionWithStackTrace(e) ((void)0)
#define CurrentDatabaseVersion @"fixture"
static void HorosResetRemoteDownload(id context) {}
static int mode, attempts, operations;
static BOOL cancelPrompt, promptOnMain;
@interface NSThread (Probe)
@property(copy) NSString *status,*progressDetails;
@property double progress;
- (void)enterOperation;- (void)exitOperation;
@end
@implementation NSThread (Probe)
- (void)setStatus:(id)x {} - (id)status{return nil;}
- (void)setProgressDetails:(id)x {} - (id)progressDetails{return nil;}
- (void)setProgress:(double)x {} - (double)progress{return 0;}
- (void)enterOperation{operations++;}- (void)exitOperation{operations--;}
@end
@interface NSFileManager (Probe)
- (NSString*)tmpFilePathInDir:(NSString*)directory;
@end
@implementation NSFileManager (Probe)
- (NSString*)tmpFilePathInDir:(NSString*)directory {
    NSString *path=[directory stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    [self createFileAtPath:path contents:[NSData data] attributes:nil];return path;
}
@end
@interface N2MutableUInteger:NSObject
@property NSUInteger unsignedIntegerValue;
+ (id)mutableUIntegerWithUInteger:(NSUInteger)n;
@end
@implementation N2MutableUInteger
+ (id)mutableUIntegerWithUInteger:(NSUInteger)n {N2MutableUInteger *x=[self new];x.unsignedIntegerValue=n;return x;}
@end
@interface BrowserController:NSObject
+ (id)currentBrowser;- (NSString*)askPassword;
@end
@implementation BrowserController
+ (id)currentBrowser{return [self new];}
- (NSString*)askPassword {promptOnMain=NSThread.isMainThread;return cancelPrompt?nil:@"fixture";}
@end
// The transport under the real request method: hands the streaming receiver
// its bytes, then either completes or fails the way a reset connection does.
@interface HorosDatabaseTransport:NSObject
+ (NSData*)sendRequest:(NSData*)request toHost:(NSString*)host port:(NSInteger)port
             receiving:(NSInteger (^)(NSData*, NSError**))receiving
             cancelled:(BOOL (^)(void))cancelled error:(NSError**)error;
@end
@implementation HorosDatabaseTransport
+ (NSData*)sendRequest:(NSData*)request toHost:(NSString*)host port:(NSInteger)port
             receiving:(NSInteger (^)(NSData*, NSError**))receiving
             cancelled:(BOOL (^)(void))cancelled error:(NSError**)error {
    attempts++;
    NSData *data=[(mode==1 || (mode==2 && attempts==1)?@"AB":@"ABCD") dataUsingEncoding:NSUTF8StringEncoding];
    if(receiving){NSError *handlerError=nil;receiving(data,&handlerError);}
    if(mode==2 && attempts==1){
        if(error)*error=[NSError errorWithDomain:@"Probe" code:1 userInfo:@{NSLocalizedDescriptionKey:@"connection reset after partial data"}];
        return nil;
    }
    return [NSData data];
}
@end
// Only reads may be sent again; the index fetch is one.
@class N2Connection;   // only a parameter type in the handler signature
@interface HorosSharedDatabaseCommand:NSObject
+ (BOOL)isRetryableRequest:(NSData*)request;
+ (NSString*)actionRequiredForRequest:(NSData*)request;
@end
@implementation HorosSharedDatabaseCommand
+ (BOOL)isRetryableRequest:(NSData*)request{return YES;}
+ (NSString*)actionRequiredForRequest:(NSData*)request{return nil;}
@end
// Authorization framing is covered separately; this transport exercises decoded index bytes.
@interface HorosSharedDatabaseAuthorization:NSObject
+ (BOOL)isPublicCommand:(NSString*)command;
+ (NSData*)authenticatedRequest:(NSData*)request password:(NSString*)password;
@end
@implementation HorosSharedDatabaseAuthorization
+ (BOOL)isPublicCommand:(NSString*)command{return YES;}
+ (NSData*)authenticatedRequest:(NSData*)request password:(NSString*)password{return request;}
@end
@interface RemoteDicomDatabase:NSObject {
    dispatch_semaphore_t _connectionsSemaphoreId;
    BOOL _requiresAuthenticatedRequests;
}
@property BOOL authenticationKnown, requiresAuthenticatedRequests;
@property(copy) NSString *password,*baseDirPath;
@property id host;
@property NSInteger port;
@property(copy) NSString *address;
- (NSString*)fetchDatabaseVersion;- (BOOL)fetchIsPasswordProtected;
- (BOOL)fetchIsRightPassword:(NSString*)password;- (unsigned int)fetchDatabaseIndexSize;
@end
@implementation RemoteDicomDatabase
- (NSString*)fetchDatabaseVersion{return @"fixture";}
- (BOOL)fetchIsPasswordProtected{return YES;}
- (BOOL)fetchIsRightPassword:(NSString*)password{return [password isEqualToString:@"fixture"];}
- (unsigned int)fetchDatabaseIndexSize{return 4;}
- (BOOL)supportsAuthenticatedRequests{return YES;}
ACTUAL_METHODS
@end
int main(int argc,char**argv){@autoreleasepool{
    RemoteDicomDatabase *remote=[RemoteDicomDatabase new];remote.baseDirPath=@(argv[1]);
    __block BOOL done=NO;__block int failed=0;
    [NSThread detachNewThreadWithBlock:^{@autoreleasepool{
        @try {
            NSString *path=[remote fetchDatabaseIndex];
            if(!promptOnMain || ![[NSData dataWithContentsOfFile:path] isEqualToData:[@"ABCD" dataUsingEncoding:NSUTF8StringEncoding]])failed++;
            [NSFileManager.defaultManager removeItemAtPath:path error:NULL];
            mode=1;attempts=0;
            @try {[remote fetchDatabaseIndex];failed++;} @catch(NSException *e) {}
            if([[NSFileManager.defaultManager contentsOfDirectoryAtPath:remote.baseDirPath error:NULL] count]!=0)failed++;
            mode=2;attempts=0;path=[remote fetchDatabaseIndex];
            if(attempts!=2 || ![[NSData dataWithContentsOfFile:path] isEqualToData:[@"ABCD" dataUsingEncoding:NSUTF8StringEncoding]])failed++;
            [NSFileManager.defaultManager removeItemAtPath:path error:NULL];
            remote.password=nil;cancelPrompt=YES;int before=attempts;
            if([remote fetchDatabaseIndex]!=nil || attempts!=before)failed++;
            if(operations!=0)failed++;
        } @catch(NSException *e){NSLog(@"unexpected %@",e);failed++;}
        dispatch_async(dispatch_get_main_queue(),^{done=YES;});
    }}];
    NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:10];
    while(!done && deadline.timeIntervalSinceNow>0)[NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.01]];
    if(!done || failed)return 1;
    puts("ok: main-thread password, cancel, complete index, truncated cleanup and fresh retry bytes");return 0;
}}
'''

# The Swift build: the class under test is a Swift stand-in holding the real
# methods; the Objective-C stand-ins keep their bodies, and what Swift calls of
# them is declared in harness.h under the names the app's Swift sees.
SWIFT_CLASS=r'''
import Foundation

// DatabaseTransport's signature, over the fake transport of the Objective-C build.
public final class DatabaseTransport {
    public typealias Receiver = (Data?, AutoreleasingUnsafeMutablePointer<NSError?>) -> Int
    public static func sendRequest(_ request: Data, toHost host: String, port: Int,
                                   receiving: Receiver?, cancelled: @escaping () -> Bool) throws -> Data {
        let block: ((Data?, NSErrorPointer) -> Int)? = receiving.map { receiving in { data, error in receiving(data, error!) } }
        return try HorosFakeDatabaseTransport.sendRequest(request, toHost: host, port: port, receiving: block, cancelled: cancelled)
    }
}

func horosResetRemoteDownload(_ context: NSMutableDictionary) {}

/// The date of the index, which the second program follows.
final class Updates {
    struct Dates { func downloaded(to path: String, dated date: TimeInterval) {} }
    struct Lock { func withLock(_ body: (Dates) -> Void) { body(Dates()) } }
    let dates = Lock()
}

// The registered source the database reaches the browser through, on the main actor.
struct ProcessGraph: Sendable {
    @MainActor var currentBrowser: BrowserController? { BrowserController.currentBrowser() }
}
struct BrowserDatabaseSource: Sendable {
    static let process = BrowserDatabaseSource()
    let processGraph = ProcessGraph()
}

@objc(RemoteDicomDatabase) public final class RemoteDicomDatabase: NSObject {
    private var _connectionsSemaphoreId: DispatchSemaphore? = nil
    @objc var authenticationKnown = false
    @objc var requiresAuthenticatedRequests = false
    @objc var password: String? = nil
    @objc var baseDirPath: String? = nil
    /// The second program has the application's, over the folders of the disk.
    func newIndexFile() -> String? { FileManager.default.tmpFilePath(inDir: baseDirPath) }
    @objc var host: AnyObject? = nil
    @objc var port: Int = 0
    @objc var address: String? = nil
    var mainDatabase: Any? = nil
    func isMainDatabase() -> Bool { mainDatabase == nil }
    private func requestDatabaseVersion() throws -> String? { return "fixture" }
    private func requestIsPasswordProtected() throws -> Bool { return true }
    private func requestIsRightPassword(_ password: String?) throws -> Bool { return password == "fixture" }
    private func requestDatabaseIndexSize() throws -> UInt32 { return 4 }
    private func requestSupportsAuthentication() throws -> Bool { return true }
    private func requestDatabaseTimestamp() throws -> TimeInterval { return 1 }
    private var _timestamp: TimeInterval = 0
    private let updates = Updates()
METHODS
}
FUNCTIONS
'''.replace('METHODS',methods).replace('FUNCTIONS',functions if swift else '')


def swift_harness(objc):
    start=objc.index('@interface RemoteDicomDatabase:NSObject {')
    end=objc.index('ACTUAL_METHODS\n@end\n')+len('ACTUAL_METHODS\n@end\n')
    objc=objc[:start]+'''@interface RemoteDicomDatabase:NSObject
@property BOOL authenticationKnown, requiresAuthenticatedRequests;
@property(copy) NSString *password,*baseDirPath;
@property id host;
@property NSInteger port;
@property(copy) NSString *address;
- (NSString*)fetchDatabaseIndex;
@end
'''+objc[end:]
    objc=objc.replace('HorosDatabaseTransport','HorosFakeDatabaseTransport')
    for line in ('#define N2LogExceptionWithStackTrace(e) ((void)0)\n','#define CurrentDatabaseVersion @"fixture"\n',
                 'static void HorosResetRemoteDownload(id context) {}\n'):
        assert line in objc,line
        objc=objc.replace(line,'')
    interfaces=[block for block in re.findall(r'@interface [^\n]*\n.*?@end\n',objc,re.S)
                if not block.startswith('@interface RemoteDicomDatabase')]
    for block in interfaces:
        objc=objc.replace(block,'',1)
    header='#import <Foundation/Foundation.h>\n#import "HorosObjCException.h"\n'+'\n'.join(interfaces)+'''
extern NSString *const CurrentDatabaseVersion;
void _N2LogExceptionImpl(NSException* e, BOOL logStack, const char* pf);
void RemoteDicomDatabaseAssertPasswordDialogOnMainThread(id object, SEL selector);
void N2LogStackTraceMessage(NSString *message);
@interface N2Connection : NSObject
- (void)close;
@end
'''
    for old,new in (
            ('@interface HorosSharedDatabaseCommand:NSObject','NS_SWIFT_NAME(SharedDatabaseCommand)\n@interface HorosSharedDatabaseCommand:NSObject'),
            ('+ (BOOL)isRetryableRequest:(NSData*)request;','+ (BOOL)isRetryableRequest:(NSData*)request NS_SWIFT_NAME(isRetryable(_:));'),
            ('+ (NSString*)actionRequiredForRequest:(NSData*)request;','+ (NSString*)actionRequiredForRequest:(NSData*)request NS_SWIFT_NAME(actionRequired(for:));'),
            ('@interface HorosSharedDatabaseAuthorization:NSObject','NS_SWIFT_NAME(SharedDatabaseAuthorization)\n@interface HorosSharedDatabaseAuthorization:NSObject'),
            ('+ (id)mutableUIntegerWithUInteger:(NSUInteger)n;','+ (id)mutableUIntegerWithUInteger:(NSUInteger)n NS_SWIFT_NAME(mutableUInteger(with:));'),
            ('+ (id)currentBrowser;','+ (BrowserController*)currentBrowser;')):
        assert old in header,old
        header=header.replace(old,new)
    objc='#import "harness.h"\n'+objc+'''
NSString *const CurrentDatabaseVersion=@"fixture";
@implementation N2Connection
- (void)close {}
@end
void _N2LogExceptionImpl(NSException* e, BOOL logStack, const char* pf) {}
void N2LogStackTraceMessage(NSString *message) {}
// NSAssert of -requestDatabasePasswordOnMainThread, as RemoteDicomDatabase+CAPI.m has it.
void RemoteDicomDatabaseAssertPasswordDialogOnMainThread(id self, SEL _cmd) {
    NSAssert(NSThread.isMainThread, @"The remote database password dialog requires the main thread.");
}
'''
    return header,objc


UPDATES=r'''
import Foundation
import IsiXDatabase
import IsiXDICOMNetwork
import Synchronization

func check(_ value: Bool, _ what: String, line: Int = #line) {
    if !value { print("FAIL: \(what) (line \(line))"); exit(1) }
}
let CurrentDatabaseVersion = "fixture"
extension Thread {
    var status: String? { get { nil } set {} }
    var progress: Double { get { 0 } set {} }
    var progressDetails: String? { get { nil } set {} }
    func enterOperation() {}
    func exitOperation() {}
}
final class N2MutableUInteger: NSObject {
    var unsignedIntegerValue: UInt = 0
    static func mutableUInteger(with value: UInt) -> N2MutableUInteger { let made = N2MutableUInteger(); made.unsignedIntegerValue = value; return made }
}
final class ThreadsManager { static func `default`() -> ThreadsManager { .init() }; func addThreadAndStart(_ thread: Thread) {} }
enum DatabaseStartupRepairs { static func repairBirthDates(ofDownloadedIndex path: String, model: Any?, current: TimeZone) {} }

/// The other computer: its index, with the date it gives it, and what it was asked.
final class Server {
    var date: TimeInterval = 1, index = "one", asked: [String] = []
    var isOff = false, refuses = false
    /// What somebody does there while the index is on its way.
    var meanwhile: () -> Void = {}
    func save(_ index: String) { (self.index, date) = (index, date + 1) }
}

@objc(RemoteDicomDatabase) public final class RemoteDicomDatabase: NSObject {
    let other = Server(), updates = SharedDatabaseUpdates(), waitingEdits = Mutex(SharedRowEdits())
    let changes = (wait: {}, 0)
    var _timestamp: TimeInterval = 0, _updateLock: NSRecursiveLock? = NSRecursiveLock()
    var authenticationKnown = false, downloadingIndexOfOlderSDK = false
    var baseDirPath: String! = CommandLine.arguments[1] + "/IsiX_user/directory", managedObjectModel: Any?
    func tempDirPath() -> String! { baseDirPath + "/TEMP.noindex" }
    var authentications = 0, viewers = 0, shown = ""

    func record(_ update: SharedServerContact.Update) { _ = updates.contact.withLock { $0.record(update) } }
    func followServer() {}
    private func requestDatabaseVersion() throws -> String? { CurrentDatabaseVersion }
    private func requestDatabaseIndexSize() throws -> UInt32 { UInt32(other.index.utf8.count) }
    private func authenticate() throws -> Bool {
        if other.isOff { throw SharedDatabaseClientFailure.notConnected }
        (authentications, authenticationKnown, other.refuses) = (authentications + 1, true, false)
        return true
    }
    private func sendRequest(_ request: NSData?, urgent: Bool, dataHandlerTarget target: AnyObject? = nil, selector: Selector? = nil,
                             context: UnsafeMutableRawPointer? = nil) throws -> NSData? {
        if other.isOff { return nil }
        other.asked.append(String(decoding: (request! as Data).prefix(5), as: UTF8.self))
        if other.refuses { return NSData() }
        guard target != nil else { return SharedDatabaseReply.modificationTime(other.date) as NSData }
        let index = Data(other.index.utf8) as NSData
        other.meanwhile()
        _ = self._connection(nil, handleData_fetchDatabaseIndex: index, context: Unmanaged<NSMutableArray>.fromOpaque(context!).takeUnretainedValue())
        return NSData()
    }
    @objc func updateOnMainThread(_ path: String?) {
        defer { try? FileManager.default.removeItem(atPath: path!) }
        guard viewers == 0 else { return }
        shown = try! String(contentsOfFile: path!, encoding: .utf8)
        updates.dates.withLock { $0.opened(path) }
    }
    func open() throws { try self.updateIndex() }
METHODS
}
FUNCTIONS

let remote = RemoteDicomDatabase(), server = remote.other
/// What the server is asked by an update of the timer, on a thread as there.
func update(_ ifChanged: Bool = true) -> [String] {
    server.asked = []
    let done = DispatchSemaphore(value: 0)
    Thread { remote.updateThread(ifChanged); done.signal() }.start()
    while done.wait(timeout: .now()) == .timedOut { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.002)) }
    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.002))
    return server.asked
}
let whole = ["VERSI", "VERSI", "DATAB"], dateAlone = ["VERSI"]
let notice = { remote.updates.contact.withLock { $0.notice() } }

try! remote.open()
RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
check(remote.shown == "one" && server.asked == ["VERSI", "DATAB"], "the opening shows \(remote.shown), after \(server.asked)")
for _ in 1..<SharedIndexDates.updatesPerDownload { check(update() == dateAlone, "without a change the server is asked \(server.asked)") }
// A server of before: its date says nothing of a comment.
server.index = "a comment"
check(update() == whole && remote.shown == "a comment", "a change without a date is not here after so many updates: \(server.asked)")

for change in ["an import", "a comment", "a lock", "a deletion", "an album"] {
    server.save(change)
    check(update() == whole && remote.shown == change, "after \(change) the server is asked \(server.asked)")
    check(update() == dateAlone, "the next update asks \(server.asked)")
}

// Another client changes the index, and then a value is set from here, which reads the date again.
server.save("of another client")
remote._timestamp = server.date
check(update() == whole && remote.shown == "of another client", "a change of another client is lost: \(remote.shown)")

server.save("before")
server.meanwhile = { server.save("during the download"); server.meanwhile = {} }
check(update() == whole && remote.shown == "before", "the download shows \(remote.shown)")
check(update() == whole && remote.shown == "during the download", "a change made during a download is lost: \(remote.shown)")

server.save("under a viewer")
remote.viewers = 1
check(update() == whole && remote.shown == "during the download", "an index was replaced under a viewer: \(remote.shown)")
remote.viewers = 0
check(update() == whole && remote.shown == "under a viewer", "the index dropped is not brought again: \(remote.shown)")

check(update(false) == ["VERSI", "DATAB"], "an update that was asked for looks at the date: \(server.asked)")
let edit = SharedRowEdit(instance: Data([1]), frame: 0, row: .image, key: "isKeyImage", value: .number(true))
remote.waitingEdits.withLock { $0.add(edit) }
check(update() == whole, "an edit that waits for an index gets none: \(server.asked)")
_ = remote.waitingEdits.withLock { $0.take() }

let before = remote.authentications
server.refuses = true
check(update() == whole && remote.authentications == before + 1, "a refused request: \(server.asked), \(remote.authentications - before) authentications")

check(notice() == nil, "there is a notice with a server that answers")
server.isOff = true
_ = update()
check(notice() == nil, "one failure is told")
_ = update()
check(notice()?.reason.isEmpty == false, "two failures are not told")
server.isOff = false
check(update() == dateAlone && notice() == nil, "the notice stays: \(server.asked)")

let files = FileManager.default, temporary = CommandLine.arguments[1] + "/IsiX_user"
check(files.fileExists(atPath: remote.tempDirPath()), "the folder of the files on their way is not there")
try! files.removeItem(atPath: temporary)
server.save("after the folder went")
check(update() == whole && remote.shown == "after the folder went", "without its folder the update shows \(remote.shown)")
check(notice() == nil && files.fileExists(atPath: remote.tempDirPath()), "the folder of the files on their way is not made again")
try! files.removeItem(atPath: temporary)
// A file in the place of the folder: it cannot be made.
try! Data().write(to: URL(fileURLWithPath: temporary))
server.save("without a folder")
_ = update()
_ = update()
check(remote.shown == "after the folder went" && notice()?.reason.contains("temporary file") == true, "an update that cannot write says \(notice()?.reason ?? "nothing")")
try! files.removeItem(atPath: temporary)
check(update() == whole && remote.shown == "without a folder" && notice() == nil, "once the folder can be made the update shows \(remote.shown)")
print("ok: the timer brings the index the server changed, asks for the date alone otherwise, and makes its folder again")
'''


def run_updates(folder):
    contact=(root/'Horos/Sources/RemoteDicomDatabase+Contact.swift').read_text()
    kept=contact[contact.index('/// What one update of the index'):contact.index('/// Whether the server of a shared database answers.')]
    current=''
    for name in ('isIndexOfNow','newIndexFile'):
        start=contact.index('    func %s('%name);current+=contact[start:contact.index('\n    }\n',start)+7]
    program=UPDATES.replace('METHODS',current+'\n'.join('    '+method(s) for s in (
        '@objc(updateThread:)','private func updateIndex(','private func hasIndexOfNow()','private func requestDatabaseTimestamp()',
        'private func requestInteger<','private func downloadDatabaseIndex()','@objc(_connection:handleData_fetchDatabaseIndex:context:)')))
    program=program.replace('FUNCTIONS',kept+method('private enum SharedDatabaseClientFailure')+'\n'+method('private func raisingForObjectiveC<'))
    work=folder/'updates';(work/'data').mkdir(parents=True);(work/'main.swift').write_text(program)
    flags=[flag for module in ('IsiXDatabase','IsiXDICOMNetwork','IsiXStorage') for flag in isix_modules.module_flags(module,work/'modules')]
    # The file manager and the guards of the application: what one raises, the other catches.
    (work/'guards.swift').write_text(objc_exception_guards.source(log=False))
    build=subprocess.run(['xcrun','clang','-fno-objc-arc','-fobjc-exceptions','-c',str(root/'Horos/Sources/HorosObjCException.m'),
                          '-o',str(work/'exception.o')],capture_output=True,text=True)
    assert build.returncode==0,build.stdout+build.stderr
    build=subprocess.run(['xcrun','swiftc','-suppress-warnings','-swift-version','5',*flags,
                          '-import-objc-header',str(root/'Horos/Sources/HorosObjCException.h'),str(work/'main.swift'),str(work/'guards.swift'),
                          str(root/'Nitrogen/Sources/NSFileManager+N2.swift'),str(root/'Nitrogen/Sources/N2DirectoryEnumerator.swift'),
                          str(root/'Horos/Sources/StorageFailure.swift'),*isix_modules.log_text_sources(),str(work/'exception.o'),
                          '-o',str(work/'probe')],capture_output=True,text=True)
    assert build.returncode==0,build.stdout+build.stderr
    run=subprocess.run([str(work/'probe'),str(work/'data')],capture_output=True,text=True,timeout=60)
    assert run.returncode==0,run.stdout+run.stderr[-2000:]
    print(run.stdout,end='')


with tempfile.TemporaryDirectory(prefix='horos-remote-index-') as temporary:
    if swift: run_updates(Path(temporary))
    folder=Path(temporary);driver=folder/'main.m';binary=folder/'probe';data=folder/'data';data.mkdir()
    if swift:
        header,objc=swift_harness(code)
        (folder/'harness.h').write_text(header);driver.write_text(objc);(folder/'remote.swift').write_text(SWIFT_CLASS)
        for name in ('HorosObjCException.h','HorosObjCException.m','HorosObjCException+Guards.swift'):
            (folder/name).write_bytes((root/'Horos/Sources'/name).read_bytes())
        steps=[['xcrun','clang','-fno-objc-arc','-fobjc-exceptions','-Wno-objc-method-access','-iquote',str(folder),'-c',str(driver),'-o',str(folder/'main.o')],
               ['xcrun','clang','-fno-objc-arc','-fobjc-exceptions','-iquote',str(folder),'-c',str(folder/'HorosObjCException.m'),'-o',str(folder/'exception.o')],
               ['xcrun','swiftc','-parse-as-library','-suppress-warnings','-module-name','Probe','-import-objc-header',str(folder/'harness.h'),
                str(folder/'remote.swift'),*isix_modules.log_text_sources(),str(folder/'HorosObjCException+Guards.swift'),str(folder/'main.o'),str(folder/'exception.o'),'-framework','Foundation','-o',str(binary)]]
    else:
        driver.write_text(code.replace('ACTUAL_METHODS',methods))
        steps=[['xcrun','clang','-fno-objc-arc','-Wno-objc-method-access','-framework','Foundation',str(driver),'-o',str(binary)]]
    for step in steps:
        build=subprocess.run(step,capture_output=True,text=True)
        assert build.returncode==0,build.stdout+build.stderr
    run=subprocess.run([str(binary),str(data)],capture_output=True,text=True,timeout=20)
    assert run.returncode==0,run.stdout+run.stderr
    print(run.stdout,end='')
