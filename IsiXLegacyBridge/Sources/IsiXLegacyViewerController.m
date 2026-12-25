//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

// Compiled with ARC (-fobjc-arc), whatever the plugin's own setting.
//
// The ROI lists are the legacy ones: one mutable array per image, which the
// plugin may add ROIs to or remove ROIs from. Before the lists are handed out
// again, when the viewer is updated and at the end of a command, the kit
// compares them with what it handed out last: a new ROI is created in the
// application, a missing one is removed, one put in the list of another image
// is made there, a changed one is updated; then the lists are read again from
// the application, unless nothing changed since they were, keeping the same
// objects for the same ROIs.

#import "IsiXLegacyBridgeInternal.h"

@interface IsiXLegacyViewerController () <IsiXLegacyControllerHooks>
@end

@implementation IsiXLegacyViewerController
{
    IsiXLegacyViewerSession *session;
    IsiXLegacyDCMView *imageView;
    NSMutableDictionary<NSNumber*, NSMutableArray*> *pixLists;
    NSMutableDictionary<NSNumber*, NSMutableArray*> *roiLists;
    /// Per phase, per image: the ROIs handed out last.
    NSMutableDictionary<NSNumber*, NSArray<NSArray*>*> *handedOut;
    /// Per phase: when its ROIs were read (IsiXLegacyROIChanges).
    NSMutableDictionary<NSNumber*, NSNumber*> *readAt;
}

+ (IsiXLegacyViewerController*) isixControllerForSession: (IsiXLegacyViewerSession*) s
{
    if (!s) return nil;
    if ([s.legacyController isKindOfClass: [IsiXLegacyViewerController class]]) return s.legacyController;
    IsiXLegacyViewerController *controller = [[IsiXLegacyViewerController alloc] init];
    controller->session = s;
    // The pane is a view: made on the main thread, whichever thread asks for the viewer.
    __block IsiXLegacyDCMView *pane = nil;
    if ([NSThread isMainThread]) pane = [[IsiXLegacyDCMView alloc] initWithIsiXController: controller];
    else dispatch_sync(dispatch_get_main_queue(), ^{ pane = [[IsiXLegacyDCMView alloc] initWithIsiXController: controller]; });
    controller->imageView = pane;
    controller->pixLists = [NSMutableDictionary dictionary];
    controller->roiLists = [NSMutableDictionary dictionary];
    controller->handedOut = [NSMutableDictionary dictionary];
    controller->readAt = [NSMutableDictionary dictionary];
    s.legacyController = controller;
    [[IsiXLegacyNotificationCenter defaultCenter] isixAddKitObserver: controller selector: @selector(isixROIChanged:) name: OsirixROIChangeNotification object: nil];
    return controller;
}

- (void) dealloc
{
    [[NSNotificationCenter defaultCenter] removeObserver: self];
}

/// The legacy application redrew a viewer when a plugin announced a ROI with
/// "roiChange". A plugin that adds ROIs from its own window, outside a
/// command, relies on it: a ROI of one of this viewer's lists that is not in
/// the viewer yet is pushed on the next turn of the run loop, once the plugin
/// has finished setting it up.
- (void) isixROIChanged: (NSNotification*) note
{
    IsiXLegacyROI *roi = note.object;
    if (![roi isKindOfClass: [IsiXLegacyROI class]] || roi.isixHostState) return;
    for (NSArray *lists in [roiLists allValues])
        for (NSArray *list in lists)
            if ([list indexOfObjectIdenticalTo: roi] != NSNotFound)
            {
                [NSObject cancelPreviousPerformRequestsWithTarget: self selector: @selector(needsDisplayUpdate) object: nil];
                [self performSelector: @selector(needsDisplayUpdate) withObject: nil afterDelay: 0];
                return;
            }
}

- (IsiXLegacyViewerSession*) isixSession { return session; }

- (NSString*) description
{
    return [NSString stringWithFormat: @"<ViewerController %@ %@>", session.identifier, session.seriesDescription ?: @""];
}

#pragma mark Viewers

+ (NSMutableArray*) getDisplayed2DViewers
{
    NSMutableArray *viewers = [NSMutableArray array];
    for (IsiXLegacyViewerSession *s in [IsiXLegacyViewerSession openSessions])
        [viewers addObject: [self isixControllerForSession: s]];
    return viewers;
}

+ (NSMutableArray*) get2DViewers { return [self getDisplayed2DViewers]; }

