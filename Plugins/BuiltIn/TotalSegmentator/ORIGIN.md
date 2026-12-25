# Origin

| | |
| --- | --- |
| Source | https://github.com/ThalesMMS/IsiX-TotalSegmentator-Plugin, branch `main` |
| Revision | `004f0996595230068ef0c6c4686e4934ba39dc22` (2026-12-16) |
| Licence | LGPL-3.0-only (`LICENSE`, `COPYING.LESSER` and `COPYING` of the repository) |
| Copyright | 2026 Thales Matheus Mendonça Santos |

Segments CT series (`total`, ventricular parts, head and abdominal muscles,
liver and vertebral tasks) and MR series
(`total_mr`, standard only, 50 structures with datasets 850 and 851)
on the GPU of the Mac with MLX, with the models downloaded the first time it
runs; lays them over the series as a mask and saves them as a segmentation
series of the study. IsiXPluginKit API 1, experimental. The store package
carries it.

## Pinned build and local adaptations

Its build is more than its Swift: an engine of its own, the
TotalSegmentator-Swift engine (Apache-2.0) the repository pins as a submodule,
MLX and its Metal library, which only Xcode compiles. The tool
`tools/build-isix-builtin-plugins.py` checks the repository out at the
revision of `../BuiltInPlugins.json`, with the engine at the revision that one
pins, under `build/builtin-plugins/TotalSegmentator`, copies its sources to a temporary folder, overlays the
local `Plugin/` files listed below, then runs the repository's `script/build.py` against the IsiXPluginKit of the application,
universal as the application is. The x86_64 slice is the plugin's own sources
without the engine: on an Intel Mac, or under Rosetta, its command says that
TotalSegmentator needs Apple silicon. The bundle carries the licence texts of
the plugin, the engine, MLX, mlx-swift and swift-numerics, and its licences
window lists each distinct licence and notice of the downloaded models
with the dataset numbers it covers.

The models are downloaded from the releases of
https://github.com/ThalesMMS/TotalSegmentator-MLX into the application's
container, with the `com.apple.security.network.client` entitlement the store
package has, each file checked against the SHA-256 of the catalog the engine
compiles in.

The local Swift sources select tasks by modality and availability, check the
grid, series and phase before committing labels, put each slice of labels on
the image it was computed from when the viewer turned the stack over or sorted
it during the run, and give the chooser the corresponding English and Brazilian
Portuguese strings. The application uses
the same plugin identity, capabilities and API as the pinned revision. The
separate engine, Metal runtime, model catalog and model licensing are unchanged.
The temporary source tree is discarded after the build. No changes are made to
the source checkout or the submodule.

## Left out

The repository's `SDK/` is not used. The plugin links the IsiXPluginKit of the
application that carries it. `Tests/SeriesPlanTests.swift` is a standalone
arm64 check for the bundled engine. It is never added to the plugin. Compile it
with `Plugin/Sources/SeriesPlan.swift` against the same engine modules and
objects as the plugin, with `-parse-as-library`. With no arguments it checks
selection, geometry, memory limits and label mapping. To also run local
inference and cancellation, pass the installed model root and the MLX
metallib path in that order. To check cancellation of the CT regional plans
instead of running MR inference, append `--cancel-ct`. The tests do not
download any models.

## Refreshing

To take a newer revision, change `revision` in `../BuiltInPlugins.json` and
the table above together. Reconcile the local files with the new sources and
regenerate the SHA-256 list below. Only files below `Plugin/` go into the
temporary tree.

## Local files

```
cae601a91bb55e564ce8f5d72f98c01be099e3395cce4aea3d8850ae9251255c  Plugin/Info.plist
26510837c5e29e4174e7c679bfc7f2c6e9e29fd04933e5064113fa96695e0a47  Plugin/Resources/en.lproj/InfoPlist.strings
1c3397cdd2bbb681c36d4d33fe2687249a59c17ecc3cc7ceb43ec3e3b9d1f639  Plugin/Resources/en.lproj/Localizable.strings
23c71600ed1996614fecc5c7271a322408014a0c72db14a1c53a8e7d623efe94  Plugin/Resources/pt-BR.lproj/InfoPlist.strings
971a7eba21e2d7c9f2e4b85191fc3680e7ee08c85a638c345f4034aaf84fc9d5  Plugin/Resources/pt-BR.lproj/Localizable.strings
3ab54149c1627dc91340fa568f8811e58595869d9bc96a97c6b4e3d1ca9f0ef6  Plugin/Sources/Chooser.swift
8fa4cfee0321ec61eb4277a70bc6b799fa853599218d1510edd5caa928284be7  Plugin/Sources/SegmentationController.swift
f90552720590fba29e6b418db5fc871dc20fd23fc3140aa41b0c272ec828243c  Plugin/Sources/SeriesPlan.swift
59238b6b4143b8056568efa6a2951902f26b012a8e34e6f35613a851da60baa4  Tests/SeriesPlanTests.swift
```
