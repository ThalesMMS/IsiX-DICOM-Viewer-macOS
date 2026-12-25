#!/usr/bin/env python3
"""A double click on a row of the study list opens what the database has of it.

The number of images of a structured report is 0, as it holds none: its series,
and a study that has nothing else, were taken for ones that are not on this
computer, and the double click asked a node for the patient's studies.

- A series of a report, of a PDF or of images opens, as does a study of them.
- A study without a file here is still looked for on the nodes, also when all it
  has is a series the list does not show, as the notes the application keeps; a
  study of a node is still retrieved, and a surgical record opens nothing.

-databaseDoublePressed: is compiled as it is, over doubles of the rows.

`<git revision>` as an optional argument reads the source from that revision,
the negative control.
"""
from pathlib import Path
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
path = 'Horos/Sources/BrowserController+DatabaseDragExport+Selection.swift'
text = (root / path).read_text() if len(sys.argv) < 2 else subprocess.check_output(
    ['git', '-C', str(root), 'show', f'{sys.argv[1]}:{path}']).decode()
helpers = text[text.index('/// `[object selector]` of a method returning an object'):text.index('public extension BrowserController')]
start = text.index('    @objc(databaseDoublePressed:)')
pressed = text[start:text.index('\n    }\n', start)] + '\n    }\n'

SOURCE = r'''
import AppKit
import CoreData

@objc protocol Distant { @objc optional func isDistant() -> Bool }
class DicomStudy: NSManagedObject {
    var shown: [DicomSeries] = []
    @objc var numberOfImages: NSNumber! { shown.reduce(0) { $0 + $1.numberOfImages.intValue } as NSNumber }
    @objc func isDistant() -> Bool { false }
    @objc dynamic func imageSeries() -> NSArray! { shown as NSArray }
}
class DicomSeries: NSManagedObject {
    var files = 0, images = 0
    @objc var numberOfImages: NSNumber! { images as NSNumber }
    @objc func isDistant() -> Bool { false }
    @objc func horosImages() -> NSSet! { NSSet(array: (0..<files).map { $0 as NSNumber }) }
}
class DCMTKStudyQueryNode: NSObject {
    @objc func isDistant() -> Bool { true }
    @objc func numberOfImages() -> NSNumber! { nil }
}
final class DCMTKSeriesQueryNode: DCMTKStudyQueryNode { var study: DCMTKStudyQueryNode? = DCMTKStudyQueryNode() }
final class SurgicalProcedureOutlineRow: NSObject {}
final class List: NSOutlineView {
    var row: Any?
    override var clickedRow: Int { 0 }
    override func item(atRow row: Int) -> Any? { self.row }
}
final class BrowserController: NSObject {
    let horos_databaseOutline: List? = List()
    var did = "nothing"
    func databaseOpenStudy(_ item: NSManagedObject!) { did = "opened" }
    func querySelectedStudy(_ sender: Any!) { did = "asked a node" }
    func retrieveComparativeStudy(_ study: DCMTKStudyQueryNode!, select: Bool, open: Bool) { did = "retrieved" }
}
HELPERS
extension BrowserController {
PRESSED
}

let model = NSManagedObjectModel()
let entities = [("Study", DicomStudy.self as AnyClass), ("Series", DicomSeries.self)].map { name, type in
    let made = NSEntityDescription(); made.name = name; made.managedObjectClassName = NSStringFromClass(type); return made
}
model.entities = entities
let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
context.persistentStoreCoordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
func series(files: Int, images: Int) -> DicomSeries {
    let made = DicomSeries(entity: entities[1], insertInto: context); (made.files, made.images) = (files, images); return made
}
func study(_ shown: DicomSeries...) -> DicomStudy {
    let made = DicomStudy(entity: entities[0], insertInto: context); made.shown = shown; return made
}
var failed = false
for (name, row, expected) in [
    ("a series of a report", series(files: 1, images: 0), "opened"), ("a series of a PDF", series(files: 1, images: 1), "opened"),
    ("a series of images", series(files: 3, images: 3), "opened"), ("a study of a report", study(series(files: 1, images: 0)), "opened"),
    ("a study of images", study(series(files: 2, images: 2)), "opened"), ("a series without files", series(files: 0, images: 0), "asked a node"),
    ("a study without a series shown", study(), "asked a node"), ("a study without files", study(series(files: 0, images: 0)), "asked a node"),
    ("a study of a node", DCMTKStudyQueryNode(), "retrieved"), ("a series of a node", DCMTKSeriesQueryNode(), "retrieved"),
    ("a surgical record", SurgicalProcedureOutlineRow(), "nothing")] as [(String, Any, String)] {
    let browser = BrowserController()
    browser.horos_databaseOutline!.row = row
    browser.databaseDoublePressed(browser.horos_databaseOutline)
    if browser.did != expected { print("FAIL: a double click on \(name): \(browser.did), not \(expected)"); failed = true }
}
exit(failed ? 1 : 0)
'''

with tempfile.TemporaryDirectory(prefix='isix-double-click-') as folder:
    folder = Path(folder)
    (folder / 'main.swift').write_text(SOURCE.replace('HELPERS\n', helpers).replace('PRESSED\n', pressed))
    built = subprocess.run(['xcrun', 'swiftc', '-swift-version', '5', '-suppress-warnings', str(folder / 'main.swift'), '-o', str(folder / 'rows')],
                           capture_output=True, text=True)
    if built.returncode:
        print('\n'.join(line for line in built.stderr.splitlines() if 'error:' in line) or built.stderr[-4000:])
        print('FAIL: the double click does not compile')
        sys.exit(1)
    run = subprocess.run([str(folder / 'rows')], capture_output=True, text=True, timeout=60)
print(run.stdout, end='')
if run.returncode:
    print(run.stderr[-2000:])
    sys.exit(1)
print('PASS: a double click opens a row the database has files of, a report included, and asks the nodes for the others')
