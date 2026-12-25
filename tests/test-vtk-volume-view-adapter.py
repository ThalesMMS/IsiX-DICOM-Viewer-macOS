#!/usr/bin/env python3
"""The VTK adapter of the volume rendering view turns VTK's errors and C++
exceptions into NSError.

VRView keeps every VTK object it renders with in the VTK adapter's
IsiXVTKVolumeView (Horos/Sources/Adapters/VTK/IsiXVTKVolume*.mm), whose header
carries no C++ type: the window and the renderer, the importer, the transfer
functions, the ray casters, the volume, the camera, the crop box, the 2D
actors and the 3D points. Every call into VTK runs inside the adapter's guard,
which turns a C++ exception into an NSError of IsiXVTKErrorCodeException and an
error VTK reports for one of the call's objects (vtkErrorMacro, sent as its
ErrorEvent) into one of IsiXVTKErrorCodeLibrary; the calls that have no error
to give back log it.

The adapter's files, the app's ray-cast mapper and the scene factory are
compiled here against the VTK the Debug build installed (exit 2 without that
build), with a driver that:
- builds a small volume through the adapter as the view does - importer,
  transfer functions, volume, ray caster, camera, texts and measurement
  actors - and reads back its bounds, its camera and the window text;
- provokes a VTK error: an importer whose update callback fails, reported by
  vtkImageImport, comes back from -updateImportWithError: as an NSError with
  VTK's message and the importer's class;
- provokes a C++ exception inside -makeCameraWithError: (an observer of the
  renderer throws when the camera is made its active one) and receives it as
  an NSError of IsiXVTKErrorCodeException instead of a terminated process;
- checks that a setter that cannot give an error back logs one (the logging
  function is the driver's here), and that the ray caster's switch and the
  crop box's absence read as the view expects;
- changes the voxels of a view that is never shown, whose full-depth capture is
  set without preparing the volume: the next cast draws the new voxels, word by
  word as a volume prepared beforehand;
- writes another time of a fused series, of larger values, over the first: the
  cast is that of a view opened on it;
- places the crop box and fits the camera before the volume has its ray caster
  and after: the values of the first are those a damaged saved state is
  recognized by.
"""
import argparse
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SOURCES = ROOT / 'Horos/Sources'
ADAPTER = SOURCES / 'Adapters/VTK'
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--intel', action='store_true',
                    help='Build an x86_64 driver against the VTK of the Intel release package')
intel = parser.parse_args().intel
CONFIGURATION = 'Release' if intel else 'Debug'
bases = [ROOT / 'build/x86_64'] if intel else [ROOT / 'build', ROOT / 'build/Build']
compiler = ['xcrun', 'clang++'] + (['-arch', 'x86_64', '-O2'] if intel else [])
INSTALL = next((base / 'Intermediates.noindex/Horos.build' / CONFIGURATION / 'VTK.build/Install'
                for base in bases
                if (base / 'Intermediates.noindex/Horos.build' / CONFIGURATION / 'VTK.build/Install/wlib/libVTK.a').is_file()), None)
if INSTALL is None:
    build = 'HOROS_RELEASE_ARCH=x86_64 script/build_release.sh' if intel else 'script/build_and_run.sh --verify'
    print(f'skipped: needs VTK from {build}')
    sys.exit(2)

