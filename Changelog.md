# Release Notes

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/).


## Unreleased

### WADO of the web portal

- **Only accept WADO request from identified user**, on by default, now does what it says. A request without a session of the portal, or without the token of one, gets status 401, even when it names the study, the series and the image; an account gets only the studies it sees in the portal. The manifest of the Java viewer and the `.dcmURLs` files carry the token of the session they were made in, and stop working when it ends. A viewer that asks for images by their three UIDs alone, another IsiX that retrieves from this one by WADO included, needs that option off, or the WADO-only server, which is unchanged.
- `frameNumber` counts the frames of an object from 1, as DICOM does; it counted from 0. 0 still answers the first frame, and a number the object does not have answers 404.
- An image whose file is missing or cannot be read answers 404. It answered 200 with a grey gradient, or a black picture, in its place.

### Dates of birth on days without a midnight

- Where daylight saving time began at midnight (Brazil from 1985 to 2018, Italy mostly from 1966 to 1979, and Chile, Cuba, Lebanon, Egypt and Paraguay, among others), a patient born on that very day was imported without a date of birth and without an age, and the day was not read in query results and DICOMDIRs. It is now read. Studies already imported without a date of birth get it only when the database is rebuilt. Until then, new files of such a patient are listed under another entry, because the date is part of what identifies a patient.

### Hanging protocols of PET-CT, PET-MR and SPECT-CT

- A study of several modalities now takes the hanging protocol of PT, then that of NM, and then those of its other modalities in alphabetical order; a PET-CT took the one of CT, and a PET-MR the one of MR. A protocol whose name is in the study description still comes before a default, also when it is stored under CT or MR. If you changed only the default protocol of CT, PET-CT studies now open with the default of PT.

### Raw data of 8 bits

- **Import Raw Data** wrote the 8-bit types as signed, and the values from 128 to 255 were shown as -128 to -1. They are now unsigned. Images imported before keep the wrong sign in their files: import the raw data again.

### Areas of small outlines in radiographs

- The area of a small polygon or pencil outline far from the upper left corner of a large image, such as a radiograph or a mammogram, was off by some per cent, and changed when the outline was moved. It is now the same anywhere in the image. In small images, as in CT and MR, an area may differ from the one of earlier versions in its last digit.

### Radiograph measurements

- CR, DX, MG and IO images without an image position, and all RF and XA images, now use calibrated Pixel Spacing directly. Previous versions could apply magnification twice, understating distances, areas and print scale. Detector spacing still uses the estimated magnification factor. Manual calibration is unchanged.

### Calcium scoring

- In CT series with overlapping slices, the calcium volume and mass counted the overlapped tissue twice, while the score did not. They now count it once: with slices of 3 mm every 1.5 mm both are half of what earlier versions gave. Do not compare them with values reported before for such series. Contiguous series keep their score, volume and mass.
- A lesion in a series of one or two slices now has a score; it was 0. Without a slice thickness in the file, the score, the volume and the mass show a dash. The score is not normalized to slices of 3 mm.

### Plugins: three formats in 6.0

- New plugins use the plugin API version 1: `.isixplugin` bundles built in Swift against `IsiXPluginKit.framework`, the application's public plugin interface. The template, the SDK and its documentation are at [github.com/ThalesMMS/IsiXPluginTemplate](https://github.com/ThalesMMS/IsiXPluginTemplate).
- Plugins made for Horos or OsiriX (`.horosplugin`, `.osirixplugin`) load as they are, without being rebuilt or changed, beside the `.isixplugin` bundles, and the Plugins Manager installs, lists, activates and deactivates all three formats. The application still provides `Horos.framework` and its aliases `HorosAPI`, `OsiriXAPI`, `OsiriX Headers` and `HorosDCM`, which they link, and the classes, methods and functions of the former SDK they use. A plugin built for another architecture, or renamed to another format's extension, is listed with the reason and not loaded; when one fails to load, its reason names the symbol it could not find.
- Plugins that draw with OpenGL inside the viewer load, but their drawing does not appear: the viewers draw with Metal.

