#!/usr/bin/env python3
"""Keep what the automatic cleanup deletes the same as before it had a policy.

The rules that decide which studies leave the database moved from
DicomDatabase+Clean.swift to AutoCleanupPolicy, over rows of values, and the
deletions to DatabaseCleanupService. This compiles the previous revision of
the file, as it was, and the current code against the same stand-ins
(tests/autoclean_harness.py) and the real N2ManagedObjectContext, and runs both
over copies of the same SQLite stores, with the same preferences and the same
injected filesystem capacity. For each case it compares what each one did:

- the preview, in order: the rows of each rule and the text of the summary;
- the studies deleted: in the order of the deletions for the space rule, which
  commits one study at a time, and as a set for the date rule, which commits them
  together, and whose order the preview gives;
- the studies and the files left, and the refresh notifications.

The stores are real Core Data stores, with albums as a relationship. They mix
locked studies, albums, comments, missing dates, missing patient UIDs, patients
whose UIDs differ only in case, accents or width, recently added studies, linked
files and files in the data folder, and more eligible studies than
MAXSTUDYDELETE (50). The injected free space grows with every file that goes from
the disk, by less than the rule wants: the rule also stops when deletions return
nothing, which tests/test-autoclean.py checks, and here each of them returns space. The cases go through the date rule, the space rule, and both
in one pass, with each preference that decides.

dontDeleteStudiesIfInAlbum never decided anything: the previous revision read it
in the date rule, but a later filter of that rule and the space rule kept every
study in an album anyway. The policy no longer reads it and always keeps them.
The cases still store it both ways, so that the previous revision runs with each
value and the same studies must stay.

No study was opened before it was added. Since the study list marks a study as not
opened with such a date, the cleanup judges it by the date it was added
(StudyOpening.lastOpened), and the previous revision knew no such mark.

Six differences are on purpose. The previous revision sent the comparison of
patient UIDs to nil, which answered "the same", so a study with no UID, sorted
first, took every study after it for one patient; the policy gives it a group of
its own. And it sorted with compare: but grouped without case, accents or width,
looking only at the next study, so a UID sorted between two spellings split their
patient; the policy sorts with the comparison of the groups, and a patient joined
that way stays while one of its studies lacks a date the rule reads, because that
study would otherwise take the date of the others and go. And it skipped a missing
date unless the first study of the group lacked it, so the order in which the
studies were read decided whether a study with no date went; the policy keeps
every patient with a study that lacks the date, with one spelling too. And its
space rule took the studies with only linked originals while the originals stay,
which frees nothing; the policy leaves them out. And the preference that keeps the
studies with comments kept no study for its report, its ROIs or its key images; the
policy keeps those too, in both rules (and those with a mask or a comment of a series
or an image, which tests/test-autoclean.py checks and no store here has), and the
preview says so, and that a comment brought by the files keeps none: those lines of its
summary are the only text that differs, in every case (WORDING), with the one that
says that the studies open in a viewer are protected: none is open here, and
tests/test-autoclean.py checks those. And one day in any of the three periods, that
of the log entries included, which the interface offers for them alone, stopped the
whole scheduled pass; now only the period of a date condition in use stops the date
rule, and nothing else, and the preview says so of that rule.

The test does not relax any comparison for these. A store is compared with the
previous revision as it was unless it holds what a difference is about: then with
that revision with OWN_GROUP, PATIENT_ORDER, WHOLE_GROUP, KEPT_LINKS, KEPT_WORK or OWN_PERIODS applied to exactly those
lines, and nothing else, so anything more that changed in it still fails. Each
difference must show in those stores, or its exception would be about nothing.
PATIENT_ORDER and WHOLE_GROUP must also only spare studies: every date pass below
the limit of 50 deletes a subset of what the revision before it deleted. At the
limit it need not, because the order decides which 50 go first; the rest wait for
the next pass. KEPT_LINKS must only take the linked studies out of the space rule:
those that were deleted besides them still go, first and in the same order. And
KEPT_WORK must only take out the studies with such work, while the preference is on.
And with OWN_PERIODS a pass that one day no longer stops deletes what it does with
thirty, and a date rule that it still stops lists nothing.

A comparison that cannot fail proves nothing, so each run also builds the policy
with a rule changed and requires the comparison to find it. `--negative-control`
does that for every mutation in MUTATIONS instead of those that undo a difference
on purpose.

`--reference REVISION` compares with another revision than PREVIOUS. The test is
skipped (code 2) when git does not have the revision.
"""
import argparse
import json
from pathlib import Path
import random
import shutil
import subprocess
import sys
import tempfile
import unicodedata

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'tests'))
import autoclean_harness  # noqa: E402
import harness_defaults  # noqa: E402  the harness's preferences stay in its own process
import isix_modules  # noqa: E402

SKIPPED = 2
POLICY = ROOT / 'Modules/IsiXDatabase/Sources/AutoCleanupPolicy.swift'
# The last revision where the rules were in DicomDatabase+Clean.swift.
PREVIOUS = isix_modules.revision_before(ROOT, str(POLICY.relative_to(ROOT)))

# The difference on purpose, in the previous revision: (text, replacement).
OWN_GROUP = (('guard let string = string else { return .orderedSame }', 'guard let string = string else { return .orderedAscending }'),)

PATIENT_ORDER = (
    ('.sortedArray(using: [NSSortDescriptor(key: "patientUID", ascending: true)]) as NSArray',
     '''.sortedArray(options: .stable) { a, b in
                switch ((a as AnyObject).value(forKey: "patientUID") as? NSString, (b as AnyObject).value(forKey: "patientUID") as? NSString) {
                case let (uid?, other?): return uid.compare(other as String, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive])
                case (nil, nil): return .orderedSame
                case (nil, _?): return .orderedAscending
                case (_?, nil): return .orderedDescending
                }
            } as NSArray'''),
    ('let to = i\n', '''let to = i
            func heldBack(lacking keys: [String]) -> Bool {
                let group = (from...to).map { study($0) }
                return group.contains { row in keys.allSatisfy { row.value(forKey: $0) == nil } }
                    && Set(group.map { $0.value(forKey: "patientUID") as? String }).count > 1
            }
'''),
    ('dateProduced = compare(producedDate, studyDate) == .orderedDescending',
     'dateProduced = compare(producedDate, studyDate) == .orderedDescending && !heldBack(lacking: ["date"])'),
    ('dateOpened = compare(openedDate, openedStudyDate) == .orderedDescending',
     'dateOpened = compare(openedDate, openedStudyDate) == .orderedDescending && !heldBack(lacking: ["dateOpened", "dateAdded"])'),
)