DRIVER = r'''
#import <Foundation/Foundation.h>
#import "IsiXVTKVolumeViewInternal.hpp"
#include "vtkHorosFixedPointVolumeRayCastMapper.h"
#include <vtkCallbackCommand.h>
#include <vtkCamera.h>
#include <vtkCommand.h>
#include <vtkImageImport.h>
#include <vtkRenderer.h>
#include <vtkTextActor.h>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <stdexcept>
#include <vector>

static int failures = 0;
static int logged = 0;
static NSError *lastLogged = nil;

// What the app's IsiXVTKSceneActors.mm defines: here it counts.
void IsiXVTKLogFailure(NSError *error)
{
    logged++;
    lastLogged = error;
}

static void check(bool condition, const char *what)
{
    printf("%s: %s\n", condition ? "PASS" : "FAIL", what);
    if (!condition) failures++;
}

static bool isError(NSError *error, NSInteger code)
{
    return [error.domain isEqualToString:IsiXVTKErrorDomain] && error.code == code && error.userInfo[IsiXVTKOperationKey];
}

static void failingUpdate(void *)
{
    throw std::runtime_error("the voxels are gone");
}

int main()
{
    @autoreleasepool {
        NSError *error = nil;
        IsiXVTKVolumeView *view = [IsiXVTKVolumeView volumeViewWithError:&error];
        check(view != nil && error == nil && view.rendererHandle && view.renderWindowHandle, "the view's window and renderer are made");
        check(!view.hasRenderer && !view.hasCamera && !view.hasVolume, "nothing else is made before the volume");
        [view useOwnRenderer];
        check(view.hasRenderer, "the pipeline renders with the view's renderer");

        // A volume of 4 x 3 x 2 voxels, built as -[VRView setPixSource::] does.
        std::vector<unsigned short> voxels(4 * 3 * 2);
        for (size_t i = 0; i < voxels.size(); i++) voxels[i] = (unsigned short)(100 * i);
        check([view importVolume:voxels.data() rgb:NO width:4 height:3 depth:2 error:&error] && error == nil, "the importer takes the voxels");
        [view setImportSpacingX:0.5 y:0.5 z:2];
        check([view makeTransferFunctionsRGB:NO invertedPolarity:NO opacityAdapter:1 error:&error], "the transfer functions are made");
        float cosines[9] = {1, 0, 0, 0, 1, 0, 0, 0, 1};
        check([view makeVolumeNearest:NO cosines:cosines factor:1 originX:10 y:20 z:30 error:&error], "the volume is made");
        [view allocateVolumeMapper];
        check(view.hasVolumeMapper && view.volumeHasMapper, "the ray caster is made and given to the volume");
        check([view makeCameraWithError:&error] && view.hasCamera && view.cameraParallelProjection, "the camera is made, in parallel projection");
        check([view makeMeasurementActorsWithNotice:@"notice" error:&error] && [view activeLinePointCount] == 0 && [view hasAngleActors],
              "the measurement actors are made, the line empty");
        [view setTiltText:@"Tilt corrected (15.0\u00b0)" corner:YES];
        check(view->_o->textTilt == nullptr, "before the texts are made there is no tilt text to change");
        check([view makeTextsWithWindowText:"WL: 40 WW: 400 " corner:YES tilt:nil error:&error] && view.hasWindowText && view.hasCornerText,
              "the texts are made");
        // The gantry tilt's text follows the series: made, changed and removed.
        check(view->_o->textTilt == nullptr, "a series that was not corrected has no tilt text");
        [view setTiltText:@"Tilt corrected (15.0\u00b0)" corner:YES];
        check(view->_o->textTilt != nullptr && strcmp(view->_o->textTilt->GetInput(), "Tilt corrected (15.0\u00b0)") == 0
              && view->_o->aRenderer->HasViewProp(view->_o->textTilt), "a corrected series gets its text");
        vtkTextActor *tiltActor = view->_o->textTilt;
        [view setTiltText:@"Tilt corrected (7.5\u00b0)" corner:YES];
        check(view->_o->textTilt == tiltActor && strcmp(tiltActor->GetInput(), "Tilt corrected (7.5\u00b0)") == 0, "the same text says the new angle");
        tiltActor->Register(nullptr);
        [view setTiltText:nil corner:YES];
        check(view->_o->textTilt == nullptr && !view->_o->aRenderer->HasViewProp(tiltActor), "a reverted series loses its text");
        tiltActor->Delete();
        double bounds[6];
        [view getVolumeBounds:bounds];
        check(bounds[0] == 10 && bounds[1] == 11.5 && bounds[2] == 20 && bounds[3] == 21 && bounds[4] == 30 && bounds[5] == 32,
              "the volume lies where the series is");
        double position[3] = {1, 2, 3}, read[3];
        [view setCameraPosition:position];
        [view getCameraPosition:read];
        check(read[0] == 1 && read[1] == 2 && read[2] == 3, "the camera reads back what was set");
        [view setWindowText:"WL: 50 WW: 500 "];
        check(strcmp(view->_o->textWLWW->GetInput(), "WL: 50 WW: 500 ") == 0, "the window text is the view's");
        check([view getCameraCropOrigins:nullptr normals:nullptr] == -1 && !view.cropBoxEnabled, "without a crop box there is no crop");
        BOOL suppressed = IsiXVTKVolumeView.volumeRenderingSuppressed;
        IsiXVTKVolumeView.volumeRenderingSuppressed = !suppressed;
        check(IsiXVTKVolumeView.volumeRenderingSuppressed == !suppressed, "the ray caster's switch is the mapper's");
        IsiXVTKVolumeView.volumeRenderingSuppressed = suppressed;

        // An offscreen reformation always needs fresh rays. The overlay
        // policy in a separate window must survive even a nested redraw.
        __block int casts = 0;
        __block BOOL overlayOnly = NO;
        auto *mapper = view->_o->volumeMapper;
        mapper->SetMinimumImageSampleDistance(2);
        mapper->SetImageSampleDistance(7);
        mapper->SetAutoAdjustSampleDistances(1);
        [view setMetalImageRenderer:^BOOL(IsiXVTKVolumeView *source, BOOL fused) {
            ++casts;
            check(!fused && source.hasVolumeMapper, "the reformation uses the source mapper");
            check(mapper->GetImageSampleDistance() == 2 && !mapper->GetAutoAdjustSampleDistances(),
                  "a hidden view uses the requested LOD without window timing");
            check(IsiXVTKVolumeView.volumeRenderingSuppressed == overlayOnly,
                  "a nested draw sees the original overlay policy");
            return YES;
        }];
        for (int state = 0; state <= 1; ++state) {
            overlayOnly = state != 0;
            IsiXVTKVolumeView.volumeRenderingSuppressed = overlayOnly;
            [view castVolumeImageFused:NO];
            check(mapper->GetImageSampleDistance() == 7 && mapper->GetAutoAdjustSampleDistances(),
                  "a reformation restores the previous interactive sampling");
            check(casts == state + 1, "a reformation requests a new image even during an overlay draw");
            check(IsiXVTKVolumeView.volumeRenderingSuppressed == overlayOnly,
                  "a reformation leaves other windows' ray casting unchanged");
        }
        [view setMetalImageRenderer:nil];
        IsiXVTKVolumeView.volumeRenderingSuppressed = suppressed;

        // Another time of a series in a view that is never shown: the capture
        // is set without reading a voxel, before the 16 bits are the new
        // time's, and the next cast draws what a prepared one draws.
        for (bool projection : {true, false}) {
            std::vector<unsigned short> pictures[2];
            for (int deferred = 0; deferred <= 1; ++deferred) {
                std::vector<unsigned short> block(16 * 16 * 16, 1000);
                IsiXVTKVolumeView *hidden = [IsiXVTKVolumeView volumeViewWithError:&error];
                [hidden useOwnRenderer];
                [hidden setWindowWidth:48 height:48 dpi:72];
                [hidden importVolume:block.data() rgb:NO width:16 height:16 depth:16 error:&error];
                [hidden setImportSpacingX:1 y:1 z:1];
                [hidden makeTransferFunctionsRGB:NO invertedPolarity:NO opacityAdapter:1 error:&error];
                [hidden buildColourFromTable:std::vector<double>(256 * 3, 0.5).data() start:0 end:4000];
                [hidden makeVolumeNearest:NO cosines:cosines factor:1 originX:0 y:0 z:0 error:&error];
                [hidden allocateVolumeMapper];
                [hidden makeCameraWithError:&error];
                // The new time: its ray caster, then the capture, and its 16 bits only as they are read.
                auto fill = [&] { for (size_t i = 0; i < block.size(); i++) block[i] = (unsigned short)(i * 7 % 3000); };
                if (!deferred) fill();
                [hidden setImportVoxels:block.data()];
                [hidden updateImportWithError:&error];
                [hidden discardVolumeMapper];
                [hidden allocateVolumeMapper];
                [hidden setVolumeBlendMode:projection ? 1 : 0];
                BOOL done = NO;
                if (projection) [hidden prepareFullDepthWithRange:{0, 3000} blendingRange:{0, 1} preparingVolume:!deferred volume:&done];
                else [hidden restoreFullDepthPreparingVolume:!deferred volume:&done];
                check(done && (hidden->_o->volumeMapper->GetTableSize(0) == 0) == (deferred != 0),
                      deferred ? "the capture is set without preparing the volume" : "the capture prepares the volume when asked to");
                if (deferred) {
                    fill();
                    [hidden markImportModified];
                }
                [hidden castVolumeImageFused:NO];
                IsiXVTKRayCastImageGeometry image = [hidden rayCastImageInfoFused:NO];
                const unsigned short *words = [hidden rayCastImageFused:NO];
                for (int y = 0; words && y < image.inUseSize[1]; ++y)
                    pictures[deferred].insert(pictures[deferred].end(), words + 4 * y * image.memorySize[0],
                                              words + 4 * (y * image.memorySize[0] + image.inUseSize[0]));
                [hidden releasePipeline];
                [hidden releasePresentation];
            }
            bool drawn = false;
            for (unsigned short word : pictures[0]) drawn = drawn || word != 0;
            check(drawn && pictures[0] == pictures[1], projection ? "a projection cast after the change is that of the new time, word by word"
                                                                  : "a volume cast after the change is that of the new time, word by word");
        }

        // Another time of a fused series: its 16 bits are written over in the
        // buffer they were in. One of larger values than the first is cast as
        // it is in a view that opens on it, with its own colours and opacities.
        {
            std::vector<unsigned short> pictures[2];
            for (int reopened = 0; reopened <= 1; ++reopened) {
                std::vector<unsigned short> image(16 * 16 * 16, 100), overlay(16 * 16 * 16);
                auto fill = [&](unsigned short largest) {
                    for (size_t i = 0; i < overlay.size(); i++) overlay[i] = (unsigned short)(i % 5 * largest / 4);
                };
                std::vector<double> ramp(256), colours(256 * 3);
                for (int i = 0; i < 256; ++i) {
                    ramp[i] = i / 600.;
                    for (int c = 0; c < 3; ++c) colours[3 * i + c] = i / 255.;
                }
                IsiXVTKVolumeView *fused = [IsiXVTKVolumeView volumeViewWithError:&error];
                [fused useOwnRenderer];
                [fused setWindowWidth:48 height:48 dpi:72];
                [fused importVolume:image.data() rgb:NO width:16 height:16 depth:16 error:&error];
                [fused setImportSpacingX:1 y:1 z:1];
                [fused makeTransferFunctionsRGB:NO invertedPolarity:NO opacityAdapter:1 error:&error];
                [fused makeVolumeNearest:NO cosines:cosines factor:1 originX:0 y:0 z:0 error:&error];
                [fused allocateVolumeMapper];
                [fused makeCameraWithError:&error];
                fill(reopened ? 4000 : 1000);
                [fused fuseVoxels:overlay.data() rgb:NO width:16 height:16 depth:16 spacingX:1 y:1 z:1 error:&error];
                [fused makeBlendingPropertyRGB:NO];
                [fused makeBlendingVolume];
                [fused attachBlendingMapper];
                [fused finishFusionWithCosines:cosines factor:1 originX:0 y:0 z:0 error:&error];
                [fused buildBlendingOpacityFromTable:ramp.data() start:0 end:4000];
                [fused buildBlendingColourFromTable:colours.data() start:0 end:4000];
                [fused castVolumeImageFused:YES];
                if (!reopened) {
                    fill(4000);
                    [fused setBlendingImportVoxels:overlay.data()];
                    [fused updateBlendingImport];
                    [fused discardBlendingMapper];
                    [fused attachBlendingMapper];
                    [fused castVolumeImageFused:YES];
                }
                IsiXVTKRayCastImageGeometry cast = [fused rayCastImageInfoFused:YES];
                const unsigned short *words = [fused rayCastImageFused:YES];
                for (int y = 0; words && y < cast.inUseSize[1]; ++y)
                    pictures[reopened].insert(pictures[reopened].end(), words + 4 * y * cast.memorySize[0],
                                              words + 4 * (y * cast.memorySize[0] + cast.inUseSize[0]));
                [fused releasePipeline];
                [fused releasePresentation];
            }
            bool drawn = false;
            for (unsigned short word : pictures[1]) drawn = drawn || word > 1000;
            check(drawn && pictures[0] == pictures[1], "a later time of a fused series, of larger values, is cast with its own, word by word");
        }

        // A projection of a fused series of values, read back in full depth:
        // over a volume in colour, whose own cast stays as it is, it holds the
        // values it holds over a volume of values, in a slab and in a single sample.
        for (int mode : {1, 2, 3}) for (double slab : {0.5, 12.0}) {
            std::vector<unsigned short> values[2];
            bool colourKept = false;
            for (int inColour = 0; inColour <= 1; ++inColour) {
                std::vector<unsigned short> image(16 * 16 * 16, 100), overlay(16 * 16 * 16);
                std::vector<unsigned char> colour(4 * 16 * 16 * 16);
                for (size_t i = 0; i < overlay.size(); i++) {
                    overlay[i] = (unsigned short)(500 + i % 7 * 500);
                    colour[4 * i] = 255; colour[4 * i + 1] = 40; colour[4 * i + 2] = (unsigned char)(i % 200); colour[4 * i + 3] = 90;
                }
                std::vector<double> ramp(256), colours(256 * 3);
                for (int i = 0; i < 256; ++i) {
                    ramp[i] = i / 600.;
                    for (int c = 0; c < 3; ++c) colours[3 * i + c] = i / 255.;
                }
                IsiXVTKVolumeView *fused = [IsiXVTKVolumeView volumeViewWithError:&error];
                [fused useOwnRenderer];
                [fused setWindowWidth:48 height:48 dpi:72];
                [fused importVolume:inColour ? (void *)colour.data() : (void *)image.data() rgb:inColour != 0 width:16 height:16 depth:16 error:&error];
                [fused setImportSpacingX:1 y:1 z:1];
                [fused makeTransferFunctionsRGB:inColour != 0 invertedPolarity:NO opacityAdapter:1 error:&error];
                [fused makeVolumeNearest:NO cosines:cosines factor:1 originX:0 y:0 z:0 error:&error];
                [fused allocateVolumeMapper];
                [fused makeCameraWithError:&error];
                [fused fuseVoxels:overlay.data() rgb:NO width:16 height:16 depth:16 spacingX:1 y:1 z:1 error:&error];
                [fused makeBlendingPropertyRGB:NO];
                [fused makeBlendingVolume];
                [fused attachBlendingMapper];
                [fused finishFusionWithCosines:cosines factor:1 originX:0 y:0 z:0 error:&error];
                [fused buildBlendingOpacityFromTable:ramp.data() start:0 end:4000];
                [fused buildBlendingColourFromTable:colours.data() start:0 end:4000];
                [fused setVolumeBlendMode:mode];
                [fused setBlendingBlendMode:mode];
                double position[3] = {7.5, -100, 7.5}, focal[3] = {7.5, 7.5, 7.5}, up[3] = {0, 0, 1};
                [fused setCameraPosition:position]; [fused setCameraFocalPoint:focal]; [fused setCameraViewUp:up];
                fused->_o->aRenderer->GetActiveCamera()->SetClippingRange(107.5 - slab / 2, 107.5 + slab / 2);
                auto words = [&](BOOL overlaid) {
                    std::vector<unsigned short> all;
                    [fused castVolumeImageFused:overlaid];
                    IsiXVTKRayCastImageGeometry cast = [fused rayCastImageInfoFused:overlaid];
                    const unsigned short *from = [fused rayCastImageFused:overlaid];
                    for (int y = 0; from && y < cast.inUseSize[1]; ++y)
                        all.insert(all.end(), from + 4 * y * cast.memorySize[0], from + 4 * (y * cast.memorySize[0] + cast.inUseSize[0]));
                    return all;
                };
                BOOL done = NO;
                if (inColour) {
                    std::vector<unsigned short> before = words(NO);
                    [fused prepareFusedFullDepthWithRange:{0, 4000} preparingVolume:NO];
                    colourKept = before == words(NO);
                } else [fused prepareFullDepthWithRange:{0, 4000} blendingRange:{0, 4000} preparingVolume:NO volume:&done];
                std::vector<unsigned short> picture = words(YES);
                for (size_t i = 3; i < picture.size(); i += 4) values[inColour].push_back(picture[i]);
                [fused releasePipeline];
                [fused releasePresentation];
            }
            bool drawn = false;
            for (unsigned short value : values[0]) drawn = drawn || (value >= 500 && value <= 3500);
            check(drawn && values[0] == values[1] && colourKept,
                  "over a volume in colour a projection of the fused series holds the same values, and the volume's own cast is unchanged");
        }

        // A projection of a fused series in colour has the colours of its voxels,
        // each channel projected by itself as in the slab of a 2D viewer, over a
        // volume of values and over one in colour; the volume mode after it is
        // the one before.
        for (int mode : {1, 2, 3}) {
            std::vector<unsigned short> pictures[2];
            bool restored = true;
            for (int inColour = 0; inColour <= 1; ++inColour) {
                std::vector<unsigned short> image(16 * 16 * 16, 100);
                std::vector<unsigned char> base(4 * 16 * 16 * 16, 90), overlay(4 * 16 * 16 * 16);
                for (size_t i = 0; i < image.size(); i++) {
                    const unsigned char front[4] = {255, 200, 40, 10}, back[4] = {255, 60, 90, 250};
                    memcpy(&overlay[4 * i], i / 16 % 16 < 8 ? front : back, 4);
                }
                std::vector<double> ramp(256);
                for (int i = 0; i < 256; ++i) ramp[i] = i / 600.;
                IsiXVTKVolumeView *fused = [IsiXVTKVolumeView volumeViewWithError:&error];
                [fused useOwnRenderer];
                [fused setWindowWidth:48 height:48 dpi:72];
                [fused importVolume:inColour ? (void *)base.data() : (void *)image.data() rgb:inColour != 0 width:16 height:16 depth:16 error:&error];
                [fused setImportSpacingX:1 y:1 z:1];
                [fused makeTransferFunctionsRGB:inColour != 0 invertedPolarity:NO opacityAdapter:1 error:&error];
                [fused makeVolumeNearest:NO cosines:cosines factor:1 originX:0 y:0 z:0 error:&error];
                [fused allocateVolumeMapper];
                [fused makeCameraWithError:&error];
                [fused fuseVoxels:overlay.data() rgb:YES width:16 height:16 depth:16 spacingX:1 y:1 z:1 error:&error];
                [fused makeBlendingPropertyRGB:YES];
                [fused makeBlendingVolume];
                [fused attachBlendingMapper];
                [fused finishFusionWithCosines:cosines factor:1 originX:0 y:0 z:0 error:&error];
                [fused buildBlendingOpacityFromTable:ramp.data() start:0 end:256];
                double position[3] = {7.5, -100, 7.5}, focal[3] = {7.5, 7.5, 7.5}, up[3] = {0, 0, 1};
                [fused setCameraPosition:position]; [fused setCameraFocalPoint:focal]; [fused setCameraViewUp:up];
                [fused setCameraClippingRangeNear:101.5 far:113.5];
                auto cast = [&](int blend) {
                    std::vector<unsigned short> all;
                    [fused setVolumeBlendMode:blend];
                    [fused setBlendingBlendMode:blend];
                    [fused castVolumeImageFused:YES];
                    IsiXVTKRayCastImageGeometry size = [fused rayCastImageInfoFused:YES];
                    const unsigned short *from = [fused rayCastImageFused:YES];
                    for (int y = 0; from && y < size.inUseSize[1]; ++y)
                        all.insert(all.end(), from + 4 * y * size.memorySize[0], from + 4 * (y * size.memorySize[0] + size.inUseSize[0]));
                    return all;
                };
                std::vector<unsigned short> before = cast(0);
                BOOL done = NO;
                if (inColour) [fused prepareFusedFullDepthWithRange:{0, 255} preparingVolume:NO];
                else [fused prepareFullDepthWithRange:{0, 4000} blendingRange:{0, 255} preparingVolume:NO volume:&done];
                pictures[inColour] = cast(mode);
                [fused restoreFullDepthPreparingVolume:NO volume:&done];
                restored = restored && !before.empty() && before == cast(0);
                [fused releasePipeline];
                [fused releasePresentation];
            }
            const int expected[4][3] = {{0, 0, 0}, {200, 90, 250}, {60, 40, 10}, {130, 65, 130}};
            size_t met = 0, right = 0;
            for (size_t i = 0; i + 3 < pictures[0].size(); i += 4) {
                const unsigned short *pixel = &pictures[0][i];
                if (!pixel[3]) continue;
                met++;
                bool same = pixel[3] == 32767;
                for (int c = 0; c < 3; ++c) same = same && abs(pixel[c] * 255 / 32767 - expected[mode][c]) <= (mode == 3 ? 12 : 1);
                right += same;
            }
            check(met && right == met && pictures[0] == pictures[1] && restored,
                  "a projection of a fused series in colour has its own colours over any volume, and the volume mode after it is unchanged");
        }

        // What the view must not do before the volume has its ray caster: the
        // volume has no bounds then, so a crop box placed on it is a cube of
        // one unit each way about the origin, and a camera fitted to it stays
        // on the origin, one unit away. States and cameras saved from such a
        // view are recognized by exactly these values (UnplacedVolume.swift).
        {
            std::vector<unsigned short> block(16 * 16 * 16, 1000);
            IsiXVTKVolumeView *early = [IsiXVTKVolumeView volumeViewWithError:&error];
            [early useOwnRenderer];
            [early setWindowWidth:48 height:48 dpi:72];
            [early importVolume:block.data() rgb:NO width:16 height:16 depth:16 error:&error];
            [early setImportSpacingX:1 y:1 z:1];
            [early makeTransferFunctionsRGB:NO invertedPolarity:NO opacityAdapter:1 error:&error];
            [early makeVolumeNearest:NO cosines:cosines factor:1 originX:100 y:200 z:300 error:&error];
            check([early makeCropBoxWithError:&error] && [early makeCameraWithError:&error], "the crop box and the camera are made before the ray caster");
            // The box's face on each axis' two sides, and where a fitted camera looks.
            double origins[18], normals[18], faces[6], focal[3];
            auto place = [&] {
                [early resetCameraKeepingViewAngle:0 keep:NO fit:YES];
                [early placeCropBox];
                int planes = [early getCameraCropOrigins:origins normals:normals];
                for (int i = 0; i < 6; i++) faces[i] = NAN;
                for (int i = 0; i < planes; i++)
                    for (int axis = 0; axis < 3; axis++)
                        if (fabs(normals[3 * i + axis]) == 1) faces[2 * axis + (normals[3 * i + axis] > 0 ? 1 : 0)] = origins[3 * i + axis];
                [early getCameraFocalPoint:focal];
                printf("  faces %g %g %g %g %g %g, focal point %g %g %g, distance %g, scale %g\n", faces[0], faces[1], faces[2], faces[3],
                       faces[4], faces[5], focal[0], focal[1], focal[2], early.cameraDistance, early.cameraParallelScale);
                return planes == 6;
            };
            bool unit = place();
            for (int i = 0; i < 6; i++) {
                unit = unit && fabs(faces[i]) == 1 && faces[i] == -faces[i ^ 1];
                // The planes' points are the centres of the faces.
                unit = unit && fabs(origins[3 * i]) + fabs(origins[3 * i + 1]) + fabs(origins[3 * i + 2]) == 1;
            }
            check(unit && focal[0] == 0 && focal[1] == 0 && focal[2] == 0 && early.cameraDistance <= 1 && early.cameraParallelScale == 1,
                  "before the ray caster, the box is the unit cube about the origin and the camera is not fitted");
            [early allocateVolumeMapper];
            bool placed = place();
            for (int axis = 0; axis < 3; axis++) {
                double low = 100 * (axis + 1);
                placed = placed && fmin(faces[2 * axis], faces[2 * axis + 1]) == low && fmax(faces[2 * axis], faces[2 * axis + 1]) == low + 15
                    && focal[axis] == low + 7.5;
            }
            check(placed, "with it, the box is the whole volume and the camera looks at its centre");
            // A larger series fused over it is framed with it.
            double scale = early.cameraParallelScale;
            [early fuseVoxels:block.data() rgb:NO width:16 height:16 depth:16 spacingX:9 y:9 z:9 error:&error];
            [early makeBlendingPropertyRGB:NO];
            [early makeBlendingVolume];
            [early attachBlendingMapper];
            [early finishFusionWithCosines:cosines factor:1 originX:100 y:200 z:300 error:&error];
            double centre[3];
            [early getFramedCenter:centre];
            check(place() && focal[0] == 167.5 && focal[1] == 267.5 && focal[2] == 367.5 && fabs(early.cameraParallelScale - 9 * scale) < 1e-6
                  && centre[0] == focal[0] && centre[1] == focal[1] && centre[2] == focal[2],
                  "a larger series fused over the volume is framed with it");
            // Fused before the ray caster, as a window opens on a pair, with a box
            // or, as the MPR's hidden view, without: the first framing is that one,
            // and a reset after it changes nothing.
            double expected[2] = {early.cameraDistance, early.cameraParallelScale};
            for (bool boxed : {true, false}) {
                IsiXVTKVolumeView *pair = [IsiXVTKVolumeView volumeViewWithError:&error];
                [pair useOwnRenderer];
                [pair setWindowWidth:48 height:48 dpi:72];
                [pair importVolume:block.data() rgb:NO width:16 height:16 depth:16 error:&error];
                [pair setImportSpacingX:1 y:1 z:1];
                [pair makeTransferFunctionsRGB:NO invertedPolarity:NO opacityAdapter:1 error:&error];
                [pair makeVolumeNearest:NO cosines:cosines factor:1 originX:100 y:200 z:300 error:&error];
                if (boxed) [pair makeCropBoxWithError:&error];
                [pair makeCameraWithError:&error];
                [pair fuseVoxels:block.data() rgb:NO width:16 height:16 depth:16 spacingX:9 y:9 z:9 error:&error];
                [pair makeBlendingPropertyRGB:NO];
                [pair makeBlendingVolume];
                [pair attachBlendingMapper];
                [pair finishFusionWithCosines:cosines factor:1 originX:100 y:200 z:300 error:&error];
                [pair allocateVolumeMapper];
                bool framed = true;
                for (int reset = 0; reset < 2; reset++) {
                    [pair resetCameraKeepingViewAngle:0 keep:NO fit:YES];
                    [pair getCameraFocalPoint:centre];
                    framed = framed && centre[0] == 167.5 && centre[1] == 267.5 && centre[2] == 367.5
                        && fabs(pair.cameraDistance - expected[0]) < 1e-6 && fabs(pair.cameraParallelScale - expected[1]) < 1e-6;
                }
                check(framed, boxed ? "a window opened on a pair frames both series, as a reset does after"
                                    : "the hidden view opened on a pair frames both series, as a reset does after");
                [pair releasePipeline];
                [pair releasePresentation];
            }
            // A crop on both series, then none: as before the first one.
            check(!early.hasAppliedCrop, "nothing is cropped until planes are put");
            [early executeCropCallback];
            check(early.hasAppliedCrop && early->_o->blendingVolumeMapper->GetClippingPlanes(), "the box's planes are put on both series");
            [early removeCrop];
            check(!early.hasAppliedCrop && !early->_o->volumeMapper->GetClippingPlanes() && !early->_o->blendingVolumeMapper->GetClippingPlanes()
                  && ![early reapplyAppliedCrop], "the crop is taken off both, and none is carried over");
            [early releasePipeline];
            [early releasePresentation];
        }

        // A VTK error: the importer's update callback fails, and vtkImageImport
        // reports it for the importer.
        view->_o->reader->SetUpdateDataCallback(failingUpdate);
        view->_o->reader->Modified();
        error = nil;
        BOOL updated = [view updateImportWithError:&error];
        check(!updated && isError(error, IsiXVTKErrorCodeLibrary) &&
              [error.userInfo[IsiXVTKMessageKey] containsString:@"the voxels are gone"] &&
              [error.userInfo[IsiXVTKClassKey] length] > 0, "a VTK error is an NSError with VTK's message and the object's class");
        printf("  %s\n", error.localizedDescription.UTF8String);
        check(!view->_o->reader->HasObserver(vtkCommand::ErrorEvent), "the error observer is gone after the call");
        view->_o->reader->SetUpdateDataCallback(nullptr);

        // A C++ exception inside an adapter call: an observer of a second
        // view's renderer throws when the camera is made its active one.
        IsiXVTKVolumeView *other = [IsiXVTKVolumeView volumeViewWithError:&error];
        [other useOwnRenderer];
        vtkCallbackCommand *thrower = vtkCallbackCommand::New();
        thrower->SetCallback([](vtkObject *, unsigned long, void *, void *) { throw std::runtime_error("no room for the camera"); });
        unsigned long tag = other->_o->aRenderer->AddObserver(vtkCommand::ModifiedEvent, thrower);
        error = nil;
        BOOL made = [other makeCameraWithError:&error];
        check(!made && isError(error, IsiXVTKErrorCodeException) &&
              [error.userInfo[IsiXVTKMessageKey] isEqualToString:@"no room for the camera"], "a C++ exception is an NSError, not a crash");
        printf("  %s\n", error.localizedDescription.UTF8String);

        // A setter has no error to give back: it logs the exception.
        int before = logged;
        [other setBackgroundRed:0.1 green:0.2 blue:0.3];
        check(logged == before + 1 && isError(lastLogged, IsiXVTKErrorCodeException), "a setter logs the exception it caught");
        other->_o->aRenderer->RemoveObserver(tag);
        thrower->Delete();
        before = logged;
        [other setBackgroundRed:0.1 green:0.2 blue:0.3];
        check(logged == before, "without the observer, nothing is logged");
        [other releasePipeline];
        [other releasePresentation];
        other = nil;

        [view releasePipeline];
        check(!view.hasVolume && !view.hasCamera && !view.hasWindowText, "the pipeline is let go");
        [view releasePresentation];
        view = nil;
    }
    printf("%d failure(s)\n", failures);
    return failures ? 1 : 0;
}
'''