+ (IsiXLegacyViewerController*) frontMostDisplayed2DViewer
{
    return [self isixControllerForSession: [IsiXLegacyViewerSession frontmostSession]];
}

- (NSWindow*) window { return session.window; }

- (IsiXLegacyViewerController*) blendingController { return nil; }
- (IsiXLegacyViewerController*) blendedWindow { return nil; }

#pragma mark Images

- (IsiXLegacyDCMView*) imageView { return imageView; }

- (short) maxMovieIndex { return (short) MAX(session.phaseCount, 1); }
- (short) curMovieIndex { return (short) session.currentPhase; }
- (short) getNumberOfImages { return (short) session.sliceCount; }
- (void) setImageIndex: (long) i { [session setCurrentSlice: i]; }
- (void) setMovieIndex: (short) i { [session setCurrentPhase: i]; }

- (NSMutableArray*) pixList: (long) phase
{
    NSMutableArray *list = pixLists[@(phase)];
    if (list) return list;
    list = [NSMutableArray array];
    long count = session.sliceCount;
    for (long slice = 0; slice < count; slice++)
        [list addObject: [[IsiXLegacyDCMPix alloc] initWithIsiXSession: session slice: slice phase: phase]];
    pixLists[@(phase)] = list;
    return list;
}

- (NSMutableArray*) pixList { return [self pixList: self.curMovieIndex]; }

- (NSMutableArray*) fileList: (long) phase
{
    NSMutableArray *files = [NSMutableArray array], *infos = [NSMutableArray array];
    long count = [self pixList: phase].count;
    for (long index = 0; index < count; index++) [infos addObject: [session infoWithSlice: index phase: phase] ?: (id) [NSNull null]];
    // The database's images when the plugin reads the database.
    NSArray *images = [IsiXLegacyDicomImage isixImagesOfPhase: infos];
    for (long index = 0; index < count; index++)
    {
        if (images[index] != [NSNull null])
        {
            [files addObject: images[index]];
            continue;
        }
        NSMutableDictionary *file = [NSMutableDictionary dictionaryWithObjectsAndKeys: @(index), @"slice", @(phase), @"phase", nil];
        IsiXLegacyImageInfo *info = infos[index] == [NSNull null] ? nil : infos[index];
        if (info.sopInstanceUID) file[@"sopInstanceUID"] = info.sopInstanceUID;
        [files addObject: file];
    }
    return files;
}

- (NSMutableArray*) fileList { return [self fileList: self.curMovieIndex]; }

- (float*) volumePtr: (long) phase { return (float*) [session volumePixelsWithPhase: phase]; }
- (float*) volumePtr { return [self volumePtr: self.curMovieIndex]; }

- (BOOL) isDataVolumic
{
    NSArray *images = self.pixList;
    for (IsiXLegacyDCMPix *image in images)
        if (image.pwidth != [images[0] pwidth] || image.pheight != [images[0] pheight]) return NO;
    return images.count > 0;
}

- (float) curWW { return session.windowWidth; }
- (float) curWL { return session.windowCenter; }
- (void) setWL: (float) wl WW: (float) ww { [session setWindowWithCenter: wl width: ww]; }

- (id) startWaitWindow: (NSString*) message { return [[NSObject alloc] init]; }
- (id) startWaitProgressWindow: (NSString*) message :(long) max { return [[NSObject alloc] init]; }
- (void) waitIncrementBy: (id) waitWindow :(long) val {}
- (void) endWaitWindow: (id) waitWindow {}

#pragma mark ROI lists

/// The image of a phase whose list has the ROI now; NSNotFound for none.
- (NSUInteger) isixImageOfROI: (IsiXLegacyROI*) roi phase: (NSNumber*) phase
{
    NSArray<NSArray*> *lists = roiLists[phase];
    for (NSUInteger slice = 0; slice < lists.count; slice++)
        if ([lists[slice] indexOfObjectIdenticalTo: roi] != NSNotFound) return slice;
    return NSNotFound;
}

/// Makes the ROI on this image from what the plugin has of it, and only then
/// removes the one the application had, if any. When the application refuses,
/// which is the failure of the command, the ROI stays where it was.
- (void) isixMoveROI: (IsiXLegacyROI*) roi toSlice: (NSUInteger) slice phase: (long) phase
{
    IsiXLegacyROIState *former = roi.isixHostState;
    IsiXLegacyROIState *made = [session addROI: [roi isixWantedState] slice: (NSInteger) slice phase: phase];
    if (!made) return;
    [roi isixBindToSession: session state: made];
    if (former) [session removeROI: former];
}

