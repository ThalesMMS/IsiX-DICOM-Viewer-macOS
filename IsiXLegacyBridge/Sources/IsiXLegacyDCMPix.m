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
// An image of a viewer reads its geometry and attributes when it is made and
// again before each command, and its pixels from the session on first use; a copy keeps the values and the
// pixel pointer of its source, as the legacy class did, and remembers which
// image of which viewer it came from, so a new viewer can be opened on it.

#import "IsiXLegacyBridgeInternal.h"

@implementation IsiXLegacyDCMPix
{
    IsiXLegacyViewerSession *session, *sourceSession;
    long sourceSlice, sourcePhase;
    IsiXLegacyImageInfo *info;
    float *ownPixels;
    BOOL hasOwnPixels, ownIsRGB;
    // The range of the image, kept once read: a legacy plugin reads fullww
    // inside its loop over the pixels, and the host kept it too.
    BOOL rangeKnown;
    float rangeLow, rangeHigh;
    double orientation[9], origin[3];
    float localWW, localWL;
}

@synthesize pwidth, pheight, pixelSpacingX, pixelSpacingY, sliceLocation, sliceThickness, sliceInterval;
@synthesize slope, offset, savedWW, savedWL, minValueOfSeries, maxValueOfSeries, frameNo, ID, Tot;
@synthesize repetitiontime, echotime, modalityString;

- (instancetype) initWithIsiXSession: (IsiXLegacyViewerSession*) s slice: (long) slice phase: (long) phase
{
    if (!(self = [super init])) return nil;
    session = s;
    sourceSession = s;
    sourceSlice = slice;
    sourcePhase = phase;
    frameNo = slice;
    ID = slice;
    Tot = s.sliceCount;
    [self isixReloadInfo];
    localWW = s.windowWidth;
    localWL = s.windowCenter;
    savedWW = localWW;
    savedWL = localWL;
    return self;
}

/// A value the plugin set stays until the application's own changes.
- (void) isixReloadInfo
{
    // A copy, or an image of the plugin, keeps what it was made with.
    IsiXLegacyImageInfo *now = [session infoWithSlice: sourceSlice phase: sourcePhase];
    if (!now) return;
    IsiXLegacyImageInfo *before = info;
#define TAKE(field, value) if (!before || before.value != now.value) field = now.value
    TAKE(pwidth, columns);
    TAKE(pheight, rows);
    TAKE(pixelSpacingX, spacingX);
    TAKE(pixelSpacingY, spacingY);
    TAKE(sliceLocation, sliceLocation);
    TAKE(sliceThickness, sliceThickness);
    TAKE(sliceInterval, sliceInterval);
    TAKE(slope, slope);
    TAKE(offset, intercept);
#undef TAKE
    origin[0] = now.originX; origin[1] = now.originY; origin[2] = now.originZ;
    for (int i = 0; i < 9 && i < (int) now.orientation.count; i++) orientation[i] = [now.orientation[i] doubleValue];
    echotime = now.echoTime;
    repetitiontime = now.repetitionTime;
    modalityString = now.modality;
    info = now;
    if (!hasOwnPixels) rangeKnown = NO;
}

- (id) copyWithZone: (NSZone*) zone
{
    IsiXLegacyDCMPix *copy = [[[self class] allocWithZone: zone] init];
    copy->sourceSession = sourceSession;
    copy->sourceSlice = sourceSlice;
    copy->sourcePhase = sourcePhase;
    copy->info = info;
    copy->ownPixels = self.fImage;
    copy->hasOwnPixels = YES;
    copy->ownIsRGB = self.isRGB;
    memcpy(copy->orientation, orientation, sizeof orientation);
    memcpy(copy->origin, origin, sizeof origin);
    copy->localWW = self.ww;
    copy->localWL = self.wl;
    copy.pwidth = pwidth;
    copy.pheight = pheight;
    copy.pixelSpacingX = pixelSpacingX;
    copy.pixelSpacingY = pixelSpacingY;
    copy.sliceLocation = sliceLocation;
    copy.sliceThickness = sliceThickness;
    copy.sliceInterval = sliceInterval;
    copy.slope = slope;
    copy.offset = offset;
    copy.savedWW = savedWW;
    copy.savedWL = savedWL;
    copy.frameNo = frameNo;
    copy.ID = ID;
    copy.Tot = Tot;
    copy.echotime = echotime;
    copy.repetitiontime = repetitiontime;
    copy.modalityString = modalityString;
    return copy;
}

- (IsiXLegacyViewerSession*) isixSourceSession { return sourceSession; }
- (long) isixSourceSlice { return sourceSlice; }
- (long) isixSourcePhase { return sourcePhase; }

#pragma mark Pixels

- (float*) fImage
{
    if (hasOwnPixels || !session) return ownPixels;
    return (float*) [session pixelsWithSlice: sourceSlice phase: sourcePhase];
}

- (void) setfImage: (float*) pixels
{
    ownPixels = pixels;
    ownIsRGB = self.isRGB;
    hasOwnPixels = YES;
    rangeKnown = NO;
}

- (BOOL) isRGB
{
    if (hasOwnPixels || !session) return ownIsRGB;
    return [session isColorWithSlice: sourceSlice phase: sourcePhase];
}

- (float) getPixelValueX: (long) x Y: (long) y
{
    float *pixels = self.fImage;
    if (!pixels || x < 0 || y < 0 || x >= pwidth || y >= pheight) return 0;
    if (self.isRGB)
    {
        unsigned char *argb = (unsigned char*) pixels + (y * pwidth + x) * 4;
        return (argb[1] + argb[2] + argb[3]) / 3.0f;
    }
    return pixels[y * pwidth + x];
}

