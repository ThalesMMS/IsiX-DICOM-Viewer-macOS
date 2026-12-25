# Origin

| | |
| --- | --- |
| Source | https://github.com/ThalesMMS/IsiX-Backup-Plugin-dev, branch `main` |
| Revision | `e7177171ad4fd9277d8f8b179015ceeaa5d8fc0b` (2026-12-14) |
| Licence | LGPL-3.0-only (`LICENSE`, `COPYING.LESSER` and `COPYING`) |
| Copyright | 2024–2026 Thales Matheus Mendonça Santos |

Sends the studies of the local database to a DICOM node, skipping the ones the
node already has. IsiXPluginKit API 1. The store package carries it, built by
`tools/build-isix-builtin-plugins.py`; this folder is the origin at that revision with
the local changes below.

## Taken

- `Sources/IsiXBackupCore` and `Sources/IsiXBackupPlugin`: the sources the
  origin's `IsiXBackup` target compiles into one module, with the strings of
  `Sources/IsiXBackupPlugin/Resources/<language>.lproj` (the window's texts and
  the line the plugin manager shows, in English and pt-BR), which go to the
  bundle's `Contents/Resources/<language>.lproj`.
- `LICENSE`, `COPYING`, `COPYING.LESSER`.

## Left out

- The tests (`Tests/`, which the Swift package of the origin runs on the core
  alone), the scripts, the documentation, the Xcode project, `Package.swift`,
  `Config/` (its build settings are listed below) and `SDK/`: the plugin is built
  against the IsiXPluginKit of the application that carries it.

## Info.plist

