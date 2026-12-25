# IsiXPluginKit

IsiXPluginKit is the plugin API of IsiX DICOM Viewer, version 1: a small Swift
framework that a plugin compiles against, and that the application provides at
run time. A plugin is a `.isixplugin` bundle. It reaches viewers, images, ROIs
and the database through the kit's types only; no class or header of the
application is part of the API. Since IsiX DICOM Viewer 6.0 it is the plugin
API for new plugins; plugins made for Horos or OsiriX (`.horosplugin`,
`.osirixplugin`) still load as they are, through their own loader. The plugin template that builds against this SDK is at
[github.com/ThalesMMS/IsiXPluginTemplate](https://github.com/ThalesMMS/IsiXPluginTemplate).

## The bundle

| Item | Value |
| --- | --- |
| Extension | `.isixplugin` (`WRAPPER_EXTENSION = isixplugin`) |
| Package type | `CFBundlePackageType = BNDL` |
| Executable | a Mach-O bundle (`MACH_O_TYPE = mh_bundle`) or dynamic library, named by `CFBundleExecutable` |
| API version | `IsiXPluginAPIVersion`, an integer: `1` |
| Identity | `CFBundleIdentifier` (reverse DNS, yours), `CFBundleName`, `CFBundleShortVersionString` |
| Entry point | `NSPrincipalClass`: the class that adopts `IsiXPlugin`, qualified by its Swift module, `MyPlugin.MyPlugin` (in Xcode, `$(PRODUCT_MODULE_NAME).MyPlugin` in the Info.plist) |
| Capabilities | `IsiXPluginCapabilities`, an array of strings (below) |
| Minimum system | macOS 15.0 (`MACOSX_DEPLOYMENT_TARGET = 15.0`; `LSMinimumSystemVersion` if you set one) |
| Architectures | the application's: `arm64` for Apple silicon, `x86_64` for the Intel package; build both to serve both |
| Linking | link `IsiXPluginKit.framework` from the SDK; do not embed it, do not copy it into the bundle |

A Swift class without `@objc(Name)` is found only by its module-qualified
name: `NSPrincipalClass = MyPlugin` does not resolve. The class must be in the
bundle's own executable.

The application reads all of this before it loads any of the plugin's code,
and refuses the bundle, with the reason shown in the Plugins window, when:

- the Info.plist is missing or unreadable;
- `IsiXPluginAPIVersion` is missing, not an integer, zero or negative, or newer
  than the application supports;
- the identifier, the entry class or the executable is missing;
- a capability is unknown to the application;
- the executable has no slice for the architecture the application runs as, or
  needs a newer macOS;
- the bundle carries its own copy of IsiXPluginKit, or does not link it;
- the code for Apple silicon (`arm64`) is not signed: macOS runs it only
  signed, ad hoc at least (`codesign --sign - MyPlugin.isixplugin`);
- a `.isixplugin` bundle is a plugin of the former API: it has former
  Info.plist keys (`pluginType`, `MenuTitles`, ...) or links a former SDK
  framework. Renaming a `.horosplugin` or `.osirixplugin` to `.isixplugin`
  does not make it a version 1 plugin; keep its own extension and it loads
  through the loader of the former plugins.

After loading, the entry class must resolve in the plugin's executable and
adopt `IsiXPlugin`; otherwise the plugin is refused too.

## Capabilities

| String | Gives |
| --- | --- |
| `viewer.read` | viewers, their series, images, geometry and pixels; viewer events |
| `viewer.write` | committing pixels; setting the window level; opening a derived series in a new viewer |
| `roi` | reading, creating, measuring and removing ROIs; ROI events |
| `database.read` | studies, series, images (with their files) and albums of the local database; searching it; opening a series in a viewer |
| `database.write` | what the user edits: comments, state and report of studies and series, key images; creating albums and changing their studies |
| `database.import` | writing derived DICOM files of a study; importing files into the local database |
| `network.send` | the DICOM nodes of Locations with Send on; sending images of the database and DICOM files to them |
| `network.disabled` | with `network.send`, being told that the user turned DICOM sending off in IsiX apart from a failure of the node (`IsiXPluginError.sendingDisabled`) |
| `network.query` | the DICOM nodes of Locations with Query/Retrieve on; C-FIND of studies, series and the modality worklist |
| `xmlrpc` | XML-RPC methods of the plugin's own, answered through the application's XML-RPC interface |
| `report` | commands in the Report menu (`IsiXCommand.Placement.report`) and optional draft review with `database.read` |
| `viewer.4d` | opening several series of the database together in one viewer, each a phase (`IsiXDatabase.open4DViewer(forSeries:)`) |
| `roi.color` | with `roi`, setting the colour and opacity of a ROI when it is created and later (`IsiXROIDraft.color` and `opacity`, `IsiXROIUpdate.color` and `opacity`) |
| `roi.batch` | with `roi`, ROIs many at a time: `addROIs(_:)`, `rois(matching:)`, `updateROIs(matching:_:)` and `removeROIs(matching:)` |
| `roi.attributes` | with `roi`, setting a ROI's comment when it is created, and its group, lock and hidden state when it is created and later (`comment`, `group`, `isLocked` and `isHidden` of `IsiXROIDraft`; `group`, `isLocked` and `isHidden` of `IsiXROIUpdate`) |
| `roi.identity` | with `roi`, finding a ROI by an identifier kept from an earlier call or an earlier session (`roi(withID:)`) |
| `viewer.mask` | label masks laid over a viewer's series, with their labels' names, colours and visibility (`addMaskLayer(_:)`, `maskLayers()`, `updateMaskLayer(_:_:)`, `replaceMaskVoxels(_:slices:with:)` and `removeMaskLayer(_:)`) |
| `command.shortcut` | suggesting a keyboard shortcut for a command (`IsiXCommand.shortcut`) |
| `task.indeterminate` | telling that a task is under way without a fraction, after it reported one (`IsiXTaskProgress.reportIndeterminate(message:)`) |
| `dicom.seg` | mask layers saved as DICOM segmentation series, with `viewer.mask` (`saveMaskLayer(_:as:progress:)`), and segmentation series listed and read back as layer drafts, with `database.read` (`segmentations(forSeries:)`, `readSegmentation(seriesInstanceUID:ontoSeries:phase:progress:)` and `readSegmentationResult(seriesInstanceUID:ontoSeries:phase:progress:)`) |
| `viewer.mpr` | read MPR windows and measurements, receive mouse input and draw on individual planes, with `viewer.read` |
| `viewer.mpr.drive` | move the cross and align a 3D MPR plane, with `viewer.read` and `viewer.mpr` |
| `viewer.volume` | the images of a phase read as one volume off the main actor, with `viewer.read` (`volume(phase:progress:)`), and the statistics of a region over the volume: a set of ROIs, with `roi` (`volumeStatistics(of:progress:)`), or one label of a mask layer, with `viewer.mask` (`volumeStatistics(ofLabel:inMaskLayer:progress:)`) |
| `viewer.source` | a result refused when the images it was computed from are no longer where they were read: `sourceGeometry` of `IsiXMaskLayerDraft` and `IsiXDerivedSeries`, and `addROIs(_:sourceGeometry:)`, each with the capability of its call |
| `viewer.unit` | the unit of a derived series, with `viewer.write`: `valueUnit` of `IsiXDerivedSeries` |
| `database.record` | the series and images of one study of the database when others have the same DICOM identifiers, with `database.read` (`series(of:)`, `images(of:)`) |
| `database.identity` | which local database the calls read, and holding to it: `info()` and `pinned()` of `IsiXDatabase` |
| `database.arrival` | being told when a study stopped arriving (`IsiXEvent.studyArrived`), with `database.read` |
| `database.series` | naming one series of the database when it split a DICOM series in several (`IsiXSeries.databaseKey`) |
| `database.modality` | writing a derived series of the modality of the image it was made from, with `database.import` (`IsiXDerivedSeriesRequest.keepsSourceModality`) |

A call that needs a capability the plugin did not declare throws
`IsiXPluginError.capabilityNotDeclared`.

## The entry point and its lifecycle

```swift
import IsiXPluginKit

public final class MyPlugin: IsiXPlugin {
    private var observation: IsiXObservation?

    public init() {}

    public func activate(with context: IsiXPluginContext) throws {
        try context.register(IsiXCommand(id: "measure", title: "Measure Slice",
                                         placement: .imageFilters, requirement: .viewer)) { invocation in
            guard let viewer = invocation.viewer else { return }
            let image = try viewer.image()                  // a copy, owned by the plugin
            try context.startTask(named: "Measure") { progress in
                let pixels = image.scalarPixels             // read off the main actor
                // ...
            }
        }
        observation = try context.observe([.sliceChanged, .viewerWillClose]) { event in
            // main actor
        }
    }

    public func deactivate() {}
}
```

- The application creates the plugin once, with `init()`, after the bundle
  passed its checks, and calls `activate(with:)` once. If `activate` throws,
  everything the plugin registered is removed and it is not called again.
- `deactivate()` is called once before the application quits, after the host
  has cancelled the plugin's tasks and removed its observations and commands.
- `IsiXPlugin`, `IsiXPluginContext`, `IsiXViewer`, `IsiXDatabase` and command
  handlers are on the main actor. Use `startTask(named:_:)` for long work.

## Commands

`register(_:handler:)` adds a menu item. The placement chooses the menu (the
viewer's image filters or ROI tools, the database window's plugins, the
plugins of reporting, or other plugins); the command's `id` is what identifies
it, the title is only shown. A
command with `requirement: .viewer` is disabled while no 2D viewer is open, and
is never called without one; its invocation carries the frontmost viewer. An
error the handler throws is shown to the user: its
`LocalizedError.errorDescription` when it has one (the kit's own
`IsiXPluginError` does), the localized description of a Cocoa error, or else
its description. Give your errors a sentence the user can act on.

`placement: .report` puts the command in Plugins > Report, the menu of
structured reports, scores and reading forms. It needs the `report`
capability; without it `register` throws `capabilityNotDeclared`. The menu
and the capability came after the first version 1 applications (see
Compatibility).

**Reviewing a draft with the study's report**

`context.reviewReportDraft(studyInstanceUID:seriesInstanceUID:revision:operation:text:isCurrent:completion:)`
offers plain text to the host's RTF editor. It needs `report` and
`database.read`. Supply an immutable revision identifier, a fresh operation
UUID for each user request and the reviewed text (up to 1 MiB in UTF-8).
Keep the same operation pending while the user reviews it. The host checks
the study, series, lock, validation state and document again before insertion.
In `isCurrent`, recheck the source viewer, series, revision and preview.
Return false if any have changed or the preview has closed.

A false return from `reviewReportDraft` means no review started. Offer an
explicit manual copy or export in that case. This also works on earlier v1
runtimes without the optional bridge. A true return means the host opened a
review. While the plugin is active, the main-actor completion reports
`true` for insertion, `false` for refusal or `nil` for cancellation.
The user chooses whether to append or insert at the cursor. Editing and saving
a separate copy stay under the user's control. This API does not require
`database.write` and never attaches, replaces or signs a report.

A command can suggest a keyboard shortcut for itself, with the
`command.shortcut` capability:

```swift
try context.register(IsiXCommand(id: "segment", title: "Segment", placement: .imageFilters,
                                 shortcut: IsiXKeyboardShortcut("g", modifiers: [.command, .option]))) { _ in }
```

The shortcut is a suggestion. The user's shortcuts are in the application's
shortcuts panel (Settings), which lists every command of a version 1 plugin,
with or without a suggestion. The first time the application sees the
suggestion, keys that nothing else has become the command's shortcut there,
and the user changes or removes it as any other. Keys that a menu command or
a shortcut of the user has are not taken: the
command stays without a shortcut until the user gives it one in the panel,
and the application's log says so. A suggestion is offered once: a shortcut
the user removed does not come back. The key is one character, not a space;
a shortcut with none of Command, Option and Control gets Command. Without the
capability, or with a key that is not one, `register` throws and the command
is not added.

An Objective-C or C++ exception that escapes a command is caught by the
application, shown to the user and recorded in the plugin's loading details;
the plugin stays loaded. One that escapes `activate(with:)` fails the
plugin, as a thrown error does: what it registered is removed, it is not
loaded, and the reason is in its loading details. Nothing between the throw and the application is
cleaned up: Swift `defer` blocks do not run and what those frames held leaks.
Catch the exceptions of the libraries you use inside your own code, and turn
them into a thrown Swift error.

## Viewers, images and geometry

`IsiXViewer` is a handle: it does not keep the viewer open. Once the user
closes the window, `isOpen` is false and every call throws
`IsiXPluginError.viewerClosed`.

`image(slice:phase:)` returns an `IsiXImage`, a copy of one image:

- `pixels`: `.float32` for grayscale, one Float32 sample per pixel in modality
  units (stored values after rescale slope and intercept, or SUV when
  `attributes.isSUV`), or `.rgba8` for colour images. Row-major,
  `width * height * channels` samples.
- `geometry`: rows, columns, `rowSpacing` and `columnSpacing` (Pixel Spacing),
  `imagePosition` (Image Position Patient), `rowDirection` and
  `columnDirection` (Image Orientation Patient), slice thickness, interval and
  location. The centre of the pixel at column `c`, row `r` is
  `imagePosition + rowDirection * (c * columnSpacing) + columnDirection * (r * rowSpacing)`;
  `patientPoint(of:)` and `pixelPoint(of:)` convert. Pixel coordinates put the
  centre of the first pixel at (0, 0).
- `attributes`: modality, UIDs, echo and repetition time, acquisition date,
  rescale, SUV.
- `try viewer.planarCalibration(slice:phase:)` requires `viewer.read` and
  returns a copy for that frame. Older v1 hosts return nil. Use the
  zero-based inclusive bounds of each ultrasound region, its spatial format,
  data type and both unit codes before interpreting the signed deltas.
  For a single applicable 2D tissue region with both units in centimetres,
  multiply the X and Y increments by 10 separately for mm per pixel.
  Never substitute the global spacing for a missing regional calibration.
  Radiographs expose view position, patient orientation and the declared
  collimator shapes. Coordinates in these shapes are **one-based** as in
  DICOM, with circle centres and polygon vertices given row first. An empty
  dictionary indicates no declared shapes. An empty coordinate list for a
  named shape indicates invalid or unsupported data.

`geometry(slice:phase:)` and `attributes(slice:phase:)` return the geometry
and the attributes of an image without copying its pixels: walking the slices
of a series to find where a point lies, or the acquisition time of each phase,
costs no pixel copies.

`setCurrentSlice(_:)` shows another slice of the phase shown;
`setCurrentPhase(_:)` another phase of a 4D series, at the same slice.

### Volumes

With `viewer.volume`, `volume(phase:progress:)` returns every image of a
phase, the one shown by default, as one `IsiXVolume`: `columns * rows *
slices` Float32 voxels, the values `image(slice:phase:)` gives for each image
(modality units, or SUV), slice after slice in the order of `slice` and row
after row, with the geometry and the attributes of each slice. The voxel at
column `c`, row `r` and slice `s` is `volume[c, r, s]`, or
`voxels[(s * rows + r) * columns + c]`; `values(ofSlice:)` lends one slice
without a copy. `columnSpacing`, `rowSpacing` and `sliceSpacing` (the distance
from the first slice to the last along the normal of the first, over the
intervals between them) give the size of a voxel, `voxelVolume` its volume.

The application waits until the series has loaded, then copies the images
straight into the block off the main actor: the block is the only copy, 300
MB for 300 images of 512 x 512, and the viewer stays responsive while it
fills. Call it from a task and pass its progress, which it reports to and
whose cancellation stops it with `CancellationError`. It throws `staleImage`
when an image changed while it was copied (a filter, a commit, another series
loaded): read again. A colour series has no volume of values
(`invalidValue`), and images of different sizes make none
(`dimensionMismatch`). Slices nobody acquired make none either: one whose file
is incomplete or cannot be read, which would read as zeros, and one the viewer
inserted empty to fill a spacing gap. The call throws `hostFailure` with a text
for the user, in the application's language, that names the slices by the
numbers the viewer shows: show it, and do not replace it by one of your own.
`volumeStatistics(ofLabel:inMaskLayer:progress:)` refuses such a phase, and
`volumeStatistics(of:progress:)` a ROI on such a slice.

```swift
try context.startTask(named: "Histogram") { progress in
    let volume = try await viewer.volume(progress: progress)
    var bins = [Int](repeating: 0, count: 256)
    for value in volume.voxels { bins[Int(min(max((value + 1024) / 16, 0), 255))] += 1 }
}
```

`volumeStatistics(of:progress:)` (with `roi`) measures a set of ROIs of one
phase over the images they lie on, as one region: on each image, the pixels
`statistics(of:)` measures for each ROI, a pixel inside two ROIs counted once.
The ROIs enclose an area: rectangles, ovals, polygons and brushes; another
kind throws `unsupportedROIKind`, ROIs of several phases `invalidROI`.
`volumeStatistics(ofLabel:inMaskLayer:progress:)` (with `viewer.mask`)
measures the voxels of a mask layer that hold one label, over every image of
the layer's phase, off the main actor. Each slice of the layer is measured on
the image that lies where the slice was laid, whatever the order of the stack
since; it throws `dimensionMismatch` when a slice has no image there. Both return an `IsiXVolumeStatistics`:
the voxel count, mean, sample standard deviation (n - 1), minimum, maximum and
sum of the values, and `volume`, the voxels times the pixel spacing of their
image times the slice spacing of the phase, in mm³ (`volumeInMilliliters` in
ml). Without the ROIs of an image overlapping, the voxel count and the sum are
those of the 2D statistics of the ROIs added up, and the mean and deviation
those of their pixels taken together.

Where the file maps its pixels to physical values (Real World Value Mapping),
the statistics of ROIs, `volumeStatistics(of:progress:)` included, are of those
values, as the label of the ROI shows them. A pixel without a value counts in
`volume` and not in `voxelCount`, the mean or the sum. ROIs whose values are of
different quantities or units, or whose mapping is ambiguous, are not measured
together: the call throws `hostFailure` with a text for the user.
`volume(phase:progress:)` and the statistics of a label read the images'
pixels, without that mapping.

### Derived series

`openDerivedSeries(_:)` (needs `viewer.write`) opens a new viewer on a series
the plugin computed: each `IsiXDerivedImage` names the image of the viewer it
replaces (`sourceSlice`, `sourcePhase`) and carries Float32 pixels of that
image's size. The new images keep their sources' geometry, patient and study;
the series lives in memory and is not stored. The call returns the new
viewer's handle. A map computed in a task is opened from the main actor once
the task is done; look the source viewer up again with `viewer(withID:)` and
open nothing if it closed meanwhile. The images may also have changed order:
give the geometry read with them, as below, and see "Results of a task".

```swift
let source = try viewer.geometry(slice: 0, phase: 0)   // read with the pixels, before the task
// ... once the task is done:
let map = IsiXDerivedImage(sourceSlice: 0, sourcePhase: 0,
                           pixels: try IsiXPixelBuffer(width: w, height: h, samples: values))
var series = IsiXDerivedSeries(images: [map])
series.sourceGeometry = [source]                        // needs viewer.source
series.valueUnit = .named("ml/100 ml/min")              // needs viewer.unit
let mapViewer = try viewer.openDerivedSeries(series)
```

`valueUnit` says what the values measure. The application writes that unit in
the labels of the ROIs, in the statistics and beside the value under the
mouse: `.named(_:)` for a map with a unit of its own, `.source` for images
that keep the unit of theirs, as a filtered CT keeps HU. Without it the values
have no unit: a map computed from a CT is not in HU, nor a ratio of two PETs
in SUV, and the application no longer writes those beside them.

### Ownership and lifetime

- Everything the kit returns is a value the plugin owns: images, geometry,
  ROIs, statistics, studies and series are `Sendable` copies. They stay valid
  after the viewer closes and can be read on any thread.
- No pointer into the application's memory reaches the plugin.
  `IsiXPixelBuffer.withUnsafeBufferPointer` and
  `withUnsafeMutableBufferPointer` lend the plugin's own samples for the
  duration of the closure only; do not let the pointer escape.
- To change pixels, change a copy and commit it:
  `try viewer.commit(.float32(changed), replacing: image)`. The commit is
  refused with `staleImage` if the image changed or was replaced since it was
  read (for example by another commit, or by the viewer loading another
  series), and with `dimensionMismatch` if the size or format differ. A commit
  changes the image in memory; source files are never written.

## ROIs

`rois(slice:phase:)` lists the ROIs of an image as `IsiXROI` values: kind,
name, comment, slice, phase, points in pixel coordinates and in patient
coordinates, whether it is selected and whether the viewer shows its text box
(name and measurements). An outline the user drew freehand is of kind `pencil`,
which a plugin only reads. `updateROI(_:_:)` changes a ROI in place, keeping its
identifier: an `IsiXROIUpdate` sets its points, name, comment, selection or
text box, and turns a rectangle or an oval into the polygon of the points it
is given, as the application does when it rotates one. `addROI(_:)` creates a point, line, rectangle, oval, polygon,
polyline, angle or text from an `IsiXROIDraft`; rectangles and ovals take two
opposite corners, an angle three points with its vertex the second, and a
text one point, its middle: the text shown is the ROI's name, with its
comment under it. `IsiXROIDraft(mask:)` creates a brush ROI from an `IsiXROIMask`: the
values of a rectangle of the image, non-zero inside, from its top left pixel;
the pixels outside the image are left out, and a mask with nothing inside is
refused. With `roi` and `roi.identity`, `viewer.brushMask(of: id)` returns a
copy of a brush in image pixels, clipped to its own image and positioned by
`column` and `row`. Read the mask again to see later edits. The method returns
`nil` on hosts without brush access. A supported host throws for a missing,
empty or non-brush ROI. Reading the mask never selects or modifies the ROI.

A ROI's colour and opacity are set when it is created, with `color` and
`opacity` of the draft, and changed later, with `color` and `opacity` of an
`IsiXROIUpdate`; both need the `roi.color` capability. `IsiXROIColor` takes
red, green and blue from 0 to 1, and an opacity goes from 0 (transparent) to
1; a value outside that range is refused with `invalidROI`. Left nil, the ROI
keeps the application's default for its kind and an update keeps what the
ROI has; setting them for a plugin's ROI does not change that default. The
colour is a text ROI's text, a brush ROI's region and the outline of the
other kinds. `IsiXROI`
reports the colour and opacity it has; the application keeps each component
with 16 bits, so a colour read back can differ from the one set by less than
1/65535:

    let draft = IsiXROIDraft(mask: mask, name: "liver", slice: 12,
                             color: IsiXROIColor(red: 0.8, green: 0.3, blue: 0.2), opacity: 0.5)
    let roi = try viewer.addROI(draft)
    try viewer.updateROI(roi.id, IsiXROIUpdate(opacity: 0.8))

With the `roi.attributes` capability a draft also sets the ROI's `comment`,
and a draft or an update its `group`, `isLocked` and `isHidden`; `IsiXROI`
reports the three without it. A locked ROI cannot be moved, changed or
deleted by the user; a hidden one is neither drawn nor clicked, and stays in
the series. `IsiXROIGroup()` is a new group and `IsiXROIGroup.none` takes a
ROI out of its group. The ROIs of a group on one image are selected and moved
together by the user; a plugin also uses a group to name the ROIs it made, on
any number of images. All four are saved with the ROI. The lock
holds the user's hand, not a plugin's: `updateROI(_:_:)` and
`removeROI(_:)` act on a locked ROI as on any other.

### Many ROIs at a time

A segmentation leaves thousands of ROIs. `addROI(_:)` tells the application
of each ROI and redraws for each; with the `roi.batch` capability
`addROIs(_:)` creates the ROIs of an array of drafts, on any images of the
series, tells the application once and redraws once. Every draft is checked
first: if one is refused the call throws and no ROI is made.

An `IsiXROIQuery` names ROIs over the whole series by any of identifier,
group, name, beginning of the name, kind, slices, phase, lock and hidden
state; every criterion given must hold, and `IsiXROIQuery.all` names every
ROI. `rois(matching:)` lists them, `updateROIs(matching:_:)` changes them in
the same way (anything an update has but points and a kind) and
`removeROIs(matching:)` removes them, locked or not; the last two return how
many ROIs there were:

    let liver = IsiXROIGroup()
    try viewer.addROIs(masks.enumerated().map { slice, mask in
        IsiXROIDraft(mask: mask, name: "liver", slice: slice, group: liver)
    })
    try viewer.updateROIs(matching: IsiXROIQuery(group: liver), IsiXROIUpdate(isHidden: true))
    try viewer.removeROIs(matching: IsiXROIQuery(group: liver, slices: 0...9))

An observation gets `roiChanged` for each ROI of a batch, after the whole
batch is done. An application without these calls answers them one ROI at a
time, with the same result.

### Identifiers

`IsiXROI.id` names one ROI for as long as it exists, and is saved with it:
the same ROI has the same identifier after the series is closed and opened
again, in this or another session. Keep `id.description` with your own data,
make the identifier again with `IsiXROIID(uuidString:)`, and
`roi(withID:)` (capability `roi.identity`) finds the ROI on whichever image
it is, or throws `roiNotFound`.

- A ROI saved before identifiers existed gets one the first time a plugin is
  told of it, and keeps it once the series' ROIs are saved again.
- A copy is another ROI: pasted or duplicated beside its original, it has
  another identifier. A ROI deleted and put back by Undo is the same ROI.
- The identifier is saved where the application saves the ROI. A ROI exported
  to another format (DICOM SR, a ROI file read by another program) and read
  back may come with a new one.
- A Length that a ratio uses, and the ratio's label, are named by the ratio:
  a copy of one of them has another identifier, which is not saved, and is
  named again in each session.

`statistics(of:)` asks the application for mean, standard deviation,
minimum, maximum and sum, area in mm² for closed shapes and length in mm for
lines.
`statistics(of:slice:phase:)` measures the same outline on another image of
the viewer, for instance the same slice in every phase of a 4D series, as a
time-intensity curve needs.

## Events

`observe(_:_:)` delivers, on the main actor: `viewerOpened` (a viewer finished
loading its series, also when it replaced its series), `viewerWillClose`,
`sliceChanged` and `roiChanged` (added, modified, removed, selected), and, with
`database.read`, `imagesAdded`: images entered the local database (imported,
received, retrieved), one batch at a time, with the SOP Instance UIDs received
from the network by the AE title that sent them. Keep the
returned `IsiXObservation`: the handler is called until `invalidate()`, until
the observation is released, or until the plugin is deactivated, whichever
comes first.

`imagesAdded` comes twice for each batch: with the images added, and once more,
with `isComplete`, with every image of the batch, those the database already
had included, as when an exam is sent again. `isComplete` ends a batch, not an
exam: an exam received from the network arrives in several batches, each with a
part of its images.

`studyArrived` (with `database.read` and `database.arrival`) is the event to
start from when the whole exam is needed. It gives a study once no image of it
came for a while, at least 30 seconds and longer when the user has the incoming
folder looked at less often. It is a pause, not a promise: images that come
later give the event again when they stop, so work done for a study must bear
being repeated. Images the plugin itself adds to the study count too: a plugin
that writes a series for each study told must recognize its own. An exam still
arriving when the application quits gives no event.

## Mouse and keys on the image

`interceptInput(_:_:)` (needs `viewer.read`) gives the plugin the events of
the images of the open 2D viewers, on the main actor, before the viewer acts
on them: `mouseDown`, `mouseDragged` and `mouseUp` of the left button, and
`keyDown`. Each `IsiXViewerInput` names the viewer, the image shown, the
position on that image in pixel coordinates (the centre of the first pixel at
(0, 0)), the modifier keys, the click count, the characters of a key, and the
position in the viewer's window. Return true and the viewer does nothing else
with the event, as a tool that places a point with a click needs; return
false and the viewer goes on as usual. Every plugin that takes the event's
kind is asked. The token works as an observation's.

```swift
input = try context.interceptInput([.mouseDown]) { event in
    guard placingSeed else { return false }
    seed = (event.viewerID, event.position.slice, event.location)
    return true
}
```

## Drawing over the image

`addOverlay(_:)` on a viewer (needs `viewer.read`) draws over its image each
time the viewer draws it. The handler gets an `IsiXOverlayContext`: a
`CGContext` whose user space is the image's pixel coordinates (one unit per
pixel, x along the columns, y down the rows, the centre of the first pixel at
(0, 0)), with the viewer's zoom, panning, rotation and flips applied; the
image drawn (`position`); and `pointSize`, the length of one point of the
screen in pixels, for lines and marks that keep their size at any zoom. What
is drawn lies over the image and the ROIs, beneath the viewer's text. The
handler runs while the viewer draws, on the main actor, in a graphics state of
its own: keep it short, and call `setNeedsDisplay()` when what it draws
changes. Drawing stops when the returned token is invalidated or released,
the viewer closes or the plugin is deactivated. OpenGL is not available.

