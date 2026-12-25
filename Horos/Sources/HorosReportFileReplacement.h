#import <Foundation/Foundation.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <errno.h>
#include <limits.h>
#include <unistd.h>
#include <sys/stat.h>

// SR timestamps have coarser precision than filesystem dates. Content identity
// keeps an editor attached to the same file across an archive/import round trip.
static inline BOOL HorosReportsHaveSameContents(NSString *existing, NSString *incoming)
{
    if (!existing.length || !incoming.length) return NO;
    if ([existing hasPrefix:@"http://"] || [existing hasPrefix:@"https://"])
        return [existing isEqualToString:incoming];
    NSFileManager *manager = NSFileManager.defaultManager;
    NSString *leftType = [manager attributesOfItemAtPath:existing error:NULL].fileType;
    NSString *rightType = [manager attributesOfItemAtPath:incoming error:NULL].fileType;
    if (![leftType isEqualToString:rightType] ||
        (![leftType isEqualToString:NSFileTypeRegular] && ![leftType isEqualToString:NSFileTypeDirectory])) return NO;
    return [manager contentsEqualAtPath:existing andPath:incoming];
}

// The rename of `prepared` to a name that must be free, or its exchange with
// `destination`. exFAT and FAT can do neither in one step, and Mac OS Extended
// cannot exchange: there the original goes aside, beside `prepared`, and comes
// back when the new item cannot take its place. `keepsFolder` is set when it
// could not come back, so that its only copy is not deleted.
static inline int HorosPlacePreparedReport(const char *prepared, const char *destination, BOOL exists, BOOL *keepsFolder)
{
    if (renamex_np(prepared, destination, exists ? RENAME_SWAP : RENAME_EXCL) == 0) return 0;
    if (errno != ENOTSUP && errno != EINVAL) return errno;
    struct stat entry;
    char aside[PATH_MAX];
    if (exists) {
        if (snprintf(aside, sizeof(aside), "%s.original", prepared) >= (int)sizeof(aside)) return ENAMETOOLONG;
        if (rename(destination, aside) != 0) return errno;
    } else if (lstat(destination, &entry) == 0) return EEXIST;
    if (rename(prepared, destination) == 0) return 0;
    int code = errno;
    if (exists && rename(aside, destination) != 0) {
        *keepsFolder = YES;
        NSLog(@"The report could not be put back: it is now %s", aside);
    }
    return code;
}

// Prepare on the destination volume, then exchange names in one filesystem
// operation. This also supports nonempty document packages such as .pages.
static inline BOOL HorosReplaceReportFile(NSString *source, NSString *destination, NSError **error)
{
    NSFileManager *manager = NSFileManager.defaultManager;
    if (!source.length || !destination.length) {
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:EINVAL userInfo:nil];
        return NO;
    }
    NSString *pattern = [destination.stringByDeletingLastPathComponent stringByAppendingPathComponent:@".horos-report-replacement-XXXXXX"];
    char *buffer = strdup(pattern.fileSystemRepresentation);
    if (!buffer) return NO;
    char *created = mkdtemp(buffer);
    NSString *directory = created ? [manager stringWithFileSystemRepresentation:created length:strlen(created)] : nil;
    int creationError = errno;
    free(buffer);
    if (!directory) {
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:creationError userInfo:nil];
        return NO;
    }
    BOOL keepsFolder = NO;
    @try {
        NSString *prepared = [directory stringByAppendingPathComponent:@"report"];
        if (![manager copyItemAtPath:source toPath:prepared error:error]) return NO;
        NSDictionary *existing = [manager attributesOfItemAtPath:destination error:NULL];
        NSDictionary *replacement = [manager attributesOfItemAtPath:prepared error:NULL];
        // Plain files can use portable atomic rename even on volumes without swap.
        if ([existing.fileType isEqualToString:NSFileTypeRegular] &&
            [replacement.fileType isEqualToString:NSFileTypeRegular]) {
            if (rename(prepared.fileSystemRepresentation, destination.fileSystemRepresentation) == 0) return YES;
            if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
            return NO;
        }
        int code = HorosPlacePreparedReport(prepared.fileSystemRepresentation, destination.fileSystemRepresentation,
                                            existing != nil, &keepsFolder);
        if (code == 0) return YES;
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:code userInfo:nil];
        return NO;
    } @finally {
        if (!keepsFolder) [manager removeItemAtPath:directory error:NULL];
    }
}

// Render only a private copy; publish after every preparation step succeeds.
static inline BOOL HorosCreateReportFromTemplate(NSString *templatePath, NSString *destination,
    BOOL (^prepare)(NSString *, NSError **), NSError **error)
{
    NSFileManager *manager = NSFileManager.defaultManager;
    if (!templatePath.length || !destination.length || !prepare ||
        [[templatePath stringByResolvingSymlinksInPath] isEqualToString:[destination stringByResolvingSymlinksInPath]]) {
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:EINVAL userInfo:nil];
        return NO;
    }
    NSString *pattern = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [NSString stringWithFormat:@"horos-report-template-isix-p%d-XXXXXX", getpid()]];
    char *buffer = strdup(pattern.fileSystemRepresentation);
    if (!buffer) return NO;
    BOOL made = mkdtemp(buffer) != NULL;
    int creationError = errno;
    NSString *directory = made ? [manager stringWithFileSystemRepresentation:buffer length:strlen(buffer)] : nil;
    free(buffer);
    if (!directory) {
        if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:creationError userInfo:nil];
        return NO;
    }
    @try {
        NSString *name = templatePath.pathExtension.length ? [@"report" stringByAppendingPathExtension:templatePath.pathExtension] : @"report";
        NSString *prepared = [directory stringByAppendingPathComponent:name];
        if (![manager copyItemAtPath:templatePath toPath:prepared error:error]) return NO;
        if (!prepare(prepared, error)) return NO;
        return HorosReplaceReportFile(prepared, destination, error);
    } @catch (NSException *exception) {
        if (error) *error = [NSError errorWithDomain:@"HorosReportPreparation" code:1
            userInfo:@{NSLocalizedDescriptionKey: @"Report preparation failed."}];
        return NO;
    } @finally {
        [manager removeItemAtPath:directory error:NULL];
    }
}
