#!/usr/bin/env python3
"""The portal's WADO movies and unknown albums.

- A WADO video/mpeg request has no xid, so every series wrote its movie to the
  same "(null)-WADOMpeg-<frames>" file; and the characters a file name cannot
  hold were removed from the whole path, slashes included, so the movie landed
  in the process's working directory. The name is now the series and the size
  asked for, and only the name is cleaned before it joins the portal's
  temporary folder.
- /studyList and /studyList.json with an album the database does not have
  failed with a 500; they answer 404, before building the list.
- A movie and the archive of a study were read whole into memory, the movie for
  each range a player asks. They are mapped: the function that reads them,
  compiled as it is, gives the bytes of a file that is removed meanwhile, whole
  and in ranges, without its size in memory. A movie asked with a size is not
  made again when it is there, and the size is limited before the file is named;
  test-web-portal-wado-page.py makes the movies.

Checked in the sources. `<git revision>` as an optional argument reads them from
that revision, the negative control.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None
path = 'Horos/Sources/WebPortalConnection+Data.swift'
if revision:
    source = subprocess.check_output(['git', '-C', str(root), 'show', f'{revision}:{path}']).decode()
else:
    source = (root / path).read_text()
code = '\n'.join(line.split('//')[0] for line in source.split('\n'))


def block(text, start, end):
    at = text.find(start)
    return text[at:text.find(end, at)] if at >= 0 else ''


failures = []
wado = block(code, 'objcIsEqualToString(contentType, "video/mpeg")', 'self.makeMovie(dict)')
if not wado:
    failures.append('the WADO video/mpeg branch is not where it was')
else:
    if 'parameter("xid")' in wado:
        failures.append('the WADO movie is still named after the xid, which a WADO request does not have')
    if not re.search(r'WADOMpeg-%d-%dx%d', wado):
        failures.append('the WADO movie name does not carry the size asked for')
    clean = re.search(r'objcReplaceNotAdmitted\((\w+)\)', wado)
    joined = re.search(r'appendingPathComponent\((\w+) as String\)', wado)
    if not clean or not joined or clean.group(1) != joined.group(1) or clean.start() > joined.start():
        failures.append('the WADO movie path is cleaned as a whole, not only its name')

for route in ('studyListPage()', 'processStudyListJson()'):
    body = block(code, f'func {route}', 'studyList_requestedStudies(')
    if 'studyList_requestsUnknownAlbum()' not in body or 'setStatusCode(404)' not in body:
        failures.append(f'{route} does not answer 404 for an unknown album before listing')
check = block(code, 'func studyList_requestsUnknownAlbum', '\n    }\n')
if check and 'as AnyObject).value(forKey:' in check:
    failures.append('the album check reads names through AnyObject, whose double optional never casts to String')

reader = block(source, 'private func portalFileToSend(', '\n}\n')
for name, route in (('a movie of the pages', block(code, 'func movieData(', '\n    }\n')), ('an archive', block(code, 'func archivedFiles(', '\n    }\n')),
                    ('a WADO movie', block(code, 'try self.makeMovie(dict)', 'portalMovieContentType'))):
    if 'portalFileToSend(' not in route:
        failures.append(f'{name} is read whole into memory')
if re.search(r'fileExists\(atPath: outFile! as String\) \|\|', block(code, 'func makeMovie(', '\n    }\n')):
    failures.append('a movie that is there is made again')
if not 0 <= wado.find('WADORequestRules.movieSize(') < wado.find('WADOMpeg-') or 'value: size.rows' not in wado or 'value: size.columns' not in wado:
    failures.append('the size of a WADO movie is not limited before its file is named')

PROBE = r"""
import Foundation
READER
}
func footprint() -> Int {
    var info = task_vm_info_data_t(), count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
    precondition(result == KERN_SUCCESS)
    return Int(info.phys_footprint)
}
let path = CommandLine.arguments[1], size = 64 << 20, piece = 1 << 20
func expected(_ index: Int) -> Data { Data(repeating: UInt8(index * 7 % 251), count: piece) }
FileManager.default.createFile(atPath: path, contents: nil)
let handle = FileHandle(forWritingAtPath: path)!
for index in 0..<(size / piece) { autoreleasepool { handle.write(expected(index)) } }
try handle.close()
let before = footprint()
// As the response keeps it.
let body = try portalFileToSend(path) as NSData
try FileManager.default.removeItem(atPath: path)
precondition(body.length == size)
for index in 0..<(size / piece) {
    autoreleasepool { precondition((body as Data).subdata(in: index * piece ..< (index + 1) * piece) == expected(index), "piece \(index) is another") }
}
precondition((body as Data).subdata(in: piece - 1 ..< piece + 1) == expected(0).suffix(1) + expected(1).prefix(1))
print((footprint() - before) >> 20)
do { _ = try portalFileToSend(path); fatalError("a file that is not there is answered") } catch {}
"""
if reader:
    # Where the portal keeps them: a file of a removable volume is not mapped.
    temporary = subprocess.check_output(['getconf', 'DARWIN_USER_TEMP_DIR'], text=True).strip()
    with tempfile.TemporaryDirectory(prefix='portal-file-', dir=temporary) as tmp:
        work = Path(tmp)
        (work / 'main.swift').write_text(PROBE.replace('READER', reader))
        subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', str(work / 'main.swift'), '-o', str(work / 'probe')], check=True)
        run = subprocess.run([str(work / 'probe'), str(work / 'file')], capture_output=True, text=True, timeout=120)
        if run.returncode:
            failures.append(f'a file to send is not answered as it is: {run.stderr[-500:]}')
        elif int(run.stdout) > 16:
            failures.append(f'a file of 64 MB takes {run.stdout.strip()} MB of memory')

for failure in failures:
    print('FAIL:', failure)
if failures:
    sys.exit(1)
print('PASS: WADO movies are named per series and size inside the portal folder; unknown albums answer 404; movies and archives are sent from the disk')
