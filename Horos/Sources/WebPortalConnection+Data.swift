/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation,  version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE.  See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos.  If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program:   OsiriX
  Copyright (c) OsiriX Team
  All rights reserved.
  Distributed under GNU - LGPL
  
  See http://www.osirix-viewer.com/copyright.html for details.
     This software is distributed WITHOUT ANY WARRANTY; without even
     the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
     PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import AVFoundation
import Cocoa
import CoreMedia
import IsiXDICOMDataset
import IsiXDICOMFile
import IsiXDICOMNetwork
import IsiXHTTPServer
import IsiXInstallation
import Synchronization
import IsiXDatabase
import IsiXMail
import IsiXPreferences

private let uniqueInc = Atomic<Int32>(1)

/// Workers retain their own staging directory and frame rate until the last
/// worker returns, even if a slow read has outlived the HTTP request.
private final class PortalMovieFrames: Sendable {
    let workers = DispatchGroup()
    let rate = Atomic<Int>(0)
    let cancelled = Atomic<Bool>(false)
    let gaps = Mutex<Set<PortalMovieGap>>([])
    let directory: String

    init?(under path: String) {
        directory = (path as NSString).appendingPathComponent(UUID().uuidString)
        do { try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: false) }
        catch { return nil }
    }

    func wait(seconds: TimeInterval) -> Bool {
        if workers.wait(timeout: .now() + seconds) == .timedOut {
            cancelled.store(true, ordering: .relaxed)
        }
        return !cancelled.load(ordering: .relaxed)
    }

    /// Runs `body`, which reads frames of the movie. An exception it raises is
    /// logged under `name` and ends the movie: it would lack those frames.
    func reading(_ name: String, _ body: () -> Void) {
        guard let exception = HorosObjCException.caught(body) else { return }
        cancelled.store(true, ordering: .relaxed)
        _N2LogExceptionImpl(exception, true, name)
    }

    deinit { try? FileManager.default.removeItem(atPath: directory) }
}

/// Count both the writer and requests waiting for the same video. The
/// portal's locks dictionary protects this count, including final removal.
private final class PortalMovieLock: NSRecursiveLock, @unchecked Sendable {
    var readers = 0
}

// +tmpDirPath's former static: made, and its directory confirmed, on first use.
private let webServerTmpDirPath: String = {
    let path = (FileManager.default.tmpDirPath() as NSString).appendingPathComponent("WebServer")
    FileManager.default.confirmDirectory(atPath: path)
    return path
}()

private let GenerateMovieOutFileParamKey = "outFile"
private let GenerateMovieFileNameParamKey = "fileName"
private let GenerateMovieDicomImagesParamKey = "dicomImageArray"

/// The one file of a movie, whatever browser asks and whatever extension it asks with.
private func portalMovieFile(named fileName: NSString) -> NSString {
    (fileName.deletingPathExtension + "2.mp4") as NSString
}

private let portalMovieContentType = "video/mp4"

/// A movie or an archive to answer with. It is read from the disk as it is
/// sent, and only the ranges asked for: in memory, the archive of a large
/// study would stay whole until the client has it all. The file may be removed
/// meanwhile, and is never written again under its name.
private func portalFileToSend(_ path: String) throws -> Data {
    try Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe)
}

private let TEXTHEIGHT: CGFloat = 15

private let WadoSOPInstanceUIDCacheSize = 5000
private let MAX_ThumbnailsCacheSize = 400

extension WebPortalConnection {

    @objc(tmpDirPath)
    class func tmpDirPath() -> String {
        return webServerTmpDirPath
    }

    @objc(MakeArray:)
    public class func makeArray(_ obj: Any?) -> NSArray {
        if let obj = obj, (obj as AnyObject).isKind(of: NSArray.self) {
            return unsafeDowncast(obj as AnyObject, to: NSArray.self)
        }

        guard let obj = obj else {
            return NSArray()
        }

        return NSArray(object: obj)
    }

    @objc(studyForStudyInstanceUID:server:)
    func studyForStudyInstanceUID(_ uid: NSString?, server ss: NSDictionary?) -> DicomStudy? {
        var returnedStudy: DicomStudy? = nil

        HorosObjCException.caught({
            // First try to find it locally
            let db = self.independentDicomDatabase
            let r = NSFetchRequest<NSFetchRequestResult>(entityName: "Study")
            r.predicate = NSPredicate(format: "(studyInstanceUID == %@)", objcArg(uid))

            var studyArray: NSArray? = nil
            HorosObjCException.caught({
                studyArray = (try? db?.managedObjectContext.fetch(r)) as NSArray?
            }, catch: { e in _N2LogExceptionImpl(e, true, "-[WebPortalConnection(Data) studyForStudyInstanceUID:server:]") })

            if (studyArray?.count ?? 0) > 1 {
                NSLog("****** WADO Server : more than 1 study with same uid : %d", Int32(truncatingIfNeeded: studyArray?.count ?? 0))
            }

            if (studyArray?.count ?? 0) > 0 {
                // return [studyArray lastObject], from inside the @try
                returnedStudy = studyArray?.lastObject as? DicomStudy
                return
            }

            // Find it on a distant server

            var studies: [Any]? = nil

            if let ss = ss {
                studies = QueryController.queryStudyInstanceUID(uid as String?, server: ss as? [AnyHashable: Any], showErrors: false)
            } else {
                studies = QueryController.queryStudies(forFilters: objcDictionary([(uid, "StudyInstanceUID")]) as? [AnyHashable: Any], servers: PreferencesSource.process.processGraph.pacsOnDemand.nodes.comparativeServers(), showErrors: false) as? [Any]
            }

            if let studies = studies, studies.count > 0 {
                QueryController.retrieveStudies(studies, showErrors: false, checkForPreviousAutoRetrieve: true)

                let dateStart = Date.timeIntervalSinceReferenceDate
                var lastNumberOfImages = 0, currentNumberOfImages = 0
                studyArray = nil

                repeat {
                    var s = studyArray?.lastObject as? DicomStudy
                    lastNumberOfImages = s.map { objcSetCount($0, "images") } ?? 0
                    let db = self.independentDicomDatabase
                    Thread.sleep(forTimeInterval: 0.1)

                    _ = DatabaseIngest.process.importQueueNow(in: db)

                    // And find the study locally
                    let r = NSFetchRequest<NSFetchRequestResult>(entityName: "Study")
                    r.predicate = NSPredicate(format: "(studyInstanceUID == %@)", objcArg(uid))

                    HorosObjCException.caught({
                        studyArray = (try? db?.managedObjectContext.fetch(r)) as NSArray?
                    }, catch: { e in _N2LogExceptionImpl(e, true, "-[WebPortalConnection(Data) studyForStudyInstanceUID:server:]") })

                    s = studyArray?.lastObject as? DicomStudy
                    returnedStudy = s
                    currentNumberOfImages = s.map { objcSetCount($0, "images") } ?? 0
                }
                while ((studyArray?.count ?? 0) == 0 || lastNumberOfImages != currentNumberOfImages) && Date.timeIntervalSinceReferenceDate - dateStart < 20

                if (studyArray?.count ?? 0) == 0 {
                    N2LogStackTraceMessage("---- failed to retrieve distant study")
                }
            }
            else {
                N2LogStackTraceMessage("---- study uid NOT found on distant servers")
            }
        }, catch: { e in
            _N2LogExceptionImpl(e, false, "-[WebPortalConnection(Data) studyForStudyInstanceUID:server:]")
        })

        return returnedStudy
    }

    @objc(federatedUser:mayAccessStudy:)
    func federatedUser(_ user: WebPortalUser?, mayAccessStudy study: DicomStudy?) -> Bool {
        if user == nil || FederatedSearch.isUnrestrictedPermission(user?.studyPredicate) {
            return true
        }
        let permission = DicomDatabase.predicate(forSmartAlbumFilter: user?.studyPredicate)
        if let permission = permission, permission.evaluate(with: study) {
            return true
        }
        for specific in objcSet(user!, "studies") {
            let specific = unsafeDowncast(specific as AnyObject, to: WebPortalStudy.self)
            if objcIsEqualToString(specific.studyInstanceUID, study?.studyInstanceUID)
                && study?.patientUID != nil
                && specific.patientUID != nil
                && (study!.patientUID! as NSString).range(of: specific.patientUID!, options: [.caseInsensitive, .diacriticInsensitive]).location == 0 {
                return true
            }
        }
        return false
    }

    /// Whether the study is one the portal lists for `user`; one without an
    /// identity is not.
    private func isListed(_ study: DicomStudy?, for user: WebPortalUser?) -> Bool {
        guard let study, let patientUID = study.patientUID, !patientUID.isEmpty,
              let studyUID = study.studyInstanceUID, !studyUID.isEmpty else { return false }
        return WebPortalUser.lists(study, for: user)
    }

    @objc(objectWithXID:)
    func objectWithXID(_ xid: NSString?) -> Any? {
        var o: NSManagedObject? = nil
        let user = self.user

        if FederatedSearch.isFederatedXID(xid as String?) {
            let origin = FederatedSearch.originPath(fromFederatedXID: xid as String?)
            let studyXID = FederatedSearch.studyXID(fromFederatedXID: xid as String?)
            // The origin comes from the request: only a database the federated search
            // includes may be opened, never an arbitrary path.
            if !FederatedStudySearch(source: .process).includedPaths().contains(where: { FederatedSearch.pathsEqual($0, origin) }) {
                return nil
            }
            if let origin = origin, (origin as NSString).length > 0, let studyXID = studyXID, (studyXID as NSString).length > 0 {
                // The connection's database of that origin, inside its queue.
                let idb = WebPortalConnection.threadFederatedDatabase(atPath: origin) ?? DicomDatabase(atPath: origin)
                if let idb, WebPortal.isIndexReplaced(under: idb) { return nil }
                o = idb?.object(withID: NSManagedObject.uid(forXid: studyXID)) as? NSManagedObject
                if user != nil, let study = o as? DicomStudy, self.federatedUser(user, mayAccessStudy: study) == false {
                    return nil
                }
                if user != nil, let series = o as? DicomSeries, self.federatedUser(user, mayAccessStudy: series.study) == false {
                    return nil
                }
                if user != nil, let image = o as? DicomImage, self.federatedUser(user, mayAccessStudy: image.series?.study) == false {
                    return nil
                }
            }
            return o
        }

        if xid?.hasPrefix("POD:") ?? false { // PACS On Demand object
            let axid = xid!.components(separatedBy: ":") as NSArray

            if axid.count == 5 {
                // Example: POD:172.18.1.5:4096:STUDY:2.16.840.1.113669.632.20.121711.10000370559

                //Find the server, and retrieve the object(s)

                // The stored node, turned on (a node without the key is
                // not), at that address and port.
                let s = DICOMNodeService.store.dicomNodes().first { node in
                    (node[DICOMNode.Key.activated]?.boolValue ?? false)
                        && objcIsEqualToString(node.address, axid.object(at: 1) as? String)
                        && node.associationPort == objcIntValue(axid.object(at: 2))
                }

                if let s = s {
                    if objcIsEqualToString(axid.object(at: 3) as? NSString, "STUDY") {
                        o = self.studyForStudyInstanceUID(axid.object(at: 4) as? NSString, server: s.propertyList as NSDictionary)
                    } else {
                        N2LogStackTraceMessage("**** XID POD at non-study level??")
                    }
                }
            }
        }
        else {
            let axid = (xid?.components(separatedBy: "/") as NSArray?) ?? NSArray()

            if axid.count != 3 {
                N2LogStackTraceMessage("****** ERROR: unexpected CoreData ID format, please contact dev team")
                return nil
            }

            let axidEntityName = axid.object(at: 1) as? NSString

            var db: N2ManagedDatabase? = nil
            if objcIsEqualToString(axidEntityName, "User") {
                db = self.independentWebDatabase
            } else {
                db = self.independentDicomDatabase
            }

            o = db?.object(withID: NSManagedObject.uid(forXid: xid as String?)) as? NSManagedObject
        }

        // ensure that the user is allowed to access this object
        if user != nil, let o, o is DicomStudy || o is DicomSeries || o is DicomImage {
            var s: DicomStudy? = nil

            if o.isKind(of: DicomStudy.self) {
                s = unsafeDowncast(o, to: DicomStudy.self)
            }

            if o.isKind(of: DicomSeries.self) {
                let series = unsafeDowncast(o, to: DicomSeries.self)
                s = series.study
            }

            if o.isKind(of: DicomImage.self) {
                let image = unsafeDowncast(o, to: DicomImage.self)
                s = image.series?.study
            }

            guard self.isListed(s, for: user) else { return nil }
        }

        // Distant study with more images?
        if let o = o, o.isKind(of: DicomStudy.self), PreferencesSource.process.preferences[NetworkPreferences.searchesComparativeStudiesOnDICOMNodes], PreferencesSource.process.preferences[NetworkPreferences.automaticallyRetrievePartialStudies] {
            // Servers
            let servers = PreferencesSource.process.processGraph.pacsOnDemand.nodes.comparativeServers() as NSArray?
            let localStudy = unsafeDowncast(o, to: DicomStudy.self)

            if (servers?.count ?? 0) > 0 {
                // Distant study
                let distantStudy = (QueryController.queryStudies(forFilters: objcDictionary([(o.value(forKey: "studyInstanceUID"), "StudyInstanceUID")]) as? [AnyHashable: Any], servers: servers as? [Any], showErrors: false))?.lastObject as AnyObject?

                if StudyListItem.hasMoreFiles(distantStudy, than: localStudy) {
                    QueryController.retrieveStudies(objcArrayWithObject(distantStudy) as? [Any], showErrors: false, checkForPreviousAutoRetrieve: true)

                    let dateStart = Date.timeIntervalSinceReferenceDate
                    var lastNumberOfImages = 0, currentNumberOfImages = 0
                    repeat {
                        let s = localStudy

                        lastNumberOfImages = objcSetCount(s, "images")
                        Thread.sleep(forTimeInterval: 0.1)

                        if let importer = PreferencesSource.process.processGraph.activeLocalDatabase?.privateQueueIndependentDatabase() as? DicomDatabase {
                            importer.performBlockAndWait { _ = DatabaseIngest.process.importQueueNow(in: importer) }
                        }

                        s.managedObjectContext?.refresh(s, mergeChanges: false)

                        currentNumberOfImages = objcSetCount(s, "images")
                    }
                    while Date.timeIntervalSinceReferenceDate - dateStart < 10 && lastNumberOfImages != currentNumberOfImages
                }
            }
        }

        return o
    }

    /// Answers 403 to a request for what the administrator did not give the
    /// account, and says so in the portal's log. The pages only hide the button.
    private func refuse(_ attempt: String) {
        self.response.setStatusCode(403)
        self.portal?.updateLogEntry(forStudy: nil, withMessage: "Attempt to \(attempt) without permission", forUser: self.user?.name, ip: self.peerAddress)
    }

    /// Whether the request names an album and the account may not open albums.
    private func studyList_requestsDeniedAlbum() -> Bool {
        (self.stringParameter("album")?.length ?? 0) > 0 && !PortalPermissions(of: self.user).seesAlbums
    }

    /// Whether the request names an album the database does not have: the
    /// study list answers 404 for it, where it failed with a 500.
    private func studyList_requestsUnknownAlbum() -> Bool {
        guard let name = self.stringParameter("album") as String?, !name.isEmpty else { return false }
        let albums = (self.independentDicomDatabase?.albums() as NSArray?) ?? NSArray()
        return !albums.contains { (($0 as? NSObject)?.value(forKey: "name") as? String) == name }
    }