# On top of PATIENT_ORDER: a study with no date holds its patient back with one spelling too.
WHOLE_GROUP = (('\n                    && Set(group.map { $0.value(forKey: "patientUID") as? String }).count > 1', ''),)

# The space rule leaves out the studies whose originals are all linked and stay.
KEPT_LINKS = (
    ('            if (study.dateAdded?.timeIntervalSinceNow ?? 0) > -7200 {\n',
     '''            if !UserDefaults.standard.bool(forKey: "AUTOCLEANINGDELETEORIGINAL"),
               !(study.value(forKeyPath: "series.@distinctUnionOfSets.images") as! NSSet).contains(where: { ($0 as! DicomImage).inDatabaseFolder()?.boolValue ?? false }) {
                continue
            }

            if (study.dateAdded?.timeIntervalSinceNow ?? 0) > -7200 {
'''),
)

# The lines of the preview about the preference that keeps the studies with comments, and about the open studies.
WORDING = (
    ('space cleanup excludes the last 2 hours."', 'space cleanup excludes the last 2 hours.\\nStudies open in a viewer are protected."'),
    ('"Studies with comments are protected."', '"Studies with comments, a report, ROIs, saved masks or key images are protected.\\nA comment that came in the DICOM files does not protect its study."'),
    ('"Studies with comments may be deleted."', '"Studies with comments, a report, ROIs, saved masks or key images may be deleted."'),
)

# That preference keeps the studies with a report, ROIs or key images too.
KEPT_WORK = (
    ('    private func dateCleanupCandidates() -> NSArray {\n',
     '''    private func hasUserWork(_ study: NSManagedObject) -> Bool {
        let images = (study.value(forKeyPath: "series.@distinctUnionOfSets.images") as! NSSet).allObjects as! [NSManagedObject]
        return (study.value(forKey: "reportURL") as? String ?? "") != "" || images.contains {
            $0.value(forKey: "storedIsKeyImage") as? Bool ?? false
                || $0.value(forKeyPath: "series.name") as? String == "OsiriX ROI SR" && ($0.value(forKey: "scale") as? Float ?? 1) > 0
        }
    }

    private func dateCleanupCandidates() -> NSArray {
'''),
    ('var str: NSString = ""', 'var str: NSString = hasUserWork(dy) ? "work" : ""'),
    ('if length(study.comment) != 0 ||', 'if hasUserWork(study) || length(study.comment) != 0 ||'),
)

# A period of one day stops the date rule when one of its conditions reads it, and nothing else.
VALID_PERIODS = ('(!defaults.bool(forKey: "AUTOCLEANINGDATEPRODUCED") || defaults.integer(forKey: "AUTOCLEANINGDATEPRODUCEDDAYS") > 1)'
                 ' && (!defaults.bool(forKey: "AUTOCLEANINGDATEOPENED") || defaults.integer(forKey: "AUTOCLEANINGDATEOPENEDDAYS") > 1)')
OWN_PERIODS = (
    ('let validDays = defaults.integer(forKey: "LOGCLEANINGDAYS") > 1 &&\n            defaults.integer(forKey: "AUTOCLEANINGDATEPRODUCEDDAYS") > 1 &&\n'
     '            defaults.integer(forKey: "AUTOCLEANINGDATEOPENEDDAYS") > 1\n',
     f'let validDays = !(dateEnabled && (produced || opened)) || ({VALID_PERIODS})\n'),
    ('"Scheduled cleanup is paused: retention periods must be greater than one day."', '"Date cleanup is paused: its retention periods must be greater than one day."'),
    ('        if UserDefaults.standard.integer(forKey: "LOGCLEANINGDAYS") <= 1 { return }\n', ''),
    ('        if UserDefaults.standard.integer(forKey: "AUTOCLEANINGDATEPRODUCEDDAYS") <= 1 { return }\n', ''),
    ('        if UserDefaults.standard.integer(forKey: "AUTOCLEANINGDATEOPENEDDAYS") <= 1 { return }\n', ''),
    ('if defaults.bool(forKey: "AUTOCLEANINGDATE") && (', f'if {VALID_PERIODS}, defaults.bool(forKey: "AUTOCLEANINGDATE") && ('),
)

# A rule changed in the policy: (name, text, replacement). Each must be found.
# The first ON_PURPOSE undo a difference on purpose, and every run checks those.
ON_PURPOSE = 7
MUTATIONS = (
    ('a study with no UID takes the studies after it', 'guard let patientUID, let other else { return false }',
     'guard let patientUID else { return true }\n        guard let other else { return false }'),
    ('the order is not the comparison of the groups', 'let order = patientOrder(uidA, uidB)', 'let order = (uidA as NSString).compare(uidB)'),
    ('a study with no date goes on the date of the others', 'dates.count == group.count ? dates.max() : nil', 'dates.max()'),
    ('the first study read decides whether a missing date counts', 'dates.count == group.count ? dates.max() : nil',
     'dates.count == group.count || (date(group.first!) != nil && Set(group.map { $0.patientUID }).count == 1) ? dates.max() : nil'),
    ('the space rule takes linked studies whose originals stay', 'if !canFreeSpace(study, preferences: preferences) { continue }', 'if false { continue }'),
    ('the rules take studies with a report, ROIs or key images', '(hasComments || hasUserWork)', 'hasComments'),
    ('one day in any period pauses the date rule', '(!usesDateProduced || producedRetentionDays > 1) && (!usesDateOpened || openedRetentionDays > 1)',
     'logRetentionDays > 1 && producedRetentionDays > 1 && openedRetentionDays > 1'),
    ('the date rule forgets locked studies','if study.isLocked { return false }', 'if false { return false }'),
    ('the space rule forgets locked studies', 'if study.isLocked { continue }', 'if false { continue }'),
    ('MAXSTUDYDELETE is one less', 'maximumStudiesPerRule = 50', 'maximumStudiesPerRule = 49'),
    ('the space rule takes studies added an hour ago', 'spaceRuleGrace: TimeInterval = 7200', 'spaceRuleGrace: TimeInterval = 1800'),
    ('the date rule takes studies added this week', 'dateRuleGrace: TimeInterval = 60 * 60 * 7 * 24', 'dateRuleGrace: TimeInterval = 60 * 60 * 3 * 24'),
    ('the space order is newest first', 'dateA == dateB ? a.position < b.position : dateA < dateB', 'dateA == dateB ? a.position < b.position : dateA > dateB'),
    ('a patient is judged study by study', 'while i < studies.count - 1 && isSamePatient(', 'while false && isSamePatient('),
    ('patients are told apart by accents', '[.caseInsensitive, .diacriticInsensitive, .widthInsensitive]', '[.caseInsensitive, .widthInsensitive]'),
    ('the space rule forgets albums', 'if study.isInAlbum { continue }', 'if false { continue }'),
    ('the date rule forgets albums', '!study.isInAlbum && (study.dateAdded', '(study.dateAdded'),
    ('the comment filter is inverted', 'found ? preferences.commentFilterMode != 1 : preferences.commentFilterMode != 0',
     'found ? preferences.commentFilterMode != 0 : preferences.commentFilterMode != 1'),
)

