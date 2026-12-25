#!/usr/bin/env python3
"""Run the study document bridge and inspect the durable DICOM copies using pydicom."""
import json
import os
import plistlib
import shutil
import sqlite3
import struct
import subprocess
import sys
import tempfile
import zlib
from pathlib import Path

import numpy as np
import pydicom

import native_app

ROOT = Path(__file__).resolve().parents[1]


def build_plugin(folder):
    plugin = folder / "SyntheticDraft.isixplugin"
    executable = plugin / "Contents/MacOS/SyntheticDraft"
    executable.parent.mkdir(parents=True)
    template = ROOT / "Plugins/Pilots/JPEGToDICOM/Info.plist"
    info = plistlib.loads(template.read_bytes())
    info.update(CFBundleExecutable=executable.name, CFBundleIdentifier="org.isix.synthetic-draft",
                CFBundleName=executable.name, NSPrincipalClass="SyntheticDraft.Probe",
                IsiXPluginCapabilities=["database.read", "database.import"])
    (plugin / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
    subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-parse-as-library", "-emit-library",
                    "-module-name", "SyntheticDraft", "-target", "arm64-apple-macos15",
                    "-F", ROOT / "build/Build/Products/Debug", "-framework", "IsiXPluginKit",
                    ROOT / "tools/probe-study-document.swift", "-o", executable], check=True)
    subprocess.run(["codesign", "--force", "--sign", "-", plugin], check=True)
    return plugin


def pattern(path):
    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    pixels = np.arange(7 * 5 * 3, dtype=np.uint8).reshape(5, 7, 3)
    header = struct.pack(">IIBBBBB", 7, 5, 8, 2, 0, 0, 0)
    raster = b"".join(b"\0" + row.tobytes() for row in pixels)
    path.write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(raster)) + chunk(b"IEND", b""))
    return pixels


def run():
    out = Path(tempfile.mkdtemp(prefix="study-document-", dir=ROOT / "local-validation"))
    print(out, flush=True)
    fixture = out / "fixture"
    subprocess.run([sys.executable, ROOT / "tools/generate-hanging-mr-fixture.py", fixture], check=True)
    originals = sorted(fixture.glob("04-*.dcm"))
    known = {pydicom.dcmread(path).SOPInstanceUID: path.read_bytes() for path in originals}
    study = pydicom.dcmread(originals[0])
    pixels = pattern(out / "test.png")
    db = out / "database"
    with tempfile.TemporaryDirectory(dir=out) as scratch:
        folder = Path(scratch)
        plugin = build_plugin(folder)
        app = folder / "SyntheticDraft.app"
        subprocess.run(["cp", "-cR", native_app.DEVELOPMENT_APP, app], check=True)
        subprocess.run(["plutil", "-replace", "LSUIElement", "-bool", "YES", app / "Contents/Info.plist"], check=True)
        subprocess.run(["codesign", "--force", "--sign", "-", app], check=True)
        process = native_app.launch(db, out / "viewer.log",
            ["-httpWebServer", "NO", "-XMLRPCServer", "NO", "--LoadPlugin", str(plugin)],
            app=app, environment={"ISIX_DOCUMENT_PROBE": str(out), "ISIX_DOCUMENT_UID": str(study.StudyInstanceUID),
                                  "HOME": str(out), "CFFIXED_USER_HOME": str(out)})
        try:
            def wait(test):
                native_app.wait_for(lambda: test() or process.poll() is not None, 55)
                assert process.poll() is None, "process ended unexpectedly"

            wait(lambda: (native_app.database_folder(db) / "INCOMING.noindex").is_dir())
            store = native_app.database_folder(db)
            incoming = store / "INCOMING.noindex"
            for path in originals:
                temp = incoming / ("." + path.name)
                shutil.copyfile(path, temp)
                os.rename(temp, incoming / path.name)
            wait(lambda: native_app.image_count(db) == 2)
            (out / "start").touch()
            wait((out / "result").exists)
            result = (out / "result").read_text()
            assert result == "ok", result
            wait(lambda: (native_app.image_count(db) or 0) >= 4)
        finally:
            native_app.stop(process)
    capture, embedded, source = json.loads((out / "ids.json").read_text())
    documents = {}
    for path in (store / "DATABASE.noindex").rglob("*.dcm"):
        dcm = pydicom.dcmread(path)
        if dcm.SOPInstanceUID in known:
            assert path.read_bytes() == known.pop(dcm.SOPInstanceUID)
        elif dcm.SOPClassUID in [pydicom.uid.SecondaryCaptureImageStorage, pydicom.uid.EncapsulatedPDFStorage]:
            assert dcm.SOPInstanceUID in [capture, embedded] and dcm.SOPInstanceUID not in documents
            documents[dcm.SOPInstanceUID] = dcm
            assert dcm.file_meta.MediaStorageSOPInstanceUID == dcm.SOPInstanceUID
            assert dcm.file_meta.MediaStorageSOPClassUID == dcm.SOPClassUID
            assert dcm.StudyInstanceUID == study.StudyInstanceUID and dcm.SeriesInstanceUID != study.SeriesInstanceUID
            assert dcm.PatientID == study.PatientID and dcm.PatientName == study.PatientName
            assert "draft" in dcm.SeriesDescription.lower()
            for name in ["ImagePositionPatient", "ImageOrientationPatient", "PixelSpacing", "FrameOfReferenceUID", "SliceThickness"]:
                assert name not in dcm
            seq = dcm.SourceImageSequence if dcm.SOPInstanceUID == capture else dcm.SourceInstanceSequence
            assert seq[0].ReferencedSOPInstanceUID == source and seq[0].ReferencedSOPClassUID == study.SOPClassUID
    assert not known and len(documents) == 2
    assert documents[capture].SeriesInstanceUID != documents[embedded].SeriesInstanceUID
    assert np.array_equal(documents[capture].pixel_array, pixels)
    pdf = documents[embedded]
    assert pdf.EncapsulatedDocument[:pdf.EncapsulatedDocumentLength] == (out / "test.pdf").read_bytes()
    with sqlite3.connect(f'file:{store / "Database.sql"}?mode=ro', uri=True) as connection:
        assert connection.execute("SELECT COUNT(*) FROM ZSTUDY").fetchone()[0] == 1
        for item in documents.values():
            assert connection.execute("SELECT COUNT(*) FROM ZSERIES WHERE ZSERIESDICOMUID=?", (item.SeriesInstanceUID,)).fetchone()[0] == 1
    print("PASS: PNG, PDF, read-only, stale target, failed write and idempotent retry, original bytes, durable database records")


if __name__ == "__main__":
    run()
