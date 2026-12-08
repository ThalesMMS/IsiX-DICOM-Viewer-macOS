# Origin

| | |
| --- | --- |
| Source | https://github.com/ThalesMMS/IsiX-AI-Chat-Plugin, branch `isix-plugin` |
| Revision | `4c15be3cc7c6b3dcf6d26ff11556da8f50c9b763` (2026-12-07) |
| Licence | LGPL-3.0-only (`LICENSE`, `COPYING.LESSER` and `COPYING`) |
| Copyright | 2026 Thales Matheus Mendonça Santos |

A chat with an AI agent, on an OpenAI-compatible endpoint the user chooses, that
finds and lists studies of the local database and makes albums of them.
IsiXPluginKit API 1. The store package carries it, built by
`tools/build-isix-builtin-plugins.py`; this folder is a snapshot of the origin at
that revision.

## Taken

- `Core`, `UI` and `IsiX/Sources` but its self-test, as `Sources/Core`,
  `Sources/UI` and `Sources/IsiX`: the sources the origin's `IsiXAIChat` target
  compiles into one module, with its Objective-C exception trap
  (`IXACExceptionTrap.h` and `.m`) and the bridging header
  (`IsiXAIChat-Bridging-Header.h`) through which the Swift sees it, and the
  strings of `IsiX/Sources/Resources/<language>.lproj` (the interface's texts
  and the line the plugin manager shows, in English and pt-BR), which go to the
  bundle's `Contents/Resources/<language>.lproj`.
- `LICENSE`, `COPYING`, `COPYING.LESSER`.

## Left out

- `IsiX/Sources/IsiXSelfTest.swift`, the self-test of the origin's debug builds:
  it is compiled only with `DEBUG`, which this build never defines.
- `Plugin/` and `Resources/`: the build for the former plugin API, with its own
  Objective-C bridge, and the toolbar picture only that build uses.
- The tests, the scripts, the documentation, the Xcode projects, `Config/` (its
  build settings are listed below): the plugin is built against the IsiXPluginKit
  of the application that carries it.

## Info.plist

The origin's `Config/Info.plist` with the values its Release build gives the
variables, and two changes: `CFBundleName` is the name the plugin manager lists,
the origin's `CFBundleDisplayName` (its `CFBundleName` is the product name,
`IsiXAIChat`), and `CFBundleGetInfoString` is the line the manager shows under
it, in English: the `InfoPlist.strings` of each language translates it, and the
manager reads the one of the application's language.

## Build

As the origin's `Config/IsiXAIChat.xcconfig` builds it: one module, `IsiXAIChat`
(the module `NSPrincipalClass` names), Swift 5 language mode
(`../BuiltInPlugins.json`), optimized, the Objective-C compiled with ARC and
hidden symbols and seen through the bridging header, macOS 15.0, no exported
symbols, linking IsiXPluginKit without carrying a copy of it. It talks to the
endpoint over the network, with the `com.apple.security.network.client`
entitlement the store package has.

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
d2a84c1f898826d6703d121d0a349a15dd3b8b784a5564d2adf4ae91b43adc03  Info.plist
6397bc83aa0a81f5a130f4ae7b9f5309a9ce10fea65470856c86562765d17c52  LICENSE
235fb970da27cbf7c99c65c84eebfdcf5b2b3fd6130cde54d1e8c478419084ff  Sources/Core/AIChatSettings.swift
998a0a3b0861efaa6a2af4a22d75b949865b9233af1d08c12d924066378f21e0  Sources/Core/ChatAgent.swift
7722b221f8756332b2f45b8191fc69229863c406dd7306cf34527c62ff47eccc  Sources/Core/JSONValue.swift
4fbbe5e5d9216d484b76d03e1b5b9b8d93f67b3e52f78435e570623a390ffe0c  Sources/Core/L10n.swift
93781f168820dbe08dc603dff67548acb942b4a6770e01127f1f13c28e781547  Sources/Core/MirrorStudyDatabase.swift
9ae00cfd4e0781177607cd73d613e262e42c447a8808c560ef6bd5566fd56253  Sources/Core/OpenAIClient.swift
43544e4c098e4c89c52341d82901474f2547b6e86807a231e10fadd4e5bf08a4  Sources/Core/StudyQuery.swift
e6851ef948c3cc55c71ccfb90f61b99bdd436125b15dd73a48458a8757e11b18  Sources/Core/StudyToolbox.swift
6611e23933ac63ad2a3464b223f15f490664175aef054262bb114e0f92aec1f6  Sources/IsiX/IXACExceptionTrap.h
be6c585be59dbd4e8eb3649d427f7255a59b3b6ae21cbd7c607ac4b716924910  Sources/IsiX/IXACExceptionTrap.m
3b8e38519ced126ff4469c07ad53e66422a9fa3d4521a824105760f7387c823f  Sources/IsiX/IsiXAIChat-Bridging-Header.h
5f1642372603636b7a587ae553dc195412c2ec46f8ca33027bfc3000ce6f259f  Sources/IsiX/IsiXAIChatPlugin.swift
44d8df404a023bc1bd7cb7bde2ee55414f69f9b35e5b4036582fe7de3852a169  Sources/IsiX/IsiXDatabaseSource.swift
152775e2546f3049dc8bcfc5f5889f38c7a3d522516e51701a4a934a400dac87  Sources/IsiX/Resources/en.lproj/InfoPlist.strings
dbe293b6045ea2db0c4584dad57a182112aee6afab77bb793ff11014031ee3ea  Sources/IsiX/Resources/en.lproj/Localizable.strings
8ea819fbb05264eeee5e12add3feb4cd2556276204ad03a8463d664831c5e63d  Sources/IsiX/Resources/pt-BR.lproj/InfoPlist.strings
421c56108d7cc158a727000360ce1fd28a1fdb54b5c1ddf83f3501e1f77297a4  Sources/IsiX/Resources/pt-BR.lproj/Localizable.strings
3619abcb2e4f525fb5b1af9079b70b43d92ebc85ffc3c1ec7f58ac739aed69d0  Sources/UI/ChatView.swift
f2168befec795b93508637f7e9582d9c3377b5d57708bf0772d45f81ef118faa  Sources/UI/ChatViewModel.swift
5735118f54e30939eb1e7f53248a3ab951d560d8501c8797f53761b8002579ab  Sources/UI/SettingsView.swift
95aa0cfeddb9aa3d6c257d1be7514979d445e4a571590fb3310aee00104a6d1d  Sources/UI/WindowControllers.swift
```
