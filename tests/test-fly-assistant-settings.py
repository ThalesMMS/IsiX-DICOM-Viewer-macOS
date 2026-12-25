#!/usr/bin/env python3
"""What is typed in the endoscopy's Path Assistant Parameters is held to the sliders' ranges.

Apply took the three fields as typed. A voxel of 0 mm, or a step of 0, froze
the application, and a voxel far below the slider's range made it write past
the distance map. The fields now give what the sliders can: the test compiles
-applyNewSettingForFlyAssistant: with real text fields and sliders, the ranges
being those of Endoscopy.xib, and runs it in a region with a decimal comma and
in one with a point.

    python3 tests/test-fly-assistant-settings.py [<git revision>]
"""
import private_tmpdir  # noqa: F401  - its own TMPDIR for the tools it runs
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None


def read(path):
    if revision:
        return subprocess.check_output(['git', '-C', str(root), 'show', f'{revision}:{path}']).decode('utf-8')
    return (root / path).read_text(encoding='utf-8')


def method(source, signature):
    at = source.find(signature)
    if at < 0:
        return ''
    depth = 0
    for index in range(source.index('{', at), len(source)):
        depth += {'{': 1, '}': -1}.get(source[index], 0)
        if depth == 0:
            return source[at:index + 1]
    return ''


viewer = read('Horos/Sources/EndoscopyViewer.swift')
apply = method(viewer, 'public dynamic func applyNewSettingForFlyAssistant(')
assert apply, 'EndoscopyViewer.swift lost -applyNewSettingForFlyAssistant:'
setting = method(viewer, 'private func assistantSetting(')

# The sliders of the panel in the nib of every language, by the outlet that names them.
ranges = set()
for nib in sorted((root / 'Horos/Resources').glob('*.lproj/Endoscopy.xib')):
    text = nib.read_text(encoding='utf-8')
    found = []
    for outlet in ('ResampleSize', 'StepLength'):
        slider = re.search(rf'property="assistantPanelSlider{outlet}" destination="(\w+)"', text).group(1)
        cell = re.search(rf'<slider [^>]*id="{slider}">.*?<sliderCell [^>]*minValue="([\d.]+)" maxValue="([\d.]+)"', text, re.S)
        found += [cell.group(1), cell.group(2)]
    ranges.add(tuple(found))
assert ranges == {('0.5', '3', '1', '10')}, f'the ranges of the sliders are {ranges}'

