#!/usr/bin/env python3
"""Read the CPR and ROI window fields from a compiled Objective-C client.

The Swift fixture extracts the app's stored declarations, without the UI,
property observers or rendering. Its image list accessors and the linked
aliases are the app's. Check each field in both directions, then deliberately
misdirect a symbol and require rejection before the client's first read.
"""
from pathlib import Path
import json
import re
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
sources = root / 'Horos/Sources'
scripts = root / 'Horos/Scripts/Horos'
validator = root / 'tests/fixtures/legacy-plugin-abi/Fields.mm'
table = json.loads((scripts / 'legacy-plugin-ivars.json').read_text())['ivars']
rows = re.findall(r'X\((\w+), (\w+), (\w+), ([^)]+)\)', validator.read_text())
assert len(rows) == len(set(rows)) == 32
classes = sorted({name for name, *_ in rows})
shared = (sources / 'ReconstructionViewerSeries.swift').read_text()
slots = re.search(r'^extension IsiXViewerPixListStorage \{.*?^\}', shared, re.M | re.S)[0]
swift = ['import AppKit', slots, 'class CPRDisplayInfo: NSObject {}', 'class CPRView: NSObject {}',
         'class MyNSTextView: NSTextView {}']
objc = ['#import "Bridge.h"', '@implementation N3MutableBezierPath @end']
cases = []
aliases = (scripts / 'legacy-plugin-ivar-aliases.rsp').read_text().splitlines()
selected = []
for owner in classes:
    source = (sources / (owner + '.swift')).read_text()
    swift.append(f'@objc({owner}) public class {owner}: NSObject {{')
    objc.append(f'@interface {owner}: NSObject {{ @public')
    checks = []
    for i, (cls, name, field, kind) in enumerate(rows):
        if cls != owner:
            continue
        key = f'{owner}.{name}'
        assert table[key]['field'] == field and table[key]['state'] == 'live'
        assert table[key]['ownership'] == {'id': 'strong', 'FrameLists': 'unowned'}.get(kind, 'value'), key
        symbol = '_OBJC_IVAR_$_' + key
        selected.extend(line for line in aliases if line.endswith(' ' + symbol))
        declaration = re.search(r'(?m)^.*?\bvar ' + field + r'\b.*$', source)[0]
        swift.append(declaration.split('{')[0].replace('@IBOutlet ', '').replace('public private(set)', 'private(set)'))
        access = f'(({owner} *)instance)->{name}'
        touch = f'Exchange(self, {i}, nil)'
        if kind == 'id':
            typ = table[key]['sdk'].split()[0]
            # Keep the outlet independent of the text system's ownership graph.
            ctor = {'NSToolbar': 'NSToolbar(identifier: "Probe")',
                    'NSMatrix': 'NSMatrix(frame: .zero)',
                    'MyNSTextView': 'MyNSTextView(frame: .zero, textContainer: nil)'}.get(typ, typ+'()')
            objc.append(f'id {name};')
            checks.append(f'''do {{
                weak var witness: {typ}?
                autoreleasepool {{
                    let value = {ctor}
                    witness = value
                    {field} = value
                }}
                autoreleasepool {{
                    precondition(witness != nil, "{key} lost its object")
                    precondition(Exchange(self, {i}, witness) && {field} == nil, "{key}")
                }}
                precondition(witness == nil, "{key} retained its cleared object")
            }}''')
            cases.append(f'case {i}: if ({access} != value) return NO; {access} = nil; return YES;')
        elif kind == 'FrameLists':
            objc.append(f'__unsafe_unretained id {name}[500];')
            checks.append(f'''do {{
                let value = NSMutableArray()
                for j in [0, 249, 499] {{ {field}[j].object = value }}
                precondition(Exchange(self, {i}, value))
                for j in 0..<500 {{ precondition({field}[j].object == nil) }}
                weak var borrowed: NSMutableArray?
                autoreleasepool {{
                    let list = NSMutableArray()
                    borrowed = list
                    for j in [0, 249, 499] {{ {field}[j].object = list }}
                }}
                precondition(borrowed == nil, "{key} retained a viewer's list")
                // Clear borrowed addresses without loading the expired object.
                for j in [0, 249, 499] {{ {field}[j].object = nil }}
            }}''')
            cases.append(f'''case {i}:
                for (int j=0; j<500; ++j) {{
                    if ({access}[j] != ((j==0 || j==249 || j==499) ? value : nil)) return NO;
                    {access}[j] = nil;
                }}
                return YES;''')
        else:
            objc.append(f'{kind} {name};')
            if kind == 'const float *':
                checks.append(f'''do {{ var x: Float = 2.5
                    withUnsafePointer(to: &x) {{ p in {field} = p; precondition({touch} && {field} == nil) }}
                }}''')
                cases.append(f'case {i}: if (!{access} || *{access} != 2.5f) return NO; {access} = NULL; return YES;')
            else:
                assert kind in ('BOOL', 'float')
                start, end, cstart, cend = ('true', 'false', 'YES', 'NO') if kind == 'BOOL' else ('3.5', '1.25', '3.5f', '1.25f')
                checks.append(f'{field} = {start}; precondition({touch} && {field} == {end}, "{key}")')
                cases.append(f'case {i}: if ({access} != {cstart}) return NO; {access} = {cend}; return YES;')
    swift += ['@MainActor func check() {', *checks, '}', '}']
    objc.append('} @end')
