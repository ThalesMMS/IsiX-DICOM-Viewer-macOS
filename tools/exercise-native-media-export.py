#!/usr/bin/env python3
"""Check the installed media commands with a two-instance synthetic study."""
import argparse
import importlib.util
import json
from http.server import BaseHTTPRequestHandler
import os
import plistlib
import shutil
import subprocess
import tempfile
import threading
import uuid
from pathlib import Path

import numpy as np
import pydicom
from local_http import ThreadingLocalHTTPServer  # binds without the DNS
import native_app

ROOT = Path(__file__).resolve().parents[1]


def load(name):
    spec = importlib.util.spec_from_file_location("driver", ROOT / "tools" / f"{name}.py")
    result = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(result)
    return result


def run():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, default=native_app.DEVELOPMENT_APP)
    parser.add_argument("--baseline", action="store_true")
    args = parser.parse_args()
    work = ROOT / "local-validation"
    work.mkdir(exist_ok=True)
    out = Path(tempfile.mkdtemp(prefix="selection-export-", dir=work))
    print(out, flush=True)
    db, fixture = out / "database", out / "fixture"
    html, crop, jpeg = out / "html", out / "crop", out / "jpeg"
    for directory in [html, crop, jpeg]:
        directory.mkdir()
    owner = subprocess.Popen(["true"])
    owner.wait()
    # Foundation resolves the per-user directory independently of TMPDIR.
    abandoned = Path(native_app.user_temporary_directory()) / f"isix-cleartext-isix-p{owner.pid}-{uuid.uuid4()}"
    abandoned.mkdir(mode=0o700)
    (abandoned / "scratch").write_text("synthetic")
    load("generate-hanging-mr-fixture").generate(fixture)
    cases = {}
    for source in sorted(fixture.glob("04-*.dcm")):
        data = pydicom.dcmread(source)
        data.SeriesDescription = """Image <1> & "Test" """
        data.PixelData = (np.arange(1024, dtype="<u2") + int(data.InstanceNumber)).tobytes()
        data.save_as(source, enforce_file_format=True)
        cases[str(data.SOPInstanceUID)] = data
    prior = crop / "cropped-0000.dcm"
    prior.write_bytes(b"prior")
    (jpeg / "unrelated").write_text("preserve")
    (out / "input.txt").write_text("Synthetic UTF-8 report 314")
    trigger, log = out / "go", out / "results.jsonl"

    class Report(BaseHTTPRequestHandler):
        def do_GET(self):
            if self.path != "/report.pdf":
                return self.send_error(404)
            self.send_response(200)
            self.send_header("Content-type", "application/pdf")
            self.end_headers()
            self.wfile.write((out / "input.pdf").read_bytes())

    with tempfile.TemporaryDirectory(dir=out) as tmp, ThreadingLocalHTTPServer(("127.0.0.1", 0), Report) as server:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        app = Path(tmp) / "Selection.app"
        subprocess.run(["cp", "-cR", args.app.resolve(), app], check=True)
        info = app / "Contents/Info.plist"
        content = plistlib.loads(info.read_bytes())
        content["LSUIElement"] = True
        info.write_bytes(plistlib.dumps(content))
        probe = load("exercise-native-mpr-scroll-burst").prepare(app, out, "probe-html-export")
        process = native_app.launch(db, out / "viewer.log",
            ["-ApplePersistenceIgnoreState", "YES", "-AppleLanguages", "(en)", "-automaticWorkspaceSave", "NO",
             "-automaticWorkspaceLoad", "NO", "-HIDEPATIENTNAME", "NO", "-COPYSETTINGS", "NO",
             "-generateDICOMPDFWhenValidated", "YES", "-copyReportsToCD", "YES", "-BurnHtml", "NO",
             "-BurnWeasis", "NO", "-BurnSupplementaryFolder", "NO", "-anonymizedBeforeBurning", "NO",
             "-Compression Mode for Burning", "0", "-burnDestination", "2", "-EncryptCD", "NO",
             "-WebServerIsActive", "NO", "-httpXMLRPCServer", "NO"],
            app=app, environment={"DYLD_INSERT_LIBRARIES": str(probe), "ISIX_SYNTHETIC_MEDIA": str(out),
                "HOROS_HTML_EXPORT_TRIGGER": str(trigger), "HOROS_HTML_EXPORT_OUT": str(html),
                "HOROS_HTML_EXPORT_LOG": str(log),
                "ISIX_SYNTHETIC_REPORT": f"http://127.0.0.1:{server.server_port}/report.pdf"})
        try:
            def wait(ready):
                native_app.wait_for(lambda: ready() or process.poll() is not None, 120, description="media export")
                if process.poll() is not None:
                    raise RuntimeError(f"viewer exited with status {process.returncode}")

            wait(lambda: native_app.database_folder(db).is_dir())
            incoming = native_app.database_folder(db) / "INCOMING.noindex"
            wait(incoming.exists)
            for source in sorted(fixture.glob("04-*.dcm")):
                staged = incoming / ("." + source.name)
                shutil.copyfile(source, staged)
                os.rename(staged, incoming / source.name)
            wait(lambda: native_app.image_count(db) == 2)
            trigger.touch()
            wait(lambda: log.exists() and log.read_text().count("\n") >= 2)
        finally:
            native_app.stop(process)
            server.shutdown()
            recovered = not abandoned.exists()
            if not recovered:
                (abandoned / "scratch").unlink(missing_ok=True)
                abandoned.rmdir()

    result = {k: v for line in log.read_text().splitlines() for k, v in json.loads(line).items()}
    print(json.dumps(result, indent=2))
    assert result["export"]["images"] == 2 and "exception" not in result["export"]
    selection = result["selection"]
    assert selection["aborted"]
    if args.baseline:
        assert "summary" not in selection
        assert pydicom.dcmread(prior).Rows == 3
        print("BASELINE: one published file, no partial cancellation summary")
        return
    assert selection["revealed"] and "1 of 2" in selection["summary"] and str(crop) in selection["summary"]
    assert recovered
    assert prior.read_bytes() == b"prior"
    assert len(list(crop.glob("*.dcm"))) == 2
    output = pydicom.dcmread(crop / "cropped-0001.dcm")
    src = cases[output.SourceImageSequence[0].ReferencedSOPInstanceUID]
    assert np.array_equal(output.pixel_array, src.pixel_array[1:4, 2:6])
    assert np.allclose(output.ImagePositionPatient, [2, 1, src.ImagePositionPatient[2]])
    assert (jpeg / "unrelated").read_text() == "preserve" and len(list(jpeg.rglob("*.jpg"))) == 2
    video, = html.rglob("*.mp4")
    assert video.read_bytes()[8:12] != b"qt  "
    assert any("Image &lt;1&gt; &amp;" in p.read_text() for p in html.rglob("*.html"))
    assert (out / "input.pdf").read_bytes() == (out / "pdf.pdf").read_bytes()
    for kind in ("txt", "pdf"):
        report = pydicom.dcmread(out / f"{kind}.dcm")
        assert report.EncapsulatedDocument[:5] == b"%PDF-"
        assert report.StudyInstanceUID == src.StudyInstanceUID
    archive = native_app.database_folder(db) / "DATABASE.noindex"
    archived = [pydicom.dcmread(p, stop_before_pixels=True) for p in archive.rglob("*.dcm")]
    assert sum(str(item.SOPClassUID) == "1.2.840.10008.5.1.4.1.1.104.1" for item in archived) == 2
    assert selection["burnReport"] and selection["diskImage"]
    subprocess.run(["hdiutil", "verify", "-quiet", out / "selection.dmg"], check=True)
    print("PASS: app crop, collision, reveal, JPEG, MP4, HTML, TXT/PDF to DICOM, archive, stale workspace, web report in DMG")


if __name__ == "__main__":
    run()
