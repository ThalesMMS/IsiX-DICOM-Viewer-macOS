# IsiX DICOM Viewer

[![Download for Apple Silicon Macs](https://img.shields.io/badge/Download_for_Apple_Silicon_Macs-007AFF?style=for-the-badge&logo=apple&logoColor=white)](https://github.com/ThalesMMS/IsiX-DICOM-Viewer-macOS/releases/download/v6.1.9/IsiX-DICOM-Viewer-6.1.9-Apple-Silicon-Macs.zip)
[![Download for Intel Macs](https://img.shields.io/badge/Download_for_Intel_Macs-555555?style=for-the-badge&logo=apple&logoColor=white)](https://github.com/ThalesMMS/IsiX-DICOM-Viewer-macOS/releases/download/v6.1.9/IsiX-DICOM-Viewer-6.1.9-Intel-Macs.zip)
[![Get it from App Store](https://img.shields.io/badge/Get_it_from_App_Store-000000?style=for-the-badge&logo=apple&logoColor=white)](https://apps.apple.com/app/isix-dicom-viewer/id6792369880)

<p align="center"><b>macOS</b></p>
<p align="center">
  <img src="screenshots/macOS.png" alt="IsiX DICOM Viewer on Mac: 2D viewer with an abdominal CT image and the series list" width="80%">
</p>

> **This repository holds the macOS application only.** The IsiX DICOM Viewer
> apps for iPhone, iPad, Apple Vision Pro, Apple TV and Apple Watch, shown
> below, share the name and nothing else: they are a separate codebase,
> written from scratch, and are not a fork of Horos. Their source is not in
> this repository and is not open source yet. The two libraries they are built
> on, [DICOM-Swift](https://github.com/ThalesMMS/DICOM-Swift) and
> [MTK](https://github.com/ThalesMMS/MTK), are public.

<p align="center"><b>iPhone and iPad</b></p>
<p align="center">
  <img src="screenshots/iPhone1.png" alt="IsiX DICOM Viewer on iPhone: the list of studies" width="19.5%">
  <img src="screenshots/iPhone2.png" alt="IsiX DICOM Viewer on iPhone: multiplanar reconstruction of an abdominal CT" width="19.5%">
  <img src="screenshots/iPad.png" alt="IsiX DICOM Viewer on iPad: 3D reconstruction of an abdominal CT" width="56.4%">
</p>
<p align="center"><b>Apple Watch and Apple TV companions</b></p>
<p align="center">
  <img src="screenshots/AppleWatch1.png" alt="IsiX DICOM Viewer on Apple Watch: the series of a study" width="21%">
  <img src="screenshots/AppleWatch2.png" alt="IsiX DICOM Viewer on Apple Watch: a chest CT image" width="21%">
  <img src="screenshots/AppleTV.png" alt="IsiX DICOM Viewer on Apple TV: the list of cases" width="44.5%">
</p>
<p align="center"><b>Apple Vision Pro</b></p>
<p align="center">
  <img src="screenshots/VisionPro.jpg" alt="IsiX DICOM Viewer on Apple Vision Pro showing the study list beside the selected study’s details and series, with floating tabs below" width="80%">
</p>

**6.1.9 stable release:** [release notes](https://github.com/ThalesMMS/IsiX-DICOM-Viewer-macOS/releases/tag/v6.1.9) · [IsiXPluginKit SDK](https://github.com/ThalesMMS/IsiX-DICOM-Viewer-macOS/releases/download/v6.1.9/IsiXPluginKit-SDK-6.1.9.zip).
This release supports IsiXPluginKit v1 and compatible Horos and OsiriX plugins built for the running architecture.

Browse the [latest release](https://github.com/ThalesMMS/IsiX-DICOM-Viewer-macOS/releases/latest)
or the [complete release notes](https://github.com/ThalesMMS/IsiX-DICOM-Viewer-macOS/releases).

IsiX DICOM Viewer for macOS is an independently developed and maintained fork of the
Horos DICOM viewer by **Thales Matheus M Santos (ThalesMMS)**. It builds on
[Horos by the Horos Project](https://github.com/horosproject/horos), itself
derived from OsiriX, and incorporates selected modernizations adapted from
[Yves Starreveld's work in ystarrev/horos](https://github.com/ystarrev/horos).
Original authorship, copyright notices, and third-party licenses are preserved.

It was published as "Horos for Apple Silicon" until the name and icon changed:
Horos, HorosCloud and OsiriX are names and marks of their respective owners.
IsiX DICOM Viewer is not made, sponsored or endorsed by the Horos Project,
Purview or Pixmeo, and its own name and icon are not covered by the LGPLv3
grant that covers the source code. Folders, classes and identifiers that still
say Horos or OsiriX are kept for compatibility with links, data and the
application's own interfaces.

The fork targets **macOS 15 (Sequoia) or later, on Apple Silicon and on the
Intel Macs that run macOS 15 or later**, with a separate package for each. Its main changes
are an extensive migration to Swift, Metal rendering throughout the viewers,
updated DICOM and networking components, new viewing and study-management
tools, and fixes to image processing, data handling, performance, and the
macOS interface. Objective-C, Objective-C++, C, and C++ remain where required
by the existing application and its dependencies.

The overview below reflects the releases through **29 September 2026**.

## Download and requirements

- macOS 15 (Sequoia) or later. Each release has two application ZIPs; download the one
  for your Mac (Apple menu > About This Mac shows *Chip* on Apple Silicon and
  *Processor* with an Intel name on Intel):
  - the **arm64** package for an Apple Silicon Mac (M1 and later);
  - the **x86_64** package for an Intel Mac that runs macOS 15 or later:
    MacBook Air (2020), MacBook Pro (2018 and later), Mac mini (2018), iMac
    (2019 and later), iMac Pro and Mac Pro (2019).

  Each package carries only its own architecture, so neither download carries
  the other's code; there is no universal package. Check for Updates offers the
  package of the Mac's hardware, so an Intel package opened on Apple Silicon
  is replaced by the arm64 one. Older Intel Macs and macOS versions before 15
  are not supported. The Metal 4 paths of the viewers need macOS 26; on macOS 15
  the viewers use their Metal 3 path. The Intel package has not been tried on Intel hardware;
  there it uses the Metal 3 path of the viewers on the Mac's Intel or AMD GPU.
- Published application ZIPs are signed with Developer ID and notarized by
  Apple. Their runtime libraries are bundled; Homebrew is not needed to run
  the distributed application. Signing with Developer ID and notarization are a
  separate release procedure, recorded in each release's technical reports; the
  build scripts in this repository embed the libraries but sign only ad hoc
  (see *Build from source*).
- Supporting assets describe the source revision, dependencies, packaging,
  validation scope, and checksums. Releases after v5.2.6 publish them as
  `Technical-Apple-Silicon.txt`, `Technical-Intel.txt`, `Licenses-and-source.zip`,
  and `Verification.txt`. Earlier releases use `BUILD-INFO` filenames and
  `SHA256SUMS.txt`. Use the source tag and any accompanying patches when
  reproducing a release.

## Coming from Horos

IsiX DICOM Viewer keeps a database of its own, in an `IsiX Data` folder. It
does not open the `Horos Data` database of Horos, even when it finds one in
Documents or where the Horos settings place it: the two database formats
differ, and once upgraded by IsiX DICOM Viewer a Horos database may no longer
open in Horos. On the first start the application says where it found one and
leaves it unchanged. The Horos settings themselves (DICOM nodes, listener,
presets and the rest) are carried over, except the database location. A
Horos whose URL support and XML-RPC server were on arrives with the links
and the server on, the server answering any address without a password as
it did there: see "Who the XML-RPC server answers" under RIS integration.

To bring the studies over, choose **File > Import > Import Files...** and
select the `DATABASE.noindex` folder inside `Horos Data`. Depending on
**Settings > Database**, the import asks whether to copy the files or only link
to them. Choosing a `Horos Data` folder as the database, in Settings or by
opening it, shows a warning first, with the choice to import its studies
instead, open it anyway, or cancel.

An installation that still uses a `Horos Data` folder, because it did so before
or because it was opened anyway, is recommended at each start to move to a
database of its own. **Move to IsiX Data** opens an `IsiX Data` folder beside it
and imports its studies, leaving the Horos database unchanged. **Keep Using
Horos Data** opens it as before, and can stop the question for that folder,
except when the start would upgrade the database to a newer format.

## Plugins

IsiX DICOM Viewer loads three plugin formats. `.isixplugin` bundles are built
for its plugin API version 1, written in Swift against `IsiXPluginKit.framework`,
the public plugin interface for new plugins. Plugins made for Horos or OsiriX
(`.horosplugin`, `.osirixplugin`) load as they are, without being rebuilt or
changed. The application provides `Horos.framework` and the aliases linked
by these plugins (`HorosAPI`, `OsiriXAPI`, `OsiriX Headers`, `HorosDCM` and
`OsiriX`). A plugin built for another architecture, or renamed to another format's
extension, is listed in **Plugins > Plugins Manager** with the reason and not
loaded. Plugins in the folders of a Horos installation are listed and left as
they are.

Plugins are installed in `~/Library/Application Support/IsiX/Plugins`, or in
`/Library/Application Support/IsiX/Plugins` for every user of the Mac. The
plugin template, the SDK and its documentation are published at
[github.com/ThalesMMS/IsiXPluginTemplate](https://github.com/ThalesMMS/IsiXPluginTemplate).
The App Store version loads only the plugins bundled with the app. It does
not offer installation from the catalog.

## If the application closes while it opens

Hold **Shift** and **Option** while IsiX DICOM Viewer opens, until its window
appears, to start it in protected mode. Support can start the same mode from
Terminal with
`open -a "IsiX DICOM Viewer" --args -ProtectedMode YES`.

In protected mode no plugin is loaded and no image is displayed. The DICOM
listener (with and without TLS), the automatic import of incoming files,
Auto-Query, auto-routing, automatic cleaning, the Web Portal, the XML-RPC
server, Bonjour sharing, automatic update checks and window restoration stay
off. Files that wait in the incoming folder stay there and are imported by the
next normal start. The database opens as usual, so the study that makes the
application close can be deleted. Saved preferences are not changed: quit and
open the application again without the keys to leave protected mode.

When the previous start did not finish, the application also offers protected
mode, or a database rebuild, on its next start.

macOS keeps a crash report of each time the application closes by itself. Open
**Console**, select **Crash Reports**, and look for entries named
`IsiX DICOM Viewer`; the same files are in `~/Library/Logs/DiagnosticReports`.
Attach the most recent one when reporting the problem.

## Main changes in this fork

### Swift modernization

Large parts of the application now use Swift, including the application
controller, database models and browser workflows, metadata editor, preference
panes, network services, plugin management, and reporting and export helpers.
The migration also covers MPR, orthogonal MPR, PET-CT, endoscopy, and curved MPR
controllers and views. Swift extensions implement substantial parts of the 2D
viewer's ROI, fusion, printing, export, toolbar, and interaction workflows.

Compatibility headers, explicit Objective-C selectors, and C/Objective-C++
bridges connect migrated code to the remaining application. The migration is
ongoing.

### Metal rendering

Metal presents the 2D viewer, MPR, curved MPR/CPR, volume rendering, surface
rendering, endoscopy, and ROI volume views. The application no longer links
OpenGL, and its VTK build excludes OpenGL rendering modules. VTK still supplies
scene data and geometry. ROI graphics and text use Core Graphics and Core
Animation overlays.

The rendering work includes scalar and RGB images and volumes, image fusion,
MIP/MinIP/mean projections, thick slabs, convolution, shutters, crop planes,
surface transparency, and stereo presentation. MPR reslicing respects DICOM
patient geometry. Optional cubic interpolation is available for displaying
thin, non-fused MPR planes, while measurements and exports retain linear
interpolation.

Shared compute pipelines, reusable buffers and textures, cached transfer
functions, and fewer intermediate copies reduce repeated work. MPR and volume
rendering use Metal 4 compute submission on supported devices, with Metal 3
compute support retained.
Retina positioning, picking, clipping, volume shading, and pixel readback have
also been corrected. The old rendering-engine selectors and comparison
windows have been removed.

### Viewing, measurements, and study tools

- DICOM segmentation import, editing, and derived export, including binary
  segmentations and explicit thresholding of fractional data. Grayscale
  Softcopy Presentation State handling and ROI-to-image associations have
  also been revised.
- Two-click Length measurements between slices in DICOM patient coordinates,
  with persistence, undo/redo, and projected display across slices and slabs.
  ROI JSON interchange supports ordinary ROIs
  and patient-space Length endpoints.
- A shared patient-coordinate crosshair, linked-viewer synchronization,
  scroll-position previews, automatic content fitting when opening a series,
  reslice hotkeys, and Option-scroll control of thick-slab thickness. The 3D
  MPR toolbar adds series selection and synchronization with 2D viewers.
- T2 fitting, MRI motion correction, longitudinal registration, and
  patient-space centerline import for curved reconstructions.
- Persistent study notes with a dedicated editor, database display, search,
  and shared-database support.
- Album creation from an image of a patient list. Text recognition runs locally
  through Apple's Vision framework, and a review window lets the user verify
  patient matches before creating the album.
- Finder Quick Look previews and thumbnails for DICOM files, study metadata
  export to CSV, batch export by identifier list, and animated GIF export for
  registered comparisons.

### DICOM and network workflows

- Expanded handling of enhanced and legacy-converted CT, MR, and PET objects,
  multiframe geometry, 32-bit and floating-point pixels, palette color, VOI
  LUTs, character sets, and video objects. Fixes cover frame ordering,
  monochrome polarity, malformed sequences, and derived-image identifiers.
- DICOMweb nodes in **Settings > Locations**, integrated into Query/Retrieve
  through QIDO-RS and WADO-RS and into Send through STOW-RS. Basic, API key,
  and bearer-token authentication store secrets in the Keychain. Remote
  endpoints require HTTPS. Retrieval streams instances to staging files;
  sending supports transfer-syntax conversion and per-instance results.
- Revised DIMSE negotiation, TLS verification, timeouts, cancellation, and
  C-GET/C-MOVE completion tracking. Smart retrieval accounts for pending
  imports and instances a peer cannot send, while a forced retrieve can retry
  them. Network notices no longer block viewer interaction.
- The DICOM listener answers queries and retrieves (C-FIND, C-MOVE, C-GET) of
  this Mac and of the active DICOM nodes listed in **Settings > Locations**
  only, until **Answer queries from** in **Settings > Listener** says the
  local network or any address. Installations from before this choice keep
  answering any address until it is changed. Studies sent to the listener are
  received from any address.
- A Network.framework listener for shared databases, with bounded workers,
  connection limits, cancellation, and validated requests. Fixes also cover
  Bonjour discovery, routing, send scheduling, and remote database clients.

### RIS integration: `horos://` links and XML-RPC

A RIS opens or retrieves studies through `horos://` (or `osirix://`,
`isix://`) links, or through XML-RPC calls on the port set in
**Settings > Listener**. Each has its own box there, and both are off until
checked:

- **Open [ isix:// , horos:// , osirix:// ] links** turns on the links
  alone. A link reaches the application on the Mac where it is clicked and
  runs inside it: no network port is opened. It applies at once, without a
  restart.
- **Activate the HTTP XML-RPC Server on port** turns on the server, on port
  8080 by default, after a restart. Once on, it answers **this Mac only**
  until another choice is made (see "Who the XML-RPC server answers" below).

A PACS or RIS whose button opens the viewer through a link on the same Mac
needs only the first box. Settings kept from an earlier version, or carried
over from Horos, in which the one former box was checked keep both on, and
the server keeps answering who it answered: any address without a password,
unless that had been changed.

- `horos://?methodName=retrieve&serverName=Main%20PACS&filterKey=PatientID&filterValue=12345`
  queries a node and retrieves what it finds in the background; up to nine
  filters are given as `filterKey`/`filterValue`, then `filterKey2`/`filterValue2`
  and so on. XML-RPC `CMove` takes `server` and `accessionNumber`.
- A retrieve with `then=open` (or `then=display`) opens the first study found
  once its first images are here, and `then=select` selects it in the database
  window; any other value only retrieves. It waits up to 30 seconds (the
  hidden setting `XMLRPCRetrieveOpenWaitSeconds`), without holding the links
  that follow. `retrieveOnlyIfNeeded=yes` leaves a study where it is when
  every instance the node counts is already here. Links that use `ServerName`,
  `then=Open` and `retrieveOnlyIfNeeded`, as some PACS write them, work as
  they are:
  `osirix://?methodName=Retrieve&retrieveOnlyIfNeeded=yes&ServerName=Main%20PACS&filterKey=StudyInstanceUID&filterValue=1.2.3&then=Open`
- The parameters of a method are read whatever the case of their names
  (`ServerName`, `servername`). `methodName` is written exactly so: it is the
  link itself that names the method, not a parameter of it. The attributes
  the filter keys name (`PatientID`,
  `StudyInstanceUID`, `AccessionNumber`, ...) are written as shown. A
  retrieve whose filters have
  no value, or name no attribute a node can be asked for, is not sent: it
  would ask the node for every study it has.
- `serverName` (and the `server` of `CMove`) is the node's description in
  **Settings > Locations** or, for a DICOM node, its AE title. DICOMweb nodes
  are found by their name and need Q&R turned on. `DisplayStudy` and the
  `Open` of `FindObject` also ask the PACS On-Demand nodes, DICOMweb ones
  included, when **Also search on PACS-On-Demand servers** is checked in the
  Listener settings and nodes are chosen in the PACS On-Demand settings.
- When a request fails, the XML-RPC answer carries the code: `-2` (Retrieve)
  or `-1` (CMove) for a node that is not in Locations, `-3` when the node
  finds nothing or cannot be queried, `-1` when `DisplayStudy` finds no study.
  With **Show an alert when an XML-RPC or URL order fails** checked in the
  Listener settings (off by default), an alert also gives the reason and what
  was asked for. A link that arrives while the links are off names its
  request and offers to activate them; **Activate** turns on the links alone,
  opens no port, and carries the request out without a restart.
- A link runs unasked only what a RIS puts in its links: showing, finding,
  retrieving and closing. Any other method (quitting the application, opening
  another database, downloading a URL, a method a plugin added) and a search
  told to delete what it finds ask first, with **Cancel** as the default.
- A link that launches the application does not reopen the Query/Retrieve
  window left open at the last quit; a retrieve never uses that window.

**Who the XML-RPC server answers.** The server listens on every network
interface. **Answer messages from** in the Listener settings chooses who is
answered: **This Mac only**, the default, **Computers on the local network**
(private and link-local addresses) or **Any address**. With **Require a user
name and password from other computers** checked, other computers send HTTP
Basic authentication with the user name and password of **Set Password…**
(kept in the Keychain), and are refused until a password is set. Without
**HTTPS**, the password crosses the network in clear.

- Requests made on this Mac, through any of its addresses, and requests from
  the addresses listed under **Accept without a password from** are never
  asked for a password.
- A change of who is answered applies to the next request, without a restart;
  only the port and **HTTPS** need one.
- Links need no server: a link reaches the application as an Apple Event and
  runs inside it. Leave the server off when nothing calls XML-RPC.
- A request a web page sends (it carries `Origin`, `Sec-Fetch-…` or a page's
  `Referer`), a request that is not a POST, and a request made on this Mac to
  a host name that is not this Mac's are refused, whoever is answered.
- `FindObject` with `execute = Delete` asks at this Mac before it deletes.
- A request's body is at most 1 MB.

**A RIS on another computer.** A `horos://` link opens the viewer on the
computer where it is clicked, so a RIS that runs elsewhere has to call
XML-RPC:

1. In **Settings > Listener**, check **Activate the HTTP XML-RPC Server on
   port**, and choose **Computers on the local network** or **Any address**
   under **Answer messages from**.
2. Check **Require a user name and password from other computers**, click
   **Set Password…** and enter a user name (without a colon) and a password.
3. Configure the RIS to send HTTP Basic authentication with that user name and
   password to `http://<this Mac's address>:8080/`, and allow incoming
   connections to the application in the macOS firewall if it is on.

Any computer that is answered can list the database, retrieve studies and
run the other methods of the interface. A request refused for where it comes
from, or for a missing or wrong password, is logged with the computer it came
from, and shown in an alert when **Show an alert when an XML-RPC or URL order
fails** is on.

### Reliability, performance, and macOS integration

The fork fixes database upgrade and recovery failures, album persistence,
premature imports from archive staging folders, report-to-study association,
and lost or misclassified non-image DICOM objects. It retains recoverable
indexes when replacement fails and uses the system Trash for file disposal.

Performance work reduces database refreshes and notification bursts during
imports, batches database writes, avoids loading all image identities for
routine report association, and removes disk access from report columns while
drawing the study list.
NIfTI loading reads the requested plane instead of retaining a full volume for
each frame. JPEG 2000 decoding uses the intended Release compiler optimization
and releases decoder resources on success and failure. Reconstruction windows
release their controllers and GPU resources when they close.

Other corrections cover ROI geometry and volumes, image arithmetic and buffer
bounds, fusion and crop state, curved-path editing, export ranges and failure
handling, DICOM printing, movie capture, Pages/Word reports, native RTF/RTFD to
PDF conversion, and Mail drafts. macOS interface updates address toolbar
customization, sliders, floating panels, full-screen behavior, keyboard focus,
and English, Spanish, Italian, and Japanese resources.

Security fixes include restricted archive decoding, shared-database path and
metadata validation, web-portal authorization, user-scoped temporary files,
and removal of patient names and identifiers from Query/Retrieve logs.

### Dependencies and build maintenance

The DCM compatibility framework now uses host-provided DCMTK services for
reading, writing, anonymization, and transfer-syntax conversion. The obsolete
DCMTK snapshot, Jasper sources, unused parser and codec implementations, and
unused build targets have been removed.

Current dependency work includes a pinned DCMTK 3.7.1+ development revision,
OpenSSL 3.5.10, OpenJPEG 2.5.4, and updated NIfTI-1 I/O 2.1.0 and znzlib 3.0.0
components. The public DICOM-Swift package provides DICOMweb
multipart and transfer support through its DicomWebClient and DicomData products,
segmentation layers through DicomSEG and JPEG XL frames through DicomJPEGXLCodec. ITK and VTK remain part of the imaging
stack, with build adjustments for the current Apple toolchain. CharLS is used
through DCMTK rather than a separate build target.

Dependency revisions are declared authoritatively in three files: the native
sources in `Horos/Scripts/external-sources.json`, the prebuilt libraries in
`Horos/Scripts/external-inputs.lock`, and the Swift packages in the project's
`Package.resolved`. NIfTI's file-selection manifest repeats its pin, kept equal
by a test. Vendored components retain their provenance and license
notices. Release assets record the exact dependency revisions and any packaging
patches.

## Build from source

Use an Apple Silicon Mac and Xcode with a macOS SDK that supports the product's
macOS 15 deployment target. Development builds are arm64; the release script
also builds the x86_64 package on that Mac (see below). The installed SDK
version and the application's minimum macOS version are separate requirements.

Local builds also need the build tools `cmake` (3.23 or later), `pkg-config`
(1.0 or later), Python 3, and the standard command-line tools supplied with
Xcode/macOS. OpenSSL preparation also uses Perl. With Homebrew:

```sh
brew install cmake pkg-config
```

The libraries the build takes from outside the repository (libtiff, libpng,
jpeg-turbo, and webp, zstd and xz, which libtiff links) are declared in
`Horos/Scripts/external-inputs.lock` with their version and SHA-256. On the
first build, `Horos/Scripts/external-inputs.sh` downloads those official
Homebrew bottles from `ghcr.io`, checks each digest, and stages them in the
build directory. For Intel it builds libpng 1.6.59 from the verified upstream
source archive using SDK zlib. It never uses the libraries of the Homebrew installed on the
Mac, and it stops the build if a file differs from the declaration. After that
first download the build works offline.

The native libraries compiled by the build (DCMTK, OpenSSL, OpenJPEG, ITK, VTK,
and the NIfTI-1 I/O files) come from original upstream archives declared in
`Horos/Scripts/external-sources.json`: the official URL, the upstream commit,
the archive's SHA-256, its layout, version and license digest. Each recipe has
`Horos/Scripts/external-inputs.sh --source` download the archive into a cache,
check its SHA-256, and extract it into a temporary directory of the target that
compiles it, apart from the Debug and Release build outputs.
Later builds verify the extracted tree before reusing it and recover it from the
cached archive if a file was changed or removed. No source patch is applied.
Swift packages are resolved by Xcode from `Package.resolved` (see below), and
system libraries and frameworks come from the macOS SDK.

OpenJPEG is built from upstream revision `8314119b` after 2.5.4. The archive is declared
with its commit, SHA-256, layout and license in
`Horos/Scripts/external-sources.json`. It is extracted into the OpenJPEG target's
temporary `Source/source` directory; the original source is verified on reuse
and is never patched. The target installs `libopenjp2.a` and the public headers,
including the legacy `include/OpenJPEG` alias used by Horos and Decompress.

For offline builds, supply the exact declared archive in the directory selected
by `EXTERNAL_SOURCES_DOWNLOADS` (an absolute path), or in Xcode's
`$PROJECT_TEMP_DIR/ExternalSources.downloads` cache, and supply the bottles as
above. Set `EXTERNAL_INPUTS_OFFLINE=1` to make a missing
or corrupt source archive fail immediately with its required filename and digest.
`EXTERNAL_SOURCES_MIRROR` can name an HTTPS or `file://` directory containing the
declared archive filenames; mirrors pass the same digest, layout and version
checks. They cannot substitute another release. Extracted files or installed
headers changed or removed locally are recovered from the verified cache.

To update OpenJPEG, change its declaration only after verifying the official
commit, archive SHA-256, version contract and untouched license digest; then
build both configurations and run the JPEG2000 codec and app checks. A changed
source digest at the same version or a changed build recipe invalidates the
configure and install caches. The consumed source record and license accompany
the app in `Contents/Resources/CompiledSources/OpenJPEG` and its release metadata.

VTK 9.7.1 is acquired from the official fixed release asset at
`https://vtk.org/files/release/9.7/VTK-9.7.1.tar.gz`, with its SHA-256, tag revision,
layout, version and untouched copyright pinned in `external-sources.json`.
Each configuration uses its own temporary `Source/source` directory. All source
files are read-only and verified before reusing a configure cache; compilation
outputs remain outside that tree. Offline archives and mirrors use the same
rules described above. No upstream source patches are applied, including to
MetaIO or documentation dependencies. Documentation is not built.
The consumed source record and original copyright accompany the app in
`Contents/Resources/CompiledSources/VTK`; update the declaration only after
checking the official asset, then validate both configurations and the app.

ITK 5.4.7 is acquired in the same way, from the official release asset
`InsightToolkit-5.4.7.tar.gz` of its GitHub release, pinned by SHA-256 and tag
revision in `external-sources.json`. It is extracted read-only for each
configuration and compiled with no source patch; diagnostics of its own code
are those of the upstream release. The consumed source record, license and
NOTICE accompany the app in `Contents/Resources/CompiledSources/ITK`.

DCMTK is compiled from the archive of its pinned development commit
`b36d245e372846f1540d6303914d1d7cad3c0b2a` (version 3.7.1+), with no source
patch; the JPEG-LS symbol localization happens on the installed libraries. The
consumed source record, the DCMTK copyright and the CharLS and IJG notices
accompany the app in `Contents/Resources/CompiledSources/DCMTK`. OpenSSL 3.5.10 is
compiled from the official signed release asset `openssl-3.5.10.tar.gz`, whose
release commit the declaration records; its source record and license accompany
the app in `Contents/Resources/CompiledSources/OpenSSL`. A new OpenSSL pin also
reconfigures DCMTK, which links it.

VTK's FreeType source is checked against its original release archive.
Its installed static module retains the public `vtkfreetype_FT_MulFix` ABI through
a Mach-O symbol alias to the original function; the raw name is made local so
other FreeType providers cannot collide with it. The aggregate `libVTK.a` uses
this same adapted module. Arithmetic and upstream source remain unchanged.
The recipe, source identity and archive hashes accompany the app in
`Contents/Resources/CompiledSources/VTK/freetype-host-adaptation.json`.
Known upstream compiler diagnostics remain visible during this build.

The build copies the libraries the application loads into
`Contents/Frameworks`, with their licenses in `Contents/Resources/ExternalLibraries`,
so a built application no longer depends on its build directory or on
Homebrew and can be moved. It is signed ad hoc, which is not a Developer ID
signature: Gatekeeper on another Mac does not approve it.

Clone the repository; it has no submodules to initialize:

```sh
git clone https://github.com/ThalesMMS/IsiX-DICOM-Viewer-macOS.git
cd IsiX-DICOM-Viewer-macOS
```

DCMTK and OpenSSL used to be git submodules. A checkout made before they became
pinned archives keeps the former `DCMTK` and `OpenSSL/upstream` worktrees after
`git pull`, as untracked directories the build no longer reads; no script
removes them. Check them for local work first: uncommitted changes, and, since
a submodule sits on a detached commit, local commits and stashes that removing
its repository would lose.

```sh
for tree in DCMTK OpenSSL/upstream; do
    git -C "$tree" status --short
    git -C "$tree" log --oneline HEAD --branches --not --remotes
    git -C "$tree" stash list
done
```

Then remove them and their submodule metadata yourself:

```sh
modules="$(git rev-parse --git-common-dir)/modules"
rm -rf DCMTK OpenSSL/upstream "$modules/DCMTK" "$modules/OpenSSL"
git config --remove-section submodule.DCMTK
git config --remove-section submodule.OpenSSL
```

OpenSSL writes generated files into each configuration's separate build
directory. Its external cryptography tests are opt-in through
`tools/test-openssl-cryptography.py`, which acquires its own pinned test inputs.

The original acquired VTK release builds with the host recipe; the `VTK-no-OpenGL-export.patch` that
the 29 September release needed for VTK 8.2 no longer applies.

Build the `Horos` scheme in `Horos.xcodeproj`, or use:

```sh
make
make CONFIG=Release
```

The first build compiles the dependencies as well as the application. Some
bundled binaries are unpacked by the `Unzip Binaries` target.

Without a development team, `make` signs the build ad hoc. A build from Xcode
or a direct `xcodebuild` uses the targets' automatic signing, which needs a
team (`HOROS_DEVELOPMENT_TEAM`, see *Local development*), or these settings for
an ad hoc build:

```sh
xcodebuild -project Horos.xcodeproj -scheme Horos \
  CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=
```

### DICOMweb package resolution

`Horos.xcodeproj` requires the public
[DICOM-Swift package](https://github.com/ThalesMMS/DICOM-Swift) at exact version
`5.0.0` (revision `a087f006f1c63f8a2444cb2627d3c16f521721d2`). The app
links `DicomWebClient`, `DicomWebOIDC`, `DicomSEG` and their `DicomData` dependency; the app and its
Decompress service link `DicomJPEGXLCodec`, which compiles the vendored JPEG XL core. The other codecs, server,
UI and ZIP products are not linked. Resolver downloads of optional dependencies
do not imply that their code is part of the app.

The approved lock is
`Horos.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`.
Normal development and release scripts use `build/SourcePackages`, disable
automatic package updates, and require this lock. To deliberately update a pin,
change the project's exact version, resolve with the command below, review the
lock diff and public tag revision, then run the focused DICOMweb and release
packaging tests before committing both project and lock:

```sh
xcodebuild -resolvePackageDependencies -project Horos.xcodeproj -scheme Horos \
  -clonedSourcePackagesDirPath build/SourcePackages -derivedDataPath build
```

The existing DICOMweb drivers link the resolved module rather than compiling a
copy of the package sources. Prepare their disposable artifact cache from the
Debug products of an app build (or a verified public consumer of the same lock):

```sh
python3 tests/dicomweb_package.py --prepare \
  --products build/Build/Products/Debug --source-packages build/SourcePackages
python3 tools/run-tests.py 'test-dicomweb-*.py' --verbose
```

For local package edits, create an ignored `.xcworkspace` inside the checkout,
include `Horos.xcodeproj`, and add the local package override in Xcode. Pass its
relative path in `HOROS_DEV_WORKSPACE` to the development script. This explicitly
local flow uses `build/DevelopmentSourcePackages`. Keep the workspace and override
out of Git. Release builds use the canonical project and reject local package
references, workspace additions, altered checkouts and mismatched resolution.
The release script verifies the effective public revisions and bundled notice
hashes before signing, and records them in `BUILD-INFO.txt`.

### Local development

```sh
script/build_and_run.sh --verify
```

This builds Debug, prepares `build/Development/HorosDevelopment.app` with a
separate bundle identifier and ad-hoc signature, and launches it against the
isolated database in `local-validation/runtime-private`. It also isolates
plugins and web-portal accounts. The installed application and its database
are not used for this development launch.

To build and launch the isolated development app in Release configuration:

```sh
script/build_and_run.sh --release
```

Add `--verify` after `--release` to check that the app process started. If the
system selects Command Line Tools, the script uses `/Applications/Xcode.app`
when available. Set `DEVELOPER_DIR` to use a specific Xcode installation.

The script also accepts `--debug` for LLDB, `--logs` for unified logging, and
`--diagnostics` for the Main Thread Checker.

To prepare a local Release application without launching or installing it:

```sh
script/build_release.sh
```

For App Store and TestFlight, `script/build_appstore.sh --export` prepares one
signed Universal 2 package with arm64 and x86_64 code, including its embedded
libraries, helpers, and Quick Look extensions. It audits both architectures
after export. See [distribution builds](Horos/Configuration/README.md) for
signing and version settings. Upload and submission are separate steps.

From a clean clone, that command alone produces the self-contained package: it
builds the dependencies, downloads the pinned bottles and source archives once,
and needs no file from an earlier build.

That builds the arm64 package, in `build/Release/arm64/IsiX DICOM Viewer.app`.
The x86_64 package for Intel Macs is built on the same Mac with

```sh
HOROS_RELEASE_ARCH=x86_64 script/build_release.sh
```

into `build/Release/x86_64/`, with its own dependencies and derived data in
`build/x86_64`, so the two builds do not replace or rebuild each other. Its
dependencies are configured as a cross build: the configure checks that would
run a program take their answers from `Horos/Scripts/cross-x86_64.cmake`. The
logs and the audit report carry the architecture in their names
(`build/logs/build-release-<arch>.log`, `release-audit-<arch>.json`).

The script signs the app, its libraries, frameworks, extensions and helpers
ad hoc from the inside out, and audits the bundle with
`tools/audit-release-bundle.py --strict --expect-arch <arch>`: every binary
must carry only the package's architecture, be signed and load only the macOS
and the bundle itself. If the build or the audit fails, the previous output is
left in place; a replaced one is kept as `IsiX DICOM Viewer.previous-<date>.app`.
This ad hoc, self-contained build is distinct from the Developer ID signed,
notarized distribution available in Releases.

Beside the application the script writes `BUILD-INFO.txt`, which identifies the
artifact (commit and tree, toolchain and SDK, dependency versions, embedded
libraries, signature, audit and checksums), and `SHA256SUMS.txt`, which lists
every file of the bundle:

```sh
cd build/Release/arm64 && shasum -a 256 -c SHA256SUMS.txt
python3 tools/audit-release-bundle.py "build/Release/arm64/IsiX DICOM Viewer.app" --strict --notices --expect-arch arm64
```

The arm64 build also exports the plugin SDK a release publishes,
`build/Release/IsiXPluginKit-SDK-<version>.zip`, with
`tools/export-isix-plugin-kit.py --xcode Release --archs arm64,x86_64 --zip`:
the framework for both architectures, `SDK.json`, the license files, the kit's
README and `LegacyPorting/`, the porting kit for Horos and OsiriX plugins with
its `PORTING.json`. `<version>` is the one `HUMAN_READABLE_VERSION` shows in
`Horos/Horos.xcconfig`, or `HOROS_SDK_VERSION`. A replaced SDK is kept as
`IsiXPluginKit-SDK-<version>.previous-<date>.zip`.

To go back to the previous artifact, move the current three files aside and
rename the `*.previous-<date>*` files of one date to `IsiX DICOM Viewer.app`,
`BUILD-INFO.txt` and `SHA256SUMS.txt`.

Signing with a Developer ID certificate, notarizing with `notarytool` and
stapling the ticket need the maintainer's Apple credentials and are not done by
these scripts; they belong to a separate, authorized release step, as does
publishing.

The GitHub build's entitlements, `Horos/Horos.entitlements`, disable library
validation so that third-party plugins, signed by their own developers, can
load into the hardened-runtime application. The App Store build loads no
third-party plugins and keeps library validation.

`Config.xcconfig` leaves `HOROS_DEVELOPMENT_TEAM` empty. For personal signing,
copy `Config.local.xcconfig.example` to the untracked `Config.local.xcconfig`
and set your own team there, or pass `HOROS_DEVELOPMENT_TEAM` to `xcodebuild`.

### Tests

Run the focused Python tests with:

```sh
python3 tools/run-tests.py
python3 tools/run-tests.py 'test-dicom-*.py' --verbose
```

Tests use Xcode's command-line tools. Some also require a compiled helper,
built application, synthetic fixture, or external plugin source. The runner
reports missing prerequisites as **skipped**, separately from failures.
A test that runs longer than `--timeout` seconds (30 minutes unless given) is
stopped with everything it started and reported as **timed out**.

Internal audit reports and measurement records are not part of the public
source export. Consult each release's technical reports for the checks performed
on that distributed artifact. Public license tests check distributed notices
directly; a missing required notice is a failure, not an optional fixture skip.

## License and credits

Horos and the modifications in this fork are distributed under the
**GNU Lesser General Public License, version 3 (LGPLv3)**. See
[LICENSE](LICENSE), [COPYING.LESSER](COPYING.LESSER), [COPYING](COPYING) (the GNU GPLv3
that the LGPLv3 supplements), and [NOTICE](NOTICE).

- The **Horos Project** created Horos from the original **OsiriX Team** work.
  Their copyright and license notices remain in the source and distribution.
- **Thales Matheus M Santos (ThalesMMS)** maintains this fork. Its changes
  were not made or endorsed by the Horos Project.
- **Yves Starreveld** is the author of the selected work adapted from
  [ystarrev/horos](https://github.com/ystarrev/horos). `NOTICE` identifies the
  adapted components and their source revisions; reused material retains its
  original attribution.
- The **Nimble Co LLC d/b/a Purview / HorosCloud** notice and other existing
  contributor credits are preserved.

Third-party components retain their own licenses. These include BSD-style
terms for DCMTK; Apache-2.0 for ITK, OpenSSL, and DICOM-Swift; BSD-3-Clause for
VTK and bundled CharLS; and BSD-2-Clause for OpenJPEG. This is not a
uniformly LGPL source tree. Consult `NOTICE`, each component's license, and
the [in-app license catalog](Binaries/Splash/licenses.html) for the applicable
notices.

Redistributions must preserve the applicable copyright and license notices
and provide the corresponding source required by the licenses. Horos is
distributed without warranty, as stated in `LICENSE`.

### Reproducing the bundled DICOM validator

`Binaries/dciodvfy.lock.json` identifies the David Clunie source snapshot,
ImagingDataCommons build revision and arm64 artifact, their SHA-256 hashes,
and the exact helper shipped in the arm64 package;
`Binaries/dciodvfy-x86_64.lock.json` does the same for the x86_64 artifact of
the same snapshot and `Binaries/dciodvfy-x86_64.zip`, shipped in the x86_64
package. Its
COPYRIGHT and clinical disclaimer travel in `Splash/ThirdParty/dicom3tools`;
the Python packaging license has separate terms.

The Unzip Binaries target runs `Horos/Scripts/Horos/stage-dciodvfy.py`, which
verifies the tracked ZIP of the build's architecture and stages only the native
validator. A clean clone
needs Python 3.9+ and the Xcode command line tools (`lipo` and `otool`); no
Python package installation is required. To reconstruct from the identified
upstream archives instead, run:

```sh
python3 Horos/Scripts/Horos/stage-dciodvfy.py --from-upstream --cache-dir build/dciodvfy-cache
```

(add `--arch x86_64` for the x86_64 helper).

Supply the two files named by `source.filename` and `artifact.filename` in
that cache and add `--offline` to reconstruct without network access. Both
archives, COPYRIGHT, snapshot, helper bytes, architecture and system
library dependencies are checked before the previous helper is replaced.
Downloads enter the cache only after their checksums pass. The recipe leaves
the tracked ZIP intact. Both manifests are copied into application Resources;
its helper hash identifies the acquired bytes before application signing.
The release checksum file identifies the signed application archives.

The pinned build recipe in the manifest records how ImagingDataCommons built
the source (Xcode, imake, makedepend, gawk and XQuartz for the complete toolkit,
then `lipo -thin` to the architecture). The local recipe obtains those exact published bytes;
it does not claim a fresh compiler build is byte-identical across toolchains.
