#!/usr/bin/env python3
"""A screen excluded from the viewers stays excluded when the system numbers the screens again.

The methods of NSUserDefaults+OsiriX.m that plugins and the settings call are
compiled as they are, with the rule of IsiXImaging behind them and
NSScreen+N2.swift, over stand-in screens whose numbers change, and preferences
of their own in a file of the test.

Checked: the exclusion made before the numbers were exchanged, a screen that
goes away and comes back with another number, the numbers an earlier version
stored, a number of no screen, the list of numbers as plugins read it and
write it, "main screen only" of the former reserve, that a question writes
nothing when nothing changed, and that the lasting identity of the real screen
is the UUID the system gives its display and its name the one the system shows.
"""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import private_tmpdir  # noqa: E402,F401  - its own TMPDIR, removed however the test ends

ROOT = Path(__file__).resolve().parents[1]
FACADE = ROOT / 'Horos/Sources/NSUserDefaults+OsiriX.m'
NITROGEN = ROOT / 'Nitrogen/Sources'
SCREEN = NITROGEN / 'NSScreen+N2.swift'
RULE = ROOT / 'Modules/IsiXImaging/Sources/ViewerWorkspace/ViewerScreenExclusions.swift'

MAIN = r'''
#import <Cocoa/Cocoa.h>
#import <ColorSync/ColorSync.h>
#import <objc/runtime.h>
#import "NSUserDefaults+OsiriX.h"
#import "NSScreen+N2.h"
#import "N2Shell.h"

@implementation N2Shell
+(NSString*)hostname { return @"host"; }
@end

/// A screen of the test.
@interface DeskScreen : NSScreen
@property(copy) NSString* identity;
@property NSUInteger number;
@end
@implementation DeskScreen
-(NSDictionary*)deviceDescription { return @{@"NSScreenNumber": @(self.number)}; }
-(NSString*)isix_displayIdentity { return self.identity; }
-(BOOL)isEqual:(id)other { return self == other; }
-(NSUInteger)hash { return self.identity.hash; }
@end

static NSArray* desk;
static NSArray* Desk(id self, SEL _cmd) { return desk; }
static NSScreen* FirstOfDesk(id self, SEL _cmd) { return desk.firstObject; }
static int failures = 0, writes = 0;
static void Check(BOOL condition, NSString* what) { if (!condition) { failures++; printf("FAIL: %s\n", what.UTF8String); } }

static NSString* Excluded(NSUserDefaults* defaults) {
    NSMutableArray* found = [NSMutableArray array];
    for (DeskScreen* screen in desk) if (![defaults screenIsUsedForViewers:screen]) [found addObject:screen.identity];
    return [found componentsJoinedByString:@" "];
}

int main(int argc, char** argv) {
    @autoreleasepool {
        for (NSScreen* screen in [NSScreen screens]) {
            Check([[screen displayName] isEqual:screen.localizedName], @"the name of the real screen is the system's");
            CFUUIDRef uuid = CGDisplayCreateUUIDFromDisplayID((CGDirectDisplayID)[screen screenNumber]);
            if (!uuid) continue;
            NSString* text = (NSString*)CFBridgingRelease(CFUUIDCreateString(NULL, uuid));
            Check([[(id)screen valueForKey:@"isix_displayIdentity"] isEqual:text], @"the identity of the real screen is its UUID");
        }

        method_setImplementation(class_getClassMethod([NSScreen class], @selector(screens)), (IMP)Desk);
        method_setImplementation(class_getClassMethod([NSScreen class], @selector(mainScreen)), (IMP)FirstOfDesk);
        DeskScreen *reading = [[DeskScreen alloc] init], *work = [[DeskScreen alloc] init];
        reading.identity = @"reading"; reading.number = 1;
        work.identity = @"work"; work.number = 2;
        desk = @[reading, work];

        NSString* list = O2NonViewerScreensDefaultsKey;
        NSUserDefaults* defaults = [[NSUserDefaults alloc] initWithSuiteName:[@(argv[1]) stringByAppendingPathComponent:@"screens"]];
        Check([Excluded(defaults) isEqual:@""] && [defaults screensUsedForViewers].count == 2, @"at first the viewers use all");

        [defaults screen:work setIsUsedForViewers:NO];
        Check([Excluded(defaults) isEqual:@"work"] && [[defaults arrayForKey:list] isEqual:@[@2]], @"excluded, by its number in the list");

        // Another session: each has the number of the other.
        reading.number = 2; work.number = 1;
        NSString* found = Excluded(defaults);
        Check([found isEqual:@"work"], [@"after the exchange of the numbers, excluded: " stringByAppendingString:found]);
        Check([[defaults arrayForKey:list] isEqual:@[@1]], @"the list has the numbers of now");

        // It goes away; the one that stays receives its number.
        desk = @[reading]; reading.number = 1;
        found = Excluded(defaults);
        Check([found isEqual:@""], [@"alone, excluded: " stringByAppendingString:found]);
        Check([defaults arrayForKey:list].count == 0, @"the list names connected screens only");
        [defaults screen:reading setIsUsedForViewers:NO]; [defaults screen:reading setIsUsedForViewers:YES];
        desk = @[reading, work]; work.number = 7;
        found = Excluded(defaults);
        Check([found isEqual:@"work"] && [[defaults arrayForKey:list] isEqual:@[@7]], [@"when it comes back, excluded: " stringByAppendingString:found]);

        id observer = [NSNotificationCenter.defaultCenter addObserverForName:NSUserDefaultsDidChangeNotification object:nil queue:nil
                                                                  usingBlock:^(NSNotification* note) { writes++; }];
        Excluded(defaults);
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
        Check(writes == 0, @"a question writes nothing when nothing changed");
        [NSNotificationCenter.defaultCenter removeObserver:observer];

        // A plugin reads the list, changes it and writes it.
        [defaults setObject:@[@1] forKey:list];
        Check([Excluded(defaults) isEqual:@"reading"], @"the list a plugin writes is followed");
        [defaults setObject:@[] forKey:list];
        Check([Excluded(defaults) isEqual:@""], @"an empty list: the viewers use all");
        [defaults screen:nil setIsUsedForViewers:YES];

        // What an earlier version stored, with a number no screen has.
        NSUserDefaults* earlier = [[NSUserDefaults alloc] initWithSuiteName:[@(argv[1]) stringByAppendingPathComponent:@"earlier"]];
        [earlier setObject:@[@7, @9] forKey:list];
        Check([Excluded(earlier) isEqual:@"work"], @"what an earlier version excluded stays");
        reading.number = 9; work.number = 1;
        found = Excluded(earlier);
        Check([found isEqual:@"work"], [@"a number of no screen waits for none, excluded: " stringByAppendingString:found]);

        // Viewers on the main screen only, before the list existed.
        NSUserDefaults* reserve = [[NSUserDefaults alloc] initWithSuiteName:[@(argv[1]) stringByAppendingPathComponent:@"reserve"]];
        [reserve setInteger:2 forKey:@"ReserveScreenForDB"];
        Check([Excluded(reserve) isEqual:@"work"] && [reserve integerForKey:@"ReserveScreenForDB"] == 0, @"main screen only");
    }
    return failures ? 1 : 0;
}
'''