DRIVER = r'''
static NSAttributeDescription *attr(NSString *name, NSAttributeType type) {
    NSAttributeDescription *a=[NSAttributeDescription new];a.name=name;a.attributeType=type;a.optional=YES;return a;
}
static NSRelationshipDescription *rel(NSString *name, NSEntityDescription *dest, NSUInteger max, NSDeleteRule rule) {
    NSRelationshipDescription *r=[NSRelationshipDescription new];r.name=name;r.destinationEntity=dest;r.minCount=0;r.maxCount=max;r.optional=YES;r.deleteRule=rule;return r;
}
static NSManagedObjectModel *fixtureModel(void) {
    NSManagedObjectModel *model=[NSManagedObjectModel new];
    NSEntityDescription *study=[NSEntityDescription new], *series=[NSEntityDescription new], *image=[NSEntityDescription new], *album=[NSEntityDescription new];
    study.name=@"Study";study.managedObjectClassName=@"DicomStudy";
    series.name=@"Series";series.managedObjectClassName=@"DicomSeries";
    image.name=@"Image";image.managedObjectClassName=@"DicomImage";
    album.name=@"Album";
    NSMutableArray *props=[NSMutableArray array];
    for (NSString *key in @[@"comment",@"comment2",@"comment3",@"comment4",@"name",@"studyName",@"patientID",@"patientUID",@"reportURL"]) [props addObject:attr(key,NSStringAttributeType)];
    for (NSString *key in @[@"date",@"dateAdded",@"dateOpened"]) [props addObject:attr(key,NSDateAttributeType)];
    [props addObject:attr(@"lockedStudy",NSBooleanAttributeType)];
    NSRelationshipDescription *inAlbum=rel(@"albums",album,0,NSNullifyDeleteRule), *studies=rel(@"studies",study,0,NSNullifyDeleteRule);
    inAlbum.inverseRelationship=studies;studies.inverseRelationship=inAlbum;
    NSRelationshipDescription *children=rel(@"series",series,0,NSCascadeDeleteRule), *parent=rel(@"study",study,1,NSNullifyDeleteRule);
    children.inverseRelationship=parent;parent.inverseRelationship=children;
    [props addObject:inAlbum];[props addObject:children];study.properties=props;
    album.properties=@[attr(@"name",NSStringAttributeType),studies];
    NSRelationshipDescription *images=rel(@"images",image,0,NSCascadeDeleteRule), *owner=rel(@"series",series,1,NSNullifyDeleteRule);
    images.inverseRelationship=owner;owner.inverseRelationship=images;
    NSMutableArray *seriesProps=[NSMutableArray arrayWithArray:@[images,parent,attr(@"modality",NSStringAttributeType)]], *imageProps=[NSMutableArray arrayWithArray:@[owner,attr(@"generatedByOsiriX",NSBooleanAttributeType)]];
    for (NSString *key in @[@"comment",@"comment2",@"comment3",@"comment4"]) { [seriesProps addObject:attr(key,NSStringAttributeType)];[imageProps addObject:attr(key,NSStringAttributeType)]; }
    series.properties=[seriesProps arrayByAddingObjectsFromArray:@[attr(@"dateOpened",NSDateAttributeType),attr(@"seriesSOPClassUID",NSStringAttributeType),attr(@"seriesInstanceUID",NSStringAttributeType),attr(@"name",NSStringAttributeType)]];
    image.properties=[imageProps arrayByAddingObjectsFromArray:@[attr(@"scale",NSFloatAttributeType),attr(@"storedIsKeyImage",NSBooleanAttributeType),attr(@"pathString",NSStringAttributeType),attr(@"inDatabaseFolder",NSBooleanAttributeType)]];
    model.entities=@[study,series,image,album];
    return model;
}
static id orNull(id value) { return value ?: NSNull.null; }
static id nilIfNull(id value) { return value==NSNull.null ? nil : value; }
// generate DIRECTORY: the store of the studies described in DIRECTORY/studies.json, one commit per study.
static void generate(NSString *directory) {
    NSArray *studies=[NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:[directory stringByAppendingPathComponent:@"studies.json"]] options:0 error:NULL];
    NSPersistentStoreCoordinator *psc=[[NSPersistentStoreCoordinator alloc] initWithManagedObjectModel:fixtureModel()];
    check([psc addPersistentStoreWithType:NSSQLiteStoreType configuration:nil URL:[NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"index.sqlite"]] options:@{NSSQLitePragmasOption:@{@"journal_mode":@"DELETE"}} error:NULL]!=nil,@"create SQLite");
    NSManagedObjectContext *ctx=[[NSManagedObjectContext alloc] initWithConcurrencyType:NSPrivateQueueConcurrencyType];ctx.persistentStoreCoordinator=psc;
    [ctx performBlockAndWait:^{
        NSManagedObject *album=[NSEntityDescription insertNewObjectForEntityForName:@"Album" inManagedObjectContext:ctx];
        [album setValue:@"fixture" forKey:@"name"];
        NSDate *now=[NSDate date];
        for (NSDictionary *d in studies) {
            NSManagedObject *s=[NSEntityDescription insertNewObjectForEntityForName:@"Study" inManagedObjectContext:ctx];
            for (NSString *key in @[@"comment",@"comment2",@"comment3",@"comment4",@"name",@"studyName",@"patientID",@"patientUID",@"reportURL"])
                [s setPrimitiveValue:nilIfNull(d[key]) forKey:key];
            for (NSString *key in @[@"date",@"dateAdded",@"dateOpened"]) {
                NSNumber *hours=nilIfNull(d[key]);
                [s setPrimitiveValue:hours ? [now dateByAddingTimeInterval:-hours.doubleValue*3600] : nil forKey:key];
            }
            [s setPrimitiveValue:nilIfNull(d[@"lockedStudy"]) forKey:@"lockedStudy"];
            if ([d[@"album"] boolValue]) [[s mutableSetValueForKey:@"albums"] addObject:album];
            NSManagedObject *se=[NSEntityDescription insertNewObjectForEntityForName:@"Series" inManagedObjectContext:ctx];
            NSManagedObject *im=[NSEntityDescription insertNewObjectForEntityForName:@"Image" inManagedObjectContext:ctx];
            [im setPrimitiveValue:d[@"path"] forKey:@"pathString"];[im setPrimitiveValue:d[@"inDatabaseFolder"] forKey:@"inDatabaseFolder"];
            for (NSString *key in @[@"scale",@"storedIsKeyImage"]) [im setPrimitiveValue:nilIfNull(d[key]) forKey:key];
            [[se mutableSetValueForKey:@"images"] addObject:im];[[s mutableSetValueForKey:@"series"] addObject:se];
            if (nilIfNull(d[@"roisPath"])) {
                NSManagedObject *reports=[NSEntityDescription insertNewObjectForEntityForName:@"Series" inManagedObjectContext:ctx];
                NSManagedObject *rois=[NSEntityDescription insertNewObjectForEntityForName:@"Image" inManagedObjectContext:ctx];
                [reports setPrimitiveValue:@"OsiriX ROI SR" forKey:@"name"];[reports setPrimitiveValue:@"1.2.840.10008.5.1.4.1.1.88.11" forKey:@"seriesSOPClassUID"];
                [rois setPrimitiveValue:d[@"roisPath"] forKey:@"pathString"];[rois setPrimitiveValue:d[@"inDatabaseFolder"] forKey:@"inDatabaseFolder"];
                [rois setPrimitiveValue:nilIfNull(d[@"rois"]) forKey:@"scale"];
                [[reports mutableSetValueForKey:@"images"] addObject:rois];[[s mutableSetValueForKey:@"series"] addObject:reports];
            }
            NSError *error=nil;
            check([ctx save:&error],[NSString stringWithFormat:@"commit a study: %@",error]);
        }
    }];
}
static NSArray *filesOnDisk(NSString *directory) {
    NSMutableArray *files=[NSMutableArray array];
    for (NSString *file in [NSFileManager.defaultManager subpathsAtPath:directory])
        if ([file.pathExtension isEqual:@"dcm"]) [files addObject:file];
    return [files sortedArrayUsingSelector:@selector(compare:)];
}
static NSArray *leftStudies(NSManagedObjectContext *reader) {
    NSFetchRequest *request=[NSFetchRequest fetchRequestWithEntityName:@"Study"];
    NSMutableArray *left=[NSMutableArray array];
    for (NSManagedObject *study in [reader executeFetchRequest:request error:NULL]) [left addObject:[study valueForKey:@"studyName"]];
    return [left sortedArrayUsingSelector:@selector(compare:)];
}
// run DIRECTORY CASE: one case of DIRECTORY/cases.json on the store of DIRECTORY; what happened goes to stdout.
static void runCase(NSString *directory, int number) {
    NSDictionary *c=[NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:[directory stringByAppendingPathComponent:@"cases.json"]] options:0 error:NULL][number];
    fixtureDirectory=directory;
    NSString *dataFolder=[directory stringByAppendingPathComponent:@"db"];
    NSPersistentStoreCoordinator *psc=[[NSPersistentStoreCoordinator alloc] initWithManagedObjectModel:fixtureModel()];
    check([psc addPersistentStoreWithType:NSSQLiteStoreType configuration:nil URL:[NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"index.sqlite"]] options:@{NSSQLitePragmasOption:@{@"journal_mode":@"DELETE"}} error:NULL]!=nil,@"open SQLite");
    N2ManagedObjectContext *ctx=[[N2ManagedObjectContext alloc] initWithDatabase:nil concurrencyType:NSConfinementConcurrencyType];ctx.persistentStoreCoordinator=psc;
    DicomDatabase *db=[DicomDatabase new];db.managedObjectContext=ctx;db.dataBaseDirPath=dataFolder;
    NSUserDefaults *defaults=NSUserDefaults.standardUserDefaults;
    NSDictionary *preferences=c[@"preferences"];
    for (NSString *key in preferences) [defaults setObject:preferences[key] forKey:key];
    // The free space: below the request until `enough_after` studies are gone,
    // by less than a megabyte, which is what the files gone from the disk return.
    unsigned long long requested=[c[@"requested"] unsignedLongLongValue];
    int enoughAfter=[c[@"enough_after"] intValue];
    deletedStudies=[NSMutableArray array];
    NSMutableArray *deleted=deletedStudies;
    NSUInteger files=filesOnDisk(directory).count;
    capacityOverride=^NSDictionary *{
        BOOL enough=enoughAfter>=0 && (int)deleted.count>=enoughAfter;
        return @{NSFileSystemSize:@(1000ULL*1024*1024), NSFileSystemFreeSize:@((enough ? requested+500 : requested-1)*1024*1024+(files-filesOnDisk(directory).count)*4096)};
    };
    __block int notifications=0;
    id token=[NSNotificationCenter.defaultCenter addObserverForName:_O2AddToDBAnywayNotification object:db queue:nil usingBlock:^(NSNotification *n){notifications++;}];
    NSDictionary *preview=[db automaticCleanupPreview];
    NSMutableArray *rows=[NSMutableArray array];
    for (NSDictionary *row in preview[@"rows"]) {
        NSDate *date=row[@"date"];
        [rows addObject:@{@"rule":orNull(row[@"rule"]), @"patient":orNull(row[@"patient"]), @"study":orNull(row[@"study"]), @"uid":orNull(row[@"uid"]),
                          @"date":[date isKindOfClass:NSDate.class] ? @(date.timeIntervalSinceReferenceDate) : NSNull.null}];
    }
    if ([c[@"run"] isEqual:@"space"]) [db cleanForFreeSpaceMB:(NSInteger)requested];
    else [db cleanOldStuff];
    NSManagedObjectContext *reader=[[NSManagedObjectContext alloc] initWithConcurrencyType:NSConfinementConcurrencyType];reader.persistentStoreCoordinator=psc;
    NSDictionary *result=@{@"summary":orNull(preview[@"summary"]), @"rows":rows, @"failed":@(preview[@"error"]!=nil), @"deleted":deleted,
                           @"left":leftStudies(reader), @"files":filesOnDisk(directory), @"notifications":@(notifications)};
    [NSNotificationCenter.defaultCenter removeObserver:token];
    NSData *json=[NSJSONSerialization dataWithJSONObject:result options:NSJSONWritingSortedKeys error:NULL];
    printf("RESULT %s\n",[[[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding] UTF8String]);
    fflush(stdout);
}
void harness_main(int argc, char **argv) { @autoreleasepool {
    NSString *directory=[NSString stringWithUTF8String:argv[2]];
    method_exchangeImplementations(class_getInstanceMethod(NSFileManager.class,@selector(attributesOfFileSystemForPath:error:)),class_getInstanceMethod(NSFileManager.class,@selector(fixtureAttributes:error:)));
    if (strcmp(argv[1],"generate")==0) generate(directory);
    else runCase(directory,atoi(argv[3]));
} }
'''