    @objc(studyList_requestedStudies:)
    func studyList_requestedStudies(_ title: AutoreleasingUnsafeMutablePointer<NSString?>?) -> NSArray? {
        var ignore: NSString? = nil
        var result: NSArray? = nil
        let fetchLimitPerPage = Int32(truncatingIfNeeded: PreferencesSource.process.preferences[NetworkPreferences.fetchLimitForWebPortal])
        var numberOfStudies: Int32 = 0
        let page = objcIntValue(self.parameter("page"))
        let user = self.user

        // if (!title) title = &ignore;
        func setTitle(_ value: String) {
            if let title = title { title.pointee = value as NSString } else { ignore = value as NSString }
        }

        if let sortKey = self.parameter("sortKey") {
            if ((self.portal?.dicomDatabase?.entity(forName: "Study")?.attributesByName as NSDictionary?)?.object(forKey: sortKey)) != nil {
                self.session?.setObject(sortKey, forKey: "StudiesSortKey")
            }
        }

        if self.session?.object(forKey: "StudiesSortKey") == nil {
            self.session?.setObject(HorosWebPortalDataLiteral("date"), forKey: "StudiesSortKey")
        }

        let albumReq = self.stringParameter("album")
        if (albumReq?.length ?? 0) > 0 {
            setTitle(String(format: NSLocalizedString("Album: %@", comment: "Web portal, study list, title format (%@ is album name)"), objcArg(albumReq)))
            result = WebPortalUser.studies(for: user, album: albumReq as String?, sortBy: self.session?.object(forKey: "StudiesSortKey") as? String, fetchLimit: fetchLimitPerPage, fetchOffset: page &* fetchLimitPerPage, numberOfStudies: &numberOfStudies) as NSArray?
        }
        else {
            let browseReq = self.stringParameter("browse")
            let browseParameterReq = self.stringParameter("browseParameter")
            let PODFilter = NSMutableDictionary()
            var browsePredicate: NSPredicate? = nil

            if objcIsEqualToString(browseReq, "newAddedStudies") && (browseParameterReq?.doubleValue ?? 0) > 0 {
                setTitle(NSLocalizedString("New Studies", comment: "Web portal, study list, title"))
                browsePredicate = NSPredicate(format: "dateAdded >= CAST(%lf, \"NSDate\")", browseParameterReq?.doubleValue ?? 0)

                // No equivalence in PACS On Demand
            }
            else if objcIsEqualToString(browseReq, "today") {
                setTitle(NSLocalizedString("Today", comment: "Web portal, study list, title"))
                let ti = StartOfDay(calendarDateNow())
                browsePredicate = NSPredicate(format: "date >= CAST(%lf, \"NSDate\")", ti)

                PODFilter.setObject(NSNumber(value: QueryDateFilter.after), forKey: "date" as NSString)
                PODFilter.setObject(Date(timeIntervalSinceReferenceDate: ti), forKey: "fromDate" as NSString)
            }
            else if objcIsEqualToString(browseReq, "6hours") {
                setTitle(NSLocalizedString("Last 6 Hours", comment: "Web portal, study list, title"))
                let now = calendarDateNow()
                let ti = calendarDate(now.year, now.month, now.day, now.hour &- 6, now.minute, now.second)?.timeIntervalSinceReferenceDate ?? 0
                browsePredicate = NSPredicate(format: "date >= CAST(%lf, \"NSDate\")", ti)

                PODFilter.setObject(NSNumber(value: QueryDateFilter.after), forKey: "date" as NSString)
                PODFilter.setObject(Date(timeIntervalSinceReferenceDate: ti), forKey: "fromDate" as NSString)
            }
            else if self.parameter("search") != nil {
                setTitle(NSLocalizedString("Search Results", comment: "Web portal, study list, title"))

                let typed = PatientNameMatching.spaced(self.stringParameter("search")! as String)
                if let name = QueryStudyFilters.beginning(with: typed, isName: true) {
                    PODFilter.setObject(name, forKey: "PatientsName" as NSString)
                }

                browsePredicate = PatientNameMatching.namePredicate(self.stringParameter("search") as String?, soundex: nil)
            }
            else if self.parameter("searchID") != nil {
                setTitle(NSLocalizedString("Search Results", comment: "Web portal, study list, title"))
                var searchString = NSString(string: self.stringParameter("searchID")! as String)

                let components = searchString.components(separatedBy: " ")
                let newComponents = NSMutableArray()
                for comp in components {
                    if !(comp as NSString).isEqual(to: "") {
                        newComponents.add(comp)
                    }
                }

                searchString = newComponents.componentsJoined(by: " ") as NSString

                browsePredicate = NSPredicate(format: "patientID BEGINSWITH[cd] %@", searchString) // [c] is for 'case INsensitive' and [d] is to ignore accents (diacritic)

                if let beginning = QueryStudyFilters.beginning(with: searchString as String) {
                    PODFilter.setObject(beginning, forKey: "PatientID" as NSString)
                }
            }
            else if self.parameter("searchAccessionNumber") != nil {
                setTitle(NSLocalizedString("Search Results", comment: "Web portal, study list, title"))
                var searchString = NSString(string: self.stringParameter("searchAccessionNumber")! as String)

                let components = searchString.components(separatedBy: " ")
                let newComponents = NSMutableArray()
                for comp in components {
                    if !(comp as NSString).isEqual(to: "") {
                        newComponents.add(comp)
                    }
                }

                searchString = newComponents.componentsJoined(by: " ") as NSString

                browsePredicate = NSPredicate(format: "accessionNumber BEGINSWITH[cd] %@", searchString) // [c] is for 'case INsensitive' and [d] is to ignore accents (diacritic)

                if let beginning = QueryStudyFilters.beginning(with: searchString as String) {
                    PODFilter.setObject(beginning, forKey: "AccessionNumber" as NSString)
                }
            }

            if browsePredicate == nil {
                setTitle(NSLocalizedString("Study List", comment: "Web portal, study list, title"))
                //browsePredicate = [NSPredicate predicateWithValue:YES];
            }

            result = WebPortalUser.studies(for: user, predicate: browsePredicate, sortBy: nil, fetchLimit: 0, fetchOffset: 0, numberOfStudies: nil) as NSArray? // Sort and FetchLimit is applied AFTER PACS On Demand

            // PACS On Demand
            var pred = user?.studyPredicate?.uppercased() as NSString?
            pred = pred?.replacingOccurrences(of: " ", with: "") as NSString?
            pred = pred?.replacingOccurrences(of: "(", with: "") as NSString?
            pred = pred?.replacingOccurrences(of: ")", with: "") as NSString?
            if user == nil || (pred?.length ?? 0) == 0 || objcIsEqualToString(pred, "YES==YES") {
                if PODFilter.count >= 1 && PreferencesSource.process.preferences[NetworkPreferences.searchesComparativeStudiesOnDICOMNodes] && PreferencesSource.process.preferences[WebPortalPreferences.pacsOnDemandForSearch] {
//                        BOOL usePatientID = [[NSUserDefaults standardUserDefaults] boolForKey: @"UsePatientIDForUID"];
//                        BOOL usePatientBirthDate = [[NSUserDefaults standardUserDefaults] boolForKey: @"UsePatientBirthDateForUID"];
//                        BOOL usePatientName = [[NSUserDefaults standardUserDefaults] boolForKey: @"UsePatientNameForUID"];

                    // Servers
                    let servers = PreferencesSource.process.processGraph.pacsOnDemand.nodes.comparativeServers() as NSArray?

                    if (servers?.count ?? 0) > 0 {
                        var distantStudies = QueryController.queryStudies(forFilters: PODFilter as? [AnyHashable: Any], servers: servers as? [Any], showErrors: false) as NSArray?

                        // For patient name, if several components, try with ^ separator, and add missing results
                        if let name = (PODFilter["PatientsName"] as? String).flatMap(QueryStudyFilters.separatingGivenName) { // fan siu hung
                            PODFilter.setValue(name, forKey: "PatientsName")

                            let subResult = QueryController.queryStudies(forFilters: PODFilter as? [AnyHashable: Any], servers: servers as? [Any], showErrors: false) as NSArray?

                            let resultUIDs = distantStudies?.value(forKey: "uid") as? NSArray

                            for n in subResult ?? NSArray() {
                                let uid = objcSend(n as AnyObject, "uid")
                                if !((uid != nil && (resultUIDs?.contains(uid!) ?? false))) {
                                    distantStudies = distantStudies.map { NSArray(array: $0.adding(n)) }
                                }
                            }
                        }

                        if (distantStudies?.count ?? 0) > 0 {
                            let mutableStudiesArray = NSMutableArray(array: (result as? [Any]) ?? [])

                            // Merge local and distant studies
                            for distantStudy in distantStudies! {
                                let distantStudy = distantStudy as AnyObject
                                let distantUID = objcSend(distantStudy, "studyInstanceUID")
                                if !(distantUID != nil && ((mutableStudiesArray.value(forKey: "studyInstanceUID") as? NSArray)?.contains(distantUID!) ?? false)) {
                                    mutableStudiesArray.add(distantStudy)
                                }

                                else if PreferencesSource.process.preferences[WebPortalPreferences.prefersStudyWithMoreImages] {
                                    let index = (mutableStudiesArray.value(forKey: "studyInstanceUID") as? NSArray)?.index(of: distantUID!) ?? NSNotFound

                                    if index != NSNotFound && StudyListItem.hasMoreFiles(distantStudy, than: mutableStudiesArray.object(at: index)) {
                                        mutableStudiesArray.replaceObject(at: index, with: distantStudy)
                                    }
                                }
                            }

                            result = mutableStudiesArray
                        }
                    }
                }
            }

            if (self.parameter("search") != nil || self.parameter("searchID") != nil || self.parameter("searchAccessionNumber") != nil) && browsePredicate != nil {
                let federated = BrowserController.federatedStudies(matching: browsePredicate,
                                                                   excludingDatabasePath: self.independentDicomDatabase?.baseDirPath,
                                                                   applyingUser: user) as NSArray?
                if (federated?.count ?? 0) > 0 {
                    let merged = NSMutableArray(array: (result as? [Any]) ?? [])
                    let seen = NSMutableSet()
                    for study in merged {
                        let study = study as AnyObject
                        let origin: DicomDatabase? = study.isKind(of: NSManagedObject.self) ? DicomDatabase(for: unsafeDowncast(study, to: NSManagedObject.self).managedObjectContext) : nil
                        let key = FederatedSearch.identityKey(patientUID: study.value(forKey: "patientUID") as? String,
                                                              studyUID: study.value(forKey: "studyInstanceUID") as? String,
                                                              originPath: origin?.baseDirPath ?? self.independentDicomDatabase?.baseDirPath)
                        seen.add(key)
                    }
                    for study in federated! {
                        let study = study as AnyObject
                        let origin = DicomDatabase(for: unsafeDowncast(study, to: NSManagedObject.self).managedObjectContext)
                        let key = FederatedSearch.identityKey(patientUID: study.value(forKey: "patientUID") as? String,
                                                              studyUID: study.value(forKey: "studyInstanceUID") as? String,
                                                              originPath: origin?.baseDirPath)
                        if seen.contains(key) == false {
                            merged.add(study)
                            seen.add(key)
                        }
                    }
                    result = merged
                }
            }

            let sortValue = self.session?.object(forKey: "StudiesSortKey") as? NSString

            if (sortValue?.length ?? 0) > 0 {
                if sortValue!.range(of: "date").location == NSNotFound {
                    result = result?.sortedArray(using: [NSSortDescriptor(key: sortValue! as String, ascending: true, selector: #selector(NSString.caseInsensitiveCompare(_:)))]) as NSArray?
                } else {
                    result = result?.sortedArray(using: [NSSortDescriptor(key: sortValue! as String, ascending: false)]) as NSArray?
                }
            }

            numberOfStudies = Int32(truncatingIfNeeded: result?.count ?? 0)

            if fetchLimitPerPage != 0 {
                // NSMakeRange(page*fetchLimitPerPage, fetchLimitPerPage), in NSUInteger
                var location = UInt(bitPattern: Int(page &* fetchLimitPerPage))
                var length = UInt(bitPattern: Int(fetchLimitPerPage))
                let count = UInt(result?.count ?? 0)

                if location > count {
                    location = count
                }

                if location &+ length > count {
                    length = count &- location
                }

                result = result?.subarray(with: NSRange(location: Int(bitPattern: location), length: Int(bitPattern: length))) as NSArray?
            }
        }

        if let pageParameter = self.parameter("page") {
            self.session?.setObject(NSNumber(value: objcIntValue(pageParameter)), forKey: "Page")
        } else {
            self.session?.setObject(NSNumber(value: Int32(0)), forKey: "Page")
        }

        self.session?.setObject(NSNumber(value: numberOfStudies), forKey: "NumberOfStudies")

        if cRemainder(numberOfStudies, fetchLimitPerPage) == 0 {
            self.session?.setObject(NSNumber(value: cQuotient(numberOfStudies, fetchLimitPerPage)), forKey: "NumberOfPages")
        } else {
            self.session?.setObject(NSNumber(value: 1 &+ cQuotient(numberOfStudies, fetchLimitPerPage)), forKey: "NumberOfPages")
        }

        self.session?.setObject(NSNumber(value: fetchLimitPerPage), forKey: "FetchLimitPerPage")

        _ = ignore
        return result
    }

    @objc(sendImages:toDicomNode:)
    func sendImages(_ images: NSArray?, toDicomNode dicomNodeDescription: NSDictionary?) {
        let study = (images?.lastObject as AnyObject?)?.value(forKeyPath: "series.study") as? NSManagedObject
        let message = String(format: "DICOM Send to: %@", objcArg(dicomNodeDescription?.object(forKey: "Address")))
        self.portal?.updateLogEntry(forStudy: study, withMessage: message, forUser: self.user?.name, ip: self.peerAddress)
        let log = WebPortal.logEntryForLater(forStudy: study, forUser: self.user?.name, ip: self.peerAddress)

        HorosObjCException.caught({
            // The whole entry of the node, which says whether it uses TLS.
            let todo = NSMutableDictionary(dictionary: dicomNodeDescription ?? [:])
            todo["Files"] = images?.value(forKey: "completePath")
            let order = UncheckedSendableBox((connection: self, order: todo)) // to the send's own thread, which blocks
            ActivityThread.startUnlisted(name: "Web Portal DICOM send") { _ in IdleSleepHold.process.during { log(message + (order.value.connection.sendFiles(of: order.value.order) ? ": completed" : ": failed")) } }
        }, catch: { e in
            NSLog("Error: [WebPortalConnection sendImages:toDicomNode:] %@", e)
        })
    }

    @objc(sendImagesToDicomNodeThread:)
    func sendImagesToDicomNodeThread(_ todo: NSDictionary?) { _ = self.sendFiles(of: todo) }

    /// Sends the "Files" of `todo` to the node its other values describe;
    /// whether every file arrived.
    private func sendFiles(of todo: NSDictionary?) -> Bool {
        var arrived = false
        autoreleasepool {
            HorosObjCException.caught({
                let node = NSMutableDictionary(dictionary: todo ?? [:])
                node.removeObject(forKey: "Files")
                node["DicomDatabase"] = self.portal?.dicomDatabase
                var failure: String?
                DCMTKStoreSCU(callingAET: UserDefaults.defaultAETitle(),
                              calledAET: objcString(todo?.object(forKey: "AETitle")) as String?,
                              hostname: objcString(todo?.object(forKey: "Address")) as String?,
                              port: objcIntValue(todo?.object(forKey: "Port")),
                              filesToSend: todo?.value(forKey: "Files") as? [Any],
                              transferSyntax: objcIntValue(todo?.object(forKey: "TransferSyntax")),
                              compression: 1.0,
                              extraParameters: node as? [AnyHashable: Any]).sendLoggingFailure { failure = $0 }
                if let failure { NSLog("Error: [WebServiceConnection sendImagesToDicomNodeThread:] %@", failure) }
                arrived = failure == nil
            }, catch: { e in
                NSLog("Error: [WebServiceConnection sendImagesToDicomNodeThread:] %@", e)
            })
        }
        return arrived
    }

    @objc(getWidth:height:fromImagesArray:)
    public func getWidth(_ width: UnsafeMutablePointer<CGFloat>?, height: UnsafeMutablePointer<CGFloat>?, fromImagesArray images: NSArray?) {
        self.getWidth(width, height: height, fromImagesArray: images, pixelRatio: 1)
    }

    /// The size the images are shown at, in the proportions of the viewer:
    /// their pixels are `pixelRatio` times as high as they are wide.
    private func getWidth(_ width: UnsafeMutablePointer<CGFloat>?, height: UnsafeMutablePointer<CGFloat>?, fromImagesArray images: NSArray?, pixelRatio: Double) {
        if (images?.count ?? 0) > 4 {
            self.getWidth(width, height: height, fromImagesArray: images, minSize: objcMakeSize(CGFloat(PreferencesSource.process.preferences[NetworkPreferences.webServerMinWidthForMovie])), maxSize: objcMakeSize(CGFloat(PreferencesSource.process.preferences[NetworkPreferences.webServerMaxWidthForMovie])), pixelRatio: pixelRatio)
        } else {
            self.getWidth(width, height: height, fromImagesArray: images, minSize: objcMakeSize(CGFloat(PreferencesSource.process.preferences[NetworkPreferences.webServerMinWidthForMovie])), maxSize: objcMakeSize(CGFloat(PreferencesSource.process.preferences[NetworkPreferences.webServerMaxWidthForStillImage])), pixelRatio: pixelRatio)
        }
    }

    @objc(getWidth:height:fromImagesArray:minSize:maxSize:)
    public func getWidth(_ width: UnsafeMutablePointer<CGFloat>?, height: UnsafeMutablePointer<CGFloat>?, fromImagesArray imagesArray: NSArray?, minSize: NSSize, maxSize: NSSize) {
        self.getWidth(width, height: height, fromImagesArray: imagesArray, minSize: minSize, maxSize: maxSize, pixelRatio: 1)
    }

    private func getWidth(_ width: UnsafeMutablePointer<CGFloat>?, height: UnsafeMutablePointer<CGFloat>?, fromImagesArray imagesArray: NSArray?, minSize: NSSize, maxSize: NSSize, pixelRatio: Double) {
        let width = width!, height = height!
        width.pointee = 0
        height.pointee = 0

        for im in (imagesArray?.value(forKey: "width") as? NSArray) ?? NSArray() {
            if CGFloat(objcNumber(im).int32Value) > width.pointee { width.pointee = CGFloat(objcNumber(im).int32Value) }
        }
        for im in (imagesArray?.value(forKey: "height") as? NSArray) ?? NSArray() {
            if CGFloat(objcNumber(im).int32Value) > height.pointee { height.pointee = CGFloat(objcNumber(im).int32Value) }
        }
        let delivered = DCMPix.deliveredSize(NSMakeSize(width.pointee, height.pointee), pixelRatio: pixelRatio)
        (width.pointee, height.pointee) = (delivered.width, delivered.height)

        if width.pointee > maxSize.width {
            height.pointee *= maxSize.width / width.pointee
            width.pointee = maxSize.width
        }

        if height.pointee > maxSize.height {
            width.pointee *= maxSize.height / height.pointee
            height.pointee = maxSize.height
        }

        if width.pointee < minSize.width {
            height.pointee *= minSize.width / width.pointee
            width.pointee = minSize.width
        }

        if height.pointee < minSize.height {
            width.pointee *= minSize.height / height.pointee
            height.pointee = minSize.height
        }
    }

    @objc(drawText:atLocation:)
    func drawText(_ text: NSString?, atLocation loc: NSPoint) {
        var loc = loc
        text?.draw(at: loc, withAttributes: [.foregroundColor: NSColor.black])

        loc.x += 1
        loc.y += 1

        text?.draw(at: loc, withAttributes: [.foregroundColor: NSColor.white])
    }

    @objc(movieDCMPixLoad:)
    func movieDCMPixLoad(_ dict: NSDictionary?) {
        autoreleasepool {
            // A database of this thread, read inside its queue.
            let idd = self.portal?.dicomDatabase?.privateQueueIndependentDatabase() as? DicomDatabase
            N2ManagedObjectContextPerformAndWait(idd?.managedObjectContext) {
            let dicomImageArray = idd?.objects(withIDs: dict?.value(forKey: "DicomImageArray") as? [Any]) as NSArray?

            let location = Int32(bitPattern: objcNumber(dict?.value(forKey: "location")).uint32Value)
            let length = Int32(bitPattern: objcNumber(dict?.value(forKey: "length")).uint32Value)
            let width = cInt32(Double(objcNumber(dict?.value(forKey: "width")).floatValue))
            let height = cInt32(Double(objcNumber(dict?.value(forKey: "height")).floatValue))
            let fileName = dict?.value(forKey: "fileName") as? NSString
            let frames = dict?["frames"] as? PortalMovieFrames
            let squarePixels = (dict?["squarePixels"] as? NSNumber)?.boolValue ?? false
            let fpsP = (dict?.value(forKey: "fpsP") as? NSValue)?.pointerValue?.assumingMemoryBound(to: Int.self)

            let series = (dicomImageArray?.lastObject as? DicomImage)?.series
            let allImages = series?.sortedImages() as NSArray?
            let totalImages = Int32(truncatingIfNeeded: series.map { objcSetCount($0, "images") } ?? 0)

            var x = location
            while x < location &+ length, frames?.cancelled.load(ordering: .relaxed) != true {
                autoreleasepool {
                    // Outside the @try, as it was: an index past the array raises to the thread.
                    let im = (dicomImageArray?.object(at: Int(x)) as AnyObject?).map { unsafeDowncast($0, to: DicomImage.self) }

                    HorosObjCException.caught({
                        // As the file is before it is read: one that comes meanwhile is another.
                        let gap = im.map(PortalMovieGap.init)
                        let dcmPix = DCMPix(path: im?.completePathResolved(), 0, 1, nil, Int(im?.frameID?.int32Value ?? 0), Int(im?.series?.id?.int32Value ?? 0), isBonjour: false, imageObj: im)

                        if let dcmPix = dcmPix {
                            if let im { SelectionMovieExport.applyKeptWindow(dcmPix, of: im) }

                            if x == 0 && dcmPix.cineRate() != 0 {
                                let rate = cInt(Double(dcmPix.cineRate()))
                                frames?.rate.store(rate, ordering: .relaxed)
                                fpsP?.pointee = rate
                            }
                        }

                        var newImage: NSImage?

                        if dcmPix?.lacksPixels ?? true {
                            // The movie keeps its length, and says which image it lacks.
                            NSLog("****** Web Portal movie: the file of the image cannot be read: %@", objcArg(im?.completePathResolved()))
                            if let gap { frames?.gaps.withLock { _ = $0.insert(gap) } }
                            newImage = MissingPixelsReason.picture(saying: dcmPix?.missingPixelsReason ?? MissingPixelsReason.reasonForUnreadableFrame(), width: Int(width), height: Int(height))
                        } else {
                            newImage = squarePixels ? dcmPix?.deliveredImage() : dcmPix?.image()
                            let size = NSMakeSize(CGFloat(width), CGFloat(height))
                            if let picture = newImage, picture.size != size, picture.size.width > 0, picture.size.height > 0, width > 0, height > 0 {
                                newImage = picture.imageByScalingProportionally(toSize: size)
                            }
                        }

                        // The frame number is drawn over the frame in the frame's own
                        // colour space: an image made by a drawing handler is rendered in
                        // the screen's, which moves the grey levels of the window.
                        var numbered: NSBitmapImageRep?
                        if let source = newImage {
                            let index = allImages == nil ? 0 : (im.map { allImages!.index(of: $0) } ?? NSNotFound)
                            let text = String(format: "%d / %d", Int32(truncatingIfNeeded: index &+ 1), totalImages) as NSString
                            numbered = source.horosBitmapInOwnColorSpace { bounds in
                                self.drawText(text, atLocation: NSMakePoint(1, bounds.height - TEXTHEIGHT))
                            }
                        }

                        let dir = (frames?.directory as NSString?) ?? objcAppending(fileName, " dir")
                        if let tiff = numbered?.tiffRepresentation(using: .lzw, factor: 1.0) ?? newImage?.tiffRepresentation(using: .lzw, factor: 1.0),
                           let path = objcAppendingPathComponent(dir, String(format: "%6.6d.tiff", x)) {
                            (tiff as NSData).write(toFile: path as String, atomically: true)
                        }
                    }, catch: { e in
                        _N2LogExceptionImpl(e, true, "-[WebPortalConnection(Data) movieDCMPixLoad:]")
                    })
                }
                x = x &+ 1
            }
            }
        }
    }

    @objc(generateMovie:)
    func generateMovie(_ dict: NSMutableDictionary?) { raisingForObjectiveC { try makeMovie(dict) } }

    func makeMovie(_ dict: NSMutableDictionary?) throws {
        try autoreleasepool {
            let outFile = dict?.object(forKey: GenerateMovieOutFileParamKey) as? NSString
            let fileName = dict?.object(forKey: GenerateMovieFileNameParamKey) as? NSString
            var dicomImageArray = dict?.object(forKey: GenerateMovieDicomImagesParamKey) as? NSArray
            // The size a WADO request asks for: numbers, not the text of a parameter.
            let rows = (dict?.object(forKey: "rows") as? NSNumber)?.int32Value ?? 0
            let columns = (dict?.object(forKey: "columns") as? NSNumber)?.int32Value ?? 0
            // The pages show a movie in the proportions of the viewer; a WADO answer has the pixels of the files.
            let squarePixels = (dict?.object(forKey: "squarePixels") as? NSNumber)?.boolValue ?? false

            // A long series is shortened to one image in `step`.
            let step = MovieTiming.step(shortening: dicomImageArray?.count ?? 0, to: PreferencesSource.process.preferences[NetworkPreferences.maxNumberOfFramesForWebPortalMovies])
            if step > 1, let images = dicomImageArray {
                dicomImageArray = stride(from: 0, to: images.count, by: step).map { images.object(at: $0) } as NSArray
            }

            let locks = self.portal?.locks
            let outputLock = try portalSynchronized(locks) {
                let lock = (outFile.flatMap { locks?.object(forKey: $0) } as? PortalMovieLock) ?? PortalMovieLock()
                if lock.readers == 0 { try objcSetObject(locks, lock, forKey: outFile) }
                lock.readers += 1
                return lock
            }
            defer {
                portalSynchronized(locks) {
                    outputLock.readers -= 1
                    if let outFile, outputLock.readers == 0 { locks?.removeObject(forKey: outFile) }
                }
            }
            guard outputLock.lock(before: Date(timeIntervalSinceNow: 120)) else { return }
            defer { outputLock.unlock() }

            HorosObjCException.caught({
                if let outFile, PortalMovieGap.mayBeFilled(inMovieAt: outFile as String, of: dicomImageArray as? [Any]) {
                    try? FileManager.default.removeItem(atPath: outFile as String)
                }
                if outFile == nil || !FileManager.default.fileExists(atPath: outFile! as String) {
                    var noOfThreads = Int32(truncatingIfNeeded: ProcessInfo.processInfo.processorCount)

                    if noOfThreads > 12 {
                        noOfThreads = 12
                    }

                    let count = UInt(dicomImageArray?.count ?? 0)
                    var rangeLocation: UInt = 0
                    var rangeLength: UInt = 1 &+ (count / UInt(bitPattern: Int(noOfThreads)))

                    NSLog("generateMovie: start dcmpix reading")

                    var width: CGFloat = 0, height: CGFloat = 0

                    if rows > 0 && columns > 0 {
                        width = CGFloat(columns)
                        height = CGFloat(rows)
                    } else {
                        let first = squarePixels ? dicomImageArray?.firstObject as? DicomImage : nil
                        let pix = first.flatMap { DCMPix(path: $0.completePathResolved(), 0, 1, nil, Int($0.frameID?.int32Value ?? 0), 0, isBonjour: false, imageObj: $0) }
                        self.getWidth(&width, height: &height, fromImagesArray: dicomImageArray, pixelRatio: pix?.pixelRatio ?? 1)
                    }

                    guard let frames = PortalMovieFrames(under: WebPortalConnection.tmpDirPath()) else { return }
                    defer { withExtendedLifetime(frames) {} }
                    frames.reading("-[WebPortalConnection(Data) generateMovie:]") {
                        var i: Int32 = 0
                        while i < noOfThreads {
                            if rangeLength > 0 {
                                let order = UncheckedSendableBox((connection: self, order: objcDictionary([
                                                                (NSNumber(value: UInt32(truncatingIfNeeded: rangeLocation)), "location"),
                                                                (NSNumber(value: UInt32(truncatingIfNeeded: rangeLength)), "length"),
                                                                (NSNumber(value: Float(width)), "width"),
                                                                (NSNumber(value: Float(height)), "height"),
                                                                (outFile, "outFile"),
                                                                (fileName, "fileName"),
                                                                (dicomImageArray?.value(forKey: "objectID"), "DicomImageArray"),
                                                                (NSNumber(value: squarePixels), "squarePixels"),
                                                                (frames, "frames")])))
                                frames.workers.enter()
                                ActivityThread.startUnlisted(name: "Web Portal movie frames") { _ in
                                    defer { frames.workers.leave() }
                                    frames.reading("Web Portal movie frames") { order.value.connection.movieDCMPixLoad(order.value.order) }
                                }
                            }

                            rangeLocation = rangeLocation &+ rangeLength
                            if rangeLocation &+ rangeLength > count {
                                rangeLength = count &- rangeLocation
                            }
                            i += 1
                        }

                    }

                    guard frames.wait(seconds: 120),
                          let files = try? FileManager.default.contentsOfDirectory(atPath: frames.directory).sorted(),
                          !files.isEmpty, files.count == count else {
                        NSLog("Web Portal movie frames unavailable or incomplete")
                        return
                    }
                    let rate = frames.rate.load(ordering: .relaxed)
                    let timing = MovieTiming(framesPerSecond: rate > 0 ? rate :
                        PreferencesSource.process.preferences[ApplicationPreferences.quicktimeExportRateValue], step: step)

                    NSLog("generateMovie: start writeMovie process")

                    HorosObjCException.caught({
                        let root = frames.directory as NSString

                        // [NSURL fileURLWithPath:nil] raised, and this block logged it.
                        guard let outFile = outFile else {
                            NSLog("***** writeMovie exception : %@", "*** -[NSURL initFileURLWithPath:]: nil string parameter")
                            return
                        }

                        // A range request must never observe a partially written movie.
                        let draft = URL(fileURLWithPath: root.appendingPathComponent("movie.mp4"))
                        var writer: AVAssetWriter? = nil
                        var error: Error? = nil
                        do {
                            writer = try AVAssetWriter(outputURL: draft, fileType: .mp4)
                        } catch let e {
                            error = e
                        }

                        if error == nil, let writer = writer {
                            writer.movieTimeScale = timing.framesPerSecond
                            let bitsPerSecond = Double(width * height) * timing.encodedFramesPerSecond * 4

                            if bitsPerSecond > 0 {
                                // H.264 for every browser: not all of them read Motion JPEG,
                                // and what a browser says it is does not tell which do.
                                let videoSettings: [String: Any] = [
                                    AVVideoCodecKey: AVVideoCodecType.h264.rawValue,
                                    AVVideoCompressionPropertiesKey: [
                                        AVVideoAverageBitRateKey: NSNumber(value: bitsPerSecond),
                                        AVVideoMaxKeyFrameIntervalKey: NSNumber(value: 1)],
                                    AVVideoWidthKey: NSNumber(value: cInt32(Double(width))),
                                    AVVideoHeightKey: NSNumber(value: cInt32(Double(height)))]

                                // Instanciate the AVAssetWriterInput
                                let writerInput: AVAssetWriterInput? = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)

                                if writerInput == nil {
                                    N2LogStackTraceMessage(String(format: "**** writerInput == nil : %@", objcArg(videoSettings)))
                                }

                                // Instanciate the AVAssetWriterInputPixelBufferAdaptor to be connected to the writer input
                                let pixelBufferAdaptor = writerInput.map { AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: $0, sourcePixelBufferAttributes: nil) }
                                // Add the writer input to the writer and begin writing
                                if let writerInput = writerInput {
                                    writerInput.mediaTimeScale = timing.framesPerSecond
                                    writer.add(writerInput)
                                }
                                guard writer.startWriting() else { return }

                                var nextPresentationTimeStamp: CMTime

                                nextPresentationTimeStamp = .zero

                                writer.startSession(atSourceTime: nextPresentationTimeStamp)

                                for file in files {
                                    var buffer: CVPixelBuffer? = nil

                                    autoreleasepool {
                                        let im = NSImage(contentsOfFile: root.appendingPathComponent(file))
                                        if let im = im {
                                            buffer = objcPixelBuffer(from: im)
                                        }
                                    }

                                    if let pixelBuffer = buffer {
                                        let deadline = DispatchTime.now() + 30
                                        while let writerInput, !writerInput.isReadyForMoreMediaData {
                                            guard writer.status == .writing, DispatchTime.now() < deadline else {
                                                writer.cancelWriting()
                                                return
                                            }
                                            Thread.sleep(forTimeInterval: 0.1)
                                        }
                                        guard pixelBufferAdaptor?.append(pixelBuffer, withPresentationTime: nextPresentationTimeStamp) == true else {
                                            writer.cancelWriting()
                                            return
                                        }
                                        buffer = nil

                                        nextPresentationTimeStamp = CMTimeAdd(nextPresentationTimeStamp, timing.frameDuration)
                                    } else {
                                        writer.cancelWriting()
                                        return
                                    }
                                }
                                if writer.status == .writing { writer.endSession(atSourceTime: nextPresentationTimeStamp) }
                                writerInput?.markAsFinished()
                            }
                            else {
                                N2LogStackTraceMessage("********** bitsPerSecond == 0")
                            }

                            guard writer.status == .writing else { return }
                            let finished = DispatchSemaphore(value: 0)
                            writer.finishWriting { finished.signal() }
                            if finished.wait(timeout: .now() + 60) == .timedOut {
                                writer.cancelWriting()
                                return
                            }
                            guard writer.status == .completed else { return }
                            do {
                                try FileManager.default.moveItem(atPath: draft.path, toPath: outFile as String)
                                let gaps = frames.gaps.withLock { $0 }
                                PortalMovieGap.ofMovies.withLock { $0[outFile as String] = gaps.isEmpty ? nil : gaps }
                            } catch {
                                if !FileManager.default.fileExists(atPath: outFile as String) {
                                    NSLog("Web Portal movie output unavailable")
                                }
                            }
                        }
                    }, catch: { e in
                        NSLog("***** writeMovie exception : %@", e)
                    })
                    NSLog("generateMovie: end")
                }
            }, catch: { e in
                NSLog("***** generate movie exception : %@", e)
            })

        }
    }

    @objc(produceMovieForSeries:fileURL:)
    func produceMovieForSeries(_ series: DicomSeries?, fileURL: NSString?) -> Data? { return raisingForObjectiveC { try movieData(for: series, fileURL: fileURL) } }

    func movieData(for series: DicomSeries?, fileURL: NSString?) throws -> Data? {
        let path = WebPortalConnection.tmpDirPath()
        FileManager.default.confirmDirectory(atPath: path)

        var dicomImageArray = (series?.value(forKey: "images") as? NSSet)?.allObjects as NSArray?

        var name = String(format: "%@", objcArg(self.parameter("xid"))) as NSString
        name = name.appendingFormat("-NBIM-%d", Int32(truncatingIfNeeded: dicomImageArray?.count ?? 0))

        var fileName = NSMutableString(string: name as String)
        objcReplaceNotAdmitted(fileName)
        fileName = NSMutableString(string: (path as NSString).appendingPathComponent(fileName as String))
        fileName.appendFormat(".%@", objcArg(fileURL?.pathExtension))

        let outFile = portalMovieFile(named: fileName)

        // A movie made before is answered as it is, unless it may have more images now.
        if (dicomImageArray?.count ?? 0) > 1,
           !FileManager.default.fileExists(atPath: outFile as String) || PortalMovieGap.mayBeFilled(inMovieAt: outFile as String, of: dicomImageArray as? [Any]) {
            // The order of the page of the frames, which also numbers them.
            dicomImageArray = (series?.sortedImages() as NSArray?) ?? dicomImageArray

            try self.makeMovie(objcMutableDictionary([(fileURL, "fileURL"), (fileName, "fileName"), (outFile, "outFile"), (self.parameters, "parameters"), (dicomImageArray, "dicomImageArray"), (NSNumber(value: true), "squarePixels")]))
        }

        return try? portalFileToSend(outFile as String)
    }


    // MARK: HTML

    @objc(processLoginHtml)
    public func processLoginHtml() {
        self.response.templateString = self.portal?.string(forPath: "login.html")
        self.response.mimeType = "text/html"
    }

    @objc(processIndexHtml)
    public func processIndexHtml() {
        self.response.templateString = self.portal?.string(forPath: "index.html")
        self.response.mimeType = "text/html"
    }

    @objc(processMainHtml)
    public func processMainHtml() { raisingForObjectiveC { try mainPage() } }

    func mainPage() throws {
        let response = self.response!
        let user = self.user
//            if (!user || user.uploadDICOM.boolValue)
//                [self resetPOST];

//            [self.independentDicomDatabase.managedObjectContext reset]; //We want fresh data : from the persistentstore

        let albums = NSMutableArray()
        for album in (self.independentDicomDatabase?.albums() as NSArray?) ?? NSArray() {
            let album = unsafeDowncast(album as AnyObject, to: DicomAlbum.self)
            if !objcIsEqualToString(album.value(forKey: "name") as? NSString, NSLocalizedString("Database", comment: "") as NSString) {
                autoreleasepool {
                    var numberOfStudies: Int32 = 0

                    _ = WebPortalUser.studies(for: user, album: album.name, sortBy: nil, fetchLimit: 1, fetchOffset: 0, numberOfStudies: &numberOfStudies)

                    if numberOfStudies >= 1 {
                        albums.add(album)
                    }

                    album.numberOfStudies = numberOfStudies
                }
            }
        }
        response.tokens.setObject(albums, forKey: "Albums" as NSString)
        try objcSetObject(response.tokens, WebPortalUser.studies(for: user, predicate: nil) as NSArray?, forKey: "Studies")

        response.templateString = self.portal?.string(forPath: "main.html")
        response.mimeType = "text/html"
    }

    func processDeleteObject(_ XID: NSString?) -> Bool {
        let response = self.response!
        let user = self.user

        if XID?.hasPrefix("POD:") ?? false {
            NSLog("-- Cannot delete a distant study: %@", objcArg(XID))
            return false
        }

        let dbObject = self.objectWithXID(XID) as AnyObject?

        var study: DicomStudy? = nil
        var series: DicomSeries? = nil

        if dbObject?.isKind(of: DicomStudy.self) ?? false {
            study = unsafeDowncast(dbObject!, to: DicomStudy.self)
        }

        if dbObject?.isKind(of: DicomSeries.self) ?? false {
            study = dbObject!.value(forKey: "study").map { unsafeDowncast($0 as AnyObject, to: DicomStudy.self) }
            series = unsafeDowncast(dbObject!, to: DicomSeries.self)
        }

        if let study = study {
            // A locked study stays, whole, as the database window keeps it.
            if study.lockedStudy?.boolValue ?? false {
                response.tokens.addError(NSLocalizedString("This study is locked: nothing was deleted. First, unlock it in the database window.", comment: "web portal: deleting a locked study, or one of its series, was refused"))
                return false
            }

            response.tokens.addMessage(String(format: NSLocalizedString("Images successfully deleted.", comment: "")))
            self.portal?.updateLogEntry(forStudy: study, withMessage: String(format: "Images deleted"), forUser: user?.name, ip: self.peerAddress)

            if let series = series {
                series.managedObjectContext?.delete(series)
                if (study.imageSeries() as NSArray?)?.count ?? 0 == 0 {
                    study.managedObjectContext?.delete(study)
                }
            } else {
                study.managedObjectContext?.delete(study)
            }

            let isStudyDeleted = study.isDeleted

            if let database = self.independentDicomDatabase, database.save() { DatabaseCleanupService.postRefreshNotifications(of: database) }

            return isStudyDeleted
        } else {
            self.response.tokens.addError(String(format: NSLocalizedString("Study not found", comment: "")))
        }

        return false
    }

    /// The series a send of `study` takes: those marked in the page. None marked
    /// is none to send when the page says it offers the choice, and the whole
    /// study otherwise: a study of one series, or a request of another program.
    private func seriesToSend(of study: DicomStudy, selected: NSArray) -> [DicomSeries] {
        let marked = selected.compactMap { $0 as? DicomSeries }
        if !marked.isEmpty || self.parameter("choosesSeries") != nil { return marked }
        return objcSet(study, "series").compactMap { $0 as? DicomSeries }
    }

    /// Where the page of a study offers to send it: the computer of the request
    /// and the nodes of Locations, as far as the account may.
    private func dicomSendDestinations() -> [PortalSendDestination] {
        let permissions = PortalPermissions(of: self.user)
        guard permissions.sendsImages else { return [] }
        let computer = PortalSendDestination(computerAt: self.peerAddress ?? "", port: self.dicomCStorePortString() ?? "")
        guard permissions.sendsToNodes else { return [computer] }
        return [computer] + DICOMNodeService.dicomNodes(sendOnly: true, queryRetrieveOnly: false).map(PortalSendDestination.init(node:))
    }

    @objc(processStudyHtml)
    public func processStudyHtml() { raisingForObjectiveC { try studyPage() } }

    func studyPage() throws {
        try self.studyPage(self.stringParameter("xid"))
    }

    @objc(processStudyHtml:)
    public func processStudyHtml(_ xid: NSString?) { raisingForObjectiveC { try studyPage(xid) } }

    func studyPage(_ xid: NSString?) throws {
        let response = self.response!
        let user = self.user

        // The former code typed whatever the XID names as a DicomStudy.
        var study = (self.objectWithXID(xid) as AnyObject?).map { unsafeDowncast($0, to: DicomStudy.self) }

        if study == nil {
            return
        }

        let selectedSeries = NSMutableArray()
        for selectedXID in WebPortalConnection.makeArray(self.parameter("selected")) {
            try objcAddObject(selectedSeries, self.objectWithXID(objcString(selectedXID)))
        }

        if let study = study, let user = user {
            self.remember(study, for: user)
        }

        if self.parameter("dicomSend") != nil, let study = study {
            guard PortalPermissions(of: user).sendsImages else { return self.refuse("send images") }
            // Only where the page offers to send: a form written by hand could
            // name any computer.
            if let destination = PortalSendDestination.named(by: self.stringParameter("dicomDestination") as String?, among: self.dicomSendDestinations()) {
                let sentSeries = self.seriesToSend(of: study, selected: selectedSeries)
                let selectedImages = NSMutableArray()
                for series in sentSeries {
                    if let sorted = series.sortedImages() { selectedImages.addObjects(from: sorted) }
                }

                if selectedImages.count > 0 {
                    self.sendImages(selectedImages, toDicomNode: destination.entry as NSDictionary)
                    response.tokens.addMessage(String(format: NSLocalizedString("DICOM send to node %@ requested (series: %d).", comment: "Web Portal, study, dicom send: the send was asked for, how it ends is in the log (1st %@ is the AE title of the node, 2nd the number of series)"), objcHTML(destination.aeTitle), Int32(sentSeries.count)))
                } else {
                    response.tokens.addError(NSLocalizedString("Dicom send failed: no images selected. Select one or more series.", comment: "Web Portal, study, dicom send, error"))
                }
            } else {
                self.portal?.updateLogEntry(forStudy: study, withMessage: "DICOM Send refused: the destination is not one of the account", forUser: user?.name, ip: self.peerAddress)
                response.tokens.addError(NSLocalizedString("Dicom send failed: cannot identify node.", comment: "Web Portal, study, dicom send, error"))
            }
        }

        if self.parameter("WADOURLsRetrieve") != nil && study != nil && PreferencesSource.process.preferences[NetworkPreferences.wadoServer] {
            let selectedImages = NSMutableArray()
            for s in selectedSeries {
                if let sorted = unsafeDowncast(s as AnyObject, to: DicomSeries.self).sortedImages() { selectedImages.addObjects(from: sorted) }
            }

            if selectedImages.count > 0 {
//                    NSString *protocol = [[NSUserDefaults standardUserDefaults] boolForKey:@"encryptedWebServer"] ? @"https" : @"http";
                var wadoSubUrl: NSString = "wado" // See Web Server Preferences

                if wadoSubUrl.hasPrefix("/") {
                    wadoSubUrl = wadoSubUrl.substring(from: 1) as NSString
                }

                let baseURL = String(format: "%@/%@?requestType=WADO", objcArg(self.portalURL()), wadoSubUrl) as NSString

                let WADOURLs = NSMutableString()
                let token = self.wadoAddressToken

                HorosObjCException.caught({
                    for image in selectedImages {
                        let image = unsafeDowncast(image as AnyObject, to: DicomImage.self)
                        WADOURLs.append(baseURL.appendingFormat("&studyUID=%@&seriesUID=%@&objectUID=%@&contentType=application/dicom%@\r", objcArg(image.series?.study?.studyInstanceUID), objcArg(image.series?.seriesDICOMUID), objcArg(image.sopInstanceUID()), "&useOrig=true" + token) as String)
                    }
                }, catch: { e in
                    _N2LogExceptionImpl(e, true, "-[WebPortalConnection(Data) processStudyHtml:]")
                })

                response.data = WADOURLs.data(using: String.Encoding.utf8.rawValue)
                response.mimeType = "application/dcmURLs"
                response.mutableHTTPHeaders.setObject(String(format: "attachment; filename=%@.dcmURLs", objcArg((selectedSeries.lastObject as AnyObject?)?.value(forKeyPath: "study.name"))), forKey: "Content-Disposition" as NSString)
                return
            }
            else {
                response.tokens.addError(NSLocalizedString("WADO URL Retrieve failed: no images selected. Select one or more series.", comment: "Web Portal, study, dicom send, error"))
            }
        }

        if objcIsEqualToString(self.stringParameter("message"), "delete") && self.parameter("seriesToDelete") != nil && study != nil {
            guard PortalPermissions(of: user).deletesImages else { return self.refuse("delete images") }
            if self.processDeleteObject(self.stringParameter("seriesToDelete")) {
                study = nil
            }
        }

        if self.parameter("shareStudy") != nil, let study = study {
            if user == nil || (user?.shareStudyWithUser?.boolValue ?? false) {
                let shareStudyDestination = self.stringParameter("shareStudyDestination")
                var destUser: AnyObject? = nil

                if objcIsEqualToString(shareStudyDestination, "NEW") {
                    if user == nil || (user?.createTemporaryUser?.boolValue ?? false) {
                        HorosObjCException.caught({
                            destUser = self.portal?.webPortalDataNewUser(withEmail: self.stringParameter("shareDestinationCreateTempEmail"))
                        }, catch: { e in
                            self.response.tokens.addError(String(format: NSLocalizedString("Couldn't create temporary user: %@", comment: ""), objcHTML(e.reason)))
                        })
                    }
                    else {
                        response.tokens.addError(NSLocalizedString("Study share failed: not authorized.", comment: "Web Portal, study, share, error"))
                    }
                }
                else {
                    destUser = self.objectWithXID(shareStudyDestination) as AnyObject?
                }

                if let destUser = destUser, destUser.isKind(of: WebPortalUser.self) {
                    let destUser = unsafeDowncast(destUser, to: WebPortalUser.self)
                    // Only a study that is shared is told of and logged.
                    if self.share(study, with: destUser) {
                        _ = self.portal?.sendNotificationsEmails(to: [destUser], aboutStudies: [study], predicate: nil, customText: self.stringParameter("message") as String?, from: user)
                        self.portal?.updateLogEntry(forStudy: study, withMessage: String(format: "Share Study with User: %@", objcArg(destUser.name)), forUser: user?.name, ip: self.peerAddress)
                    }
                } else {
                    response.tokens.addError(NSLocalizedString("Study share failed: cannot identify user.", comment: "Web Portal, study, share, error"))
                }
            }
            else {
                response.tokens.addError(NSLocalizedString("Study share failed: not authorized.", comment: "Web Portal, study, share, error"))
            }
        }

        if let study = study {
            try objcSetObject(response.tokens, WebPortalProxy.create(with: study, transformer: DicomStudyTransformer.create()), forKey: "Study")
            response.tokens.setObject(String(format: NSLocalizedString("%@ - %@ - %@", comment: "Web Portal, study, title format (1st %@ is study.name, 2nd is study.studyName, 3rd date)"), objcArg(study.name), objcArg(study.studyName), objcArg(objcStringFromDate(UserDefaults.dateTimeFormatter(), study.date))), forKey: "PageTitle" as NSString)
        }
        else {
            response.tokens.setObject(String(format: NSLocalizedString("Study Deleted", comment: "")), forKey: "PageTitle" as NSString)
        }

        self.portal?.updateLogEntry(forStudy: study, withMessage: "Browsing Study", forUser: user?.name, ip: self.peerAddress)

        do {
            try HorosObjCException.throwing(WebPortalPageError.raised) {
                let browse = self.stringParameter("browse")
                let search = self.stringParameter("search")
                let album = self.stringParameter("album")
                var studyListLinkLabel = NSLocalizedString("Study list", comment: "")
                if (search?.length ?? 0) > 0 {
                    studyListLinkLabel = String(format: NSLocalizedString("Search results for: %@", comment: ""), objcArg(search))
                } else if (album?.length ?? 0) > 0 {
                    studyListLinkLabel = String(format: NSLocalizedString("Album: %@", comment: ""), objcArg(album))
                } else if objcIsEqualToString(browse, "6hours") {
                    studyListLinkLabel = NSLocalizedString("Last 6 Hours", comment: "")
                } else if objcIsEqualToString(browse, "today") {
                    studyListLinkLabel = NSLocalizedString("Today", comment: "")
                }

                if objcIsEqualToString(self.stringParameter("back"), "main") {
                    studyListLinkLabel = NSLocalizedString("Home", comment: "")
                    response.tokens.setObject(HorosWebPortalDataLiteral("main")!, forKey: "backLink" as NSString)
                }
                else {
                    response.tokens.setObject(HorosWebPortalDataLiteral("studyList")!, forKey: "backLink" as NSString)
                }

                response.tokens.setObject(studyListLinkLabel, forKey: "BackLinkLabel" as NSString)

                // Series

                let seriesArray = NSMutableArray()
                for s in (study?.imageSeries() as NSArray?) ?? NSArray() {
                    try objcAddObject(seriesArray, WebPortalProxy.create(with: s as? NSObject, transformer: DicomSeriesTransformer.create()))
                }
                response.tokens.setObject(seriesArray, forKey: "Series" as NSString)

                // DICOM destinations

                let dicomDestinations = self.dicomSendDestinations().map { destination -> NSDictionary in
                    let description: String
                    if let node = destination.node {
                        let name = node.nodeDescription ?? ""
                        description = self.requestIsIOS() ? name : "\(name) [\(destination.address):\(destination.port)]"
                    } else {
                        description = self.requestIsIOS() ? NSLocalizedString("This Device", comment: "") : String(format: NSLocalizedString("This Computer [%@:%@]", comment: ""), destination.address, destination.port)
                    }
                    return ["address": destination.address, "port": destination.port, "aeTitle": destination.aeTitle, "syntax": destination.transferSyntax, "description": description]
                }
                response.tokens.setObject(dicomDestinations as NSArray, forKey: "DicomDestinations" as NSString)

                // Share

                let shareDestinations = NSMutableArray()
                if user == nil || (user?.shareStudyWithUser?.boolValue ?? false) {
                    let idatabase = self.independentWebDatabase
                    let users = (idatabase?.objects(forEntity: idatabase?.userEntity()) as NSArray?)?.sortedArray(using: [NSSortDescriptor(key: "name", ascending: true)]) as NSArray?

                    for u in users ?? NSArray() {
                        if (u as AnyObject) !== self.user {
                            try objcAddObject(shareDestinations, WebPortalProxy.create(with: u as? NSObject, transformer: WebPortalUserTransformer.create()))
                        }
                    }
                }
                response.tokens.setObject(shareDestinations, forKey: "ShareDestinations" as NSString)

            }
        } catch {
            let e = WebPortalPageError.exception(for: error)
            NSLog("Error: [WebPortalResponse processStudyHtml:] %@", e)
        }

        response.templateString = self.portal?.string(forPath: "study.html")
        response.mimeType = "text/html"
    }

    @objc(processLogsListHtml)
    public func processLogsListHtml() { raisingForObjectiveC { try logsListPage() } }

    func logsListPage() throws {
        let response = self.response!
        let user = self.user

        if !(user?.isAdmin?.boolValue ?? false) {
            response.setStatusCode(401)
            self.portal?.updateLogEntry(forStudy: nil, withMessage: "Attempt to see logs without being an admin", forUser: user?.name, ip: self.peerAddress)
            return
        }

        var logsArray: NSArray? = nil

        if self.parameter("externalIPs") != nil {
            response.tokens.setObject(NSLocalizedString("Logs - External IPs", comment: ""), forKey: "PageTitle" as NSString)

            logsArray = self.independentDicomDatabase?.objects(forEntity: "LogEntry", predicate: NSPredicate(format: "type == %@ AND NOT originName BEGINSWITH '172.' AND NOT originName BEGINSWITH '10.' AND NOT originName BEGINSWITH '192.168.' AND NOT originName BEGINSWITH '127.' AND NOT originName LIKE '::1'", "Web"), error: nil, fetchLimit: 2000, sortDescriptors: [NSSortDescriptor(key: "startTime", ascending: false)]) as NSArray?
        }
        else {
            response.tokens.setObject(NSLocalizedString("Logs", comment: ""), forKey: "PageTitle" as NSString)

            logsArray = self.independentDicomDatabase?.objects(forEntity: "LogEntry", predicate: NSPredicate(format: "type == %@", "Web"), error: nil, fetchLimit: 2000, sortDescriptors: [NSSortDescriptor(key: "startTime", ascending: false)]) as NSArray?
        }

        try objcSetObject(response.tokens, logsArray, forKey: "Logs")

        response.templateString = self.portal?.string(forPath: "admin/logs.html")
        response.mimeType = "text/html"
    }

    @objc(processStudyListHtml)
    public func processStudyListHtml() { raisingForObjectiveC { try studyListPage() } }

    func studyListPage() throws {
        let response = self.response!

        if self.parameter("delete") != nil {
            guard PortalPermissions(of: self.user).deletesImages else { return self.refuse("delete images") }
            _ = self.processDeleteObject(self.stringParameter("delete"))
        }

        if self.studyList_requestsDeniedAlbum() { return self.refuse("open an album") }
        if self.studyList_requestsUnknownAlbum() {
            response.setStatusCode(404)
            return
        }

        var title: NSString? = nil
        try objcSetObject(response.tokens, self.studyList_requestedStudies(&title), forKey: "Studies")
        if let title = title { response.tokens.setObject(title, forKey: "PageTitle" as NSString) }
        response.templateString = self.portal?.string(forPath: "studyList.html")
        response.mimeType = "text/html"
    }

    @objc(processKeyROIsImagesHtml)
    public func processKeyROIsImagesHtml() { raisingForObjectiveC { try keyROIsImagesPage() } }

    func keyROIsImagesPage() throws {
        let response = self.response!

        let oxid = self.objectWithXID(self.stringParameter("xid")) as AnyObject?
        if let oxid = oxid, oxid.isKind(of: DicomStudy.self) {
            let study = unsafeDowncast(oxid, to: DicomStudy.self)

            try objcSetObject(response.tokens, WebPortalProxy.create(with: study, transformer: DicomStudyTransformer.create()), forKey: "Study")
            response.tokens.setObject(String(format: "%@ - %@", objcArg(study.name), NSLocalizedString("Key Images and ROI Images", comment: "")), forKey: "PageTitle" as NSString)
            response.tokens.setObject(String(format: "%@ - %@", objcArg(study.name), objcArg(study.studyName)), forKey: "BackLinkLabel" as NSString)
        }

        response.templateString = self.portal?.string(forPath: "keyroisimages.html")
        response.mimeType = "text/html"
    }

    @objc(processSeriesHtml)
    public func processSeriesHtml() { raisingForObjectiveC { try seriesPage() } }

    func seriesPage() throws {
        if let operation = stringParameter("volume") {
            try volumeResponse(operation as String)
            return
        }
        let response = self.response!

        let oxid = self.objectWithXID(self.stringParameter("xid")) as AnyObject?
        if let oxid = oxid, oxid.isKind(of: DicomSeries.self) {
            let series = unsafeDowncast(oxid, to: DicomSeries.self)

            try objcSetObject(response.tokens, WebPortalProxy.create(with: series, transformer: DicomSeriesTransformer.create()), forKey: "Series")
            response.tokens.setObject(String(format: "%@ - %@", objcArg(series.name), objcArg(series.id?.stringValue)), forKey: "PageTitle" as NSString)
            response.tokens.setObject(String(format: "%@ - %@", objcArg(series.study?.name), objcArg(series.study?.studyName)), forKey: "BackLinkLabel" as NSString)
        }

        response.templateString = self.portal?.string(forPath: "series.html")
        response.mimeType = "text/html"
    }

    @objc(sendEmailOnMainThread:)
    func sendEmailOnMainThread(_ dict: NSDictionary?) {
        // The same delivery as the portal's other emails, which tells how it ended.
        WebPortalMailDelivery.process.send(PortalMail(body: dict?.object(forKey: "template") as? String, headers: dict?.object(forKey: "headers") as? [String: Any]))
    }

    @objc(processPasswordForgottenHtml)
    public func processPasswordForgottenHtml() {
        let response = self.response!

        guard let portal = self.portal, portal.passwordRestoreAllowed,
              !PreferencesSource.process.preferences[WebPortalPreferences.requiresSecondFactor] else {
            return
        }

        func typed(_ field: String) -> String {
            return (self.parameter(field) as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let name = typed("username"), email = typed("email")
        if typed("action") == "restorePassword", !name.isEmpty || !email.isEmpty {
            let db = self.independentWebDatabase
            let preferences = PreferencesSource.process.preferences
            let title = preferences[WebPortalPreferences.title] ?? ""
            let reset = WebPortalPasswordReset(
                title: title.isEmpty ? NSLocalizedString("IsiX DICOM Viewer Web Portal", comment: "Web Portal, general default title") : title,
                address: self.portal?.url() ?? "",
                sender: preferences[WebPortalPreferences.notificationsEmailsSender] ?? "",
                refuses: { WebPortalMailDelivery.process.refuses($0) },
                send: { WebPortalMailDelivery.process.send($0) },
                links: portal.passwordResetLinks,
                log: { self.portal?.updateLogEntry(forStudy: nil, withMessage: $0, forUser: $1, ip: self.peerAddress) })
            let outcome = reset.request(from: self.peerAddress ?? "", for: name + " " + email) {
                WebPortalUserLookup.account(forName: name, email: email) {
                    db?.objects(forEntity: db?.userEntity(), predicate: $0) as? [NSManagedObject] ?? []
                } as? WebPortalUser
            }
            switch outcome {
            case .tooManyRequests:
                response.setStatusCode(429)
                return
            case .mailUnavailable:
                response.tokens.addError(NSLocalizedString("The reset link could not be sent. Contact the administrator of this server.", comment: "Web portal, password forgotten"))
            case .answered:
                // As long for a name that exists as for one that does not.
                Thread.sleep(forTimeInterval: 3)
                response.tokens.addMessage(NSLocalizedString("If an account matches this information, its owner will shortly receive an email with a reset link.", comment: "Web portal, password forgotten"))
            }
        }

        response.tokens.setObject(NSLocalizedString("Forgotten Password", comment: "Web portal, password forgotten, title"), forKey: "PageTitle" as NSString)
        response.templateString = self.portal?.string(forPath: "password_forgotten.html")
        response.mimeType = "text/html"
    }

    // MARK: Administration HTML

    @objc(processAdminIndexHtml)
    public func processAdminIndexHtml() { raisingForObjectiveC { try adminIndexPage() } }

    func adminIndexPage() throws {
        let response = self.response!
        let user = self.user

        if !(user?.isAdmin?.boolValue ?? false) {
            response.setStatusCode(401)
            self.portal?.updateLogEntry(forStudy: nil, withMessage: "Attempt to access admin area without being an admin", forUser: user?.name, ip: self.peerAddress)
            return
        }

        response.tokens.setObject(NSLocalizedString("Administration", comment: "Web Portal, admin, index, title"), forKey: "PageTitle" as NSString)

        let idatabase = self.independentWebDatabase
        try objcSetObject(response.tokens, (idatabase?.objects(forEntity: idatabase?.userEntity()) as NSArray?)?.sortedArray(using: [NSSortDescriptor(key: "name", ascending: true)]) as NSArray?, forKey: "Users")

        response.templateString = self.portal?.string(forPath: "admin/index.html")
        response.mimeType = "text/html"
    }

    // MARK: JSON

    @objc(processStudyListJson)
    public func processStudyListJson() {
        let response = self.response!
        if self.studyList_requestsDeniedAlbum() { return self.refuse("open an album") }
        if self.studyList_requestsUnknownAlbum() {
            response.setStatusCode(404)
            return
        }
        let studies = self.studyList_requestedStudies(nil)

//            [self.portal.dicomDatabase.managedObjectContext lock];
        HorosObjCException.caught({
            let r = NSMutableArray()
            for study in studies ?? NSArray() {
                // A distant study (PACS On Demand) is answered the DicomStudy messages too.
                let study = unsafeDowncast(study as AnyObject, to: DicomStudy.self)
                let s = NSMutableDictionary()

                s.setObject(objcNonNull(study.name), forKey: "name" as NSString)
                s.setObject(NSNumber(value: Int32(truncatingIfNeeded: objcSetCount(study, "series"))).stringValue, forKey: "seriesCount" as NSString)
                // A study without a date (a DICOMDIR without StudyDate) is listed with an
                // empty date, like the other fields; a nil raised and lost the whole list.
                s.setObject(objcNonNull(objcStringFromDate(UserDefaults.dateTimeFormatter(), study.date)), forKey: "date" as NSString)
                s.setObject(objcNonNull(study.studyName), forKey: "studyName" as NSString)
                s.setObject(objcNonNull(study.modality), forKey: "modality" as NSString)

                // (NSString*)study.stateText: a number, replaced by its label when not zero
                var stateText: AnyObject? = study.stateText
                if objcIntValue(stateText) != 0 {
                    stateText = StudyStates.name(ofStored: Int(objcIntValue(stateText))) as NSString?
                }
                s.setObject(stateText ?? ("" as NSString), forKey: "stateText" as NSString)

                s.setObject(objcNonNull(study.studyInstanceUID), forKey: "studyInstanceUID" as NSString)
                let origin = DicomDatabase(for: study.managedObjectContext)
                s.setObject(FederatedSearch.displayOrigin(name: origin?.name, path: origin?.baseDirPath), forKey: "origin" as NSString)
                s.setObject(FederatedSearch.permissionLabel(forPredicate: self.user?.studyPredicate), forKey: "permission" as NSString)

                r.add(s)
            }

            response.setDataWith(r.jsonRepresentation() as String?)
        }, catch: { e in
            NSLog("Error: [WebPortalResponse processStudyListJson:] %@", e)
        })
//            [self.portal.dicomDatabase.managedObjectContext unlock];
    }

    @objc(processSeriesJson)
    public func processSeriesJson() {
        let response = self.response!
        let seriesObject = self.objectWithXID(self.stringParameter("xid")) as AnyObject?
        guard let series = seriesObject.map({ unsafeDowncast($0, to: DicomSeries.self) }) else {
            return
        }

        var imagesArray = objcSet(series, "images").allObjects as NSArray
        HorosObjCException.caught({ // Sort images with "instanceNumber"
            let sort = NSSortDescriptor(key: "instanceNumber", ascending: true)
            let sortDescriptors = [sort]
            imagesArray = imagesArray.sortedArray(using: sortDescriptors) as NSArray
        }, catch: { _ in /* ignore */ })


//            [self.portal.dicomDatabase.managedObjectContext lock];
        HorosObjCException.caught({
            let jsonImagesArray = NSMutableArray()
            for image in imagesArray {
                let image = unsafeDowncast(image as AnyObject, to: DicomImage.self)
                if let sopInstanceUID = image.sopInstanceUID() {
                    jsonImagesArray.add(sopInstanceUID)
                }
            }
            response.setDataWith(jsonImagesArray.jsonRepresentation() as String?)
        }, catch: { e in
            NSLog("***** jsonImageListForImages exception: %@", e)
        })
//            [self.portal.dicomDatabase.managedObjectContext unlock];
    }

    @objc(processAlbumsJson)
    public func processAlbumsJson() {
        guard PortalPermissions(of: self.user).seesAlbums else { return self.refuse("list the albums") }
        let response = self.response!
        let jsonAlbumsArray = NSMutableArray()

        for album in (self.independentDicomDatabase?.albums() as NSArray?) ?? NSArray() {
            let album = unsafeDowncast(album as AnyObject, to: DicomAlbum.self)
            if !objcIsEqualToString(album.name as NSString?, NSLocalizedString("Database", comment: "") as NSString) {
                let albumDictionary = NSMutableDictionary()

                albumDictionary.setObject(objcNonNull(album.name), forKey: "name" as NSString)
                let queryValueAllowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
                albumDictionary.setObject(objcNonNull(album.name?.addingPercentEncoding(withAllowedCharacters: queryValueAllowed)), forKey: "nameURLSafe" as NSString)

                if (album.smartAlbum?.int32Value ?? 0) == 1 {
                    albumDictionary.setObject("SmartAlbum", forKey: "type" as NSString)
                } else {
                    albumDictionary.setObject("Album", forKey: "type" as NSString)
                }

                jsonAlbumsArray.add(albumDictionary)
            }
        }

        response.setDataWith(jsonAlbumsArray.jsonRepresentation() as String?)
    }

    @objc(processSeriesListJson)
    public func processSeriesListJson() {
        let response = self.response!
        let studyObject = self.objectWithXID(self.stringParameter("xid")) as AnyObject?
        guard let study = studyObject.map({ unsafeDowncast($0, to: DicomStudy.self) }) else {
            return
        }

        let jsonSeriesArray = NSMutableArray()

//            [self.portal.dicomDatabase.managedObjectContext lock];
        do {
            try HorosObjCException.throwing(WebPortalPageError.raised) {
                for s in (study.imageSeries() as NSArray?) ?? NSArray() {
                    let s = unsafeDowncast(s as AnyObject, to: DicomSeries.self)
                    let seriesDictionary = NSMutableDictionary()

                    try objcSetObject(seriesDictionary, s.seriesInstanceUID, forKey: "seriesInstanceUID")
                    try objcSetObject(seriesDictionary, s.seriesDICOMUID, forKey: "seriesDICOMUID")

                    let dicomImageArray = objcSet(s, "images").allObjects as NSArray
                    let imObject: Any? = dicomImageArray.count == 1 ? dicomImageArray.lastObject : dicomImageArray.object(at: dicomImageArray.count / 2)
                    let im = imObject.map { unsafeDowncast($0 as AnyObject, to: DicomImage.self) }

                    try objcSetObject(seriesDictionary, im?.sopInstanceUID(), forKey: "keyInstanceUID")

                    jsonSeriesArray.add(seriesDictionary)
                }
            }
        } catch {
            let e = WebPortalPageError.exception(for: error)
            NSLog("******* jsonSeriesListForSeries exception: %@", e)
        }
//            [self.portal.dicomDatabase.managedObjectContext unlock];

        response.setDataWith(jsonSeriesArray.jsonRepresentation() as String?)
    }


    // MARK: WADO

    /// Where the images were kept before WADOImageCache; the selector is one
    /// the former SDK has.
    @objc(wadoCache)
    func wadoCache() -> NSMutableDictionary? {
        let WadoCacheKey = "WADO Cache"
        var dict: NSMutableDictionary? = nil
        portalSynchronized(self.portal?.cache) {
            dict = self.portal?.cache?.object(forKey: WadoCacheKey) as? NSMutableDictionary
            if dict == nil {
                dict = NSMutableDictionary()
                self.portal?.cache?.setObject(dict!, forKey: WadoCacheKey as NSString)
            }
        }
        return dict
    }

    @objc(wadoSOPInstanceUIDCache)
    func wadoSOPInstanceUIDCache() -> NSMutableDictionary? {
        let WadoSOPInstanceUIDCacheKey = "WADO SOPInstanceUID Cache"
        var dict: NSMutableDictionary? = nil
        portalSynchronized(self.portal?.cache) {
            dict = self.portal?.cache?.object(forKey: WadoSOPInstanceUIDCacheKey) as? NSMutableDictionary
            if dict == nil {
                dict = NSMutableDictionary(capacity: WadoSOPInstanceUIDCacheSize)
                self.portal?.cache?.setObject(dict!, forKey: WadoSOPInstanceUIDCacheKey as NSString)
            }
        }
        return dict
    }

    /// The image a WADO request names, as the database has it now, or what
    /// `find` answers. The UID of an image has no index, so the identifier of
    /// what was found is kept for the next requests. Its row is asked of the
    /// store each time: the study may have been deleted since, and then what is
    /// held of its image goes too. `isKnown` for one already asked for.
    private func wadoImage(for key: NSArray, finding find: () -> DicomImage?) -> (image: DicomImage?, isKnown: Bool) {
        let known = self.wadoSOPInstanceUIDCache()
        if let id = portalSynchronized(known, { known?.object(forKey: key) as? NSManagedObjectID }) {
            let rows = self.independentDicomDatabase?.objects(forEntity: DicomDatabaseImageEntityName, predicate: NSPredicate(format: "SELF == %@", id))
            if let image = rows?.first as? DicomImage { return (image, true) }
            self.portal?.wadoImages.remove(id)
            portalSynchronized(known) { known?.removeObject(forKey: key) }
        }

        guard let image = find() else { return (nil, false) }
        portalSynchronized(known) {
            if (known?.count ?? 0) > WadoSOPInstanceUIDCacheSize { known?.removeAllObjects() }
            known?.setObject(image.objectID, forKey: key)
        }
        return (image, false)
    }

    /// Whether a WADO request comes from somebody the portal identifies, and
    /// the account it reads for: the one of the session whose token the address
    /// carries, or the one signed in. A portal without sign-in gives tokens to
    /// visitors without an account, who see every study.
    private func wadoReader() -> (isIdentified: Bool, account: WebPortalUser?) {
        guard let session = self.portal?.session(forWADOToken: self.stringParameter("token") as String?) else {
            return (self.user != nil, self.user)
        }
        guard let id = session.object(forKey: SessionUserIDKey) as? NSManagedObjectID else {
            return (!(self.portal?.authenticationRequired ?? true), nil)
        }
        let account = self.independentWebDatabase?.managedObjectContext.flatMap { WebPortalUser.existing(id, in: $0) }
        return (account != nil, account)
    }

    /// Whether the pages of `account` show the study. The filter and the
    /// studies of the account answer most requests; the other studies of its
    /// patients need the database.
    private func mayRead(_ study: DicomStudy?, as account: WebPortalUser) -> Bool {
        guard let study else { return false }
        return self.federatedUser(account, mayAccessStudy: study) || self.isListed(study, for: account)
    }

    /// What ends the addresses of images the portal hands out, for a viewer
    /// that asks for them without a cookie. They stop working with the session.
    private var wadoAddressToken: String {
        guard PreferencesSource.process.preferences[NetworkPreferences.wadoRequestRequireValidToken],
              let token = self.session?.wadoToken else { return "" }
        return "&token=" + token
    }

    /// The files of `images` in one archive, made at `path` and removed once
    /// read. Nil, and an error of the server as the answer, when it could not
    /// be made whole: who gets it could not tell that images are missing.
    private func archivedFiles(of images: NSArray, at path: NSString?, password: String? = nil) -> Data? {
        guard let path = path as String? else { return nil }
        defer { try? FileManager.default.removeItem(atPath: path) }
        // An image without a path stays in the list, as a file that is not there.
        let files = (images.value(forKey: "completePath") as? [Any] ?? []).map { $0 as? String ?? "" }
        do {
            try ProtectedZipArchiver().archiveFlat(files: files, to: path, password: password).get()
            return try portalFileToSend(path)
        } catch {
            NSLog("****** Web Portal: the archive of %d files was not made: %@", files.count, error.localizedDescription)
            self.response.setStatusCode(500)
            return nil
        }
    }

    // wado?requestType=WADO&studyUID=XXXXXXXXXXX&seriesUID=XXXXXXXXXXX&objectUID=XXXXXXXXXXX
    // 127.0.0.1:3333/wado?requestType=WADO&frameNumber=1&studyUID=2.16.840.1.113669.632.20.1211.10000591592&seriesUID=1.3.6.1.4.1.19291.2.1.2.2867252960399100001&objectUID=1.3.6.1.4.1.19291.2.1.3.2867252960616100004
    @objc(processWado)
    public func processWado() { raisingForObjectiveC { try wadoPage() } }

    func wadoPage() throws {
        let response = self.response!
        let user = self.user

        if !(self.portal?.wadoEnabled ?? false) {
            self.response.setStatusCode(403)
            self.response.setDataWith(NSLocalizedString("IsiX DICOM Viewer cannot fulfill your request because the WADO service is disabled.", comment: ""))
            return
        }

        if !objcIsEqualToString(self.stringParameter("requestType")?.lowercased as NSString?, "wado") {
            self.response.setStatusCode(404)
            return
        }

        // The objects and the archives leave as they are stored, with the patient in
        // them: who asks for them without must not take one for anonymous.
        if WADORequestRules.asksForAnonymization(self.stringParameter("anonymize") as String?) {
            self.response.setStatusCode(501)
            self.response.setDataWith(NSLocalizedString("The WADO service of IsiX DICOM Viewer does not anonymize. Nothing was sent, because the request asks for anonymize=yes.", comment: "Answer to a WADO request; anonymize=yes is a parameter of the request and stays as it is"))
            return
        }

        // The account whose studies the request may have; nil when it may have any.
        var account: WebPortalUser?
        if PreferencesSource.process.preferences[NetworkPreferences.wadoRequestRequireValidToken] {
            let allowed: Bool
            if self.portal?.isWADOOnly ?? false {
                // It has no accounts to identify anybody by: whoever names the
                // study, the series and the image has them.
                allowed = ["studyUID", "seriesUID", "objectUID"].allSatisfy { (self.stringParameter($0)?.length ?? 0) > 0 }
            } else {
                (allowed, account) = self.wadoReader()
            }
            if !allowed {
                Thread.sleep(forTimeInterval: 1)
                self.response.setStatusCode(401)
                self.response.setDataWith(NSLocalizedString("Unauthorized WADO access - no valid token or incomplete request", comment: ""))
                return
            }
        }

        let studyUID = self.stringParameter("studyUID")
        let seriesUID = self.stringParameter("seriesUID")
        let objectUID = self.stringParameter("objectUID")

        if objectUID == nil && ((seriesUID?.length ?? 0) > 0 || (studyUID?.length ?? 0) > 0) { // This is a 'special case', not officially supported by DICOM standard : we take all the series or study objects -> zip them -> send them
            let study = self.studyForStudyInstanceUID(studyUID, server: nil)
            if let account, let study, !self.mayRead(study, as: account) {
                self.response.setStatusCode(403)
                return
            }

            // Who is signed in would save the file. With the token of the address
            // alone it is the application that asks, which files the images.
            if user?.encryptedZIP?.boolValue ?? false {
                self.response.setStatusCode(403)
                self.response.setDataWith(WebPortalEncryptedArchive.refusal)
                return
            }

            var allSeries = (study?.value(forKey: "series") as? NSSet)?.allObjects as NSArray?

            if let seriesUID = seriesUID {
                allSeries = allSeries?.filtered(using: NSPredicate(format: "seriesDICOMUID == %@", seriesUID)) as NSArray?
            }

            var allImages = NSArray()
            for series in allSeries ?? NSArray() {
                allImages = allImages.addingObjects(from: (((series as AnyObject).value(forKey: "images") as? NSSet)?.allObjects) ?? []) as NSArray
            }

            if allImages.count > 0 {
                // Zip them

                // The portal's own temporary folder: in /tmp, named after the study,
                // another user could put the archive in place.
                var destFile: NSString? = WebPortalConnection.tmpDirPath() as NSString

                destFile = objcAppendingPathComponent(destFile, objcFilenameString((allImages.lastObject as AnyObject?)?.value(forKeyPath: "series.study.name")))

                destFile = destFile?.appendingFormat("-%d", uniqueInc.wrappingAdd(1, ordering: .sequentiallyConsistent).oldValue) as NSString?

                // The archive itself has always been a plain zip; only the label was
                // application specific, and it was sent to every client.
                let archiveFormat = WebPortalArchiveFormat.format(forRequestedPath: self.requestedPath, parameters: self.parameters as? [String: Any], clientIsMacOS: self.requestIsMacOS())
                destFile = try objcAppendingPathExtension(destFile, archiveFormat.pathExtension)

                guard let archive = self.archivedFiles(of: allImages, at: destFile) else { return }

                let archiveStudyName = (allImages.lastObject as AnyObject?)?.value(forKeyPath: "series.study.name")

                self.response.data = archive
                self.response.setStatusCode(0)
                self.response.mimeType = archiveFormat.mimeType
                // Without this the client saved the archive under the last path
                // component of the URL, whatever the study is called.
                self.response.mutableHTTPHeaders.setObject(archiveFormat.contentDisposition(forStudyName: archiveStudyName as? String), forKey: "Content-Disposition" as NSString)

                self.portal?.updateLogEntry(forStudy: study, withMessage: "WADO Send", forUser: user?.name, ip: self.peerAddress)

                return
            }
        }

        let contentType = (self.stringParameter("contentType")?.lowercased as NSString?)?.components(separatedBy: ",").first as NSString?
        let rows = objcIntValue(self.parameter("rows"))
        let columns = objcIntValue(self.parameter("columns"))
        let windowCenter = objcIntValue(self.parameter("windowCenter"))
        let windowWidth = objcIntValue(self.parameter("windowWidth"))
        // The database has an image for each frame. A whole object, asked as it
        // is or as a movie, has no frame to choose.
        let isWholeObject = objcIsEqualToString(contentType, "application/dicom") || objcIsEqualToString(contentType, "video/mpeg")
        guard let frame = isWholeObject ? 0 : WADORequestRules.frameIndex(ofNumber: self.stringParameter("frameNumber") as String?) else {
            response.setStatusCode(404)
            return
        }
        var imageQuality = DCMCompressionQuality.lossless.rawValue

        let imageQualityParam = self.stringParameter("imageQuality")
        if let imageQualityParam = imageQualityParam {
            let imageQualityParamInt = imageQualityParam.intValue
            if imageQualityParamInt > 80 {
                imageQuality = DCMCompressionQuality.lossless.rawValue
            } else if imageQualityParamInt > 60 {
                imageQuality = DCMCompressionQuality.high.rawValue
            } else if imageQualityParamInt > 30 {
                imageQuality = DCMCompressionQuality.medium.rawValue
            } else if imageQualityParamInt >= 0 {
                imageQuality = DCMCompressionQuality.low.rawValue
            }
        }

        let transferSyntax = self.stringParameter("transferSyntax")?.lowercased as NSString?
        let useOrig = self.stringParameter("useOrig")?.lowercased as NSString?

        guard let uid = objectUID as String?, !uid.isEmpty, let encoded = DicomImage.sopInstanceUIDEncode(uid) else {
            response.setStatusCode(404)
            return
        }
        let cacheKey = [studyUID as String? ?? "", seriesUID as String? ?? "", uid, String(frame)] as NSArray

        do {
            try HorosObjCException.throwing(WebPortalPageError.raised) {
                let (image, isKnown) = self.wadoImage(for: cacheKey) {
                    // Resolve only this instance, even for requests without a
                    // study. A local series may contain several original series
                    // identifiers, so preserve the study-first matching rule.
                    var clauses = [NSPredicate(format: "compressedSopInstanceUID == %@", encoded as NSData)]
                    if let studyUID, studyUID.length > 0 {
                        clauses.append(NSPredicate(format: "series.study.studyInstanceUID == %@", studyUID))
                    } else if let seriesUID, seriesUID.length > 0 {
                        clauses.append(NSPredicate(format: "series.seriesDICOMUID == %@", seriesUID))
                    }
                    let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: clauses)
                    let candidates = self.independentDicomDatabase?.objects(forEntity: DicomDatabaseImageEntityName,
                                                                              predicate: predicate) ?? []
                    // By its own number: the acquisition may have numbered the
                    // frames in another order than the file has them.
                    return candidates.compactMap { $0 as? DicomImage }
                        .filter { $0.sopInstanceUID() == uid && (isWholeObject || ($0.frameID?.intValue ?? 0) == frame) }
                        .min { ($0.instanceNumber?.intValue ?? 0) < ($1.instanceNumber?.intValue ?? 0) }
                }

                if let image, let account, !self.mayRead(image.series?.study, as: account) {
                    self.response.setStatusCode(403)
                    return
                }

                if let image {
                    if !isKnown {
                        self.portal?.updateLogEntry(forStudy: image.series?.study, withMessage: "WADO Send", forUser: self.user?.name, ip: self.peerAddress)
                    }

                    if objcIsEqualToString(contentType, "application/dicom") {
                        autoreleasepool {
                            var ts = DCMTransferSyntax(ts: transferSyntax as String?)

                            if (useOrig?.boolValue ?? false) == true || ts == nil || objcIsEqualToString(ts?.name as NSString?, "Unknown Syntax") {
                                response.data = image.completePath().flatMap { NSData(contentsOfFile: $0) } as Data?
                            }
                            else {
                                if ts!.isEqual(to: DCMTransferSyntax.jpeg2000LosslessTransferSyntax()) ||
                                    ts!.isEqual(to: DCMTransferSyntax.jpeg2000LossyTransferSyntax()) ||
                                    ts!.isEqual(to: DCMTransferSyntax.jpegBaselineTransferSyntax()) ||
                                    ts!.isEqual(to: DCMTransferSyntax.jpegLossless14TransferSyntax()) ||
                                    ts!.isEqual(to: DCMTransferSyntax.jpeglsLosslessTransferSyntax()) ||
                                    ts!.isEqual(to: DCMTransferSyntax.jpeglsLossyTransferSyntax()) ||
                                    ts!.isEqual(to: DCMTransferSyntax.jpegBaselineTransferSyntax()) {

                                }
                                else { // Explicit VR Little Endian
                                    ts = DCMTransferSyntax.explicitVRLittleEndianTransferSyntax()
                                }

                                response.data = ArchiveImport.file(image.completePath(), inSyntax: ts?.transferSyntax, quality: imageQuality)
                            }
                        }
                        //err = NO;
                    }
                    else if objcIsEqualToString(contentType, "video/mpeg") {
                        var dicomImageArray = (image.series?.value(forKey: "images") as? NSSet)?.allObjects as NSArray?

                        dicomImageArray = (image.series?.sortedImages() as NSArray?) ?? dicomImageArray

                        if (dicomImageArray?.count ?? 0) > 1 {
                            let path = WebPortalConnection.tmpDirPath()
                            try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true, attributes: nil)

                            // Named after the series and the size asked for: a WADO request has
                            // no xid, so every series wrote to the same "(null)" movie. Only the
                            // name loses what a file name cannot hold; over the whole path it
                            // lost the slashes too, and the movie went to the working directory.
                            let series = image.series?.seriesInstanceUID ?? ""
                            let size = WADORequestRules.movieSize(rows: Int(rows), columns: Int(columns), maximum: Int(PreferencesSource.process.preferences[NetworkPreferences.webServerMaxWidthForMovie]))
                            let name = NSMutableString(format: "%@-WADOMpeg-%d-%dx%d", series as NSString, Int32(truncatingIfNeeded: dicomImageArray?.count ?? 0), Int32(truncatingIfNeeded: size.rows), Int32(truncatingIfNeeded: size.columns))
                            objcReplaceNotAdmitted(name)

                            let fileName = NSMutableString(string: (path as NSString).appendingPathComponent(name as String))
                            fileName.append(".mov")

                            let outFile = portalMovieFile(named: fileName)

                            let dict = objcMutableDictionary([/*fileURL, @"fileURL",*/ (fileName, GenerateMovieFileNameParamKey), (outFile, GenerateMovieOutFileParamKey), (self.parameters, "parameters"), (dicomImageArray, GenerateMovieDicomImagesParamKey), (NSNumber(value: size.rows), "rows"), (NSNumber(value: size.columns), "columns")])

                            try self.makeMovie(dict)

                            self.response.data = try? portalFileToSend(outFile as String)
                            if self.response.data != nil { self.response.mimeType = portalMovieContentType }
                        }
                    }
                    else { // image/jpeg
                        let width = image.width()?.intValue ?? 0, height = image.height()?.intValue ?? 0
                        let held = self.portal?.wadoImages.image(for: image.objectID, width: width, height: height) {
                            image.completePathResolved().flatMap { DCMPix(path: $0, 0, 1, nil, frame, image.series?.id?.intValue ?? 0, isBonjour: false, imageObj: image) }
                        }

                        // Nothing is kept of a file that is missing or cannot be
                        // read: it may be there for the next request.
                        func refuseUnreadable() {
                            NSLog("****** WADO Server : the file of the image cannot be read: %@", objcArg(image.completePathResolved()))
                            self.portal?.wadoImages.remove(image.objectID)
                            self.response.setStatusCode(404)
                        }

                        if let held {
                            // The window of the request is in the values of the image; the one the
                            // viewer shows it with has its level as the database stores it.
                            var curWW = Float(windowWidth)
                            var curWL = Float(windowCenter)
                            var isStored = false

                            if curWW == 0, let kept = SelectionMovieExport.keptWindow(of: image) {
                                curWW = kept.width
                                curWL = kept.storedLevel
                                isStored = true
                            }

                            let rendering = WADOImageRendering(contentType: contentType as String?, columns: columns, rows: rows, frame: Int32(clamping: frame))
                            guard let data = rendering.data(of: held, width: curWW, level: curWL, levelIsStored: isStored) else {
                                if held.isUnreadable { return refuseUnreadable() }
                                throw WebPortalPageError.invalidArgument("the image could not be drawn or encoded")
                            }
                            self.portal?.wadoImages.update(held, for: image.objectID)
                            self.response.data = data

                            if let contentType = contentType {
                                self.response.mimeType = contentType as String
                            }

                            // Alessandro: I'm not sure here, from Joris' code it seems WADO must always return HTTP 200, eventually with length 0..
    //                            NSData *noData = self.response.data;
                            self.response.setStatusCode(0)
                        } else {
                            refuseUnreadable()
                        }
                    }
                }
                else {
                    NSLog("****** WADO Server : image uid, or its frame %d, not found ! %@", frame + 1, objcArg(objectUID))
                }

                if self.response.data == nil {
                    self.response.data = Data()
                }

            }
        } catch {
            let e = WebPortalPageError.exception(for: error)
            NSLog("Error: [WebPortalResponse processWado:] %@", e)
            self.response.setStatusCode(500)
        }
    }

    // MARK: Weasis

    @objc(processWeasisJnlp)
    public func processWeasisJnlp() {
        let response = self.response!
        if !(self.portal?.weasisEnabled ?? false) {
            response.setStatusCode(404)
            return
        }

        response.templateString = self.portal?.string(forPath: "weasis.jnlp")
        response.mimeType = "application/x-java-jnlp-file"
    }

    @objc(processWeasisXml)
    public func processWeasisXml() { raisingForObjectiveC { try weasisXmlPage() } }

    func weasisXmlPage() throws {
        let response = self.response!
        if !(self.portal?.weasisEnabled ?? false) {
            response.setStatusCode(404)
            return
        }

        // find requested core data objects

        let requestedStudies = NSMutableArray(capacity: 8)
        let requestedSeries = NSMutableArray(capacity: 64)

        let xid = self.parameter("xid")
        let selection = xid != nil ? NSArray(object: xid!) : WebPortalConnection.makeArray(self.parameter("selected"))
        for xid in selection {
            let oxid = self.objectWithXID(objcString(xid)) as AnyObject?
            if oxid?.isKind(of: DicomStudy.self) ?? false {
                requestedStudies.add(oxid!)
            }
            if oxid?.isKind(of: DicomSeries.self) ?? false {
                requestedSeries.add(oxid!)
            }
        }

        // extend arrays

        let studies = NSMutableArray(capacity: 8)
        let series = NSMutableArray(capacity: 64)

        for study in requestedStudies {
            if !studies.contains(study) {
                studies.add(study)
            }
            for serie in objcSet(study as AnyObject, "series") {
                if !series.contains(serie) {
                    series.add(serie)
                }
            }
        }

        for serie in requestedSeries {
            let serie = unsafeDowncast(serie as AnyObject, to: DicomSeries.self)
            let serieStudy = serie.study
            if serieStudy == nil || !studies.contains(serieStudy!) {
                try objcAddObject(studies, serieStudy)
            }
            if !series.contains(serie) {
                series.add(serie)
            }
        }

        // filter by user rights
        if let user = self.user {
            let authorizedStudies = WebPortalUser.studies(for: user, predicate: nil, sortBy: nil) as NSArray?

            var i = Int32(truncatingIfNeeded: studies.count &- 1)
            while i >= 0 {
                var authorized = false
                let currentStudy = studies.object(at: Int(i)) as AnyObject

                for s in authorizedStudies ?? NSArray() {
                    if objcIsEqualToString(objcString(objcSend(s as AnyObject, "XID")), objcString(objcSend(currentStudy, "XID"))) {
                        authorized = true
                        break
                    }
                }

                if authorized == false {
                    NSLog("******** Trying to load a not authorized study through a Weasis JNLP request? %@", objcArg(studies.object(at: Int(i))))
                    studies.removeObject(at: Int(i))
                }
                i -= 1
            }
        }


        // We need the TRUE DICOM informations: re-parse the DICOM objects... if preferences such as Combine CR, split MG, ... are activated

        let imageObjects = NSMutableArray()

        for serie in series {
            imageObjects.addObjects(from: objcSet(serie as AnyObject, "images").allObjects)
        }

        let imagePaths = NSMutableArray(array: (imageObjects.value(forKey: "completePath") as? [Any]) ?? [])

        imagePaths.removeDuplicatedStrings()

        let patientDictionary = NSMutableDictionary()

        let dcmFiles = NSMutableArray()

        for path in imagePaths {
            let dcmFile = DicomFile(objcString(path) as String?, dicomOnly: true)

            if let dcmFile = dcmFile {
                dcmFiles.add(dcmFile)

                var patient: NSMutableDictionary? = nil
                var study: NSMutableDictionary? = nil
                var series: NSMutableDictionary? = nil

                if let patientID = dcmFile.element(forKey: "patientID"), patientDictionary.object(forKey: patientID) == nil {
                    patientDictionary.setObject(NSMutableDictionary(), forKey: patientID as! NSCopying)
                }

                patient = dcmFile.element(forKey: "patientID").flatMap { patientDictionary.object(forKey: $0) } as? NSMutableDictionary

                if let studyID = dcmFile.element(forKey: "studyID"), patient?.object(forKey: studyID) == nil {
                    patient?.setObject(NSMutableDictionary(), forKey: studyID as! NSCopying)
                }

                study = dcmFile.element(forKey: "studyID").flatMap { patient?.object(forKey: $0) } as? NSMutableDictionary

                if let seriesDICOMUID = dcmFile.element(forKey: "seriesDICOMUID"), study?.object(forKey: seriesDICOMUID) == nil {
                    study?.setObject(NSMutableDictionary(), forKey: seriesDICOMUID as! NSCopying)
                }

                series = dcmFile.element(forKey: "seriesDICOMUID").flatMap { study?.object(forKey: $0) } as? NSMutableDictionary

                if let SOPUID = dcmFile.element(forKey: "SOPUID") {
                    series?.setObject(dcmFile, forKey: SOPUID as! NSCopying)
                }
            }
        }

        // produce XML
        // The viewer adds additionnalParameters, as its schema spells it, to the address of each image.
        var baseXML: String? = nil

        if PreferencesSource.process.preferences[WebPortalPreferences.wadoOnlyServer] {
            baseXML = String(format: "<?xml version=\"1.0\" encoding=\"utf-8\" standalone=\"yes\"?><wado_query xmlns=\"http://www.weasis.org/xsd\" xmlns:xsi=\"http://www.w3.org/2001/XMLSchema-instance\" wadoURL=\"%@/wado\"></wado_query>", objcArg(WebPortal.wadoOnly()?.url()))
        } else {
            baseXML = String(format: "<?xml version=\"1.0\" encoding=\"utf-8\" standalone=\"yes\"?><wado_query xmlns=\"http://www.weasis.org/xsd\" xmlns:xsi=\"http://www.w3.org/2001/XMLSchema-instance\" wadoURL=\"%@/wado\" additionnalParameters=\"%@\"></wado_query>", objcArg(self.portalURL()), objcHTML(self.wadoAddressToken))
        }

        let doc = try? XMLDocument(xmlString: baseXML!, options: [.documentIncludeContentTypeDeclaration, .documentTidyXML])
        doc?.characterEncoding = "UTF-8"

        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyyMMdd"
        let timeFormatter = DateFormatter()
        timeFormatter.dateFormat = "HHmmss"

        for patientId in patientDictionary.allKeys {
            let patientNode = XMLNode.element(withName: "Patient") as! XMLElement
            patientNode.addAttribute(objcXMLAttribute("PatientID", patientId))
            let patientDataSet = false
            doc?.rootElement()?.addChild(patientNode)

            for studies in ((patientDictionary.value(forKey: objcString(patientId)! as String) as? NSDictionary)?.allValues as NSArray?) ?? NSArray() {
                let studies = unsafeDowncast(studies as AnyObject, to: NSDictionary.self)
                var dcmFile = ((studies.allValues as NSArray).lastObject as? NSDictionary).flatMap { ($0.allValues as NSArray).lastObject } as? DicomFile

                HorosObjCException.caught({
                    let studyNode = XMLNode.element(withName: "Study") as! XMLElement
                    studyNode.addAttribute(objcXMLAttribute("StudyInstanceUID", dcmFile?.element(forKey: "studyID")))
                    studyNode.addAttribute(objcXMLAttribute("StudyDescription", dcmFile?.element(forKey: "studyDescription")))
                    if dcmFile?.element(forKey: "studyDate") != nil { studyNode.addAttribute(objcXMLAttribute("StudyDate", objcStringFromDate(dateFormatter, dcmFile?.element(forKey: "studyDate")))) }
                    if dcmFile?.element(forKey: "studyDate") != nil { studyNode.addAttribute(objcXMLAttribute("StudyTime", objcStringFromDate(timeFormatter, dcmFile?.element(forKey: "studyDate")))) }
                    studyNode.addAttribute(objcXMLAttribute("AccessionNumber", dcmFile?.element(forKey: "accessionNumber")))
                    studyNode.addAttribute(objcXMLAttribute("StudyID", dcmFile?.element(forKey: "studyID"))) // ?
                    studyNode.addAttribute(objcXMLAttribute("ReferringPhysicianName", dcmFile?.element(forKey: "referringPhysiciansName")))
                    patientNode.addChild(studyNode)

                    for serie in studies.allValues {
                        let serie = unsafeDowncast(serie as AnyObject, to: NSDictionary.self)
                        dcmFile = (serie.allValues as NSArray).lastObject as? DicomFile

                        let serieNode = XMLNode.element(withName: "Series") as! XMLElement
                        serieNode.addAttribute(objcXMLAttribute("SeriesInstanceUID", dcmFile?.element(forKey: "seriesDICOMUID")))
                        serieNode.addAttribute(objcXMLAttribute("SeriesDescription", dcmFile?.element(forKey: "seriesDescription")))
                        serieNode.addAttribute(objcXMLAttribute("SeriesNumber", objcNumberOrNil(dcmFile?.element(forKey: "seriesNumber"))?.stringValue))
                        serieNode.addAttribute(objcXMLAttribute("Modality", dcmFile?.element(forKey: "modality")))
                        studyNode.addChild(serieNode)

                        for dcmFile in serie.allValues {
                            let dcmFile = unsafeDowncast(dcmFile as AnyObject, to: DicomFile.self)
                            let instanceNode = XMLNode.element(withName: "Instance") as! XMLElement
                            instanceNode.addAttribute(objcXMLAttribute("SOPInstanceUID", dcmFile.element(forKey: "SOPUID")))
                            instanceNode.addAttribute(objcXMLAttribute("InstanceNumber", objcNumberOrNil(dcmFile.element(forKey: "imageID"))?.stringValue))
                            serieNode.addChild(instanceNode)
                        }
                    }

                    if !patientDataSet {
                        patientNode.addAttribute(objcXMLAttribute("PatientName", dcmFile?.element(forKey: "patientName")))
                        if dcmFile?.element(forKey: "patientBirthDate") != nil { patientNode.addAttribute(objcXMLAttribute("PatientBirthDate", objcStringFromDate(dateFormatter, dcmFile?.element(forKey: "patientBirthDate")))) }
                        if dcmFile?.element(forKey: "patientSex") != nil { patientNode.addAttribute(objcXMLAttribute("PatientSex", dcmFile?.element(forKey: "patientSex"))) }
                    }
                }, catch: { exception in
                    _N2LogExceptionImpl(exception, false, "-[WebPortalConnection(Data) processWeasisXml]")
                })
            }
        }

        response.setDataWith(doc?.xmlString)
        response.mimeType = "text/xml"
    }

    // MARK: Other

    @objc(processReport)
    public func processReport() {
        guard PortalPermissions(of: self.user).readsReports else { return self.refuse("read a report") }
        let response = self.response!
        let studyObject = self.objectWithXID(self.stringParameter("xid")) as AnyObject?
        guard let study = studyObject as? DicomStudy else {
            return
        }

        self.portal?.updateLogEntry(forStudy: study, withMessage: "View Report", forUser: self.user?.name, ip: self.peerAddress)

//            NSString *reportFilePath = study.reportURL;

        let tmpFile = study.saveReportAsPdfInTmp()

        response.data = tmpFile.flatMap { NSData(contentsOfFile: $0) } as Data?
        if response.data != nil { response.mimeType = "application/pdf" }

        if let tmpFile = tmpFile {
            try? FileManager.default.removeItem(atPath: tmpFile)
        }

//            NSString *reportType = [reportFilePath pathExtension];
//
//            if ([reportType isEqualToString: @"pages"])
//            {
//                NSString* zipFileName = [NSString stringWithFormat:@"%@.zip", [reportFilePath lastPathComponent]];
//                // zip the directory into a single archive file
//                NSTask *zipTask   = [[NSTask alloc] init];
//                [zipTask setLaunchPath:@"/usr/bin/zip"];
//                [zipTask setCurrentDirectoryPath:[[reportFilePath stringByDeletingLastPathComponent] stringByAppendingString:@"/"]];
//                if ([reportType isEqualToString:@"pages"])
//                    [zipTask setArguments:[NSArray arrayWithObjects: @"-q", @"-r" , zipFileName, [reportFilePath lastPathComponent], nil]];
//                else
//                    [zipTask setArguments:[NSArray arrayWithObjects: zipFileName, [reportFilePath lastPathComponent], nil]];
//                [zipTask launch];
//                while( [zipTask isRunning]) [NSThread sleepForTimeInterval: 0.01];
//                int result = [zipTask terminationStatus];
//                [zipTask release];
//
//                if (result==0)
//                    reportFilePath = [[reportFilePath stringByDeletingLastPathComponent] stringByAppendingPathComponent:zipFileName];
//
//                response.data = [NSData dataWithContentsOfFile: reportFilePath];
//
//                [[NSFileManager defaultManager] removeItemAtPath:reportFilePath error:NULL];
//            }
//            else
//            {
//                response.data = [NSData dataWithContentsOfFile: reportFilePath];
//            }
    }

    @objc(thumbnailsCache)
    func thumbnailsCache() -> NSMutableDictionary? {
        return portalSynchronized(self.portal?.cache) { () -> NSMutableDictionary? in
            let ThumbsCacheKey = "Thumbnails Cache"
            var dict = self.portal?.cache?.object(forKey: ThumbsCacheKey) as? NSMutableDictionary
            if dict == nil {
                dict = NSMutableDictionary()
                self.portal?.cache?.setObject(dict!, forKey: ThumbsCacheKey as NSString)
            }

            return dict
        }
    }

    @objc(processThumbnail)
    public func processThumbnail() { raisingForObjectiveC { try thumbnailPage() } }

    func thumbnailPage() throws {
        let response = self.response!
        let xid = self.parameter("xid")

        // A shared thumbnail is reusable only after resolving the object
        // with the current user's study permissions.
        guard let object = self.objectWithXID(objcString(xid)) as AnyObject?,
              object.isKind(of: DicomSeries.self) || object.isKind(of: DicomImage.self) else { return }
        response.mimeType = "image/png"
        var data: Data?
        portalSynchronized(self.portal?.cache) {
            data = xid.flatMap { self.thumbnailsCache()?.object(forKey: $0) } as? Data
        }
        if let data {
            response.data = data
            return
        }

        if object.isKind(of: DicomSeries.self) {
            let imageRep = unsafeDowncast(object, to: DicomSeries.self).thumbnail.flatMap { NSBitmapImageRep(data: $0) }
            let imageProps: [NSBitmapImageRep.PropertyKey: Any] = [.compressionFactor: NSNumber(value: Float(1.0))]
            data = imageRep?.representation(using: .png, properties: imageProps)
            response.data = data
        } else if object.isKind(of: DicomImage.self) {
            let imageRep = unsafeDowncast(object, to: DicomImage.self).thumbnail()?.jpegRepresentation(withQuality: 0.3).flatMap { NSBitmapImageRep(data: $0) }
            let imageProps: [NSBitmapImageRep.PropertyKey: Any] = [.compressionFactor: NSNumber(value: Float(1.0))]
            data = imageRep?.representation(using: .png, properties: imageProps)
            response.data = data
        }

        do { // @synchronized(nil) runs its block unlocked
            let cache = self.portal?.cache
            try portalSynchronized(cache) {
                if let data = data {
                    if (self.thumbnailsCache()?.count ?? 0) > MAX_ThumbnailsCacheSize {
                        self.thumbnailsCache()?.removeAllObjects()
                    }

                    try objcSetObject(self.thumbnailsCache(), data as NSData, forKey: xid)
                }
            }
        }
    }

    @objc(processSeriesPdf)
    public func processSeriesPdf() { raisingForObjectiveC { try seriesPdfPage() } }

    func seriesPdfPage() throws {
        let response = self.response!
        let seriesObject = self.objectWithXID(self.stringParameter("xid")) as AnyObject?
        guard let series = seriesObject.map({ unsafeDowncast($0, to: DicomSeries.self) }) else {
            return
        }

        // The link of the series is of all its documents: importing several
        // PDFs at once puts them in one series.
        let images = ((series.images as NSSet?)?.allObjects as? [DicomImage]) ?? []
        let files = PortalSeriesDocuments.files(of: images.map { ($0.instanceNumber?.intValue, $0.completePath()) })
        var documents: [Data?] = []
        if DICOMSOPClass.isPDF(series.seriesSOPClassUID) {
            for file in files {
                let dcmObject = DCMObject.object(contentsOfFile: file)
                let isPDF = objcIsEqualToString(objcString(dcmObject?.attributeValue(withName: "SOPClassUID")), DICOMSOPClass.pdfStorageClassUID() as NSString?)
                if dcmObject == nil || isPDF { documents.append(dcmObject?.attributeValue(withName: "EncapsulatedDocument") as? Data) }
            }
        } else if DICOMSOPClass.isStructuredReport(series.seriesSOPClassUID) {
            documents = files.map { file in
                StructuredReportRenderer.pdf(for: file, in: WebPortalConnection.tmpDirPath()).flatMap { FileManager.default.contents(atPath: $0) }
            }
        }
        response.data = PortalSeriesDocuments.joined(documents) {
            String(format: NSLocalizedString("Document %d of this series could not be opened.", comment: "web portal: the text of the page that stands, in the PDF of a series of documents, for one that cannot be read (%d is its position, from 1)"), $0)
        }
    }

    @objc(processZip)
    public func processZip() {
        guard PortalPermissions(of: self.user).downloadsArchives else { return self.refuse("download DICOM files") }
        let response = self.response!
        let user = self.user
        let images = NSMutableArray()
        var study: DicomStudy? = nil

        let o = self.objectWithXID(self.stringParameter("xid")) as AnyObject?
        if let o = o, o.isKind(of: DicomStudy.self) {
            study = unsafeDowncast(o, to: DicomStudy.self)
            for s in objcSet(study!, "series") {
                images.addObjects(from: objcSet(s as AnyObject, "images").allObjects)
            }
        } else if let o = o, o.isKind(of: DicomSeries.self) {
            study = unsafeDowncast(o, to: DicomSeries.self).study
            images.addObjects(from: objcSet(o, "images").allObjects)
        }

        if images.count == 0 {
            return
        }

        var password: String?
        if let user, user.encryptedZIP?.boolValue ?? false {
            switch WebPortalEncryptedArchive.answer(to: self.parameters as? [String: Any], account: user.objectID.uriRepresentation().absoluteString) {
            case .archive(let shown): password = shown
            case .page(let page):
                response.mimeType = "text/html; charset=utf-8"
                for (name, value) in WebPortalEncryptedArchive.pageHeaders { response.mutableHTTPHeaders[name] = value }
                response.setDataWith(page)
                return
            }
            self.portal?.updateLogEntry(forStudy: study, withMessage: "Download encrypted DICOM ZIP", forUser: self.user?.name, ip: self.peerAddress)
        } else {
            self.portal?.updateLogEntry(forStudy: study, withMessage: "Download DICOM ZIP", forUser: self.user?.name, ip: self.peerAddress)
        }

        do {
            try HorosObjCException.throwing(WebPortalPageError.raised) {
                // The portal's own temporary folder: in /tmp, named after the study,
                // another user could put the archive in place.
                var destFile: NSString? = WebPortalConnection.tmpDirPath() as NSString

                destFile = objcAppendingPathComponent(destFile, objcFilenameString((images.lastObject as AnyObject?)?.value(forKeyPath: "series.study.name")))
                destFile = destFile?.appendingFormat("-%d", uniqueInc.wrappingAdd(1, ordering: .sequentiallyConsistent).oldValue) as NSString?

                // The requested path already says which archive the link asked for; the
                // user agent only decides when nothing else does.
                let archiveFormat = WebPortalArchiveFormat.format(forRequestedPath: self.requestedPath, parameters: self.parameters as? [String: Any], clientIsMacOS: self.requestIsMacOS())
                destFile = try objcAppendingPathExtension(destFile, archiveFormat.pathExtension)

                guard let archive = self.archivedFiles(of: images, at: destFile, password: password) else { return }
                response.data = archive

                // This route sent no content type and no file name at all, so a client
                // had to guess both from the URL.
                response.mimeType = archiveFormat.mimeType
                response.mutableHTTPHeaders.setObject(archiveFormat.contentDisposition(forStudyName: (images.lastObject as AnyObject?)?.value(forKeyPath: "series.study.name") as? String), forKey: "Content-Disposition" as NSString)
            }
        } catch {
            let e = WebPortalPageError.exception(for: error)
            NSLog("**** web seriesAsZIP exception : %@", e)
        }
    }

    @objc(saveImageAsScreenCapture:)
    func saveImageAsScreenCapture(_ XID: NSString?) {
        if Thread.isMainThread == false {
            NSLog("****** we should be on MAIN thread")
        }

        // The image whose XID is passed, not the request's xid: that one can name a
        // series, and -imageAsScreenCapture: sent to it raised on the main thread and
        // ended the application.
        guard let dicomImage = self.objectWithXID(XID) as? DicomImage else {
            return
        }

        let preferences = PreferencesSource.process.preferences
        let smartCropping = TemporaryPreference(ViewerPreferences.allowSmartCropping) // Off for the capture, in this process only: never stored.

        do {
            try HorosObjCException.throwing(WebPortalPageError.raised) {
                // Sent to the main thread by the request's thread. The image is drawn in a view of its own, with the
                // graphics alone: the text of the annotations names the patient, and is not served whatever level this
                // station shows. The views of the open viewers are not part of the capture and keep their annotations.
                smartCropping.set(false)
                let frame = NSMakeRect(0, 0, CGFloat(preferences[DatabasePreferences.dicomImageScreenCaptureWidth]), CGFloat(preferences[DatabasePreferences.dicomImageScreenCaptureHeight]))
                let image = assumeMainActor(dicomImage) { image in image.screenCapture(frame, annotations: Int32(annotGraphics)) }

                smartCropping.restore()

                let representations = image?.representations
                let bitmapData = representations.flatMap { NSBitmapImageRep.representationOfImageReps(in: $0, using: .jpeg, properties: [.compressionFactor: NSDecimalNumber(value: Float(0.8))]) }

                let path = try objcAppendingPathExtension(objcAppendingPathComponent(WebPortalConnection.tmpDirPath() as NSString, dicomImage.xidFilename()), "jpg")! as String
                try? FileManager.default.removeItem(atPath: path)
                (bitmapData as NSData?)?.write(toFile: path, atomically: true)
            }
        } catch {
            let e = WebPortalPageError.exception(for: error)
            _N2LogExceptionImpl(e, true, "-[WebPortalConnection(Data) saveImageAsScreenCapture:]")
            smartCropping.restore()
        }
    }

    @objc(processImageAsScreenCapture:)
    public func processImageAsScreenCapture(_ asDisplayed: Bool) { raisingForObjectiveC { try imageAsScreenCapturePage(asDisplayed) } }

    func imageAsScreenCapturePage(_ asDisplayed: Bool) throws {
        let response = self.response!
        let object = self.objectWithXID(self.stringParameter("xid")) as AnyObject?
        guard let object = object else {
            return
        }

        var images: NSArray? = nil

        if object.isKind(of: DicomSeries.self) {
            images = objcSet(object, "images").allObjects as NSArray
        }
        else if object.isKind(of: DicomImage.self) {
            images = NSArray(object: object)
        }

        // [nil objectAtIndex:] was nil; an empty array raises.
        let dicomImage = (images?.count == 1 ? images?.lastObject : images?.object(at: (images?.count ?? 0) / 2)).map { unsafeDowncast($0 as AnyObject, to: DicomImage.self) }

        if asDisplayed {
            if objcIsEqualToString(self.requestedPath.map { ($0 as NSString).pathExtension as NSString }, "jpg") {
                // waitUntileDone is very risky... cross lock possible ?!
                self.performSelector(onMainThread: #selector(self.saveImageAsScreenCapture(_:)), with: dicomImage?.xid(), waitUntilDone: true)

                let path = try objcAppendingPathExtension(objcAppendingPathComponent(WebPortalConnection.tmpDirPath() as NSString, dicomImage?.xidFilename()), "jpg")! as String
                response.data = NSData(contentsOfFile: path) as Data?
                response.mimeType = "image/jpeg"
                return
            }
            else {
                N2LogStackTraceMessage("*** only JPEG are supported")
            }
        }

        guard let dcmPix = DCMPix(path: dicomImage?.completePathResolved(), 0, 1, nil, Int(dicomImage?.frameID?.int32Value ?? 0), Int(dicomImage?.series?.id?.int32Value ?? 0), isBonjour: false, imageObj: dicomImage) else {
            return
        }

        if let dicomImage { SelectionMovieExport.applyKeptWindow(dcmPix, of: dicomImage) }

        var image = dcmPix.deliveredImage()

        var size = image?.size ?? .zero
        self.getWidth(&size.width, height: &size.height, fromImagesArray: objcArrayWithObject(dicomImage), pixelRatio: dcmPix.pixelRatio)
        if size != (image?.size ?? .zero) {
            image = image?.imageByScalingProportionally(toSize: size)
        }

        // The play mark and the image number are drawn over the preview in the
        // preview's own colour space. An image made by a drawing handler is
        // rendered in the screen's: the greys of the window came out colour
        // matched, 102 as 121 and 153 as 169.
        var composed: NSBitmapImageRep?
        if let source = image {
            let overlay = self.parameter("previewForMovie") != nil ? NSImage(named: "PlayTemplate.png") : nil
            let seriesImages = asDisplayed ? nil : dicomImage?.series?.sortedImages() as NSArray?
            let index = seriesImages == nil ? 0 : (dicomImage.map { seriesImages!.index(of: $0) } ?? NSNotFound)
            let text = String(format: "%d / %d", Int32(truncatingIfNeeded: index) &+ 1, Int32(truncatingIfNeeded: seriesImages?.count ?? 0)) as NSString
            if overlay != nil || !asDisplayed {
                composed = source.horosBitmapInOwnColorSpace { bounds in
                    if let overlay {
                        let overlaySize = overlay.size
                        let centered = NSMakeRect((bounds.width - overlaySize.width) / 2, (bounds.height - overlaySize.height) / 2, overlaySize.width, overlaySize.height)
                        overlay.draw(in: centered, from: .zero, operation: .sourceOver, fraction: 1)
                    }
                    if !asDisplayed { self.drawText(text, atLocation: NSMakePoint(1, bounds.height - TEXTHEIGHT)) }
                }
            }
        }

        let imageRep = composed ?? image?.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0) }

        let imageProps: [NSBitmapImageRep.PropertyKey: Any] = [.compressionFactor: NSNumber(value: Float(0.8))]
        if objcIsEqualToString(self.requestedPath.map { ($0 as NSString).pathExtension as NSString }, "png") {
            response.data = imageRep?.representation(using: .png, properties: imageProps)
            response.mimeType = "image/png"

        }
        else if objcIsEqualToString(self.requestedPath.map { ($0 as NSString).pathExtension as NSString }, "jpg") {
            response.data = imageRep?.representation(using: .jpeg, properties: imageProps)
            response.mimeType = "image/jpeg"
        }
        // else NSLog( @"***** unknown path extension: %@", [fileURL pathExtension]);
    }

