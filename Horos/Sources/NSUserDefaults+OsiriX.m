/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation,  version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE.  See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos.  If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program:   OsiriX
  Copyright (c) OsiriX Team
  All rights reserved.
  Distributed under GNU - LGPL
  
  See http://www.osirix-viewer.com/copyright.html for details.
     This software is distributed WITHOUT ANY WARRANTY; without even
     the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
     PURPOSE.
 ============================================================================*/

#import "NSUserDefaults+OsiriX.h"
#import "NSUserDefaultsController+OsiriX.h"
#import "N2Shell.h"
#import <Foundation/Foundation.h>
#import "NSScreen+N2.h"
#import "IsiXImaging-Swift.h"


@implementation NSUserDefaults (OsiriX)

#pragma mark General

-(BOOL)hasArgumentOverrideForKey:(NSString*)key {
    return [[self volatileDomainForName:NSArgumentDomain] objectForKey:key] != nil;
}


__attribute__((used)) NSString* const OsirixDateTimeFormatDefaultsKey = @"DBDateFormat2";

+(NSString*)dateTimeFormat {
	NSString* r = [NSUserDefaultsController.sharedUserDefaultsController stringForKey:OsirixDateTimeFormatDefaultsKey];
	if (!r) r = [[[[NSDateFormatter alloc] init] autorelease] dateFormat];
	return r;
}

+(NSDateFormatter*)dateTimeFormatter {
	static NSDateFormatter* formatter = NULL;
	if (!formatter)
		formatter = [[NSDateFormatter alloc] init];
	
	if (![formatter.dateFormat isEqual:[self dateTimeFormat]])
		formatter.dateFormat = [self dateTimeFormat];
	
	return formatter;
}

+(NSString*)formatDateTime:(NSDate*)date {
	return [self.dateTimeFormatter stringFromDate:date];
}

__attribute__((used)) NSString* const OsirixDateFormatDefaultsKey = @"DBDateOfBirthFormat2";

+(NSString*)dateFormat {
	NSString* r = [NSUserDefaultsController.sharedUserDefaultsController stringForKey:OsirixDateFormatDefaultsKey];
	if (!r) r = [[[[NSDateFormatter alloc] init] autorelease] dateFormat];
	return r;
}

+(NSDateFormatter*)dateFormatter {
	static NSDateFormatter* formatter = NULL;
	if (!formatter)
		formatter = [[NSDateFormatter alloc] init];
	
	if (![formatter.dateFormat isEqual: [self dateFormat]])
		formatter.dateFormat = [self dateFormat];
	
	return formatter;
}

+(NSString*)formatDate:(NSDate*)date {
	return [self.dateFormatter stringFromDate:date];
}

__attribute__((used)) NSString* const OsirixCanActivateDefaultDatabaseOnlyDefaultsKey = @"addNewIncomingFilesToDefaultDBOnly";

+(BOOL)canActivateOnlyDefaultDatabase {
	return [self.standardUserDefaults boolForKey:OsirixCanActivateDefaultDatabaseOnlyDefaultsKey];
}

+(BOOL)canActivateAnyLocalDatabase {
	return !self.canActivateOnlyDefaultDatabase;
}

#ifdef OSIRIX_VIEWER

__attribute__((used)) NSString* const O2NonViewerScreensDefaultsKey = @"NonViewerScreens";
// The same screens by the lasting identity of their displays, which is what decides
// (IsiXViewerScreenExclusions): the numbers of the list above change between sessions.
static NSString* const NonViewerScreenIdentitiesDefaultsKey = @"NonViewerScreenIdentities";

// Writes the record of the excluded screens, and the list of their numbers for who reads it.
-(void)setNonViewerScreensRecord:(NSDictionary*)record {
    NSArray* numbers = [IsiXViewerScreenExclusions numbersOfRecord:record];
    // The list first: whoever is told of it and reads the two takes it by the numbers of now.
    // One imposed by a profile or given at launch stays, and writing it at every read would only notify.
    if (![numbers isEqual:[self arrayForKey:O2NonViewerScreensDefaultsKey]]
        && ![self objectIsForcedForKey:O2NonViewerScreensDefaultsKey] && ![self hasArgumentOverrideForKey:O2NonViewerScreensDefaultsKey])
        [self setObject:numbers forKey:O2NonViewerScreensDefaultsKey];
    if (![record isEqual:[self dictionaryForKey:NonViewerScreenIdentitiesDefaultsKey]])
        [self setObject:record forKey:NonViewerScreenIdentitiesDefaultsKey];
}

