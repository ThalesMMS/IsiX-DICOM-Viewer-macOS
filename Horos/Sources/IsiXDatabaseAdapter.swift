//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import AppKit
import IsiXDatabase
import IsiXDICOMDataset
import IsiXDICOMFile
import IsiXImaging
@_spi(IsiXHost) import IsiXPluginKit
import IsiXSegmentation

/// The local database as plugins of API version 1 reach it: the active local
/// DicomDatabase, read and changed on its main context. Plugins get copies
/// (IsiXStudy, IsiXSeries, IsiXDatabaseImage, IsiXAlbum); no managed object
/// crosses to them. A change is checked by the rules of IsiXDatabase
/// (PluginDatabaseEdits, PluginAlbumRules) before anything is set, goes
/// through the objects' own setters, as the user's edits do, and is saved;
/// a refused value changes nothing.
extension IsiXPluginHost: IsiXDatabaseBackend, IsiXLocalImageBackend {

    // MARK: records

    private func database() throws -> DicomDatabase {
        guard let database = BrowserDatabaseSource.process.activeLocalDatabase else { throw IsiXPluginError.noDatabase }
        return database
    }

    private static func comments(_ object: NSManagedObject) -> [String] {
        PluginDatabaseEdits.commentKeys.map { (object.value(forKey: $0) as? String) ?? "" }
    }

    /// The study, or its series with this UID, as the plugin gives it back.
    private static func recordID(_ study: DicomStudy, series uid: String? = nil) -> IsiXDatabaseRecordID? {
        let id = study.objectID
        return id.isTemporaryID ? nil : IsiXDatabaseRecordID(study: id.uriRepresentation().absoluteString, series: uid)
    }

    static func study(_ study: DicomStudy) -> IsiXStudy? {
        guard let uid = study.studyInstanceUID, !uid.isEmpty else { return nil }
        let series = (study.series as NSSet?)?.allObjects.compactMap { $0 as? DicomSeries } ?? []
        let modalities = Array(Set(series.compactMap(\.modality).filter { !$0.isEmpty })).sorted()
        var record = IsiXStudy(studyInstanceUID: uid, patientID: study.patientID, patientName: study.name,
                               studyDescription: study.studyName, studyDate: study.date,
                               modalities: modalities.isEmpty ? (study.modality.map { [$0] } ?? []) : modalities,
                               seriesCount: series.count)
        record.accessionNumber = study.accessionNumber
        record.studyID = study.id
        record.patientBirthDate = study.dateOfBirth
        record.patientSex = study.patientSex
        record.referringPhysician = study.referringPhysician
        record.performingPhysician = study.performingPhysician
        record.institutionName = study.institutionName
        record.dateAdded = study.dateAdded
        // Not `numberOfImages`: negative where there are frames, and 0 until
        // counted again after an edit.
        record.imageCount = study.noFiles()?.intValue ?? 0
        record.comments = comments(study)
        record.state = study.stateText?.intValue ?? 0
        record.report = study.reportURL.flatMap { $0.isEmpty ? nil : $0 }
        record.isLocked = study.lockedStudy?.boolValue ?? false
        record.databaseID = recordID(study)
        return record
    }

    private static func seriesUID(_ series: DicomSeries) -> String? {
        series.seriesDICOMUID ?? series.seriesInstanceUID
    }

    private static func series(_ series: DicomSeries, study uid: String) -> IsiXSeries? {
        guard let seriesUID = seriesUID(series) else { return nil }
        var record = IsiXSeries(seriesInstanceUID: seriesUID, studyInstanceUID: uid,
                                seriesDescription: series.seriesDescription ?? series.name, modality: series.modality,
                                seriesNumber: series.id?.intValue, imageCount: series.noFiles()?.intValue ?? 0)
        record.seriesDate = series.date
        record.sopClassUID = series.seriesSOPClassUID
        record.comments = comments(series)
        record.state = series.stateText?.intValue ?? 0
        record.databaseID = series.study.flatMap { recordID($0, series: seriesUID) }
        record.databaseKey = series.objectID.isTemporaryID ? nil : series.objectID.uriRepresentation().absoluteString
        return record
    }

    private static func series(_ series: DicomSeries) -> IsiXSeries? {
        guard let uid = series.study?.studyInstanceUID else { return nil }
        return Self.series(series, study: uid)
    }

    static func image(_ image: DicomImage) -> IsiXDatabaseImage? {
        guard let sop = image.sopInstanceUID(), let series = image.series, let seriesUID = seriesUID(series),
              let studyUID = series.study?.studyInstanceUID else { return nil }
        return IsiXDatabaseImage(sopInstanceUID: sop, seriesInstanceUID: seriesUID, studyInstanceUID: studyUID,
                                 instanceNumber: image.instanceNumber?.intValue, frame: image.frameID?.intValue ?? 0,
                                 numberOfFrames: max(image.numberOfFrames?.intValue ?? 1, 1),
                                 file: image.completePath().map { URL(fileURLWithPath: $0) }, modality: image.modality,
                                 columns: image.width()?.intValue ?? 0, rows: image.height()?.intValue ?? 0,
                                 sliceLocation: image.sliceLocation?.doubleValue, isKeyImage: image.isKeyImage()?.boolValue ?? false,
                                 comments: comments(image), date: image.date)
    }

    private static func album(_ album: DicomAlbum, studyCount: Int) -> IsiXAlbum {
        IsiXAlbum(name: album.name ?? "", isSmart: album.smartAlbum?.boolValue ?? false, studyCount: studyCount)
    }

    // MARK: fetching

    private func fetch(_ entity: String, _ predicate: NSPredicate) throws -> [NSManagedObject] {
        ((try database().objects(forEntity: entity, predicate: predicate) as NSArray?) ?? []).compactMap { $0 as? NSManagedObject }
    }

    /// The database's studies with this UID: files of one study that name
    /// different patients are kept as a study of each.
    private func fetchStudies(_ uid: String) throws -> [DicomStudy] {
        try fetch(DicomDatabaseStudyEntityName, NSPredicate(format: "studyInstanceUID == %@", uid)).compactMap { $0 as? DicomStudy }
    }

    private func fetchStudy(_ uid: String) throws -> DicomStudy? {
        try fetchStudies(uid).first
    }

    /// The study a record was read from; `what` names the record.
    private func fetchStudy(_ id: IsiXDatabaseRecordID, _ what: String) throws -> DicomStudy {
        guard let context = try database().managedObjectContext, let uri = URL(string: id.study),
              let objectID = context.persistentStoreCoordinator?.managedObjectID(forURIRepresentation: uri),
              let study = (try? context.existingObject(with: objectID)) as? DicomStudy else { throw IsiXPluginError.notFound(what) }
        return study
    }

