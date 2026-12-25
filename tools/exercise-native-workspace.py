#!/usr/bin/env python3
"""Reopen a saved MR frame after an earlier instance arrives in a private development database."""
import argparse
import importlib.util
import json
import os
from pathlib import Path
import plistlib
import shutil
import socket
import subprocess
import sys
import tempfile
import time

import pydicom
import native_app

ROOT = Path(__file__).resolve().parents[1]


def module(name):
    spec = importlib.util.spec_from_file_location("driver", ROOT / "tools" / f"{name}.py")
    result = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(result)
    return result


def deliver(path, incoming):
    staged = incoming / f".{path.name}.part"
    shutil.copyfile(path, staged)
    os.rename(staged, incoming / path.name)


def prepare_probe(original, app, out):
    """Use the development identity on a disposable copy, including for Intel builds."""
    subprocess.run(["cp", "-cR", str(original.resolve()), str(app)], check=True)
    info = app / "Contents/Info.plist"
    metadata = plistlib.loads(info.read_bytes())
    direct = "thalesmms.isis.workstation"
    development = direct + ".local-development"
    if metadata["CFBundleIdentifier"] == direct:
        metadata["CFBundleIdentifier"] = development
        metadata["CFBundleName"] += " Development"
        info.write_bytes(plistlib.dumps(metadata))
        for path in (app / "Contents/PlugIns").glob("*/Contents/Info.plist"):
            extension = plistlib.loads(path.read_bytes())
            if extension["CFBundleIdentifier"].startswith(direct + "."):
                extension["CFBundleIdentifier"] = development + extension["CFBundleIdentifier"][len(direct):]
                path.write_bytes(plistlib.dumps(extension))
        subprocess.run(["/usr/bin/codesign", "--force", "--deep", "--sign", "-", str(app)],
                       check=True, capture_output=True)
    if metadata["CFBundleIdentifier"] != development:
        raise RuntimeError("the app must use the isolated development identity")
    return module("exercise-native-mpr-scroll-burst").prepare(app, out, "probe-workspace")


