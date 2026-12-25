# Lung nodule candidates

Optional local research plug-in for IsiX on Apple silicon, macOS 15+. No clinical validation. A candidate, a missing candidate or a blank mask is not a diagnosis. The command requires a regular CT series and processes one phase. It keeps the original layers and adds a new layer each time. The reader in the host also works on imported masks, independently of MLX.

## Use

1. Install the Fast CT model (297) through the regular TotalSegmentator plug-in. See the preparation steps below for the independent residual network (913) and optional full-precision crop (298). The command never downloads a model.
2. Place the locally built bundle in `~/Library/Application Support/IsiX/Plugins/`, restart IsiX, open a chest CT and choose **Plugins › ROI Tools › Lung nodule candidates (research)…**. Check the series and confirm. Cancel through Activity.
3. If a local 298 bundle is present, the dialog offers both the robust 3 mm crop (297) and the 6 mm reference crop (298). Each choice runs exactly one crop model followed by the same detector. The layer name records the crop and plug-in version. A failed crop never silently runs the other model.
4. Open **Masks**, then **Review lung nodule candidates…** in the new layer's context menu. Click a row for the largest cross-section or click the visible mask to select a row. The source mask remains unchanged.

Only the known nodule class (2, `lung_nodules`) contributes candidates. Label 1 is lung. Face-connected voxels form one object, including touching nodules. Ties in area use the first native slice, with a representative voxel near the in-plane centroid. Volume is in mm³. The center in LPS mm is the centroid of all voxel centers in the object. A boundary flag indicates contact with the image edge. There is no per-candidate probability in this mask.

## Preparation