The origin's `Config/Info.plist` with the values its Release build gives the
variables, and two changes: `CFBundleName` is the name the plugin manager lists
(the origin's is the product name, `IsiXBackup`), and `CFBundleGetInfoString`
is the line the manager shows under it, in English: the `InfoPlist.strings` of
each language translates it, and the manager reads the one of the application's
language.

## Build

As the origin's `Config/IsiXBackup.xcconfig` builds it: one module, `IsiXBackup`
(the module `NSPrincipalClass` names), Swift 6 language mode
(`../BuiltInPlugins.json`), optimized, macOS 15.0, no exported symbols, linking
IsiXPluginKit without carrying a copy of it.

## Local changes

To be made in the origin too, and kept here until the revision taken has them.
The files changed carry this project's header.

- The comparison by series is the default, and settings of the former default
  take it once. In the comparison by study, a study the history does not have
  as confirmed on the destination is compared by series.
- The history marks the studies whose series were found on the destination or
  sent to it (`isConfirmed`), and the counts of the series the destination
  splits. Records of earlier versions have no mark, and are checked again.
- A node that lists a study without counting its images is trusted only for a
  study it accepted in full. A send that stopped halfway is repeated by the next
  attempt and the next run (`isIncomplete`), also when the run ended in between,
  and a study accepted in full counts as sent, with a note that its count was not
  checked (`isUncounted`).
- A failed study keeps its last manifest in the history, unconfirmed when part
  of it was sent, so the files edited here are still known as changed.
- A run holds to the local database it started with (`pinned()`): when another
  one is selected in Sources it stops, with that one reason, and the studies it
  did not reach are neither failures nor changed in the history. The automatic
  backup keeps the database it was turned on with (`scheduledDatabase`) and does
  not run on another one. The window and the reports name the database.
  `Info.plist` declares the `database.identity` capability for it.
- A run ends when the destination does not answer for five studies in a row, and
  says so; those it did not try are neither failures nor changed in the history.
  DICOM sending turned off in IsiX ends it at the first study it would send:
  `Info.plist` declares the `network.disabled` capability for it.
- The window and the reports say that the destination has as many or more
  images, not that the study is there already.
- `KitAdapters.swift` reads each Series Instance UID once.
- A study is read by its record (`series(of:)`, `images(of:)`), not by its UID,
  so an exam and its anonymized copy with the UIDs kept do not mix. Of two
  studies of a run with other files for the same instances, the first added to
  the database (the order of `databaseID`) is backed up, and the report names the one left out and says why;
  parts of an exam that share no instance go together. `Info.plist` declares the
  `database.record` capability for it.
- The notice of an automatic backup that could not start goes once that backup
  is made: a run of every study of its database, to its destination, without a
  failure.
- A saved destination that Locations no longer lists with Send on is shown as
  unavailable, with Back Up off, and only the menu of destinations changes it
  (`DestinationSelection`).
- The studies of a run go to the history as they finish, saved off the main
  thread every 50 studies or 30 seconds (`HistoryCheckpoint`,
  `BackupHistoryWriter`), and quitting records the rest with the run's summary,
  as cancelled (`BackupEngine.reportSoFar`).
- The settings keep when the last automatic backup started (`scheduleCover`).
  One whose time passed with IsiX closed or the Mac asleep starts once, half a
  minute after IsiX opens or the Mac wakes, and the window says so; the time of
  the next one is set again when the Mac wakes or its clock changes.

## Refreshing the copy

Other changes belong in the origin repository. To take a newer revision, replace
the files of this folder with the ones of that revision, keep `Info.plist` in
step with the origin's, and update the table above and the list below: the SHA-256 of
every file of this folder but this one, by path, as
`find . -type f ! -name ORIGIN.md | sort | sed 's|^./||' | xargs shasum -a 256`
prints them from the folder. The license test of the Swift sources reads the list:
a Swift file of this folder is the copy described here only while its SHA-256 is
the one listed.

## Files

```
3972dc9744f6499f0f9b2dbf76696f2ae7ad8af9b23dde66d6af86c9dfb36986  COPYING
c9f740e3eddbb3a01de0d3924a9afd17782567e20c28e55d0e2436376b5c9000  COPYING.LESSER
f4720999ed56305d530c78e00e7ca0d2407e621e05fb2c45f76284c156b4882e  Info.plist
472b2b6c0082fe124d43425823ebb3ffc555cc5f8bd945f984178c7acc90bb4f  LICENSE
0959d801b5f5e4484992b61db97a3590525417535ddcd23ef0f73bc69bc9d66c  Sources/IsiXBackupCore/Engine/BackupEngine.swift
558d2c2f51c25cbf47aec90fa2eb8c1b38090e6a60fdbe95155927a561e241ca  Sources/IsiXBackupCore/Engine/BackupModels.swift
33830020e9a525b9b892bf056e0540dc60ff9ce42d32e22f9ef525e290a6aa3c  Sources/IsiXBackupCore/Engine/BackupPlanner.swift
6ed0236115f30366fb3c8b5e37339b7b29ed32a48a92321e86b942305ce99317  Sources/IsiXBackupCore/Engine/BackupReport.swift
8fe096ec1deea6dd3da2df310325502a433edeadaa5851007e24ec53259cad58  Sources/IsiXBackupCore/Engine/BackupReportFormatter.swift
14c363e17ef440aaa8e9b8ac79708d109f1cfa82aeb15a11db0c3d8ab9a531c8  Sources/IsiXBackupCore/Engine/BackupServices.swift
70479b11596824a04a7d416e02904498b1cf6b8869858bf066c11070d036ee44  Sources/IsiXBackupCore/Engine/BackupSetupError.swift
e3326227296ad36cd51184f5d7fc5fc9bde6eca6717bfdf6aa895cdc731862ab  Sources/IsiXBackupCore/Engine/InstanceManifest.swift
1d130824383382e3210582cd0c7d61e65da97558a465d2d29be5a003d6493635  Sources/IsiXBackupCore/Engine/PauseGate.swift
d985e1003190c0bb53544d4a63ee32dab39878af5dea3989ff9018c790fe3c28  Sources/IsiXBackupCore/Engine/RemoteInventory.swift
f3ec932deeebb8950a54858b57a214d4dc937cbf6c7d28bf36f362ec23c69930  Sources/IsiXBackupCore/Engine/ReportExport.swift
de2b42e5991b3f1c15b86c076021b795b73eedc3ae16cfbea6098aedf927ff13  Sources/IsiXBackupCore/History/BackupHistory.swift
58bb75e0595dffac9a166157cef607451de1a60bb693d6c6651189f0413b49e1  Sources/IsiXBackupCore/History/BackupHistoryStore.swift
bfcb32d4aec60fd4a0d0456041bba3bf49997497326be5399ab101e620efb06f  Sources/IsiXBackupCore/History/HistoryCheckpoint.swift
b45f6030b58c9e27094f181e9fa62e62bd01c06f581a39b1aee139280afb9a46  Sources/IsiXBackupCore/Settings/BackupSchedule.swift
f89113b4f3af76e677d0827cc36f5e6462007954ebf89f863f5484c02ce64d48  Sources/IsiXBackupCore/Settings/BackupSettings.swift
cec59f750ef9f9aba33e76e202f807e4fd8dabc03f10e9d268447883a1fbce1d  Sources/IsiXBackupCore/Settings/BackupSettingsStore.swift
ef1dfcba2f70880a4fac87f47c8d60a27ee2ba8ffd22789f3fb53651e97c65af  Sources/IsiXBackupCore/Support/L10n.swift
10d50071e19c1587c9a4fc983e7e8eea75f90840d660bd0af8e54a1c860a7bd6  Sources/IsiXBackupCore/Support/PluginStorage.swift
7405384c7beda56758874faa1d3330621824403af280f7599065bb1ee0b61f1c  Sources/IsiXBackupPlugin/BackupController.swift
f3fb18d50f7ed587cc67d942a1210053cd467b711dff9e7b8eb10684a446a035  Sources/IsiXBackupPlugin/BackupWindowController.swift
de42d0d0b16294cbc9ce7c1e8b83ca897f3da05045c0e1d216a0976d055d36e2  Sources/IsiXBackupPlugin/IsiXBackupPlugin.swift
95defac6f6d437be248d2729e74237473a4027a796ec4d103b08e0ddf0b8ae52  Sources/IsiXBackupPlugin/KitAdapters.swift
64627facd5018666f99a4b4dd1b988326bc11af66a3441baf0f00732e40591bb  Sources/IsiXBackupPlugin/Resources/en.lproj/InfoPlist.strings
f7a7c018db680f19f3faa48edb93e8abb63507d7c5cd482453db34d0bba930da  Sources/IsiXBackupPlugin/Resources/en.lproj/Localizable.strings
0127c9c116e0e1fad6a32b61c0522c42df7b12a54e68e64d228808cf80a46baf  Sources/IsiXBackupPlugin/Resources/pt-BR.lproj/InfoPlist.strings
6c2eeb340d9dddff77bfdd57fa2e2b8ddef1b96df1b75a5993fa45a3a33bcc48  Sources/IsiXBackupPlugin/Resources/pt-BR.lproj/Localizable.strings
```