    @objc(processImage)
    public func processImage() { raisingForObjectiveC { try imagePage() } }

    func imagePage() throws {
        try self.imageAsScreenCapturePage(false)
    }

    @objc(processMovie)
    public func processMovie() { raisingForObjectiveC { try moviePage() } }

    func moviePage() throws {
        let response = self.response!
        let seriesObject = self.objectWithXID(self.stringParameter("xid")) as AnyObject?
        guard let series = seriesObject.map({ unsafeDowncast($0, to: DicomSeries.self) }) else {
            return
        }

        response.data = try self.movieData(for: series, fileURL: self.requestedPath as NSString?)
        if response.data != nil { response.mimeType = portalMovieContentType }

        //if (data == nil || [data length] == 0)
        //    NSLog( @"****** movie data == nil");
    }

    // MARK: - The request's parameters, as the former code read them

    /// [parameters objectForKey:key]
    private func parameter(_ key: String) -> Any? {
        return (self.parameters as NSDictionary?)?.object(forKey: key)
    }

    /// [parameters valueForKey:key]
    private func parameterValue(_ key: String) -> Any? {
        return (self.parameters as NSDictionary?)?.value(forKey: key)
    }

    /// [parameters objectForKey:key], typed NSString* as the former code typed it.
    func stringParameter(_ key: String) -> NSString? {
        return objcString(self.parameter(key))
    }
}

