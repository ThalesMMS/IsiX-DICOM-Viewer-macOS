# Plugin loading checks

Run from the repository root on macOS. These focused checks use synthetic
clients and require no installed plugins.

```sh
python3 tests/test-cpr-plugin-fields.py
python3 tests/test-legacy-vtk-bindings.py
bash tools/plugin-load-check/subclass-check.sh
```

## Commands in the viewer

Close the viewer first. The client build uses the Release VTK headers and
IsiXPluginKit build products for the selected architecture. Set `VIEWER_APP`
to a signed arm64 development app, either Debug or Release.

```sh
mkdir -p local-validation
work=$(mktemp -d "$PWD/local-validation/plugin-check.XXXXXXXX")
xcrun swiftc -O tools/plugin-load-check/Launch.swift -o "$work/launch"
python3 tools/generate-plugin-load-fixtures.py --deferred "$work/fixtures"
ditto "${VIEWER_APP:?Set VIEWER_APP to the development app}" "$work/Viewer.app"
python3 tools/plugin-load-check/clients.py "$work" "$work/fixtures"
"$work/launch" --clients "$work"
```

For the standalone Intel package, use the same launcher and fixtures.
The launcher reads the app under `build/Release/x86_64`.

```sh
python3 tools/plugin-load-check/clients.py --intel "$work/intel" "$work/fixtures"
"$work/launch" --clients --intel "$work/intel"
```

Each launch creates a separate home and database under `launch-*`. A passing
run rejects the missing required symbol, executes the optional and dependent
filters, checks a VTK matrix operation in the host, runs the version 1 menu
command and exits normally. Inspect `log`, `refusal` and the `*.executed`
markers in that session. Omit `--clients` for a launch measurement without
the synthetic plugins.