def studies(seed, count, patients):
    """`count` study descriptions of one store. Hours are ages, at half a day
    from any whole day and far from the two hours of the space rule, so that the
    minutes between making the store and running a case decide nothing."""
    rng = random.Random(seed)
    uids = ['PATIENT', 'patient', 'PÁTIENT', 'ＰＡＴＩＥＮＴ', 'OTHER', 'Other', 'ZED', '', 'a', 'B']
    described = []
    for i in range(count):
        def chance(p):
            return rng.random() < p

        def age(low, high):
            return 24 * rng.randint(low, high) + 12
        added = rng.choice([None] * 1 + [1, 3] * 2 + [age(2, 6)] * 2 + [age(8, 3000)] * 13)
        if patients == 'distinct':
            uid = 'P%04d' % rng.randrange(100000)
        else:
            uid = None if patients == 'with-none' and chance(0.08) else (rng.choice(uids) if chance(0.5) else 'P%03d' % rng.randrange(count))
        linked = chance(0.3)
        described.append({
            'patientUID': uid, 'patientID': 'ID%d' % i, 'name': None if chance(0.1) else 'SYNTHETIC^%d' % i, 'studyName': 'STUDY%04d' % i,
            'date': None if chance(0.08) else age(0, 3000), 'dateOpened': None if chance(0.5) else age(0, 400), 'dateAdded': added,
            'lockedStudy': rng.choice([None, 0, 0, 0, 1]), 'album': chance(0.1),
            'comment': rng.choice([None] * 5 + ['', 'keep this', 'KEEP', 'other text']),
            'comment2': 'second' if chance(0.05) else None, 'comment3': '' if chance(0.05) else None, 'comment4': 'fourth' if chance(0.05) else None,
            'path': ('linked/image%04d.dcm' if linked else 'db/image%04d.dcm') % i, 'inDatabaseFolder': 0 if linked else 1,
        })
        study = described[-1]
        if study['dateOpened'] and added:
            study['dateOpened'] = min(study['dateOpened'], added)
    return described