// MARK: - WebPortal (Data) helpers

extension WebPortal {
    fileprivate func webPortalDataNewUser(withEmail email: NSString?) -> AnyObject? {
        return self.newUser(withEmail: email as String?)
    }
}

// MARK: - The Objective-C semantics the former code relied on

/// @synchronized (object) around a body that raises no exception: the same
/// recursive lock on the same object, nothing locked when it is nil, and the
/// lock left when the body throws.
@discardableResult
private func portalSynchronized<T>(_ object: AnyObject?, _ body: () throws -> T) rethrows -> T {
    guard let object else { return try body() }
    objc_sync_enter(object)
    defer { objc_sync_exit(object) }
    return try body()
}

/// An `id` the former code sent NSString messages to: whatever the object is, the
/// messages go to it and it answers them, or raises, as it did.
private func objcString(_ object: Any?) -> NSString? {
    guard let object = object else { return nil }
    return unsafeDowncast(object as AnyObject, to: NSString.self)
}

/// An `id` the former code sent NSNumber messages to; a message to nil answers 0.
private func objcNumber(_ object: Any?) -> NSNumber {
    guard let object = object else { return NSNumber(value: 0) }
    return unsafeDowncast(object as AnyObject, to: NSNumber.self)
}

private func objcNumberOrNil(_ object: Any?) -> NSNumber? {
    guard let object = object else { return nil }
    return unsafeDowncast(object as AnyObject, to: NSNumber.self)
}

