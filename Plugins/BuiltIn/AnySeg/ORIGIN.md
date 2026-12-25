# Origin

| | |
| --- | --- |
| Source | https://github.com/ThalesMMS/IsiX-AnySeg-Plugin, branch `main` |
| Revision | `413338be055e47054614db3cb09793a0edd947be` (2026-12-16) |
| Licence | LGPL-3.0-only (`LICENSE`, `COPYING.LESSER` and `COPYING` in the repository) |
| Copyright | 2026 Thales Matheus M Santos (ThalesMMS) |

AnySeg uses clicks or brush strokes in the planar viewer to preview a mask.
Users can exclude areas with Option, propagate in both directions in the same
phase, then apply editable ROIs in one batch. The plugin runs MedSAM2 memory
encoding and attention locally in Swift and MLX. Research and education only.
Before use, users must confirm that they accept the model terms. The prompt
explains that MedMLX converted WangLab’s weights without retraining.
The first gesture downloads weights
from the pinned MedMLX revision on Hugging Face. The plugin checks the size
and SHA-256 and caches the model in the app container. Images remain local.

## Build

The store builder makes a temporary copy of this revision. It aliases the
Swift package target MLX to IsiXAnySegMLX, links that object and gives the
Objective-C marker class and resource finder private names via compiler
definitions. This keeps both static engines loadable in one process. No
inference sources, Metal kernels or public plugin interfaces change.
It runs `script/build.py` from the copy against the host's IsiXPluginKit API 1.
The arm64 slice includes the Swift inference engine
and MLX. The x86_64 slice explains the Apple silicon requirement. The plugin
carries the Metal library, credits for the port and the full MedMLX weights
notice in `Contents/Resources/Licenses/MedSAM2-Weights-NOTICE.txt`. The
host offers the registered viewer command through its toolbar and menu.

## Left out

The checkout, SDK, build products and model weights stay out of this folder.
The model has separate terms at https://huggingface.co/wanglab/MedSAM2.
To update the source, change the revision above and in `../BuiltInPlugins.json`
together.