### Data and folders in 6.0

- On first launch, IsiX offers to copy what earlier versions kept outside its own folders: Web Portal accounts and custom pages and the Weasis customization from `Application Support/Horos`, and active and disabled plugins from the `Horos`, `Horos App` and `OsiriX` folders. Nothing is moved, replaced or removed. A Weasis customization left in `/Library/Application Support/Horos/Weasis` is copied to the user's own folder when the user has none; when both exist, the user's is copied, and an administrator can copy the other to `/Library/Application Support/IsiX/Weasis` for all users.
- The DICOM print log is written to `~/Library/Logs/IsiXDicomPrint`. Logs of earlier versions stay in `~/Library/Logs/HorosDicomPrint`.

### Changed

- The DICOM listener no longer answers the queries and retrieves (C-FIND, C-MOVE, C-GET) of any computer that reaches the Mac. A new installation answers this Mac and the active DICOM nodes listed in Locations, by address or host name; any other computer gets the DICOM status 0124H (not authorized), and the log says which address asked. **Answer queries from** in the Listener settings widens it to the local network or to any address, without a restart. Receiving studies (C-STORE) and C-ECHO stay open to any address. An installation from before this version, or one that takes over the preferences of Horos, keeps answering any address until that setting is changed, and the Listener settings say so in red. Two new installations that found each other only through Bonjour now have to list each other in Locations to query one another.
- With **Activate C-FIND SCP support** or **Activate C-GET SCP support** off, such a request is refused with that same status instead of ending the association.
- The application is named IsiX DICOM Viewer and has its own icon and bundle identifier, `thalesmms.isis.workstation`. On first launch it copies the preferences of an installation made as Horos, and opens that installation's database where it is.
- Objects the application writes carry IsiX DICOM Viewer as manufacturer; a new installation takes the computer's name as its AE title, or `ISIX` when the computer has none. An AE title already saved is kept.
- The About window describes the fork and shows its licenses; the Partners tab and the bundled Horos Cloud installer are gone. Help, support and bug report commands open this fork's page and issue tracker.
- The About window links to `github.com/ThalesMMS/IsiX-DICOM-Viewer-macOS`, not to the Horos Project's site, and its Release Notes tab shows the notes of the latest published release, read from GitHub when the window opens; the bundled page, which had the Horos 4.0.0 history, remains for when they cannot be read.
- Check for Updates names its channel as `ThalesMMS/IsiX-DICOM-Viewer-macOS (stable releases)`, no longer adds the paragraph on build numbers, and has a View Notes button that opens the latest release's page when the installed copy is up to date.

### Added

- File > Export > Export as Synthetic DWI computes the diffusion-weighted image at a b-value that was not acquired (b1600 from b0, b50 and b800, for instance) and adds it to the study as a new series, which opens in a viewer. The diffusion series is either open in 4D, one b-value per frame, or a single series that holds its b-values at each position. The b-values are read from the files and can be corrected in the dialog; the signal of each voxel is fitted as a mono-exponential decay. The new images carry the computed value as their Diffusion b-value and are marked as derived.
- With the Sync button locked on series of different studies, panning or zooming into one part of an image takes the other series to the same part, keeping the alignment the series had when locked. Without the lock only the zoom goes across studies, as before.
- DICOMweb nodes have their own list in Locations, "DICOMweb Nodes for DICOM Query/Retrieve and DICOM Send": address, separate WADO and QIDO paths, name, Q&R, retrieve transfer syntax, authentication (none, username and password, a header and API key, or a bearer token, kept in the Keychain), Send and send transfer syntax, with a Test button that tells network, TLS, timeout, rejected credentials and a wrong path apart. Nodes with Q&R appear in the Query/Retrieve window; nodes with Send appear in Send to and receive the images by STOW-RS, transcoded first when another transfer syntax is chosen, with a result per instance.
- The DICOMweb client is built on DICOM-Swift's (Apache 2.0), included with its license and listed in the notices.
- The alert that offers a new version has a Skip This Version button: the automatic check does not offer that version again, only the one after it, and Check for Updates in the menu still shows it. The button takes the place of View Fork Releases, and a View Notes link under the text opens the notes of the release. A copy that cannot be replaced where it is keeps View Fork Releases, its way to the download, and has the new button too.

