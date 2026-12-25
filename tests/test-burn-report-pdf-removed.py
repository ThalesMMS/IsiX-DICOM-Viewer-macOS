#!/usr/bin/env python3
"""The burner removes the report PDF it had converted in the temporary folder.

reportPDFInTmp() leaves the PDF it returns for the caller to remove. The burner
copies it onto the medium, or copies the original report when the conversion
gave nothing, and in either case the temporary PDF must not stay behind: every
study burned with a report used to leave one in $TMPDIR.

Reads the report block of BurnerWindowController.swift: after the copy, on both
branches, the path reportPDFInTmp() returned is removed.

The document here of a shared database's report may be older than the one of the
other computer: the burn takes the SR of those, chosen on the main thread, and
when that fails it leaves the report out instead of copying the document here. One
edited here that the other computer does not have is what the burn takes: the
burn's context learns of it (test-shared-report-after-index-update.py).
"""
import pathlib
import re
import sys

root = pathlib.Path(__file__).resolve().parent.parent
swift = (root / 'Horos/Sources/BurnerWindowController.swift').read_text()

start = swift.index('pdfPath = try study.reportPDFInTmp(fromItsSR: fromItsSR)')
end = swift.index('if self.cancelled {', start)
block = swift[start:end]

copy = block.index('manager.copyItem(atPath: pdfPath,')
removal = re.search(r'if let pdfPath \{ try\? manager\.removeItem\(atPath: pdfPath\) \}', block)
if removal is None:
    sys.exit('the burner must remove the temporary report PDF:\n' + block)
deferred = block.rfind('defer {', 0, removal.start())
if deferred < 0 or removal.start() > copy:
    sys.exit('cleanup must be deferred before the throwing copy')
# Outside the if/else, so the fallback copy of the original report removes it too.
def depth(text):
    return text.count('{') - text.count('}')
branch = block.index('if let pdfPath, !pdfPath.isEmpty')
if deferred >= branch or depth(block[:deferred]) != depth(block[:branch]) or depth(block[deferred:removal.start()]) != 1:
    sys.exit('the cleanup must cover both branches and copy failures')
failure = block[block.index('} catch {'):]
if 'if fromItsSR { throw error }' not in failure[:failure.index('NSLog(')]:
    sys.exit('the document here is burned in place of the one that could not be brought')
if 'let fromItsSR = job.openedReports.rowsConvertingTheirSR.contains(study.objectID)' not in swift or \
        'openedReports: options.addsReports ? browserWindow?.browser.reports.openedSharedReports(for: images)' not in swift:
    sys.exit('the burn does not know which reports the other computer may have changed')
# On the queue of its context, before anything reads the report of a study.
queue = swift.index('DICOMFolderExport.perform(on: readers[...]) {')
associated = swift.find('for reader in readers { job.openedReports.associateEditedDocuments(in: reader) }')
if not queue < associated < swift.index('self.prepareContent(job, files: files', queue):
    sys.exit('the burn does not take the documents edited here that the other computer does not have')
print('burner: temporary report PDF removed after the copy')