/// Gives the application what the plugin changed in the lists of a phase. A
/// ROI that is no longer in the list of its image but in another one moved
/// there; one that is also in others stays, with a copy on each of these. YES
/// when the lists were as handed out, and the application took what changed in
/// their ROIs: they need no reading then.
- (BOOL) isixPushROIsOfPhase: (long) phase
{
    NSArray<NSMutableArray*> *lists = roiLists[@(phase)];
    NSArray<NSArray*> *previous = handedOut[@(phase)];
    BOOL same = lists && lists.count == previous.count, accepted = YES;
    for (NSUInteger slice = 0; same && slice < lists.count; slice++)
    {
        same = lists[slice].count == previous[slice].count;
        for (NSUInteger i = 0; same && i < lists[slice].count; i++) same = lists[slice][i] == previous[slice][i];
    }
    if (same)
    {
        for (NSArray *list in previous)
            for (IsiXLegacyROI *roi in list) if (![roi isixPush]) accepted = NO;
        return accepted;
    }

    // The image of each ROI as the lists were handed out: a stack turned since changes the application's numbers.
    NSMapTable<IsiXLegacyROI*, NSNumber*> *images = [NSMapTable mapTableWithKeyOptions: NSMapTableObjectPointerPersonality valueOptions: NSMapTableStrongMemory];
    for (NSUInteger slice = 0; slice < previous.count; slice++)
        for (IsiXLegacyROI *roi in previous[slice]) [images setObject: @(slice) forKey: roi];
    for (NSUInteger slice = 0; slice < lists.count; slice++)
    {
        NSArray *list = [lists[slice] copy];
        for (NSUInteger i = 0; i < list.count; i++)
        {
            IsiXLegacyROI *roi = list[i];
            if (![roi isKindOfClass: [IsiXLegacyROI class]] || [list indexOfObjectIdenticalTo: roi] != i) continue;
            IsiXLegacyROIState *state = roi.isixHostState;
            // Whether the plugin left the ROI on the image it is on; one of another viewer stays there.
            BOOL stays = state && roi.isixSession != session;
            if (state && !stays)
            {
                NSNumber *image = state.hostPhase == phase ? [images objectForKey: roi] ?: @(state.hostSlice) : nil;
                if (image && image.unsignedIntegerValue == slice)
                {
                    [roi isixPush];
                    continue;
                }
                stays = image ? image.unsignedIntegerValue < lists.count && [lists[image.unsignedIntegerValue] indexOfObjectIdenticalTo: roi] != NSNotFound
                              : [self isixImageOfROI: roi phase: @(state.hostPhase)] != NSNotFound;
            }
            if (stays) (void) [session addROI: [roi isixWantedState] slice: (NSInteger) slice phase: phase];
            else
            {
                [self isixMoveROI: roi toSlice: slice phase: phase];
                if (roi.isixHostState != state) [images setObject: @(slice) forKey: roi];
            }
        }
    }
    for (NSArray *list in previous)
        for (IsiXLegacyROI *roi in list)
        {
            if (!roi.isixHostState || roi.isixSession != session || roi.isixHostState.hostPhase != phase
                || [self isixImageOfROI: roi phase: @(phase)] != NSNotFound) continue;
            NSUInteger slice = NSNotFound;
            for (NSNumber *other in roiLists)
                if ((slice = [self isixImageOfROI: roi phase: other]) != NSNotFound)
                {
                    [self isixMoveROI: roi toSlice: slice phase: other.longValue];
                    break;
                }
            if (slice != NSNotFound) continue;
            [session removeROI: roi.isixHostState];
            [roi isixUnbind];
        }
    return NO;
}