### Changed

- With "Automatically check for IsiX DICOM Viewer application updates at startup time" on in Settings > General, the application looks for a new version once, when it opens, and no longer every hour while it runs, so the alert no longer opens in the middle of the work. Turning the option on takes effect the next time the application opens.
- The DICOM nodes' Retrieve pop-up no longer offers DICOMweb. Nodes set to it move to the DICOMweb list at the first launch, with their credential, and leave `SERVERS`, so plugins and DIMSE code never see an entry without an AE title.
- `HorosContentBounds.h`, `HorosFileCopy.h`, `HorosPluginInstall.h`, `HorosPluginLoadDiagnostics.h`, `HorosPluginSignature.h` and `HorosRasterSeriesFolder.h` define their functions `static inline`, so a plugin that includes `<Horos/Horos.h>` no longer compiles a copy of each.
- The 2D viewer, MPR, curved MPR, volume rendering, surface rendering, endoscopy and ROI volumes draw with Metal only. The application no longer links OpenGL, and VTK is built without its OpenGL rendering modules.
- `VRView`, `SRView` and `ROIVolumeView` are no longer `VTKView` subclasses; `SRView` and `ROIVolumeView` derive from `HorosSceneView`, `VRView` from `NSView`. Their `renderer`, `renderWindow` and `getVTKRenderWindow` still return VTK's objects, which hold the scene; VTK no longer draws it. `cocoaWindow` and `setVTKRenderWindow` are gone, and so is `VRView`'s `getInteractor`; `HorosSceneView`'s returns a `HorosVRInteractor`, not a `vtkCocoaRenderWindowInteractor`.
- `OSIROI`: `-drawSlab:inCGLContext:pixelFormat:dicomToPixTransform:` is now `-drawSlab:dicomToPixTransform:` and draws on the view's `HorosROICanvas`. A subclass that still implements the former selector is called through it, with the OpenGL arguments `NULL`.

- `DICOMTLS.h`: `TLS_SEED_FILE`, `TLS_WRITE_SEED_FILE`, `TLS_PRIVATE_KEY_FILE`, `TLS_CERTIFICATE_FILE` and `TLS_TRUSTED_CERTIFICATES_DIR` name files in a folder of the user's temporary folder (`+[DICOMTLS temporaryFolder]`), not in `/tmp`; `TLS_WRITE_SEED_FILE` is `+[DICOMTLS writeSeedFilePath]` and `+[DICOMTLS seedFilePath]` gives `TLS_SEED_FILE` as a C string. The DICOM listener's process files, the web portal's uploads, archives and structured report pages moved out of `/tmp` too.

### Fixed

