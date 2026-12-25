# Contract for the argument-based DICOM modification selector

`+[XMLController modifyDicom:encoding:]` retains its selector, Objective-C
types and `int` return value. `params[0]` holds the program name, followed
by options and values and one or more files. The separate
`modifyDicom:dicomFiles:reasons:` overload retains its editing and
anonymization policies.

## Consumers and implementation

The Swift extension `XMLController+DICOMEditing.swift` declares the selector
with `@objc(modifyDicom:encoding:)` and calls `HorosModifyDICOMCLI`. A targeted
checkout search found no internal calls to the CLI overload. `API-Headers.pl`
published the declaration in the former plugin SDK, retired in 6.0. The
selector remains part of the app contract. New plugins use IsiXPluginKit.
The generic packager also copied the `mdf*` headers. The Mdf classes were
C++ implementation details of the retired engine, separate from the retained
facade. Their use was confined to the two `mdf*` pairs and the old wrapper.
The preferences include was unnecessary. The pair in the preferences folder
is independent.

The host adapter (`Adapters/DCMTK/IsiXDCMTKModifyCLI.mm`, formerly
`HorosDICOMCLI.mm`) uses `OFCommandLine`, `DcmPath`, `DcmFileFormat`,
`DcmItem`, the dictionary and the UID generator from DCMTK. The app neither
copies nor compiles files from `dcmdata/apps`. The library comes from the
original DCMTK archive declared in `Horos/Scripts/external-sources.json`,
public revision `b36d245e372846f1540d6303914d1d7cad3c0b2a`. Its `COPYRIGHT`
and notices in the license catalog remain in place. Michael Onken/OFFIS
(2003–2005) authored the removed `mdf*` files, with adaptations by the host.
Their removal leaves that attribution intact and separate from authorship
of the new adapter.

## Accepted options

Long and short names are equivalent. The upstream parser also supports
`@file` argument files. The last value wins within each option group.
Operations run in the order supplied.

| Group | Long name and short alias |
| --- | --- |
| Information | `--help -h`, `--version`, `--debug -d`, `--verbose -v` |
| Errors | `--ignore-errors -ie` |
| Input | `--read-file +f`, `--read-file-only +fo`, `--read-dataset -f` |
| Input transfer syntax | `--read-xfer-auto -t=`, `--read-xfer-detect -td`, `--read-xfer-little -te`, `--read-xfer-big -tb`, `--read-xfer-implicit -ti` |
| Parsing | `--accept-odd-length +ao`, `--assume-even-length +ae`, `--enable-correction +dc`, `--disable-correction -dc` |
| Deflate (zlib builds) | `--bitstream-deflated +bd`, `--bitstream-zlib +bz` |
| Operations (one argument) | `--insert-tag -i`, `--modify-tag -m`, `--modify-all-tags -ma`, `--erase-tag -e`, `--erase-all-tags -ea` |
| UID | `--gen-stud-uid -gst`, `--gen-ser-uid -gse`, `--gen-inst-uid -gin`, `--no-meta-uid -nmu` |
| Output | `--write-file +F`, `--write-dataset -F` |
| Output transfer syntax | `--write-xfer-same +t=`, `--write-xfer-little +te`, `--write-xfer-big +tb`, `--write-xfer-implicit +ti` |
| VR | `--enable-new-vr +u`, `--disable-new-vr -u` |
| Group length | `--group-length-recalc +g=`, `--group-length-create +g`, `--group-length-remove -g` |
| Lengths | `--length-explicit +le`, `--length-undefined -le` |
| Padding | `--padding-retain -p=`, `--padding-off -p`, `--padding-create +p` (two nonnegative integers up to Uint32.max) |