objc += ['BOOL Exchange(id instance, int field, id value) { switch(field) {', *cases, '} return NO; }']
swift += ['MainActor.assumeIsolated {', 'if !IsiXVerifyLegacyFields() { exit(42) }', '_ = NSApplication.shared',
          *(f'{owner}().check()' for owner in classes), '}']
assert len(selected) == 2 * len(rows)

with tempfile.TemporaryDirectory() as path:
    work = Path(path)
    def run(*args, **opts):
        return subprocess.run(args, cwd=work, timeout=240, **opts)
    (work/'Bridge.h').write_text(f'''#import <AppKit/AppKit.h>
#import "{sources / 'LegacyPluginIvarStorage.h'}"
@interface N3MutableBezierPath: NSObject @end
bool IsiXVerifyLegacyFields(void);
BOOL Exchange(id instance, int field, id value);
''')
    (work/'main.swift').write_text('\n'.join(swift))
    (work/'Client.m').write_text('\n'.join(objc))
    run('xcrun', 'clang', '-fobjc-arc', '-c', 'Client.m', check=True)
    run('xcrun', 'clang++', '-std=c++17', '-fobjc-arc', '-c', validator, check=True)
    for mode in ('-Onone', '-O'):
        run('xcrun', 'swiftc', '-swift-version', '5', mode, '-module-name', 'Horos',
            '-import-objc-header', 'Bridge.h', '-c', 'main.swift', check=True)
        for wrong in (False, True):
            lines = selected.copy()
            if wrong:
                first, second = (table['CPRController.'+view+'TransverseView']['symbol'] for view in ('bottom', 'top'))
                lines = [line.replace(first, second) for line in lines]
            linker = [arg for line in lines for token in line.split() for arg in ('-Xlinker', token)]
            run('xcrun', 'swiftc', 'main.o', 'Client.o', 'Fields.o', *linker,
                '-Xlinker', '-dead_strip', '-lc++', '-o', 'check', check=True)
            result = run('./check', capture_output=True, text=True)
            if result.returncode != (42 if wrong else 0) or (wrong and 'bottomTransverseView' not in result.stderr):
                raise SystemExit(f'FAIL {mode} wrong={wrong} exit={result.returncode}: {result.stderr[-1600:]}')
        print(f'PASS {mode}: {len(rows)} SDK fields read and written, mismatched offset rejected before access')
