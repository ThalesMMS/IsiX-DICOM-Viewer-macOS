#!/usr/bin/env python3
"""The UI and portal ask the chosen local databases and keep origin visible.

The browser's search and federated query methods are Swift
(BrowserController+Plugins.swift, exported to Objective-C under their
selectors), and hand the query to FederatedStudySearch.swift; the study
list's refresh, which asks the chosen databases for a UI search, is Swift too
(StudyListContent.swift), and so are the list's cells (StudyListCellStyler.swift).
"""
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
from sources import source_text

root = Path(__file__).resolve().parents[1]
failures = []

def read(path):
    return (root / path).read_bytes().decode('latin1')

study_list = source_text('StudyListContent')
cells = source_text('StudyListCellStyler')
federated = source_text('FederatedStudySearch')
# The Sources list (SourceList.swift) draws the boxes; the helper of the
# former category keeps the selector.
sources = source_text('BrowserController+Sources') + source_text('SourceList')
portal = source_text('WebPortalConnection+Data')
response = source_text('WebPortalResponse')
# The Plugins block of BrowserController is Swift.
plugins = source_text('BrowserController+Plugins')
main = (root / 'Horos/Resources/WebServicesHTML/English/main.html').read_text()
listing = (root / 'Horos/Resources/WebServicesHTML/English/studyList.html').read_text()
project = (root / 'Horos.xcodeproj/project.pbxproj').read_text()
swift = (root / 'Horos/Sources/FederatedSearch.swift').read_text()

checks = [
    ('class' in swift and 'HorosFederatedSearch' in swift, 'Swift federated search is the new component'),
    ('@objc(federatedStudiesMatchingPredicate:excludingDatabasePath:applyingUser:)' in plugins,
     'the browser publishes the aggregate query'),
    ('guard filterPredicate != nil, let local = list else' in study_list
     and 'FederatedStudySearch(source: .process).found(matching: predicate,' in study_list,
     'only a text search asks the chosen databases, with the complete list predicate'),
    # A database opened for a path is kept by nobody else, and its studies
    # lose their context with it: the search hands the databases over with
    # the studies, and the list holds those of the rows it has.
    ('origins.append(reading)' in federated and 'origins: &searchedOrigins' in study_list
     and 'private var federatedOrigins: [DicomDatabase] = []' in study_list
     and 'federatedOrigins = FederatedListOrigins.kept(rows: held' in study_list
     and 'withExtendedLifetime(previousOrigins)' in study_list,
     'the study list keeps open the databases of the rows a search added, until a refresh lists none of them'),
    ('database.assignedName == nil, let name = FederatedSearch.name(ofSourceAtPath: sourcePath, in: listed)' in federated,
     'a database the search is the first to open takes the name the Sources list shows'),
    ('FederatedSearch.displayName(name as? String,' in federated and 'FederatedStudySearch.listName(' in cells,
     'the study list shows origin for a foreign hit'),
    ('FederatedStudySearch(source:' in plugins and 'DicomDatabase(atPath: sourcePath)' in federated,
     'the browser asks the other databases through FederatedStudySearch'),
    (' / Federated: %@' in plugins, 'the status line names the chosen databases'),
    ('toggleFederatedSearch:' in sources, 'each local source can be opted in'),
    ('Include in federated search' in sources, 'the checkbox states the permission'),
    ('isFederatedXID(xid' in portal, 'the portal resolves a study back to its origin'),
    ('federatedStudies(matching: browsePredicate' in portal, 'a portal search aggregates chosen databases'),
    ('forKey: "origin"' in portal, 'JSON keeps the origin'),
    ('federatedOrigin' in response, 'HTML can print the origin'),
    ('federatedPermission' in response, 'HTML can print the permission'),
    ('Info.hasFederatedSources' in main, 'the portal search page lists chosen databases'),
    ('Study.federatedOrigin' in listing, 'the study list shows origin next to a homonym'),
    ('FederatedSearch.swift in Sources' in project and 'FederatedStudySearch.swift in Sources' in project,
     'the Swift files are compiled into Horos'),
]
for ok, what in checks:
    if not ok:
        failures.append(what)

if failures:
    print('FAIL')
    for item in failures:
        print(' ', item)
    raise SystemExit(1)
print('ok: UI and portal wire optional federated search with visible origin and permissions')