- With "Automatically check for IsiX DICOM Viewer application updates at startup time" off in Settings > General, or in server mode, the application no longer reads the update feed at each launch; Check for Updates in the menu still does.
- The first launch of a new installation asks once whether to check for updates automatically, and keeps either answer. The question existed and never appeared, so the checks were on without anyone being asked.
- The Query/Retrieve window lists every study a node answered. With a node that took more than a moment to send its first match, the list of that first match could arrive after the complete list and replace it, so a search showed one study of several until it was repeated; the same happened to Query all studies of this patient.
- A client that leaves its DICOM association idle no longer produces a "DICOM Listener Error" notice. The listener still closes such an association after its timeout and writes it to the log.
- A client that stops sending in the middle of a DICOM message (the rest of a command, the identifier of a query or the data set of a C-STORE never arrives) no longer produces a "DICOM Listener Error" notice: the listener closes the association after its timeout and writes it to the log, as Horos did. The message of an association's end, in the notice and in the log, now gives the peer's address, where the association was (for example "nothing received for 40 s while reading the identifier of a C-FIND-RQ") and the timeout.
- A symbolic link or alias in a plugins folder that leads nowhere no longer keeps the other plugins of the folder from loading, nor the launch from finishing; its row in the Plugins Manager says why.
- A plugin reached by two entries loads once and is no longer reported as a duplicate. Import Plugins from Horos or OsiriX follows links and aliases. After the first-launch offer, a launch offers once a higher version found in those folders. Loading Details shows where the bundle is.
- DICOM print objects written without DCMTK carry the Secondary Capture class and a UID of their own, a correct file meta group length, and rows and columns in pixels; the color conversion no longer reads past the bitmap of an image below 72 dpi.
- `OSIROIMask`, `OSIROIFloatPixelData` and `CPRVolumeData`: `-initWithSortedIndexes:` and `-initWithSortedIndexData:` build their runs from the indexes given, without reading past them; `-convexHull` has the right maximum depth; `-volumeDataForSliceAtIndex:` translates the slice by its depth and returns nil past the volume; `-getFloatRun:…` accepts a run that ends at the last column and refuses one that leaves the volume; `-getFloatData:floatCount:` copies at most `floatCount` floats; `-linearInterpolateVolumeVectors:…` interpolates the vectors given, with the out-of-bounds value outside the volume.
- Anonymization writes a date given for a DT tag as a DICOM date-time with its UTC offset, not as the date's description, and TM without a fraction; it reads and writes files in folders whose names are not Latin. The field of an SL tag accepts negative values.
- Reading a DICOMDIR no longer hangs, for this and every later read, when its helper does not start, and no longer loses files whose names are not ASCII.
- The MIP and MinIP of a colour series' thick slab take every slice into account, not the current and last ones only, and fill every pixel.
- A colour MPR drawn without Metal shows the mean of its slab in mean mode, not its MinIP.
- An email sent through Mail keeps all its recipients; a recipient list with an empty entry no longer hangs the application; an email sent over SMTP carries the sender that was chosen, and no longer fails when the notification sender is empty.
- Undo in the MPR and curved MPR keeps the frame of a 4D series; Endoscopy's Fly Assistant rotates by the angle it asks for.
- Fly Assistant scans its whole ±45° grid around the forward direction; it only covered a 30° corner beside it.
- A DICOM node entered in the preferences and the same node announced by Bonjour are one row that keeps the entered settings; nodes are compared without a DNS lookup.
- `invoke XMLRPC method` from AppleScript with parameters that are not a record gives a script error instead of ending the application; an empty list calls the method with no parameters.
- Email over SMTP no longer stalls when the server greets before both connections are open.
- The orthogonal PET-CT viewer's rows keep the height of the window and the columns of each other; they stayed at their initial size or collapsed.
- Fly Assistant traces every ray from the centerline point, in the resampled volume, one voxel a step, on axes at right angles; the direction it returns is in the viewer's coordinates.
- AppleScript records whose keys are AppleScript words (`name`, `id`, `path`, `URL`) reach `invoke XMLRPC method` under those names; `SelectAlbum` with `{name: "Today"}` works.
- Copying images from a shared Horos database to a DICOM node sends them to the node's own address, port and AE title; it sent them to no address unless the node was written as `AET@host`.
- Shaded volume rendering in Metal is lit like VTK's ray cast: no ambient term from the headlight, two-sided lighting, one-sided gradients at the volume's faces. It came out about 20 % brighter.
- A whole-study DICOMweb retrieve no longer holds the whole response in memory while it splits it into files.
- A DICOMweb query or retrieve that times out or is cancelled no longer leaves a `CFNetworkDownload_*.tmp` file in the temporary folder.
- The MPR of a colour volume reslices its three channels in one GPU submission, about 0.4 ms less per plane in Release; the curved MPR's operations no longer convert their sets and key paths on every request, about 7 % faster in Release.