    /// The database's series `id` names: the one with this key
    /// (`IsiXSeries.databaseKey`), or those of this DICOM series, which the
    /// database may have split in several.
    private func fetchSeries(_ uid: String) throws -> [DicomSeries] {
        // The address of the row. The identifier the import groups a series
        // under is not enough: the localizers of every study have the same.
        if uid.hasPrefix("x-coredata:") {
            guard let context = try database().managedObjectContext, let uri = URL(string: uid),
                  let objectID = context.persistentStoreCoordinator?.managedObjectID(forURIRepresentation: uri) else { return [] }
            return ((try? context.existingObject(with: objectID)) as? DicomSeries).map { [$0] } ?? []
        }
        return try fetch(DicomDatabaseSeriesEntityName, NSPredicate(format: "seriesDICOMUID == %@ OR (seriesDICOMUID == nil AND seriesInstanceUID == %@)", uid, uid))
            .compactMap { $0 as? DicomSeries }
    }

    /// The one series `id` names, for what works on a single one: choosing
    /// among the echoes of a series the database split would show the wrong
    /// one without a word.
    private func oneSeries(_ id: String) throws -> DicomSeries {
        let found = try fetchSeries(id)
        guard let series = found.first else { throw IsiXPluginError.notFound("series \(id)") }
        guard found.count == 1 else {
            throw IsiXPluginError.invalidValue("The database has \(found.count) series with the Series Instance UID \(id): it keeps apart the echoes or the phases of one series, and two studies can have the same UIDs. Name the one meant by its databaseKey.")
        }
        return series
    }

    private func fetchImages(_ sop: String) throws -> [DicomImage] {
        try fetchImages([sop])[sop] ?? []
    }

    /// The images with each of these SOP Instance UIDs; none for a UID the
    /// database lacks. The attribute has no index, so a search reads the whole
    /// table of images: many UIDs are looked for together, never one by one.
    private func fetchImages(_ sops: [String]) throws -> [String: [DicomImage]] {
        var found: [String: [DicomImage]] = [:]
        let wanted = Set(sops), encoded = wanted.compactMap { DicomImage.sopInstanceUIDEncode($0) }
        for start in stride(from: 0, to: encoded.count, by: 500) {
            let batch = Array(encoded[start..<min(start + 500, encoded.count)])
            for case let image as DicomImage in try fetch(DicomDatabaseImageEntityName, SOPInstanceSearch.images(encoded: batch)) {
                if let sop = image.sopInstanceUID(), wanted.contains(sop) { found[sop, default: []].append(image) }
            }
        }
        return found
    }

    /// In the order of DicomSeries.sortedImages, the viewer's: the sort
    /// descriptors of a series, which leave no two images alike and are the
    /// same for the parts the database split one in, then file by file
    /// (DicomSeries.fileByFile). The images come from a set, and their numbers
    /// alone would leave those that share one in another order on every call.
    private static func sortedImages(_ images: [DicomImage]) -> [DicomImage] {
        guard let descriptors = images.lazy.compactMap({ $0.series }).first?.sortDescriptorsForImages() as? [NSSortDescriptor] else { return images }
        let sorted = (images as NSArray).sortedArray(using: descriptors)
        return (DicomSeries.fileByFile(sorted) as? [DicomImage]) ?? images
    }

    private func albumObjects() throws -> [DicomAlbum] {
        ((try database().albums() as NSArray?) ?? []).compactMap { $0 as? DicomAlbum }
    }

    private func album(named name: String) throws -> DicomAlbum {
        guard let album = try albumObjects().first(where: { $0.name == name }) else { throw IsiXPluginError.notFound("album named \(name)") }
        return album
    }

    private func studies(of album: DicomAlbum) throws -> [DicomStudy] {
        if album.smartAlbum?.boolValue ?? false {
            guard let predicate = DicomDatabase.predicate(forSmartAlbumFilter: album.predicateString) else { return [] }
            return try fetch(DicomDatabaseStudyEntityName, predicate).compactMap { $0 as? DicomStudy }
        }
        return ((album.studies as NSSet?)?.allObjects ?? []).compactMap { $0 as? DicomStudy }
    }

    /// How many studies the album has. The store counts those of a smart
    /// album: reading each study just to count them takes as long as listing them.
    private func studyCount(of album: DicomAlbum) throws -> Int {
        guard album.smartAlbum?.boolValue ?? false else { return try studies(of: album).count }
        guard let predicate = DicomDatabase.predicate(forSmartAlbumFilter: album.predicateString) else { return 0 }
        let count = Int(bitPattern: try database().countObjects(forEntity: DicomDatabaseStudyEntityName, predicate: predicate))
        // A rule the store refuses selects no study, as in studies(of:).
        return count == NSNotFound ? 0 : count
    }

    /// The plugin API's error for a refusal of the database's rules.
    private static func refusal(_ error: any Error) -> any Error {
        switch error as? PluginDatabaseRefusal {
        case .invalid(let reason): return IsiXPluginError.invalidValue(reason)
        case .notFound(let what): return IsiXPluginError.notFound(what)
        case nil: return error
        }
    }

    /// Saves the main context; a failure is thrown.
    private func save(_ database: DicomDatabase) throws {
        var error: NSError?
        guard database.save(&error) else {
            throw IsiXPluginError.hostFailure("The database could not be saved: \(error?.localizedDescription ?? "unknown error").")
        }
    }

    /// Applies checked values to the objects, saving after each.
    private func apply(_ values: [String: Any?], to objects: [NSManagedObject]) throws {
        let database = try database()
        for object in objects {
            try PluginDatabaseEdits.apply(values, to: object) { try save(database) }
        }
    }

    // MARK: IsiXDatabaseBackend: reading

    func databaseInfo() throws -> IsiXDatabaseInfo {
        let database = try database()
        guard let path = database.baseDirPath else { throw IsiXPluginError.noDatabase }
        return IsiXDatabaseInfo(name: database.name ?? path, identifier: URL(fileURLWithPath: path).standardizedFileURL.path,
                                isDefault: database === BrowserDatabaseSource.process.processGraph.defaultDatabase)
    }

    func databaseSelection() throws -> IsiXDatabaseSelection {
        _ = try database()
        let selection = BrowserDatabaseSource.process.processGraph.currentBrowser?.databaseSelection() ?? []
        var studies: [IsiXStudy] = [], series: [IsiXSeries] = []
        for item in selection {
            if let study = item as? DicomStudy, let record = Self.study(study),
               !studies.contains(where: { $0.databaseID == record.databaseID && $0.studyInstanceUID == record.studyInstanceUID }) {
                studies.append(record)
            } else if let item = item as? DicomSeries, let record = Self.series(item), !series.contains(where: {
                // Two parts of one series are two selected; a series not saved yet has no key.
                $0.databaseKey == record.databaseKey && $0.databaseID == record.databaseID && $0.seriesInstanceUID == record.seriesInstanceUID
            }) {
                series.append(record)
            }
        }
        return IsiXDatabaseSelection(studies: studies, series: series)
    }

