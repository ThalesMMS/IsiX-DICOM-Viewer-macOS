#!/usr/bin/env python3
"""Exercise the production file validator and directory-collision method with real files."""
from pathlib import Path
import hashlib
import sqlite3
import subprocess
import tempfile
import sys

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tools'))
import object_probe  # noqa: E402
sys.path.insert(0, str(root / 'tests'))
import isix_modules  # noqa: E402
from sources import source_text  # noqa: E402

# NSFileManager (N2) is Swift, and -confirmDirectoryAtPath:subDirectory:
# is a private Swift method. The program drives it through the public selector
# that calls it, -confirmDirectoryAtPath:, in a library compiled from the Swift
# with the Swift classes it calls (N2DirectoryEnumerator, HorosStorageFailure -
# the real one, no stub); no Objective-C object is left to link.
helpers = []
code = r'''
#import <CoreData/CoreData.h>
#import "HorosDatabaseFileValidation.h"
@interface NSFileManager(TestDirectory)
-(NSString*)confirmDirectoryAtPath:(NSString*)path;
@end
int main(int argc, const char **argv) { @autoreleasepool {
 NSString *mode = @(argv[1]), *path = @(argv[2]);
 if ([mode isEqual:@"validate"]) return HorosIsDatabaseFile(path) ? 0 : 1;
 if ([mode isEqual:@"directory"]) {
  @try { [NSFileManager.defaultManager confirmDirectoryAtPath:path]; return 0; }
  @catch (NSException *e) { return 1; }
 }
 NSManagedObjectModel *model = [NSManagedObjectModel new];
 NSMutableArray *entities = [NSMutableArray new];
 for (NSString *name in @[@"Study", @"Series", @"Image", @"Album"]) {
  NSEntityDescription *entity = [NSEntityDescription new];
  entity.name = name; entity.managedObjectClassName = @"NSManagedObject";
  NSAttributeDescription *attribute = [NSAttributeDescription new];
  attribute.name = @"fixtureValue"; attribute.attributeType = NSStringAttributeType;
  entity.properties = @[attribute]; [entities addObject:entity];
 }
 model.entities = entities;
 if (argc > 3) model = [[NSManagedObjectModel alloc] initWithContentsOfURL:[NSURL fileURLWithPath:@(argv[3])]];
 if (!model) return 3;
 NSPersistentStoreCoordinator *coordinator = [[NSPersistentStoreCoordinator alloc] initWithManagedObjectModel:model];
 NSError *error = nil;
 NSPersistentStore *store = [coordinator addPersistentStoreWithType:NSSQLiteStoreType configuration:nil
  URL:[NSURL fileURLWithPath:path] options:@{NSSQLitePragmasOption:@{@"journal_mode":@"DELETE"}} error:&error];
 if (!store) { NSLog(@"%@",error); return 2; }
 return [coordinator removePersistentStore:store error:&error] ? 0 : 2;
}}
'''
with tempfile.TemporaryDirectory(prefix='horos-file-safety-') as folder:
    work = Path(folder)
    (work / 'test.m').write_text(code)
    binary = work / 'test'
    bridging = work / 'bridging.h'
    bridging.write_text('#define HOROS_BRIDGING_HEADER 1\n#import <Cocoa/Cocoa.h>\n'
                        '#import "N2DirectoryEnumerator.h"\n#import "NSFileManager+N2.h"\n')
    library = object_probe.swift_dylib([root / 'Nitrogen/Sources/NSFileManager+N2.swift',
                                        root / 'Nitrogen/Sources/N2DirectoryEnumerator.swift',
                                        root / 'Horos/Sources/StorageFailure.swift'],
                                       helpers, work / 'libNSFileManagerN2.dylib', bridging_header=bridging,
                                       include_dirs=(root / 'Nitrogen/Sources', root / 'Horos/Sources'),
                                       frameworks=('Cocoa',),
                                       # IsiXStorage's path alias resolution, reached by selector.
                                       flags=[*isix_modules.module_flags('IsiXStorage', work / 'modules',
                                                                         ['-target', 'arm64-apple-macos15.0']),
                                              '-Xlinker', '-all_load'])
    subprocess.run(['xcrun', 'clang', '-I', str(root / 'Horos/Sources'), str(work / 'test.m'),
                    str(library), '-Wl,-rpath,' + str(work),
                    '-framework', 'Foundation', '-framework', 'CoreData', '-lsqlite3', '-o', str(binary)], check=True)
    def run(mode, path, expected):
        result = subprocess.run([str(binary), mode, str(path)], capture_output=True)
        assert result.returncode == expected, result.stderr.decode()
    def digest(path):
        return hashlib.sha256(path.read_bytes()).hexdigest()
    text = work / 'external.sql'
    text.write_text('CREATE TABLE valuable (id INTEGER);\n')
    external = work / 'external' / 'Horos Data' / 'Database.sql'
    external.parent.mkdir(parents=True)
    with sqlite3.connect(external) as connection:
        connection.execute('create table valuable (id integer)')
        connection.execute('insert into valuable values (42)')
    malformed = work / 'malformed' / 'Horos Data' / 'Database.sql'
    malformed.parent.mkdir(parents=True)
    malformed.write_bytes(b'SQLite format 3\0' + b'not a database' * 40)
    for path in (text, external, malformed):
        before = digest(path)
        run('validate', path, 1)
        run('directory', path, 1)
        run('directory', path / 'Horos Data' / 'nested', 1)
        assert path.is_file() and digest(path) == before, str(path)
    valid = work / 'valid' / 'Horos Data' / 'Database.sql'
    valid.parent.mkdir(parents=True)
    run('create', valid, 0)
    before = digest(valid)
    run('validate', valid, 0)
    assert digest(valid) == before
    renamed = valid.with_name('other.sql')
    renamed.write_bytes(valid.read_bytes())
    run('validate', renamed, 1)
    run('validate', work / 'missing.sql', 1)
    # A copy of a data folder is a database under any name of the folder; what
    # is no index stays refused there, and as it was.
    for name in ('IsiX Data', 'IsiX DICOM Viewer Data', 'Isis DICOM Viewer Data', 'Backup of May'):
        named = work / ('named-' + name) / name / 'Database.sql'
        named.parent.mkdir(parents=True)
        named.write_bytes(valid.read_bytes())
        run('validate', named, 0)
    for number, refused in enumerate((text, external, malformed)):
        other = work / ('other-%d' % number) / 'Some Data' / 'Database.sql'
        other.parent.mkdir(parents=True)
        other.write_bytes(refused.read_bytes())
        before = digest(other)
        run('validate', other, 1)
        assert digest(other) == before and len(list(other.parent.iterdir())) == 1, str(refused)
    # Every way in asks the validator before anything is opened: the drop on the
    # study list goes through the method of the menu, and opens no file itself.
    def method(name, signature):
        source = source_text(name)
        at = source.index('    ' + signature)
        return source[at:source.index('\n    }\n', at)]
    opening = method('DroppedFilesImport', 'func openDatabaseFile(')
    assert 0 < opening.index('guard Self.isDatabaseIndex(path) else {') < opening.index('DicomDatabase(atPath: path)')
    assert 'if HorosIsDatabaseFile(path) { return true }' in method('DroppedFilesImport', 'private static func isDatabaseIndex(')
    assert 'if openDatabaseFile(paths) { return [] }' in method('DroppedFilesImport', 'func addOrOpen(')
    drop = method('MyOutlineView', 'public func terminateDrag(')
    assert 'droppedFiles.openDatabaseFile(paths) == true' in drop, 'a file dropped on the list is not validated'
    assert '"sql"' not in drop and drop.count('DicomDatabase(atPath:') == 1, 'the drop opens a .sql file by itself'
    run('directory', work / 'new' / 'nested', 0)
    assert (work / 'new' / 'nested').is_dir()
    if len(sys.argv) > 1:
        models = sorted(Path(sys.argv[1]).glob('OsiriXDB*.mom'))
        assert models, 'No compiled Horos models found'
        for model in models:
            historical = work / model.stem / 'Horos Data' / 'Database.sql'
            historical.parent.mkdir(parents=True)
            subprocess.run([str(binary), 'create', str(historical), str(model)], check=True)
            before = digest(historical)
            run('validate', historical, 0)
            assert digest(historical) == before
            print('PASS model:', model.name)
    print('PASS: textual SQL, external SQLite, malformed SQLite, missing/renamed files, Core Data metadata, and direct/parent directory collisions')
