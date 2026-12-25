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

import Foundation
import IsiXContracts
import IsiXDICOMNetwork
import IsiXPreferences

/// The methods that bring images from elsewhere: DownloadURL (a file or a WADO
/// URL), Retrieve and CMove (a query to a node, then a retrieve), and the
/// retrieve PACS On-Demand starts for DisplayStudy and FindObject. The
/// retrieves run on threads the Activity panel lists.
extension XMLRPCInterface {

    // MARK: DownloadURL

    /// Method: DownloadURL
    ///
    /// Parameters:
    /// URL: any URLs that return a file compatible with OsiriX, including .dcm, .zip, .osirixzip, ...
    /// Display: display the images at the end of the download? (Optional parameter : it requires a WADO URL, containing the studyUID parameter)
    ///
    /// Example: {URL: "http://127.0.0.1:3333/wado?requestType=WADO&studyUID=XXXXXXXXXXX&seriesUID=XXXXXXXXXXX&objectUID=XXXXXXXXXXX"}
    /// Response: {error: "0"}
    @objc(DownloadURL:error:)
    public func downloadURL(_ paramDict: NSDictionary?, error: NSErrorPointer) -> NSDictionary? {
        Self.answering(error) {
            var badRequest = false
            if let exception = HorosObjCException.caught({
                guard let address = RISRequestRules.nonEmptyText(Self.parameter(paramDict, "URL")) else {
                    badRequest = true
                    return
                }
                guard let url = NSURL(string: address) else {
                    // An address that is not a URL is whatever the caller sent in its place.
                    N2LogStackTraceMessage("URL is not valid: \(LogText.url(string: address))")
                    return
                }
                if (url.pathExtension as NSString?)?.isEqual(to: "xml") ?? false {
                    // A WADO XML manifest, as Weasis uses.
                    BrowserController.asyncWADOXMLDownloadURL(url as URL)
                } else {
                    let order = RetrieveOrder(interface: self, value: paramDict)
                    let server = (NSURL(string: "/", relativeTo: url as URL)?.absoluteURL as NSURL?)?.description
                    ActivityThread.startListed(name: NSLocalizedString("WADO Retrieve...", comment: ""), configure: { $0.status = server }) {
                        order.interface.threadRetrieveWado(order.value)
                    }
                }
            }) {
                Self.log(exception, stack: true, "-[XMLRPCInterface DownloadURL:error:]")
            }
            if badRequest {
                try Self.fail(400) // Bad Request
            }
            return Self.answer(0)
        }
    }

    /// The download of DownloadURL. The retrieved study is looked for on a
    /// private-queue database, on its queue.
    func threadRetrieveWado(_ paramDict: NSDictionary?) {
        guard let database = privateQueueDatabase(self.database) else { return }
        database.performBlockAndWait {
            self.retrieveWado(paramDict, in: database)
        }
    }

    private func retrieveWado(_ paramDict: NSDictionary?, in database: DicomDatabase) {
        autoreleasepool {
            if let exception = HorosObjCException.caught({ self.downloadAndOpen(paramDict, in: database) }) {
                Self.log(exception, stack: true, "-[XMLRPCInterface _retrieveWado:inDatabase:]")
            }
        }
    }