    func studies(matching query: IsiXStudyQuery) throws -> [IsiXStudy] {
        let search = PluginStudyQuery(studyInstanceUID: query.studyInstanceUID, patientID: query.patientID,
                                      patientName: query.patientName, accessionNumber: query.accessionNumber,
                                      studyDescription: query.studyDescription, modality: query.modality, comment: query.comment,
                                      dateFrom: query.studyDateFrom, dateTo: query.studyDateTo, state: query.state, limit: query.limit)
        let request: NSFetchRequest<NSManagedObject>
        do { request = try search.fetchRequest() } catch { throw Self.refusal(error) }
        guard let context = try database().managedObjectContext else { throw IsiXPluginError.noDatabase }
        do {
            return try PluginStudyQuery.studies(request, in: context).compactMap { ($0 as? DicomStudy).flatMap(Self.study) }
        } catch {
            throw IsiXPluginError.hostFailure("The database could not be searched: \(error.localizedDescription)")
        }
    }

    func seriesRecords(inStudy studyInstanceUID: String) throws -> [IsiXSeries] {
        Self.seriesRecords(of: try fetchStudies(studyInstanceUID), uid: studyInstanceUID)
    }

    func seriesRecords(of study: IsiXStudy) throws -> [IsiXSeries] {
        guard let id = study.databaseID else { return try seriesRecords(inStudy: study.studyInstanceUID) }
        return Self.seriesRecords(of: [try fetchStudy(id, "study \(study.studyInstanceUID)")], uid: study.studyInstanceUID)
    }

    private static func seriesRecords(of studies: [DicomStudy], uid: String) -> [IsiXSeries] {
        studies.flatMap { (($0.series as NSSet?)?.allObjects ?? []).compactMap { $0 as? DicomSeries } }
            .compactMap { Self.series($0, study: uid) }
            .sorted { ($0.seriesNumber ?? 0, $0.seriesInstanceUID) < ($1.seriesNumber ?? 0, $1.seriesInstanceUID) }
    }

    func seriesRecord(withInstanceUID uid: String) throws -> IsiXSeries? {
        try fetchSeries(uid).lazy.compactMap(Self.series).first
    }

    func images(inSeries seriesInstanceUID: String) throws -> [IsiXDatabaseImage] {
        Self.images(of: try fetchSeries(seriesInstanceUID))
    }

    /// Every part the database keeps of the series in its study, and none of
    /// another study whose files have the same UIDs.
    func images(of series: IsiXSeries) throws -> [IsiXDatabaseImage] {
        guard let id = series.databaseID else { return try images(inSeries: series.seriesInstanceUID) }
        let study = try fetchStudy(id, "series \(series.seriesInstanceUID)")
        return Self.images(of: ((study.series as NSSet?)?.allObjects ?? []).compactMap { $0 as? DicomSeries }
            .filter { Self.seriesUID($0) == id.series })
    }

    private static func images(of series: [DicomSeries]) -> [IsiXDatabaseImage] {
        sortedImages(series.flatMap { (($0.images as NSSet?)?.allObjects ?? []).compactMap { $0 as? DicomImage } }).compactMap(image)
    }

    func images(withSOPInstanceUID uid: String) throws -> [IsiXDatabaseImage] {
        Self.sortedImages(try fetchImages(uid)).compactMap(Self.image)
    }

    /// The same for several UIDs, by UID.
    func images(withSOPInstanceUIDs uids: [String]) throws -> [String: [IsiXDatabaseImage]] {
        try fetchImages(uids).mapValues { Self.sortedImages($0).compactMap(Self.image) }
    }

    func readLocalImage(_ record: IsiXDatabaseImage, slice: Int) throws -> IsiXImage {
        // Never decode a caller-provided path. Resolve the exact database
        // object again and refuse ambiguous frames or substituted files.
        let candidates = try fetchImages(record.sopInstanceUID).filter {
            ($0.frameID?.intValue ?? 0) == record.frame && Self.image($0) == record
        }
        guard candidates.count == 1, let row = candidates.first, let series = row.series,
              slice >= 0, record.frame >= 0, record.frame < record.numberOfFrames,
              (1...16384).contains(record.columns), (1...16384).contains(record.rows),
              record.columns * record.rows <= 25_000_000,
              let path = row.completePath(withDownload: false), RemoteDicomDatabase.database(of: row) == nil else {
            throw IsiXPluginError.notFound("Local image")
        }
        let info = try URL(fileURLWithPath: path).resourceValues(forKeys: [
            .volumeIsLocalKey, .isRegularFileKey, .isUbiquitousItemKey, .isSymbolicLinkKey
        ])
        guard info.volumeIsLocal == true, info.isRegularFile == true,
              info.isUbiquitousItem != true, info.isSymbolicLink != true else {
            throw IsiXPluginError.notFound("Local image")
        }
        return try autoreleasepool {
            var matches = false
            let exception = HorosObjCException.caught {
                guard let header = DCMObject.object(contentsOfFile: path, decodingPixelData: false, lastGroup: 0x0028) else { return }
                matches = header.attributeValue(withName: "StudyInstanceUID") as? String == record.studyInstanceUID &&
                    header.attributeValue(withName: "SeriesInstanceUID") as? String == record.seriesInstanceUID &&
                    header.attributeValue(withName: "SOPInstanceUID") as? String == record.sopInstanceUID
            }
            guard exception == nil, matches,
                  let pix = DCMPix(path: path, 0, 1, nil, record.frame, series.id?.intValue ?? 0, isBonjour: false, imageObj: row)
            else { throw IsiXPluginError.hostFailure("Image identity changed.") }
            pix.checkLoad()
            guard pix.isLoaded(), pix.missingPixelsReason == nil, pix.loadedFileMatchesDisk(),
                  Int(pix.pwidth) == record.columns, Int(pix.pheight) == record.rows else {
                throw IsiXPluginError.hostFailure("The local frame could not be decoded.")
            }
            return IsiXImage(version: .init(viewer: .init(rawValue: UUID()), slice: slice, phase: 0, token: 0),
                             geometry: IsiXViewerAdapter.geometry(of: pix),
                             attributes: IsiXViewerAdapter.attributes(of: pix, series: series, study: record.studyInstanceUID),
                             pixels: try IsiXViewerAdapter.copiedPixels(of: pix))
        }
    }

    func albums() throws -> [IsiXAlbum] {
        try albumObjects().map { Self.album($0, studyCount: try studyCount(of: $0)) }
    }

