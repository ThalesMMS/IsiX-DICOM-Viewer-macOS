#!/usr/bin/env python3
"""Compare the production scalar PET conversion to synthetic DICOM samples,
one image at a time and a series of several beds with one decay reference.

Requires pydicom 3.0 and NumPy. Pass --baseline only with the previous
implementation to reproduce the uncorrected-dose acceptance.
"""
import argparse
from datetime import datetime, timedelta
import math
from pathlib import Path
import statistics
import subprocess
import tempfile

import numpy as np
from pydicom import Dataset, FileMetaDataset, dcmread
from pydicom.uid import ExplicitVRLittleEndian, PositronEmissionTomographyImageStorage

import isix_modules

MODULE = Path(__file__).resolve().parents[1] / "Modules/IsiXImaging/Sources/BufferOperations"


def fixture(path, decay, slope, weight, dose):
    ds = Dataset()
    ds.file_meta = FileMetaDataset()
    ds.file_meta.TransferSyntaxUID = ExplicitVRLittleEndian
    ds.SOPClassUID = PositronEmissionTomographyImageStorage
    ds.SOPInstanceUID = f"1.2.826.0.1.3680043.10.999.573.{path.stem}"
    ds.Modality = "PT"
    ds.Rows, ds.Columns, ds.SamplesPerPixel = 2, 3, 1
    ds.PhotometricInterpretation = "MONOCHROME2"
    ds.BitsAllocated, ds.BitsStored, ds.HighBit, ds.PixelRepresentation = 16, 16, 15, 1
    ds.PatientWeight, ds.Units, ds.DecayCorrection = weight, "BQML", decay
    ds.RescaleSlope, ds.RescaleIntercept = slope, -100
    ds.AcquisitionDate, ds.AcquisitionTime = "20261222", "011500.5"
    ds.TimezoneOffsetFromUTC = "+0300"
    injection = Dataset()
    injection.RadionuclideHalfLife = 6586.2
    injection.RadionuclideTotalDose = dose
    injection.RadiopharmaceuticalStartDateTime = "20261221214500.5+0000"
    ds.RadiopharmaceuticalInformationSequence = [injection]
    ds.PixelData = np.array([-17, 0, 50, 100, 472, 30000], dtype="<i2").tobytes()
    ds.save_as(path, enforce_file_format=True)
    return dcmread(path)


def check(root, baseline):
    source = root / "main.swift"
    binary = root / "convert"
    source.write_text(r"""
import Foundation

let start = Date(timeIntervalSince1970: 0)
while let line = readLine() {
    let args = line.split(separator: " ")
    let decay = String(args[0]), weight = Float(args[1])!, dose = Float(args[2])!, half = Float(args[3])!
    let corrected = SUVComputation.correctedDose(decayCorrection: decay, dose: dose, halflife: half,
        injection: start, acquisition: start.addingTimeInterval(Double(args[4])!))
    let available = SUVComputation.availability(units: "BQML", decayCorrection: decay, philipsFactor: 0,
        decayFactor: 1, halflife: half, hasInjectionAndAcquisition: true, dose: dose, isRGB: false)
    guard PETSUVConversion.canConvert(isRGB: false, units: "BQML", philipsFactor: 0,
        radionuclideTotalDoseCorrected: corrected.dose, patientsWeight: weight, hasSUV: available.hasSUV)
        else { print("refused"); continue }
    let factor = PETSUVConversion.factor(units: "BQML", philipsFactor: 0, patientsWeight: weight,
        radionuclideTotalDoseCorrected: corrected.dose, decayFactor: corrected.decayFactor ?? 1)
    var values = args.dropFirst(5).map { Float($0)! }
    let count = values.count
    PETSUVConversion.scale(&values, count: count, by: Float(factor))
    print(values.map { String($0) }.joined(separator: " "))
}
""")
    subprocess.run(["xcrun", "swiftc", MODULE / "SUVComputation.swift",
                    MODULE / "PETSUVConversion.swift", source, "-o", binary], check=True)
    cases = [fixture(root / f"{n}.dcm", correction, slope, kg, bq)
             for n, (correction, slope, kg, bq) in enumerate(
                 [(mode, slope, kg, bq) for mode in ("START", "ADMIN", "NONE")
                  for slope, kg, bq in ((2, 70, 370000000), (0.75, 53.25, 209000000))])]
    inputs, expected = [], []
    for ds in cases:
        item = ds.RadiopharmaceuticalInformationSequence[0]
        # This fixture's timestamps are 30 minutes apart across the UTC boundary.
        elapsed = 1800
        half = float(item.RadionuclideHalfLife)
        bq, kg = float(item.RadionuclideTotalDose), float(ds.PatientWeight)
        values = ds.pixel_array.astype(float).ravel() * float(ds.RescaleSlope) + float(ds.RescaleIntercept)
        inputs.append(" ".join(map(str, [ds.DecayCorrection, kg, bq, half, elapsed, *values])))
        scale = 2 ** (elapsed / half) if ds.DecayCorrection == "START" else 1
        expected.append(values * (1000 * kg / bq) * scale)
    result = subprocess.run([binary], input="\n".join(inputs) + "\n", text=True, check=True, capture_output=True)
    for ds, wanted, row in zip(cases, expected, result.stdout.splitlines(), strict=True):
        if ds.DecayCorrection == "NONE" and not baseline:
            assert row == "refused", row
            print("NONE refused")
            continue
        values = [float(v) for v in row.split()]
        for metric in (list, min, max, statistics.mean, statistics.pstdev):
            np.testing.assert_allclose(metric(values), metric(wanted), rtol=1e-5, atol=1e-6)
        assert all(math.isfinite(v) for v in values) and min(values) < 0
        print(f"{ds.DecayCorrection} slope={ds.RescaleSlope} mean={statistics.mean(values):.8g} "
              f"max_abs_error={max(abs(wanted-values)):.4g}")


