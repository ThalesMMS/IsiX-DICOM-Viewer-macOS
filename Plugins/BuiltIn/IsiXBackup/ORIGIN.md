# Origin

| | |
| --- | --- |
| Source | https://github.com/ThalesMMS/OsiriX-Backup-Plugin-dev, branch `main` |
| Revision | `9ce026a0d50efdc4e8b0d8882e7799d84aaab846` (2026-12-07) |
| Licence | LGPL-3.0-only (`LICENSE`, `COPYING.LESSER` and `COPYING`) |
| Copyright | 2024–2026 Thales Matheus Mendonça Santos |

Sends the studies of the local database to a DICOM node, skipping the ones the
node already has. IsiXPluginKit API 1. The store package carries it, built by
`tools/build-isix-builtin-plugins.py`; this folder is a snapshot of the origin at
that revision.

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

## Refreshing the copy

Changes belong in the origin repository. To take a newer revision, replace the
files of this folder with the ones of that revision, keep `Info.plist` in step
with the origin's, and update the table above and the list below: the SHA-256 of
every file of this folder but this one, by path, as
`find . -type f ! -name ORIGIN.md | sort | sed 's|^./||' | xargs shasum -a 256`
prints them from the folder. The license test of the Swift sources reads the list:
a Swift file of this folder is the origin's only while its SHA-256 is the one listed.

## Files

```
3972dc9744f6499f0f9b2dbf76696f2ae7ad8af9b23dde66d6af86c9dfb36986  COPYING
c9f740e3eddbb3a01de0d3924a9afd17782567e20c28e55d0e2436376b5c9000  COPYING.LESSER
6f322e9a1b9bd1ba5848c015a509897cabbd3f93b88c3bcc274bdcd2b303315b  Info.plist
472b2b6c0082fe124d43425823ebb3ffc555cc5f8bd945f984178c7acc90bb4f  LICENSE
c12074d2ac99e98b4d2075c52f912440c5d2a84492a71a776423bdfffd2a6e69  Sources/IsiXBackupCore/Engine/BackupEngine.swift
08240111b75ac2956617e85956071730c9bc94be13d4715f11d85a8a5dc0a026  Sources/IsiXBackupCore/Engine/BackupModels.swift
464614e796939c0169becdfc457e217eec6b538170d08b7d5b3dc32f55e114a2  Sources/IsiXBackupCore/Engine/BackupPlanner.swift
d7b2fc4786959ecf91fcdbe490bb1ebbf12685b61e08592e2b2a11ce14aff396  Sources/IsiXBackupCore/Engine/BackupReport.swift
1227c44762f691d8bb4ec63b2d51e329960564a90050fcda31f12cac11d9ff48  Sources/IsiXBackupCore/Engine/BackupReportFormatter.swift
51830949dfc8c2c4422e6934433cb04456e12c7e18e8bdff17ade3d1a0eacdfc  Sources/IsiXBackupCore/Engine/BackupServices.swift
e25eda78912cfb1a1db2601a18475d0cde2c49800ae08e7f12859f1a25efe695  Sources/IsiXBackupCore/Engine/BackupSetupError.swift
1d130824383382e3210582cd0c7d61e65da97558a465d2d29be5a003d6493635  Sources/IsiXBackupCore/Engine/PauseGate.swift
02d5a85e3e522dea474948890bbcc559f7198a4f8e39fae8d7ea9264fa889853  Sources/IsiXBackupCore/Engine/RemoteInventory.swift
c77986a470ae4875142d923b22b054aa97570aef93fa4f0b15f4237294cc3136  Sources/IsiXBackupCore/History/BackupHistory.swift
58bb75e0595dffac9a166157cef607451de1a60bb693d6c6651189f0413b49e1  Sources/IsiXBackupCore/History/BackupHistoryStore.swift
41a4838394bbe09af043cb3f10084d297cc0e989435efb10d769e213bea74053  Sources/IsiXBackupCore/Settings/BackupSchedule.swift
83733ef9d477348ef900e38d35c672bf713553efc93e684e88729607dcb962c5  Sources/IsiXBackupCore/Settings/BackupSettings.swift
cec59f750ef9f9aba33e76e202f807e4fd8dabc03f10e9d268447883a1fbce1d  Sources/IsiXBackupCore/Settings/BackupSettingsStore.swift
ef1dfcba2f70880a4fac87f47c8d60a27ee2ba8ffd22789f3fb53651e97c65af  Sources/IsiXBackupCore/Support/L10n.swift
6dbdf595aa24f019bcc5a286bf42b6defe9bca00260660941d32c6c3e6cacc22  Sources/IsiXBackupCore/Support/PluginStorage.swift
75bebc5bf226a8251303842eecf7e1769a78501f9176af359efbff8329f45baa  Sources/IsiXBackupPlugin/BackupController.swift
3a462f446e6fd1faf4830ff93a0b735d9d4d4745f0ec97d7de1d41395d854a2a  Sources/IsiXBackupPlugin/BackupWindowController.swift
de42d0d0b16294cbc9ce7c1e8b83ca897f3da05045c0e1d216a0976d055d36e2  Sources/IsiXBackupPlugin/IsiXBackupPlugin.swift
9f823bab08871f37bdaa134cd2781b0b8ddf866db494c8a31645d2e962ddf4db  Sources/IsiXBackupPlugin/KitAdapters.swift
64627facd5018666f99a4b4dd1b988326bc11af66a3441baf0f00732e40591bb  Sources/IsiXBackupPlugin/Resources/en.lproj/InfoPlist.strings
28765f2720552d949270e3f4f595224cf6a66aa65ca97a4f8a8453856ad9115c  Sources/IsiXBackupPlugin/Resources/en.lproj/Localizable.strings
0127c9c116e0e1fad6a32b61c0522c42df7b12a54e68e64d228808cf80a46baf  Sources/IsiXBackupPlugin/Resources/pt-BR.lproj/InfoPlist.strings
9296d2b3941cd6499608c363fd5ec0f0e9f30490b238c8e3dae9a59564f3ec76  Sources/IsiXBackupPlugin/Resources/pt-BR.lproj/Localizable.strings
```