Defaults are automatic reading, original transfer syntax (TS), file format,
explicit lengths, recalculation of existing group lengths, no padding (the
previous engine's effective value), related UID updates and error handling
enabled. Explicit input TS requires `--read-dataset`. Retaining or creating
padding conflicts with dataset-only output. Debug and verbose are accepted.
Error diagnostics omit DICOM values. Help and version return information and
success without terminating the app. Empty arguments, invalid types, invalid
options or values and unrepresentable strings return errors. The adapter
never calls `exit()` or silently converts a string to a NULL pointer.

## Tags, paths, encoding and errors

- Supply numeric tags `(gggg,eeee)` or current dictionary keywords. Insert
  creates or replaces the leaf. Modify and erase require an existing leaf.
  An empty value sets the value to empty. The first `=` separates path and value.
- Paths such as `Sequence[0].Sequence[1].Tag` use zero-based indices and
  allow arbitrary depth within reader limits. Sequences and items must exist
  even for insert. Wildcards, automatic item creation and index narrowing
  are unsupported.
- Modify-all updates every occurrence of the tag and ignores the path prefix,
  matching the previous engine. Erase-all searches recursively below the
  addressed item. Existing VRs use the library's `putString`, retaining the
  element and private creator. SQ and binary values follow upstream rejection
  rules independently of the NSArray editor.
- Inserting an unknown tag, including a private one without a dictionary VR,
  creates an empty UN. A known creator and tag use the contextual VR. The
  adapter never invents private creators or reassigns blocks.
- Insert and modify reject group 0000 and invalid groups 0001/0003/0005/0007/FFFF.
  The existing contract permits group 0002 in the dataset. Erase allows all
  groups. Inserted or modified SOP UIDs update their file meta information
  counterparts unless `-nmu` is set. As before, `-gin` always updates them.
  Erase never forces a file meta information UID update.
- `encoding` controls value bytes without automatic file character set
  conversion. `SpecificCharacterSet` remains editable by tag. Unrepresentable
  Unicode and NUL cause an error before writing. File paths use UTF-8
  independently of value encoding. Global I/O flags are restored.
- Zero indicates success. A positive result counts failed operations or files.
  Argument errors return one. The adapter attempts every job for a loaded
  file. Errors accumulate across the batch. After an error, later files also
  remain unpublished unless `-ie` is set. Ignoring errors allows publication
  of valid operations while preserving the error count. Loading or materializing
  a file unsuccessfully counts once and skips its jobs.

## Publication and integrity

File input uses `HorosDCMTKSeekableInput`. The owner retains the source and,
for deflated input, the expanded seekable backing until saving completes,
without `loadAllDataIntoMemory`. File meta information supplies the original
deflated TS. Unless conversion is requested, that TS takes precedence over
the backing's little-endian TS. `read-file-only` still rejects missing file
meta information or TS. The detect flag retains native DCMTK detection and
leaves the declared compressed TS intact.

`read-dataset` still calls `DcmFileFormat.loadFile` directly with the CLI's
unknown, little-endian, big-endian or implicit TS and an intact seekable
source. Raw datasets without meta information have no forced deflated input
TS, fallback or normalization to accept it. Native values also remain deferred
until save.

The adapter writes complete output to a temporary file in the same directory
and checks flush and close. It publishes a complete `.bak` backup and then
replaces the original by rename. Operation or read errors, truncation and
failures creating, writing or closing temporary files or backups leave the
original at its path. Previous backups stay intact until publication. All
exit paths remove temporary files. Publication excludes special files and
symlinks. Backups preserve POSIX permissions and bytes. Extended attributes
are outside the contract.

Without a requested TS change, the TS and pixel payloads stay intact.
Explicit conversion requires `canWriteXfer` and never falls back silently.
Dataset-only output still reverts to file format for encapsulated pixels.
Requested endian or VR changes can alter encoded bytes while preserving
values. Upstream normalization of meta information, group lengths, lengths
and padding precludes a byte-for-byte guarantee for the entire file.

## Focused test

`python3 tests/test-dicom-cli.py` compiles the current selector and adapter
with archives from the standard build. `--install PATH` uses headers and
archives from an existing build as read-only inputs without sharing outputs.
The test requires pydicom 3. Missing dependencies produce a skip (exit 2).
The test creates synthetic data in a temporary directory and uses pydicom
to check the tree, values, VRs, pixels and TS. The public declaration also
compiles in Objective-C and Objective-C++. The test uses neither historical
fixtures nor the user's database or app.