-(NSArray*)screensNotUsedForViewers {
    NSArray* nonIDs = [self arrayForKey:O2NonViewerScreensDefaultsKey];
    
    if (!nonIDs) { // the array doesn't exist, consider the ReserveScreenForDB default
        NSMutableArray* mnonIDs = [NSMutableArray array];
        
        switch ([self integerForKey:@"ReserveScreenForDB"]) {
            case 0: // all screens are used, the exclusion list is empty
                break;
            case 1: // all except DB, all screens are used but the tiling algorithm must consider the ReserveScreenForDB default and exclude the screen where the database currently is
                break;
            case 2: // main screen only
                for (NSScreen* screen in [NSScreen screens])
                    if (screen != [NSScreen mainScreen])
                        [mnonIDs addObject:[NSNumber numberWithUnsignedInteger:[screen screenNumber]]];
                [self setInteger:0 forKey:@"ReserveScreenForDB"];
                break;
        }
        
        [self setObject:mnonIDs forKey:O2NonViewerScreensDefaultsKey];
        
        nonIDs = mnonIDs;
    }
    
    NSMutableDictionary* connected = [NSMutableDictionary dictionary];
    for (NSScreen* screen in [NSScreen screens])
        [connected setObject:[NSNumber numberWithUnsignedInteger:[screen screenNumber]] forKey:[screen isix_displayIdentity]];

    NSDictionary* record = [IsiXViewerScreenExclusions recordFromStored:[self dictionaryForKey:NonViewerScreenIdentitiesDefaultsKey] numbers:nonIDs connected:connected];
    [self setNonViewerScreensRecord:record];

    NSMutableArray* screens = [NSMutableArray array];
    for (NSScreen* screen in [NSScreen screens])
        if ([record objectForKey:[screen isix_displayIdentity]])
            [screens addObject:screen];
    
    return screens;
}

-(NSArray*)screensUsedForViewers {
    NSMutableArray* screens = [[[NSScreen screens] mutableCopy] autorelease];
    for (NSScreen* screen in [self screensNotUsedForViewers])
        [screens removeObject:screen];
    return screens;
}

-(BOOL)screenIsUsedForViewers:(NSScreen*)screen {
    return [[self screensUsedForViewers] containsObject:screen];
}

-(void)screen:(NSScreen*)screen setIsUsedForViewers:(BOOL)flag {
    if (!screen || flag == [self screenIsUsedForViewers:screen])
        return;

    // As the question above left it.
    NSMutableDictionary* record = [[[self dictionaryForKey:NonViewerScreenIdentitiesDefaultsKey] mutableCopy] autorelease];
    [record setValue:flag ? nil : [NSNumber numberWithUnsignedInteger:[screen screenNumber]] forKey:[screen isix_displayIdentity]];
    [self setNonViewerScreensRecord:record];
}


#endif

#pragma mark Bonjour Sharing

__attribute__((used)) NSString* const OsirixBonjourSharingIsActiveDefaultsKey = @"bonjourSharing";
// The name of this key in the Horos and OsiriX plugin SDK, for the plugins built for it.
__attribute__((used)) NSString* const OsirixBonjourSharingActiveFlagDefaultsKey = @"bonjourSharing";
+(BOOL)bonjourSharingIsActive {
	return [NSUserDefaultsController.sharedUserDefaultsController boolForKey:OsirixBonjourSharingIsActiveDefaultsKey];
}

