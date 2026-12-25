//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

// A legacy plugin written the way Horos plugins were, for the kit's test: it
// goes through the core of IsiXLegacyBridge and writes what it saw to the
// property list named by ISIX_LEGACY_PROBE_OUTPUT. The test compiles it with
// manual reference counting and with ARC.

#import <Foundation/Foundation.h>
#import "PluginFilter.h"

/// An image of the plugin's own that counts how often its pixels are asked for.
@interface KitProbeCountingPix : DCMPix
{
@public
    int asked;
    BOOL colour;
}
@end

@implementation KitProbeCountingPix
- (float*) fImage { asked++; return [super fImage]; }
- (BOOL) isRGB { return colour; }
@end

@interface KitProbeFilter : PluginFilter
{
    // The images of the first command, kept as a plugin with a window keeps them.
    NSArray *held;
    int again, unmeasurable, moves;
}
@end

@implementation KitProbeFilter

#if __has_feature(objc_arc)
#define PROBE_RELEASE(object)
#else
#define PROBE_RELEASE(object) [object release]
#endif

- (void) write: (NSDictionary*) report suffix: (NSString*) suffix
{
    NSString *path = [[[NSProcessInfo processInfo] environment] objectForKey: @"ISIX_LEGACY_PROBE_OUTPUT"];
    if (path) [report writeToFile: [path stringByAppendingFormat: @"-%d%@.plist", __has_feature(objc_arc) ? 1 : 0, suffix] atomically: YES];
}

/// The area of a ROI and the number of pixels inside it.
- (NSArray*) measure: (ROI*) roi on: (DCMPix*) pix
{
    long count = 0;
    free([pix getROIValue: &count :roi :NULL]);
    return @[@([roi roiArea]), @(count)];
}

/// How often the pixels of a gray and of a colour image of size x size are
/// asked for by reading the values of a rectangle and by drawing the image in
/// a view, with the values read in its first row.
- (NSArray*) askedForImagesOf: (int) size
{
    NSMutableArray *asked = [NSMutableArray array];
    NSMutableData *samples = [NSMutableData dataWithLength: (NSUInteger) size * size * 4];
    for (int colour = 0; colour < 2; colour++)
    {
        for (int i = 0; i < size * size; i++)
        {
            unsigned char *argb = (unsigned char*) [samples mutableBytes] + i * 4;
            if (colour) { argb[0] = 255; argb[1] = i % 100; argb[2] = 7; argb[3] = 20; }
            else ((float*) [samples mutableBytes])[i] = i;
        }
        KitProbeCountingPix *pix = [[KitProbeCountingPix alloc] init];
        pix->colour = colour;
        [pix setPwidth: size];
        [pix setPheight: size];
        [pix setfImage: (float*) [samples mutableBytes]];
        ROI *rectangle = [[ROI alloc] initWithType: tROI :1 :1 :NSMakePoint(0, 0)];
        [rectangle setROIRect: NSMakeRect(1, 0, size - 2, size)];
        pix->asked = 0;
        long count = 0;
        float *values = [pix getROIValue: &count :rectangle :NULL];
        int byValues = pix->asked;
        NSArray *first = @[@(values[0]), @(values[1]), @(count)];
        free(values);
        DCMView *view = [[DCMView alloc] initWithFrame: NSMakeRect(0, 0, 16, 16) imageRows: size imageColumns: size];
        [view setPixels: [NSMutableArray arrayWithObject: pix] files: nil rois: nil firstImage: 0 level: 0 reset: NO];
        [view setWLWW: 10 :20];
        pix->asked = 0;
        BOOL drawn = [view nsimage] != nil;
        [asked addObject: @{@"byValues": @(byValues), @"byDrawing": @(pix->asked), @"drawn": @(drawn), @"values": first}];
        PROBE_RELEASE(view);
        PROBE_RELEASE(rectangle);
        PROBE_RELEASE(pix);
    }
    return asked;
}

/// ROIs of the plugin that are in no viewer: a mask of five pixels, a closed
/// polygon of eight points and a rectangle turned by 90 degrees.
- (NSArray*) madeOn: (DCMPix*) pix
{
    unsigned char mask[6] = {1, 0, 1, 1, 1, 1};
    ROI *brush = [[ROI alloc] initWithTexture: mask textWidth: 3 textHeight: 2 textName: @"brush" positionX: 1 positionY: 1
                                     spacingX: [pix pixelSpacingX] spacingY: [pix pixelSpacingY] imageOrigin: NSMakePoint(0, 0)];
    ROI *polygon = [[ROI alloc] initWithType: tCPolygon :[pix pixelSpacingX] :[pix pixelSpacingY] :NSMakePoint(0, 0)];
    for (int i = 0; i < 8; i++) [polygon addPoint: NSMakePoint(80.5 + 60 * cos(M_PI * i / 4), 50.5 + 28 * sin(M_PI * i / 4))];
    ROI *turned = [[ROI alloc] initWithType: tROI :[pix pixelSpacingX] :[pix pixelSpacingY] :NSMakePoint(0, 0)];
    [turned setROIRect: NSMakeRect(40.5, 40.5, 20, 10)];
    [turned rotate: 90 :NSMakePoint(40.5, 40.5)];
    NSArray *made = @[[self measure: brush on: pix], [self measure: polygon on: pix], [self measure: turned on: pix]];
    PROBE_RELEASE(brush);
    PROBE_RELEASE(polygon);
    PROBE_RELEASE(turned);
    return made;
}