with tempfile.TemporaryDirectory() as folder:
    folder = Path(folder)
    (folder / 'driver.mm').write_text(DRIVER)
    sources = [folder / 'driver.mm', ADAPTER / 'IsiXVTKError.mm', ADAPTER / 'IsiXVTKVolumeView.mm',
               ADAPTER / 'IsiXVTKVolumePipeline.mm', ADAPTER / 'IsiXVTKVolumeCamera.mm', ADAPTER / 'IsiXVTKVolumeCrop.mm',
               ADAPTER / 'IsiXVTKVolumeActors.mm', ADAPTER / 'IsiXVTKVolumeScene.mm', ADAPTER / 'IsiXVTKOverlay.mm',
               ADAPTER / 'IsiXVTKSceneOverlay.mm', ADAPTER / 'IsiXVTKVolumePresentation.mm',
               ADAPTER / 'IsiXVTKVolumeInteraction.mm']
    plain = [SOURCES / 'Adapters/VTK/vtkHorosFixedPointVolumeRayCastMapper.cxx', SOURCES / 'Adapters/VTK/vtkHorosFixedPointVolumeRayCastMIPHelper.cxx',
             SOURCES / 'Adapters/VTK/SceneFactory.cxx']
    objects = []
    for index, source in enumerate(sources + plain):
        output = folder / f'{index}.o'
        language = ['-x', 'objective-c++', '-fobjc-arc'] if source.suffix == '.mm' else ['-x', 'c++']
        # Only the adapter's own folder and the app's VTK subclasses are on
        # the path: the adapter includes nothing else of the app.
        compiled = subprocess.run([*compiler, '-std=c++17', *language, '-c', '-I' + str(INSTALL / 'include'),
                                   '-I' + str(ADAPTER), '-iquote', str(SOURCES), str(source), '-o', str(output)],
                                  capture_output=True, text=True)
        if compiled.returncode != 0:
            print(compiled.stderr[-4000:], file=sys.stderr)
            print('FAIL: ' + source.name + ' does not compile on its own against VTK', file=sys.stderr)
            sys.exit(1)
        objects.append(str(output))
    linked = subprocess.run([*compiler, *objects, str(INSTALL / 'wlib/libVTK.a'), '-lz', '-framework', 'Foundation',
                             '-framework', 'QuartzCore', '-framework', 'CoreGraphics', '-o', str(folder / 'driver')],
                            capture_output=True, text=True)
    if linked.returncode != 0:
        print(linked.stderr[-4000:], file=sys.stderr)
        sys.exit(1)
    try:
        run = subprocess.run([str(folder / 'driver')], capture_output=True, text=True, timeout=60)
    except subprocess.TimeoutExpired:
        print('FAIL: the driver did not finish within 60 s', file=sys.stderr)
        sys.exit(1)
    print(run.stdout, end='')
    if run.returncode != 0:
        print(run.stderr[-2000:], file=sys.stderr)
        sys.exit(1)
