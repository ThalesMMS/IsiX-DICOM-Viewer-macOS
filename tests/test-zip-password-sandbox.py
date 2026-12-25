#!/usr/bin/env python3
"""ZIP archives with a password are made and opened inside the App Sandbox.

The App Sandbox lets no process take a terminal as its controlling one, which
/usr/bin/zip and /usr/bin/unzip need to be given a password: zip ended with 16
and unzip with 5, whatever the password, so that nothing encrypted could be
exported and an import asked for the right password for ever.

IsiXDatabase's archiver is compiled as it is and run under the profile the
system applies to sandboxed applications, which grants it its container alone.
There it makes an encrypted archive of two folders, an e-mail attachment and a
flat archive, expands them with their password to the same bytes, answers that
a wrong password is to be asked again, and opens an archive /usr/bin/zip made.
Outside, /usr/bin/unzip opens what was made inside.

`<git revision>` as an optional argument takes the archiver from that revision,
the negative control.
"""
import private_tmpdir  # noqa: F401
from pathlib import Path
import os
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
MODULE = 'Modules/IsiXDatabase/Sources/'
revision = sys.argv[1] if len(sys.argv) > 1 else None
PROFILE = '/System/Library/Sandbox/Profiles/application.sb'
PASSWORD = 'senha \u00e7\u00e3 9'

MAIN = r'''
import Foundation
let root = CommandLine.arguments[1], password = CommandLine.arguments[2]
let files = FileManager.default
var failures = 0
@MainActor func check(_ condition: Bool, _ what: String) {
    print("\(condition ? "ok  " : "FAIL") \(what)")
    if !condition { failures += 1 }
}
@MainActor func path(_ name: String) -> String { root + "/" + name }
@MainActor func opened(_ archive: String, _ password: String) -> (status: Int32, folder: String) {
    let folder = path("out-" + UUID().uuidString)
    let status = try? ProtectedZipArchiver.extract(path(archive), to: folder, password: password, in: root) { true }
    return (status ?? -1, folder)
}
check((try? files.contentsOfDirectory(atPath: CommandLine.arguments[3])) == nil, "the profile is in force: a folder outside is not listed")
let first = files.contents(atPath: path("STUDY 1/IM1")), second = files.contents(atPath: path("STUDY 2/IM1"))
let archiver = ProtectedZipArchiver()
do {
    try archiver.archive(items: [path("STUDY 1"), path("STUDY 2")], to: path("export.zip"), password: password, deletingSources: false)
    try archiver.archive(items: [path("STUDY 1")], to: path("strong.zip"), password: password, strongEncryption: true, deletingSources: false)
    try archiver.protectedAttachment(from: path("export.zip"), to: path("Images.zip"), password: password)
    try archiver.archiveFlat(files: [path("STUDY 1/IM1"), path("STUDY 2/IM1")], to: path("flat.zip"), password: password).get()
} catch {
    check(false, "an archive was not made: \(error.localizedDescription)")
}
for (archive, inside) in [("export.zip", ["STUDY 1/IM1": first, "STUDY 2/IM1": second]), ("strong.zip", ["STUDY 1/IM1": first]),
                          ("flat.zip", ["IM1": first, "IM1-2": second]), ("system.zip", ["STUDY 1/IM1": first, "STUDY 2/IM1": second])] {
    let right = opened(archive, password)
    check(right.status == 0, "\(archive) opens with its password (\(right.status))")
    check(inside.allSatisfy { $0.value != nil && files.contents(atPath: right.folder + "/" + $0.key) == $0.value }, "\(archive) gives the same bytes")
    let wrong = opened(archive, "wrong")
    check(ArchivePasswordRule.needsPasswordAgain(afterStatus: wrong.status) && !inside.contains { files.contents(atPath: wrong.folder + "/" + $0.key) == $0.value },
          "\(archive) asks again after a wrong password (\(wrong.status))")
}
let attachment = opened("Images.zip", password)
check(files.contents(atPath: attachment.folder + "/Images.zip") == files.contents(atPath: path("export.zip")) && attachment.status == 0, "the attachment holds the archive")
exit(failures == 0 ? 0 : 1)
'''