/// Mean, total, deviation, minimum and maximum of a ROI on an image.
- (NSArray*) statisticsOf: (ROI*) roi on: (DCMPix*) pix
{
    float mean = -1, total = -1, deviation = -1, low = -1, high = -1;
    [pix computeROI: roi :&mean :&total :&deviation :&low :&high];
    return @[@(mean), @(total), @(deviation), @(low), @(high)];
}

/// What the application measures and what the kit does: a rectangle of a viewer
/// and one like it in no viewer, on the viewer's image, on copies of it and on
/// pixels changed and put back.
- (void) measure: (ROI*) roi inViewerOn: (DCMPix*) pix into: (NSMutableDictionary*) report
{
    ROI *own = [[ROI alloc] initWithType: tROI :[pix pixelSpacingX] :[pix pixelSpacingY] :NSMakePoint(0, 0)];
    [own setROIRect: [roi rect]];
    report[@"ownROI"] = [self statisticsOf: own on: pix];
    report[@"viewerROI"] = [self statisticsOf: roi on: pix];
    DCMPix *copy = [pix copy];
    report[@"viewerROIOnCopy"] = [self statisticsOf: roi on: copy];
    float samples[24];
    for (int i = 0; i < 24; i++) samples[i] = i;
    [copy setfImage: samples];
    report[@"viewerROIOnOwnPixels"] = [self statisticsOf: roi on: copy];
    [own setPix: copy];
    report[@"ownROIMean"] = @[@([own mean]), @([own min]), @([own max])];
    float *pixels = [pix fImage], before = pixels[7];
    pixels[7] = 79;
    report[@"viewerROIOnChangedPixels"] = [self statisticsOf: roi on: pix];
    report[@"viewerROIMeanOnChangedPixels"] = @([roi mean]);
    pixels[7] = before;
    report[@"viewerROIMeanAfter"] = @([roi mean]);
    PROBE_RELEASE(copy);
    PROBE_RELEASE(own);
}

/// The third command, run three times: a ROI off the image, a length ROI and
/// a ROI without an image, none of which can be measured.
- (void) measureUnmeasurable
{
    DCMPix *pix = [[viewerController pixList] objectAtIndex: 0];
    ROI *roi = [[ROI alloc] initWithType: unmeasurable == 1 ? tMesure : tROI :1 :1 :NSMakePoint(0, 0)];
    [roi setName: [NSString stringWithFormat: @"unmeasurable %d", unmeasurable]];
    [roi setROIRect: NSMakeRect(500, 500, 3, 2)];
    [roi addPoint: NSMakePoint(1, 1)];
    [roi addPoint: NSMakePoint(3, 3)];
    if (unmeasurable++ == 2) (void) [roi mean];
    else (void) [self statisticsOf: roi on: pix];
    PROBE_RELEASE(roi);
}

/// The second command: what each image and each ROI of the viewer says now,
/// read from the images the first command kept.
- (void) readAgain
{
    NSArray *pixList = [viewerController pixList], *files = [viewerController fileList], *rois = [viewerController roiList];
    NSMutableArray *images = [NSMutableArray array], *outlines = [NSMutableArray array];
    for (NSUInteger i = 0; i < pixList.count; i++)
    {
        // Another viewer has images of its own.
        DCMPix *pix = held.count == pixList.count ? [held objectAtIndex: i] : [pixList objectAtIndex: i];
        [images addObject: @{@"same": @(pix == [pixList objectAtIndex: i]), @"first": @([pix fImage][0]), @"middle": @([pix fullwl]),
                             @"spacing": @[@([pix pixelSpacingX]), @([pix pixelSpacingY])],
                             @"origin": @[@([pix originX]), @([pix originY]), @([pix originZ])], @"location": @([pix sliceLocation]),
                             @"uid": [[files objectAtIndex: i] objectForKey: @"sopInstanceUID"]}];
        for (ROI *roi in [rois objectAtIndex: i])
        {
            NSArray *shown = [self measure: roi on: pix];
            // The viewer's smoothing turned off, for this process only.
            NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
            NSDictionary *arguments = [defaults volatileDomainForName: NSArgumentDomain];
            [defaults setVolatileDomain: @{@"splineForROI": @NO} forName: NSArgumentDomain];
            NSArray *clicked = [self measure: roi on: pix];
            [defaults setVolatileDomain: arguments forName: NSArgumentDomain];
            [outlines addObject: @{@"name": [roi name], @"image": @(i), @"area": [shown objectAtIndex: 0], @"type": @([roi type]),
                                   @"shown": shown, @"clicked": clicked}];
        }
    }
    // A thickness of the plugin's own stays, while the application's does not change.
    double thickness = [[held objectAtIndex: 0] sliceThickness];
    if (again == 0) [[held objectAtIndex: 0] setSliceThickness: 7];
    [self write: @{@"images": images, @"rois": outlines, @"thickness": @(thickness),
                    @"made": [self madeOn: [pixList objectAtIndex: 0]]} suffix: [NSString stringWithFormat: @"-again%d", again++]];
}