    func studies(inAlbum name: String) throws -> [IsiXStudy] {
        try studies(of: album(named: name)).compactMap(Self.study)
            .sorted { ($0.studyDate ?? .distantPast, $0.studyInstanceUID) > ($1.studyDate ?? .distantPast, $1.studyInstanceUID) }
    }

    func openViewer(forSeries seriesInstanceUID: String) throws -> (any IsiXViewerBackend)? {
        let series = try oneSeries(seriesInstanceUID)
        guard let browser = BrowserDatabaseSource.process.processGraph.currentBrowser else { throw IsiXPluginError.noDatabase }
        guard let viewer = browser.loadSeries(series, nil, true, keyImagesOnly: false) else { return nil }
        browser.viewerOpener.tileOrShowViewers()
        let adapter = IsiXViewerAdapter(viewer: viewer, identities: identities)
        return adapter.isOpen ? adapter : nil
    }

    /// The series together in the 4D player, each a phase, in the order
    /// given, as the database window's "Open as 4D" puts its selection. What
    /// that command asks the user in an alert is answered here as an error,
    /// before anything opens, and the sub-series sheet is not shown: cutting
    /// one series would leave the phases of different lengths.
    func open4DViewer(forSeries seriesInstanceUIDs: [String]) throws -> (any IsiXViewerBackend)? {
        guard let browser = BrowserDatabaseSource.process.processGraph.currentBrowser else { throw IsiXPluginError.noDatabase }
        let phases = try seriesInstanceUIDs.map(oneSeries)
        // The kit refuses a name given twice; a series has two, its UID and its key.
        guard Set(phases.map(\.objectID)).count == phases.count else {
            throw IsiXPluginError.invalidValue("A series is named more than once, by its UID and by its databaseKey.")
        }
        let lists: [[Any]] = phases.map { browser.childrenArray($0) ?? [] }
        let sizes = lists.map { $0.compactMap { $0 as? DicomImage }.map {
            FourDSeriesSelection.ImageSize(columns: $0.width()?.intValue ?? 0, rows: $0.height()?.intValue ?? 0)
        } }
        switch FourDSeriesSelection.check(sizes, maximum: Int(MAX4D)) {
        case .accepted:
            break
        case .tooFewSeries:
            throw IsiXPluginError.invalidValue("A 4D viewer needs at least two series.")
        case .tooManySeries:
            throw IsiXPluginError.invalidValue("A 4D viewer takes at most \(MAX4D) series; \(lists.count) were given.")
        case .noImages(let index):
            throw IsiXPluginError.invalidValue("Series \(seriesInstanceUIDs[index]) has no image.")
        case .differentImageCount(let index):
            throw IsiXPluginError.invalidValue("Series \(seriesInstanceUIDs[index]) has \(sizes[index].count) images and series \(seriesInstanceUIDs[0]) has \(sizes[0].count): the series of a 4D viewer have the same number of images.")
        case .differentImageSize(let index):
            throw IsiXPluginError.invalidValue("Series \(seriesInstanceUIDs[index]) has images of another size than \(sizes[0][0].columns) x \(sizes[0][0].rows): the series of a 4D viewer have images of one size.")
        }
        let asked = BrowserController.horos_dontShowOpenSubSeries
        BrowserController.horos_dontShowOpenSubSeries = true
        defer { BrowserController.horos_dontShowOpenSubSeries = asked }
        guard let viewer = browser.viewerOpener.openViewer(lists, movie: true, viewer: nil, keyImagesOnly: false) else { return nil }
        browser.viewerOpener.tileOrShowViewers()
        let adapter = IsiXViewerAdapter(viewer: viewer, identities: identities)
        return adapter.isOpen ? adapter : nil
    }

    // MARK: IsiXDatabaseBackend: changing

    func updateStudy(_ studyInstanceUID: String, _ update: IsiXStudyUpdate) throws -> IsiXStudy {
        guard let study = try fetchStudy(studyInstanceUID) else { throw IsiXPluginError.notFound("study \(studyInstanceUID)") }
        let values: [String: Any?]
        do {
            values = try PluginDatabaseEdits.studyValues(comments: update.comments, state: update.state, report: update.report,
                                                         isLocked: update.isLocked)
        } catch { throw Self.refusal(error) }
        try apply(values, to: [study])
        guard let record = Self.study(study) else { throw IsiXPluginError.notFound("study \(studyInstanceUID)") }
        return record
    }

    func updateSeries(_ seriesInstanceUID: String, _ update: IsiXSeriesUpdate) throws -> IsiXSeries {
        let series = try fetchSeries(seriesInstanceUID)
        guard !series.isEmpty else { throw IsiXPluginError.notFound("series \(seriesInstanceUID)") }
        let values: [String: Any?]
        do { values = try PluginDatabaseEdits.seriesValues(comments: update.comments, state: update.state) } catch { throw Self.refusal(error) }
        try apply(values, to: series)
        guard let record = Self.series(series[0]) else { throw IsiXPluginError.notFound("series \(seriesInstanceUID)") }
        return record
    }

    func updateImage(_ sopInstanceUID: String, frame: Int, _ update: IsiXImageUpdate) throws -> IsiXDatabaseImage {
        guard let image = try fetchImages(sopInstanceUID).first(where: { ($0.frameID?.intValue ?? 0) == frame }) else {
            throw IsiXPluginError.notFound("image \(sopInstanceUID), frame \(frame)")
        }
        let values: [String: Any?]
        do { values = try PluginDatabaseEdits.imageValues(isKeyImage: update.isKeyImage, comments: update.comments) } catch {
            throw Self.refusal(error)
        }
        try apply(values, to: [image])
        guard let record = Self.image(image) else { throw IsiXPluginError.notFound("image \(sopInstanceUID)") }
        return record
    }

    func createAlbum(named name: String) throws -> IsiXAlbum {
        let database = try database()
        let existing = try albumObjects()
        let checked: String
        do { checked = try PluginAlbumRules.newAlbumName(name, existing: existing.compactMap(\.name)) } catch { throw Self.refusal(error) }
        guard let context = database.managedObjectContext,
              let album = NSEntityDescription.insertNewObject(forEntityName: DicomDatabaseAlbumEntityName, into: context) as? DicomAlbum else {
            throw IsiXPluginError.noDatabase
        }
        album.name = checked
        album.smartAlbum = NSNumber(value: false)
        album.index = NSNumber(value: existing.count)
        do {
            try save(database)
        } catch {
            context.delete(album)
            throw error
        }
        BrowserDatabaseSource.process.processGraph.currentBrowser?.refreshAlbums()
        return Self.album(album, studyCount: 0)
    }