def source(name):
    if revision:
        return subprocess.check_output(['git', '-C', str(ROOT), 'show', f'{revision}:{MODULE}{name}'], text=True)
    return (ROOT / MODULE / name).read_text()


names = ['ProtectedZipArchiver.swift', 'ZipCodePageNames.swift', 'ExportRules.swift', 'StudyListRules.swift', 'ImportRules.swift']
names += ['ZipPasswordTerminal.swift', 'ZipStrongArchive.swift'] if revision else ['ZipEncryptedArchive.swift']

with tempfile.TemporaryDirectory(prefix='horos-zip-sandbox-') as directory:
    work = Path(directory).resolve()
    for name in names:
        (work / name).write_text(source(name))
    (work / 'main.swift').write_text(MAIN)
    application = work / 'Probe.app'
    application.mkdir()
    program = application / 'probe'
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', *[str(work / name) for name in names], str(work / 'main.swift'), '-o', str(program)], check=True)

    container, cache, user = work / 'container', work / 'cache', work / 'user'
    for folder in (container, cache, user):
        folder.mkdir()
    contents = {}
    for study in ('STUDY 1', 'STUDY 2'):
        (container / study).mkdir()
        contents[study] = study.encode() + os.urandom(300_000) + b'synthetic ' * 5000
        (container / study / 'IM1').write_bytes(contents[study])
    # As a tool in a shell gives the password: its accents in one character.
    subprocess.run(['/usr/bin/zip', '-q', '-r', '-P', PASSWORD, 'system.zip', 'STUDY 1', 'STUDY 2'], cwd=container, check=True)

    # Where NSTemporaryDirectory is; the application has one in its container.
    temporary = Path(subprocess.check_output(['/usr/bin/getconf', 'DARWIN_USER_TEMP_DIR'], text=True).strip()).resolve()
    parameters = {'application_bundle_id': 'test.isix.zip', 'application_container_id': 'test.isix.zip', 'application_bundle': application,
                  'application_container': container, 'application_darwin_user_dir': user, 'application_darwin_temp_dir': temporary,
                  'application_darwin_cache_dir': cache, 'HOME': work, '_HOME': work, '_USER': os.environ.get('USER', 'test'), '_UID': os.getuid()}
    command = ['/usr/bin/sandbox-exec', '-f', PROFILE]
    for name, value in parameters.items():
        command += ['-D', f'{name}={value}']
    done = subprocess.run([*command, str(program), str(container), PASSWORD, str(ROOT)], timeout=300)
    failed = done.returncode != 0

    for archive, inside in (('export.zip', 'STUDY 2/IM1'), ('flat.zip', 'IM1-2')):
        out = work / ('outside-' + archive)
        # The archives made here have always had the letters of the password decomposed.
        decomposed = subprocess.run(['/usr/bin/iconv', '-f', 'UTF-8', '-t', 'UTF-8-MAC'], input=PASSWORD.encode(), capture_output=True, check=True).stdout
        unzip = subprocess.run([b'/usr/bin/unzip', b'-qq', b'-P', decomposed, b'-d', str(out).encode(), str(container / archive).encode()], stdin=subprocess.DEVNULL)
        same = unzip.returncode == 0 and (out / inside).read_bytes() == contents['STUDY 2']
        print(f'{"ok  " if same else "FAIL"} /usr/bin/unzip opens {archive} ({unzip.returncode})')
        failed = failed or not same

if failed:
    print('FAIL: archives with a password in the App Sandbox')
    sys.exit(1)
print('PASS: in the App Sandbox archives with a password are made and opened, a wrong one is asked again, and /usr/bin/zip and unzip exchange archives with it')
