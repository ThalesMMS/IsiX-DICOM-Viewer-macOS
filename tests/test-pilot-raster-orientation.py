#!/usr/bin/env python3
"""Compare all EXIF orientations against four known quadrants of a synthetic JPEG."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
plugins = root / "Plugins/Pilots"
for name in ("JPEGToDICOM", "ROIEnhancement"):
    source = (plugins / name / "Sources" / (name + "Plugin.swift")).read_text()
    assert r"\(line, privacy: .private)" in source and "privacy: .public" not in source, name

program = r"""
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation
import ImageIO
import UniformTypeIdentifiers
import IsiXPluginKit

var data = [UInt8]()
let colors: [UInt8] = [16, 80, 144, 224]
for y in 0..<48 {
    for x in 0..<64 {
        let shade = colors[(x >= 32 ? 1 : 0) + (y >= 24 ? 2 : 0)]
        data.append(contentsOf: [shade, shade, shade, 255])
    }
}
let provider = CGDataProvider(data: Data(data) as CFData)!
let image = CGImage(width: 64, height: 48, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 256,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                    provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
let expected = [[0,1,2,3], [1,0,3,2], [3,2,1,0], [2,3,0,1],
                [0,2,1,3], [2,0,3,1], [3,1,2,0], [1,3,0,2]]
for orientation in 1...8 {
    let url = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("\(orientation).jpg")
    let target = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(target, image, [kCGImagePropertyOrientation: orientation] as CFDictionary)
    precondition(CGImageDestinationFinalize(target))
    let pixels = try RasterImage.pixels(of: url)
    let (w, h) = orientation < 5 ? (64, 48) : (48, 64)
    precondition(pixels.width == w && pixels.height == h)
    for i in 0..<4 {
        let x = w / 4 * (i % 2 == 0 ? 1 : 3)
        let y = h / 4 * (i < 2 ? 1 : 3)
        let actual = Int(pixels[x, y, 0])
        let wanted = Int(colors[expected[orientation - 1][i]])
        guard abs(actual - wanted) < 5, pixels[x, y, 3] == 255 else {
            print("FAIL EXIF", orientation, i, actual, wanted)
            exit(1)
        }
    }
}
print("PASS: eight orientations, dimensions, quadrant order and alpha")
"""
with tempfile.TemporaryDirectory(prefix="pilot-orientation-") as tmp:
    folder = Path(tmp)
    kit = sorted((root / "IsiXPluginKit/Sources").glob("*.swift"))
    (folder / "main.swift").write_text(program)
    compiler = ["xcrun", "swiftc", "-swift-version", "6", "-target", "arm64-apple-macos15.0"]
    subprocess.run([*compiler, "-module-name", "IsiXPluginKit", "-emit-library", "-static", "-emit-module",
                    "-o", "libIsiXPluginKit.a", *kit], cwd=folder, check=True)
    subprocess.run([*compiler, "-I", ".", "libIsiXPluginKit.a", plugins / "JPEGToDICOM/Sources/RasterImage.swift",
                    "main.swift", "-o", "probe"], cwd=folder, check=True)
    subprocess.run([folder / "probe", folder], check=True)