/// [object intValue], 0 for nil.
private func objcIntValue(_ object: Any?) -> Int32 {
    return objcString(object)?.intValue ?? 0
}

/// [a isEqualToString:b], NO when a is nil.
private func objcIsEqualToString(_ a: NSString?, _ b: NSString?) -> Bool {
    guard let a = a, let b = b else { return false }
    return a.isEqual(to: b as String)
}

private func objcIsEqualToString(_ a: String?, _ b: String?) -> Bool {
    return objcIsEqualToString(a as NSString?, b as NSString?)
}

/// N2NonNullString
private func objcNonNull(_ s: String?) -> String {
    return s ?? ""
}

/// The object a selector returns, sent as the former code sent it (to an object
/// whose class the header did not name, or to keep an NSSet an NSSet).
private func objcSend(_ object: AnyObject?, _ selector: String) -> AnyObject? {
    return object?.perform(NSSelectorFromString(selector))?.takeUnretainedValue()
}

/// A to-many relationship as the NSSet it is.
private func objcSet(_ object: AnyObject, _ selector: String) -> NSSet {
    return (objcSend(object, selector) as? NSSet) ?? NSSet()
}

private func objcSetCount(_ object: AnyObject, _ selector: String) -> Int {
    return (objcSend(object, selector) as? NSSet)?.count ?? 0
}

