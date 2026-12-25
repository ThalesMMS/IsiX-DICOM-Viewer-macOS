#!/usr/bin/env python3
"""Exercise the indexer's post-save branch with real Core Data objects."""
from pathlib import Path
import subprocess
import tempfile

import private_tmpdir  # noqa: F401

root = Path(__file__).resolve().parents[1]
indexer = (root / 'Horos/Sources/DicomFileIndexer.swift').read_text()
start = indexer.index('if let retArray {')
release = indexer[start:indexer.index('return stopped', start)]
presets = (root / 'Modules/IsiXContracts/Sources/DICOMIngesting.swift').read_text()
document = next(line for line in presets.splitlines() if 'static let localStudyDocument =' in line)
assert 'post: false' in document and 'returned: false' in document

source = r'''
import CoreData

struct Database { let managedObjectContext: NSManagedObjectContext! }

func finish(_ database: Database, returning retArray: NSMutableArray? = nil) {
    let objectIDs: [Any]? = ["document"]
    let chunkIndex = 0, chunkRanges = [0]
    ''' + release + r'''
}

func makeContext(_ queue: NSManagedObjectContextConcurrencyType) throws -> NSManagedObjectContext {
    let record = NSEntityDescription()
    record.name = "Record"
    record.managedObjectClassName = "NSManagedObject"
    let uid = NSAttributeDescription()
    uid.name = "uid"
    uid.attributeType = .stringAttributeType
    let parent = NSRelationshipDescription()
    parent.name = "parentRecord"
    parent.destinationEntity = record
    parent.maxCount = 1
    parent.isOptional = true
    record.properties = [uid, parent]
    let model = NSManagedObjectModel()
    model.entities = [record]
    let store = NSPersistentStoreCoordinator(managedObjectModel: model)
    try store.addPersistentStore(ofType: NSInMemoryStoreType, configurationName: nil, at: nil)
    let context = NSManagedObjectContext(concurrencyType: queue)
    context.persistentStoreCoordinator = store
    return context
}

func verify(_ queue: NSManagedObjectContextConcurrencyType) throws {
    let context = try makeContext(queue)
    try context.performAndWait {
        let database = Database(managedObjectContext: context)
        func insert(_ uid: String, in parent: NSManagedObject? = nil) -> NSManagedObject {
            let row = NSEntityDescription.insertNewObject(forEntityName: "Record", into: context)
            row.setValue(uid, forKey: "uid")
            row.setValue(parent, forKey: "parentRecord")
            return row
        }
        let study = insert("study")
        let series = insert("CT", in: study)
        let files = (0..<32).map { insert("image-\($0)", in: series) }
        try context.save()
        let active = files[4].objectID
        let returned = NSMutableArray()
        finish(database, returning: returned)
        precondition(returned.firstObject as? String == "document")
        precondition(context.registeredObject(for: active) === files[4])
        if queue == .mainQueueConcurrencyType {
            for document in ["SC", "PDF"] {
                _ = insert(document, in: study)
                try context.save()
                finish(database)
                for index in [4, 8] {
                    let image = files[index]
                    precondition(context.registeredObject(for: image.objectID) === image)
                    precondition(image.value(forKeyPath: "parentRecord.uid") as? String == "CT")
                    precondition(image.value(forKeyPath: "parentRecord.parentRecord.uid") as? String == "study")
                }
            }
            // An unconditional reset would invalidate the viewer's records even
            // though looking up those exact objects again by ID would work.
            context.reset()
            precondition(files[4].managedObjectContext == nil)
            let refetched = try context.existingObject(with: active)
            precondition(refetched !== files[4] && refetched.value(forKey: "uid") as? String == "image-4")
        } else {
            _ = insert("observer", in: study)
            finish(database)
            precondition(context.hasChanges && files[4].managedObjectContext === context)
            try context.save()
            finish(database)
            precondition(files[4].managedObjectContext == nil)
        }
    }
}

try verify(.mainQueueConcurrencyType)
try verify(.privateQueueConcurrencyType)
print("PASS: viewer identities across both documents, reset control, private batch and pending edits")
'''

with tempfile.TemporaryDirectory() as directory:
    script = Path(directory) / 'main.swift'
    script.write_text(source)
    executable = Path(directory) / 'indexer'
    subprocess.run(['xcrun', 'swiftc', '-swift-version', '6', str(script), '-o', str(executable)], check=True)
    subprocess.run([str(executable), '-com.apple.CoreData.ConcurrencyDebug', '1'], check=True)
