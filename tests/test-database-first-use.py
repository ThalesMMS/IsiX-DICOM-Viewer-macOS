#!/usr/bin/env python3
"""First-use eligibility must never redirect configured or existing databases.

A `Horos Data` folder is Horos's database, not an installation of this
application: by itself it no longer skips first use, which then says the Horos
database was left alone and how to import its studies. One this installation
adopted still counts as its own. Choosing a Horos database asks first, and each
answer does what it says: import its studies without opening it, open it and
adopt it, or nothing.

An installation that still opens a Horos database is recommended, before the
database opens, to move to one of its own. Moving stops opening it, points the
location at the folder holding it and imports its studies; keeping it can stop
the question for that folder, except when opening it would upgrade its model.

A folder that takes no files is refused with the reason before anything of the
location is stored, and the question stays on screen; the alerts are answered
by the test.
"""
from pathlib import Path
import plistlib,subprocess,sys,tempfile
import xml.etree.ElementTree as ET
root=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(root/'tests'))
import isix_modules  # noqa: E402
import process_graph_stand_in  # noqa: E402

# In every language, the explanation of a Horos database left alone names the
# import of Horos and OsiriX databases by the path of its menu in that
# language's main menu, and no longer the import of DATABASE.noindex as files.
LEFT_ALONE=('A Horos database was found at %@. It was not opened or changed: IsiX DICOM Viewer keeps a database of its own.\n\n'
 'To bring its studies over, choose File > Import > Import Studies from Horos or OsiriX… once this step is done. '
 'The import takes the studies the Horos database lists, with their albums, comments, states and locks, leaves out the files of '
 'studies deleted in Horos, and asks whether to copy the files or only link to them.')
literal=LEFT_ALONE.replace('\n','\\n')
if 'NSLocalizedString("%s", comment: "First use, Horos database left alone")'%literal not in (root/'Horos/Sources/DatabaseFirstUse.swift').read_text():
 sys.exit('FAIL: DatabaseFirstUse.swift does not show the explanation of a Horos database left alone')
menus=sorted((root/'Horos/Resources').glob('*.lproj/MainMenu.xib'))
assert len(menus)==12,len(menus)
for menu in menus:
 tree=ET.parse(menu).getroot();parents={child:parent for parent in tree.iter() for child in parent}
 node=next(item for item in tree.iter('menuItem') if any(a.get('selector')=='importStudiesFromEarlierApplication:' for a in item.iter('action')))
 path=[]
 while node is not None:
  if node.tag=='menuItem':path.insert(0,node.get('title'))
  node=parents.get(node)
 strings=menu.parent/'Localizable.strings'
 text=plistlib.loads(subprocess.check_output(['plutil','-convert','binary1','-o','-',str(strings)])).get(LEFT_ALONE)
 if text is None:sys.exit(f'FAIL: {menu.parent.name} has no explanation of a Horos database left alone')
 at=0
 for title in path:
  found=text.find(title,at)
  if found<0:sys.exit(f'FAIL: {menu.parent.name}: the explanation does not name {" > ".join(path)}')
  at=found+len(title)
 if 'DATABASE.noindex' in text or text.count('%@')!=1 or text.count('\n')!=2:
  sys.exit(f'FAIL: {menu.parent.name}: the explanation still names DATABASE.noindex or lost its place holder or paragraphs')
