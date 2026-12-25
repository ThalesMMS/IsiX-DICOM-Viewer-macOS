/*=========================================================================
 This file is part of the Horos Project (www.horosproject.org)
 
 Horos is free software: you can redistribute it and/or modify
 it under the terms of the GNU Lesser General Public License as published by
 the Free Software Foundation, �version 3 of the License.
 
 The Horos Project was based originally upon the OsiriX Project which at the time of
 the code fork was licensed as a LGPL project.  However, not all of the the source-code
 was properly documented and file headers were not all updated with the appropriate
 license terms. The Horos Project, originally was licensed under the  GNU GPL license.
 However, contributors to the software since that time have agreed to modify the license
 to the GNU LGPL in order to be conform to the changes previously made to the
 OsiriX Project.
 
 Horos is distributed in the hope that it will be useful, but
 WITHOUT ANY WARRANTY EXPRESS OR IMPLIED, INCLUDING ANY WARRANTY OF
 MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE OR USE. �See the
 GNU Lesser General Public License for more details.
 
 You should have received a copy of the GNU Lesser General Public License
 along with Horos. �If not, see http://www.gnu.org/licenses/lgpl.html
 
 Prior versions of this file were published by the OsiriX team pursuant to
 the below notice and licensing protocol.
 ============================================================================
 Program: � OsiriX
 �Copyright (c) OsiriX Team
 �All rights reserved.
 �Distributed under GNU - LGPL
 �
 �See http://www.osirix-viewer.com/copyright.html for details.
 � � This software is distributed WITHOUT ANY WARRANTY; without even
 � � the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR
 � � PURPOSE.
 ============================================================================*/
//
//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS) — modifications in this fork

import Foundation
import IsiXDICOMDataset
import IsiXImaging

/// The parsed DICOM files the images share, by file revision: every DCMPix
/// that reads frames of one file uses the one parsed object, counted, and the
/// last one to give it back removes it: at the end of its load, an image that
/// is alone in its file; at the end of that of the series (SeriesDecoding), the
/// frames of a multiframe file; when it goes, any other. The cache is under a
/// lock of its own, which the annotations and the DCMTK reads of DicomFile
/// share; a purge waits until no load is in progress.
enum DCMPixParsedFileCache {
    /// The lock of the cache. Every load of an image takes it, on the thread
    /// that decodes a series and on the main thread that shows an image: one
    /// left held stops every load behind it. It is the application's alone,
    /// not the lock the plugin SDK exports (PapyrusLock), which a plugin can
    /// take and leave held; it reports who holds it to whoever waits long,
    /// and the main thread hands back at its idle run loop what something
    /// left it holding (leaveWhatTheMainThreadLeftHeld()).
    static let lock = AccountableLock(of: "the parsed files of the images") { NSLog("%@", $0) }

    /// At a point where the main thread can have no region of the lock open:
    /// what it still holds was left by something that unwound through a
    /// region, and is handed back with a report of where it was taken.
    static func leaveWhatTheMainThreadLeftHeld() {
        lock.releaseIfLeftHeld()
    }