/// The fourth command, run once for each way in which a plugin moves the ROI
/// of a viewer from an image to another, or puts it on several, through the
/// lists alone.
- (void) moveROI
{
    int way = moves++;
    if (way >= 10)
    {
        // Between two times: from the first to the second, and back.
        NSMutableArray *first = [viewerController roiList: 0], *second = [viewerController roiList: 1];
        BOOL back = [[second objectAtIndex: 2] count] > 0;
        NSMutableArray *source = [(back ? second : first) objectAtIndex: 2], *target = [(back ? first : second) objectAtIndex: 1];
        [target addObject: [source objectAtIndex: 0]];
        [source removeAllObjects];
        [viewerController needsDisplayUpdate];
        return;
    }
    NSMutableArray *lists = [viewerController roiList];
    if (way == 7)
    {
        // A new ROI, the same object on every image.
        ROI *made = [viewerController newROI: tROI];
        [made setROIRect: NSMakeRect(1.5, 1.5, 3, 2)];
        [made setName: @"moved"];
        for (NSMutableArray *list in lists) [list addObject: made];
        [viewerController needsDisplayUpdate];
        return;
    }
    NSUInteger from = 0;
    while ([[lists objectAtIndex: from] count] == 0) from++;
    ROI *roi = [[lists objectAtIndex: from] objectAtIndex: 0];
    NSArray *kept = [NSArray arrayWithObject: roi];
    NSUInteger to = 3 - from;
    switch (way < 6 ? way / 2 : way)
    {
        case 1: // The lists asked for at each step, first added.
            [[[viewerController roiList] objectAtIndex: to] addObject: roi];
            [[[viewerController roiList] objectAtIndex: from] removeObjectIdenticalTo: roi];
            break;
        case 2: // The same, first removed.
            [[[viewerController roiList] objectAtIndex: from] removeObjectIdenticalTo: roi];
            [[[viewerController roiList] objectAtIndex: to] addObject: [kept objectAtIndex: 0]];
            break;
        case 6: // On every image.
            for (NSMutableArray *list in lists) if ([list count] == 0) [list addObject: roi];
            break;
        default: // The lists asked for once.
            [[lists objectAtIndex: to] addObject: roi];
            [[lists objectAtIndex: from] removeObjectIdenticalTo: roi];
    }
    [viewerController needsDisplayUpdate];
}

/// The fifth command: the ROIs of each image, asked for as legacy plugins did,
/// and once more later, as from a window of the plugin.
- (void) goThroughROIs
{
    NSUInteger images = [[viewerController pixList] count], found = 0;
    [viewerController roiList];
    CFAbsoluteTime start = CFAbsoluteTimeGetCurrent();
    for (NSUInteger i = 0; i < images; i++) found += [[[viewerController roiList] objectAtIndex: i] count];
    double seconds = CFAbsoluteTimeGetCurrent() - start;
    [self write: @{@"images": @(images), @"rois": @(found), @"seconds": @(seconds)} suffix: @"-loop"];
    [self performSelector: @selector(readROIsLater:) withObject: viewerController afterDelay: 0.05];
}

- (void) readROIsLater: (ViewerController*) viewer
{
    NSMutableArray *names = [NSMutableArray array];
    for (NSArray *list in [viewer roiList]) for (ROI *roi in list) [names addObject: [roi name]];
    [self write: @{@"names": names} suffix: @"-later"];
}

/// The sixth command: reads the first image, and changes it twice later, as
/// two clicks in a window of the plugin do.
- (void) changeLater
{
    [[[viewerController pixList] objectAtIndex: 0] fImage];
    for (int click = 1; click <= 2; click++) [self performSelector: @selector(clickInWindow:) withObject: viewerController afterDelay: 0.05 * click];
}

- (void) clickInWindow: (ViewerController*) viewer
{
    [[[viewer pixList] objectAtIndex: 0] fImage][0] += 7;
    [viewer needsDisplayUpdate];
}