Use a local checkout of [IsiX TotalSegmentator](https://github.com/ThalesMMS/IsiX-TotalSegmentator-Plugin) with its pinned submodule and a complete arm64 Release engine build. The Swift engine supplies the geometry, resampling, verified model store and Fast CT inference. The 913 network is independent and does not override support for other architectures in the model catalog.

Download the [open 913 checkpoint](https://github.com/wasserth/TotalSegmentator/releases/download/v2.5.0-weights/Dataset913_lung_nodules.zip) separately. Consult the upstream [subtask table and model license](https://github.com/wasserth/TotalSegmentator#subtasks). No model files are distributed here. The SHA-256 digests in `expected-manifest.json` were computed locally from the release ZIP and the resulting FP32 safetensors file. They pin this conversion, not a publisher signature.

Use Python with NumPy 2 and PyTorch 2.13 for one-time conversion. Run the commands in this directory, with ENGINE_SOURCE pointing to the matching plug-in source directory and SDK to the directory containing IsiXPluginKit.framework. Choose a fresh output folder. In a sandbox, set MODELS to the container's matching directory. The environment variable ISIX_TOTALSEGMENTATOR_MODELS also overrides the model root.

```sh
MODELS="${ISIX_TOTALSEGMENTATOR_MODELS:-$HOME/Library/Application Support/IsiX/TotalSegmentator/Models}"
python3 -B prepare.py /path/to/Dataset913_lung_nodules.zip "$MODELS/Lung913"
python3 -B build.py --engine "$ENGINE_SOURCE/build/engine" --source "$ENGINE_SOURCE" --sdk "$SDK" --output /tmp/lung-plugin
```

A partial conversion without its manifest cannot run. The native loader checks architecture, source hash, file hash, tensor names, types, shapes and count. It never interprets an arbitrary checkpoint as an executable model. There is no Python runtime dependency. Keep weights, clinical images and generated outputs outside version control.

### Optional 6 mm crop

The optional crop requires the original full-precision [Dataset298 checkpoint](https://github.com/wasserth/TotalSegmentator) extracted into a local directory. Its parent folder must contain `Dataset298_TotalSegmentator_total_6mm_1559subj`. The separately hosted half-precision model is incompatible. Use the existing Fast model’s upstream license file and the tools from [TotalSegmentator-Swift 8937cc9](https://github.com/ThalesMMS/TotalSegmentator-Swift/tree/8937cc9991fbb3003246d3e825a0f552320ceec5). The export includes dependency versions and is pinned to PyTorch 2.13.0, NumPy 2.4.2, safetensors 0.7.0, MLX 0.30.6, nnunetv2 2.6.2 and dynamic-network-architectures 0.4.2. Set TS_TOOLS to the converter's tools directory.

```sh
python3 -B prepare_crop.py --tools "$TS_TOOLS" --source "$EXTRACTED" \
    --license "$MODELS"/297-*/LICENSE-TotalSegmentator.txt --output "$MODELS/Lung298"
```

The offline converter checks the hashes of the original checkpoint, plans, class mapping and license. It exports with a 0.8 step and writes the bundle only if its manifest matches the native loader. Each model uses a 20 mm margin around the five lung lobes. Detector windows have a 0.5 step and use no mirror augmentation. Predictions are combined before returning to the CT grid.

## Focused numerical checks

The PyTorch reference also requires dynamic-network-architectures. Using a fresh temporary directory, set ARCHIVE to the same ZIP. The checks use synthetic inputs. Pass criteria are a maximum absolute error of 0.02 and at least 99.9% agreement on argmax classes. A separate synthetic restoration case requires exact label agreement on the original inverted grid.

```sh
work=$(mktemp -d)
python3 -B Tests/reference.py "$ARCHIVE" "$work/ref"
python3 -B Tests/reference.py "$ARCHIVE" "$work/windows" --windows
for mode in Equivalence WindowTests; do
    python3 -B build.py --engine "$ENGINE_SOURCE/build/engine" --source "$ENGINE_SOURCE" --sdk "$SDK" --output "$work/bin" --test "$mode"
done
"$work/bin/Equivalence" "$MODELS/Lung913" "$work/ref"
"$work/bin/WindowTests" "$MODELS/Lung913" "$work/windows"
```

The tests cover all six encoder stages and final logits on a 64³ input, two overlapping 32 × 32 × 64 windows, cancellation and crop restoration. Weighted logits and denominators accumulate in Float32. The PyTorch window fixture also reports how half-precision accumulation affects the same predictions. The geometry check uses NumPy, SciPy and scikit-image to test an asymmetric CT phantom with original and reversed slice order. The optional full-size comparison bounds CPU convolution workspace by splitting output depth, keeping the entire normalization field.

```sh
for mode in GeometryTests DetectorValidation; do
    python3 -B build.py --engine "$ENGINE_SOURCE/build/engine" --source "$ENGINE_SOURCE" --sdk "$SDK" --output "$work/bin" --test "$mode"
done
python3 -B Tests/geometry.py "$work/grid"
"$work/bin/GeometryTests" "$work/grid"
python3 -B Tests/reference.py "$ARCHIVE" "$work/full" --full
"$work/bin/Equivalence" "$MODELS/Lung913" "$work/full" --full
```

The local detector validation binary expects an axial CT in little-endian Float32 HU (X fastest, increasing Z, standard LPS orientation), the name of a new UInt8 output file, slice count, X/Y/Z spacing in mm, crop model number (297 or 298), and optional columns and rows (default 512 each). Use the same model root as the plug-in. Output classes are 0, 1 and 2 on the original grid. The tests do not establish clinical sensitivity or false positives per CT. The command can refuse a volume whose estimated working set is too large. The app and the plug-in must both run natively on Apple silicon for inference.

For a separate research comparison, place each original LPS axial CT series
in its own folder as single-frame `*.dcm` files. Write the detector outputs
to the same folder. With NumPy, pydicom and the
[LUNA16 evaluation ZIP](https://luna16.grand-challenge.org/Evaluation/), run

```sh
python3 -B Tests/score_reference.py evaluationScript.zip case1 case2 --mask case297.u8 --mask case298.u8
```

The masks must match the exact series and increasing Z order. Raw outputs
carry no series identifier. The script reads both included and excluded
coordinates. Each six-connected class-2 component contributes one center.
This gives a single operating point per model. The script rejects duplicate
series and unranked cases with more than 100 marks.

### Whole-volume comparison

Use local research data only. Run the native detector first. For a 298 run, prepare a private JSON file describing that same case. The paths to the raw input and native output are relative to the JSON file. Use the two arrays printed on the detector's `Crop` line, in X/Y/Z order. The lower bound is inclusive and the upper bound is exclusive. For example, this describes a hypothetical full-field box for a small regular volume.

```json
{
    "input": "ct.f32",
    "labels": "native.u8",
    "dimensions": [128, 128, 80],
    "spacing": [1.0, 1.0, 1.5],
    "lower": [0, 0, 0],
    "upper": [128, 128, 80]
}
```

```sh
python3 -B Tests/crop_reference.py --tools "$TS_TOOLS" --source "$EXTRACTED" --volume "$CASE"
python3 -B Tests/reference.py "$ARCHIVE" "$work/volume" --volume "$CASE"
```

The first test independently runs the original 298 network with the nnU-Net CPU predictor and requires identical crop bounds. The second runs the original 913 with its own image preparation, padding, nnU-Net Gaussian and window positions. It compares the final three classes after restoration to the source dimensions. It reports both accumulation precisions, checking 99.9% overall agreement at matched precision. Check class-specific Dice and confusion counts as well, since overall agreement can obscure a missed small object. The CPU controls require several GB of memory. Run them serially.