```swift
overlay = try viewer.addOverlay { overlay in
    let c = overlay.cgContext
    c.setStrokeColor(red: 0, green: 1, blue: 0.5, alpha: 1)
    c.setLineWidth(2 * overlay.pointSize)
    c.stroke(CGRect(x: seed.x - 5, y: seed.y - 5, width: 10, height: 10))
}
```

## MPR windows

Declare `viewer.read` and `viewer.mpr`. Call `context.mprWindows()` for
windows already open. Keep the token from `context.observeMPR` for
`.opened`, `.planesChanged` and `.willClose`. Match the UUID to
`IsiXMPRWindow.id`. Movement notifications are grouped on the main queue
and a release schedules a final update. A handle held after a window
closes throws `viewerClosed` on a snapshot.

`try window.snapshot()` gives the source viewer ID, phase, cross in patient
millimetres when the planes intersect, and the available planes. A 3D MPR
or curved MPR window exposes its three oblique planes. An orthogonal
window exposes the original, X and Y reslices in that order. Use each
plane's zero-based `index` and check `isInteractive` before requesting
input from the user. The stretched and straightened images are excluded.

The plane's geometry uses the centre of pixel (0, 0), matching mask
sampling. It includes the in-plane axes and spacing. The plane also gives
the normal, projection, slab thickness in millimetres and visible plane
measurements with `patientPoints`. A point stored in the source viewer
can snap to the nearest slice. Use the mouse event for an unsnapped point.