/// Reads the ROIs of a phase again, keeping the objects of known ROIs.
- (void) isixPullROIsOfPhase: (long) phase
{
    NSMutableArray<NSMutableArray*> *lists = roiLists[@(phase)];
    if (!lists)
    {
        lists = [NSMutableArray array];
        roiLists[@(phase)] = lists;
    }
    NSArray *images = [self pixList: phase];
    long count = images.count;
    while ((long) lists.count < count) [lists addObject: [NSMutableArray array]];
    while ((long) lists.count > count) [lists removeLastObject];
    readAt[@(phase)] = @([IsiXLegacyROIChanges current]);
    NSMutableDictionary<NSString*, IsiXLegacyROI*> *known = [NSMutableDictionary dictionary];
    for (NSArray *all in @[lists, handedOut[@(phase)] ?: @[]])
        for (NSArray *list in all)
            for (IsiXLegacyROI *roi in list)
            {
                NSString *identifier = [roi isKindOfClass: [IsiXLegacyROI class]] ? roi.isixHostState.hostIdentifier : nil;
                if (identifier && !known[identifier]) known[identifier] = roi;
            }
    NSMutableArray *handed = [NSMutableArray arrayWithCapacity: count];
    for (long slice = 0; slice < count; slice++)
    {
        NSMutableArray *list = [NSMutableArray array];
        for (IsiXLegacyROIState *state in [session roisWithSlice: slice phase: phase])
        {
            IsiXLegacyROI *roi = known[state.hostIdentifier];
            if (roi) [roi isixAdoptHostState: state];
            else roi = [[IsiXLegacyROI alloc] initWithIsiXState: state session: session];
            IsiXLegacyDCMPix *image = images[slice];
            roi.pix = image;
            roi.curView = imageView;
            roi.pixelSpacingX = image.pixelSpacingX;
            roi.pixelSpacingY = image.pixelSpacingY;
            roi.imageOrigin = [IsiXLegacyDCMPix originCorrectedAccordingToOrientation: image];
            [list addObject: roi];
        }
        [lists[slice] setArray: list];
        [handed addObject: [list copy]];
    }
    handedOut[@(phase)] = handed;
}

/// Legacy plugins ask for the lists of the whole phase for each of its images:
/// they are read again only when they may be others.
- (NSMutableArray*) roiList: (long) phase
{
    BOOL unchanged = [self isixPushROIsOfPhase: phase];
    if (!unchanged || ![readAt[@(phase)] isEqual: @([IsiXLegacyROIChanges current])]) [self isixPullROIsOfPhase: phase];
    return roiLists[@(phase)];
}

- (NSMutableArray*) roiList { return [self roiList: self.curMovieIndex]; }

- (void) isixLegacyFlush
{
    for (NSNumber *phase in [roiLists allKeys])
    {
        [self isixPushROIsOfPhase: phase.longValue];
        [self isixPullROIsOfPhase: phase.longValue];
    }
    (void) [session commitChangedPixels];
}

- (void) isixLegacySeriesReplaced
{
    [pixLists removeAllObjects];
    [roiLists removeAllObjects];
    [handedOut removeAllObjects];
    [readAt removeAllObjects];
}

/// The images of the lists stay the same objects, which the plugin may hold;
/// the ROIs take the spacing of their image when the lists are read next.
- (void) isixLegacyGeometryReloaded
{
    for (NSArray *list in [pixLists allValues])
        for (IsiXLegacyDCMPix *image in list)
            if ([image isKindOfClass: [IsiXLegacyDCMPix class]]) [image isixReloadInfo];
    [readAt removeAllObjects];
}

- (void) needsDisplayUpdate
{
    [self isixLegacyFlush];
}

/// Every ROI of the phase shown, as the lists hold them now.
- (NSArray*) isixAllROIs
{
    NSMutableArray *all = [NSMutableArray array];
    for (NSArray *list in self.roiList) [all addObjectsFromArray: list];
    return all;
}

#pragma mark ROIs

- (IsiXLegacyMyPoint*) newPoint: (float) x :(float) y
{
    return [IsiXLegacyMyPoint point: NSMakePoint(x, y)];
}

- (IsiXLegacyROI*) newROI: (ToolMode) type
{
    IsiXLegacyDCMPix *image = imageView.curDCM;
    IsiXLegacyROI *roi = [[IsiXLegacyROI alloc] initWithType: type :image.pixelSpacingX :image.pixelSpacingY
                                                            :[IsiXLegacyDCMPix originCorrectedAccordingToOrientation: image]];
    roi.pix = image;
    roi.curView = imageView;
    return roi;
}

- (void) selectROI: (IsiXLegacyROI*) roi deselectingOther: (BOOL) deselectOther
{
    if (deselectOther)
        for (IsiXLegacyROI *other in [self isixAllROIs])
            if (other != roi && other.ROImode != ROI_sleep) other.ROImode = ROI_sleep;
    roi.ROImode = ROI_selected;
}