/// A %@ argument: an object as it is, and nil as the null pointer the former code
/// passed, which prints "(null)" and compares as nil in a predicate.
private func objcArg(_ object: Any?) -> CVarArg {
    if let object = object, let nsObject = (object as AnyObject) as? NSObject {
        return nsObject
    }
    return Int(0)
}

/// objcArg of outside text put in an error or a message, which the pages show
/// as the HTML it is: the markup is the application's, never the text's.
func objcHTML(_ object: Any?) -> CVarArg {
    return objcArg(objcHTMLString(object))
}

func objcHTMLString(_ object: Any?) -> String? {
    return object.map { (String(describing: $0) as NSString).xmlEscapedString() as String }
}

/// [NSDictionary dictionaryWithObjectsAndKeys:…]: the list ends at the first nil.
private func objcDictionary(_ pairs: [(Any?, String)]) -> NSDictionary {
    return objcMutableDictionary(pairs).copy() as! NSDictionary
}

private func objcMutableDictionary(_ pairs: [(Any?, String)]) -> NSMutableDictionary {
    let dictionary = NSMutableDictionary()
    for (object, key) in pairs {
        guard let object = object else { break }
        dictionary.setObject(object, forKey: key as NSString)
    }
    return dictionary
}

/// [BrowserController replaceNotAdmitted:name], which edits a mutable string in
/// place; the imported String parameter would hand it a copy.
private func objcReplaceNotAdmitted(_ name: NSMutableString) {
    _ = (BrowserController.self as AnyObject).perform(NSSelectorFromString("replaceNotAdmitted:"), with: name)
}

