#!/usr/bin/env python3
"""File > Export > Export as Synthetic DWI computes a b-value that was not acquired.

Compiles SyntheticDiffusion.swift (IsiXImaging) with a driver that fits the
series tools/generate-dwi-bvalue-fixture.py writes - a disc and a spot whose
signals fall with the b-value at known rates, at b = 0, 500 and 1000 - and
reads the image at b = 1600 against those rates, with the slices of a 4D
viewer and of a single stack, the numbers of the dialog and the pixels stored.
Then checks the wiring: the menu item of every language, the command that
takes it as its target at launch, what the export writes into the files, the
preference and the catalogs.
"""
from pathlib import Path
import json
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
sources = root / 'Horos/Sources'
operations = root / 'Modules/IsiXImaging/Sources/BufferOperations'
LANGUAGES = ('ar', 'de', 'en', 'es', 'fr', 'hi', 'it-IT', 'ja-JP', 'ko', 'pt-BR', 'ru', 'zh-Hans')


def fail(message):
    print('FAIL:', message)
    raise SystemExit(1)


driver = r'''
import Foundation
import simd

func check(_ condition: Bool, _ message: String) {
    if !condition { print("FAIL: " + message); exit(1) }
}
typealias S = SyntheticDiffusion

// The fixture's tissues: the disc loses its signal at 0.0020 mm²/s, the spot
// at 0.0006, and the background has none; each stored as a whole number.
let rates: [(s0: Double, adc: Double)] = [(1000, 0.0020), (1000, 0.0006)]
func signal(_ tissue: (s0: Double, adc: Double), _ b: Double) -> Float { Float((tissue.s0 * exp(-b * tissue.adc)).rounded(.down)) }
let acquired = [0.0, 500, 1000].map { b in S.Acquisition(bValue: b, samples: rates.map { signal($0, b) } + [0]) }

guard case .success(let image) = S.image(of: acquired, pixels: 3, at: 1600) else { print("FAIL: no image"); exit(1) }
// From signals cut to whole numbers: within 2 % of the exact decay.
check(abs(image[0] - 40.76) < 0.8, "the disc at b1600 is \(image[0]), not about 40.8")
check(abs(image[1] - 382.89) < 7.6, "the spot at b1600 is \(image[1]), not about 383")
check(image[2] == 0, "the background is not 0")
check(image[1] > image[0] * 9, "the restricted spot does not stand out at b1600")

// Two b-values are the two-point formula; the order of the images is free.
guard case .success(let two) = S.image(of: [acquired[2], acquired[0]], pixels: 3, at: 1600) else { print("FAIL: two"); exit(1) }
check(abs(two[0] - 1000 * pow(135.0 / 1000, 1.6)) < 0.1, "two points: \(two[0])")
check(S.image(of: [acquired[0], acquired[0]], pixels: 3, at: 1600) == .failure(.tooFewBValues), "one b-value twice is refused")
check(S.image(of: acquired, pixels: 4, at: 1600) == .failure(.sizeMismatch), "a size the images do not have is refused")

// The slices: one image per frame in 4D, the images of each position in a stack.
let frames = S.slices(movieCount: 3, sliceCount: 6)
check(frames.count == 6 && frames.allSatisfy { $0.map(\.movie) == [0, 1, 2] }, "4D slices")
let origins = (0..<18).map { SIMD3<Double>(0, 0, Double($0 % 6) * 5) }
guard case .success(let stack) = S.slices(origins: origins) else { print("FAIL: stack"); exit(1) }
check(stack.count == 6 && stack[2].map(\.slice) == [2, 8, 14], "a stack of three b-values over six positions")
check(S.slices(origins: Array(origins.prefix(7))) == .failure(.unpairedPositions), "a position with one image is refused")
check(S.template(of: [0, 500, 1000]) == 2, "the header comes from the highest b-value")

// The actual coordinates of each acquisition matter, even with equal dimensions.
func plane(_ file: String, _ z: Double, _ b: Double?, reference: String = "1.2.3",
           spacing: SIMD2<Double> = [1, 1], row: SIMD3<Double> = [1, 0, 0],
           column: SIMD3<Double> = [0, 1, 0], width: Int = 64, height: Int = 64) -> S.Plane {
    S.Plane(file: file, frame: 0, bValue: b, reference: reference, origin: [0, 0, z],
            row: row, column: column, spacing: spacing, width: width, height: height)
}
func refused(_ movies: [[S.Plane]], _ expected: S.Refusal, _ message: String) {
    guard case .failure(let reason) = S.series(movies), reason == expected else {
        print("FAIL: " + message)
        exit(1)
    }
}
let low = [plane("A", 0, 0), plane("B", 5, 0)]
let high = [plane("C", 0, 1000), plane("D", 5, 1000)]
let signals: [String: Float] = ["A": 1000, "B": 2000, "C": 500, "D": 250]
func fitted(_ series: S.Series) throws -> [String: UInt16] {
    var fitted = [String: UInt16]()
    for slice in series.slices {
        let images = slice.map { series[$0] }
        let inputs = images.map { S.Acquisition(bValue: $0.bValue!, samples: [signals[$0.file]!]) }
        let result = try S.image(of: inputs, pixels: 1, at: 2000).get()
        let template = images[S.template(of: inputs.map(\.bValue))!].file
        fitted[template] = S.stored(result, slope: 1)[0]
    }
    return fitted
}
let aligned = try S.series([low, high]).get()
let reversed = try S.series([low, high.reversed()]).get()
let atPrompt = try S.series([low + high]).get()
let afterPrompt = try S.series([(low + high).reversed()]).get()
check(aligned.frameBValues == [0, 1000] && aligned.matches(reversed), "a movie can reverse its slice order")
check(atPrompt.frameBValues == nil && atPrompt.matches(afterPrompt), "a single stack can reverse during the dialog")
for series in [aligned, reversed, atPrompt, afterPrompt] {
    check(try fitted(series) == ["C": 250, "D": 31], "a fitted signal lost its template after sorting")
}
let replaced = try S.series([[low[0], low[1], high[0], plane("E", 5, 1000)]]).get()
let changed = try S.series([[low[0], low[1], high[0], plane("D", 5, 500)]]).get()
check(!atPrompt.matches(replaced) && !atPrompt.matches(changed), "a changed instance or b-value went unnoticed")
check(!aligned.matches(try S.series([high, low]).get()), "a manual entry must stay with its movie")
refused([low, [high[1], plane("E", 10, 1000)]], .unpairedPositions, "shifted movie")
refused([low, [high[0]]], .unpairedPositions, "short movie")
refused([low, high + [plane("E", 10, 1000)]], .unpairedPositions, "long movie")
refused([low, [high[0], plane("E", 0, 1000)]], .unpairedPositions, "duplicate positions")
refused([low, [high[0], plane("D", 5, 500)]], .inconsistentBValues, "mixed b-values")
refused([low, [high[0], plane("D", 5, nil)]], .inconsistentBValues, "partly missing b-values")
let manual = try S.series([low, [plane("C", 0, nil), plane("D", 5, nil)]]).get()
check(manual.frameBValues == [0, nil], "manual entry for a movie with no b-values")
for bad in [plane("D", 5, 1000, reference: ""), plane("D", 5, 1000, reference: "1.2.4"),
            plane("D", 5, 1000, spacing: [1, 2]), plane("D", 5, 1000, spacing: [0, 1]),
            plane("D", 5, 1000, row: [0, 1, 0], column: [-1, 0, 0]),
            plane("D", 5, 1000, row: [0, 1, 0]), plane("D", .nan, 1000)] {
    refused([low, [high[0], bad]], .incompatibleGeometry, "incompatible last slice of a movie")
    refused([low + [high[0], bad]], .incompatibleGeometry, "incompatible last slice of a stack")
}
for bad in [plane("D", 5, 1000, width: 32), plane("D", 5, 1000, height: Int.max)] {
    refused([low, [high[0], bad]], .sizeMismatch, "inconsistent dimensions")
}

// The dialog.
check(S.bValues(in: "0, 500, 1000") ?? [] == [0, 500, 1000], "b-values read")
check(S.bValues(in: "0, ?, 1000") == nil && S.bValue(in: "-5") == nil && S.bValue(in: "1600") == 1600, "b-values refused")
check(S.text(of: [0, nil, 1000]) == "0, ?, 1000", "an unknown b-value is left to the user")
check(S.seriesName(bValue: 1600) == "Synthetic DWI b1600", "the proposed name")
check(S.defaultBValue == 1600, "the b-value proposed first")
check(S.sequenceName("*ep_b1000t", at: 1600) == "*ep_b1600t" && S.sequenceName("ep2d_diff", at: 1600) == nil,
      "a sequence name that carried the acquired b-value carries the computed one")

// Storage: whole numbers with a slope of 1 for usual signals.
check(S.storedSlope(maximum: 383) == 1 && S.stored([40.76, 382.89, 0], slope: 1) == [41, 383, 0], "stored pixels")
check(S.storedSlope(maximum: 200000) == 10, "values beyond 16 bits are scaled")
let extreme = try S.image(of: [.init(bValue: 1000, samples: [100]), .init(bValue: 1100, samples: [1])],
                          pixels: 1, at: 0).get()
check(extreme[0].isFinite && extreme[0] > 1e21 && S.storage(maximum: extreme[0]) == nil,
      "extrapolation beyond the window range must fail before writing")
check(S.image(of: [.init(bValue: 1000, samples: [100]), .init(bValue: 1001, samples: [1])],
              pixels: 1, at: 0) == .failure(.outOfRange), "a nonfinite fit must not be exported as zero")
check(S.storage(maximum: 0)?.window == 1 && S.storage(maximum: 250)?.window == 250 &&
      S.storage(maximum: 200000)?.slope == 10, "normal storage and display windows")
check(S.storage(maximum: .nan) == nil && S.storage(maximum: .infinity) == nil &&
      S.storage(maximum: Float(Int32.max)) == nil && S.storage(maximum: Float(Int32.max).nextDown) != nil,
      "the writer's signed 32-bit window must never wrap")
print("PASS: synthetic b-value, slices, dialog numbers and storage")
'''