main=r'''
import AppKit
import IsiXPreferences

// The portal is outside what this test compiles.
enum WebPortal { @MainActor static func adoptOpenedDatabase() {} }
// The application's browser, which the choice hands an import to, through
// the graph of the database window; there is none in this test.
final class BrowserController: NSObject {}
// The import of a Horos image folder, which reads the database beside it.
@MainActor final class LegacyStudiesImport {
 static let shared = LegacyStudiesImport()
 func importImagesFolder(_ folder: String, into browser: BrowserController) {}
}
@MainActor final class BrowserWindowGraph { let browser = BrowserController() }
extension ProcessGraph { @MainActor var browserWindow: BrowserWindowGraph? { nil } }
let name="horos-first-use-test-\(UUID().uuidString)"
let defaults=UserDefaults(suiteName:name)!
defer {defaults.removePersistentDomain(forName:name)}
let documents=URL(fileURLWithPath:CommandLine.arguments[1])
assert(DatabaseFirstUse.needsChoice(defaults:defaults,documents:documents))
for key in ["DATABASELOCATION","DEFAULT_DATABASELOCATION","DATABASELOCATIONURL","DEFAULT_DATABASELOCATIONURL"] {
 defaults.setVolatileDomain([key:0],forName:UserDefaults.argumentDomain)
 assert(!DatabaseFirstUse.needsChoice(defaults:defaults,documents:documents))
}
defaults.setVolatileDomain([:],forName:UserDefaults.argumentDomain)
defaults.set(1,forKey:"DEFAULT_DATABASELOCATION")
assert(!DatabaseFirstUse.needsChoice(defaults:defaults,documents:documents))
defaults.set(0,forKey:"DEFAULT_DATABASELOCATION")
defaults.set(true,forKey:DatabasePreferences.databaseLocationChoiceCompleted.name)
assert(!DatabaseFirstUse.needsChoice(defaults:defaults,documents:documents))
defaults.set(false,forKey:DatabasePreferences.databaseLocationChoiceCompleted.name)
for name in ["IsiX Data","IsiX DICOM Viewer Data","Isis DICOM Viewer Data"] {
 let folder=documents.appendingPathComponent(name)
 try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
 assert(!DatabaseFirstUse.needsChoice(defaults:defaults,documents:documents),name)
 try FileManager.default.removeItem(at:folder)
 assert(DatabaseFirstUse.needsChoice(defaults:defaults,documents:documents),name)
}
// Horos's database alone is not an installation of this application...
let horos=documents.appendingPathComponent("Horos Data")
try FileManager.default.createDirectory(at:horos,withIntermediateDirectories:true)
assert(DatabaseFirstUse.needsChoice(defaults:defaults,documents:documents),"Horos Data alone")
// ...unless this installation adopted it.
DatabaseLocation.adoptHorosDirectory(horos.path,defaults:defaults)
assert(!DatabaseFirstUse.needsChoice(defaults:defaults,documents:documents),"adopted Horos Data")
defaults.removeObject(forKey:DatabaseLocation.adoptedHorosDirectoriesKey)
defaults.set(true,forKey:DatabasePreferences.databaseLocationChoicePending.name)
assert(DatabaseFirstUse.needsChoice(defaults:defaults,documents:documents))
defaults.set(false,forKey:DatabasePreferences.databaseLocationChoicePending.name)

// Where first use finds a Horos database: where Horos's preferences put it, or
// in Documents.
let elsewhere=documents.deletingLastPathComponent().appendingPathComponent("Studies")
try FileManager.default.createDirectory(at:elsewhere.appendingPathComponent("Horos Data"),withIntermediateDirectories:true)
let own=documents.deletingLastPathComponent().appendingPathComponent("Own")
try FileManager.default.createDirectory(at:own.appendingPathComponent("IsiX Data"),withIntermediateDirectories:true)
let horosPrefs:[String:Any]=["DEFAULT_DATABASELOCATION":1,"DEFAULT_DATABASELOCATIONURL":elsewhere.path]
assert(DatabaseFirstUse.horosDatabase(horosPreferences:horosPrefs,documents:documents)==elsewhere.appendingPathComponent("Horos Data").path)
assert(DatabaseFirstUse.horosDatabase(horosPreferences:nil,documents:documents)==horos.path)
assert(DatabaseFirstUse.horosDatabase(horosPreferences:["DEFAULT_DATABASELOCATION":0],documents:documents)==horos.path)
assert(DatabaseFirstUse.horosDatabase(horosPreferences:["DEFAULT_DATABASELOCATION":1,"DEFAULT_DATABASELOCATIONURL":own.path],documents:documents)==horos.path)
// Beside a database of this application, and named directly.
try FileManager.default.createDirectory(at:elsewhere.appendingPathComponent("IsiX Data"),withIntermediateDirectories:true)
assert(DatabaseFirstUse.horosDatabase(horosPreferences:horosPrefs,documents:documents)==elsewhere.appendingPathComponent("Horos Data").path)
assert(DatabaseFirstUse.horosDatabase(horosPreferences:["DEFAULT_DATABASELOCATION":1,"DEFAULT_DATABASELOCATIONURL":elsewhere.appendingPathComponent("Horos Data/Database.sql").path],documents:documents)==elsewhere.appendingPathComponent("Horos Data").path)
let empty=documents.deletingLastPathComponent().appendingPathComponent("Empty Documents")
assert(DatabaseFirstUse.horosDatabase(horosPreferences:nil,documents:empty)==nil)
// The explanation says it was left alone and how to import, only when there is one.
let plain=DatabaseFirstUse.explanation(documents:documents,horosDatabase:nil)
let told=DatabaseFirstUse.explanation(documents:documents,horosDatabase:horos.path)
assert(!plain.contains("Horos") && plain.contains(documents.path))
assert(told.hasPrefix(plain) && told.contains(horos.path) && told.contains("not opened or changed") && told.contains("File > Import > Import Studies from Horos or OsiriX…"))
// Not by importing its image folder as files, which brings back the studies deleted in Horos.
assert(!told.contains("Import Files") && !told.contains("DATABASE.noindex") && told.contains("leaves out the files of studies deleted in Horos"))

// Each answer to the question about a Horos database does what it says.
MainActor.assumeIsolated {
var imported:[String]=[]
assert(!ForeignDatabaseChoice.apply(.importStudies,horosDirectory:horos.path,defaults:defaults,startImport:{imported.append($0)}))
assert(imported==[horos.appendingPathComponent("DATABASE.noindex").path])
assert(DatabaseLocation.adoptedHorosDirectories(defaults).isEmpty,"importing adopts nothing")
assert(!ForeignDatabaseChoice.apply(.cancel,horosDirectory:horos.path,defaults:defaults,startImport:{imported.append($0)}))
assert(imported.count==1 && DatabaseLocation.adoptedHorosDirectories(defaults).isEmpty,"cancelling does nothing")
assert(ForeignDatabaseChoice.apply(.open,horosDirectory:horos.path,defaults:defaults,startImport:{imported.append($0)}))
assert(imported.count==1 && DatabaseLocation.isAdopted(horos.path,in:DatabaseLocation.adoptedHorosDirectories(defaults)),"opening adopts it")
assert(DatabaseLocation.horosDataDirectory(forChosenPath:documents.path,adopted:DatabaseLocation.adoptedHorosDirectories(defaults))==nil,"an adopted one is not asked about again")
}

// Horos as distributed comes before Horos built from source, whose preferences
// are read next.
let distributed=documents.deletingLastPathComponent().appendingPathComponent("Distributed")
try FileManager.default.createDirectory(at:distributed.appendingPathComponent("Horos Data"),withIntermediateDirectories:true)
let distributedPrefs:[String:Any]=["DEFAULT_DATABASELOCATION":1,"DEFAULT_DATABASELOCATIONURL":distributed.path]
assert(DatabaseFirstUse.horosDatabase(horosPreferenceDomains:[distributedPrefs,horosPrefs],documents:documents)==distributed.appendingPathComponent("Horos Data").path)
assert(DatabaseFirstUse.horosDatabase(horosPreferenceDomains:[nil,horosPrefs],documents:documents)==elsewhere.appendingPathComponent("Horos Data").path)
assert(DatabaseFirstUse.horosDatabase(horosPreferenceDomains:[["DEFAULT_DATABASELOCATION":0],nil],documents:documents)==horos.path)
assert(PreferencesContinuity.horosIdentifiers==["com.horosproject.horos","org.horosproject.horos"])

// Which start is about to open a Horos database.
let start="horos-first-use-start-\(UUID().uuidString)"
let launch=UserDefaults(suiteName:start)!
defer {launch.removePersistentDomain(forName:start)}
assert(DatabaseFirstUse.horosDatabaseToOpen(defaults:launch,documents:documents)==nil,"Documents with a Horos database not adopted opens IsiX Data")
DatabaseLocation.adoptHorosDirectory(horos.path,defaults:launch)
assert(DatabaseFirstUse.horosDatabaseToOpen(defaults:launch,documents:documents)==horos.path,"adopted, in Documents")
launch.setVolatileDomain(["DEFAULT_DATABASELOCATIONURL":documents.path],forName:UserDefaults.argumentDomain)
assert(DatabaseFirstUse.horosDatabaseToOpen(defaults:launch,documents:documents)==nil,"a location on the command line is opened as given")
launch.setVolatileDomain([:],forName:UserDefaults.argumentDomain)
launch.removeObject(forKey:DatabaseLocation.adoptedHorosDirectoriesKey)
launch.set(1,forKey:"DEFAULT_DATABASELOCATION")
launch.set(elsewhere.appendingPathComponent("Horos Data").path,forKey:"DEFAULT_DATABASELOCATIONURL")
assert(DatabaseFirstUse.horosDatabaseToOpen(defaults:launch,documents:documents)==elsewhere.appendingPathComponent("Horos Data").path,"a location naming it")
launch.set(own.path,forKey:"DEFAULT_DATABASELOCATIONURL")
assert(DatabaseFirstUse.horosDatabaseToOpen(defaults:launch,documents:documents)==nil,"own database")
launch.set(0,forKey:"DEFAULT_DATABASELOCATION")
launch.removeObject(forKey:"DEFAULT_DATABASELOCATIONURL")

// Opening upgrades it when its model is another one.
assert(!DatabaseFirstUse.openingUpgrades(horosDirectory:horos.path,currentVersion:"2.6"),"no DB_VERSION")
try "2.5".write(to:horos.appendingPathComponent("DB_VERSION"),atomically:true,encoding:.utf8)
assert(DatabaseFirstUse.openingUpgrades(horosDirectory:horos.path,currentVersion:"2.6"))
try "2.6\n".write(to:horos.appendingPathComponent("DB_VERSION"),atomically:true,encoding:.utf8)
assert(!DatabaseFirstUse.openingUpgrades(horosDirectory:horos.path,currentVersion:"2.6"))

// Each answer does what it says.
var moved:[String]=[]
DatabaseLocation.adoptHorosDirectory(horos.path,defaults:launch)
DatabaseFirstUse.applyHorosDatabaseAnswer(.init(move:false,doNotAskAgain:true),horosDirectory:horos.path,upgrade:true,defaults:launch,startImport:{moved.append($0)})
assert(!DatabaseFirstUse.keepsWithoutAsking(horosDirectory:horos.path,defaults:launch),"an upgrade is always asked about")
DatabaseFirstUse.applyHorosDatabaseAnswer(.init(move:false,doNotAskAgain:false),horosDirectory:horos.path,upgrade:false,defaults:launch,startImport:{moved.append($0)})
assert(!DatabaseFirstUse.keepsWithoutAsking(horosDirectory:horos.path,defaults:launch))
DatabaseFirstUse.applyHorosDatabaseAnswer(.init(move:false,doNotAskAgain:true),horosDirectory:horos.path,upgrade:false,defaults:launch,startImport:{moved.append($0)})
assert(DatabaseFirstUse.keepsWithoutAsking(horosDirectory:horos.path,defaults:launch),"kept without asking")
assert(moved.isEmpty && DatabaseFirstUse.horosDatabaseToOpen(defaults:launch,documents:documents)==horos.path,"keeping opens it")
DatabaseFirstUse.applyHorosDatabaseAnswer(.init(move:true,doNotAskAgain:false),horosDirectory:horos.path,upgrade:false,defaults:launch,startImport:{moved.append($0)})
assert(moved==[horos.appendingPathComponent("DATABASE.noindex").path],"moving imports its studies")
assert(DatabaseLocation.adoptedHorosDirectories(launch).isEmpty,"moving stops opening it")
assert(launch.integer(forKey:"DEFAULT_DATABASELOCATION")==1 && launch.string(forKey:"DEFAULT_DATABASELOCATIONURL")==documents.path)
assert(DatabaseFirstUse.horosDatabaseToOpen(defaults:launch,documents:documents)==nil)
assert(DatabaseLocation.baseDirectory(forPath:documents.path,horosDataAdopted:{_ in false})==documents.appendingPathComponent("IsiX Data").path,"the database beside it")
// A folder that takes no files: refused with the reason, asked again, nothing stored.
MainActor.assumeIsolated {
 _=NSApplication.shared // an alert needs it
 var answers:[NSApplication.ModalResponse]=[],shown:[String]=[]
 let answer:@convention(block)(NSAlert)->NSApplication.ModalResponse={ alert in
  shown.append(alert.messageText+" "+alert.informativeText)
  return answers.isEmpty ? .alertThirdButtonReturn : answers.removeFirst()
 }
 method_setImplementation(class_getInstanceMethod(NSAlert.self,#selector(NSAlert.runModal))!,imp_implementationWithBlock(answer))
 let closed=documents.deletingLastPathComponent().appendingPathComponent("Closed").resolvingSymlinksInPath()
 try! FileManager.default.createDirectory(at:closed,withIntermediateDirectories:true,attributes:[.posixPermissions:0o500])
 defer {try? FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:closed.path)}
 let fresh="horos-first-use-refused-\(UUID().uuidString)",none=UserDefaults(suiteName:fresh)!
 defer {none.removePersistentDomain(forName:fresh)}
 // Use Documents, the refusal, then Quit at the question that is back.
 answers=[.alertFirstButtonReturn,.alertFirstButtonReturn,.alertThirdButtonReturn]
 assert(!DatabaseFirstUse.chooseLocation(defaults:none,documents:closed))
 assert(shown.count==3 && shown[0]==shown[2] && shown[1].contains(closed.path) && shown[1].contains("cannot be kept"),"\(shown)")
 assert((none.persistentDomain(forName:fresh) ?? [:]).isEmpty,"nothing stored")
 assert(try! FileManager.default.contentsOfDirectory(atPath:closed.path).isEmpty)
 try! FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:closed.path)
 answers=[.alertFirstButtonReturn];shown=[]
 assert(DatabaseFirstUse.chooseLocation(defaults:none,documents:closed) && shown.count==1)
 assert(none.string(forKey:"DEFAULT_DATABASELOCATIONURL")==closed.path && none.bool(forKey:DatabasePreferences.databaseLocationChoiceCompleted.name))
 assert(try! FileManager.default.contentsOfDirectory(atPath:closed.path).isEmpty,"the database is made as it opens")
}
print("PASS: fresh install prompts, also beside a Horos database it explains and leaves alone; configured, explicit, existing and adopted locations preserved; each answer about a Horos database does what it says; an installation on a Horos database is asked, and moving or keeping does what it says; a folder that takes no files is refused and nothing is stored")
'''
with tempfile.TemporaryDirectory(prefix='horos-first-use-') as tmp:
 p=Path(tmp);(p/'main.swift').write_text(main)
 sources=['CloudFileAccess.swift','DatabaseLocation.swift','PreferencesContinuity.swift','ForeignDatabaseChoice.swift','DatabaseFirstUse.swift','MainActorCallbacks.swift']
 subprocess.run(['xcrun','--sdk','macosx','swiftc',*process_graph_stand_in.swift_flags(p/'isix'),*isix_modules.module_flags('IsiXStorage',p/'isix'),'-Xlinker','-force_load','-Xlinker',str(p/'isix'/'libIsiXStorage.a'),*[str(root/'Horos/Sources'/s) for s in sources],str(p/'main.swift'),'-o',str(p/'test')],check=True,timeout=300)
 subprocess.run([str(p/'test'),str(p/'Documents')],check=True,timeout=120)