/// [NSArray arrayWithObject:object], which raises for nil.
private func objcArrayWithObject(_ object: Any?) -> NSArray? {
    let factory = NSSelectorFromString("arrayWithObject:")
    return (NSArray.self as AnyObject).perform(factory, with: object)?.takeUnretainedValue() as? NSArray
}

/// [NSArray arrayWithObjects:…, nil]: the list ends at the first nil.
private func objcArrayOfStrings(_ objects: [NSString?]) -> [String] {
    var array: [String] = []
    for object in objects {
        guard let object = object else { break }
        array.append(object as String)
    }
    return array
}

/// [dictionary setObject:object forKey:key], which raised for a nil object or key:
/// that failure is thrown; a message to a nil dictionary does nothing.
private func objcSetObject(_ dictionary: NSMutableDictionary?, _ object: Any?, forKey key: Any?) throws {
    guard let dictionary, let object, let key = key.flatMap({ $0 as AnyObject as? NSCopying }) else {
        if dictionary == nil { return } else { throw WebPortalPageError.invalidArgument("*** -[__NSDictionaryM setObject:forKey:]: nil argument") }
    }
    dictionary.setObject(object, forKey: key)
}

/// [array addObject:object], which raised for nil: that failure is thrown.
private func objcAddObject(_ array: NSMutableArray, _ object: Any?) throws {
    if let object { array.add(object) } else { throw WebPortalPageError.invalidArgument("*** -[__NSArrayM insertObject:atIndex:]: object cannot be nil") }
}

