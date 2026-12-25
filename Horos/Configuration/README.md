# Distribution builds

Both channels compile the same `Horos` target in Release for Apple Silicon; the GitHub
channel also builds a separate x86_64 package for the Intel Macs that run macOS 15 or later
(`HOROS_RELEASE_ARCH=x86_64`, with its own dependencies under `build/x86_64`). The App
Store export combines arm64 and x86_64 archives into one Universal 2 application.
The local App Store validation build remains arm64. The scripts select an
xcconfig override; the viewers, DICOM processing and database implementation stay
shared. The dependency cache is shared, so distribution builds run one at a time.

```sh
./script/build_github.sh
./script/build_appstore.sh
```

The GitHub build is written to `build/Release/<arch>/IsiX DICOM Viewer.app`, arm64 by
default. It includes
the updater and external plugins and has no sandbox entitlement on the main app.
The Quick Look extensions remain sandboxed.

The App Store build is written to `build/AppStore/IsiX DICOM Viewer.app`. It uses
`MACAPPSTORE` in both Swift and Objective-C, excludes the updater and external
plugin installation/loading, and enables App Sandbox. Its default bundle ID is
`thalesmms.isis.Isis-DICOM-Viewer`, matching the existing App Store Connect entry
and allowing the channels to coexist. It uses
its own container and does not automatically open or migrate the direct build's
database. Users can choose an existing database folder explicitly. Access to
selected database and import locations is stored as security-scoped bookmarks.

Its credentials (DICOMweb, WADO, OpenID Connect, the portal's mail server and
XML-RPC) are in the data protection keychain, which the application identifier of
the store's provisioning profile gives access to. The local build has no such
identifier and keeps them in the login keychain. Neither starts a child process to
read them, as the GitHub build does: the sandbox does not let the application run
itself again.

Both default builds are signed ad hoc for local validation. The local signatures
allow loading the embedded libraries without a Team ID. That exception is not in
the App Store distribution entitlements.

To archive with Xcode signing and export a package for App Store Connect:

```sh
ISIS_APPSTORE_TEAM=YOUR_TEAM_ID ./script/build_appstore.sh --export
```

This requires development/distribution certificates and provisioning profiles for
the app and its Quick Look extensions. It archives each architecture with its
own dependency cache, combines all executable slices and debug symbols, and
audits the exported package for both architectures. It writes an xcarchive and export under
`build/AppStore`. It does not upload or submit the app. Store acceptance and
signed export are separate from successful local compilation.

Set `ISIS_APPSTORE_BUILD` to an unused Apple build number and
`ISIS_APPSTORE_VERSION` to the version in App Store Connect (default `1.0`).
`ISIS_APPSTORE_BUNDLE_ID` can select another registered app. The build number
defaults to `YYMM.DD.sequence`, with at most four digits in the first component
and two digits in each remaining component. App and extension versions stay in
sync. Set `ISIS_APPSTORE_ALLOW_PROVISIONING_UPDATES=1` to let the existing Xcode
account manage signing profiles during archive and export.

The GitHub channel retains the `HOROS_RELEASE_BUILD` and `HOROS_RELEASE_SEQUENCE`
build-number contract. `script/build_release.sh` remains the compatible
direct-build entry point.