def main():
    with tempfile.TemporaryDirectory(prefix='isix-viewer-screen-exclusions-') as folder:
        work = Path(folder)
        for path in (FACADE, FACADE.with_suffix('.h'), ROOT / 'Horos/Sources/NSUserDefaultsController+OsiriX.h', SCREEN.with_suffix('.h')):
            shutil.copy(path, work / path.name)
        (work / 'N2Shell.h').write_text('#import <Foundation/Foundation.h>\n@interface N2Shell : NSObject\n+(NSString*)hostname;\n@end\n', encoding='utf-8')
        (work / 'main.m').write_text(MAIN, encoding='utf-8')
        for module, source in (('IsiXImaging', RULE), ('Horos', SCREEN)):
            subprocess.run(['xcrun', 'swiftc', '-parse-as-library', '-swift-version', '6', '-module-name', module, '-emit-library', '-static',
                            '-emit-objc-header', '-emit-objc-header-path', str(work / f'{module}-Swift.h'), '-o', str(work / f'lib{module}.a'),
                            str(source)], check=True, timeout=600, cwd=work)
        subprocess.run(['xcrun', 'clang', '-c', '-fno-objc-arc', '-DOSIRIX_VIEWER', '-Wno-deprecated-declarations', '-I', str(work), '-I', str(NITROGEN),
                        str(work / FACADE.name), '-o', str(work / 'facade.o')], check=True, timeout=600)
        subprocess.run(['xcrun', 'clang', '-c', '-fobjc-arc', '-DOSIRIX_VIEWER', '-I', str(work), '-I', str(NITROGEN), str(work / 'main.m'), '-o', str(work / 'main.o')],
                       check=True, timeout=600)
        # The archives whole: a category on a class of the system is reached by no symbol.
        subprocess.run(['xcrun', 'swiftc', str(work / 'main.o'), str(work / 'facade.o'), '-Xlinker', '-force_load', '-Xlinker', str(work / 'libHoros.a'),
                        '-Xlinker', '-force_load', '-Xlinker', str(work / 'libIsiXImaging.a'), '-framework', 'Cocoa', '-framework', 'ColorSync',
                        '-framework', 'IOKit', '-o', str(work / 'screens')], check=True, timeout=600)
        run = subprocess.run([str(work / 'screens'), str(work)], timeout=120)
        if run.returncode:
            sys.exit(f'FAIL: the program ended with {run.returncode}')
    print('PASS: the excluded screen stays excluded with another number and when it comes back, the numbers of an earlier version '
          'are converted once, and the list and the methods plugins use answer as before')


if __name__ == '__main__':
    main()