    private func downloadAndOpen(_ paramDict: NSDictionary?, in database: DicomDatabase) {
        // DownloadURL checked the URL before it started this thread.
        guard let address = Self.parameter(paramDict, "URL") as? String, let url = NSURL(string: address) else { return }
        let destination = DicomDatabase.activeLocal()
        let downloader = WADODownload()
        downloader.database = destination
        downloader.WADODownload([url])

        guard downloader.countOfSuccesses != 0, !Thread.current.isCancelled else { return }
        // Opened only when the images went to the database the browser shows.
        guard Self.boolValue(Self.parameter(paramDict, "Display")),
              (DatabaseIngest.process.admissionFolder(of: self.database).path as NSString).isEqual(to: DatabaseIngest.process.admissionFolder(of: destination).path) else {
            return
        }

        let identifiers = RISRequestRules.wadoIdentifiers(ofURL: address)
        guard let studyUID = identifiers.studyUID else { return }
        let seriesUID = identifiers.seriesUID

        _ = DatabaseIngest.process.importQueueNow(in: database)

        let predicate = seriesUID.map { NSPredicate(format: "studyInstanceUID == %@ AND ANY series.seriesDICOMUID == %@", studyUID, $0) }
            ?? NSPredicate(format: "studyInstanceUID == %@", studyUID)

        // Tried for 30 seconds.
        let start = Date.timeIntervalSinceReferenceDate
        repeat {
            let studies = database.objects(forEntity: "Study", predicate: predicate, error: nil, fetchLimit: 0, sortDescriptors: nil)
            if let study = (studies as NSArray?)?.lastObject as? DicomStudy, (study.studyInstanceUID as NSString?)?.isEqual(to: studyUID) ?? false {
                var series: DicomSeries?
                if let seriesUID {
                    for case let candidate as DicomSeries in study.series ?? [] where (candidate.seriesDICOMUID as NSString?)?.isEqual(to: seriesUID) ?? false {
                        series = candidate
                    }
                }
                let object: NSManagedObject = series ?? study
                performSelector(onMainThread: #selector(openObjects(withIDs:)), with: [object.objectID] as NSArray, waitUntilDone: false)
                break
            }
            Thread.sleep(forTimeInterval: 1)
        } while Date.timeIntervalSinceReferenceDate - start < 30 && !Thread.current.isCancelled
    }

    // MARK: Retrieve threads

    /// What a request hands to the thread that carries it out: the interface
    /// and the order, or the identifiers, it was given.
    ///
    /// `@unchecked Sendable`: the interface and the property-list order are
    /// not Sendable. The request's thread answers its caller without touching
    /// the order again, and the interface serves every request's thread.
    struct RetrieveOrder<Value>: @unchecked Sendable {
        let interface: XMLRPCInterface
        let value: Value
    }

    /// Starts a retrieve on a thread the Activity panel and the Dock list,
    /// with a name, a count and a Stop button, as the Query window's retrieves
    /// are: a detached thread does the same work unseen, and the study a RIS
    /// asked for downloads with no row and no Dock progress.
    func startRetrieveThread(count: Int, _ retrieve: @escaping @Sendable () -> Void) {
        let status = String(format: "%@ %@", NumberFormatter.localizedString(from: NSNumber(value: count), number: .decimal),
                            count == 1 ? NSLocalizedString("study", comment: "") : NSLocalizedString("studies", comment: ""))
        ActivityThread.startListed(name: NSLocalizedString("Retrieving images...", comment: ""), configure: { thread in
            thread.status = status
            if count > 1 {
                thread.progress = 0
            }
        }, retrieve)
    }

    /// The retrieve of the studies PACS On-Demand found.
    @objc(_PACSOnDemandRetrieve:)
    func pacsOnDemandRetrieve(_ studies: NSArray) {
        autoreleasepool {
            QueryController.retrieveStudies(studies as? [Any], showErrors: false)
        }
    }

    // MARK: Retrieve

    /// Method: Retrieve
    ///
    /// Parameters, their names in any case:
    /// serverName:
    /// filterKey, filterValue, then filterKey2, filterValue2 up to 9:
    /// retrieveOnlyIfNeeded: "yes" leaves a study that is whole here where it is
    /// then: "open" (or "display") or "select", once the first images of the study are here
    ///
    /// Example: osirix://?methodName=retrieve&serverName=Minipacs&filterKey=PatientID&filterValue=296228
    ///
    /// Response: {error: "0"}
    ///
    /// osirix://?methodName=retrieve&serverName=LaTour&filterKey=StudyInstanceUID&filterValue=2.16.840.1.113669.632.20.121711.10000348708
    /// osirix://?methodName=Retrieve&retrieveOnlyIfNeeded=yes&ServerName=LaTour&filterKey=StudyInstanceUID&filterValue=2.16.840.1.113669.632.20.121711.10000348708&then=Open
    @objc(Retrieve:error:)
    public func retrieve(_ paramDict: NSDictionary?, error: NSErrorPointer) -> NSDictionary? {
        Self.answering(error) {
            let parameters = paramDict as? [String: Any]
            // The names in any case: one PACS writes ServerName where another writes serverName.
            let parameter = RISRequestRules.parameters(paramDict as? [AnyHashable: Any])
            guard let serverName = RISRequestRules.nonEmptyText(parameter("serverName")) else {
                NSLog("****** XMLRPC server name is empty: %@", QueryLog.describeRetrieveParameters(parameters) as NSString)
                RISRequestAlert.report(RISRequestAlert.noServerName(), code: 400)
                try Self.fail(400)
            }
            let requestedMode = Self.integerValue(parameter("retrieveMode"))

            // DIMSE and DICOMweb nodes, by description or, for DIMSE, AE title.
            guard let source = RISRequestServers.server(named: serverName) else {
                NSLog("****** XMLRPC server name not found: %@", QueryLog.describeRetrieveParameters(parameters) as NSString)
                RISRequestAlert.report(RISRequestAlert.serverNotFound(serverName), code: -2)
                return Self.answer(-2)
            }

            let filters = RISRequestRules.retrieveFilters(parameter)
            let nodeMode = Int(Self.intValue(source["retrieveMode"]))
            let retrieveMode = RISRequestRules.retrieveMode(node: nodeMode, requested: requestedMode)

            let code = try retrieve(from: source, filters: filters, retrieveMode: Int32(truncatingIfNeeded: retrieveMode),
                                    onlyIfNeeded: RISRequestRules.flag(parameter("retrieveOnlyIfNeeded")),
                                    followUp: RISRequestRules.RetrieveFollowUp(then: parameter("then")))
            if code == -3 {
                NSLog("****** XMLRPC no images found corresponding to this filter: %@", QueryLog.describeRetrieveParameters(parameters) as NSString)
            }
            return Self.answer(code)
        }
    }

    /// Asks `source` for the studies matching `filters` and retrieves them on
    /// a thread of their own, so the caller is answered once the query is.
    /// With `onlyIfNeeded`, a study whose instances the node counts are all
    /// here is not retrieved. `followUp` opens or selects the first study once
    /// images of it are here, on another thread. Returns 0, -3 when nothing
    /// was found or the node could not be asked, and -1 on an exception; the
    /// user is told about the last two. Filters that would ask the node for
    /// more than the request meant are not sent: the request is refused.
    private func retrieve(from source: [String: Any], filters: [(name: Any, value: Any)], retrieveMode: Int32,
                          onlyIfNeeded: Bool = false, followUp: RISRequestRules.RetrieveFollowUp = .none) throws -> Int {
        let serverName = source["Description"] as? String ?? ""
        // A filter the query would leave out, or none with a value, asks
        // the node for more than the request meant: every study it has.
        let refusal = RISRequestRules.refusal(ofRetrieveFilters: filters) {
            QueryFilterAttribute.named($0) != nil || DICOMKeyword.standardTag(for: $0) != nil
        }
        if let refusal {
            let asked = filters.map { QueryLog.term(key: $0.name as? String, value: $0.value) }.joined(separator: ", ")
            NSLog("****** XMLRPC retrieve not sent, its filters ask for too much: %@", asked as NSString)
            RISRequestAlert.report(RISRequestAlert.retrieveNotSent(server: serverName, refusal: refusal), code: 400)
            try Self.fail(400)
        }
        var requested: [String: Any] = [:]
        for filter in filters {
            requested["\(filter.name)"] = filter.value
        }
        let filtersText = RISRequestRules.describe(filters: requested)

        var code = -1
        if let exception = HorosObjCException.caught({
            let rootNode = DCMTKRootQueryNode.queryNode(dataset: nil, callingAET: UserDefaults.defaultAETitle(),
                                                        calledAET: source["AETitle"] as? String,
                                                        hostname: source["Address"] as? String,
                                                        port: Self.intValue(source["Port"]),
                                                        transferSyntax: 0, compression: 0, extraParameters: source)
            // The failure is told below, once, with the request it belongs to.
            rootNode.setShowErrorMessage(false)
            rootNode.query(withValues: filters.map { NSDictionary(objects: [$0.value, $0.name], forKeys: ["value" as NSString, "name" as NSString]) })

            let found = rootNode.children() ?? []
            if !found.isEmpty {
                let children = onlyIfNeeded ? found.filter { self.isNeeded($0 as? DCMTKQueryNode) } : found
                if !children.isEmpty {
                    let order = Self.objectsAndKeys([(UserDefaults.defaultAETitle(), "moveDestination"),
                                                     (NSNumber(value: retrieveMode), "retrieveMode"), (children, "children")])
                    let handed = RetrieveOrder(interface: self, value: order)
                    self.startRetrieveThread(count: children.count) { handed.interface.threadRetrieve(handed.value) }
                } else {
                    NSLog("XMLRPC Retrieve: every study found is whole here; nothing is retrieved")
                }
                if followUp != .none {
                    let studies = found.compactMap { ($0 as? DCMTKQueryNode)?.uid() }
                    let wait = RetrieveOrder(interface: self, value: (studies, serverName, filtersText))
                    ActivityThread.startUnlisted(name: "XML-RPC open after a retrieve") { _ in
                        wait.interface.follow(followUp, studies: wait.value.0, server: wait.value.1, filters: wait.value.2)
                    }
                }
                code = 0
                return
            }

            let message = rootNode.lastQuerySucceeded
                ? RISRequestAlert.nothingFound(server: serverName, filters: filtersText)
                : rootNode.lastQueryRefusal ?? RISRequestAlert.queryFailed(server: serverName, filters: filtersText)
            RISRequestAlert.report(message, code: -3)
            code = -3
        }) {
            Self.log(exception, stack: true, "-[XMLRPCInterface _retrieveFromServer:filters:retrieveMode:]")
            RISRequestAlert.report(RISRequestAlert.queryFailed(server: serverName, filters: filtersText), code: -1)
            return -1
        }
        return code
    }

    /// Whether a study the node found is retrieved when the request says only
    /// if needed: the files that came here against those the node counts.
    private func isNeeded(_ node: DCMTKQueryNode?) -> Bool {
        guard let node, let uid = node.uid(), let database = privateQueueDatabase(self.database) else { return true }
        var local = LocalFileCount()
        database.performBlockAndWait {
            let here = database.objects(forEntity: "Study", predicate: NSPredicate(format: "studyInstanceUID == %@", uid), error: nil,
                                        fetchLimit: 0, sortDescriptors: nil) ?? []
            for case let study as DicomStudy in here { local = local + study.localFileCount }
        }
        let reported = node.numberImages()?.intValue ?? 0
        let here = local.here(reported: reported) { node.lastRetrieveStands(reported: reported) }
        return RISRequestRules.retrieveIsNeeded(localInstances: here, reportedInstances: reported)
    }

    /// The `then` of a Retrieve: waits for a study of `studies` to have a
    /// series of images here, with the wait DisplayStudy has for a study that
    /// has not arrived yet (`arriving`), and opens it as DisplayStudy does,
    /// or selects it in the database window. It gives up after the seconds
    /// of the retrieve-then-open wait, 30 unless set, and says so. On a
    /// thread of its own: the links that follow do not wait.
    private func follow(_ followUp: RISRequestRules.RetrieveFollowUp, studies: [String], server: String, filters: String) {
        autoreleasepool {
            let seconds = max(1, PreferencesSource.process.preferences[NetworkPreferences.xmlrpcRetrieveOpenWaitSeconds])
            let predicate = NSPredicate(format: "studyInstanceUID IN %@", studies)
            var found: NSManagedObjectID?
            if let database = privateQueueDatabase(self.database) {
                database.performBlockAndWait {
                    // The look does not throw: a fetch that fails finds nothing, and is made again.
                    found = try? self.arriving(within: seconds, in: database) { () -> NSManagedObjectID? in
                        let here = database.objects(forEntity: "Study", predicate: predicate, error: nil, fetchLimit: 0,
                                                    sortDescriptors: nil) ?? []
                        for case let study as DicomStudy in here where (study.imageSeries()?.count ?? 0) > 0 {
                            return study.objectID
                        }
                        return nil
                    }
                }
            }
            guard let found else {
                RISRequestAlert.report(RISRequestAlert.retrievedStudyNotHere(server: server, filters: filters, seconds: seconds), code: -3)
                return
            }
            let action = followUp == .open ? #selector(openObjects(withIDs:)) : #selector(selectObjects(withIDs:))
            performSelector(onMainThread: action, with: [found], waitUntilDone: false)
        }
    }

    /// The retrieve of Retrieve and CMove, one study after the other, until
    /// the Activity row is cancelled.
    @objc(_threadRetrieve:)
    func threadRetrieve(_ order: NSDictionary) {
        autoreleasepool {
            if let exception = HorosObjCException.caught({
                let studies = order.value(forKey: "children") as? NSArray ?? []
                let retrieveMode = Self.intValue(order.value(forKey: "retrieveMode"))
                // A node that refuses its WADO-URI credential is asked for no other study.
                let refusedCredentials = WADORefusedCredentials()
                var index = 0
                for case let study as DCMTKQueryNode in studies {
                    if Thread.current.isCancelled {
                        break
                    }
                    if studies.count > 1 {
                        Thread.current.progress = CGFloat(Float(index) / Float(studies.count))
                        index += 1
                    }
                    Thread.current.status = (study.name() as NSString?)?.length ?? 0 > 0 ? study.name() : Thread.current.status
                    study.refusedCredentials = refusedCredentials
                    study.move(order as? [AnyHashable: Any], retrieveMode: retrieveMode)
                    study.refusedCredentials = nil
                }
            }) {
                Self.log(exception, stack: true, "-[XMLRPCInterface _threadRetrieve:]")
            }
        }
    }

    // MARK: CMove

    /// Method: CMove
    ///
    /// Parameters:
    /// accessionNumber: accessionNumber of the study to retrieve
    /// server: server description where the images are located (See OsiriX Locations Preferences)
    ///
    /// Example: {accessionNumber: "UA876410", server: "Main-PACS"}
    ///
    /// Response: {error: "0"}
    @objc(CMove:error:)
    public func cMove(_ paramDict: NSDictionary?, error: NSErrorPointer) -> NSDictionary? {
        Self.answering(error) {
            let accessionNumber = RISRequestRules.accessionNumber(Self.parameter(paramDict, "accessionNumber"))
            guard (accessionNumber as NSString).length > 0,
                  let serverName = RISRequestRules.nonEmptyText(Self.parameter(paramDict, "server")) else {
                try Self.fail(400)
            }

            guard let source = RISRequestServers.server(named: serverName) else {
                RISRequestAlert.report(RISRequestAlert.serverNotFound(serverName), code: -1)
                return Self.answer(-1)
            }

            // The query is answered before the caller is, so an accession number
            // the node does not know comes back as -3; the retrieve itself runs
            // apart, in the node's own retrieve mode, as Retrieve does.
            let filters: [(name: Any, value: Any)] = [("AccessionNumber", RISRequestRules.accessionFilterValue(accessionNumber))]
            let nodeMode = Self.intValue(source["retrieveMode"])
            return Self.answer(try retrieve(from: source, filters: filters, retrieveMode: nodeMode))
        }
    }
}