with tempfile.TemporaryDirectory(prefix='horos-synthetic-dwi-') as tmp:
    work = Path(tmp)
    (work / 'main.swift').write_text(driver)
    if subprocess.run(['xcrun', 'swiftc', '-suppress-warnings', str(operations / 'SyntheticDiffusion.swift'),
                       str(operations / 'T2FitMapping.swift'), str(work / 'main.swift'), '-o', str(work / 'check')]).returncode:
        fail('SyntheticDiffusion.swift does not build with the driver')
    if subprocess.run([str(work / 'check')]).returncode:
        raise SystemExit(1)

export = (sources / 'ViewerSyntheticDWI.swift').read_text(encoding='utf-8')
for needle, why in (
    ('@IBAction @objc(exportSyntheticDWI:)', 'is the menu action'),
    ('NSApp.mainWindow?.windowController as? ViewerController', 'runs on the 2D viewer whose window is the main one'),
    ('exportMenu?.items.first { $0.action == #selector(exportSyntheticDWI(_:)) }?.target = shared', 'takes the menu item as its target'),
    ('SyntheticDiffusion.series(movies)', 'validates and pairs the images by patient position'),
    ('pix.imageObjectID == file.objectID', 'reads the b-value of the image whose pixels are fitted'),
    ('current.matches(source)', 'rechecks the series after the sheet closes'),
    ('SyntheticDiffusion.storage(maximum: maximum)', 'checks the display range before creating any files'),
    ('DiffusionHeaders.bValue(of: header, frame: pix.frameNo)', 'reads the b-values where Split Series by b-value reads them'),
    ('SyntheticDiffusion.image(of: acquisitions', 'fits each slice with the rule of IsiXImaging'),
    ('alert.beginSheetModal(for: window)', 'asks on a sheet of the viewer'),
    ('processGraph.preferences.set(request.target, for: ViewerPreferences.syntheticDWIBValue)', 'remembers the b-value asked for'),
    ('exporter.setModalityAsSource(true)', 'keeps the modality of the series'),
    ('exporter.setSeriesDescription(request.seriesName)', 'names the series as the user asked'),
    ('forTag: 0x0018_9087', 'writes the computed b-value as the Diffusion b-value'),
    ('manufacturerBValueTags.forEach { dataset.removeElement(forTag: $0) }', "removes the manufacturer's b-value of the source image"),
    ('DERIVED\\\\SECONDARY\\\\DIFFUSION\\\\CALC_BVALUE', 'says the image is derived'),
    ('SyntheticDiffusion.sequenceName(name, at: target)', 'corrects a sequence name that carried the acquired b-value'),
    ('GeneratedSeriesImport(processGraph: processGraph).add(written, marksKeyImages: false)', 'indexes the series as an export does'),
    ('browser.openViewer(fromImages: [images]', 'opens the new series'),
):
    if needle not in export:
        fail(f'the export no longer {why}: {needle!r} is missing')
