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

import AppKit
import IsiXDICOMNetwork
import IsiXPreferences

// Template for DCMTK presentation state command-line applications (sample .cfg files in DCMTK source under dcmpstat/etc)
//
private let DCMTK_PRINTER_CONFIG_TEMPLATE = """

[[GENERAL]]

[DATABASE]
Directory = database

[NETWORK]
aetitle = {{HOROS_AETITLE}}

[[COMMUNICATION]]

[PRINTSCP]
Aetitle = {{PRINTER_AETITLE}}
Description = DICOM Printer
Hostname = {{HOST}}
Port = {{PORT}}
Type = LOCALPRINTER
DisableNewVRs = true
DisplayFormat={{COLUMNS}},{{ROWS}}
FilmDestination = {{FILM_DESTINATION}}
FilmSizeID = {{FILM_SIZE}}
ImplicitOnly = true
MagnificationType = {{MAGNIFICATION_TYPE}}
MaxDensity = 320
MaxPDU = 16384
MediumType = {{MEDIUM_TYPE}}
OmitSOPClassUIDFromCreateResponse = true
PresentationLUTMatchRequired = true
PresentationLUTinFilmSession = false
Supports12Bit = false
SupportsPresentationLUT = false
"""

private let DCMTK_LOGGER_CONFIG_TEMPLATE = """
log4cplus.rootLogger = INFO, logfile
log4cplus.appender.logfile = log4cplus::FileAppender
log4cplus.appender.logfile.File = {{LOG_DIRECTORY}}/print.log
log4cplus.appender.logfile.Append = true
log4cplus.appender.logfile.ImmediateFlush = true
"""

private let VERSIONNUMBERSTRING = "v1.00.000"

// MARK: Tables
// The tables of the former file. They were C arrays with external linkage that
// no header declared; the indexes are the tags the xib and the preferences store.
private let filmOrientationTag = ["Portrait", "Landscape"]
private let filmDestinationTag = ["Processor", "Magazine"]
private let filmSizeTag = ["8 IN x 10 IN", "8.5 IN x 11 IN", "10 IN x 12 IN", "10 IN x 14 IN", "11 IN x 14 IN", "11 IN x 17 IN", "14 IN x 14 IN", "14 IN x 17 IN", "24 CM x  24 CM", "24 CM x  30 CM", "A4", "A3"]
private let magnificationTypeTag = ["NONE", "BILINEAR", "CUBIC", "REPLICATE"]
private let trimTag = ["NO", "YES"]
private let imageDisplayFormatTag = ["Standard 1,1", "Standard 1,2", "Standard 2,1", "Standard 2,2", "Standard 2,3", "Standard 2,4", "Standard 3,3", "Standard 3,4", "Standard 3,5", "Standard 4,4", "Standard 4,5", "Standard 4,6", "Standard 5,6", "Standard 5,7"]
private let imageDisplayFormatNumbers: [Int32] = [1,2,2,4,6,8,9,12,15,16,20,24,30,35]
private let imageDisplayFormatRows: [Int32] =    [1,1,2,2,2,2,3, 3, 3, 4, 4, 4, 5, 5]
private let imageDisplayFormatColumns: [Int32] = [1,2,1,2,3,4,3, 4, 5, 4, 5, 6, 6, 7]
private let borderDensityTag = ["BLACK", "WHITE"]
private let emptyImageDensityTag = ["BLACK", "WHITE"]
private let priorityTag = ["HIGH", "MED", "LOW"]
private let mediumTag = ["Blue Film", "Clear Film", "Paper"]

/// `[[dict valueForKey: key] intValue]`: the printer settings hold numbers and
/// strings. (A dynamic `intValue` on AnyObject also names NSControl's, which is
/// main-actor isolated.)
private func ayIntValue(_ dict: AnyObject?, _ key: String) -> Int32 {
    let value = dict?.value(forKey: key)
    if let number = value as? NSNumber { return number.int32Value }
    if let string = value as? NSString { return string.intValue }
    return 0
}

/// `table[[[dict valueForKey: key] intValue]]`
private func ayTag<T>(_ table: [T], _ dict: AnyObject?, _ key: String) -> T {
    return table[Int(ayIntValue(dict, key))]
}

/// An argument of `%@`: nil is printed "(null)", as by -stringWithFormat:.
/// For what is logged or shown; the print script takes its words from values
/// that are there (`ayText`).
private func ayArg(_ value: Any?) -> CVarArg {
    if let value = value as AnyObject? as? NSObject { return value }
    if let value = value { return String(describing: value) as NSString }
    return "(null)" as NSString
}

/// A text setting of the printer, or nil when it has none: the key missing, a
/// null, or nothing but spaces. The printer is then asked nothing about it,
/// rather than given a word that stands for the absence.
private func ayText(_ value: Any?) -> String? {
    let text = (value as? String) ?? (value as? NSNumber)?.stringValue
    guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
    return text
}

/// `value` as one word of the print script, whatever it holds. Between single
/// quotes bash takes every character as itself: nothing is expanded, run or
/// split. A single quote in the value ends them, stands escaped, and opens
/// them again. Every value and path the script names goes through here.
private func ayShellWord(_ value: String) -> String {
    return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
}

/// A setting as print.cfg takes it, or nil when there is none. DCMTK reads a
/// value to the end of its line, and the line after it as the next setting: a
/// line break, or another control character, in the value becomes a space.
private func ayConfigValue(_ value: Any?) -> String? {
    guard let text = (value as? String) ?? (value as? NSNumber)?.stringValue else { return nil }
    let unbroken = text.unicodeScalars.map { scalar -> Character in
        CharacterSet.controlCharacters.contains(scalar) || CharacterSet.newlines.contains(scalar) ? " " : Character(scalar)
    }
    let line = String(unbroken).trimmingCharacters(in: .whitespaces)
    return line.isEmpty ? nil : line
}

/// What the user is told when the printer's settings lack what a job needs to
/// reach it, the first of them; nil when they have its AE title, address and
/// port. Such a printer is refused before anything is prepared.
private func ayIncompletePrinter(_ printer: AnyObject?) -> String? {
    if ayConfigValue(printer?.value(forKey: "aeTitle")) == nil {
        return NSLocalizedString("This printer has no AE Title. Set it in the DICOM Print preferences.", comment: "")
    }
    if ayConfigValue(printer?.value(forKey: "host")) == nil {
        return NSLocalizedString("This printer has no address. Set it in the DICOM Print preferences.", comment: "")
    }
    if ayConfigValue(printer?.value(forKey: "port")) == nil {
        return NSLocalizedString("This printer has no port. Set it in the DICOM Print preferences.", comment: "")
    }
    return nil
}
// MARK: End of tables