/// The lowest and highest value of the image, read once and kept until
/// -computePixMinPixMax or new pixels.
- (BOOL) isixRange: (float*) lowest :(float*) highest
{
    if (rangeKnown) { *lowest = rangeLow; *highest = rangeHigh; return YES; }
    float *pixels = self.fImage;
    long count = pwidth * pheight;
    if (!pixels || count <= 0) return NO;
    if (self.isRGB) { *lowest = 0; *highest = 255; return YES; }
    float low = pixels[0], high = pixels[0];
    for (long i = 1; i < count; i++)
    {
        if (pixels[i] < low) low = pixels[i];
        if (pixels[i] > high) high = pixels[i];
    }
    *lowest = rangeLow = low;
    *highest = rangeHigh = high;
    rangeKnown = YES;
    return YES;
}

- (float) fullww
{
    float low, high;
    return [self isixRange: &low :&high] ? high - low : 0;
}

- (float) fullwl
{
    float low, high;
    return [self isixRange: &low :&high] ? (high + low) / 2 : 0;
}

- (void) computePixMinPixMax
{
    float low, high;
    rangeKnown = NO;
    (void) [self isixRange: &low :&high];
}
- (void) CheckLoad { (void) self.fImage; }
- (void) compute8bitRepresentation {}

#pragma mark Window level

/// The image shown by its viewer takes the viewer's window level.
- (BOOL) isixShown
{
    return session && !hasOwnPixels && session.currentSlice == sourceSlice && session.currentPhase == sourcePhase;
}

- (float) ww { return [self isixShown] ? (float) session.windowWidth : localWW; }
- (float) wl { return [self isixShown] ? (float) session.windowCenter : localWL; }

- (void) changeWLWW: (float) newWL :(float) newWW
{
    localWL = newWL;
    localWW = newWW;
    if ([self isixShown]) [session setWindowWithCenter: newWL width: newWW];
}

#pragma mark Geometry

- (double) pixelRatio
{
    return pixelSpacingX != 0 ? pixelSpacingY / pixelSpacingX : 1;
}

- (double) originX { return origin[0]; }
- (double) originY { return origin[1]; }
- (double) originZ { return origin[2]; }

- (void) orientation: (float*) c { for (int i = 0; i < 9; i++) c[i] = orientation[i]; }
- (void) orientationDouble: (double*) c { for (int i = 0; i < 9; i++) c[i] = orientation[i]; }
- (void) origin: (float*) o { for (int i = 0; i < 3; i++) o[i] = origin[i]; }
- (void) originDouble: (double*) o { for (int i = 0; i < 3; i++) o[i] = origin[i]; }

- (BOOL) SUVConverted { return info.isSUV; }

- (void) convertPixDoubleX: (double) x pixY: (double) y toDICOMCoords: (double*) d pixelCenter: (BOOL) pixelCenter
{
    if (pixelCenter) { x -= 0.5; y -= 0.5; }
    for (int i = 0; i < 3; i++)
        d[i] = origin[i] + orientation[i] * x * pixelSpacingX + orientation[3 + i] * y * pixelSpacingY;
}

- (void) convertPixX: (float) x pixY: (float) y toDICOMCoords: (float*) d pixelCenter: (BOOL) pixelCenter
{
    double p[3];
    [self convertPixDoubleX: x pixY: y toDICOMCoords: p pixelCenter: pixelCenter];
    for (int i = 0; i < 3; i++) d[i] = p[i];
}

- (void) convertPixX: (float) x pixY: (float) y toDICOMCoords: (float*) d
{
    [self convertPixX: x pixY: y toDICOMCoords: d pixelCenter: YES];
}

+ (NSPoint) originCorrectedAccordingToOrientation: (IsiXLegacyDCMPix*) pix
{
    double o[3], c[9];
    [pix originDouble: o];
    [pix orientationDouble: c];
    return NSMakePoint(o[0] * c[0] + o[1] * c[1] + o[2] * c[2], o[0] * c[3] + o[1] * c[4] + o[2] * c[5]);
}

#pragma mark ROIs

/// Whether the pixels are those the application has: a copy the plugin gave
/// pixels of its own, or an image it changed and has not given back, are not.
- (BOOL) isixHasApplicationPixels
{
    if (!sourceSession || (hasOwnPixels && !ownPixels)) return NO;
    return [sourceSession hasApplicationPixels: hasOwnPixels ? ownPixels : NULL slice: sourceSlice phase: sourcePhase];
}

- (IsiXLegacyROIStatistics*) isixStatisticsOf: (IsiXLegacyROI*) roi
{
    if (roi.isixHostState && [self isixHasApplicationPixels])
        return [sourceSession statisticsOf: roi.isixHostState slice: sourceSlice phase: sourcePhase];
    IsiXLegacyROIStatistics *statistics = [self isixOwnStatisticsOf: roi];
    if (!statistics)
        [[IsiXLegacyDatabaseBridge shared] fail: [NSString stringWithFormat:
            @"The ROI %@ cannot be measured on this image: it has no area, or covers no pixel the plugin can read.", roi.name ?: @""]];
    return statistics;
}

- (void) computeROI: (IsiXLegacyROI*) roi :(float *) mean :(float *) total :(float *) dev :(float *) min :(float *) max
{
    IsiXLegacyROIStatistics *statistics = [self isixStatisticsOf: roi];
    if (mean) *mean = statistics.mean;
    if (total) *total = statistics.total;
    if (dev) *dev = statistics.deviation;
    if (min) *min = statistics.minimum;
    if (max) *max = statistics.maximum;
}

@end
