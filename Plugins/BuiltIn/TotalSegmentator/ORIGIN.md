# Origin

| | |
| --- | --- |
| Source | https://github.com/ThalesMMS/IsiX-TotalSegmentator-Plugin, branch `main` |
| Revision | `004f0996595230068ef0c6c4686e4934ba39dc22` (2026-12-16) |
| Licence | LGPL-3.0-only (`LICENSE`, `COPYING.LESSER` and `COPYING` of the repository) |
| Copyright | 2026 Thales Matheus Mendonça Santos |

Segments the 117 structures of TotalSegmentator's `total` task on a CT series,
on the GPU of the Mac with MLX, with the models downloaded the first time it
runs; lays them over the series as a mask and saves them as a segmentation
series of the study. IsiXPluginKit API 1, experimental. The store package
carries it.

## Fetched, not copied

Its build is more than its Swift: an engine of its own, the
TotalSegmentator-Swift engine (Apache-2.0) the repository pins as a submodule,
MLX and its Metal library, which only Xcode compiles. So this folder holds no
copy: `tools/build-isix-builtin-plugins.py` checks the repository out at the
revision of `../BuiltInPlugins.json`, with the engine at the revision that one
pins, under `build/builtin-plugins/TotalSegmentator`, and runs the
repository's `script/build.py` against the IsiXPluginKit of the application,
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

## Left out

Nothing is copied here. The repository's `SDK/` is not used: the plugin is
built against the IsiXPluginKit of the application that carries it.

## Refreshing

Changes belong in the origin repository. To take a newer revision, change
`revision` in `../BuiltInPlugins.json` and the table above together.