    /// Hands back at each idle pass of the main run loop what the main thread
    /// was left holding. No region of the lock runs a run loop, so the main
    /// thread holds nothing of its own when its loop goes to sleep.
    @MainActor static func watchTheMainRunLoop() {
        let observer = CFRunLoopObserverCreateWithHandler(kCFAllocatorDefault, CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { _, _ in
            leaveWhatTheMainThreadLeftHeld()
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }
    nonisolated(unsafe) static let parsedFiles = NSMutableDictionary()
    nonisolated(unsafe) static let fileFormats = NSMutableDictionary()
    /// The loads in progress, which IsiXImaging counts and the purge waits
    /// for, under the application's exception guard.
    static let loads = LoadsInProgress { HorosObjCException.caught($0) }

    /// Runs `body` counted as one load in progress of the file of `key`. An
    /// NSException raised inside is caught, the load is counted out, and the
    /// exception is raised again for the caller: a `defer` does not run when an
    /// NSException unwinds through it, and a load left counted would make every
    /// later purge wait its ten seconds on the main thread and drop nothing.
    static func counted<T>(of key: String?, _ body: () -> T) -> T {
        var result: T?
        if let raised = loads.counted(of: key ?? "", { result = body() }) { raised.raise() }
        return result!
    }

    /// The parsed object of `key`, taken by `pix`: the cached one, counted; or
    /// `parsed`, cached for the others. nil when neither is there.
    static func take(_ key: String?, parsed: DCMObject?, for pix: DCMPix) -> DCMObject? {
        HorosObjCException.locked(DCMPixParsedFileCache.lock) {
            let group = key.flatMap { parsedFiles.object(forKey: $0 as NSString) } as? NSMutableDictionary
            if let group {
                let object = group.object(forKey: "dcmObject") as? DCMObject
                if pix.horos_retainedCacheGroup != nil {
                    NSLog("******** DCMPix : retainedCacheGroup 3 != nil ! %@", (pix.srcFile ?? "(null)") as NSString)
                }
                group.setValue(NSNumber(value: ((group.object(forKey: "count") as? NSNumber)?.int32Value ?? 0) + 1), forKey: "count")
                pix.horos_retainedCacheGroup = ObjectIdentifier(group)
                pix.horos_cachedFileKey = key as NSString?
                return object
            }
            guard let parsed else { return nil }
            let created = NSMutableDictionary()
            created.setValue(parsed, forKey: "dcmObject")
            if pix.horos_retainedCacheGroup != nil {
                NSLog("******** DCMPix : retainedCacheGroup 4 != nil ! %@", (pix.srcFile ?? "(null)") as NSString)
            }
            created.setValue(NSNumber(value: Int32(1)), forKey: "count")
            pix.horos_retainedCacheGroup = ObjectIdentifier(created)
            pix.horos_cachedFileKey = key as NSString?
            // The key is the file's: a load starts only with a source file, and
            // parsedFileCacheKey() falls back to its path.
            parsedFiles.setObject(created, forKey: key! as NSString)
            return parsed
        }
    }

    /// The files being parsed, each by one of the threads that need it.
    private static let parses = SharedWork<String, DCMObject>()

    /// The parsed object of `key`, taken by `pix`: the cached one, or the one
    /// `parse` makes. Of the threads that ask while it is not cached one
    /// parses, outside the lock of the cache, and the others wait for it.
    static func take(_ key: String, for pix: DCMPix, parsing parse: () -> DCMObject?) -> DCMObject? {
        if let cached = take(key, parsed: nil, for: pix) { return cached }
        var taken: DCMObject?
        var raised: NSException?
        let parsed = parses.value(for: key) {
            raised = HorosObjCException.caught {
                // Another thread may have cached it since the look above.
                taken = take(key, parsed: nil, for: pix)
                if taken == nil, let parsed = parse() { taken = take(key, parsed: parsed, for: pix) }
            }
            return taken
        }
        raised?.raise()
        return taken ?? parsed.flatMap { take(key, parsed: $0, for: pix) }
    }

    /// What `pix` took of the cache, given back: the last image of a file removes it.
    static func release(_ pix: DCMPix) {
        HorosObjCException.locked(DCMPixParsedFileCache.lock) {
            // What a load retained, not whether pixels remain: deinit frees an
            // owned fImage before it gets here, and the parsed file stayed cached.
            guard let retained = pix.horos_retainedCacheGroup else { return }
            let key = (pix.horos_cachedFileKey as String?) ?? pix.srcFile
            let group = key.flatMap { parsedFiles.object(forKey: $0 as NSString) } as? NSMutableDictionary
            if let group, retained == ObjectIdentifier(group) {
                let count = ((group.object(forKey: "count") as? NSNumber)?.int32Value ?? 0) - 1
                group.setValue(NSNumber(value: count), forKey: "count")
                pix.horos_retainedCacheGroup = nil
                if count <= 0 { parsedFiles.removeObject(forKey: key! as NSString) }
            }
            pix.horos_cachedFileKey = nil
        }
    }

    /// The group `pix` took, while the cache still holds it.
    static func group(of pix: DCMPix) -> AnyObject? {
        HorosObjCException.locked(DCMPixParsedFileCache.lock) {
            guard let retained = pix.horos_retainedCacheGroup, let key = (pix.horos_cachedFileKey as String?) ?? pix.srcFile,
                  let group = parsedFiles.object(forKey: key as NSString) as AnyObject?,
                  retained == ObjectIdentifier(group) else { return nil }
            return group
        }
    }

    /// The DCMTK file format `pix` holds, given back.
    static func releaseFileFormat(of pix: DCMPix) {
        objc_sync_enter(fileFormats)
        defer { objc_sync_exit(fileFormats) }
        guard pix.horos_dcmtkDcmFileFormat != nil else { return }
        if let path = pix.srcFile, let group = fileFormats.object(forKey: path as NSString) as? NSMutableDictionary {
            let count = ((group.object(forKey: "count") as? NSNumber)?.int32Value ?? 0) - 1
            group.setValue(NSNumber(value: count), forKey: "count")
            if count == 0 { fileFormats.removeObject(forKey: path as NSString) }
        }
        pix.horos_dcmtkDcmFileFormat = nil
    }

    /// Every parsed file dropped, on the main thread, once no load is in progress (10 s at most).
    static func purge() {
        guard Thread.isMainThread else {
            DCMPix.performSelector(onMainThread: #selector(DCMPix.purgeCachedDictionaries), with: nil, waitUntilDone: false)
            return
        }
        drop { _ in true }
    }

    /// The parsed files of the volume at `path` dropped, on any thread, once no
    /// load of one of them is in progress (10 s at most). The loads of the
    /// files of other volumes are not waited for, and their files stay.
    static func purge(filesOfVolumeAt path: String) {
        let files = VolumeFiles(ofVolumeAt: path)
        drop { files.contains($0) }
    }

    /// Drops the files whose key `leaves` accepts.
    private static func drop(where leaves: (String) -> Bool) {
        // Neither lock may stay held when the purge raises: the count of loads
        // would stop every later purge, the lock of the cache every image
        // load. The wait leaves the count; the region leaves the lock.
        let wait = loads.whenNoneInProgress(of: leaves) {
            HorosObjCException.locked(DCMPixParsedFileCache.lock) {
                for case let key as String in parsedFiles.allKeys where leaves(key) { parsedFiles.removeObject(forKey: key) }
                H264StreamDecoder.purgeCache(where: leaves)
            }
        }
        switch wait {
        case .gaveUp(let inProgress):
            NSLog("****** failed to acquire lock on purgeCacheLock during 10 secs : purgeCacheLock condition: %d", Int32(inProgress))
        case .ran(let raised):
            raised?.raise()
        }
    }
}

/// Loading the image from its file: -CheckLoadIn, the DICOM file through DCMTK,
/// the formats that are not DICOM (DCMPix+NonDICOM.swift) and the frame that
/// could not be read; -revert, which gives the pixels and the parsed file back.
extension DCMPix {

    /// The body of -CheckLoadIn: the pixels from the file, when there are none yet.
    final func loadIfNeeded() {
        guard horos_fImage == nil else { return }
        var success = false
        horos_VOILUTApplied = false
        horos_useVOILUT = false
        horos_needToCompute8bitRepresentation = true
        horos_fileIsOfAnotherImage = false

        if DCMPixSettings.protectedMode { return }
        if srcFile == nil { return }

        if horos_isBonjour && !fetchSharedFile() { return }

        let readAsDICOM = isDICOMFile(srcFile)
        horos_nonDICOM = !readAsDICOM
        if readAsDICOM {
            autoreleasepool {
                var loaded = false
                if let exception = HorosObjCException.caught({ loaded = self.loadDICOMWithDCMTK() }) {
                    NSLog("CheckLoadIn Exception")
                    NSLog("%@", exception.description)
                    NSLog("Exception for this file: %@", (srcFile ?? "(null)") as NSString)
                    loaded = false
                }
                success = loaded
                checkSUV()
            }
        }

        if horos_fileIsOfAnotherImage {
            // The file of another image is not tried as another format either.
            // The annotations are the row's, with none of the file's, as those
            // of a file no format reads: the view draws the sentence of an
            // empty frame with them.
            loadCustomImageAnnotationsPapyLink(-1, dcmLink: nil)
        } else if !success {
            loadNonDICOMImage()
        }

        if horos_fImage == nil {
            NSLog("not able to load the image : %@", (srcFile ?? "(null)") as NSString)
            if let volume = horos_fExternalOwnedImage {
                // The buffer is the series' volume, and the slice of it this
                // object was given is the size the database recorded for the
                // image. Calling the frame 128 by 128 anyway made the view read
                // four times what the slice holds, and what it read was the
                // frames beside it: a band of noise under the sentence saying
                // the image could not be read. The frame stays the size the
                // buffer is.
                horos_fImage = volume
                if horos_savedWidthInDB > 0 && horos_savedWidthInDB != OsirixDicomImageSizeUnknown &&
                    horos_savedHeightInDB > 0 && horos_savedHeightInDB != OsirixDicomImageSizeUnknown {
                    horos_width = Int(horos_savedWidthInDB)
                    horos_height = Int(horos_savedHeightInDB)
                }
                if horos_width <= 0 { horos_width = 1 }
                if horos_height <= 0 { horos_height = 1 }
            } else {
                horos_fImage = malloc(128 * 128 * 4)?.assumingMemoryBound(to: Float.self)
                horos_height = 128
                horos_width = 128
            }
            horos_isRGB = false
            horos_notAbleToLoadImage = true
            // A frame that could not be read is empty and says so; what was
            // here filled it with a gradient.
            if let image = horos_fImage { memset(image, 0, horos_width * horos_height * 4) }
            missingPixelsReason = sopClassUID?.hasPrefix(EncapsulatedDocument.structuredReportPrefix) == true
                ? MissingPixelsReason.reasonForUnreadableReport() : MissingPixelsReason.reasonForUnreadableFrame()
        }

        if horos_isRGB, let image = horos_fImage {
            // The alpha of a colour image is the mean of its channels.
            ColourChannels.fillAlpha(UnsafeMutableRawPointer(image).assumingMemoryBound(to: UInt8.self), count: horos_width * horos_height)
        }

        horos_olderImageFieldsFollow()

        // One pass of this body is one decode: how the preview proves that
        // drawing a frame and choosing its window share one read of the file.
        DCMPixSettings.countDecodedFrame()

        // What was decoded belongs to the file as it was at this moment.
        horos_loadedFileRevision = nil
        if horos_fImage != nil, let path = srcFile {
            horos_loadedFileRevision = FileRevision(path: path)
        }
    }

    /// The file of the shared database, copied here: `srcFile`, which stays
    /// what it was while there is none, so that a later load asks again, some
    /// seconds after a failure. The image says meanwhile why it is empty.
    final func fetchSharedFile(clock: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) -> Bool {
        guard horos_sharedFileRetry.mayAsk(at: clock()) else { return false }
        guard let local = localFileOfSharedImage() else {
            horos_sharedFileRetry.failed(at: clock())
            missingPixelsReason = MissingPixelsReason.reasonForSharedFileNotDownloaded()
            return false
        }
        if horos_sharedFileRetry.hasFailed { missingPixelsReason = nil }
        horos_sharedFileRetry.succeeded()
        srcFile = local
        return true
    }

    /// Whether the image has no pixels because the last request for its file
    /// to the shared database failed. Loads nothing.
    final var lacksSharedFile: Bool {
        horos_checking?.lock()
        defer { horos_checking?.unlock() }
        return horos_fImage == nil && horos_sharedFileRetry.hasFailed
    }

    /// Loads an image that lacks its shared file, however recent the failure.
    final func loadSharedFileAgain() {
        horos_checking?.lock()
        horos_sharedFileRetry.askAtOnce()
        horos_checking?.unlock()
        checkLoad()
    }

    /// Whether the file is to be read as DICOM: what the database says of an
    /// image it has, and what the file starts with otherwise.
    final func isDICOMFile(_ file: String?) -> Bool {
        if horos_imageObjectID != nil {
            return horos_fileTypeHasPrefixDICOM
        }
        return DicomFile.isDICOMFile(file)
    }

    /// The parsed-file cache key: the path and its file revision, so that a
    /// replaced or reused path never serves the previous file; the path when
    /// there is no file.
    final func cacheKey() -> String? {
        if let path = srcFile, let key = FileRevision.cacheKey(forPath: path) { return key }
        return srcFile
    }

    /// The body of -loadDICOMWithDCMTK: the file through DCMTK, the parsed
    /// object shared with the other images of the file, the attributes, then
    /// the frame.
    final func loadDICOM() -> Bool {
        // Isolated IVUS gate: an unloadable ultrasound cine crashed thumbnail
        // initialisation and then every subsequent database open. A diagnosis
        // instead of a decode; the manufacturer is not consulted.
        if let path = srcFile, !path.isEmpty {
            let ivus = IVUSTriageCache.assessment(ofPath: path)
            if ivus.appliesToFile && !ivus.thumbnailCompatible {
                NSLog("------ loadDICOMWithDCMTK: %@ not loaded (%@)", (path as NSString).lastPathComponent as NSString,
                      ((ivus.recordedError?.isEmpty ?? true) ? "IVUS/US object the thumbnail stack cannot load" : ivus.recordedError!) as NSString)
                horos_notAbleToLoadImage = true
                return false
            }
        }

        // Memory test: the parsed file takes about one and a half times its size.
        let attributes = try? FileManager.default.attributesOfItem(atPath: srcFile ?? "")
        let fileSize = UInt64(Double((attributes?[.size] as? NSNumber)?.uint64Value ?? 0) * 1.5)
        guard let memoryTest = malloc(Int(clamping: fileSize)) else {
            NSLog("------ loadDICOMWithDCMTK memory test failed -> return")
            return false
        }
        free(memoryTest)

        // The load is counted for the purge. What the scope raises outside its
        // own guards (the cache, an attribute of the parsed file) goes on to
        // the caller once the load is counted out.
        //
        // Keyed by the file revision, not the path: a re-import, a rename
        // over the path or a reused database number must never be served the
        // previous file's mapping.
        let key = parsedFileCacheKey()
        return autoreleasepool { DCMPixParsedFileCache.counted(of: key) { () -> Bool in
            let taken = key.flatMap { key in
                DCMPixParsedFileCache.take(key, for: self) {
                    var parsed: DCMObject?
                    if let exception = HorosObjCException.caught({ parsed = self.srcFile.flatMap { DCMObject.object(contentsOfFile: $0) } }) {
                        NSLog("******** loadDICOMWithDCMTK exception : %@", exception)
                        parsed = nil
                    }
                    return parsed
                }
            }

            guard let dcmObject = taken else {
                NSLog("******** loadDICOMWithDCMTK - no DCMObject at srcFile address, nothing to do")
                return false
            }
            // The file is whole in memory, Pixel Data included: with no other
            // image to share it with, it is of no use past this load.
            let alone = isAloneInItsFile(dcmObject)
            defer { if alone { releaseParsedFile() } }

            // A row that came to name the file of another image is not shown
            // that image under its own names: the file is to state the SOP
            // Instance UID the row keeps. Nothing of the file is read into
            // this object, nor written to the row.
            if let recorded = horos_recordedSOPInstanceUID,
               !RecordedInstance.accepts(fileUID: dcmObject.attributeValue(withName: "SOPInstanceUID") as? String,
                                         forRecordUID: recorded as String, numberOfFrames: Int(horos_numberOfFrames)) {
                NSLog("------ loadDICOMWithDCMTK: %@ not loaded: it states another SOP Instance UID than the record that names it",
                      ((srcFile ?? "") as NSString).lastPathComponent as NSString)
                horos_fileIsOfAnotherImage = true
                return false
            }

            var result = true
            var encapsulated = false
            if let exception = HorosObjCException.caught({
                self.readImageIdentification(from: dcmObject)
                // An encapsulated PDF or CDA, an image file wrapped in pixel data,
                // a structured report and an object that is not an image:
                // DCMPix+EncapsulatedDocuments.swift.
                encapsulated = self.loadEncapsulatedDocument(of: dcmObject)
            }) {
                NSLog("CheckLoadIn Exception")
                NSLog("%@", exception.description)
                NSLog("Exception for this file: %@", (srcFile ?? "(null)") as NSString)
                return false
            }
            if encapsulated { return true }

            var raised: NSException?
            if let exception = HorosObjCException.caught({
                raised = self.readImageAttributes(from: dcmObject)
                if raised == nil {
                    if dcmObject.attributeValue(forKey: "7FE0,0008") != nil || dcmObject.attributeValue(forKey: "7FE0,0009") != nil {
                        self.loadFloatingFrame(self.horos_frameNo, of: dcmObject)
                    } else if dcmObject.attributeValue(withName: "PixelData") != nil {
                        raised = self.loadFrame(self.horos_frameNo, of: dcmObject)
                    } else {
                        self.loadAbsentPixelData()
                    }
                }
                if raised == nil {
                    ImagePlaneGeometryFunctions.settlePixelSpacing(x: &self.horos_pixelSpacingX, y: &self.horos_pixelSpacingY,
                                                               ratio: &self.horos_pixelRatio,
                                                               magnification: self.horos_estimatedRadiographicMagnificationFactor)
                    self.loadCustomImageAnnotationsPapyLink(-1, dcmLink: dcmObject)
                }
            }) {
                raised = exception
            }
            if let raised {
                NSLog("******** loadDICOMWithDCMTK exception 2: %@", raised)
                result = false
            }
            return result
        } }
    }

    /// Whether `dcmObject` gives this image alone: neither the file nor the
    /// database, which counts the pages of a document, says that it has others.
    private func isAloneInItsFile(_ dcmObject: DCMObject) -> Bool {
        let stated = dcmObject.attributeValue(withName: "NumberofFrames")
        let frames = (stated as? NSString)?.integerValue ?? (stated as? NSNumber)?.intValue ?? 1
        return frames <= 1 && horos_numberOfFrames <= 1 && horos_frameNo == 0
    }

    /// The body of -revert:: the pixels and what was read with them dropped,
    /// the parsed file given back; the next access loads the file again.
    final func revertLoading(reloadingAnnotations reloadAnnotations: Bool) {
        guard horos_fImage != nil else { return }
        horos_checking?.lock()
        self.horos_SUVConverted = false
        self.calculatedUnit = nil
        self.valuesWereReplaced = false
        self.horos_hasSUV = false
        self.suvSource = SUVParameters()
        self.suvEdited = false
        self.movedInPanel = .zero
        self.horos_fullww = 0
        self.horos_fullwl = 0
        // The window of a VOI LUT is that of the table's output. The reader
        // replaces it only when the file states one: without this, an image
        // read again with the table off was drawn through the table's window.
        if self.horos_VOILUTApplied { (self.horos_savedWL, self.horos_savedWW) = (0, 0) }
        self.kill8bitsImage()
        self.horos_acquisitionTime = nil
        self.acquisitionTimeIsGiven = false
        self.cineFrameOffsetSeconds = nil
        self.radiographicField = nil
        self.patientOrientation = nil
        self.seriesMoves = []
        self.measurementScaleSource = .unknown
        self.quantitativeFrame = nil
        self.hasEditedPixels = false
        self.overlayLayer = nil
        self.gantryTiltDegrees = nil
        self.gantryTiltShift = .zero
        self.horos_pixelSpacingFromUltrasoundRegions = false
        self.horos_usRegions = nil
        self.horos_acquisitionDate = nil
        self.horos_rescaleType = nil
        self.horos_radiopharmaceuticalStartTime = nil
        self.injectionTimeIsGiven = false
        self.horos_repetitiontime = nil
        self.horos_echotime = nil
        self.horos_flipAngle = nil
        self.horos_laterality = nil
        self.horos_viewPosition = nil
        self.horos_patientPosition = nil
        self.horos_units = nil
        self.horos_decayCorrection = nil
        if reloadAnnotations { self.reloadAnnotations() }
        self.releaseParsedFile()
        self.horos_loadedFileRevision = nil
        self.releasePixels(keepingVolume: true)
        self.horos_needToCompute8bitRepresentation = true
        horos_checking?.unlock()
    }
}
