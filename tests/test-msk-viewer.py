#!/usr/bin/env python3
"""Exercise the viewer's live MSK construction against in-memory ROI lists."""
import argparse
from pathlib import Path
import shutil
import subprocess
import tempfile
from unittest.mock import patch

import isix_modules


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--arch", choices=["arm64", "x86_64"], help="Override the native architecture.")
    arch = cli.parse_args().arch
    target = ["-target", arch + "-apple-macos15.0"] if arch else []
    if not shutil.which("xcrun"):
        print("SKIP: xcrun is not available")
        return 2
    app = isix_modules.ROOT / "Horos/Sources"
    probe = Path(__file__).parent / "fixtures/msk-viewer/ConstructionCheck.swift"
    # Exercise the same list and pixel-centre adapters as the interactive tool.
    state = (app / "ViewerController+ROIState.swift").read_text()
    start = state.index("@MainActor struct ViewerROISlices {")
    slices = state[start:state.index("\n}", start) + 2]
    points = (app / "ViewerPointsBetween.swift").read_text()
    start = points.index("    static func patientPoint(of ")
    point = points[start:points.index("\n    }", start) + 6]
    sources = isix_modules.module_sources

    def focused(name):
        files = sources(name)
        if name == "IsiXImaging":
            return [p for p in files if p.stem == "RadiographSpacing"]
        if name == "IsiXROI":
            return [p for p in files if p.stem.startswith("MSK") or p.stem == "ROIPointsBetween"]
        return files

    with tempfile.TemporaryDirectory(prefix="msk-viewer-") as tmp:
        work = Path(tmp)
        driver = work / probe.name
        driver.write_text(probe.read_text() + "\n" + slices + "\n@MainActor enum ViewerPointsBetween {\n" + point + "\n}\n")
        with patch.object(isix_modules, "module_sources", focused):
            flags = [flag for name in ("IsiXROI", "IsiXImaging")
                     for flag in isix_modules.module_flags(name, work / "modules", extra=target)]
        command = ["xcrun", "swiftc", "-swift-version", "6", "-default-isolation", "MainActor",
                   *target, *flags, app / "ViewerMSKConstruction.swift", driver, "-o", work / "check"]
        subprocess.run(command, check=True)
        if arch:
            subprocess.run(["lipo", "-verify_arch", arch, work / "check"], check=True)
        subprocess.run([work / "check"], check=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
