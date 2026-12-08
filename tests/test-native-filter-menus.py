#!/usr/bin/env python3
"""The app's own filters have menu items.

`+[PluginManager setMenus::::]` makes the plugin menu items from the loaded
bundles' Info.plist. T1 Fit Map, T2 Fit Map and ROI Enhancement are filters the app
registers itself, with no bundle: they were in `plugins` and in no menu, so nothing
in the interface could run them.

`HorosNativeFilterMenus` adds their items - T1 and T2 Fit Map to the image filters,
ROI Enhancement to the ROI tools, each sending -executeFilter: to the first responder.
Compiled here with stand-in filters of the same class names:

* both registered: one item each, in its menu, with the action and no target;
* made again: no second item;
* a bundle that declares the title, in a submenu of its own: no second item;
* another filter registered under the title (a compatible external bundle): no item;
* the former T1 Fit Map plugin, of the same title, loaded with its own item: no second item;
* nothing registered: no item;
* in another language: the ROI Enhancement item shows the title of that language's
  catalog, as its chart window does, and keeps the title its filter is registered
  under, by which the viewer finds the filter; the others have one name.

The source checks that `setMenus::::` adds them before it decides a menu is empty,
and that the file is built into the app.
"""
from pathlib import Path
import json
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(root / 'tests'))
from sources import source_text  # noqa: E402
failures = []

# PluginManager is Swift: the same call and placeholder test, in Swift spelling.
manager = source_text('PluginManager')
method = manager[manager.index('public class func setMenus(_ filtersMenu: NSMenu!, _ roisMenu: NSMenu!, _ othersMenu: NSMenu!, _ dbMenu: NSMenu!)'):]
call = 'NativeFilterMenus.addItems(for: plugins, filtersMenu: filtersMenu, roisMenu: roisMenu)'
if call not in method:
    failures.append('setMenus:::: does not add the native filters\' items')
elif method.index(call) > method.index('if (filtersMenu?.numberOfItems ?? 0) < 1 {'):
    failures.append('the native items are added after the empty menus got their placeholder')
project = (root / 'Horos.xcodeproj/project.pbxproj').read_text()
if project.count('/* NativeFilterMenus.swift in Sources */') != 2 or 'path = "NativeFilterMenus.swift";' not in project:
    failures.append('NativeFilterMenus.swift is not built into the app')