// MARK: Print job outcome
/// What the user is told of a failed print job. The reading of the script's
/// output is IsiXDICOMNetwork's; the sentences stay here, with the app's
/// localized strings.
extension DICOMPrintJobFailure {
    /// One sentence saying what failed.
    var sentence: String {
        switch self {
        case .launch: return NSLocalizedString("The print script could not be started.", comment: "")
        case .setup: return NSLocalizedString("Can't write to temporary directory.", comment: "")
        case .layout: return NSLocalizedString("The film pages could not be prepared for the printer (dcmpsprt).", comment: "")
        case .printerSettings: return NSLocalizedString("The print job could not be set up with the settings of this printer.", comment: "")
        case .unreachable: return NSLocalizedString("The printer could not be reached, or it refused the connection.", comment: "")
        case .refused(let code): return String(format: NSLocalizedString("The printer refused the print job (DIMSE status %@).", comment: ""), String(format: "0x%04X", code))
        case .interrupted: return NSLocalizedString("The print job stopped while it was being sent to the printer.", comment: "")
        case .status(let status): return String(format: NSLocalizedString("The print script ended with status %d.", comment: ""), status)
        }
    }
}

/// The print log, and what a failed job leaves next to it for the user to send:
/// print.cfg, which holds the printer's address and film settings but nothing
/// about the patient, and the job's output. The job folder itself, with the
/// images and the Stored Prints, is still deleted.
enum DICOMPrintJobLog {
    static let directoryPath = (NSHomeDirectory() as NSString).appendingPathComponent("Library/Logs/IsiXDicomPrint")
    static let keptFolderPrefix = "Failed print job "
    /// Older folders of failed jobs are removed beyond this many.
    static let keptFolderLimit = 10

    /// The entry the app writes for a job: its status, then what the script wrote.
    static func entry(jobID: String, status: String, output: String) -> String {
        var text = "\(NSDate().description): Print job \(jobID) \(status)\n"
        if !output.isEmpty { text += output.hasSuffix("\n") ? output : output + "\n" }
        return text
    }

    static func append(_ entry: String, toLogIn directory: String) {
        let path = (directory as NSString).appendingPathComponent("print.log")
        if !FileManager.default.fileExists(atPath: path) {
            FileManager.default.createFile(atPath: path, contents: nil)
        }
        guard let handle = FileHandle(forWritingAtPath: path) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data(entry.utf8))
    }

    /// Copies print.cfg and writes the job's entry into a new folder in `directory`;
    /// returns the folder's name, or nil when nothing could be kept.
    static func keep(jobDirectory: String, entry: String, in directory: String) -> String? {
        let manager = FileManager.default
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH-mm-ss"
        let base = keptFolderPrefix + formatter.string(from: Date())
        var name = base
        var suffix = 2
        while manager.fileExists(atPath: (directory as NSString).appendingPathComponent(name)) {
            name = "\(base) \(suffix)"
            suffix += 1
        }
        let folder = (directory as NSString).appendingPathComponent(name)
        guard (try? manager.createDirectory(atPath: folder, withIntermediateDirectories: false)) != nil else { return nil }
        let configuration = (jobDirectory as NSString).appendingPathComponent("print.cfg")
        if manager.fileExists(atPath: configuration) {
            try? manager.copyItem(atPath: configuration, toPath: (folder as NSString).appendingPathComponent("print.cfg"))
        }
        try? Data(entry.utf8).write(to: URL(fileURLWithPath: (folder as NSString).appendingPathComponent("print-job.log")))
        let kept = ((try? manager.contentsOfDirectory(atPath: directory)) ?? []).filter { $0.hasPrefix(keptFolderPrefix) }.sorted()
        for old in kept.dropLast(keptFolderLimit) {
            try? manager.removeItem(atPath: (directory as NSString).appendingPathComponent(old))
        }
        return name
    }

    /// What failed, then where the details are.
    static func alertMessage(_ failure: DICOMPrintJobFailure, logDirectory: String?, keptFolder: String?) -> String {
        guard let logDirectory else { return failure.sentence }
        let shown = (logDirectory as NSString).abbreviatingWithTildeInPath
        if let keptFolder {
            return failure.sentence + " " + String(format: NSLocalizedString("Details are in print.log in %@, and the settings and output of this job were kept there in the folder “%@”.", comment: ""), shown, keptFolder)
        }
        return failure.sentence + " " + String(format: NSLocalizedString("Details are in print.log in %@.", comment: ""), shown)
    }
}
// MARK: End of print job outcome

/// -replaceOccurrencesOfString:withString:options:range: over the whole string,
/// with NSCaseInsensitiveSearch. A replacement that is not a string raises, as
/// Foundation did for the former nil or non-string value.
private func ayReplace(_ string: NSMutableString, _ target: String, _ replacement: Any?) {
    guard let replacement = replacement as? String else {
        NSException(name: .invalidArgumentException, reason: "*** -[__NSCFString replaceOccurrencesOfString:withString:options:range:]: nil argument", userInfo: nil).raise()
        return
    }
    string.replaceOccurrences(of: target, with: replacement, options: .caseInsensitive, range: NSMakeRange(0, string.length))
}

