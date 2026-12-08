# Origin

| | |
| --- | --- |
| Source | https://github.com/ThalesMMS/TransferSyntaxFinder, branch `isix-plugin` |
| Revision | `abeabecdbe49c4ac2387639a75b81bf4c3f5b776` (2026-12-07) |
| Licence | LGPL-3.0-only (`LICENSE`, `COPYING.LESSER` and `COPYING`) |
| Copyright | 2026 Thales Matheus Mendonça Santos |

Finds the studies of the database whose files have a given transfer syntax, and
makes albums of them. IsiXPluginKit API 1. The store package carries it, built
by `tools/build-isix-builtin-plugins.py`; this folder is a snapshot of the origin
at that revision.

## Taken

- `Sources/Core`, `Sources/Finder`, `Sources/IsiX/IsiXFinderHost.swift` and
  `Sources/IsiX/TSFIsiXPlugin.swift`: the sources the origin's
  `IsiXTransferSyntaxFinder` target compiles into one module, with the strings
  of `Sources/Finder/Resources/<language>.lproj` (the window's texts, in English
  and pt-BR) and of `Sources/IsiX/Resources/<language>.lproj` (the line the
  plugin manager shows), which go to the bundle's
  `Contents/Resources/<language>.lproj`.
- `LICENSE`, `COPYING`, `COPYING.LESSER`.

## Left out

- `Sources/IsiX/TSFSelfTest.swift`, the self-test of the origin's debug builds:
  it is compiled only with `DEBUG`, which this build never defines.
- `Sources/Plugin` and `Resources/Info.plist`: the build for the former plugin
  API, with its Objective-C bridge.
- The tests, the scripts, the documentation, the Xcode projects, `Package.swift`,
  `Config/` (its build settings are listed below) and `SDK/`: the plugin is built
  against the IsiXPluginKit of the application that carries it.

## Info.plist

The origin's `Config/Info.plist` with the values its Release build gives the
variables, and two changes: `CFBundleName` is the name the plugin manager lists
(the origin's is the product name, `IsiXTransferSyntaxFinder`), and
`CFBundleGetInfoString` is the line the manager shows under it, in English: the
`InfoPlist.strings` of each language translates it, and the manager reads the
one of the application's language.

## Build

As the origin's `Config/IsiXTransferSyntaxFinder.xcconfig` builds it: one module,
`IsiXTransferSyntaxFinder` (the module `NSPrincipalClass` names), Swift 5
language mode (`../BuiltInPlugins.json`), optimized, macOS 15.0, no exported
symbols, linking IsiXPluginKit without carrying a copy of it.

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
46478b37dfbda3fa6b2e56e3dc6047b16b751d0e2a4583d21ec6349bddc6c5c1  Info.plist
084039d2b5b2c477da99ae33efa6b5766feed387a3bd1795165e447f450dfde0  LICENSE
4b96db53469bd15bf2832368481e0ebff0c066ac788cd9cc6485731b65ec0a1b  Sources/Core/DICOMReader.swift
163c0bd68eae29e26170051a37fff11b95c903aa7750f42b29fec63c4883d213  Sources/Core/FileSafety.swift
48e7e4ed78740a2ccd403ef119d04db6a0e0edce947acf2a9281128d1d95eebd  Sources/Core/L10n.swift
6a86aaa5e90cc3c6f5ebf3a2b585cc1488ef1b7bfd8947df126983058b19de02  Sources/Finder/FinderEngine.swift
33c470db42770c75b099f5a09837ba3a6c4ab4b15e491bba47155c65406901f2  Sources/Finder/FinderHost.swift
1c6302b2887f58d8aef28a76e2dabbcabee193f1ecb0502568ae5a4589b17a6d  Sources/Finder/FinderWindowController.swift
660827b4c103b7c76027318f2be0e6c52eeedf8b5e73884ae1d8175c945a59ca  Sources/Finder/Resources/en.lproj/Localizable.strings
d1ad464d948b66fe797096ec8ee1f119ba17fd603c5d4251b25956ff8d884e21  Sources/Finder/Resources/pt-BR.lproj/Localizable.strings
4387d15462896d466ecd7a3cbacddb3db1107745d845de909e2d74fb7ab5f992  Sources/IsiX/IsiXFinderHost.swift
2ff645b5023b2b0207cc8727b6d7e52173a0eac1f5ac9eec16d6962ba93f4874  Sources/IsiX/Resources/en.lproj/InfoPlist.strings
1afd78f1d60ebc651f62f66998f4695b04b7705f72d4f99a7694f003255da677  Sources/IsiX/Resources/pt-BR.lproj/InfoPlist.strings
eed244a6323c347a1a246a00f9688e09a4a20481769e07e99f7090f7cc705aca  Sources/IsiX/TSFIsiXPlugin.swift
```