if 'static let manufacturerBValueTags: [UInt32] = [0x0019_100C, 0x0043_1039, 0x2001_1003]' not in export:
    fail("the manufacturer's b-value elements removed are not those Split Series by b-value reads")

preferences = (root / 'Modules/IsiXPreferences/Sources/ViewerPreferences.swift').read_text(encoding='utf-8')
if 'syntheticDWIBValue = PreferenceKey<Double>("SyntheticDWIBValue", registered: "1600")' not in preferences:
    fail('the last b-value asked for is not a preference of the viewer, 1600 at first')
if 'suvConversion, syntheticDWIBValue,' not in preferences:
    fail('SyntheticDWIBValue is not in the catalog of the viewer preferences')

TITLE = 'Export as Synthetic DWI…'
for language in LANGUAGES:
    folder = root / f'Horos/Resources/{language}.lproj'
    menu = (folder / 'MainMenu.xib').read_text(encoding='utf-8')
    if 'id="Sdw-ex-Itm"' not in menu:
        fail(f'{language}: File > Export has no Synthetic DWI item')
    at = menu.index('id="Sdw-ex-Itm"')
    if 'selector="exportSyntheticDWI:" target="-1"' not in menu[at:menu.index('</menuItem>', at)]:
        fail(f'{language}: the Synthetic DWI item does not send exportSyntheticDWI: to the first responder')
    # In the Export submenu, right after the DICOM export.
    submenu = menu[menu.index('identifier="org.horos.menu.export"'):]
    submenu = submenu[:submenu.index('</menu>')]
    if not 0 <= submenu.find('selector="exportDICOMFile:"') < submenu.find('id="Sdw-ex-Itm"'):
        fail(f'{language}: the Synthetic DWI item is not in File > Export after the DICOM export')
    catalog = json.loads(subprocess.check_output(['plutil', '-convert', 'json', '-o', '-', str(folder / 'Localizable.strings')]))
    translated = catalog.get(TITLE)
    if not translated:
        fail(f'{language}: the catalog has no entry for the menu title')
    if language != 'en' and translated == TITLE:
        fail(f'{language}: the menu title is not translated')
    start = menu.rfind('<menuItem ', 0, at)
    if f'title="{translated}"' not in menu[start:at]:
        fail(f'{language}: the menu shows another title than its catalog has: {translated!r}')

# The command is a type of its own, installed as the application finishes
# launching: the viewer's class does not grow by it.
if 'extension ViewerController' in export:
    fail('the export adds to ViewerController: the command is SyntheticDWICommand')
lifecycle = (sources / 'ApplicationLifecycle.swift').read_text(encoding='utf-8')
launched = lifecycle[lifecycle.index('func didFinishLaunching() {'):]
if 'SyntheticDWICommand.install(in: processGraph.applicationMenus.exportMenu())' not in launched[:launched.index('\n    }\n')]:
    fail('the application does not give the menu item its target as it finishes launching')

pbx = (root / 'Horos.xcodeproj/project.pbxproj').read_text(encoding='utf-8')
if 'ViewerSyntheticDWI.swift in Sources' not in pbx:
    fail('ViewerSyntheticDWI.swift is not compiled into the app')
print('PASS: Export as Synthetic DWI is wired to the viewer in every language')