__attribute__((used)) NSString* const OsirixBonjourSharingNameDefaultsKey = @"bonjourServiceName";
+(NSString*)bonjourSharingName {
	NSString* r = [NSUserDefaultsController.sharedUserDefaultsController stringForKey:OsirixBonjourSharingNameDefaultsKey];
	if (!r) r = [self defaultBonjourSharingName];
	return r;
}
+(NSString*)defaultBonjourSharingName {
	char s[_POSIX_HOST_NAME_MAX+1];
	gethostname(s, _POSIX_HOST_NAME_MAX);
	
	NSString* r = [NSString stringWithUTF8String:s];
	
	NSRange range = [r rangeOfString: @"."];
	if (range.location != NSNotFound)
		r = [r substringToIndex:range.location];
	
	return r;
}

__attribute__((used)) NSString* const OsirixBonjourSharingIsPasswordProtectedDefaultsKey = @"bonjourPasswordProtected";
// The name of this key in the Horos and OsiriX plugin SDK, for the plugins built for it.
__attribute__((used)) NSString* const OsirixBonjourSharingPasswordFlagDefaultsKey = @"bonjourPasswordProtected";
+(BOOL)bonjourSharingIsPasswordProtected {
	return [NSUserDefaultsController.sharedUserDefaultsController boolForKey:OsirixBonjourSharingIsPasswordProtectedDefaultsKey];
}

__attribute__((used)) NSString* const OsirixBonjourSharingPasswordDefaultsKey = @"bonjourPassword";
+(NSString*)bonjourSharingPassword {
	return self.bonjourSharingIsPasswordProtected? [NSUserDefaultsController.sharedUserDefaultsController stringForKey:OsirixBonjourSharingPasswordDefaultsKey] : NULL;
}

#pragma mark Web Portal

__attribute__((used)) NSString* const OsirixWebPortalEnabledDefaultsKey = @"httpWebServer";
+(BOOL)webPortalEnabled {
	#ifdef OSIRIX_LIGHT
	return NO;
	#else
	return [NSUserDefaultsController.sharedUserDefaultsController boolForKey:OsirixWebPortalEnabledDefaultsKey];
	#endif
}

__attribute__((used)) NSString* const OsirixWebPortalAddressDefaultsKey = @"webServerAddress";
+(NSString*)webPortalAddress {
	NSString* r = [NSUserDefaultsController.sharedUserDefaultsController stringForKey:OsirixWebPortalAddressDefaultsKey];
	if (!r.length) r = self.defaultWebPortalAddress;
	return r;
}
+(NSString*)defaultWebPortalAddress {
	return N2Shell.hostname;
}

__attribute__((used)) NSString* const OsirixWebPortalPortNumberDefaultsKey = @"httpWebServerPort";
+(NSInteger)webPortalPortNumber {
	NSInteger r = [NSUserDefaultsController.sharedUserDefaultsController integerForKey:OsirixWebPortalPortNumberDefaultsKey];
	if (!r) r = self.defaultWebPortalPortNumber;
	return r;
}
+(NSInteger)defaultWebPortalPortNumber {
	return 3333;
}

__attribute__((used)) NSString* const OsirixWebPortalUsesSSLDefaultsKey = @"encryptedWebServer";
+(BOOL)webPortalUsesSSL {
	return [NSUserDefaultsController.sharedUserDefaultsController boolForKey:OsirixWebPortalUsesSSLDefaultsKey];
}

__attribute__((used)) NSString* const OsirixWebPortalUsesWeasisDefaultsKey = @"WebServerUsesWeasis";
// The name of this key in the Horos and OsiriX plugin SDK, for the plugins built for it.
__attribute__((used)) NSString* const OsirixWebServerUsesWeasisDefaultsKey = @"WebServerUsesWeasis";
+(BOOL)webPortalUsesWeasis {
	return [NSUserDefaultsController.sharedUserDefaultsController boolForKey:OsirixWebPortalUsesWeasisDefaultsKey];
}

__attribute__((used)) NSString* const OsirixWadoServiceEnabledDefaultsKey = @"wadoServer";
// The name of this key in the Horos and OsiriX plugin SDK, for the plugins built for it.
__attribute__((used)) NSString* const OsirixWadoServerActiveDefaultsKey = @"wadoServer";
+(BOOL)wadoServiceEnabled {
	return [NSUserDefaultsController.sharedUserDefaultsController boolForKey:OsirixWadoServiceEnabledDefaultsKey];
}