```swift
input = try context.interceptMPRInput { event in
    guard picking, event.kind == .mouseDown else { return false }
    record(event.windowID, event.plane.index, event.patientPoint)
    return true
}
overlay = try window.addOverlay(on: 0) { plane, canvas in
    let point = plane.geometry.pixelPoint(of: landmark)
    canvas.strokeEllipse(in: CGRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6))
}
```

The MPR handler is separate from 2D input. Returning true on mouse down
takes the whole press, including drag and release. Keep the observation
tokens alive. Overlay coordinates are plane pixels with no extra half-pixel
offset. Call `window.setNeedsDisplay(on:)` when your marks change.

With `viewer.mpr.drive`, call `try window.moveCross(to: point)` or, in
3D MPR, `try window.align(index, through: a, b, c)`. Supply finite patient
coordinates in millimetres. Alignment places the cross at a, orients the
row toward b and rotates all three cameras together so the chosen plane
contains c. Collinear points are rejected. Moving during a press throws.
A request made in the release handler runs on the next main queue turn
if the window remains open and no new press has started.

## Label masks

With `viewer.mask`, a plugin lays a label volume over a viewer's series - a
segmentation, an atlas, the output of a model - and the viewer draws, over
each image, the labels of its slice, each in its colour, blended over the
picture after the fused series and the inversion. `IsiXLabelVolume` holds one
label per voxel: the columns and rows of the series' images by its number of
slices, slice after slice in the order of the viewer's slices (`slice` of
the other calls), row after row; 0 is no label, `uint8` storage holds up to
255 labels, `uint16` up to 65535. The application keeps the bytes as they
are, without a copy: build them in a task and hand them over.