- (long) filterImage: (NSString*) menuName
{
    if ([menuName isEqualToString: @"Kit Probe Window"]) { [self changeLater]; return 0; }
    if ([menuName isEqualToString: @"Kit Probe Move"]) { [self moveROI]; return 0; }
    if ([menuName isEqualToString: @"Kit Probe Loop"]) { [self goThroughROIs]; return 0; }
    if ([menuName isEqualToString: @"Kit Probe Again"]) { [self readAgain]; return 0; }
    if ([menuName isEqualToString: @"Kit Probe Unmeasurable"]) { [self measureUnmeasurable]; return 0; }
    NSMutableDictionary *report = [NSMutableDictionary dictionary];
    report[@"menu"] = menuName;
    report[@"arc"] = @(__has_feature(objc_arc) ? YES : NO);

    report[@"asked"] = @[[self askedForImagesOf: 8], [self askedForImagesOf: 32]];

    NSArray *pixList = [viewerController pixList];
    DCMPix *pix = [pixList objectAtIndex: 1];
    held = [pixList copy];
    report[@"images"] = @(pixList.count);
    report[@"size"] = @[@([pix pwidth]), @([pix pheight])];
    report[@"spacing"] = @[@([pix pixelSpacingX]), @([pix pixelSpacingY])];
    report[@"current"] = @([[viewerController imageView] curImage]);
    report[@"phases"] = @([viewerController maxMovieIndex]);
    float d[3];
    [pix convertPixX: 2.5 pixY: 1.5 toDICOMCoords: d];
    report[@"patient"] = @[@(d[0]), @(d[1]), @(d[2])];

    // Pixels: slice 1 doubled, then an update with nothing changed.
    float *pixels = [pix fImage];
    for (long i = 0; i < [pix pwidth] * [pix pheight]; i++) pixels[i] *= 2;
    report[@"volumeIsFirstImage"] = @([viewerController volumePtr] == [[pixList objectAtIndex: 0] fImage]);
    [viewerController needsDisplayUpdate];
    [viewerController needsDisplayUpdate];

    // Window level.
    [[viewerController imageView] setWLWW: 123 :456];
    float wl, ww;
    [[viewerController imageView] getWLWW: &wl :&ww];
    report[@"windowLevel"] = @[@(wl), @(ww)];

    // A rectangle made by the plugin joins the viewer when the lists are updated.
    long current = [[viewerController imageView] curImage];
    ROI *rectangle = [[ROI alloc] initWithType: tROI :[pix pixelSpacingX] :[pix pixelSpacingY] :NSMakePoint(0, 0)];
    [rectangle setROIRect: NSMakeRect(1.5, 1.5, 3, 2)];
    [rectangle setName: @"probe rectangle"];
    [[[viewerController roiList] objectAtIndex: current] addObject: rectangle];
    PROBE_RELEASE(rectangle);
    [viewerController needsDisplayUpdate];
    report[@"rectangleMean"] = @([rectangle mean]);
    report[@"rectangleArea"] = @([rectangle roiArea]);

    // A polygon from newROI:, points added one by one.
    ROI *polygon = [viewerController newROI: tCPolygon];
    [polygon addPoint: NSMakePoint(1.5, 1.5)];
    [polygon addPoint: NSMakePoint(4.5, 1.5)];
    [polygon addPoint: NSMakePoint(1.5, 3.5)];
    [polygon setName: @"probe polygon"];
    [[[viewerController roiList] objectAtIndex: current] addObject: polygon];
    [viewerController needsDisplayUpdate];
    NSMutableArray *roisAfterAdd = [NSMutableArray array];
    for (ROI *roi in [[viewerController roiList] objectAtIndex: current]) [roisAfterAdd addObject: [roi name]];
    report[@"roisAfterAdd"] = roisAfterAdd;
    report[@"sameObjectAfterRead"] = @([[[viewerController roiList] objectAtIndex: current] indexOfObjectIdenticalTo: polygon] != NSNotFound);

    // A ROI in the viewer changes at once.
    [rectangle setName: @"renamed rectangle"];
    [viewerController selectROI: polygon deselectingOther: YES];
    report[@"polygonCentroid"] = @[@([polygon centroid].x), @([polygon centroid].y)];

    [self measure: rectangle inViewerOn: [pixList objectAtIndex: current] into: report];

    // Removed through deleteROI:, and by taking it out of its list.
    [viewerController deleteROI: rectangle];
    [[[viewerController roiList] objectAtIndex: current] removeObjectIdenticalTo: polygon];
    [viewerController needsDisplayUpdate];
    report[@"roisAtEnd"] = @([[[viewerController roiList] objectAtIndex: current] count]);

    [self write: report suffix: @""];
    return 0;
}

@end
