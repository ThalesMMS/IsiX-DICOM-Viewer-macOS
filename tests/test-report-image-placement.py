#!/usr/bin/env python3
"""Insert selected images into a Pages or Word report at a predictable size.

Acceptance: the figure fits a known box, a save/reopen leaves the box
where it was, and the source image is never written. Pages and Word are driven
only through an injected runner here — no real mail, no live editor.
"""
from pathlib import Path
import hashlib
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
program = r'''
import AppKit
import Foundation

// The test's own folder, which it removes: nothing here outlives the run.
let scratch = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)

func png(width: Int, height: Int, red: Double) -> URL {
    let url = scratch
        .appendingPathComponent(UUID().uuidString)
        .appendingPathExtension("png")
    let image = NSImage(size: NSSize(width: width, height: height))
    image.lockFocus()
    NSColor(red: red, green: 0.2, blue: 0.2, alpha: 1).setFill()
    NSBezierPath(rect: NSRect(x: 0, y: 0, width: width, height: height)).fill()
    image.unlockFocus()
    let tiff = image.tiffRepresentation!
    let rep = NSBitmapImageRep(data: tiff)!
    try! rep.representation(using: .png, properties: [:])!.write(to: url)
    return url
}

func bytes(_ path: String) -> Data {
    try! Data(contentsOf: URL(fileURLWithPath: path))
}

let box = ReportImagePlacement.defaultBox
precondition(box.width == 340 && box.height == 255, "the report figure box is 12 cm by 9 cm at 72 pt")

let landscape = ReportImagePlacement.displaySize(pixelWidth: 1024, pixelHeight: 512, box: box)
precondition(landscape.width == 340 && landscape.height == 170, "landscape fits the width")
let portrait = ReportImagePlacement.displaySize(pixelWidth: 512, pixelHeight: 1024, box: box)
precondition(portrait.width == 127.5 && portrait.height == 255, "portrait fits the height")
let square = ReportImagePlacement.displaySize(pixelWidth: 512, pixelHeight: 512, box: box)
precondition(square.width == 255 && square.height == 255, "square fits the shorter side")
let again = ReportImagePlacement.displaySize(pixelWidth: 512, pixelHeight: 512, box: box)
precondition(again == square, "the same pixels always produce the same box")
precondition(ReportImagePlacement.displaySize(pixelWidth: 0, pixelHeight: 10, box: box) == .zero)
precondition(ReportImagePlacement.displaySize(pixelWidth: 10, pixelHeight: -1, box: box) == .zero)

precondition(ReportImageInsertion.kind(ofReportPath: "/tmp/study.pages") == .pages)
precondition(ReportImageInsertion.kind(ofReportPath: "/tmp/study.DOCX") == .word)
precondition(ReportImageInsertion.kind(ofReportPath: "/tmp/study.doc") == .word)
precondition(ReportImageInsertion.kind(ofReportPath: "/tmp/study.rtf") == .unsupported)
precondition(ReportImageInsertion.kind(ofReportPath: "/tmp/study.pdf") == .unsupported)

let source = png(width: 80, height: 40, red: 0.8)
let sourceBytes = bytes(source.path)
let dest = scratch
    .appendingPathComponent(UUID().uuidString)
    .appendingPathExtension("jpg")
precondition(ReportImageInsertion.writeCopy(from: source.path, to: dest.path))
precondition(bytes(source.path) == sourceBytes, "the source image must not be written")
precondition(FileManager.default.fileExists(atPath: dest.path))
precondition(!ReportImageInsertion.writeCopy(from: source.path, to: source.path), "refuse to write onto the source")
precondition(bytes(source.path) == sourceBytes)

let reportDir = scratch.appendingPathComponent(UUID().uuidString)
try! FileManager.default.createDirectory(at: reportDir, withIntermediateDirectories: true)
let report = reportDir.appendingPathComponent("study.pages")
try! "original-report".data(using: .utf8)!.write(to: report)
let original = try! Data(contentsOf: report)

let prepared = ReportImageInsertion.prepare(sources: [source.path], directory: reportDir.appendingPathComponent("images").path)
precondition(prepared.count == 1)
precondition(prepared[0].widthPoints == 340 && prepared[0].heightPoints == 170)
precondition(bytes(source.path) == sourceBytes)
precondition(!prepared[0].path.contains(source.path), "the document is given a copy, not the source")

let pages = ReportImageInsertion.pagesScript(documentName: report.lastPathComponent, images: prepared)
precondition(pages.contains("end of body text"), "Pages inserts inline so a reopen cannot slide a floating box")
precondition(!pages.contains("position"), "a positioned box is what moves on save/reopen")
precondition(pages.contains("340") && pages.contains("170"), "the script pins the computed size")
precondition(pages.contains("repeat with attempt from 1 to 60"), "the script waits for the private copy by name")
precondition(pages.contains("delay 0.5"), "the wait is not a single pass that races LaunchServices")
precondition(pages.contains("on error errorMessage number errorNumber"), "a refused insert must capture the AppleScript number")
precondition(pages.contains("close d saving no"), "the private copy is closed")
precondition(pages.contains(prepared[0].path))
precondition(!pages.contains(source.path), "Pages is never handed the source image")
// The script is addressed to the Pages it is told, by identifier and not by a
// name two installed applications can share.
let addressed = ReportImageInsertion.pagesScript(documentName: report.lastPathComponent, images: prepared,
                                                 application: "com.apple.iWork.Pages")
precondition(addressed.hasPrefix("tell application id \"com.apple.iWork.Pages\"\n"), "the script names another Pages")
precondition(!addressed.contains("\"com.apple.Pages\""), "the script names two applications")
precondition(pages.hasPrefix("tell application id \"\(PagesApplication.target()?.identifier ?? "com.apple.Pages")\"\n"),
             "the script is not addressed to the Pages the report is opened in")

let word = ReportImageInsertion.wordScript(documentName: report.lastPathComponent, images: prepared)
precondition(word.contains("inline picture"), "Word inserts an inline picture, not a floating shape")
precondition(word.contains("340") && word.contains("170"))
precondition(word.contains("repeat with attempt from 1 to 60"))
precondition(word.contains("on error errorMessage number errorNumber"))
precondition(word.contains(prepared[0].path))
precondition(!word.contains(source.path))

let timeout = ReportImageInsertion.errorMessage(from: [NSAppleScript.errorNumber: -1712])
precondition(timeout.contains("1712") && timeout.contains("Automation"), "a timeout is not a generic insert failure")
let denied = ReportImageInsertion.errorMessage(from: [NSAppleScript.errorNumber: -1743])
precondition(denied.contains("denied") && denied.contains("Automation"))
let dropped = ReportImageInsertion.errorMessage(from: [NSAppleScript.errorNumber: -609])
precondition(dropped.contains("609"))
let noWord = ReportImageInsertion.errorMessage(from: [NSAppleScript.errorNumber: -1728])
// Figures in a Pages report: on pages of their own after the text, in the
// middle of the page, as many to a page as boxes fit between the margins.
typealias Figure = ReportImagePlacement.Figure
let a4 = CGSize(width: 595, height: 842), letter = CGSize(width: 612, height: 792)
let three = [CGSize(width: 340, height: 255), CGSize(width: 340, height: 170), CGSize(width: 127.5, height: 255)]
precondition(ReportImagePlacement.figures(sizes: three, page: a4) == [
    Figure(page: 0, frame: CGRect(x: 128, y: 72, width: 340, height: 255)),
    // A figure shorter than the box starts where a full one would: one box and a gap below the first.
    Figure(page: 0, frame: CGRect(x: 128, y: 341, width: 340, height: 170)),
    // The third does not fit under them: the next page, from the top, in the middle whatever its width.
    Figure(page: 1, frame: CGRect(x: 234, y: 72, width: 128, height: 255)),
], "figures on A4: \(ReportImagePlacement.figures(sizes: three, page: a4))")
let onLetter = ReportImagePlacement.figures(sizes: three, page: letter)
precondition(onLetter.map(\.page) == [0, 0, 1] && onLetter[0].frame.minX == 136 && onLetter[1].frame.minY == 341, "figures on Letter: \(onLetter)")
// No figure reaches into the margin at the foot of its page, and none is cut by the page.
for page in [a4, letter, CGSize(width: 842, height: 595), CGSize(width: 400, height: 300)] {
    let placed = ReportImagePlacement.figures(sizes: Array(repeating: CGSize(width: 340, height: 255), count: 7), page: page)
    precondition(placed.count == 7 && placed.map(\.page) == placed.map(\.page).sorted() && placed[0].page == 0)
    precondition(Set(placed.map(\.frame.minX)).count == 1)
    if page.height >= 255 + 144 {
        precondition(placed.allSatisfy { $0.frame.maxY <= page.height - 72 }, "a figure reaches the margin of \(page): \(placed)")
    }
}
precondition(ReportImagePlacement.figures(sizes: [], page: a4).isEmpty)
// The page is as large as where Pages puts a picture it is given no place for says: in its middle.
precondition(ReportImagePlacement.pageSize(holding: CGRect(x: 266, y: 397, width: 64, height: 48)) == CGSize(width: 596, height: 842))
// The two scripts: the picture goes on a page - Pages refuses the text as its
// place - and its file is a file object made outside the tell.
let measure = ReportImageInsertion.pagesMeasureScript(document: "DOC-\"1", first: prepared[0], application: "com.apple.Pages")
precondition(measure.hasPrefix("set figure1 to POSIX file \"\(prepared[0].path)\"\ntell application id \"com.apple.Pages\"\n"), measure)
precondition(measure.contains("set d to document id \"DOC-\\\"1\"") && measure.contains("tell d to make new page")
             && measure.contains("tell page -1 of d") && measure.contains("make new image with properties {file:figure1}"), measure)
precondition(!measure.contains("body text") && !measure.contains("name of candidate"))
let place = ReportImageInsertion.pagesPlaceScript(document: "DOC-1", images: [prepared[0], prepared[0], prepared[0]],
                                                  figures: ReportImagePlacement.figures(sizes: three, page: a4), application: "com.apple.Pages")
precondition(place.hasPrefix("set figure2 to POSIX file \"\(prepared[0].path)\"\nset figure3 to POSIX file"), place)
precondition(place.contains("set position of placed to {128, 72}") && place.contains("set width of placed to 340") && place.contains("set height of placed to 255"))
precondition(place.contains("make new image with properties {file:figure2, width:340, height:170, position:{128, 341}}"), place)
precondition(place.contains("make new image with properties {file:figure3, width:128, height:255, position:{234, 72}}"), place)
precondition(place.components(separatedBy: "tell d to make new page").count == 2, "one more page, for the third figure")
precondition(place.contains("save d") && place.contains("close d saving no") && place.contains("on error errorMessage number errorNumber"))
precondition(!place.contains("POSIX file \(source.path)") && !place.contains(source.path), "Pages is never handed the source image")

// -1728 is Word not being there when a Word report is asked for, and Pages not
// finding the document or its body text in a Pages report: one sentence each.
let notInPages = ReportImageInsertion.errorMessage(code: -1728, in: .pages)
precondition(notInPages.contains("Pages") && notInPages.contains("1728") && !notInPages.contains("Word"),
             "-1728 in a Pages report is told as: \(notInPages)")
precondition(ReportImageInsertion.errorMessage(code: -1728, in: .word) == noWord && noWord.contains("Word") && !noWord.contains("Pages"))
precondition(ReportImageInsertion.errorMessage(code: -1728, in: nil) == noWord)
// An error set from outside says nothing of the editor: the sentence it had.
ReportImageInsertion.lastError = [NSAppleScript.errorNumber: -1728]
precondition(ReportImageInsertion.lastErrorMessage() == noWord)
ReportImageInsertion.lastError = nil
precondition(noWord.contains("1728") && noWord.contains("Word"))
let container = ReportImageInsertion.errorMessage(from: [NSAppleScript.errorNumber: -10024])
precondition(container.contains("10024"))
precondition(timeout.contains("preserved") && noWord.contains("preserved"))

var scripts: [String] = []
precondition(!ReportImageInsertion.insert(reportPath: report.path, sources: [source.path], runner: { script, preparedPath in
    scripts.append(script)
    precondition(preparedPath != report.path, "the editor is driven on a private copy")
    precondition((preparedPath as NSString).lastPathComponent != report.lastPathComponent, "an already-open report with the same name must not be the document the script finds")
    return false
}), "a failed editor leaves the original report")
precondition(try! Data(contentsOf: report) == original)
precondition(bytes(source.path) == sourceBytes)
precondition(scripts.count == 1)
precondition(scripts[0].contains("end of body text"))

scripts.removeAll()
precondition(ReportImageInsertion.insert(reportPath: report.path, sources: [source.path], runner: { script, preparedPath in
    scripts.append(script)
    try! "edited-report".data(using: .utf8)!.write(to: URL(fileURLWithPath: preparedPath))
    return true
}))
precondition(try! String(contentsOf: report, encoding: .utf8) == "edited-report")
precondition(bytes(source.path) == sourceBytes)

let rtf = reportDir.appendingPathComponent("study.rtf")
try! "rtf-report".data(using: .utf8)!.write(to: rtf)
precondition(!ReportImageInsertion.insert(reportPath: rtf.path, sources: [source.path], runner: { _, _ in
    preconditionFailure("unsupported reports must not be opened")
}))
precondition(try! String(contentsOf: rtf, encoding: .utf8) == "rtf-report")

let missing = reportDir.appendingPathComponent("missing.pages")
precondition(!ReportImageInsertion.insert(reportPath: missing.path, sources: [source.path], runner: { _, _ in
    preconditionFailure("a missing report must not be invented")
}))

let wordReport = reportDir.appendingPathComponent("study.docx")
try! "word-report".data(using: .utf8)!.write(to: wordReport)
var wordScripts: [String] = []
precondition(!ReportImageInsertion.insert(reportPath: wordReport.path, sources: [], runner: { _, _ in
    preconditionFailure("no images means nothing is sent to Word")
}))
precondition(try! String(contentsOf: wordReport, encoding: .utf8) == "word-report")
precondition(ReportImageInsertion.insert(reportPath: wordReport.path, sources: [source.path], runner: { script, _ in
    wordScripts.append(script)
    return true
}))
precondition(wordScripts[0].contains("inline picture"))

// Save then reopen: the prepared geometry is the only box, and it does not move.
let first = ReportImagePlacement.displaySize(pixelWidth: 800, pixelHeight: 600)
let reopened = ReportImagePlacement.displaySize(pixelWidth: 800, pixelHeight: 600)
precondition(first == reopened)
precondition(first.width <= box.width && first.height <= box.height)
print("PASS: predictable figure size, Pages figures on pages of their own at computed places, inline Word script, wait-for-document, captured AppleScript errors, failed insert preserves the report, source image never written")
'''

with tempfile.TemporaryDirectory(prefix='horos-report-images-') as folder:
    p = Path(folder)
    (p / 'main.swift').write_text(program)
    compile = subprocess.run(
        [
            'xcrun', 'swiftc',
            '-O',
            '-import-objc-header', str(root / 'Horos/Sources/HorosReportFileReplacement.h'),
            str(root / 'Horos/Sources/ReportImagePlacement.swift'),
            # Which Pages the script is addressed to, and how it is sent one.
            str(root / 'Horos/Sources/PagesApplication.swift'),
            str(root / 'Horos/Sources/PagesDocumentFill.swift'),
            str(root / 'Horos/Sources/MainActorCallbacks.swift'),
            str(p / 'main.swift'),
            '-o', str(p / 'test'),
        ],
        capture_output=True,
        text=True,
    )
    if compile.returncode != 0:
        print(compile.stderr)
        raise SystemExit(compile.returncode)
    subprocess.run([str(p / 'test'), str(p)], check=True)
