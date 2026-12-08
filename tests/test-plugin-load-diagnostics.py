#!/usr/bin/env python3
"""Exercise the production session outcome registry without loading user plugins.

The reason given for a plugin with no recorded outcome names what the channel
has: the direct package its duplicate plugins and DoNotLoad.txt, the store
package, which has neither, the switch of the plugin. The same program is
compiled once for each channel.
"""
from pathlib import Path
import os
import shutil
import subprocess
import tempfile
root = Path(__file__).resolve().parent.parent
program = r'''
#import "HorosPluginLoadDiagnostics.h"
int main() { @autoreleasepool {
 NSString *first = @"/one/Synthetic.horosplugin", *other = @"/two/Synthetic.horosplugin";
 NSCAssert([HorosPluginLoadOutcome(first, YES)[@"loadState"] isEqual:@"Not loaded"], @"Installed is not loaded");
 NSString *unrecorded = HorosPluginLoadOutcome(first, YES)[@"loadReason"];
#ifdef MACAPPSTORE
 if ([unrecorded containsString:@"DoNotLoad.txt"] || [unrecorded containsString:@"duplicate"] || ![unrecorded containsString:@"switch"]) {
     fputs("FAIL: the store package explains a plugin that did not load by what it does not have\n", stderr);
     return 25;
 }
#else
 if (![unrecorded containsString:@"DoNotLoad.txt"] || ![unrecorded containsString:@"duplicate plugins"]) {
     fputs("FAIL: the direct package no longer names DoNotLoad.txt and duplicate plugins for a plugin that did not load\n", stderr);
     return 26;
 }
#endif
 if (![unrecorded containsString:@"protected mode"]) { fputs("FAIL: protected mode is no longer named\n", stderr); return 27; }
 HorosRecordPluginLoad(first, @"Loaded", @"Registered");
 HorosRecordPluginLoad(other, @"Incompatible", @"Wrong architecture");
 NSCAssert([HorosPluginLoadOutcome(first, YES)[@"loadState"] isEqual:@"Loaded"], @"Separate bundle paths");
 NSCAssert([HorosPluginLoadOutcome(other, YES)[@"loadReason"] isEqual:@"Wrong architecture"], @"Preserve reason");
 NSCAssert([HorosPluginLoadOutcome(first, NO)[@"loadState"] isEqual:@"Installed"], @"Disabled takes precedence");
 NSCAssert([HorosPluginLoadOutcome(first, NO)[@"loadReason"] containsString:@"restart"], @"Explain resident code");
 HorosRecordPluginLoad(first, @"Load failed", @"Initialization exception");
 NSCAssert([HorosPluginLoadOutcome(first, YES)[@"loadState"] isEqual:@"Load failed"], @"Failure replaces previous outcome");
 NSString *nfc = @"/unicode/QAHorosLifetime-\u00e9% & +.horosplugin";
 NSString *nfd = @"/unicode/QAHorosLifetime-e\u0301% & +.horosplugin";
 NSString *differentDirectory = @"/elsewhere/QAHorosLifetime-e\u0301% & +.horosplugin";
 NSString *differentCase = @"/unicode/qahoroslifetime-e\u0301% & +.horosplugin";
 HorosRecordPluginLoad(nfc, @"Incompatible", @"The principal class is missing");
 NSDictionary *composed = HorosPluginLoadOutcome(nfc, YES);
 NSDictionary *decomposed = HorosPluginLoadOutcome(nfd, YES);
 if (![composed isEqual:decomposed]) {
     fputs("FAIL: equivalent NFC/NFD path lost the recorded load state or reason\n", stderr);
     return 23;
 }
 NSCAssert([decomposed[@"loadState"] isEqual:@"Incompatible"], @"Actual loader state survives enumeration");
 NSCAssert([decomposed[@"loadReason"] isEqual:@"The principal class is missing"], @"Actual loader reason survives enumeration");
 NSCAssert([HorosPluginLoadOutcome(differentDirectory, YES)[@"loadState"] isEqual:@"Not loaded"], @"Other directory remains separate");
 NSCAssert([HorosPluginLoadOutcome(differentCase, YES)[@"loadState"] isEqual:@"Not loaded"], @"Other case remains separate");
 HorosRecordPluginLoad(differentDirectory, @"Blocked", @"Separate directory policy");
 HorosRecordPluginLoad(differentCase, @"Load failed", @"Separate case failure");
 HorosRecordPluginLoad(nfd, @"Loaded", @"Registered after restart");
 NSCAssert([HorosPluginLoadOutcome(nfc, YES)[@"loadState"] isEqual:@"Loaded"], @"NFD writes update NFC reads");
 NSCAssert([HorosPluginLoadOutcome(nfc, YES)[@"loadReason"] isEqual:@"Registered after restart"], @"Latest reason preserved across normalization");
 NSCAssert([HorosPluginLoadOutcome(differentDirectory, YES)[@"loadReason"] isEqual:@"Separate directory policy"], @"Other directory not overwritten");
 NSCAssert([HorosPluginLoadOutcome(differentCase, YES)[@"loadReason"] isEqual:@"Separate case failure"], @"Other case not overwritten");
 NSCAssert([HorosPluginLoadOutcome(nfd, NO)[@"loadState"] isEqual:@"Installed"], @"Disabled still takes precedence for Unicode");
 // An isolated folder under /tmp: listed through /tmp, loaded from its resolved /private/tmp path.
 NSString *folder = [NSString stringWithUTF8String:getenv("OUTCOME_TMP_FOLDER")];
 NSString *listed = [folder stringByAppendingPathComponent:@"Isolated Plugins/User/Library/Application Support/IsiX/Plugins/QATmp.isixplugin"];
 NSCAssert([[NSFileManager defaultManager] createDirectoryAtPath:listed withIntermediateDirectories:YES attributes:nil error:nil], @"fixture folder");
 NSString *resolved = [@"/private" stringByAppendingString:listed];
 NSCAssert([listed hasPrefix:@"/tmp/"] && [[NSFileManager defaultManager] fileExistsAtPath:resolved], @"the folder is reached both ways");
 NSCAssert([HorosPluginLoadOutcome(listed, YES)[@"loadState"] isEqual:@"Not loaded"], @"nothing recorded yet");
 HorosRecordPluginLoad(resolved, @"Loaded", @"Registered from /private/tmp");
 if (![HorosPluginLoadOutcome(listed, YES)[@"loadState"] isEqual:@"Loaded"]) {
     fputs("FAIL: a plugin loaded from /private/tmp is listed through /tmp as not loaded\n", stderr);
     return 24;
 }
 HorosRecordPluginLoad(listed, @"Load failed", @"Recorded through /tmp");
 NSCAssert([HorosPluginLoadOutcome(resolved, YES)[@"loadReason"] isEqual:@"Recorded through /tmp"], @"/tmp writes update /private/tmp reads");
 NSString *linked = [folder stringByAppendingPathComponent:@"Linked Plugins"];
 NSCAssert([[NSFileManager defaultManager] createSymbolicLinkAtPath:linked withDestinationPath:[listed stringByDeletingLastPathComponent] error:nil], @"link");
 NSCAssert([HorosPluginLoadOutcome([linked stringByAppendingPathComponent:@"QATmp.isixplugin"], YES)[@"loadState"] isEqual:@"Load failed"], @"a linked folder names the same bundle");
 puts("PASS: unknown/disabled/loaded/failed, NFC/NFD state and reason, separate directories and case, /tmp and /private/tmp and linked folders");
} }
'''
# The plugins folder is created under /tmp itself, which is a link to /private/tmp.
with tempfile.TemporaryDirectory(prefix='horos-plugin-outcomes-') as directory, \
        tempfile.TemporaryDirectory(prefix='horos-plugin-outcomes-', dir='/tmp') as tmp_folder:
    p = Path(directory)
    (p/'test.m').write_text(program)
    for channel, definitions in (('direct', []), ('store', ['-DMACAPPSTORE=1'])):
        subprocess.run(['xcrun', 'clang', '-framework', 'Foundation', '-Wall', '-Wextra', '-Werror', '-fsanitize=address', *definitions,
                        '-I', str(root/'Horos/Sources'), str(p/'test.m'), '-o', str(p/channel)], check=True)
        subprocess.run([str(p/channel)], check=True, env=dict(os.environ, OUTCOME_TMP_FOLDER=tmp_folder))
        # The second run makes the same folders again.
        for name in os.listdir(tmp_folder):
            shutil.rmtree(os.path.join(tmp_folder, name)) if os.path.isdir(os.path.join(tmp_folder, name)) and not os.path.islink(os.path.join(tmp_folder, name)) \
                else os.remove(os.path.join(tmp_folder, name))