def add_work(described, seed):
    """Gives a report, a key image or ROIs to some of `described`, and to others what
    is none of those: an empty path of a report, an image shown enlarged, a ROI report
    left empty. Where the files of a ROI report are is what its study says, because
    KEPT_LINKS does not tell the reports from the images."""
    rng = random.Random(seed)
    for i, study in enumerate(described):
        kind = rng.choice(['none'] * 4 + ['report', 'key image', 'rois', 'uncounted rois', 'empty path', 'enlarged', 'no rois left'])
        study['work'] = kind in ('report', 'key image', 'rois', 'uncounted rois')
        study['reportURL'] = {'report': 'REPORTS/report%d.rtf' % i, 'empty path': ''}.get(kind)
        study['storedIsKeyImage'] = 1 if kind == 'key image' else rng.choice([None, 0])
        study['scale'] = 1.5 if kind == 'enlarged' else None
        if kind in ('rois', 'uncounted rois', 'no rois left'):
            study['roisPath'] = study['path'].replace('image', 'rois')
            study['rois'] = {'rois': 3, 'no rois left': 0}.get(kind)


# dontDeleteStudiesIfInAlbum is only read by the previous revision.
BASE = {'LOGCLEANINGDAYS': 30, 'AUTOCLEANINGDATEPRODUCEDDAYS': '30', 'AUTOCLEANINGDATEOPENEDDAYS': '30', 'AUTOCLEANINGDATE': False,
        'AUTOCLEANINGDATEPRODUCED': False, 'AUTOCLEANINGDATEOPENED': False, 'AUTOCLEANINGCOMMENTS': False, 'AUTOCLEANINGDONTCONTAIN': 0,
        'dontDeleteStudiesWithComments': False, 'dontDeleteStudiesIfInAlbum': False, 'AUTOCLEANINGDELETEORIGINAL': False,
        'AUTOCLEANINGSPACE': False, 'AUTOCLEANINGSPACESIZE': '100'}


def case(run, requested=100, enough_after=-1, **preferences):
    return {'run': run, 'requested': requested, 'enough_after': enough_after, 'preferences': {**BASE, **preferences}}


def cases():
    """The preferences that decide what goes, and what stops the rules."""
    date = dict(AUTOCLEANINGDATE=True, AUTOCLEANINGDATEPRODUCED=True)
    both = dict(date, AUTOCLEANINGDATEOPENED=True)
    opened = dict(AUTOCLEANINGDATE=True, AUTOCLEANINGDATEOPENED=True)
    space = dict(AUTOCLEANINGSPACE=True)
    found = []
    for condition in (date, opened, both):
        for days in ('2', '30', '365', '1095'):
            found.append(case('pass', **condition, AUTOCLEANINGDATEPRODUCEDDAYS=days, AUTOCLEANINGDATEOPENEDDAYS=days))
    found += [
        case('pass', **date, dontDeleteStudiesWithComments=True),
        case('pass', **date, dontDeleteStudiesIfInAlbum=True),
        case('pass', **both, dontDeleteStudiesWithComments=True, dontDeleteStudiesIfInAlbum=True, AUTOCLEANINGDELETEORIGINAL=True),
        case('pass', **date, AUTOCLEANINGDELETEORIGINAL=True),
        case('pass', **date, AUTOCLEANINGCOMMENTS=True, AUTOCLEANINGCOMMENTSTEXT='keep', AUTOCLEANINGDONTCONTAIN=0),
        case('pass', **date, AUTOCLEANINGCOMMENTS=True, AUTOCLEANINGCOMMENTSTEXT='keep', AUTOCLEANINGDONTCONTAIN=1),
        case('pass', **date, AUTOCLEANINGCOMMENTS=True, AUTOCLEANINGCOMMENTSTEXT='KEEP THIS', AUTOCLEANINGDONTCONTAIN=2),
        case('pass', **date, AUTOCLEANINGCOMMENTS=True, AUTOCLEANINGCOMMENTSTEXT='', AUTOCLEANINGDONTCONTAIN=0),
        case('pass', **date, AUTOCLEANINGCOMMENTS=True),  # no text at all: the rule stops, the pass goes on
        case('pass', **date, LOGCLEANINGDAYS=1),  # a day for the log entries, which pauses nothing
        case('pass', **date, AUTOCLEANINGDATEPRODUCEDDAYS='1'),
        case('pass', AUTOCLEANINGDATE=True),  # no condition selected
        case('pass', **date, AUTOCLEANINGDATEPRODUCEDDAYS='40000'),  # the 32-bit arithmetic
    ]
    for mode in (0, 1, 2, 7, '1', '2'):
        found.append(case('space', **space, AutocleanSpaceMode=mode))
    found += [
        case('space', **space),
        case('space', **space, AutocleanSpaceMode=['not', 'a', 'mode']),
        case('space', **space, dontDeleteStudiesWithComments=True),
        case('space', **space, dontDeleteStudiesIfInAlbum=True),
        case('space', **space, AUTOCLEANINGDELETEORIGINAL=True),
    ]
    for enough_after in (0, 1, 3, 10, 49, 50):
        found.append(case('space', enough_after=enough_after, **space, AutocleanSpaceMode=2))
    found += [
        case('pass', **date, **space, AutocleanSpaceMode=0),  # the date rule, then the space rule
        case('pass', **both, **space, AutocleanSpaceMode=1, enough_after=5),
        case('pass', **date, **space, AutocleanSpaceMode=['not', 'a', 'mode']),
        case('pass', **space, AutocleanSpaceMode=2, AUTOCLEANINGSPACESIZE='-10'),  # a percentage of the volume
        case('pass', **space, AUTOCLEANINGSPACESIZE='1e309'),
        case('pass', **date, **space, AutocleanSpaceMode=0, AUTOCLEANINGDATEPRODUCEDDAYS='1'),  # the space rule alone
        case('pass', **date, AUTOCLEANINGDATEOPENEDDAYS='1'),  # a period that no condition reads
    ]
    return found