- (void) deselectAllROIs
{
    for (IsiXLegacyROI *roi in [self isixAllROIs])
        if (roi.ROImode != ROI_sleep) roi.ROImode = ROI_sleep;
}

- (void) deleteROI: (IsiXLegacyROI*) roi
{
    for (NSMutableArray *lists in [roiLists allValues])
        for (NSMutableArray *list in lists) [list removeObjectIdenticalTo: roi];
    if (roi.isixHostState) [session removeROI: roi.isixHostState];
    [roi isixUnbind];
}

- (BOOL) containsROI: (IsiXLegacyROI*) roi
{
    return [[self isixAllROIs] indexOfObjectIdenticalTo: roi] != NSNotFound;
}

- (NSMutableArray*) roisWithName: (NSString*) roiName
{
    NSMutableArray *found = [NSMutableArray array];
    for (IsiXLegacyROI *roi in [self isixAllROIs])
        if ([roi.name isEqualToString: roiName]) [found addObject: roi];
    return found;
}

- (void) deleteSeriesROIwithName: (NSString*) roiName
{
    for (IsiXLegacyROI *roi in [self roisWithName: roiName]) [self deleteROI: roi];
}

- (void) renameSeriesROIwithName: (NSString*) oldName newName: (NSString*) newName
{
    for (IsiXLegacyROI *roi in [self roisWithName: oldName]) roi.name = newName;
}

#pragma mark Events of the viewer

/// The kit's ROI of the application's ROI `identifier`, among the lists read.
- (IsiXLegacyROI*) isixKnownROI: (NSString*) identifier
{
    for (NSArray *lists in [roiLists allValues])
        for (NSArray *list in lists)
            for (IsiXLegacyROI *roi in list)
                if ([roi isKindOfClass: [IsiXLegacyROI class]] && [roi.isixHostState.hostIdentifier isEqualToString: identifier]) return roi;
    return nil;
}

- (void) isixROIEvent: (NSString*) identifier change: (NSString*) change
{
    IsiXLegacyNotificationCenter *center = [IsiXLegacyNotificationCenter defaultCenter];
    IsiXLegacyROI *roi = [self isixKnownROI: identifier];
    if ([change isEqualToString: @"removed"])
    {
        // Gone from the application: unbound first, so that the next push
        // does not ask the application to remove it again.
        if (!roi) return;
        [roi isixUnbind];
        for (NSMutableArray *lists in [roiLists allValues])
            for (NSMutableArray *list in lists) [list removeObjectIdenticalTo: roi];
        [center postNotificationName: OsirixRemoveROINotification object: roi];
        return;
    }
    if (roi)
    {
        // Only the ROI's own image is read again.
        IsiXLegacyROIState *known = roi.isixHostState;
        for (IsiXLegacyROIState *state in [session roisWithSlice: known.hostSlice phase: known.hostPhase])
            if ([state isSameROIAs: known]) { [roi isixAdoptHostState: state]; break; }
    }
    else
    {
        [self isixPullROIsOfPhase: self.curMovieIndex];
        roi = [self isixKnownROI: identifier];
    }
    if (!roi) return;
    if ([change isEqualToString: @"added"])
    {
        long slice = roi.isixHostState.hostSlice;
        [center postNotificationName: OsirixAddROINotification object: imageView
                            userInfo: @{@"ROI": roi, @"sliceNumber": @(slice)}];
    }
    else if ([change isEqualToString: @"selected"])
        [center postNotificationName: OsirixROISelectedNotification object: roi];
    else
        [center postNotificationName: OsirixROIChangeNotification object: roi];
}

#pragma mark New viewers

- (IsiXLegacyViewerController*) newWindow: (NSMutableArray*) newPixList :(NSMutableArray*) newFileList :(NSData*) volumeData
{
    NSMutableArray *slices = [NSMutableArray array], *phases = [NSMutableArray array], *pixels = [NSMutableArray array];
    for (IsiXLegacyDCMPix *image in newPixList)
    {
        if (![image isKindOfClass: [IsiXLegacyDCMPix class]] || image.isixSourceSession != session || !image.fImage) return nil;
        [slices addObject: @(image.isixSourceSlice)];
        [phases addObject: @(image.isixSourcePhase)];
        [pixels addObject: [NSValue valueWithPointer: image.fImage]];
    }
    return [IsiXLegacyViewerController isixControllerForSession:
            [session openDerivedSeriesWithSlices: slices phases: phases pixels: pixels]];
}

@end
