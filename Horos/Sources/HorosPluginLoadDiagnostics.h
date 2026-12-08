#import <Foundation/Foundation.h>

// Process-local outcomes, keyed by the resolved bundle path, never by display name.
static NSMutableDictionary *HorosPluginLoadOutcomes;

// Canonically equivalent Unicode paths share an outcome; case and directories
// remain distinct. Discovery records the bundle's resolved path while the
// plugins list names it through its folder, and the two differ where a folder
// is reached through a link: under /tmp (a link to /private/tmp) an isolated
// development folder is listed as /tmp/... and loaded as /private/tmp/..., so
// a loaded plugin read as "Not loaded". Links are resolved in the key, which
// also drops the /private of /private/tmp and /private/var. This changes only
// the cache key, not the filesystem path.
static inline NSString *HorosPluginLoadOutcomeKey(NSString *path)
{
    return [[path stringByResolvingSymlinksInPath] precomposedStringWithCanonicalMapping];
}

static inline void HorosRecordPluginLoad(NSString *path, NSString *state, NSString *reason)
{
    if (!path.length) return;
    @synchronized (NSBundle.class) {
        if (!HorosPluginLoadOutcomes) HorosPluginLoadOutcomes = [NSMutableDictionary new];
        HorosPluginLoadOutcomes[HorosPluginLoadOutcomeKey(path)] = @{ @"loadState":state, @"loadReason":reason };
    }
}

static inline NSDictionary *HorosPluginLoadOutcome(NSString *path, BOOL active)
{
    @synchronized (NSBundle.class) {
        NSDictionary *outcome = HorosPluginLoadOutcomes[HorosPluginLoadOutcomeKey(path)];
        if (!active) return @{
            @"loadState":NSLocalizedString(@"Installed", nil),
            @"loadReason":NSLocalizedString(@"This plugin is disabled. Enable it and restart IsiX DICOM Viewer to load it. Already loaded code remains in this process until restart.", nil)
        };
        if (outcome) return [[outcome retain] autorelease];
#ifdef MACAPPSTORE
        // The store package loads the plugins inside itself: it has no plugins
        // folder where two bundles could share a name, and reads no
        // DoNotLoad.txt. What keeps one of its plugins out is its switch.
        NSString *reason = NSLocalizedString(@"No successful load was recorded in this session. Restart IsiX DICOM Viewer; check protected mode and the plugin's switch in Plugin Manager if it remains unavailable.", nil);
#else
        NSString *reason = NSLocalizedString(@"No successful load was recorded in this session. Restart IsiX DICOM Viewer; check protected mode, duplicate plugins and DoNotLoad.txt if it remains unavailable.", nil);
#endif
        return @{ @"loadState":NSLocalizedString(@"Not loaded", nil), @"loadReason":reason };
    }
}
