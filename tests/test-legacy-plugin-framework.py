#!/usr/bin/env python3
"""A plugin linked against a specific framework sees the host's own class."""
import private_tmpdir  # noqa: F401
import argparse
import json
import os
from pathlib import Path
import platform
import plistlib
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--arch', choices=('arm64', 'x86_64'), default=platform.machine())
arch = parser.parse_args().arch
api = root / 'Horos/Scripts/Horos/API.sh'
host = 'Test Application'
framework = 'OsiriX.framework/Versions/A/OsiriX'
declaration = '''
#import <Foundation/Foundation.h>
@interface DCMAttributeTag : NSObject
@end
'''
definition = declaration + '''
@implementation DCMAttributeTag
@end
'''
application = definition + '''
#import <dlfcn.h>
int main(int argc, char **argv) {
    @autoreleasepool {
        void *bundle = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
        if (!bundle) { puts(dlerror()); return 1; }
        Class (*loadedClass)(void) = dlsym(bundle, "loadedClass");
        return !loadedClass || loadedClass() != DCMAttributeTag.class;
    }
}
'''
plugin = declaration + 'Class loadedClass(void) { return DCMAttributeTag.class; }\n'

with tempfile.TemporaryDirectory(prefix='legacy-sdk-') as directory:
    work = Path(directory)
    app = work / 'Test.app'
    executable = app / 'Contents/MacOS' / host
    executable.parent.mkdir(parents=True)
    identifier = 'org.test.legacy'
    (app / 'Contents/Info.plist').write_bytes(plistlib.dumps({
        'CFBundleIdentifier': identifier, 'CFBundleExecutable': host, 'CFBundlePackageType': 'APPL',
    }))
    env = dict(os.environ, TARGET_BUILD_DIR=str(app), FRAMEWORKS_FOLDER_PATH='Contents/Frameworks',
               SRCROOT=str(root), DERIVED_FILE_DIR=str(work), ARCHS=arch, EXECUTABLE_NAME=host,
               SDKROOT=subprocess.check_output(['xcrun', '--sdk', 'macosx', '--show-sdk-path'], text=True).strip(),
               PRODUCT_BUNDLE_IDENTIFIER=identifier, MACOSX_DEPLOYMENT_TARGET='15.0',
               CODE_SIGNING_ALLOWED='YES', EXPANDED_CODE_SIGN_IDENTITY='-', ISIS_BUILD_CHANNEL='github')

    def compile_source(name, source, *options):
        subprocess.run(['xcrun', 'clang', '-arch', arch, '-mmacosx-version-min=15.0', '-framework', 'Foundation',
                        '-o', name, *options, '-x', 'objective-c', '-'], text=True, input=source, check=True)

    compile_source(executable, application, '-Wl,-rpath,@executable_path/../Frameworks')
    subprocess.run(['sh', api], env=env, check=True)
    subprocess.run(['codesign', '-fs', '-', app], check=True)
    for prefix in ('@executable_path/../Frameworks', '@rpath'):
        # Only the linker sees this stand-in. The runtime must use the shipped facade.
        sdk = work / 'SDK.dylib'
        bundle = work / 'Consumer'
        compile_source(sdk, definition, '-dynamiclib', '-install_name', f'{prefix}/{framework}')
        compile_source(bundle, plugin, '-bundle', sdk)
        sdk.unlink()
        subprocess.run(['codesign', '-fs', '-', bundle], check=True)
        subprocess.run([executable, bundle], check=True)

    report = work / 'audit.json'
    subprocess.run([sys.executable, root / 'tools/audit-release-bundle.py', app, '--strict',
                    '--expect-arch', arch, '--json', report], check=True, stdout=subprocess.DEVNULL)
    binary = next(b for b in json.loads(report.read_text())['binaries'] if b['path'].endswith('/' + framework))
    if not any(link['name'] == '@executable_path/' + host and link['kind'] == 'bundle' for link in binary['links']):
        sys.exit('FAIL: the audit did not resolve the host executable in the bundle')
    subprocess.run(['sh', api], env=dict(env, ISIS_BUILD_CHANNEL='appstore'), check=True)
    if any((app / 'Contents/Frameworks').glob('*.framework')):
        sys.exit('FAIL: a compatibility framework remains in the store bundle')
    print(f'PASS: {arch} host class identity through both SDK paths, signed bundle audit and store exclusion')