    /// Adds or removes the studies, all of them or none.
    private func changeMembership(_ uids: [String], album name: String, add: Bool) throws {
        let database = try database()
        let album = try album(named: name)
        do { try PluginAlbumRules.checkMembershipChange(albumName: name, isSmart: album.smartAlbum?.boolValue ?? false) } catch {
            throw Self.refusal(error)
        }
        var studies: [DicomStudy] = []
        for uid in uids {
            guard let study = try fetchStudy(uid) else { throw IsiXPluginError.notFound("study \(uid)") }
            studies.append(study)
        }
        let before = Set(((album.studies as NSSet?)?.allObjects ?? []).compactMap { $0 as? DicomStudy })
        for study in studies {
            if add { album.addStudiesObject(study) } else { album.removeStudiesObject(study) }
        }
        do {
            try save(database)
        } catch {
            let now = Set(((album.studies as NSSet?)?.allObjects ?? []).compactMap { $0 as? DicomStudy })
            for study in now.subtracting(before) { album.removeStudiesObject(study) }
            for study in before.subtracting(now) { album.addStudiesObject(study) }
            throw error
        }
        if !add {
            // The annotations SR lists the albums of its study, and each import that touches the study applies
            // it again: left as it is, it would bring the study back. One without an SR has nothing to bring.
            for study in before.intersection(studies) where study.annotationsSRImage() != nil { study.archiveAnnotationsAsDICOMSR() }
        }
        BrowserDatabaseSource.process.processGraph.currentBrowser?.refreshAlbums()
    }

    func addStudies(_ studyInstanceUIDs: [String], toAlbum name: String) throws {
        try changeMembership(studyInstanceUIDs, album: name, add: true)
    }

    func removeStudies(_ studyInstanceUIDs: [String], fromAlbum name: String) throws {
        try changeMembership(studyInstanceUIDs, album: name, add: false)
    }

    // MARK: importing and derived series

    /// Copies each file into the database's data folder under a new name,
    /// then indexes the copies. The plugin's files are only read.
    func importFilesNow(at urls: [URL]) throws -> IsiXImportResult {
        let database = try database()
        return Self.result(of: PluginFileImport(database: database, ingest: .process).runNow(urls), in: database)
    }

    private static func result(of outcome: PluginFileImport.Outcome, in database: DicomDatabase) -> IsiXImportResult {
        var studyUIDs: [String] = [], seriesUIDs: [String] = []
        var images: [IsiXDatabaseImage] = []
        for objectID in outcome.images {
            guard let image = database.object(withID: objectID) as? DicomImage else { continue }
            if let record = Self.image(image) { images.append(record) }
            if let series = image.series, let uid = Self.seriesUID(series), !seriesUIDs.contains(uid) {
                seriesUIDs.append(uid)
            }
            if let uid = image.series?.study?.studyInstanceUID, !studyUIDs.contains(uid) {
                studyUIDs.append(uid)
            }
        }
        var result = IsiXImportResult(importedFiles: outcome.imported, studyInstanceUIDs: studyUIDs, seriesInstanceUIDs: seriesUIDs,
                                      failures: outcome.failures.map { .init(file: $0.file, reason: $0.reason) })
        result.images = images
        return result
    }