/// `-[NSMutableDictionary setObject:forKey:]` sent to an object typed `id`.
private func aySetObject(_ dictionary: Any?, _ object: Any, _ key: String) {
    guard let dictionary = dictionary as AnyObject? else { return }
    _ = dictionary.perform(#selector(NSMutableDictionary.setObject(_:forKey:)), with: object, with: key)
}

/// Window Controller for DICOM printing.
///
/// Implemented in Swift: the Objective-C name, the selectors and
/// AYDicomPrintWindowController.h are those of the former class. It is the
/// File's Owner of AYDicomPrint.xib.
@objc(AYDicomPrintWindowController)
public final class AYDicomPrintWindowController: NSWindowController, NSWindowDelegate {
    private var m_PrinterOnImage: NSImage?
    private var m_PrinterOffImage: NSImage?
    /// Not retained by the former class (an ivar under manual retain/release):
    /// weak, so that a viewer closed meanwhile reads as nil.
    private weak var m_CurrentViewer: ViewerController?

    @IBOutlet var m_ImageSelection: NSMatrix?
    @IBOutlet var m_PrinterController: NSArrayController?

    @IBOutlet var m_ProgressSheet: NSPanel?
    @IBOutlet var m_ProgressMessage: NSTextField?
    @IBOutlet var m_ProgressTabView: NSTabView?
    @IBOutlet var m_ProgressOKButton: NSButton?
    @IBOutlet var m_ProgressIndicator: NSProgressIndicator?

    @IBOutlet var m_PrintButton: NSButton?
    @IBOutlet var m_ToggleDrawerButton: NSButton?
    @IBOutlet var m_VerifyConnectionButton: NSButton?

    @IBOutlet var entireSeriesBox: NSBox?
    @IBOutlet var entireSeriesInterval: NSSlider?, entireSeriesFrom: NSSlider?, entireSeriesTo: NSSlider?
    @IBOutlet var entireSeriesIntervalText: NSTextField?, entireSeriesFromText: NSTextField?, entireSeriesToText: NSTextField?
    @IBOutlet var m_pages: NSTextField?

    @IBOutlet var formatPopUp: NSPopUpButton?
    @IBOutlet var m_VersionNumberTextField: NSTextField?

    /// Taken by the print thread while DCMTK prints.
    private nonisolated let printing = NSLock()

    private var windowFrameToRestore = NSRect.zero
    private var scaleFitToRestore = false
    /// The image the viewer showed when the window opened.
    private var imageToRestore: Int?

    /// `+tagForKey:array:size:` of the former class, which took a C array.
    private static func tag(forKey v: Any?, array: [String]) -> String {
        for i in 0..<array.count {
            if (array[i] as NSString).isEqual(to: v as? String) {
                return String(format: "%d", Int32(i))
            }
        }

        NSLog("*** not found updateAllPreferencesFormat : %@", ayArg(v))

        return "0"
    }

    /// The printers of the preferences, which the nib's array controller shows.
    private class var configuredPrinters: NSArray? {
        return UserDefaults.standard.array(forKey: "AYDicomPrinter") as NSArray?
    }

    @objc public class func updateAllPreferencesFormat() {
        var updated = false
        let printers = configuredPrinters?.mutableCopy() as? NSMutableArray

        var i = 0
        while i < (printers?.count ?? 0) {
            let dict = printers!.object(at: i) as AnyObject

            if dict.value(forKey: "imageDisplayFormatTag") == nil {
                let mDict = NSMutableDictionary(dictionary: dict as! [AnyHashable: Any])

                mDict.setObject(AYDicomPrintWindowController.tag(forKey: dict.value(forKey: "filmOrientation"), array: filmOrientationTag), forKey: "filmOrientationTag" as NSString)

                mDict.setObject(AYDicomPrintWindowController.tag(forKey: dict.value(forKey: "filmDestination"), array: filmDestinationTag), forKey: "filmDestinationTag" as NSString)
                mDict.setObject(AYDicomPrintWindowController.tag(forKey: dict.value(forKey: "filmSize"), array: filmSizeTag), forKey: "filmSizeTag" as NSString)
                mDict.setObject(AYDicomPrintWindowController.tag(forKey: dict.value(forKey: "magnificationType"), array: magnificationTypeTag), forKey: "magnificationTypeTag" as NSString)
                mDict.setObject(AYDicomPrintWindowController.tag(forKey: dict.value(forKey: "trim"), array: trimTag), forKey: "trimTag" as NSString)
                mDict.setObject(AYDicomPrintWindowController.tag(forKey: dict.value(forKey: "imageDisplayFormat"), array: imageDisplayFormatTag), forKey: "imageDisplayFormatTag" as NSString)
                mDict.setObject(AYDicomPrintWindowController.tag(forKey: dict.value(forKey: "borderDensity"), array: borderDensityTag), forKey: "borderDensityTag" as NSString)
                mDict.setObject(AYDicomPrintWindowController.tag(forKey: dict.value(forKey: "emptyImageDensity"), array: emptyImageDensityTag), forKey: "emptyImageDensityTag" as NSString)
                mDict.setObject(AYDicomPrintWindowController.tag(forKey: dict.value(forKey: "priority"), array: priorityTag), forKey: "priorityTag" as NSString)
                mDict.setObject(AYDicomPrintWindowController.tag(forKey: dict.value(forKey: "medium"), array: mediumTag), forKey: "mediumTag" as NSString)

                printers!.replaceObject(at: i, with: mDict)

                updated = true
            }
            i += 1
        }

        if updated {
            UserDefaults.standard.set(printers, forKey: "AYDicomPrinter")
        }
    }

    public override init(window: NSWindow?) {
        super.init(window: window)
    }

    /// -init: -[NSWindowController init] is -initWithWindow: nil.
    @objc public convenience init() {
        self.init(window: nil)
        self.setUp()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    /// The body of the former -init, after [super init].
    private func setUp() {
        AYDicomPrintWindowController.updateAllPreferencesFormat()

        // Without a printer there is nothing to open: the user is told before
        // the viewer is resized and the others leave the screen.
        if (AYDicomPrintWindowController.configuredPrinters?.count ?? 0) == 0 {
            tellNoPrinters()
            return
        }

        // fetch current viewer
        m_CurrentViewer = self._currentViewer()

        // initialize printer state images
        m_PrinterOnImage = NSImage(named: "available")
        m_PrinterOffImage = NSImage(named: "away")

        windowFrameToRestore = NSMakeRect(0, 0, 0, 0)
        imageToRestore = m_CurrentViewer?.imageView()?.curImage
        scaleFitToRestore = m_CurrentViewer?.imageView()?.isScaledFit() ?? false

        if UserDefaults.standard.bool(forKey: "SquareWindowForPrinting") {
            // Off while the window is resized, without writing it to the preferences.
            let alwaysScaleToFit = TemporaryPreference(ViewerPreferences.alwaysScaleToFit)
            alwaysScaleToFit.set(false)

            windowFrameToRestore = m_CurrentViewer?.window?.frame ?? .zero
            var newFrame = AppController.usefullRect(for: m_CurrentViewer?.window?.screen)

            if newFrame.size.width < newFrame.size.height { newFrame.size.height = newFrame.size.width }
            else { newFrame.size.width = newFrame.size.height }

            AppController.resizeWindow(withAnimation: m_CurrentViewer?.window, newSize: newFrame)
            if scaleFitToRestore { m_CurrentViewer?.imageView()?.scaleToFit() }

            alwaysScaleToFit.restore()
        }

        for case let v as ViewerController in ViewerController.getDisplayed2DViewers() ?? NSMutableArray() {
            if v !== m_CurrentViewer {
                v.window?.orderOut(self)
            }
        }

        self.window?.center()
    }

    private func tellNoPrinters() {
        _ = HorosAlertPanel.run(title: NSLocalizedString("DICOM Print", comment: ""), message: NSLocalizedString("No DICOM printers were found, please add a dicom printer in the preferences.", comment: ""), defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: nil, otherButton: nil)
    }
    //
    //- (void) windowWillClose: (NSNotification*) n
    //{
    //    if( NSIsEmptyRect( windowFrameToRestore) == NO)
    //        [AppController resizeWindowWithAnimation: m_CurrentViewer.window newSize: windowFrameToRestore];
    //}

    public override var windowNibName: NSNib.Name? {
        return "AYDicomPrint"
    }

    /// The texts of the nib come from the catalog in a language that has no
    /// copy of it.
    public override func loadWindow() {
        if !loadWindowReadingCatalog() { super.loadWindow() }
    }

    /// Does not call super, as the former method did not.
    public override func awakeFromNib() {
        MainActor.assumeIsolated {
            let printers = m_PrinterController?.arrangedObjects as? NSArray

            // show dialog if no printers are configured OR open modal print dialog
            if (printers?.count ?? 0) == 0 {
                tellNoPrinters()
                self.restoreViewers()
                self.close()
                return
            }

            // set default printer & printer state to off
            var i = 0
            while i < printers!.count {
                let printerDict = printers!.object(at: i) as AnyObject
                printerDict.setValue(m_PrinterOffImage, forKey: "state")

                if (printerDict.value(forKey: "defaultPrinter") as AnyObject?)?.isEqual(to: "1") ?? false {
                    _ = m_PrinterController?.setSelectionIndex(i)
                }
                i += 1
            }

            m_ProgressIndicator?.usesThreadedAnimation = true
            m_ProgressIndicator?.startAnimation(self)
            m_VersionNumberTextField?.stringValue = VERSIONNUMBERSTRING

            Thread.detachNewThreadSelector(#selector(_verifyConnections(_:)), toTarget: self, with: m_PrinterController?.arrangedObjects)

            let pixCount = m_CurrentViewer?.pixList()?.count ?? 0

            entireSeriesFrom?.maxValue = Double(pixCount)
            entireSeriesTo?.maxValue = Double(pixCount)

            entireSeriesFrom?.numberOfTickMarks = pixCount
            entireSeriesTo?.numberOfTickMarks = pixCount

            if pixCount < 20 {
                entireSeriesFrom?.intValue = 1
                entireSeriesTo?.intValue = Int32(truncatingIfNeeded: pixCount)
                entireSeriesInterval?.intValue = 1
            } else {
                let curImage = Int(m_CurrentViewer?.imageView()?.curImage ?? 0)
                if m_CurrentViewer?.imageView()?.flippedData ?? false { entireSeriesFrom?.intValue = Int32(truncatingIfNeeded: pixCount &- curImage) }
                else { entireSeriesFrom?.intValue = Int32(truncatingIfNeeded: 1 + curImage) }
                entireSeriesTo?.intValue = Int32(truncatingIfNeeded: pixCount)
            }

            entireSeriesToText?.intValue = entireSeriesTo?.intValue ?? 0
            entireSeriesFromText?.intValue = entireSeriesFrom?.intValue ?? 0
            entireSeriesIntervalText?.intValue = entireSeriesInterval?.intValue ?? 0

            self.setPages(self)

            if let window = self.window {
                NSApp.runModal(for: window)
            }
        }
    }

    @IBAction public func cancel(_ sender: Any?) {
        NSApp.stopModal()

        self.restoreViewers()

        self.close()
    }

    /// Takes back what the window did to the viewers: the size of the one that
    /// prints, the image it shows, which follows the sliders of the first and
    /// last images, and the others off the screen.
    private func restoreViewers() {
        if UserDefaults.standard.bool(forKey: "SquareWindowForPrinting") && NSIsEmptyRect(windowFrameToRestore) == false {
            // Off while the window is resized, without writing it to the preferences.
            let alwaysScaleToFit = TemporaryPreference(ViewerPreferences.alwaysScaleToFit)
            alwaysScaleToFit.set(false)

            AppController.resizeWindow(withAnimation: m_CurrentViewer?.window, newSize: windowFrameToRestore)

            if scaleFitToRestore { m_CurrentViewer?.imageView()?.scaleToFit() }

            alwaysScaleToFit.restore()
        }

        if let imageView = m_CurrentViewer?.imageView(), let image = imageToRestore, image != imageView.curImage {
            imageView.setIndex(image)
            imageView.sendSyncMessage(0)
            m_CurrentViewer?.adjustSlider()
        }

        for case let v as ViewerController in ViewerController.get2DViewers() ?? NSMutableArray() {
            v.window?.orderFront(self)
        }

        m_CurrentViewer?.window?.makeKeyAndOrderFront(self)
    }

    @IBAction public func printImages(_ sender: Any?) {
        // The value still being typed in a field counts, for the number of pages asked about too.
        if self.window?.endFieldEditing() == false { return }

        // The orientation, or the printer, may have changed since the format was chosen for the images.
        self.setPages(self)

        if (m_pages?.intValue ?? 0) > 10 && (m_ImageSelection?.selectedCell()?.tag ?? 0) == eAllImages {
            if HorosAlertPanel.runInformational(title: NSLocalizedString("DICOM Print", comment: ""), message: String(format: NSLocalizedString("Are you really sure you want to print %d pages?", comment: ""), m_pages?.intValue ?? 0), defaultButton: NSLocalizedString("OK", comment: ""), alternateButton: NSLocalizedString("Cancel", comment: ""), otherButton: nil) != HorosAlertPanel.defaultResponse { return }
        }

        (sender as? NSControl)?.isEnabled = false

        self._createPrintjobDCMTK()

        self.cancel(self)
    }

    @IBAction public func verifyConnection(_ sender: Any?) {
        Thread.detachNewThreadSelector(#selector(_verifyConnections(_:)), toTarget: self, with: m_PrinterController?.selectedObjects)
    }

    @IBAction public func closeSheet(_ sender: Any?) {
        if let sheet = m_ProgressSheet {
            sheet.sheetParent?.endSheet(sheet)
        }
        m_ProgressSheet?.orderOut(self)
        m_PrintButton?.isEnabled = true
        m_PrintButton?.needsDisplay = true
    }

    @objc(checkView::)
    func checkView(_ aView: NSView!, _ OnOff: Bool) {
        if let control = aView as? NSControl {
            control.isEnabled = OnOff
            return
        }

        // Recursively check all the subviews in the view
        for view in aView?.subviews ?? [] {
            self.checkView(view, OnOff)
        }
    }

    @IBAction public func exportDICOMSlider(_ sender: Any?) {
        if (m_ImageSelection?.selectedCell()?.tag ?? 0) == eAllImages {
            entireSeriesFromText?.takeIntValueFrom(entireSeriesFrom)
            entireSeriesToText?.takeIntValueFrom(entireSeriesTo)

            let senderIntValue: Int32 = (sender as AnyObject?)?.intValue ?? 0
            let senderValue = Int(senderIntValue)
            if m_CurrentViewer?.imageView()?.flippedData ?? false { m_CurrentViewer?.imageView()?.setIndex((m_CurrentViewer?.pixList()?.count ?? 0) &- senderValue) }
            else { m_CurrentViewer?.imageView()?.setIndex(senderValue &- 1) }

            m_CurrentViewer?.imageView()?.sendSyncMessage(0)

            m_CurrentViewer?.adjustSlider()

            self.setPages(self)
        }
    }

    private var seriesRange: DICOMPrintRange {
        DICOMPrintRange(from: entireSeriesFrom?.intValue ?? 1, to: entireSeriesTo?.intValue ?? 1,
                        interval: entireSeriesInterval?.intValue ?? 1)
    }

    func printOptions(columns: Int32, rows: Int32) -> NSDictionary {
        let selection = seriesRange
        return [
            "columns": NSNumber(value: columns),
            "rows": NSNumber(value: rows),
            "mode": NSNumber(value: Int32(truncatingIfNeeded: m_ImageSelection?.selectedCell()?.tag ?? 0)),
            "from": NSNumber(value: selection.indices.lowerBound),
            "to": NSNumber(value: selection.indices.upperBound),
            "interval": NSNumber(value: selection.interval),
        ]
    }

    @IBAction public func setPages(_ sender: Any?) {
        var no_of_images: Int32 = 0

        let dict = (m_PrinterController?.selectedObjects as NSArray?)?.object(at: 0) as AnyObject?

        if formatPopUp?.menu?.item(withTag: Int(ayIntValue(dict, "imageDisplayFormatTag"))) == nil {
            aySetObject((m_PrinterController?.selectedObjects as NSArray?)?.object(at: 0), "0", "imageDisplayFormat")
        }

        let mode = m_ImageSelection?.selectedCell()?.tag ?? 0
        if mode == eAllImages {
            let source = sender as AnyObject?
            if source === entireSeriesTo { entireSeriesToText?.intValue = entireSeriesTo?.intValue ?? 0 }
            if source === entireSeriesFrom { entireSeriesFromText?.intValue = entireSeriesFrom?.intValue ?? 0 }

            if source === entireSeriesToText { entireSeriesTo?.intValue = entireSeriesToText?.intValue ?? 0 }
            if source === entireSeriesFromText { entireSeriesFrom?.intValue = entireSeriesFromText?.intValue ?? 0 }

            no_of_images = seriesRange.imageCount
        } else if mode == eCurrentImage { no_of_images = 1 }
        else if mode == eKeyImages {
            let fileList = m_CurrentViewer?.fileList() as NSArray?
            let roiList = m_CurrentViewer?.roiList() as NSArray?

            no_of_images = 0
            var i = 0
            while i < (fileList?.count ?? 0) {
                let isKeyImage = ((fileList!.object(at: i) as AnyObject).value(forKey: "isKeyImage") as AnyObject?)?.boolValue ?? false
                if isKeyImage || ((roiList?.object(at: i) as? NSArray)?.count ?? 0) != 0 { no_of_images += 1 }
                i += 1
            }
        }

        if UserDefaults.standard.bool(forKey: "autoAdjustPrintingFormat") {
            // The items' tags are the indexes of the tables.
            let offered = (formatPopUp?.menu?.items ?? []).map {
                DICOMPrintFormat(tag: $0.tag, rows: imageDisplayFormatRows[$0.tag], columns: imageDisplayFormatColumns[$0.tag])
            }
            let landscape = ayIntValue(dict, "filmOrientationTag") != 0
            if let format = DICOMPrintFormat.automatic(for: no_of_images, among: offered, landscape: landscape) {
                aySetObject((m_PrinterController?.selectedObjects as NSArray?)?.object(at: 0), String(format.tag), "imageDisplayFormatTag")
            }
        }

        // Counted with the format in force now, which may just have changed.
        let format = DICOMPrintFormat(tag: Int(ayIntValue(dict, "imageDisplayFormatTag")), rows: ayTag(imageDisplayFormatRows, dict, "imageDisplayFormatTag"),
                                      columns: ayTag(imageDisplayFormatColumns, dict, "imageDisplayFormatTag"))
        m_pages?.intValue = format.filmCount(for: no_of_images)
    }

    @IBAction public func setExportMode(_ sender: Any?) {
        if ((sender as? NSControl)?.selectedCell()?.tag ?? 0) == eAllImages { self.checkView(entireSeriesBox, true) }
        else { self.checkView(entireSeriesBox, false) }

        self.setPages(self)
    }

    @objc(_currentViewer)
    func _currentViewer() -> ViewerController? {
        let windows = NSApp.windows

        for window in windows {
            if window.windowController is ViewerController && window.isMainWindow {
                return window.windowController as? ViewerController
            }
        }

        return nil
    }

    // HOROS-532: using DCMTK commands to create print objects and sent to printer to replace legacy 32-bit aycan binaries.
    //
    @objc(_createPrintjobDCMTK)
    func _createPrintjobDCMTK() {
        // show progress sheet
        self._setProgressMessage(nil)
        if let sheet = m_ProgressSheet, let window = self.window {
            // Keep the owner alive through sheet completion. Cleanup remains
            // synchronous in closeSheet because the same sheet is reused
            // immediately after the print preview.
            window.beginSheet(sheet) { [self] _ in withExtendedLifetime(self) {} }
        }

        // dictionary for selected printer
        let dict = (m_PrinterController?.selectedObjects as NSArray?)?.object(at: 0) as AnyObject?

        // show alert, if displayFormat is invalid
        if formatPopUp?.menu?.item(withTag: Int(ayIntValue(dict, "imageDisplayFormatTag"))) == nil {
            NSLog("_createPrintjobDCMTK invalid format")
            self._setProgressMessage(NSLocalizedString("The Format you selected is not valid.", comment: ""))
            self.performSelector(onMainThread: #selector(errorMessage(_:)), with: [NSLocalizedString("Print failed", comment: ""), NSLocalizedString("The Format you selected is not valid.", comment: ""), NSLocalizedString("OK", comment: "")] as NSArray, waitUntilDone: false)
        } else if let incomplete = ayIncompletePrinter(dict) {
            NSLog("_createPrintjobDCMTK incomplete printer settings")
            self._setProgressMessage(incomplete)
            self.performSelector(onMainThread: #selector(errorMessage(_:)), with: [NSLocalizedString("Print failed", comment: ""), incomplete, NSLocalizedString("OK", comment: "")] as NSArray, waitUntilDone: false)
        } else {
            // Create directory for print log, if it doesn't already exist.
            //
            let fileManager = FileManager.default
            var logPath = DICOMPrintJobLog.directoryPath
            if !fileManager.fileExists(atPath: logPath) {
                if (try? fileManager.createDirectory(atPath: logPath, withIntermediateDirectories: true, attributes: nil)) == nil {
                    NSLog("_createPrintjobDCMTK failed to create log directory for print job.")
                    logPath = "log" // default to subdirectory in temp area
                }
            }

            // Create temporary directory for print job files
            //
            let printJobID = NSMutableString(string: NSDate().description)
            printJobID.replaceOccurrences(of: " ", with: "-", options: .caseInsensitive, range: NSMakeRange(0, printJobID.length))
            let printJobDir = (FileManager.default.tmpDirPath() as NSString).appendingPathComponent(String(format: "dicomPrint-%@", printJobID))

            // remove destination directory
            if fileManager.fileExists(atPath: printJobDir) {
                try? fileManager.removeItem(atPath: printJobDir)
            }

            // create destination directory
            //
            if fileManager.fileExists(atPath: printJobDir) || (try? fileManager.createDirectory(atPath: printJobDir, withIntermediateDirectories: true, attributes: nil)) == nil {
                NSLog("_createPrintjobDCMTK create directory error")
                self._setProgressMessage(NSLocalizedString("Can't write to temporary directory.", comment: ""))
                self.performSelector(onMainThread: #selector(errorMessage(_:)), with: [NSLocalizedString("Print failed", comment: ""), NSLocalizedString("Can't write to temporary directory.", comment: ""), NSLocalizedString("OK", comment: "")] as NSArray, waitUntilDone: false)
            } else {
                // HOROS-532: replacing aycan 32-bit print binaries with calls to DCMTK command-line applications.
                //
                // Create a printer configuration file with the neccessary values.
                //
                let loggerConfigPath = String(format: "%@/logger.cfg", printJobDir)
                let printConfigPath = String(format: "%@/print.cfg", printJobDir)
                let printScriptPath = String(format: "%@/print.sh", printJobDir)
                let copies = ayIntValue(dict, "copies")
                let rows = ayTag(imageDisplayFormatRows, dict, "imageDisplayFormatTag")
                let columns = ayTag(imageDisplayFormatColumns, dict, "imageDisplayFormatTag")
                let filmSize = NSMutableString(string: ayTag(filmSizeTag, dict, "filmSizeTag"))
                filmSize.replaceOccurrences(of: " ", with: "", options: .caseInsensitive, range: NSMakeRange(0, filmSize.length))
                filmSize.replaceOccurrences(of: ".", with: "_", options: .caseInsensitive, range: NSMakeRange(0, filmSize.length))
                var aeTitle = UserDefaults.defaultAETitle()
                if aeTitle == nil {
                    aeTitle = "HOROS_DICOM_PRINT"
                }

                let printConfig = NSMutableString(string: DCMTK_PRINTER_CONFIG_TEMPLATE)
                ayReplace(printConfig, "{{PRINTER_AETITLE}}", ayConfigValue(dict?.value(forKey: "aeTitle")) ?? "")
                ayReplace(printConfig, "{{HOST}}", ayConfigValue(dict?.value(forKey: "host")) ?? "")
                ayReplace(printConfig, "{{PORT}}", ayConfigValue(dict?.value(forKey: "port")) ?? "")
                ayReplace(printConfig, "{{HOROS_AETITLE}}", ayConfigValue(aeTitle) ?? "HOROS_DICOM_PRINT")
                ayReplace(printConfig, "{{COLUMNS}}", String(format: "%d", columns))
                ayReplace(printConfig, "{{ROWS}}", String(format: "%d", rows))
                ayReplace(printConfig, "{{FILM_DESTINATION}}", ayTag(filmDestinationTag, dict, "filmDestinationTag").uppercased())
                ayReplace(printConfig, "{{FILM_SIZE}}", filmSize.uppercased)
                ayReplace(printConfig, "{{MEDIUM_TYPE}}", ayTag(mediumTag, dict, "mediumTag").uppercased())
                ayReplace(printConfig, "{{MAGNIFICATION_TYPE}}", ayTag(magnificationTypeTag, dict, "magnificationTypeTag"))

                let loggerConfig = NSMutableString(string: DCMTK_LOGGER_CONFIG_TEMPLATE)
                ayReplace(loggerConfig, "{{LOG_DIRECTORY}}", logPath)

                // Create script for this print job.
                //
                let printScript = NSMutableString()
                // Where dcmpsprt, HorosStoredPrint and dicom.dic are.
                let toolsPath = Bundle.main.resourcePath ?? ""
                // Stop before sending an incomplete job and preserve command failures.
                // The EXIT trap still runs after a failing command: it writes the
                // step that was running and the status to the print log, and on
                // the output the app reads to tell the user which step failed.
                //
                // Whatever the script names (the job, the folders, the files, the
                // printer's settings) is written as a quoted word, ayShellWord, so
                // that bash passes it on as it is. The step goes to the output
                // before anything is written to the print log, and a log that
                // cannot be written stops neither the trap nor the job: the app
                // still learns the step, and the film is still printed.
                printScript.append("set -e\n")
                printScript.append("step=setup\n")
                printScript.appendFormat("job_id=%@\n", ayShellWord(printJobID as String))
                printScript.appendFormat("log_file=%@\n", ayShellWord((logPath as NSString).appendingPathComponent("print.log")))
                printScript.append("trap 'status=$?; echo \"IsiXPrintJob: step=$step status=$status\"; echo \"$(date): End print job $job_id [step=$step status=$status]\" >> \"$log_file\" || true; exit $status' EXIT\n")
                printScript.appendFormat("export DCMDICTPATH=%@\n", ayShellWord((toolsPath as NSString).appendingPathComponent("dicom.dic")))
                printScript.appendFormat("cd %@\n", ayShellWord(printJobDir))
                printScript.appendFormat("mkdir %@\n", ayShellWord((printJobDir as NSString).appendingPathComponent("log"))) // backup dir for log
                printScript.appendFormat("mkdir %@\n", ayShellWord((printJobDir as NSString).appendingPathComponent("database")))
                printScript.append("echo \"$(date): Starting print job $job_id\" >> \"$log_file\" || true\n")

                let ipp = ayTag(imageDisplayFormatNumbers, dict, "imageDisplayFormatTag")

                let options = printOptions(columns: columns, rows: rows)

                // Collect images for printing, in grayscale: the DCMTK tools that
                // print send no color. A printer saved with the color option of
                // former versions keeps the value, which nothing reads.
                //
                // The film has the annotations the viewer shows, unless the user
                // takes them off in the preview.
                let annotated = Int(m_CurrentViewer?.imageView()?.annotationType ?? 0) != annotNone
                let dicomConverter = AYNSImageToDicom()
                dicomConverter.prepareForDCMTK = true
                // The pictures of the preview stay in the job's folder: in memory
                // those of a long series would be gigabytes.
                dicomConverter.captures = try? DICOMPrintCaptures(directory: URL(fileURLWithPath: printJobDir).appendingPathComponent("preview"))
                var images: NSArray? = dicomConverter.captures == nil ? nil : dicomConverter.dicomFileList(forViewer: m_CurrentViewer, destinationPath: printJobDir, options: options, asColorPrint: false, withAnnotations: annotated)

                if let captures = dicomConverter.captures, let files = images as? [String], !files.isEmpty {
                    self.closeSheet(self)
                    let preview = DICOMPrintPreview(captures: captures, annotated: annotated, columns: Int(columns), rows: Int(rows), filmSize: filmSize as String, landscape: ayIntValue(dict, "filmOrientationTag") != 0)
                    guard let edits = preview.run() else {
                        try? fileManager.removeItem(atPath: printJobDir)
                        return
                    }
                    if let sheet = m_ProgressSheet, let window = self.window {
                        window.beginSheet(sheet) { [self] _ in withExtendedLifetime(self) {} }
                    }
                    var written: [String]? = nil
                    do {
                        try HorosObjCException.perform {
                            written = dicomConverter.writeCaptures(edits, sourceFiles: files, destinationPath: printJobDir)
                        }
                    } catch {
                        written = nil
                    }
                    images = written as NSArray?
                    captures.removeFiles()
                }

                // check, if images were collected
                if (images?.count ?? 0) == 0 {
                    try? fileManager.removeItem(atPath: printJobDir)
                    self._setProgressMessage(NSLocalizedString("No printable images were prepared. Check the selection and available disk space.", comment: ""))
                    self.performSelector(onMainThread: #selector(errorMessage(_:)), with: [NSLocalizedString("Print failed", comment: ""), NSLocalizedString("No printable images were prepared. Check the selection and available disk space.", comment: ""), NSLocalizedString("OK", comment: "")] as NSArray, waitUntilDone: false)
                } else {
                    let images = images!
                    // i <= ([images count] - 1) / ipp: unsigned long arithmetic, where a
                    // division by zero gives zero on arm64.
                    let divisor = UInt(bitPattern: Int(ipp))
                    let lastPage = divisor == 0 ? 0 : (UInt(images.count) &- 1) / divisor
                    var i: Int32 = 0
                    printScript.append("step=layout\n")
                    while UInt(bitPattern: Int(i)) <= lastPage {
                        // Format command to create the presentation state for the page ("filmbox").
                        // DCMTK command-line seems to only handle setting up one page printing, so creating one for each "filmbox".
                        //
                        printScript.appendFormat("%@ -c %@ -lc %@ --printer PRINTSCP --layout %d %d --filmsize %@ --magnification %@ ",
                                                 ayShellWord((toolsPath as NSString).appendingPathComponent("dcmpsprt")),
                                                 ayShellWord(printConfigPath),
                                                 ayShellWord(loggerConfigPath),
                                                 columns,
                                                 rows,
                                                 ayShellWord(filmSize.uppercased),
                                                 ayShellWord(ayTag(magnificationTypeTag, dict, "magnificationTypeTag")))
                        // Configuration Information goes into the film box only when the
                        // printer has one: a printer may refuse a value it does not know.
                        if let configurationInformation = ayText(dict?.value(forKey: "configurationInformation")) {
                            printScript.appendFormat("--configinfo %@ ", ayShellWord(configurationInformation))
                        }
                        printScript.appendFormat("--border %@ --empty-image %@ ",
                                                 ayShellWord(ayTag(borderDensityTag, dict, "borderDensityTag")),
                                                 ayShellWord(ayTag(emptyImageDensityTag, dict, "emptyImageDensityTag")))
                        if ayIntValue(dict, "trimTag") == 0 {
                            printScript.append("--no-trim ")
                        } else {
                            printScript.append("--trim ")
                        }
                        if ayIntValue(dict, "filmOrientationTag") == 0 {
                            printScript.append("--portrait ")
                        } else {
                            printScript.append("--landscape ")
                        }
                        printScript.append("\\\n")

                        // Add DICOM file to command ("imagebox")
                        //
                        let upper = min(UInt(bitPattern: Int(i &* ipp &+ ipp)), UInt(images.count))
                        var j = i &* ipp
                        while UInt(bitPattern: Int(j)) < upper {
                            if let image = images.object(at: Int(j)) as? String, !image.isEmpty {
                                printScript.appendFormat(" %@\\\n", ayShellWord(image))
                            }
                            j += 1
                        }
                        printScript.append("\n")
                        i += 1
                    }

                    // Format command to send the presentation states to the printer.
                    //
                    printScript.append("step=send\n")
                    // The Stored Prints dcmpsprt left: the folder quoted, the pattern not.
                    printScript.appendFormat("%@ -c %@ -lc %@ --printer PRINTSCP --copies %d --priority %@ --destination %@ --medium-type %@ %@SP_*\n",
                                             ayShellWord((toolsPath as NSString).appendingPathComponent("HorosStoredPrint")),
                                             ayShellWord(printConfigPath),
                                             ayShellWord(loggerConfigPath),
                                             copies,
                                             ayShellWord(ayTag(priorityTag, dict, "priorityTag")),
                                             ayShellWord(ayTag(filmDestinationTag, dict, "filmDestinationTag").uppercased()),
                                             ayShellWord(ayTag(mediumTag, dict, "mediumTag").uppercased()),
                                             ayShellWord(printJobDir + "/database/"))

                    // UTF-8, the encoding of the names in the file system: bash and
                    // the DCMTK tools read the paths in these files as bytes. No text
                    // in them needs another code page for the printer: the film
                    // session and the film box take the words of the tables above,
                    // and DCMTK passes Configuration Information on byte for byte.
                    if (try? loggerConfig.write(toFile: loggerConfigPath, atomically: true, encoding: String.Encoding.utf8.rawValue)) == nil ||
                        (try? printConfig.write(toFile: printConfigPath, atomically: true, encoding: String.Encoding.utf8.rawValue)) == nil ||
                        (try? printScript.write(toFile: printScriptPath, atomically: true, encoding: String.Encoding.utf8.rawValue)) == nil {
                        NSLog("_createPrintjobDCMTK unable to create files in temp dir")
                        self._setProgressMessage(NSLocalizedString("Can't write to temporary directory.", comment: ""))
                        self.performSelector(onMainThread: #selector(errorMessage(_:)), with: [NSLocalizedString("Print failed", comment: ""), NSLocalizedString("Can't write to temporary directory.", comment: ""), NSLocalizedString("OK", comment: "")] as NSArray, waitUntilDone: false)
                        try? FileManager.default.removeItem(atPath: printJobDir)
                    } else {
                        // Send printjob to printer
                        //
                        let t = Thread(target: self, selector: #selector(_sendPrintjobDCMTK(_:)), object: printJobDir)
                        t.name = NSLocalizedString("DICOM Printing...", comment: "")
                        ThreadsManager.default().addThreadAndStart(t)
                    }
                }
            }
        }

        self.closeSheet(self)
    }

    /// Runs on the thread -_createPrintjobDCMTK starts; it reports on the main thread.
    @objc(_sendPrintjobDCMTK:)
    nonisolated func _sendPrintjobDCMTK(_ printJobDir: String!) {
        autoreleasepool {
            printing.lock()

            var theTask: Process? = nil
            var failure: DICOMPrintJobFailure? = nil
            var status = ""
            var output = ""

            do {
                try HorosObjCException.perform {
                    let task = Process()
                    theTask = task

                    let printScriptPath = ((printJobDir ?? "") as NSString).appendingPathComponent("print.sh")
                    task.arguments = [printScriptPath]
                    task.executableURL = URL(fileURLWithPath: "/bin/bash")
                    // One pipe for both streams keeps the lines in the order they
                    // were written. It is read to its end before the exit status is
                    // taken, so the script never blocks on a full pipe.
                    let pipe = Pipe()
                    task.standardOutput = pipe
                    task.standardError = pipe
                    task.standardInput = FileHandle.nullDevice
                    do {
                        try task.run()
                    } catch {
                        failure = .launch
                        status = "could not start: \(error.localizedDescription)"
                        return
                    }
                    output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                    while task.isRunning { Thread.sleep(forTimeInterval: 0.01) }

                    let exitStatus = task.terminationStatus
                    status = task.terminationReason == .uncaughtSignal ? "ended by signal \(exitStatus)" : "ended with exit status \(exitStatus)"

                    if exitStatus != 0 || task.terminationReason == .uncaughtSignal {
                        failure = DICOMPrintJobFailure.classify(output: output, status: exitStatus)
                    }
                }
            } catch {
                if let e = (error as NSError).userInfo[HorosObjCExceptionKey] as? NSException {
                    LogText.log(e, stack: true, in: "-[AYDicomPrintWindowController _sendPrintjobDCMTK:]")
                    if failure == nil {
                        failure = .launch
                        status = "could not start: \(e.reason ?? e.name.rawValue)"
                    }
                }
            }

            // The script's output and status go to the print log; a failed job
            // also keeps its print.cfg and that entry next to it, and the user
            // is told which step failed and where to look.
            var isDirectory: ObjCBool = false
            let logDirectory = FileManager.default.fileExists(atPath: DICOMPrintJobLog.directoryPath, isDirectory: &isDirectory) && isDirectory.boolValue ? DICOMPrintJobLog.directoryPath : nil
            let jobName = ((printJobDir ?? "") as NSString).lastPathComponent
            let jobID = jobName.hasPrefix("dicomPrint-") ? String(jobName.dropFirst("dicomPrint-".count)) : jobName
            let entry = DICOMPrintJobLog.entry(jobID: jobID, status: status, output: output)
            if let logDirectory {
                DICOMPrintJobLog.append(entry, toLogIn: logDirectory)
            }
            if let failure {
                var keptFolder: String? = nil
                if let logDirectory, let printJobDir {
                    keptFolder = DICOMPrintJobLog.keep(jobDirectory: printJobDir, entry: entry, in: logDirectory)
                }
                let message = DICOMPrintJobLog.alertMessage(failure, logDirectory: logDirectory, keptFolder: keptFolder)
                self.performSelector(onMainThread: #selector(self.errorMessage(_:)), with: [NSLocalizedString("Print failed", comment: ""), message, NSLocalizedString("OK", comment: "")] as NSArray, waitUntilDone: false)
            }

            // @finally
            // remove temporary files
            if let printJobDir = printJobDir {
                try? FileManager.default.removeItem(atPath: printJobDir)
            }
            theTask = nil
            _ = theTask

            printing.unlock()
        }
    }

    @objc(errorMessage:)
    func errorMessage(_ msg: NSArray!) {
        _ = HorosAlertPanel.runCritical(title: msg.object(at: 0) as? String, message: String(format: "%@", ayArg(msg.object(at: 1))), defaultButton: msg.object(at: 2) as? String, alternateButton: nil, otherButton: nil)
    }

    @objc(_setProgressMessage:)
    func _setProgressMessage(_ message: String!) {
        m_ProgressMessage?.stringValue = ""
        m_ProgressMessage?.needsDisplay = true

        if message == nil {
            m_ProgressTabView?.selectFirstTabViewItem(self)
            m_ProgressMessage?.stringValue = NSLocalizedString("Printing images...", comment: "")
        } else {
            m_ProgressTabView?.selectLastTabViewItem(self)
            m_ProgressMessage?.stringValue = message
        }

        m_ProgressMessage?.needsDisplay = true
    }

    @objc(setVerifyButton:)
    func setVerifyButton(_ enabled: NSNumber!) {
        m_VerifyConnectionButton?.isEnabled = enabled?.boolValue ?? false
    }

    @objc(setPrinterStateOn:)
    func setPrinterStateOn(_ printer: NSMutableDictionary!) {
        printer?.setValue(m_PrinterOnImage, forKey: "state")
    }

    @objc(setPrinterStateOff:)
    func setPrinterStateOff(_ printer: NSMutableDictionary!) {
        printer?.setValue(m_PrinterOffImage, forKey: "state")
    }

    /// Runs on a thread of its own; it reports on the main thread.
    @objc(_verifyConnections:)
    nonisolated func _verifyConnections(_ printers: NSArray!) {
        autoreleasepool {
            // The former method retained self until it returned; the thread
            // that runs it retains its target as long.
            withExtendedLifetime(self) {
                do {
                    try HorosObjCException.perform {
                        self.performSelector(onMainThread: #selector(self.setVerifyButton(_:)), with: NSNumber(value: false), waitUntilDone: true)

                        for printer in printers ?? NSArray() {
                            if self._verifyConnection(printer as? NSDictionary) {
                                self.performSelector(onMainThread: #selector(self.setPrinterStateOn(_:)), with: printer, waitUntilDone: false)
                            } else {
                                self.performSelector(onMainThread: #selector(self.setPrinterStateOff(_:)), with: printer, waitUntilDone: false)
                            }
                        }
                    }
                } catch {
                    if let e = (error as NSError).userInfo[HorosObjCExceptionKey] as? NSException {
                        LogText.log(e, stack: false, in: "-[AYDicomPrintWindowController _verifyConnections:]")
                    }
                }
                self.performSelector(onMainThread: #selector(self.setVerifyButton(_:)), with: NSNumber(value: true), waitUntilDone: true)

                Thread.sleep(forTimeInterval: 5)
            }
        }
    }

    @objc(_verifyConnection:)
    nonisolated func _verifyConnection(_ dict: NSDictionary!) -> Bool {
        return QueryController.echo(dict?.value(forKey: "host") as? String, port: ayIntValue(dict, "port"), aet: dict?.value(forKey: "aeTitle") as? String)
    }

    @objc(drawerDidOpen:)
    func drawerDidOpen(_ notification: Notification!) {
        m_ToggleDrawerButton?.title = NSLocalizedString("Hide Printers...", comment: "")
    }

    @objc(drawerDidClose:)
    func drawerDidClose(_ notification: Notification!) {
        m_ToggleDrawerButton?.title = NSLocalizedString("Show Printers...", comment: "")
    }
}