/// [base stringByAppendingString:other], nil when base is nil.
private func objcAppending(_ base: NSString?, _ other: String) -> NSString? {
    return base?.appending(other) as NSString?
}

/// [base stringByAppendingPathComponent:component], nil when base is nil; a nil
/// component leaves base as it is.
private func objcAppendingPathComponent(_ base: NSString?, _ component: String?) -> NSString? {
    guard let base = base else { return nil }
    guard let component = component else { return base }
    return base.appendingPathComponent(component) as NSString
}

/// [base stringByAppendingPathExtension:ext], which raised for a nil extension:
/// that failure is thrown.
private func objcAppendingPathExtension(_ base: NSString?, _ ext: String?) throws -> NSString? {
    guard let base, let ext else { if base == nil { return nil } else { throw WebPortalPageError.invalidArgument("*** -[NSPathStore2 stringByAppendingPathExtension:]: nil argument") } }
    return base.appendingPathExtension(ext) as NSString?
}

/// [name filenameString] (BrowserController.h), for a name that may be nil.
private func objcFilenameString(_ name: Any?) -> String? {
    return objcString(name)?.filenameString() as String?
}

/// [formatter stringFromDate:date], nil for nil and for an object that is not a date.
private func objcStringFromDate(_ formatter: DateFormatter?, _ date: Any?) -> String? {
    guard let formatter = formatter, let date = date as? Date else { return nil }
    return formatter.string(from: date)
}

/// [NSXMLNode attributeWithName:name stringValue:value], with whatever object value is.
private func objcXMLAttribute(_ name: String, _ value: Any?) -> XMLNode {
    let factory = NSSelectorFromString("attributeWithName:stringValue:")
    return (XMLNode.self as AnyObject).perform(factory, with: name, with: value).takeUnretainedValue() as! XMLNode
}

// A method passed where its result was meant (image.sopInstanceUID for
// image.sopInstanceUID()) would convert to Any silently; these make it an error.
@available(*, unavailable) private func objcArg<R>(_ method: () -> R) -> CVarArg { fatalError() }
@available(*, unavailable) private func objcString<R>(_ method: () -> R) -> NSString? { fatalError() }
@available(*, unavailable) private func objcNumber<R>(_ method: () -> R) -> NSNumber { fatalError() }
@available(*, unavailable) private func objcIntValue<R>(_ method: () -> R) -> Int32 { fatalError() }
@available(*, unavailable) private func objcSetObject<R>(_ dictionary: NSMutableDictionary?, _ method: () -> R, forKey key: Any?) { fatalError() }
@available(*, unavailable) private func objcAddObject<R>(_ array: NSMutableArray, _ method: () -> R) { fatalError() }

/// +[QuicktimeExport CVPixelBufferFromNSImage:], by its selector: a buffer at +1,
/// which the former code released with CVPixelBufferRelease.
private func objcPixelBuffer(from image: NSImage) -> CVPixelBuffer? {
    guard let buffer = (QuicktimeExport.self as AnyObject).perform(NSSelectorFromString("CVPixelBufferFromNSImage:"), with: image) else {
        return nil
    }
    return unsafeDowncast(buffer.takeRetainedValue(), to: CVPixelBuffer.self)
}

/// NSMakeSize(wh) of N2Operators (a C++ overload): a square.
private func objcMakeSize(_ wh: CGFloat) -> NSSize {
    return NSMakeSize(wh, wh)
}

/// C conversions from floating point as arm64 makes them (fcvtzs): toward zero,
/// saturated, NaN as 0, where Swift's would trap.
private func cInt32(_ value: Double) -> Int32 {
    if value.isNaN { return 0 }
    if value >= Double(Int32.max) { return Int32.max }
    if value <= Double(Int32.min) { return Int32.min }
    return Int32(value)
}

private func cInt(_ value: Double) -> Int {
    if value.isNaN { return 0 }
    if value >= Double(Int.max) { return Int.max }
    if value <= Double(Int.min) { return Int.min }
    return Int(value)
}

/// int / and % as arm64 computes them (sdiv): a zero divisor gives a quotient of 0,
/// and INT_MIN / -1 wraps, where Swift's operators would trap.
private func cQuotient(_ a: Int32, _ b: Int32) -> Int32 {
    if b == 0 { return 0 }
    if b == -1 { return 0 &- a }
    return a / b
}

private func cRemainder(_ a: Int32, _ b: Int32) -> Int32 {
    return a &- cQuotient(a, b) &* b
}

/// The calendar of the portal's dates, as NSCalendarDate counted them:
/// Gregorian, in the default time zone. A field out of its range carries into
/// the next one (six hours before 03:00 is 21:00 the day before).
private func portalCalendar() -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = NSTimeZone.default
    return calendar
}

/// The fields of the current date and time.
private struct CalendarDateFields {
    var year = 0, month = 0, day = 0, hour = 0, minute = 0, second = 0
}

private func calendarDateNow() -> CalendarDateFields {
    let now = portalCalendar().dateComponents([.year, .month, .day, .hour, .minute, .second], from: Date())
    return CalendarDateFields(year: now.year ?? 0, month: now.month ?? 0, day: now.day ?? 0,
                              hour: now.hour ?? 0, minute: now.minute ?? 0, second: now.second ?? 0)
}

/// The date of these fields.
private func calendarDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int, _ second: Int) -> Date? {
    portalCalendar().date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))
}

private func StartOfDay(_ day: CalendarDateFields) -> TimeInterval {
    let start = calendarDate(day.year, day.month, day.day, 0, 0, 0)
    return start?.timeIntervalSinceReferenceDate ?? 0
}