__attribute__((used)) NSString* const OsirixWebPortalPrefersFlashDefaultsKey = @"WebServerPrefersFlash";
// The name of this key in the Horos and OsiriX plugin SDK, for the plugins built for it.
__attribute__((used)) NSString* const OsirixWebServerPrefersFlashDefaultsKey = @"WebServerPrefersFlash";

+(BOOL)webPortalPrefersFlash {
	return [NSUserDefaultsController.sharedUserDefaultsController boolForKey:OsirixWebPortalPrefersFlashDefaultsKey];
}

__attribute__((used)) NSString* const OsirixWebPortalPrefersCustomWebPagesKey = @"customWebPages";
// The name of this key in the Horos and OsiriX plugin SDK, for the plugins built for it.
__attribute__((used)) NSString* const OsirixWebServerPrefersCustomWebPagesKey = @"customWebPages";
+(BOOL)webPortalPrefersCustomWebPages {
	return [NSUserDefaultsController.sharedUserDefaultsController boolForKey:OsirixWebPortalPrefersCustomWebPagesKey];
}

__attribute__((used)) NSString* const OsirixWebPortalNotificationsEnabledDefaultsKey = @"notificationsEmails";
+(BOOL)webPortalNotificationsEnabled {
	return [NSUserDefaultsController.sharedUserDefaultsController boolForKey:OsirixWebPortalNotificationsEnabledDefaultsKey];
}

__attribute__((used)) NSString* const OsirixWebPortalNotificationsIntervalDefaultsKey = @"notificationsEmailsInterval";
+(NSInteger)webPortalNotificationsInterval {
	return [NSUserDefaultsController.sharedUserDefaultsController integerForKey:OsirixWebPortalNotificationsIntervalDefaultsKey];
}

__attribute__((used)) NSString* const OsirixWebPortalRequiresAuthenticationDefaultsKey = @"passwordWebServer";
+(BOOL)webPortalRequiresAuthentication {
	return [NSUserDefaultsController.sharedUserDefaultsController boolForKey:OsirixWebPortalRequiresAuthenticationDefaultsKey];
}

__attribute__((used)) NSString* const OsirixWebPortalUsersCanRestorePasswordDefaultsKey = @"restorePasswordWebServer";
+(BOOL)webPortalUsersCanRestorePassword {
	return [NSUserDefaultsController.sharedUserDefaultsController boolForKey:OsirixWebPortalUsersCanRestorePasswordDefaultsKey];
}

// MARK: DICOM Communications

+ (NSString*)defaultAETitle;
{
	if ([[NSUserDefaults standardUserDefaults] boolForKey:@"STORESCPTLS"])
	{
		if ([[NSUserDefaults standardUserDefaults] boolForKey:@"STORESCP"]
			&& ![[NSUserDefaults standardUserDefaults] boolForKey:@"TLSStoreSCPAETITLEIsDefaultAET"])
		{
			return [[NSUserDefaults standardUserDefaults] stringForKey:@"AETITLE"];
		}
		return [[NSUserDefaults standardUserDefaults] stringForKey:@"TLSStoreSCPAETITLE"];
	}
	return [[NSUserDefaults standardUserDefaults] stringForKey:@"AETITLE"];
}

+ (int)defaultAEPort;
{
	if ([[NSUserDefaults standardUserDefaults] boolForKey:@"STORESCPTLS"])
	{
		if ([[NSUserDefaults standardUserDefaults] boolForKey:@"STORESCP"]
			&& ![[NSUserDefaults standardUserDefaults] boolForKey:@"TLSStoreSCPAETITLEIsDefaultAET"])
		{
			return [[[NSUserDefaults standardUserDefaults] stringForKey:@"AEPORT"] intValue];
		}
		return [[[NSUserDefaults standardUserDefaults] stringForKey:@"TLSStoreSCPAEPORT"] intValue];
	}
	return [[[NSUserDefaults standardUserDefaults] stringForKey:@"AEPORT"] intValue];
}

@end