def stores(folder, binary, work):
    """The stores, each made once by `binary`, and the folder of each. The path of
    a linked file is stored as the application does, absolute, where a case finds
    it: in the copy run_case makes in `work`."""
    made = []
    for name, seed, count, patients in (('mixed', 1607, 90, 'pool'), ('no-uid', 1608, 60, 'with-none'), ('many', 1609, 240, 'distinct')):
        store = folder / 'stores' / name
        (store / 'db').mkdir(parents=True)
        (store / 'linked').mkdir()
        described = studies(seed, count, patients)
        if name == 'mixed':
            add_work(described, 1610)
        (store / 'cases.json').write_text(json.dumps(cases()))
        for study in described:
            for path in ('path', 'roisPath'):
                if path not in study:
                    continue
                # The cleanup reads a report counted as 0, and this text is one without ROIs.
                emptied = path == 'roisPath' and study['rois'] == 0
                (store / study[path]).write_text('emptied' if emptied else 'original pixels')
                if not study['inDatabaseFolder']:
                    study[path] = str(work / 'run' / study[path])
        (store / 'studies.json').write_text(json.dumps(described))
        subprocess.run([str(binary), 'generate', str(store)], check=True, capture_output=True, timeout=120)
        made.append(store)
    return made


def run_case(binary, store, number, work):
    """What `binary` did with case `number`, on a copy of `store`."""
    copy = work / 'run'
    shutil.rmtree(copy, ignore_errors=True)
    shutil.copytree(store, copy)
    result = subprocess.run([str(binary), 'run', str(copy), str(number)], capture_output=True, text=True, timeout=120)
    lines = [line for line in result.stdout.splitlines() if line.startswith('RESULT ')]
    if result.returncode != 0 or not lines:
        return {'crashed': result.returncode, 'stderr': result.stderr[-500:]}
    return json.loads(lines[-1][len('RESULT '):])


def comparable(result, case_of):
    """The result as compared: the date rule commits several studies at once,
    in no order of its own, and only the space rule alone gives an order."""
    if 'crashed' in result or case_of['run'] == 'space':
        return result
    return {**result, 'deleted': sorted(result['deleted'])}


def baseline_results(binary, made, work, of_interest=lambda case_of: True):
    every_case = cases()
    return {(store.name, number): comparable(run_case(binary, store, number, work), every_case[number])
            for store in made for number in range(len(every_case)) if of_interest(every_case[number])}


def differences(binary, made, expected, work):
    every_case = cases()
    found = []
    for store in made:
        for number in range(len(every_case)):
            got = comparable(run_case(binary, store, number, work), every_case[number])
            if got != expected[(store.name, number)]:
                found.append((store.name, number, got))
    return found


def describe(store, number, got, expected):
    keys = [key for key in sorted(set(got) | set(expected)) if got.get(key) != expected.get(key)]
    return f'{store} case {number} {json.dumps(cases()[number]["preferences"])[:160]}: differs in {keys}'


def mutant(folder, mutation, library, archives):
    """The current code with `mutation` in the policy, in `folder`."""
    name, text, replacement = mutation
    source = POLICY.read_text(encoding='utf-8')
    if text not in source:
        raise SystemExit(f'FAIL: the negative control no longer applies: {text!r} is not in the policy')
    changed = folder / 'sources' / POLICY.name
    changed.parent.mkdir(parents=True)
    changed.write_text(source.replace(text, replacement), encoding='utf-8')
    modules = folder / 'modules'
    real = isix_modules.module_sources
    isix_modules.module_sources = lambda module: [changed if path.name == POLICY.name else path for path in real(module)]
    try:
        for module in ('IsiXDatabase', 'IsiXStorage'):
            isix_modules.build_module(module, modules, ['-target', 'arm64-apple-macos15.0'])
    finally:
        isix_modules.module_sources = real
    linked = [str(modules / Path(archive).name) if Path(archive).name == 'libIsiXDatabase.a' else archive for archive in archives]
    autoclean_harness.compile_objc(folder, DRIVER + harness_defaults.OBJC, library)
    return autoclean_harness.compile_swift(folder, autoclean_harness.CURRENT_SOURCES, library, linked, modules=modules)


def on_purpose(source, *differences_applied):
    """`source` of the previous revision with the differences on purpose, each of whose lines must be there once."""
    for text, replacement in (line for difference in differences_applied for line in difference):
        if source.count(text) != 1:
            raise SystemExit(f'FAIL: the difference on purpose no longer applies: {text!r} is not in the reference once')
        source = source.replace(text, replacement)
    return source


def compile_reference(folder, source, library, archives):
    """The previous revision, with `source` as its rules, in `folder`."""
    autoclean_harness.compile_objc(folder, DRIVER + harness_defaults.OBJC, library)
    (folder / 'source').mkdir()
    path = folder / 'source' / 'DicomDatabase+Clean.swift'
    path.write_text(source, encoding='utf-8')
    return autoclean_harness.compile_swift(folder, [path], library, archives)


def has_spellings(store):
    """Whether two studies of `store` hold one UID spelled differently."""
    def folded(uid):
        return ''.join(c for c in unicodedata.normalize('NFKD', uid) if not unicodedata.combining(c)).casefold()
    uids = {study['patientUID'] for study in json.loads((store / 'studies.json').read_text())} - {None}
    return len({folded(uid) for uid in uids}) < len(uids)