def check_beds(root):
    """Eight beds of 150 s with the same samples, corrected to the start of
    the first: every bed has the SUV of the activity left at that instant. The
    series of the second case was made after the last bed."""
    flags = isix_modules.module_flags("IsiXImaging", root / "modules", ["-target", "arm64-apple-macos15.0"])
    source, binary = root / "beds.swift", root / "beds"
    source.write_text(r"""
import Foundation
import IsiXImaging

func date(_ text: String) -> Date? {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyyMMddHHmmssZ"
    return formatter.date(from: text)
}
var images = [(SUVParameters, [Float])]()
while let line = readLine() {
    let args = line.split(separator: " ").map(String.init)
    var suv = SUVParameters()
    (suv.units, suv.decayCorrection, suv.seriesInstanceUID) = ("BQML", args[0], args[1])
    (suv.patientsWeight, suv.radionuclideTotalDose, suv.halflife, suv.statedDecayFactor) = (Float(args[2])!, Float(args[3])!, Float(args[4])!, Float(args[5])!)
    suv.frameDuration = Double(args[6])!
    (suv.referenceDateTime, suv.acquisitionDateTime, suv.radiopharmaceuticalStartDateTime) = (args[7], args[8], args[9])
    images.append((suv, args.dropFirst(10).map { Float($0)! }))
}
for ((suv, samples), reference) in zip(images, SUVDecayReference.references(for: images.map { $0.0 }, parse: date)) {
    let dose = SUVComputation.correctedDose(decayCorrection: suv.decayCorrection, dose: suv.radionuclideTotalDose, halflife: suv.halflife,
        injection: suv.radiopharmaceuticalStartDateTime.flatMap(date), acquisition: reference?.date).dose
    var values = samples
    let count = values.count
    PETSUVConversion.scale(&values, count: count, by: Float(PETSUVConversion.factor(units: suv.units, philipsFactor: 0,
        patientsWeight: suv.patientsWeight, radionuclideTotalDoseCorrected: dose, decayFactor: 1)))
    print(reference?.contradictsDecayFactor == false ? "agrees" : "contradicts", values.map { String($0) }.joined(separator: " "))
}
""")
    subprocess.run(["xcrun", "swiftc", "-target", "arm64-apple-macos15.0", source, *flags, "-o", binary], check=True)
    first = datetime(2026, 12, 22, 23, 50)
    text = lambda day, time: f"{day}{time}+0300"
    for name, half, bq, made in (("F-18", 6586.2, 370000000, first), ("Ga-68", 4057.7, 150000000, first + timedelta(hours=2))):
        inputs, wanted = [], []
        for bed in range(8):
            path = root / f"{int(half)}.{bed + 1}.dcm"
            ds = fixture(path, "START", 0.5, 70, bq)
            acquired = first + timedelta(seconds=150 * bed)
            ds.SeriesInstanceUID = f"1.2.826.0.1.3680043.10.999.574.{int(half)}"
            ds.SeriesDate, ds.SeriesTime = made.strftime("%Y%m%d"), made.strftime("%H%M%S")
            ds.AcquisitionDate, ds.AcquisitionTime = acquired.strftime("%Y%m%d"), acquired.strftime("%H%M%S")
            ds.ActualFrameDuration = 150000
            ds.DecayFactor = f"{2 ** ((150 * bed + 75) / half):.6f}"
            item = ds.RadiopharmaceuticalInformationSequence[0]
            item.RadionuclideHalfLife = half
            item.RadiopharmaceuticalStartDateTime = "20261222225000+0300"
            ds.save_as(path, enforce_file_format=True)
            ds = dcmread(path)
            item = ds.RadiopharmaceuticalInformationSequence[0]
            values = ds.pixel_array.astype(float).ravel() * float(ds.RescaleSlope) + float(ds.RescaleIntercept)
            inputs.append(" ".join(map(str, [ds.DecayCorrection, ds.SeriesInstanceUID, float(ds.PatientWeight), float(item.RadionuclideTotalDose),
                float(item.RadionuclideHalfLife), float(ds.DecayFactor), ds.ActualFrameDuration / 1000, text(ds.SeriesDate, ds.SeriesTime),
                text(ds.AcquisitionDate, ds.AcquisitionTime), item.RadiopharmaceuticalStartDateTime, *values])))
            wanted.append(values * (1000 * 70 / bq) * 2 ** (3600 / half))
        rows = subprocess.run([binary], input="\n".join(inputs) + "\n", text=True, check=True, capture_output=True).stdout.splitlines()
        for row, values in zip(rows, wanted, strict=True):
            verdict, *found = row.split()
            assert verdict == "agrees", row
            np.testing.assert_allclose([float(v) for v in found], values, rtol=1e-5, atol=1e-6)
        print(f"{name} START, 8 beds: one SUV, {max(map(max, wanted)):.6g} at most")


if __name__ == "__main__":
    args = argparse.ArgumentParser(description=__doc__)
    args.add_argument("--baseline", action="store_true")
    with tempfile.TemporaryDirectory() as directory:
        check(Path(directory), args.parse_args().baseline)
        check_beds(Path(directory))