def suv_fixture(source):
    import numpy as np
    from pydicom.uid import PositronEmissionTomographyImageStorage

    generator = module("measure-native-sr-surfaces")
    generator.SIZE, generator.SLICES = 96, 16
    series = generator.generate(source)
    for n, path in enumerate(sorted(source.glob("fusion-*.dcm"))):
        ds = pydicom.dcmread(path)
        ds.Modality = "PT"
        ds.SOPClassUID = ds.file_meta.MediaStorageSOPClassUID = PositronEmissionTomographyImageStorage
        ds.PatientWeight = 70
        ds.Units, ds.DecayCorrection = "BQML", "START"
        ds.SeriesDate, ds.SeriesTime = "20260917", "114500"
        ds.AcquisitionDate, ds.AcquisitionTime = "20260917", "120000.5"
        ds.TimezoneOffsetFromUTC = "+0300"
        item = pydicom.Dataset()
        item.RadionuclideHalfLife, item.RadionuclideTotalDose = 6586.2, 370000000
        item.RadiopharmaceuticalStartDateTime = "20260917083000.5+0000"
        item.RadiopharmaceuticalStartTime = "111500"
        ds.RadiopharmaceuticalInformationSequence = [item]
        ds.RescaleSlope, ds.RescaleIntercept = (2 if n % 2 else 4), -100
        pixels = np.full((96, 96), 5000 // int(ds.RescaleSlope), dtype="<u2")
        pixels[0, 0] = 0
        ds.PixelData = pixels.tobytes()
        ds.save_as(path, enforce_file_format=True)
    return dict(suv=True, series=str(series["fusion"]), ct=str(series["main"]))


def check_suv(report):
    import math
    if "exception" in report or "timeout" in report:
        raise RuntimeError(report)
    expected = 4900 * 70000 / 370000000 * 2 ** (1800 / 6586.2)
    for key in ("cursor", "first", "second", "styled", "roi", "blended", "fusionROI", "reconverted"):
        assert math.isclose(report[key], expected, rel_tol=1e-5, abs_tol=1e-6), (key, report)
    assert report["raw"] == report["restored"] == 4900
    assert report["negative"] < 0 and report["count"] == 16
    assert report["sheetVisible"] and "SUVbw" in report["reference"] and "Edited" in report["editedReference"]
    assert report["cancelledWeight"] == 70 and report["cancelledDose"] == 370000000
    assert report["editedWeight"] == 80 and report["editedDose"] == 185000000
    assert math.isclose(report["editedValue"], 4900 * 80000 / 185000000 * 2 ** (1800 / 6586.2),
                        rel_tol=1e-5, abs_tol=1e-6)
    assert report["reappliedWeight"] == report["editedWeight"]
    assert report["reappliedDose"] == report["editedDose"]
    assert math.isclose(report["reappliedValue"], report["editedValue"], rel_tol=1e-5, abs_tol=1e-6)
    assert report["weightOnlyDose"] == report["editedDose"]
    assert math.isclose(report["weightOnlyValue"], 4900 * 75000 / 185000000 * 2 ** (1800 / 6586.2),
                        rel_tol=1e-5, abs_tol=1e-6)
    print(f"PASS SUVbw expected {expected:.8g}, scalar, ROI, fusion, windowing and repeated conversion")


def loopback(args, out, root, source):
    """Exercise the existing retrieve-and-view action with no nonlocal node."""
    with socket.socket() as address:
        address.bind(("127.0.0.1", 0))
        port = address.getsockname()[1]
    log = out / "peer.log"
    server = [sys.executable, str(ROOT / "tools/serve-cget-fixture.py"), str(out),
              "--regular-ct", "--first-size", "96", "--instances", "32", "--port", str(port),
              "--stall-after", "16", "--resume-flag", str(out / "continue"), "--export", str(source)]
    with log.open("wb") as output:
        peer = subprocess.Popen(server, stdout=output, stderr=subprocess.STDOUT)
    try:
        native_app.wait_for(lambda: "listening on" in log.read_text() or peer.poll() is not None,
                            15, description="loopback peer to start")
        if peer.poll() is not None:
            raise RuntimeError(log.read_text())
        expected = {}
        for path in sorted(source.glob("*.dcm")):
            ds = pydicom.dcmread(path)
            expected[str(ds.SOPInstanceUID)] = int(ds.InstanceNumber)
        manifest = dict(peer=True, study=str(ds.StudyInstanceUID), series=str(ds.SeriesInstanceUID), port=port)
        (out / "fixture.plist").write_bytes(plistlib.dumps(manifest))
        with tempfile.TemporaryDirectory(dir=out) as temp:
            app = Path(temp) / "Workspace.app"
            probe = prepare_probe(args.app, app, out)
            node = '({AETitle=CGETFIX;Address="127.0.0.1";Port=' + str(port) + ';Description="Test peer";' \
                   'Activated=1;QR=1;Send=0;retrieveMode=1;TransferSyntax=0;})'
            process = native_app.launch(root, out / "viewer.log",
                ["-ApplePersistenceIgnoreState", "YES", "-AppleLanguages", "(en)", "-LISTENERCHECKINTERVAL", "2",
                 "-HorosProgressiveRetrieveViewing", "YES", "-SERVERS", node,
                 "-DICOMWEB_SERVERS", "()", "-syncDICOMNodes", "NO", "-searchForComparativeStudiesOnDICOMNodes", "NO",
                 "-automaticWorkspaceSave", "NO", "-automaticWorkspaceLoad", "NO", "-COPYSETTINGS", "NO",
                 "-WebServerIsActive", "NO", "-httpXMLRPCServer", "NO"],
                app=app, environment={"DYLD_INSERT_LIBRARIES": str(probe), "ISIX_SYNTHETIC_WORKSPACE": str(out)})
            try:
                result = out / "results.json"
                native_app.wait_for(lambda: result.exists() or process.poll() is not None,
                                    60, description="C-GET through the query window")
                report = json.loads(result.read_text())
                print(json.dumps(report, indent=2))
                assert "exception" not in report and "timeout" not in report
                assert report["partial"]["count"] == 16 and report["full"]["count"] == 32
                for name in ("partial", "full"):
                    item = report[name]
                    assert expected[item["sop"]] == item["pixel"] and item["frame"] == 0
                assert report["partial"]["sop"] == report["full"]["sop"]
                assert report["pixels"] == expected
                assert all("receiving" in state for state in report["receiving"])
                assert all("changed" in state for state in report["old"])
                assert all("confirmed" in state for state in report["fresh"])
                print("PASS C-GET partial/reopen, frame identity, MPR and VR")
            finally:
                native_app.stop(process)
    finally:
        peer.terminate()
        peer.wait(timeout=10)


def progressive(args, out, root, source):
    driver = module("exercise-native-mpr-scroll-burst")
    series = driver.phantom(source, 256, 64)
    paths = sorted(source.glob("main-*.dcm"))
    expected = {}
    for n, path in enumerate(paths):
        ds = pydicom.dcmread(path)
        pixels = ds.pixel_array.copy()
        pixels[0, 0] = 1024 + n
        ds.PixelData = pixels.tobytes()
        ds.save_as(path, enforce_file_format=True)
        expected[str(ds.SOPInstanceUID)] = n
    batches = [paths[16:32], paths[32:48], paths[15::-1], paths[48:64]]
    manifest = {"series": str(series), "study": str(ds.StudyInstanceUID), "progressive": True}
    (out / "fixture.plist").write_bytes(plistlib.dumps(manifest))
    with tempfile.TemporaryDirectory(dir=out) as temp:
        app = Path(temp) / "Workspace.app"
        probe = prepare_probe(args.app, app, out)
        process = native_app.launch(root, out / "viewer.log",
            ["-ApplePersistenceIgnoreState", "YES", "-AppleLanguages", "(en)", "-LISTENERCHECKINTERVAL", "2", "-automaticWorkspaceSave", "NO",
             "-automaticWorkspaceLoad", "NO", "-COPYSETTINGS", "NO", "-WebServerIsActive", "NO", "-httpXMLRPCServer", "NO"],
            app=app, environment={"DYLD_INSERT_LIBRARIES": str(probe), "ISIX_SYNTHETIC_WORKSPACE": str(out)})
        try:
            result = out / "results.json"

            def wait_for(path):
                native_app.wait_for(lambda: path.exists() or result.exists() or process.poll() is not None,
                                    90, description=f"the viewer to produce {path.name}")
                if not path.exists():
                    raise RuntimeError(result.read_text() if result.exists() else f"viewer exited {process.returncode}")

            incoming = native_app.database_folder(root) / "INCOMING.noindex"
            wait_for(incoming)
            for i, batch in enumerate(batches):
                wait_for(out / f"need-{i}")
                start = time.monotonic()
                for path in batch:
                    deliver(path, incoming)
                print(f"batch={i} copy_ms={(time.monotonic()-start)*1000:.2f}", flush=True)
                (out / f"ready-{i}").write_text(str(time.time()))
            wait_for(result)
            report = json.loads(result.read_text())
            print(json.dumps({k: v for k, v in report.items() if k != "pixels"}, indent=2))
            if "timeout" in report or "exception" in report:
                raise RuntimeError("incomplete progressive run")
            for i, row in enumerate(report["batches"]):
                assert row["count"] == (i+1)*16 and row["frame"] == 0, row
                assert row["sop"] == report["batches"][0]["sop"] and expected[row["sop"]] == row["pixel"], row
            assert report["pixels"] == expected
            assert report["blockMPR"] and report["blockVR"]
            for state, message in [("receiving", "receiving"), ("interrupted", "interrupted"),
                                   ("unverified", "unverified"), ("complete", "confirmed"), ("stale", "changed")]:
                assert all(message in value for value in report[state]), report[state]
            print("PASS progressive markers, identity, reconstruction status and export guards")
        finally:
            native_app.stop(process)


def check(report, manifest, baseline):
    if "exception" in report or "timeout" in report:
        raise RuntimeError(report)
    for key in ("before", "menu", "gallery"):
        data = report[key]
        if data["count"] != (2 if key == "before" else 3):
            raise RuntimeError(f"unexpected series length for {key}: {data}")
        if "movie" in manifest and (data["phases"], data["phase"]) != (2, 1):
            raise RuntimeError(f"wrong movie phase for {key}: {data}")
        match = (data["sop"], data["frame"], data["pixel"]) == (manifest["sop"], 0, 82)
        if match != (not baseline or key == "before"):
            raise RuntimeError(f"unexpected frame for {key}: {data}")
        if not data["x"] or data["y"] or abs(data["zoom"] - 1.75) > 1e-4:
            raise RuntimeError(f"presentation changed for {key}: {data}")
    if report["reference"] == baseline or not report["unchanged"]:
        raise RuntimeError("unexpected reference encoding or automatic snapshot mutation")
    if "named" in manifest and report.get("galleryLabel") != manifest["named"]:
        raise RuntimeError("the gallery did not select the named snapshot")
    if [cell["series"] for cell in report["cells"]] != manifest["order"]:
        raise RuntimeError("incorrect series in protocol cells")
    if "metadata" in manifest:
        if "movie" in manifest and not (report.get("changedSelection") and report.get("discardedLatePreview")):
            raise RuntimeError("obsolete preview was published")
        if "movie" in manifest and manifest["metadata"]["Comparative"] and not report.get("anotherStudy"):
            raise RuntimeError("the previous study was not selected during the preview")
        if not report.get("previewIsReadOnly") or not report["editor"].startswith("MR,CURRENT,AXIAL,DERIVED,ADC"):
            raise RuntimeError("editor or preview side effects")
        lines = report["preview"].splitlines()
        for n, uid in enumerate(manifest["metadataOrder"], 1):
            pos = next(i for i, line in enumerate(lines) if uid in line)
            if not pos or f"Cell {n}" not in lines[pos-1]:
                raise RuntimeError(f"preview cell {n} missing {uid}")
        if [cell["series"] for cell in report["metadata"]] != manifest["metadataOrder"]:
            raise RuntimeError("metadata opening disagrees with preview")
    print("PASS", "reproduced the legacy shift" if baseline else "same SOP, frame and marker after insertion",
          "with both entry points and the six expected protocol cells")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, default=native_app.DEVELOPMENT_APP)
    parser.add_argument("--baseline", action="store_true", help="expect an older development build to use the ordinal")
    parser.add_argument("--legacy-protocol-only", action="store_true")
    parser.add_argument("--named", action="store_true", help="select a named DICOM SR layout in the gallery")
    parser.add_argument("--movie", action="store_true", help="save the second phase and reverse file arrival")
    parser.add_argument("--prior", action="store_true", help="reserve one cell for a single local prior study")
    parser.add_argument("--progressive", action="store_true",
                        help="measure a four-batch CT import and simulate transfer status on MPR and VR")
    parser.add_argument("--suv", action="store_true", help="measure the same synthetic PET signal alone and in CT fusion")
    parser.add_argument("--peer", action="store_true", help="retrieve one CT with C-GET on a private loopback port")
    args = parser.parse_args()
    work = ROOT / "local-validation"
    work.mkdir(exist_ok=True)
    out = Path(tempfile.mkdtemp(prefix="workspace-native-", dir=work))
    print(out, flush=True)
    root = out / "database"
    source = out / "fixture"
    if args.progressive:
        return progressive(args, out, root, source)
    if args.peer:
        return loopback(args, out, root, source)
    generator = module("generate-hanging-mr-fixture")
    if not args.suv:
        generator.generate(source)
    manifest = dict(series=generator.uid("series-4"), sop=generator.uid("image-4-2"),
                    order=[generator.uid(f"series-{number}") for number in (4, 6, 2, 7, 3, 5)],
                    protocol={"WindowsTiling": 9, "SeriesOrder": "AX T1,AX T2,AX FLAIR,DWI,ADC,SAG T1",
                              "ImageTiling": 0, "Comparative": False})
    arguments = ["-ConvertPETtoSUVautomatically", "NO", "-AppleLanguages", "(en)", "-LISTENERCHECKINTERVAL", "2"] if args.suv else []
    if args.suv:
        manifest = suv_fixture(source)
    elif not args.baseline and not args.legacy_protocol_only:
        for path in source.glob("03-*.dcm"):
            adc = pydicom.dcmread(path)
            adc.ImageType = ["DERIVED", "PRIMARY", "ADC"]
            adc.save_as(path, enforce_file_format=True)
        original = dict(modality="MR", role="CURRENT", plane="AXIAL", imageType="ORIGINAL")
        rules = [dict(original, imageType="DERIVED", sequence="ADC")] + [original] * 5
        manifest["metadata"] = dict(manifest["protocol"], SeriesMetadataRules=rules,
                                    **{"Study Description": "Hanging MR Acceptance"})
        manifest["metadataOrder"] = [generator.uid("series-3")] + sorted(
            generator.uid(f"series-{n}") for n in (1, 2, 4, 5, 6, 7))[:5]
        if args.prior:
            for image in (1, 2):
                prior = pydicom.dcmread(source / f"04-{image:02d}.dcm")
                prior.SOPInstanceUID = prior.file_meta.MediaStorageSOPInstanceUID = generator.uid(f"prior-image-{image}")
                prior.SeriesInstanceUID = generator.uid("prior-series")
                prior.StudyInstanceUID, prior.FrameOfReferenceUID = generator.uid("prior"), generator.uid("prior-frame")
                prior.StudyID = "PRIOR"
                prior.StudyDate = prior.SeriesDate = prior.AcquisitionDate = prior.ContentDate = "20260801"
                prior.save_as(source / f"prior-{image}.dcm", enforce_file_format=True)
            manifest["metadata"].update(Comparative=True, NumberOfComparativeToDisplay=1, NumberOfSeriesPerComparative=1)
            manifest["metadataOrder"][-1] = generator.uid("prior-series")
        serialized = ",".join("{" + "".join(f"{k}={v};" for k, v in rule.items()) + "}" for rule in rules)
        comparative = 'Comparative=1;NumberOfComparativeToDisplay=1;NumberOfSeriesPerComparative=1;' if args.prior else 'Comparative=0;'
        arguments = ["-AppleLanguages", "(en)", "-searchForComparativeStudiesOnDICOMNodes", "NO",
                     "-SERVERS", "()", "-DICOMWEB_SERVERS", "()", "-syncDICOMNodes", "NO", "-HANGINGPROTOCOLS",
                     '{MR=({"Study Description"="Hanging MR Acceptance";WindowsTiling=9;'
                     'SeriesOrder="AX T1,AX T2,AX FLAIR,DWI,ADC,SAG T1";ImageTiling=0;' + comparative +
                     'SeriesMetadataRules=(' + serialized + ');});}']
    if args.named:
        manifest["named"] = "Synthetic layout"
    if args.named or args.movie:
        arguments += ["-LISTENERCHECKINTERVAL", "2"]
    if args.movie:
        manifest["movie"] = generator.uid("series-6")
    (out / "fixture.plist").write_bytes(plistlib.dumps(manifest))
    if not args.suv:
        before = pydicom.dcmread(source / "04-01.dcm")
        before.SOPInstanceUID = before.file_meta.MediaStorageSOPInstanceUID = generator.uid("image-4-0")
        before.InstanceNumber = 0
        before.ImagePositionPatient = [0, 0, -1]
        before.PixelData = (80).to_bytes(2, "little") * 1024
        earlier = out / "earlier.dcm"
        before.save_as(earlier, enforce_file_format=True)
        if args.movie:
            before.SOPInstanceUID = before.file_meta.MediaStorageSOPInstanceUID = generator.uid("image-6-0")
            before.SeriesInstanceUID = generator.uid("series-6")
            before.SeriesNumber = 6
            before.SeriesDescription = "AX T2"
            before.PixelData = (120).to_bytes(2, "little") * 1024
            before.save_as(out / "phase.dcm", enforce_file_format=True)
    with tempfile.TemporaryDirectory(dir=out) as temp:
        app = Path(temp) / "Workspace.app"
        probe = prepare_probe(args.app, app, out)
        process = native_app.launch(root, out / "viewer.log",
            ["-ApplePersistenceIgnoreState", "YES", "-automaticWorkspaceSave", "NO", "-automaticWorkspaceLoad", "YES",
             "-HIDEPATIENTNAME", "NO", "-COPYSETTINGS", "NO", "-WebServerIsActive", "NO", "-httpXMLRPCServer", "NO", *arguments],
            app=app, environment={"DYLD_INSERT_LIBRARIES": str(probe), "ISIX_SYNTHETIC_WORKSPACE": str(out)})
        try:
            result = out / "results.json"

            def wait_for(path):
                native_app.wait_for(lambda: path.exists() or result.exists() or process.poll() is not None,
                                    150, description=f"the development viewer to produce {path.name}")
                if not path.exists():
                    raise RuntimeError(result.read_text() if result.exists() else f"viewer exited {process.returncode}")

            incoming = native_app.database_folder(root) / "INCOMING.noindex"
            wait_for(incoming)
            for path in sorted(source.glob("*.dcm"), reverse=args.movie):
                deliver(path, incoming)
            if not args.suv:
                wait_for(out / "saved")
                deliver(earlier, incoming)
                if args.movie:
                    deliver(out / "phase.dcm", incoming)
            wait_for(result)
            report = json.loads(result.read_text())
            print(json.dumps(report, indent=2))
            if args.suv:
                check_suv(report)
            else:
                check(report, manifest, args.baseline)
        finally:
            native_app.stop(process)


if __name__ == "__main__":
    main()