def has_patient_lacking_a_date(store):
    """Whether a patient of several studies in `store` has one with no date a condition reads."""
    def folded(uid):
        return ''.join(c for c in unicodedata.normalize('NFKD', uid) if not unicodedata.combining(c)).casefold()
    patients = {}
    for study in json.loads((store / 'studies.json').read_text()):
        if study['patientUID'] is not None:
            patients.setdefault(folded(study['patientUID']), []).append(study)
    return any(len(group) > 1 and any(s['date'] is None or (s['dateOpened'] is None and s['dateAdded'] is None) for s in group)
               for group in patients.values())


def only_spares(results, before, name):
    """The cases `results` changes from `before`, the date passes below the limit
    among them and the studies those keep, which must be some, and none deleted more."""
    changed = [key for key, result in results.items() if result != before[key]]
    if not changed:
        raise SystemExit(f'FAIL: no case shows {name}')

    def date_rule_alone(key):
        return cases()[key[1]]['run'] == 'pass' and not cases()[key[1]]['preferences']['AUTOCLEANINGSPACE']
    below_limit = [key for key in changed if date_rule_alone(key)
                   and len(results[key]['deleted']) < 50 and len(before[key]['deleted']) < 50]
    more = [key for key in below_limit if set(results[key]['deleted']) - set(before[key]['deleted'])]
    if more:
        raise SystemExit(f'FAIL: {name} deleted a study more in {more[:5]}')
    kept = sum(len(set(before[key]['deleted']) - set(results[key]['deleted'])) for key in below_limit)
    if not kept:
        raise SystemExit(f'FAIL: no date pass below the limit keeps a study by {name}')
    return changed, below_limit, kept


def only_leaves_links_out(results, before, made):
    """The cases of the space rule `results` changes from `before`, and how many
    linked studies those keep, which must be some. The others that went before
    still go, first and in the same order, and only take the places left."""
    linked = {store.name: {study['studyName'] for study in json.loads((store / 'studies.json').read_text()) if not study['inDatabaseFolder']}
              for store in made}
    changed = [key for key, result in results.items() if result != before[key]]
    kept = 0
    for key in changed:
        if cases()[key[1]]['preferences']['AUTOCLEANINGDELETEORIGINAL']:
            raise SystemExit(f'FAIL: {key} deletes the originals, and the linked studies change it')
        if cases()[key[1]]['run'] != 'space':
            continue
        was, now = before[key]['deleted'], results[key]['deleted']
        others = [study for study in was if study not in linked[key[0]]]
        if now[:len(others)] != others or set(now) & linked[key[0]]:
            raise SystemExit(f'FAIL: {key} changes more than the linked studies')
        kept += len(was) - len(others)
    if not kept:
        raise SystemExit('FAIL: no case shows a linked study that stays')
    return changed, kept


def only_keeps_work(results, before, made):
    """The cases `results` changes from `before`, and how many studies with a report,
    ROIs or key images those keep, which must be some in each rule. The others that
    went before still go, in the space rule first and in the same order."""
    worked = {store.name: {study['studyName'] for study in json.loads((store / 'studies.json').read_text()) if study.get('work')}
              for store in made}
    changed = [key for key, result in results.items() if result != before[key]]
    kept = {'pass': 0, 'space': 0}
    for key in changed:
        run = cases()[key[1]]['run']
        was, now = before[key]['deleted'], results[key]['deleted']
        others = [study for study in was if study not in worked[key[0]]]
        still_go = now[:len(others)] == others if run == 'space' else set(others) <= set(now)
        if not still_go or set(now) & worked[key[0]]:
            raise SystemExit(f'FAIL: {key} changes more than the studies with a report, ROIs or key images')
        kept[run] += len(was) - len(others)
    if not all(kept.values()):
        raise SystemExit(f'FAIL: a rule has no case of a study with a report, ROIs or key images that stays: {kept}')
    return changed, sum(kept.values())


def a_period_of_one_day(preferences):
    return any(int(preferences[key]) <= 1 for key in ('LOGCLEANINGDAYS', 'AUTOCLEANINGDATEPRODUCEDDAYS', 'AUTOCLEANINGDATEOPENEDDAYS'))