```swift
let series = try viewer.series(), image = try viewer.geometry()
let volume = try IsiXLabelVolume(columns: image.columns, rows: image.rows, slices: series.sliceCount,
                                 storage: .uint8(labels))
let layer = try viewer.addMaskLayer(IsiXMaskLayerDraft(name: "Organs", labels: organs, volume: volume))
// Hide one label of a hundred: give that label alone.
var liver = organs[6]
liver.isVisible = false
try viewer.updateMaskLayer(layer.id, IsiXMaskLayerUpdate(labels: [liver]))
```

- A layer lies on one phase of the series (`IsiXMaskLayerDraft.phase`, the
  phase shown by default). A viewer holds four layers at most, drawn in the
  order laid.
- `updateMaskLayer(_:_:)` changes the name, the opacity, the visibility and
  the labels: each label given takes the place of the layer's label of the
  same value, or joins them, and the others stay. It copies no voxel.
  `replaceMaskVoxels(_:slices:with:)` replaces the labels of some slices,
  numbered as in the layer's volume, in the order it was given: they stay the
  same when the viewer turns its stack end for end.
- A label's opacity is times the layer's. A value without a label, and a
  hidden label, are not drawn.
- The layer goes, unsaved and without a question, when the viewer shows
  another series or closes; a call on it then throws `maskLayerNotFound`.
  An image shown later at another place than its slice had - the series
  resliced in another orientation, or turned end for end - and the planes of
  the 3D MPR, of the orthogonal MPR and of the curved MPR window opened from
  the viewer show the layer's labels sampled on their plane, nearest voxel,
  and nothing outside the volume; a thick slab shows those of its middle
  plane. Without the images' position, orientation and pixel spacing, only
  the images the layer was laid on show it.