program = r'''
import AppKit

@MainActor enum HorosAlertPanel {
    static var messages: [String] = []
    @discardableResult static func run(title: String?, message: String?, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int {
        messages.append(message ?? "")
        return 0
    }
}
final class Waiting { func close() {} }

@MainActor final class FlyAssistant {
    static var refuses = false
    let voxel: Float
    var firstVoxelCentre = SIMD3<Float>(), centerlineResampleStepLength: Float = 0, threshold: Float = 0
    init?(volume: UnsafeMutablePointer<Float>?, widthDimension: UnsafeMutablePointer<Int32>, spacing: UnsafeMutablePointer<Float>, resampleVoxelSize: Float) {
        voxel = resampleVoxelSize
        if FlyAssistant.refuses { return nil }
    }
    func setThreshold(_ value: Float, asynchronous: Bool) { threshold = value }
}

@MainActor final class Viewer {
    static let assistantFirstVoxelCentre = SIMD3<Float>(0.5, 0.5, 0)
    var assistant: FlyAssistant?
    var assistantInputData: UnsafeMutablePointer<Float>?
    // As the window opens: a CT of 350 mm.
    var centerlineResampleStepLength: Float = 3, assistantResampleSize: Float = 1.3671875, assistantThreshold: Float = -600
    let assistantPanelTextThreshold: NSTextField? = NSTextField(), assistantPanelTextResampleSize: NSTextField? = NSTextField()
    let assistantPanelTextStepLength: NSTextField? = NSTextField()
    let assistantPanelSliderThreshold: NSSlider? = NSSlider(value: -600, minValue: -1000, maxValue: 0, target: nil, action: nil)
    let assistantPanelSliderResampleSize: NSSlider? = NSSlider(value: 1.3671875, minValue: 0.5, maxValue: 3, target: nil, action: nil)
    let assistantPanelSliderStepLength: NSSlider? = NSSlider(value: 3, minValue: 1, maxValue: 10, target: nil, action: nil)

    init(voxel: Float = 1.3671875) {
        assistantResampleSize = voxel
        assistantPanelTextThreshold?.intValue = -600
        assistantPanelTextResampleSize?.floatValue = voxel
        assistantPanelTextStepLength?.floatValue = 3
        assistantPanelSliderResampleSize?.floatValue = voxel
    }
    func assistantGeometry() -> (dim: [Int32], spacing: [Float]) { ([1, 1, 1], [1, 1, 1]) }
    func showWaiting(_ text: String) -> Waiting? { nil }

    SETTING

    APPLY
}

@main struct Check {
    @MainActor static var failures = 0
    @MainActor static func check(_ condition: Bool, _ message: String) {
        if !condition { failures += 1; print("FAIL (\(Locale.current.identifier)): \(message)") }
    }

    /// The voxel, the threshold and the step `texts` give (nil: the field is left), all of them shown too.
    @MainActor static func apply(_ viewer: Viewer, _ voxel: String?, _ threshold: String?, _ step: String?) -> [Float]? {
        if let voxel { viewer.assistantPanelTextResampleSize?.stringValue = voxel }
        if let threshold { viewer.assistantPanelTextThreshold?.stringValue = threshold }
        if let step { viewer.assistantPanelTextStepLength?.stringValue = step }
        viewer.assistant = nil
        HorosAlertPanel.messages = []
        viewer.applyNewSettingForFlyAssistant(nil)
        guard let assistant = viewer.assistant else { return nil }
        let used = [assistant.voxel, assistant.threshold, assistant.centerlineResampleStepLength]
        let shown = [viewer.assistantPanelTextResampleSize, viewer.assistantPanelTextThreshold, viewer.assistantPanelTextStepLength]
        check(shown.map { TypedNumber.value(in: $0) } == used, "used \(used), shown \(shown.map { $0!.stringValue })")
        check(viewer.centerlineResampleStepLength == used[2] && HorosAlertPanel.messages.isEmpty, "the step \(viewer.centerlineResampleStepLength) for \(used)")
        return used
    }

    @MainActor static func main() {
        _ = NSApplication.shared
        let comma = Locale.current.decimalSeparator == ","
        check(apply(Viewer(), nil, nil, nil) == [1.3671875, -600, 3], "what the panel opens with")
        check(apply(Viewer(), "0.8", "-700.5", "2.5") == [0.8, -700.5, 2.5], "typed with a point")
        if comma { check(apply(Viewer(), "0,8", "-700,5", "2,5") == [0.8, -700.5, 2.5], "typed with a comma") }
        let typed = Viewer()
        typed.assistantPanelTextResampleSize?.stringValue = "0.8"
        _ = apply(typed, nil, nil, nil)
        check(typed.assistantPanelTextResampleSize?.stringValue == (comma ? "0,8" : "0.8"), "0.8 is shown as \(typed.assistantPanelTextResampleSize!.stringValue)")

        check(apply(Viewer(), "0", "-5000", "0") == [0.5, -1000, 1], "zeros and a value below the sliders")
        check(apply(Viewer(), "0.2", nil, "-4") == [0.5, -600, 1], "a voxel of 0.2 mm")
        check(apply(Viewer(), "50", "3000", "1e30") == [3, 0, 10], "values above the sliders")
        let slid = Viewer()
        _ = apply(slid, "50", nil, "0")
        check(slid.assistantPanelSliderResampleSize?.floatValue == 3 && slid.assistantPanelSliderStepLength?.floatValue == 1, "the sliders follow the fields")

        // An empty field takes the value in use: what the window opened with, then what was last applied.
        let viewer = Viewer()
        check(apply(viewer, "", " ", "") == [1.3671875, -600, 3], "empty fields of a new window")
        _ = apply(viewer, "0.75", "-500", "4")
        check(apply(viewer, "", "", "") == [0.75, -500, 4], "empty fields after an Apply")
        // A volume of small pixels opens below the slider's range: Apply for another setting leaves its voxel.
        check(apply(Viewer(voxel: 0.3), nil, nil, "5") == [0.3, -600, 5], "the voxel the assistant opened with")

        // What is not a number is said, and nothing is applied.
        check(apply(Viewer(), "abc", nil, "0") == nil && HorosAlertPanel.messages.count == 1, "a word is taken for a voxel")

        // Refused by the assistant: the next empty field does not take the refused voxel.
        FlyAssistant.refuses = true
        check(apply(viewer, "2", nil, nil) == nil && HorosAlertPanel.messages.count == 1, "the refusal is not said")
        FlyAssistant.refuses = false
        check(apply(viewer, "", nil, nil)?.first == 0.75, "the voxel refused is in use")

        if failures == 0 { print("PASS: the assistant's three settings in \(Locale.current.identifier)") }
        exit(failures == 0 ? 0 : 1)
    }
}
'''

number = re.sub(r'^import IsiX\w+$', '', read('Horos/Sources/TypedNumber.swift'), flags=re.M)
with tempfile.TemporaryDirectory(prefix='fly-assistant-settings-') as folder:
    folder = Path(folder)
    (folder / 'Check.swift').write_text(program.replace('SETTING', setting).replace('APPLY', apply))
    (folder / 'Typed.swift').write_text(number)
    (folder / 'Number.swift').write_text(read('Modules/IsiXImaging/Sources/Calibration/CalibrationNumber.swift'))
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', '-parse-as-library', '-suppress-warnings', *map(str, folder.glob('*.swift')),
                            '-o', str(folder / 'check')], capture_output=True, text=True)
    if built.returncode:
        sys.exit('FAIL: the settings of the assistant do not compile\n' + built.stderr[-4000:])
    codes = [subprocess.run([str(folder / 'check'), '-AppleLocale', region, '-AppleICUNumberSymbols', '{}'], timeout=120).returncode
             for region in ('pt_BR', 'en_US')]
sys.exit(1 if any(codes) else 0)