def only_resumes(results, before, every):
    """The cases `results` changes from `before`, and how many studies they delete, which
    must be some in each rule. Those whose date rule runs do what `every` has for the same
    preferences with thirty days, and in the others that rule lists and deletes nothing."""
    changed = [key for key, result in results.items() if result != before[key]]
    deleted = {'Date': 0, 'Space priority': 0}
    for key in changed:
        this = cases()[key[1]]
        preferences = this['preferences']
        if int(preferences['AUTOCLEANINGDATEPRODUCEDDAYS']) <= 1:
            if any(row['rule'] == 'Date' for row in results[key]['rows']) or (results[key]['deleted'] and not preferences['AUTOCLEANINGSPACE']):
                raise SystemExit(f'FAIL: {key} runs a date rule with a period of one day')
            deleted['Space priority'] += len(results[key]['deleted'])
            continue
        thirty = {**this, 'preferences': {**preferences, 'LOGCLEANINGDAYS': 30, 'AUTOCLEANINGDATEOPENEDDAYS': '30'}}
        if results[key] != every[(key[0], cases().index(thirty))]:
            raise SystemExit(f'FAIL: {key} does not do what it does with periods of thirty days')
        deleted['Date'] += len(results[key]['deleted'])
    if not all(deleted.values()):
        raise SystemExit(f'FAIL: a rule has no case that a period of one day no longer stops: {deleted}')
    return changed, sum(deleted.values())


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--reference', default=PREVIOUS)
    parser.add_argument('--negative-control', action='store_true', help='check every mutation, not only those of the differences on purpose')
    arguments = parser.parse_args()
    shown = subprocess.run(['git', '-C', str(ROOT), 'show', f'{arguments.reference}:Horos/Sources/DicomDatabase+Clean.swift'],
                           capture_output=True, text=True)
    if shown.returncode != 0 or 'dateCleanupCandidates' not in shown.stdout:
        print(f'skipped: git does not have the rules at {arguments.reference}', file=sys.stderr)
        sys.exit(SKIPPED)

    with tempfile.TemporaryDirectory(prefix='horos-autoclean-equivalence-') as temporary:
        folder = Path(temporary)
        library, archives = autoclean_harness.library(folder)
        previous = on_purpose(shown.stdout, WORDING)

        old = compile_reference(folder / 'previous', previous, library, archives)
        own_group = compile_reference(folder / 'own-group', on_purpose(previous, OWN_GROUP), library, archives)
        joined = compile_reference(folder / 'patient-order', on_purpose(previous, OWN_GROUP, PATIENT_ORDER), library, archives)
        whole = compile_reference(folder / 'whole-group', on_purpose(previous, OWN_GROUP, PATIENT_ORDER, WHOLE_GROUP), library, archives)

        no_links = compile_reference(folder / 'kept-links', on_purpose(previous, OWN_GROUP, PATIENT_ORDER, WHOLE_GROUP, KEPT_LINKS), library, archives)
        keeps_work = compile_reference(folder / 'kept-work', on_purpose(previous, OWN_GROUP, PATIENT_ORDER, WHOLE_GROUP, KEPT_LINKS, KEPT_WORK), library, archives)

        own_periods = compile_reference(folder / 'own-periods', on_purpose(previous, OWN_GROUP, PATIENT_ORDER, WHOLE_GROUP, KEPT_LINKS, KEPT_WORK, OWN_PERIODS),
                                        library, archives)

        current = folder / 'current'
        autoclean_harness.compile_objc(current, DRIVER + harness_defaults.OBJC, library)
        new = autoclean_harness.compile_swift(current, autoclean_harness.CURRENT_SOURCES, library, archives)

        work = folder / 'work'
        work.mkdir()
        made = stores(folder, new, work)
        as_it_was = baseline_results(old, made, work)
        with_no_uid = [store for store in made
                       if any(study['patientUID'] is None for study in json.loads((store / 'studies.json').read_text()))]
        alone = baseline_results(own_group, with_no_uid, work)
        with_spellings = [store for store in made if has_spellings(store)]
        before_joining = {**as_it_was, **alone}
        ordered = baseline_results(joined, with_spellings, work)
        before_whole = {**before_joining, **ordered}
        with_undated = [store for store in made if has_patient_lacking_a_date(store)]
        held = baseline_results(whole, with_undated, work)
        # Only the space rule looks at where the files are.
        left_out = baseline_results(no_links, made, work, lambda case_of: case_of['preferences']['AUTOCLEANINGSPACE'])
        with_work = [store for store in made if any(study.get('work') for study in json.loads((store / 'studies.json').read_text()))]
        worked = baseline_results(keeps_work, with_work, work, lambda case_of: case_of['preferences']['dontDeleteStudiesWithComments'])
        resumed = baseline_results(own_periods, made, work, lambda case_of: a_period_of_one_day(case_of['preferences']))
        crashed = [(key, result) for results in (as_it_was, alone, ordered, held, left_out, worked, resumed) for key, result in results.items() if 'crashed' in result]
        if crashed:
            raise SystemExit(f'FAIL: the previous revision did not run {[key for key, _ in crashed[:5]]}: {crashed[0][1]}')

        changed = [key for key, result in alone.items() if result != as_it_was[key]]
        if not changed:
            raise SystemExit('FAIL: no case shows the study with no UID alone')
        taken = sum(len(set(alone[key]['deleted']) - set(as_it_was[key]['deleted'])) for key in changed)
        spared = sum(len(set(as_it_was[key]['deleted']) - set(alone[key]['deleted'])) for key in changed)

        rejoined, below_limit, kept = only_spares(ordered, before_joining, 'a patient joined by the order')
        unjudged, undated_below_limit, undated_kept = only_spares(held, before_whole, 'a patient held back by a missing date')
        before_links = {**before_whole, **held}
        relinked, links_kept = only_leaves_links_out(left_out, before_links, made)
        before_work = {**before_links, **left_out}
        protected, work_kept = only_keeps_work(worked, before_work, with_work)
        before_periods = {**before_work, **worked}
        unpaused, unpaused_deleted = only_resumes(resumed, before_periods, before_periods)
        expected = {**before_periods, **resumed}

        # The fixture has to reach what the comparison is about.
        reached = {
            'a limit of 50 studies by date': any(len(r['deleted']) == 50 and cases()[k[1]]['run'] == 'pass' for k, r in expected.items()),
            'a limit of 50 studies by space': any(len(r['deleted']) == 50 and cases()[k[1]]['run'] == 'space' for k, r in expected.items()),
            'a space rule stopped by the free space': any(0 < len(r['deleted']) < 50 and cases()[k[1]]['run'] == 'space' for k, r in expected.items()),
            'a preview that lists both rules': any(len({row['rule'] for row in r['rows']}) == 2 for r in expected.values()),
            'a rule that could not be evaluated': any(r['failed'] for r in expected.values()),
        }
        missing = [name for name, seen in reached.items() if not seen]
        if missing:
            raise SystemExit(f'FAIL: the fixture does not reach {missing}')

        found = differences(new, made, expected, work)
        for store, number, got in found[:10]:
            print(describe(store, number, got, expected[(store, number)]))
            for key in sorted(set(got) | set(expected[(store, number)])):
                if got.get(key) != expected[(store, number)].get(key):
                    print(f'  {key}: was {str(expected[(store, number)].get(key))[:300]}')
                    print(f'  {key}: now {str(got.get(key))[:300]}')
        if found:
            raise SystemExit(f'FAIL: {len(found)} of {len(expected)} cases delete differently from {arguments.reference}')
        deleted = sum(len(result['deleted']) for result in expected.values())
        print(f'PASS: {len(expected)} cases over {len(made)} stores delete the same {deleted} studies as {arguments.reference}, in the same order,')
        print(f'with a study with no UID as a group of its own in {len(with_no_uid)} store(s): that alone changes {len(changed)} cases, '
              f'which delete {taken} studies more and {spared} fewer;')
        print(f'and with the order of the groups in {len(with_spellings)} store(s): that changes {len(rejoined)} more cases, '
              f'and the {len(below_limit)} date passes below the limit among them keep {kept} studies and delete none more;')
        print(f'and with a patient held back by a missing date in {len(with_undated)} store(s): that changes {len(unjudged)} more cases, '
              f'and the {len(undated_below_limit)} date passes below the limit among them keep {undated_kept} studies and delete none more;')
        print(f'and with the linked studies out of the space rule while their originals stay: that changes {len(relinked)} more cases, '
              f'which keep {links_kept} of them and delete the others in the same order;')
        print(f'and with the studies with a report, ROIs or key images kept as those with comments in {len(with_work)} store(s): '
              f'that changes {len(protected)} more cases, which keep {work_kept} of them and still delete the others;')
        print(f'and with a period of one day pausing only the date condition that reads it: that changes {len(unpaused)} more cases, '
              f'which delete {unpaused_deleted} studies')

        controls = MUTATIONS if arguments.negative_control else MUTATIONS[:ON_PURPOSE]
        survived = []
        for index, mutation in enumerate(controls):
            binary = mutant(folder / f'mutant{index}', mutation, library, archives)
            caught = differences(binary, made, expected, work)
            print(f'negative control: {mutation[0]}: {len(caught)} of {len(expected)} cases differ')
            if not caught:
                survived.append(mutation[0])
        if survived:
            raise SystemExit(f'FAIL: the comparison does not notice: {survived}')


if __name__ == '__main__':
    main()
