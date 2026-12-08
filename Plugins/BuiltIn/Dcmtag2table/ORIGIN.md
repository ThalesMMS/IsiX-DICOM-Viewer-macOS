# Origin

| | |
| --- | --- |
| Source | https://github.com/ThalesMMS/dcmtag2table-OsiriX-Horos-Plugin-dev, branch `isix-plugin` |
| Revision | `c525def41ef551726982a65b1ea5776dd3eea536` (2026-12-07) |
| Licence | LGPL-3.0-only (`LICENSE`, `COPYING.LESSER` and `COPYING`) |
| Copyright | 2025–2026 Thales Matheus Mendonça Santos |

Exports the DICOM attributes of the selected studies and series, or of the
whole database, to a CSV file the user chooses, one row per series. IsiXPluginKit
API 1. The store package carries it, built by `tools/build-isix-builtin-plugins.py`;
this folder is a snapshot of the origin at that revision. The table has the
columns and values of the dcmtag2table Python project's table; the export is
written in Swift, and no code of that project is in this folder.

## Taken

- `dcmtag2table-IsiX-Plugin/Dcmtag2table/Sources`, as `Sources`: the sources the
  origin's `Dcmtag2table` target compiles into one module, with the strings of
  its `Resources/<language>.lproj` (the line the plugin manager shows, in
  English and pt-BR), which go to the bundle's `Contents/Resources/<language>.lproj`.
- `LICENSE`, `COPYING`, `COPYING.LESSER`, from the root of the origin.

## Left out

- `dcmtag2table-IsiX-Plugin/Tests` (with `Tests/reference/main.py`, which only
  the tests run), its `python_script`, the scripts, the Xcode project, `Config/`
  (its build settings are listed below) and `SDK/`: the plugin is built against
  the IsiXPluginKit of the application that carries it.
- The plugin for the former plugin API and its release bundles, the Python
  package and the documentation of the repository.

## Info.plist

The origin's `Config/Info.plist` with the values its Release build gives the
variables, and two changes: `CFBundleName` is the name the plugin manager lists,
the one its command has (the origin's is the product name, `Dcmtag2table`), and
`CFBundleGetInfoString` is the line the manager shows under it, in English: the
`InfoPlist.strings` of each language translates it, and the manager reads the
one of the application's language.

## Build

As the origin's `Config/Dcmtag2table.xcconfig` builds it: one module,
`Dcmtag2table` (the module `NSPrincipalClass` names), Swift 6 language mode
(`../BuiltInPlugins.json`), optimized, macOS 15.0, no exported symbols, linking
IsiXPluginKit without carrying a copy of it. Its save panel needs the
`com.apple.security.files.user-selected.read-write` entitlement, which the store
package has.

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
4c0fe6a36c4887993e518ab8b170ee8abffe6b4cd7a1fe1bbfed3fb64f505731  Info.plist
5dac945c331e2c8322ac7e5dc0eb2ac0225315788b884c14a30fc37ddcb239e5  LICENSE
3821da73b48a7f91174474df0aa95c8371a31a08d26c6bed99850dc0e8520705  Sources/Dcmtag2tablePlugin.swift
e4f3cabac03c8a545e9bd39629b8d360b48c9935113cbcd63303f78d38a08569  Sources/DicomHeaderReader.swift
9f60a781027f7ea04283f66bd7b20290d85bc73709557af0fe924e907d09e9a7  Sources/Exporter.swift
43bb60aabf6698498dcd740bea20e67eb56c4c29bfaf1861ca67abbd42986e8b  Sources/Resources/en.lproj/InfoPlist.strings
c234352789d5e787b754d7dbe7b697c5f32c8ea56309d0dbf4837a26f660d608  Sources/Resources/pt-BR.lproj/InfoPlist.strings
7cf09c7668e30fa597e399b9dceaf723a80aa5b21588404fe687596629770489  Sources/TagTable.swift
```