driver = r'''
import AppKit

@objc(T2FitMapFilter) final class T2FitMapFilter: NSObject {}
@objc(IsiXT1FitMapFilter) final class T1FitMapFilter: NSObject {}
@objc(MappingT1FitFilter) final class MappingT1FitFilter: NSObject {}
@objc(ROIEnhancementFilter) final class ROIEnhancementFilter: NSObject {}
@objc(ExternalT2Filter) final class ExternalT2Filter: NSObject {}

var failed = false
func expect(_ condition: Bool, _ message: String) {
    if !condition { print("FAIL: \(message)"); failed = true }
}
func items(_ menu: NSMenu, _ title: String) -> [NSMenuItem] {
    menu.items.filter { $0.title == title } + menu.items.compactMap { $0.submenu }.flatMap { items($0, title) }
}

let natives: NSDictionary = ["T1 Fit Map": T1FitMapFilter(), "T2 Fit Map": T2FitMapFilter(), "ROI Enhancement": ROIEnhancementFilter()]
var filters = NSMenu(title: "Image Filters"), rois = NSMenu(title: "ROI Tools")
let added = NativeFilterMenus.addItems(for: natives, filtersMenu: filters, roisMenu: rois)
expect(added.count == 3, "three items added, not \(added.count)")
let t1 = items(filters, "T1 Fit Map"), t2 = items(filters, "T2 Fit Map"), roi = items(rois, "ROI Enhancement")
expect(t1.count == 1 && t2.count == 1 && roi.count == 1, "one item each: T1 \(t1.count), T2 \(t2.count), ROI \(roi.count)")
expect(items(rois, "T1 Fit Map").isEmpty, "T1 Fit Map is an image filter")
expect(items(rois, "T2 Fit Map").isEmpty && items(filters, "ROI Enhancement").isEmpty, "each item in its own menu")
for item in t1 + t2 + roi {
    expect(item.action == NSSelectorFromString("executeFilter:"), "\(item.title) sends \(String(describing: item.action))")
    expect(item.target == nil, "\(item.title) goes to the first responder")
}

NativeFilterMenus.addItems(for: natives, filtersMenu: filters, roisMenu: rois)
expect(items(filters, "T2 Fit Map").count == 1 && items(rois, "ROI Enhancement").count == 1, "made again, still one item each")

filters = NSMenu(title: "Image Filters"); rois = NSMenu(title: "ROI Tools")
let bundle = NSMenu(title: "T2 Fit Map bundle")
bundle.addItem(NSMenuItem(title: "T2 Fit Map", action: NSSelectorFromString("executeFilter:"), keyEquivalent: ""))
filters.addItem(withTitle: "T2 Fit Map bundle", action: nil, keyEquivalent: "").submenu = bundle
NativeFilterMenus.addItems(for: natives, filtersMenu: filters, roisMenu: rois)
expect(items(filters, "T2 Fit Map").count == 1, "a bundle's item of the same title is not duplicated")
expect(items(rois, "ROI Enhancement").count == 1, "the other native item is still added")

filters = NSMenu(title: "Image Filters"); rois = NSMenu(title: "ROI Tools")
let external: NSDictionary = ["T2 Fit Map": ExternalT2Filter(), "ROI Enhancement": ROIEnhancementFilter()]
NativeFilterMenus.addItems(for: external, filtersMenu: filters, roisMenu: rois)
expect(items(filters, "T2 Fit Map").isEmpty, "another filter registered under the title gets no native item")

// The former T1 Fit Map plugin declares the same title: loaded, it is the filter registered under
// the title and its bundle has its own item, so the native one gives way.
filters = NSMenu(title: "Image Filters"); rois = NSMenu(title: "ROI Tools")
filters.addItem(NSMenuItem(title: "T1 Fit Map", action: NSSelectorFromString("executeFilter:"), keyEquivalent: ""))
NativeFilterMenus.addItems(for: ["T1 Fit Map": MappingT1FitFilter()] as NSDictionary, filtersMenu: filters, roisMenu: rois)
expect(items(filters, "T1 Fit Map").count == 1, "an installed T1 Fit Map plugin keeps the only item of its title")

filters = NSMenu(title: "Image Filters"); rois = NSMenu(title: "ROI Tools")
expect(NativeFilterMenus.addItems(for: NSDictionary(), filtersMenu: filters, roisMenu: rois).isEmpty
       && filters.items.isEmpty && rois.items.isEmpty, "nothing registered, no item")

// Run again in another language, with that language's catalog beside the program: what the menu shows
// is the catalog's title, and the item is still found, and its filter run, by the registered one.
if CommandLine.arguments.contains("--shown") {
    filters = NSMenu(title: "Image Filters"); rois = NSMenu(title: "ROI Tools")
    NativeFilterMenus.addItems(for: natives, filtersMenu: filters, roisMenu: rois)
    let item = items(rois, "ROI Enhancement").first
    print("shown=\(item?.attributedTitle?.string ?? item?.title ?? "")")
    expect(item != nil && rois.indexOfItem(withTitle: "ROI Enhancement") == 0, "the item is not found by the title its filter is registered under")
    expect(items(filters, "T1 Fit Map").first?.attributedTitle == nil, "a filter without another name shows one")
    NativeFilterMenus.addItems(for: natives, filtersMenu: filters, roisMenu: rois)
    expect(rois.items.count == 1, "made again in another language, a second item")
} else {
    expect(roi.first?.attributedTitle == nil, "without a catalog the item shows something other than its title")
}
print(failed ? "FAILED" : "ok")
exit(failed ? 1 : 0)
'''

if not failures:
    with tempfile.TemporaryDirectory(prefix='horos-native-menus-') as temporary:
        work = Path(temporary)
        (work / 'main.swift').write_text(driver)
        built = subprocess.run(['xcrun', 'swiftc', '-module-name', 'NativeMenus', str(root / 'Horos/Sources/NativeFilterMenus.swift'),
                                str(work / 'main.swift'), '-o', str(work / 'menus')], capture_output=True, text=True)
        if built.returncode != 0:
            failures.append('NativeFilterMenus.swift does not build: ' + built.stderr[-1500:])
        else:
            run = subprocess.run([str(work / 'menus')], capture_output=True, text=True, timeout=60)
            if run.returncode != 0:
                failures.append((run.stdout + run.stderr).strip())
            # The same program in Portuguese, with the application's catalog of that language beside it.
            catalog = root / 'Horos/Resources/pt-BR.lproj/Localizable.strings'
            expected = json.loads(subprocess.check_output(['plutil', '-convert', 'json', '-o', '-', str(catalog)])).get('ROI Enhancement')
            (work / 'pt-BR.lproj').mkdir()
            (work / 'pt-BR.lproj/Localizable.strings').write_bytes(catalog.read_bytes())
            shown = subprocess.run([str(work / 'menus'), '--shown', '-AppleLanguages', '(pt-BR)'], capture_output=True, text=True, timeout=60)
            if shown.returncode != 0:
                failures.append((shown.stdout + shown.stderr).strip())
            elif not expected or expected == 'ROI Enhancement' or f'shown={expected}\n' not in shown.stdout:
                failures.append(f'in Portuguese the ROI Enhancement item shows {shown.stdout.splitlines()[0]!r}, the catalog has {expected!r}')

if failures:
    print('\n'.join('FAIL: ' + f if not f.startswith('FAIL') else f for f in failures))
    raise SystemExit(1)
print('PASS: native filters: T1 Fit Map, T2 Fit Map and ROI Enhancement items, once each, to the first responder; '
      'an installed plugin of the same title keeps its own')