### Segmentation series

With `dicom.seg`, a layer is saved as a DICOM segmentation series of the
viewer's study, in the database, and segmentation series are read back as
layer drafts. Both run off the main actor: call them from a task and pass its
progress, which they report to and whose cancellation stops them with
`CancellationError`.

```swift
let viewer = invocation.viewer!, database = try context.database()
try context.startTask(named: "Save organs") { progress in
    let uid = try await viewer.saveMaskLayer(layer.id, as: IsiXSegmentationOptions(algorithmName: "Organs", algorithmVersion: "2.1"),
                                             progress: progress)
    // Later, on the same series: list its segmentations and lay the first again.
    let series = try await viewer.series().seriesInstanceUID!
    if let first = try await database.segmentations(forSeries: series).first {
        for draft in try await database.readSegmentation(seriesInstanceUID: first.seriesInstanceUID, ontoSeries: series,
                                                         progress: progress) {
            try await viewer.addMaskLayer(draft)
        }
    }
}
```

- `saveMaskLayer(_:as:progress:)` needs `viewer.mask` and `dicom.seg`. Each
  label becomes a segment with its name, its colour (as CIELab) and its
  codes, tissue when it has none; voxels whose value has no label are
  written as background. The frames lie where the images of the layer's
  phase lie and name them. The new series joins the study, and the layer's
  `savedSeriesInstanceUID` becomes its UID. `IsiXSegmentationOptions`
  chooses a label map (the default: every label keeps its value) or BINARY
  (for software that reads no label map: the labels present are numbered
  from 1), the series description (the layer's name by default), and the
  algorithm: without a name the segments are written as made by hand.
- `segmentations(forSeries:)` needs `database.read` and `dicom.seg`: the
  segmentation and label map series of the study that reference the
  series, from their headers, with their kind, segment count and date.
- `readSegmentation(seriesInstanceUID:ontoSeries:phase:progress:)` needs the
  same, and a viewer that shows `ontoSeries`. Each frame lies on the image it
  names or, without one the series holds, on the image at its position; a
  segmentation made on another grid throws `dimensionMismatch`. A label map
  gives one draft whose labels keep their values. BINARY and FRACTIONAL
  segments are valued by their numbers, a fractional voxel inside from half
  the maximum value; segments that overlap go to further drafts, four at
  most, the last taking the rest over what it holds.
- `readSegmentationResult(seriesInstanceUID:ontoSeries:phase:progress:)`
  reads the same drafts and says whether they are all of the series:
  `isIncomplete` is true when segments that overlap needed more than the four
  drafts, so that the last holds the rest laid over what it had and segments
  were left out where they overlap. Tell the user, or lay the drafts in
  another viewer of the series.

## Tasks and cancellation

`startTask(named:_:)` runs an `async` operation off the main actor and returns
an `IsiXTask`. The host cancels it when the plugin is deactivated; the plugin
can cancel it, for example when `viewerWillClose` arrives for the viewer it
works on. Check `Task.isCancelled` or `progress.isCancelled` and return. Work on
copies only; to show a result, hop to the main actor (`await MainActor.run`).

A running task is listed in the application's Activity panel, with the work
the application itself has under way: the plugin's name and the task's, a
progress bar, the last message and a Cancel button.

```swift
try context.startTask(named: "Segment") { progress in
    for (index, slice) in slices.enumerated() {
        if progress.isCancelled { return }
        progress.report(Double(index) / Double(slices.count), message: "Slice \(index + 1) of \(slices.count)")
        try await segment(slice)
    }
}
```

- The name is the title of the row. Give the task a name the user recognizes.
- Until the first `progress.report(_:message:)` the bar shows work with no
  known end; from then on it shows the fraction, from 0 to 1.
  `progress.reportIndeterminate(message:)` goes back to work with no known
  end, for a phase that cannot say how far it is; it needs the
  `task.indeterminate` capability.
- The message is one line of status under the title; a report without one
  leaves the last.
- Cancel in the panel is `IsiXTask.cancel()`: the operation sees
  `Task.isCancelled` and `progress.isCancelled`. The row stays until the
  operation returns or throws, so stop soon after.
- The row leaves the list when the operation ends, however it ends.

In applications before the listing, a task ran the same way and nothing
showed it; a plugin needs no capability to be listed.

### Results of a task

A result goes back by slice number, and the number may name another image by
then. The application turns the stack of a viewer end for end when the user
opens a 3D MPR, a MIP or a volume rendering of it or chooses a thick slab;
the viewer and its identifier stay the same and no event tells of it. A mask,
ROIs or a map delivered afterwards would lie on the mirrored slices.

With `viewer.source`, give the geometry of the images as they were read, and
the call throws `staleImage` and creates nothing when one of them lies
elsewhere now:

- `IsiXMaskLayerDraft.sourceGeometry`: one for each slice of the volume, such
  as `IsiXVolume.geometries`;
- `IsiXDerivedSeries.sourceGeometry`: that of the source of each image;
- `addROIs(_:sourceGeometry:)`: that of the image of each draft.

```swift
let volume = try await viewer.volume(progress: progress)
var draft = IsiXMaskLayerDraft(name: "Organs", labels: organs, volume: try await segment(volume), phase: volume.phase)
draft.sourceGeometry = volume.geometries
try await viewer.addMaskLayer(draft)
```

Only the position and the orientation are compared: the slice interval is
measured again on images that did not move. Another count of geometries
throws `dimensionMismatch`. Images without a position in the patient cannot
be told apart this way. On `staleImage`, read the series again and compute
again, or put the result in the new order yourself by comparing the geometry.

## Database

`context.database()` gives `selectedStudies()`, `study(withInstanceUID:)`,
`series(inStudy:)` (with `database.read`) and `importFiles(at:)` (with
`database.import`). Results are copies; database objects never reach the
plugin. Imported files are copied into the database, which owns the copies; the
plugin's files are only read. The result lists the studies and series created
and, per file, what could not be imported.

`writeDerivedSeries(_:)` (needs `database.import`) writes colour images
(`.rgba8`) as a new series of secondary capture DICOM files of a study of the
database: the application's DICOM writer copies the patient and the study from
an image of that study. The files are written to a new temporary folder and
returned in order; nothing is added to the database until the plugin imports
them with `importFiles(at:)`. The files are the plugin's: remove them once
imported.

```swift
let database = try context.database()
guard let study = try await database.selectedStudies().first else { return }
let files = try await database.writeDerivedSeries(
    IsiXDerivedSeriesRequest(studyInstanceUID: study.studyInstanceUID, seriesDescription: "Photos", images: [.rgba8(pixels)]))
let result = try await database.importFiles(at: files)
```

While a plugin awaits either call the application goes on working: the import
copies and indexes on another thread, and the writer lets other work in between
two images. Cancelling the task that waits, as Cancel does in the Activity
panel, throws `CancellationError`: files written or copied so far are removed,
and images already in the database stay there.

Grayscale images (`.float32`, in modality units) are written too, as signed
16-bit samples with a Rescale Slope: exactly when every value is whole and
from -32768 to 32767, otherwise scaled to that range (within half a step of
the slope). A request can name the image whose patient and study the
files copy (`sourceSOPInstanceUID`), continue a series written before
(`seriesInstanceUID`, `firstInstanceNumber`), and give a series number, a
window and the geometry of each image. Without a number, a request that
continues a series takes the one the series has in the study, or one made from
its UID, the same each time; a request that names no series makes a number from
the time. The database keeps images of one series with different numbers as
different series, so give each request the number you gave the first. A window or a geometry with a value that
is not a finite number, as one computed from a map with NaN, throws
`invalidValue` and nothing is written.

The files are secondary captures (modality SC, values without a unit), which is
right for a photo or a map. For images that measure what their source does, as a
CT with less noise, `keepsSourceModality` (with `database.modality`) writes the
modality, the SOP class and the unit of the image named in
`sourceSOPInstanceUID`, so that the series opens as a CT in HU, an MR or a PET.
It takes grayscale images alone, in the unit of the source's file: for a PET,
not in SUV.

Each of these calls has a synchronous form of the same name, for code on the
main actor that cannot wait (`try database.importFiles(at: files)`), and the
rest of the database is synchronous, on the main actor, as viewers are:

- `selection()` (the studies and the series selected in the database window),
  `studies(matching:)` with an `IsiXStudyQuery` (identifiers, patient name,
  description, modality, comment, dates, state, limit), `series(withInstanceUID:)`,
  `images(inSeries:)` and `images(withSOPInstanceUID:)`: `IsiXDatabaseImage`
  gives an image's attributes and its file, which the plugin reads and never
  changes; `series(of:)` and `images(of:)` (with `database.record`) take a
  record in place of a UID, as below; `albums()` and `studies(inAlbum:)`; `openViewer(forSeries:)` opens a
  series in a new 2D viewer (`database.read`).
- `open4DViewer(forSeries:)` (`database.read` and `viewer.4d`) opens several
  series together in one new 2D viewer, each series a phase of it, in the
  order given: the echoes of a multi-echo acquisition, or one volume at
  several times. Echoes that came as one DICOM series are named by their keys, as
  below. The viewer plays them as its 4D series, and the plugin
  reads them phase by phase (`image(slice:phase:)`, `setCurrentPhase(_:)`,
  `statistics(of:slice:phase:)`). It takes at least two series, each named
  once, all with the same number of images and images of one size:
  otherwise it throws `invalidValue`, which says which series differs, or
  `notFound` for a series the database lacks, and opens nothing. The call
  and the capability came after the first version 1 applications (see
  Compatibility).
- `updateStudy(_:_:)`, `updateSeries(_:_:)`, `updateImage(_:frame:_:)`
  (`database.write`) change the comment fields, the state (an index of
  `IsiXDatabase.stateNames`), the report (a web address or the path of a file)
  and the lock of a study, and the key image flag. The application checks the
  values, sets them as the user's edits set them, and saves; a value it does not
  accept throws `IsiXPluginError.invalidValue` and changes nothing.
- `createAlbum(named:)`, `addStudies(_:toAlbum:)`, `removeStudies(_:fromAlbum:)`
  (`database.write`): a smart album keeps the studies its rule selects, and
  changing them throws `invalidValue`; an unknown study throws `notFound` and
  nothing is added.

### Studies with the same identifiers

A Study Instance UID can name more than one study of the database: an exam
and its anonymized copy, when the anonymization kept the UIDs, or two parts of
an exam that arrived with different patient names. `series(inStudy:)` and
`images(inSeries:)` give what every one of them has under the UID. A plugin
that starts from a selection, or writes anything about the patient, asks by
the record instead, with `database.record`:

```swift
for study in try database.selection().studies {
    for series in try database.series(of: study) {
        let files = try database.images(of: series).compactMap(\.file)   // of this study only
        // ...
    }
}
```

`databaseID` of `IsiXStudy` and `IsiXSeries` tells the records apart: two
studies with one UID have different ones, and the parts the database may keep
of one series in one study have the same. They sort in the order the studies
were added to the database, which `dateAdded` does not tell: that date changes
when a study gets more files or is received again.

### Series the database split

The application may keep one DICOM series as several, as the user's preferences
say: the echoes of a multi-echo acquisition, or the phases of a cardiac one.
The clips of an ultrasound series are kept apart too, and the localizers that
share the series of the slices. The user sees and opens each one alone.

A plugin that does not declare `database.series` gets such a series once from
`series(inStudy:)` and `series(of:)`, with the images of all its parts counted,
which are those `images(inSeries:)` gives for the UID. One that declares it
gets a record of each part, all with the same `seriesInstanceUID`, and reads
the images of a study once by going through the UIDs or through the parts, not
both. The `databaseKey` of a part names it, in place of the UID, in
`openViewer(forSeries:)`, `open4DViewer(forSeries:)`, `images(inSeries:)`,
`series(withInstanceUID:)` and `updateSeries(_:_:)`:

```swift
let echoes = try database.series(inStudy: uid).filter { $0.seriesInstanceUID == multiEcho }
try database.open4DViewer(forSeries: echoes.compactMap(\.databaseKey))
```

Given a UID that several series have, `images(inSeries:)` returns the images of
all of them and `updateSeries(_:_:)` changes them all, while the calls that
open a viewer throw `invalidValue`: they do not choose one. A key is no DICOM
identifier; use it in the session that gave it.

### Which database

The user may have several local databases, and `context.database()` reads the
one selected in Sources at the moment of each call. With `database.identity`,
`info()` gives its name, an identifier that stays the same between sessions
and whether it is the application's own; `pinned()` gives the same database
held to that one:

```swift
let database = try context.database().pinned()
try context.startTask(named: "Export") { progress in
    // Throws IsiXPluginError.databaseChanged once the user selects another database.
    let series = try await database.series(inStudy: uid)
}
```

Without it, a task that goes through many studies finds none of them after the
user selects another database. A plugin that works by itself, on a schedule,
keeps the identifier and checks it before it starts. A send of files
(`IsiXSendRequest.files`) does not depend on the database selected.

## Network

`context.network()` (with `network.send` or `network.query`) gives the DICOM
nodes the user configured in Locations, as `IsiXDICOMNode` copies, and works
only with them: a plugin names a node by its `id` (`AETITLE@host:port`), never
by an address, and a node that is not configured, is turned off, or does not
have Send (for `send`) or Query/Retrieve (for `find`) on throws
`IsiXPluginError.nodeNotConfigured`. A node Bonjour found or a DICOMweb node is
not one of them. The application opens the association itself, with the
node's transfer syntax and TLS settings, as it does for its own sends and
queries.

- `nodes()`: the nodes the plugin may use.
- `send(_:to:)`: an `IsiXSendRequest` of studies, series and images of the
  database (by UID) and DICOM files the plugin wrote; returns an
  `IsiXSendResult` (files sent, failed, and why). A send that cannot start,
  or that loses the node before it took a file, throws `networkFailure`; with
  `network.disabled`, one refused because DICOM sending is turned off in the
  application, for every node, throws `sendingDisabled`.
- `find(_:on:)`: an `IsiXNetworkQuery` at the `.study` or `.series` level
  (Study Root) or `.worklist` (Modality Worklist); each `IsiXQueryMatch` gives
  the attributes the node answered by DICOM keyword, the worklist's scheduled
  step attributes from its first step.

The forms without `async` wait for the node on the calling thread and may be
called from any thread; on the main actor use the `async` forms. Cancelling the
task that waits for an `async` form - Cancel in the Activity panel, for a task
of `startTask` - throws `CancellationError`: `send` stops at its next file, and
what had gone stays on the node; `find` returns at once.

## XML-RPC

`context.registerXMLRPCMethod(named:handler:)` (with `xmlrpc`) answers a method
of the plugin's own through the application's XML-RPC interface, with its
access settings. The handler runs on the main actor with the call's parameters
as `IsiXXMLRPCValue`s and returns the answer; throwing answers the caller with
a fault. The application's own method names, and a name another plugin
registered, throw `invalidValue`. The methods go away with the plugin.

## The SDK

The SDK is `IsiXPluginKit.framework` with its Swift module interfaces
(`.swiftinterface`) for `arm64` and `x86_64`, the binary to link against, and
`SDK.json` with the API version, the kit version, the source revision, the
architectures and the compiler; `binarySHA256` and `interfaceSHA256` give
the SHA-256 of the binary and of each module interface, to check a copy of the
SDK against the one published. It does not contain the application's private
interface. Build it from the application's source with

    tools/export-isix-plugin-kit.py --xcode Release --output <folder>

A release publishes it as `IsiXPluginKit-SDK-<version>.zip`, made with
`--zip`: the same framework and `SDK.json`, the application's license files,
this document as `README.md`, and `LegacyPorting/`, the kit and scripts that
port a Horos or OsiriX plugin's source (`IsiXLegacyBridge/`,
`tools/port-legacy-plugin.py`, `tools/build-isix-legacy-plugin.py` and
`tools/inventory-plugin-api.py`, with `LICENSE`), whose `PORTING.json` gives
the source revision and the SHA-256 of each file.