### Security

- ROIs read from DICOM SR files, .roi and .rois files, the ROI pasteboard, the CLUT editor's pasted curves and colours, and saved curved-MPR paths no longer instantiate arbitrary classes: the old archives are checked for their class names before any object is decoded, and curved paths use secure coding. A ROI subclass defined by a plugin is no longer read back from an SR.
- The destination info a database-sharing peer sends before a copy is read without instantiating the classes it names; any class but a dictionary of strings is refused. It was read with `NSUnarchiver`, so whoever answered on the port chose the classes.
- A record parameter of an Apple Event no longer unarchives arbitrary classes: `'ObjC'` data is decoded with secure coding and only property-list classes, and anything else is refused.
- Nothing the application writes goes to a fixed or predictable name in `/tmp`, which every user of the machine can write to: DICOM SR pages, burn folders, anonymized burns, print jobs, plugin downloads, WADO recompression, 3D print folders, the unzip working folder and the privileged helper's error pipe use the user's temporary folder.
- The web portal's generated passwords draw from `arc4random`. They drew from `random()` seeded with the time of day, so a password could be found again from when it was made.

### Removed

- The choice between Metal and the original renderers: the `HorosMPRMetal` preference, the volume rendering engine setting (`MAPPERMODEVR`), the Engine toolbar items of the 3D viewers and their options in Settings → 3D. Earlier values of these preferences are ignored.
- The Compare in Metal item of the 2D viewer's contextual menu, Compare in Metal (3D) of the 3D viewer's, and the windows they opened. The viewers draw with Metal themselves, so these windows compared Metal with Metal and sent the user to an original viewer that no longer exists. `HorosPlanarComparison`, `HorosVolumeComparison`, the `HorosPlanarSource` and `HorosVolumeSource` protocols, `-[ViewerController openPlanarMetalComparison:]` and `-[VRController openVolumeMetalComparison:]` are gone with them.
- `VTKView`, `GLString`, `StringTexture`, the `NSFont (OpenGL)` category and `OpenGLScreenReader`.
- `ROI`: `-deleteTexture:` and `-loadLayerImageTexture`, deprecated since ROIs stopped keeping OpenGL textures.
- `ROICanvasGL.h` is no longer part of the plugin headers; draw on `HorosROICanvas`, which `Horos-Swift.h` declares.
- `HorosHTMLPrint.h` is no longer part of the plugin headers. It belongs to the Decompress helper, which alone implements it, and it compiled `HorosHTMLPrintSession`, `HorosPrintHTMLToPDF` and `HorosUpdateHTMLReportPDF` into every plugin that included `<Horos/Horos.h>`, a second copy of the class beside the helper's.
- OpenGL.framework from the application's link.
- The `NSNotificationCenter (AllObservers)` category: `-my_addObserver:selector:name:object:`, `-my_removeObserver:name:object:`, `-my_postNotificationName:object:userInfo:`, `-my_postNotification:`, `-my_observersForNotificationName:` and `-postExtraNotification:`. Nothing ever exchanged them with the notification center's own methods; `Horos-Swift.h` has declared them since the category moved to Swift. The plugin crash guards of `PluginManager` (`+startProtectForCrashWithFilter:`, `+startProtectForCrashWithPath:`, `+endProtectForCrash`) remain.

## 4.0.0 RC5 2022-08-01

### Added

- Support for Apple silicon (M1, M2) Macs

### Changed

- Updated ThirdParty components (e.g. DCMTK, OpenSSL, VTK, ITK)
- Improved rendering performance in 2D view
- Fixed rendering issue with StudyBox in 2D view
- Fixed rendering of tool selection popup button
- Fixed toolbar height & shadow

### Removed

- Removed support for 3Dconnexion input devices
- Removed Horos homephone