    /// The file a derived series takes the patient and the study from when the
    /// plugin names no image: with `placed`, of an image that has a position.
    private static func derivedSource(in study: DicomStudy, placed: Bool) -> String? {
        var images: [DicomImage] = [], candidates: [DerivedSeriesSource.Candidate] = []
        for case let series as DicomSeries in (study.series as NSSet?)?.allObjects ?? [] {
            let isPicture = DicomStudy.isPictureSeries(sopClassUID: series.seriesSOPClassUID)
            for case let image as DicomImage in (series.images as NSSet?)?.allObjects ?? [] {
                candidates.append(.init(index: images.count, isPicture: isPicture, seriesNumber: series.id?.intValue ?? 0,
                                        seriesUID: seriesUID(series) ?? "", instanceNumber: image.instanceNumber?.intValue ?? 0,
                                        sopInstanceUID: image.sopInstanceUID() ?? ""))
                images.append(image)
            }
        }
        func file(_ one: DerivedSeriesSource.Candidate) -> String? {
            images[one.index].completePath().flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil }
        }
        func hasPosition(_ one: DerivedSeriesSource.Candidate) -> Bool {
            guard let path = file(one), let source = try? IsiXDCMTKFile.file(atPath: path) else { return false }
            return SecondaryCaptureExport.placement { source.dataset.hasElement(forTag: $0, length: nil) }.position
        }
        return DerivedSeriesSource.choose(from: candidates, hasFile: { file($0) != nil }, isPlaced: placed ? { hasPosition($0) } : nil).flatMap(file)
    }

    /// The Series Number of the files of `request`. Images added to a series
    /// have its number, or the import would file them as another one.
    private func seriesNumber(of request: IsiXDerivedSeriesRequest) throws -> Int {
        let stored = request.seriesNumber == nil ? try request.seriesInstanceUID.map(fetchSeries) ?? [] : []
        return DerivedSeriesNumber.number(requested: request.seriesNumber, seriesUID: request.seriesInstanceUID,
                                          stored: stored.filter { $0.study?.studyInstanceUID == request.studyInstanceUID }.compactMap { $0.id?.intValue },
                                          now: Date())
    }

    /// Writes the images with the application's DICOM writer, which copies
    /// the patient and study attributes of a file of the study, as a new
    /// series in a new temporary folder: of secondary captures, or of the
    /// modality of the source image when the plugin asks for it.
    func writeDerivedSeriesNow(_ request: IsiXDerivedSeriesRequest) throws -> [URL] {
        try DerivedSeriesFiles.write(request.images.count, image: derivedImageWriter(for: request))
    }

    /// What writes the image of `request` at an index in a folder, and returns its file.
    private func derivedImageWriter(for request: IsiXDerivedSeriesRequest) throws -> @MainActor (Int, URL) throws -> URL {
        guard let study = try fetchStudy(request.studyInstanceUID) else {
            throw IsiXPluginError.notFound("study \(request.studyInstanceUID)")
        }
        let source: String
        if let sop = request.sourceSOPInstanceUID {
            guard let image = try fetchImages(sop).first, let path = image.completePath(), FileManager.default.fileExists(atPath: path) else {
                throw IsiXPluginError.notFound("image \(sop)")
            }
            guard image.series?.study?.studyInstanceUID == request.studyInstanceUID else {
                throw IsiXPluginError.invalidValue("The image \(sop) is not of the study \(request.studyInstanceUID).")
            }
            source = path
        } else {
            guard let found = Self.derivedSource(in: study, placed: request.geometries != nil) else {
                throw IsiXPluginError.hostFailure("The study has no image file to take the patient and study from.")
            }
            source = found
        }
        for image in request.images {
            switch image {
            case .rgba8(let buffer) where buffer.channels == 4: continue
            case .float32(let buffer) where buffer.channels == 1: continue
            default: throw IsiXPluginError.invalidValue("A derived image is either colour (rgba8) or grayscale (float32, one channel).")
            }
        }
        let exporter = DICOMExport()
        exporter.setSourceFile(source)
        exporter.setModalityAsSource(request.keepsSourceModality)
        exporter.keepsPixelMatrix = true // whole values are read back as the plugin gave them
        exporter.isUnrelatedToSource = request.sourceSOPInstanceUID == nil
        exporter.setSeriesDescription(request.seriesDescription)
        exporter.beginSeries(withNumber: try seriesNumber(of: request))
        if let uid = request.seriesInstanceUID { exporter.horos_seriesUID = uid }
        exporter.horos_instanceNumber = Int32(clamping: request.firstInstanceNumber)
        if let level = request.windowLevel { exporter.setDefaultWindow(width: Float(level.width), level: Float(level.center)) }
        return { index, folder in
            let image = request.images[index]
            if let geometry = request.geometries?[index] {
                exporter.setPixelSpacing(Float(geometry.columnSpacing), Float(geometry.rowSpacing))
                exporter.setSliceThickness(geometry.sliceThickness)
                var orientation = geometry.imageOrientation.map(Float.init)
                var position = [geometry.imagePosition.x, geometry.imagePosition.y, geometry.imagePosition.z].map(Float.init)
                exporter.setOrientation(&orientation)
                exporter.setPosition(&position)
                exporter.setSlicePosition(Float(geometry.sliceLocation))
                // Over the image the plugin names, what the viewer said of one
                // that lies nowhere comes back as the plugin read it.
                exporter.isPlaceGiven = request.sourceSOPInstanceUID == nil || SecondaryCaptureExport.givesPlace(position: position, orientation: orientation)
            }
            let path = folder.appendingPathComponent(String(format: "image-%04d.dcm", index + 1)).path
            // What the plugin computed is never the image whose file gives the
            // patient and the study, even on that image's matrix and
            // orientation: each write says so, and leaves that image's
            // overlays, shutter and collimator out.
            let written: String?
            switch image {
            case .rgba8(let buffer):
                // The writer reads the samples while it writes: both inside the closure.
                written = buffer.withUnsafeBufferPointer { samples in
                    guard let base = samples.baseAddress else { return nil }
                    _ = exporter.setPixelData(UnsafeMutablePointer(mutating: base), samplesPerPixel: 4, bitsPerSample: 8,
                                              width: buffer.width, height: buffer.height)
                    exporter.setSlope(1)
                    exporter.writeNextAsDerivedValues()
                    return exporter.writeDCMFile(path)
                }
            case .float32(let buffer):
                // The slope is rounded to six decimals, which the writer writes as they are: the samples are those of it.
                let encoded = DerivedImageEncoding.signed16(buffer.samples, slopeDecimals: 6)
                var samples = encoded.samples
                written = samples.withUnsafeMutableBytes { bytes in
                    guard let base = bytes.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }
                    _ = exporter.setPixelData(base, samplesPerPixel: 1, bitsPerSample: 16, width: buffer.width, height: buffer.height)
                    // Setting the pixels makes them unsigned with an offset of -1024: signed, intercept 0, after it.
                    exporter.setSigned(true)
                    exporter.setSlope(Float(encoded.slope))
                    exporter.writeNextAsDerivedValues()
                    return exporter.writeDCMFile(path)
                }
            @unknown default:
                written = nil
            }
            guard let written else {
                throw IsiXPluginError.hostFailure("Image \(index + 1) could not be written as a DICOM file.")
            }
            return URL(fileURLWithPath: written)
        }
    }

    // MARK: IsiXHostBackend: the asynchronous forms

    func selectedStudies() async throws -> [IsiXStudy] {
        try studiesOfSelection()
    }

    func study(withInstanceUID uid: String) async throws -> IsiXStudy? {
        try fetchStudy(uid).flatMap(Self.study)
    }

    func series(inStudy studyInstanceUID: String) async throws -> [IsiXSeries] {
        try seriesRecords(inStudy: studyInstanceUID)
    }

    func importFiles(at urls: [URL]) async throws -> IsiXImportResult {
        let database = try database()
        let outcome = try await PluginFileImport(database: database, ingest: .process).run(urls)
        // Another context saved them: what this one holds of the same images,
        // series and studies is read again before anybody asks for it.
        if let context = database.managedObjectContext {
            let images = outcome.images.compactMap { database.object(withID: $0) as? DicomImage }
            for image in images { context.refresh(image, mergeChanges: true) }
            for series in Set(images.compactMap(\.series)) { context.refresh(series, mergeChanges: true) }
            for study in Set(images.compactMap { $0.series?.study }) { context.refresh(study, mergeChanges: true) }
        }
        return Self.result(of: outcome, in: database)
    }

    func writeDerivedSeries(_ request: IsiXDerivedSeriesRequest) async throws -> [URL] {
        try await DerivedSeriesFiles.writeInTurns(request.images.count, image: derivedImageWriter(for: request))
    }

    // MARK: segmentation series

    /// Segmentation Storage and Label Map Segmentation Storage.
    private static let segmentationClasses: Set<String> = ["1.2.840.10008.5.1.4.1.1.66.4", "1.2.840.10008.5.1.4.1.1.66.7"]

    /// The files of the database's series of this DICOM series, once each.
    private func files(ofSeries series: [DicomSeries]) -> [URL] {
        var seen = Set<String>()
        return series.flatMap { Self.sortedImages((($0.images as NSSet?)?.allObjects ?? []).compactMap { $0 as? DicomImage }) }
            .compactMap { $0.completePath() }
            .filter { seen.insert($0).inserted && FileManager.default.fileExists(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }

    func segmentations(forSeries seriesInstanceUID: String) async throws -> [IsiXSegmentationSummary] {
        let source = try fetchSeries(seriesInstanceUID)
        guard let study = source.lazy.compactMap(\.study).first else { throw IsiXPluginError.notFound("series \(seriesInstanceUID)") }
        let instances = Set(source.flatMap { (($0.images as NSSet?)?.allObjects ?? []).compactMap { ($0 as? DicomImage)?.sopInstanceUID() } })
        let candidates = ((study.series as NSSet?)?.allObjects ?? []).compactMap { $0 as? DicomSeries }.filter {
            Self.segmentationClasses.contains($0.seriesSOPClassUID ?? "") || $0.modality == "SEG"
        }
        // Each series once, with the files and the record a summary needs;
        // the headers are read off the main actor.
        var byUID: [String: (files: [URL], description: String, date: Date?)] = [:]
        for series in candidates {
            guard let uid = Self.seriesUID(series), uid != seriesInstanceUID else { continue }
            let entry = byUID[uid]
            byUID[uid] = ((entry?.files ?? []) + files(ofSeries: [series]),
                          entry?.description ?? (series.seriesDescription ?? series.name ?? ""), entry?.date ?? series.date)
        }
        let found = byUID
        let sourceFile = source.lazy.flatMap { ($0.images as NSSet?)?.allObjects ?? [] }
            .compactMap { ($0 as? DicomImage)?.completePath() }.first.map { URL(fileURLWithPath: $0) }
        let summaries = try await ViewerMaskLayers.offMain(nil) { isCancelled, _ -> [IsiXSegmentationSummary] in
            // Read once, and only for an object that cites nothing.
            var frame: String??
            func sourceFrame() -> String? {
                if let frame { return frame }
                let read = sourceFile.flatMap(MaskSegmentationStorage.frameOfReferenceUID)
                frame = .some(read)
                return read
            }
            return found.compactMap { uid, entry -> IsiXSegmentationSummary? in
                let headers = entry.files.compactMap { isCancelled() ? nil : MaskSegmentationStorage.header(of: $0) }
                guard let first = headers.first,
                      headers.contains(where: {
                          $0.derives(fromSeries: seriesInstanceUID, instances: instances, frameOfReferenceUID: sourceFrame)
                      }) else { return nil }
                let kind: IsiXSegmentationSummary.Kind
                switch first.kind {
                case .labelMap: kind = .labelMap
                case .binary: kind = .binary
                case .fractional: kind = .fractional
                case .unknown: return nil
                }
                return IsiXSegmentationSummary(seriesInstanceUID: uid, seriesDescription: entry.description, kind: kind,
                                               segmentCount: headers.map(\.segmentCount).max() ?? 0, date: entry.date)
            }
        }
        return summaries.sorted { ($0.date ?? .distantPast, $0.seriesInstanceUID) < ($1.date ?? .distantPast, $1.seriesInstanceUID) }
    }

    func readSegmentation(seriesInstanceUID: String, ontoSeries: String, phase: Int,
                          progress: IsiXTaskProgress?) async throws -> [IsiXMaskLayerDraft] {
        try await readSegmentationResult(seriesInstanceUID: seriesInstanceUID, ontoSeries: ontoSeries, phase: phase,
                                         progress: progress).drafts
    }

    func readSegmentationResult(seriesInstanceUID: String, ontoSeries: String, phase: Int,
                                progress: IsiXTaskProgress?) async throws -> IsiXSegmentationReadResult {
        do {
            let read = try await readSegmentation(seriesInstanceUID: seriesInstanceUID, ontoSeries: ontoSeries, phase: phase,
                                                  maximumLayers: MaskLayerStore.maximumLayers, job: MaskJobProgress(progress))
            return IsiXSegmentationReadResult(drafts: read.drafts, isIncomplete: read.incomplete)
        } catch is MaskTargetChanged {
            // Not the plug-in's own cancel, which is what `CancellationError` tells it.
            throw IsiXPluginError.hostFailure("The images of the viewer changed while the segmentation was read.")
        }
    }

    /// `readSegmentation` as the Masks panel reads a series: with the
    /// progress and the Cancel of its job, into at most `maximumLayers`
    /// layers, the room the viewer has left; `incomplete` when segments that
    /// overlap needed more layers than that and some were left out, and
    /// `undeclared` the number of those the files hold without a name.
    func readSegmentation(seriesInstanceUID: String, ontoSeries: String, phase: Int, maximumLayers: Int,
                          job: MaskJobProgress, viewer: ViewerController? = nil) async throws
        -> (drafts: [IsiXMaskLayerDraft], incomplete: Bool, undeclared: Int, metadata: [MaskSegmentationLayer]) {
        let series = try fetchSeries(seriesInstanceUID)
        guard let record = series.first else { throw IsiXPluginError.notFound("series \(seriesInstanceUID)") }
        let files = files(ofSeries: series)
        guard !files.isEmpty else { throw IsiXPluginError.notFound("the files of series \(seriesInstanceUID)") }
        let name = record.seriesDescription ?? record.name ?? ""
        let destination = try ViewerMaskLayers.segmentationViewer(series: ontoSeries, preferred: viewer)
        let target = try ViewerMaskLayers.segmentationTarget(viewer: destination, phase: phase)
        let room = max(1, maximumLayers)
        let read = try await ViewerMaskLayers.offMain(job: job) { isCancelled, report in
            // In a time series an unknown source can name another phase
            // at exactly the same position.
            try MaskSegmentationStorage.read(files: files, name: name, columns: target.columns, rows: target.rows,
                                             slices: target.slices, allowsUnknownInstances: target.phaseCount == 1,
                                             maximumLayers: room, isCancelled: isCancelled,
                                             report: report)
        }
        try ViewerMaskLayers.checkCancellation(job: job)
        try ViewerMaskLayers.check(target, series: ontoSeries, phase: phase, in: destination, preferred: viewer)
        job.report(1)
        return (try ViewerMaskLayers.drafts(read.layers, phase: phase), read.overlapped, read.undeclared, read.layers)
    }
}

extension IsiXPluginHost: IsiXReportDraftBackend {
    /// Resolve both objects on every authorization. A study UID alone cannot
    /// disambiguate imports in different databases, or a split series.
    private func editableReport(studyUID: String, seriesUID: String) -> StudyReportDraftEditor.Target? {
        guard let database = try? database(), !database.isReadOnly,
              let records = try? studies(matching: .init(studyInstanceUID: studyUID, limit: 2)),
              records.count == 1, let record = records.first, !record.isLocked,
              let study = try? fetchStudy(studyUID), !study.isDeleted,
              let series = try? fetchSeries(seriesUID), series.count == 1,
              let item = series.first, !item.isDeleted, item.study === study,
              [record.state, item.stateText?.intValue ?? 0].allSatisfy({
                  IsiXDatabase.stateNames.indices.contains($0) && IsiXDatabase.stateNames[$0] != "validated"
              }) else { return nil }
        // A viewer may outlive a database switch. Refuse a matching UID
        // displayed from a different store, even if its metadata is identical.
        for case let viewer as ViewerController in ViewerController.getDisplayed2DViewers() ?? [] {
            guard let visible = viewer.currentStudy(), visible.studyInstanceUID == studyUID else { continue }
            guard visible.objectID.uriRepresentation() == study.objectID.uriRepresentation() else { return nil }
        }
        return .init(database: ObjectIdentifier(database), study: study.objectID.uriRepresentation(),
                     series: item.objectID.uriRepresentation(), uid: studyUID, report: record.report)
    }

    func presentReportDraft(studyUID: String, seriesUID: String, revision: UUID, operation: UUID,
                            text: String, isCurrent: @escaping @MainActor () -> Bool,
                            completion: @escaping @MainActor (Bool?) -> Void) -> Bool {
        guard isCurrent(), let target = editableReport(studyUID: studyUID, seriesUID: seriesUID) else { return false }
        return StudyReportDraftEditor.present(target: target, revision: revision, operation: operation,
                                              text: text, validate: { [weak self] in
            isCurrent() && self?.editableReport(studyUID: studyUID, seriesUID: seriesUID) == target
        }, completion: completion)
    }
}

extension IsiXPluginHost: IsiXStudyDocumentBackend {
    private static var activeDocumentOperations = Set<UUID>()

    private struct DocumentTarget: Equatable {
        let record: StudyReportDraftEditor.Target
        let values: StudyFileImport.StudyValues
        let sources: [String: String]
    }

    /// Check both the preview's identity and the actual records on disk.
    /// A multi-frame source may name several image rows, all of one file.
    private func documentTarget(_ expected: IsiXStudy, series: String, sources: [String]) throws -> DocumentTarget {
        let refused = NSError(domain: "IsiXStudyDocument", code: 2)
        let uid = expected.studyInstanceUID
        guard let target = editableReport(studyUID: uid, seriesUID: series),
              let study = try fetchStudy(uid), let record = Self.study(study),
              let id = record.patientID, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              id == expected.patientID, record.patientName == expected.patientName,
              record.patientBirthDate == expected.patientBirthDate, record.patientSex == expected.patientSex,
              record.accessionNumber == expected.accessionNumber, record.studyID == expected.studyID,
              record.studyDate == expected.studyDate, record.studyDescription == expected.studyDescription,
              record.referringPhysician == expected.referringPhysician else { throw refused }
        let database = try database()
        guard StudyFileImporter.refusal(of: study, in: database) == nil else { throw refused }
        var paths = Set<String>()
        var references: [String: String] = [:]
        for sop in Set(sources) {
            let images = try fetchImages(sop)
            guard let first = images.first, let path = first.completePath(),
                  images.allSatisfy({ !$0.isDeleted && $0.series?.study === study && $0.completePath() == path }),
                  let source = try? IsiXDCMTKFile.file(atPath: path),
                  let sopClass = source.dataset.firstString(forTag: 0x0008_0016).flatMap({ String(data: $0, encoding: .ascii) }),
                  IsiXDatabase.isValidUID(sopClass),
                  source.dataset.firstString(forTag: 0x0020_000d) == Data(uid.utf8),
                  source.dataset.firstString(forTag: 0x0008_0018) == Data(sop.utf8) else { throw refused }
            references[sop] = sopClass
            paths.insert(path)
        }
        guard let values = StudyFileImporter(study: study, database: database).reviewedValues(referencing: paths),
              values[.patientID] == id, values[.studyInstanceUID] == uid else { throw refused }
        return DocumentTarget(record: target, values: values, sources: references)
    }

    func importStudyDocument(study: IsiXStudy, seriesInstanceUID: String, operation: UUID,
                             data: Data, isPDF: Bool, reviewed: Bool, title: String,
                             sourceSOPInstanceUIDs: [String], isCurrent: @escaping @MainActor () -> Bool,
                             onCreated: @escaping @MainActor () -> Void) throws
        -> (seriesInstanceUID: String, sopInstanceUID: String, alreadyImported: Bool) {
        let refused = NSError(domain: "IsiXStudyDocument", code: 2)
        let creationFailed = NSError(domain: "IsiXStudyDocument", code: 3)
        let uncertain = NSError(domain: "IsiXStudyDocument", code: 4)
        guard Self.activeDocumentOperations.insert(operation).inserted else { throw uncertain }
        defer { Self.activeDocumentOperations.remove(operation) }
        guard isCurrent(), let database = try? database(),
              let target = try? documentTarget(study, series: seriesInstanceUID, sources: sourceSOPInstanceUIDs)
        else { throw refused }
        let uid = study.studyInstanceUID
        let numbers = try seriesRecords(inStudy: uid).compactMap(\.seriesNumber)
        let number = StudyFileImport.newSeriesNumbers(existing: numbers, count: 1)[0]
        let description = StudyFileImport.NewStudy.cleaned((reviewed ? "Reviewed draft - " : "Draft - ") + title)
        let series = StudyFileImport.Series(uid: IsiXDCMTKFile.generateUID(root: .series), number: number, description: description)
        guard let draft = try? StudyFileDICOMWriter.Draft(data: data, isPDF: isPDF, series: series,
                                                        operation: operation, sources: target.sources) else { throw creationFailed }

        func indexedSeries() throws -> String? {
            let images = try fetchImages(draft.instance)
            guard let image = images.first else { return nil }
            guard let item = image.series, let found = Self.seriesUID(item),
                  let path = image.completePath(), item.study?.objectID.uriRepresentation() == target.record.study,
                  images.allSatisfy({ $0.series === item && $0.completePath() == path }),
                  draft.matches(path, study: target.values, seriesUID: found) else { throw refused }
            return found
        }
        if let existing = try indexedSeries() {
            try save(database)
            return (existing, draft.instance, true)
        }
        let folder = ExportWorkspace.media.location()
        let temporary = folder.appendingPathComponent("document.dcm")
        let files = FileManager.default
        do { try files.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]) }
        catch { throw creationFailed }
        defer { try? files.removeItem(at: folder) }
        do { try draft.write(for: target.values, to: temporary.path) } catch { throw creationFailed }
        guard draft.matches(temporary.path, study: target.values, seriesUID: series.uid) else { throw creationFailed }
        onCreated()
        guard isCurrent(), try documentTarget(study, series: seriesInstanceUID, sources: sourceSOPInstanceUIDs) == target,
              try indexedSeries() == nil else { throw refused }
        guard let path = database.uniquePathForNewDataFile(withExtension: "dcm") else { throw uncertain }
        do { try files.copyItem(at: temporary, to: URL(fileURLWithPath: path)) } catch { throw uncertain }
        // The indexer's returnArray triggers the automatic routing rules.
        // A local draft needs neither that callback nor an incoming scan.
        DatabaseIngest.process.index([path], preset: .localStudyDocument, in: database)
        guard let indexed = try indexedSeries() else {
            // No record owns this fresh copy. Never remove an indexed file
            // on an uncertain result or on a later error saving the context.
            try? files.removeItem(atPath: path)
            throw uncertain
        }
        guard indexed == series.uid else { throw uncertain }
        try save(database)
        return (indexed, draft.instance, false)
    }
}