The copy of the framework inside the application cannot be exported: Xcode
leaves its module interfaces out when it embeds it. `--framework` takes the
framework Xcode built, in `build/Build/Products/<configuration>`.

Point the plugin at the SDK: `FRAMEWORK_SEARCH_PATHS = <folder>`, link
`IsiXPluginKit.framework` with "Do Not Embed". Command line:

    swiftc -module-name MyPlugin -parse-as-library -target arm64-apple-macos15.0 \
        -F <folder> -framework IsiXPluginKit -Xlinker -bundle \
        -o MyPlugin.isixplugin/Contents/MacOS/MyPlugin Sources/*.swift

`Examples/IsiXPluginExample` in the application's source is a complete
plugin; `tools/build-isix-example-plugin.py --sdk <folder> --output <folder>`
builds it.

## Libraries of your own

The application links ITK, VTK and DCMTK statically; they are not part of the
API, and their versions change with the application. A plugin that needs ITK,
DCMTK, VTK, GSL or another C or C++ library carries its own copy, linked
statically into its executable, and keeps it apart from the application's,
which is loaded in the same process:

- **Export no symbol from the plugin**: link with an empty exported symbols
  list (`EXPORTED_SYMBOLS_FILE` naming a file without symbols, or
  `-Xlinker -exported_symbols_list -Xlinker <file>`). The application finds
  the entry class through the Objective-C runtime, not by symbol. The
  application exports the C++ templates and inline functions of its own
  libraries as weak definitions; if the plugin exported its copies too, macOS
  would bind the plugin's calls to the application's code when it loads the
  plugin.
- **Compile with hidden visibility**: `-fvisibility=hidden
  -fvisibility-inlines-hidden` for the library and for the plugin's own C++
  (`GCC_SYMBOLS_PRIVATE_EXTERN = YES`, `GCC_INLINES_ARE_PRIVATE_EXTERN = YES`);
  for ITK also `ITK_TEMPLATE_VISIBILITY_DEFAULT=OFF`.
- **Keep the two-level namespace**: never `-flat_namespace` or `-undefined
  dynamic_lookup`.
- **Build the library static** (`BUILD_SHARED_LIBS=OFF`), for macOS 15.0 and
  the plugin's architectures, and wrap it in Objective-C++ or C++ files behind
  a C or Objective-C interface that the plugin's Swift calls through a
  bridging header.
- Objective-C classes share one namespace in the process: a library with
  Objective-C classes must not reuse class names of the application or of
  other plugins.

The plugin template has this recipe: `script/build-library.py` builds ITK,
DCMTK or any CMake project that way (one archive, every symbol hidden, nothing
taken from a package manager), `Config/Exports.exp` and
`Config/MyIsiXPlugin.xcconfig` set the symbol settings for every plugin, and
`Config/Libraries.xcconfig.example` adds a library to the build. Only what the
plugin uses is linked: with ITK 5.4 (a 24 MB archive for `arm64`), a Release
`arm64` plugin that runs a region growing on a 3D image is 716 KB, against
196 KB without ITK. With DCMTK (`dcmdata` and what it needs,
with the data dictionary built in), the same plugin is 6.2 MB.

Command line, with ITK installed in `<itk>` by that script:

    clang++ -c -std=c++17 -fvisibility=hidden -fvisibility-inlines-hidden \
        -target arm64-apple-macos15.0 -isystem <itk>/include -o Wrapper.o Wrapper.cpp
    swiftc -module-name MyPlugin -parse-as-library -target arm64-apple-macos15.0 \
        -F <folder> -framework IsiXPluginKit -import-objc-header Wrapper.h \
        -Xlinker -bundle -Xlinker -exported_symbols_list -Xlinker Exports.exp \
        -o MyPlugin.isixplugin/Contents/MacOS/MyPlugin Sources/*.swift Wrapper.o \
        -L <itk>/lib -lITK -lz -lc++

## Compatibility

The kit is built with library evolution (`BUILD_LIBRARY_FOR_DISTRIBUTION`).
Within API version 1, later kits only add: a plugin built against an earlier
version 1 SDK keeps loading and running, without recompiling, in later
applications that support version 1. The framework's compatibility version
stays 1. Enumerations may gain cases: handle `@unknown default`. An
incompatible change would be a new API version, which the application
declares and checks before loading anything.

Optional calls such as `reviewReportDraft` and `brushMask(of:)` check for support
at runtime and can fall back when the host lacks it. A plugin that links a
new framework symbol requires a kit that provides it. Each such addition comes with a
capability, which the older application does not know: it refuses the plugin
before loading it, and its Plugins window says which capability is missing,
in place of a load that fails on a missing symbol.

| Addition | Capability | Applications |
| --- | --- | --- |
| `IsiXMPRWindow`, snapshots, MPR events, mouse input and plane overlays | `viewer.mpr` with `viewer.read` | after 6.1.3 |
| `IsiXMPRWindow.moveCross(to:)` and `align(_:through:_:_:)` | `viewer.mpr.drive` with `viewer.mpr` and `viewer.read` | after 6.1.3 |
| `IsiXCommand.Placement.report`, the Report menu | `report` | after 6.0.3 |
| `IsiXDatabase.open4DViewer(forSeries:)`, several series in one 4D viewer | `viewer.4d` | after 6.0.7 |
| `IsiXROIColor`; `color` and `opacity` of `IsiXROIDraft`, `IsiXROIUpdate` and `IsiXROI` | `roi.color` | after 6.0.9 |
| `IsiXKeyboardShortcut`; `shortcut` of `IsiXCommand` | `command.shortcut` | after 6.1.2 |
| `IsiXTaskProgress.reportIndeterminate(message:)` | `task.indeterminate` | after 6.1.2 |
| `IsiXViewer.addROIs(_:)`, `rois(matching:)`, `updateROIs(matching:_:)`, `removeROIs(matching:)`; `IsiXROIQuery` | `roi.batch` | after 6.1.2 |
| `IsiXROIGroup`; `comment`, `group`, `isLocked` and `isHidden` of `IsiXROIDraft`; `group`, `isLocked` and `isHidden` of `IsiXROIUpdate` and `IsiXROI` | `roi.attributes` | after 6.1.2 |
| `IsiXViewer.roi(withID:)`; `IsiXROIID(uuidString:)`; identifiers kept across sessions | `roi.identity` | after 6.1.2 |
| `IsiXROIDraft` of kind `angle` and `text` | `roi` | after 6.1.2 |
| `IsiXROIKind.pencil`, read only; `other` before | `roi` | after 6.1.3 |
| `IsiXViewer.addMaskLayer(_:)`, `maskLayers()`, `updateMaskLayer(_:_:)`, `replaceMaskVoxels(_:slices:with:)`, `removeMaskLayer(_:)`; `IsiXLabelVolume`, `IsiXMaskLabel`, `IsiXMaskLayer`; `IsiXPluginError.maskLayerNotFound` | `viewer.mask` | after 6.1.2 |
| `IsiXViewer.saveMaskLayer(_:as:progress:)`, `IsiXDatabase.segmentations(forSeries:)`, `readSegmentation(seriesInstanceUID:ontoSeries:phase:progress:)`, `readSegmentationResult(seriesInstanceUID:ontoSeries:phase:progress:)`; `IsiXSegmentationOptions`, `IsiXSegmentationSummary`, `IsiXSegmentationReadResult` | `dicom.seg` | after 6.1.2 |
| `IsiXViewer.volume(phase:progress:)`, `volumeStatistics(of:progress:)`, `volumeStatistics(ofLabel:inMaskLayer:progress:)`; `IsiXVolume`, `IsiXVolumeStatistics` | `viewer.volume` | after 6.1.2 |
| `sourceGeometry` of `IsiXMaskLayerDraft` and of `IsiXDerivedSeries`; `IsiXViewer.addROIs(_:sourceGeometry:)` | `viewer.source` | after 6.1.3 |
| `IsiXValueUnit`; `valueUnit` of `IsiXDerivedSeries` | `viewer.unit` | after 6.1.3 |
| `IsiXDatabase.series(of:)`, `images(of:)`; `IsiXDatabaseRecordID`; `databaseID` of `IsiXStudy` and `IsiXSeries` | `database.record` | after 6.1.3 |
| `IsiXDatabase.info()`, `pinned()`; `IsiXDatabaseInfo`; `IsiXPluginError.databaseChanged` | `database.identity` | after 6.1.3 |
| `IsiXEvent.studyArrived`, `IsiXStudyArrival` | `database.arrival` | after 6.1.3 |
| `databaseKey` of `IsiXSeries`, taken by the calls that take a series, and a record of each part; until then `openViewer(forSeries:)` opened any one of those with the UID, and `series(inStudy:)` gave the parts to every plugin | `database.series` | after 6.1.3 |
| `keepsSourceModality` of `IsiXDerivedSeriesRequest` | `database.modality` | after 6.1.3 |
| `IsiXPluginError.sendingDisabled`; `networkFailure` before, and without the capability | `network.disabled` | after 6.1.3 |

## Installing

Copy the bundle into the application's plugins folder for the current user,
`~/Library/Application Support/IsiX/Plugins/`, or for all users,
`/Library/Application Support/IsiX/Plugins/`, and restart the application. The
Plugins window lists each plugin with its state and, when it was refused, the
reason. The application distributed through the Mac App Store does not load
plugins.

## License

IsiXPluginKit is distributed under the GNU Lesser General Public License,
version 3. © 2026 Thales Matheus M Santos (ThalesMMS).
