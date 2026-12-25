#!/usr/bin/env python3
"""RTF and RTFD reports become readable PDFs, and a failure is one.

`+[DicomStudy(Report) transformReportAtPath:toPdfAtPath:]` converted RTF reports
with /System/Library/Printers/Libraries/convert, gone since OS X 10.8, or else
cupsfilter, which has no filter from text/rtf to application/pdf on macOS 27: it
exited 1 over the empty PDF the app had just created, and that empty PDF was what
every caller used - the PDF export, the DICOM PDF, the web portal, a medium.

`HorosRichTextReportPDF` draws the report instead. Compiled here and run over
files this test writes:

* an RTF of several pages: the PDF is readable, its pages carry the report's text
  in order, and its page size is the document's;
* an RTFD with an image: one page, the text, and an image drawn on it;
* an empty report: one empty page, still a readable PDF;
* a file that is not RTF: an error, no PDF and no leftovers beside it;
* a destination that already holds a PDF: replaced by this report's;
* TXT reports with accents in Windows-1252, Latin-1, UTF-8 and UTF-16: the text
  in the PDF; bytes that are no text are refused, and the PDF of before stays;
* an RTF as Word writes it, with a header, a footer with page numbers, a PNG and
  a JPEG: all of them on the pages, in their places and at their sizes; one with
  a part that is not drawn is refused, and the error says which part;
* reports without a colour, in black, in red, in the system's text colour as an
  RTF names it, and typed in a plain text view: the same pixels on the page in
  the light and the dark appearance, on the main thread and on another one. The
  ink is counted, for text that is white on the page can still be extracted.

The source is checked too: the two external tools are gone, the RTF branch raises
what the converter says, a PDF that is missing or empty is a failure for every
caller, and each caller says so instead of going on with it.
"""
from pathlib import Path
import subprocess
import tempfile
import re
from isix_modules import module_flags
from sources import source_text

root = Path(__file__).resolve().parents[1]
failures = []

# The DicomStudy (Report) category is Swift. Its comments tell the
# history of the two tools, so the code is read without them.
report = re.sub(r'//[^\n]*', '', source_text('DicomStudy+Report'))
transform = report[report.index('@objc(transformReportAtPath:toPdfAtPath:)'):]
transform = transform[:transform.index('@objc(saveReportAsPdfAtPath:)')]
for gone in ('"/System/Library/Printers/Libraries/convert"', '"/usr/sbin/cupsfilter"'):
    if gone in report:
        failures.append(f'a report is still converted with {gone}')
if 'RichTextReportPDF.convert(reportPath: reportPath' not in transform:
    failures.append('the RTF branch does not draw the report')
if 'isUsablePDF(at: outPdfPath' not in transform or transform.index('isUsablePDF(at: outPdfPath') < transform.index('RichTextReportPDF'):
    failures.append('a missing or empty PDF is not a failure after the conversion')
if 'NSRunAlertPanel' in report or 'HorosAlertPanel' in report or 'NSAlert' in report:
    failures.append('a conversion failure still opens a modal panel from inside the conversion')

# The report actions of BrowserController are StudyReports'; the panel is
# HorosAlertPanel there (reportError), as NSRunAlertPanel was in Objective-C.
browser = source_text('StudyReports')
alert = browser[browser.index('    private func reportError('):]
alert = alert[:alert.index('\n    }\n')]
if 'HorosAlertPanel.run(' not in alert:
    failures.append('the report errors are not shown in a panel')
export = browser[browser.index('    func exportReportAsPDF(sender: Any?)'):]
export = export[:export.index('    func deleteReport(sender: Any?)')]
if 'reportError(' not in export:
    failures.append('Convert Report to PDF does not tell the user when nothing was written')
batch = browser[browser.index('    func convertToDICOMPDF(sender: Any?)'):]
batch = batch[:batch.index('    func exportReportAsPDF(sender: Any?)')]
if 'failures.append(' not in batch or 'reportError(failures' not in batch:
    failures.append('the DICOM PDF batch does not tell the user which reports failed')
# The validated report's DICOM PDF is the Report category's; the assertion reads its Swift spelling.
validated = report[report.index('func archiveValidatedReportAsDICOMPDF()'):]
validated = validated[:validated.index('@objc func saveReportAsDicomInTmp()')]
if 'userNotifications.post(title: NSLocalizedString("Report Error", comment: "")' not in validated:
    failures.append('a validated study whose DICOM PDF failed says nothing')
burner = source_text('BurnerWindowController')
if 'Report not converted to PDF for the medium' not in burner:
    failures.append('the medium does not fall back to the report as it is')

driver = r'''
import AppKit
import PDFKit

var failed = false
func expect(_ condition: Bool, _ message: String) {
    if !condition { print("FAIL: \(message)"); failed = true }
}
let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
func words(_ text: String) -> [String] {
    text.components(separatedBy: CharacterSet.whitespacesAndNewlines).filter { !$0.isEmpty && $0 != "\u{fffc}" }
}
// The text through PDFKit's parser, the way anything reading the report back would.
func pdfText(_ url: URL) -> String {
    guard let document = PDFDocument(url: url) else { return "" }
    return (0..<document.pageCount).compactMap { document.page(at: $0)?.string }.joined(separator: "\n")
}

// A report of several pages, with accents and a paper size of its own.
let paragraph = NSMutableParagraphStyle()
paragraph.paragraphSpacing = 6
let body = NSMutableAttributedString()
body.append(NSAttributedString(string: "Relatório sintético — paciente ÜNÏCODE\n",
                               attributes: [.font: NSFont.boldSystemFont(ofSize: 18), .paragraphStyle: paragraph]))
for line in 1...90 {
    body.append(NSAttributedString(string: "Linha \(line) do relatório com achados e medidas.\n",
                                   attributes: [.font: NSFont.systemFont(ofSize: 12), .paragraphStyle: paragraph]))
}
let paper = NSSize(width: 595, height: 842)
let documentAttributes: [NSAttributedString.DocumentAttributeKey: Any] = [
    .documentType: NSAttributedString.DocumentType.rtf, .paperSize: NSValue(size: paper),
    .leftMargin: 72, .rightMargin: 72, .topMargin: 72, .bottomMargin: 72]
let rtf = directory.appendingPathComponent("report.rtf")
try body.data(from: NSRange(location: 0, length: body.length), documentAttributes: documentAttributes).write(to: rtf)
let pdf = directory.appendingPathComponent("report.pdf")
do {
    try RichTextReportPDF.convert(reportPath: rtf.path, toPDFAtPath: pdf.path)
} catch {
    expect(false, "the RTF report was refused: \(error.localizedDescription)")
}
if let document = CGPDFDocument(pdf as CFURL) {
    expect(document.numberOfPages > 1, "a 91-line report takes more than a page: \(document.numberOfPages)")
    let box = document.page(at: 1)!.getBoxRect(.mediaBox)
    expect(abs(box.width - paper.width) < 1 && abs(box.height - paper.height) < 1, "the page is the document's paper: \(box)")
    let read = words(pdfText(pdf))
    let written = words(body.string)
    expect(read == written, "the PDF reads back the report's text (\(read.count) of \(written.count) words, first difference "
           + "\(zip(read, written).first(where: { $0 != $1 }).map { "\($0) / \($1)" } ?? "none"))")
} else {
    expect(false, "the PDF is not readable")
}

// An RTFD with an image.
let image = NSImage(size: NSSize(width: 120, height: 60))
image.lockFocus()
NSColor.systemBlue.setFill()
NSRect(x: 0, y: 0, width: 120, height: 60).fill()
image.unlockFocus()
let attachment = NSTextAttachment()
attachment.image = image
let rich = NSMutableAttributedString(string: "Imagem do relatório:\n", attributes: [.font: NSFont.systemFont(ofSize: 12)])
rich.append(NSAttributedString(attachment: attachment))
rich.append(NSAttributedString(string: "\nFim do relatório.\n", attributes: [.font: NSFont.systemFont(ofSize: 12)]))
let rtfd = directory.appendingPathComponent("report.rtfd")
let wrapper = rich.rtfdFileWrapper(from: NSRange(location: 0, length: rich.length),
                                   documentAttributes: [.documentType: NSAttributedString.DocumentType.rtfd])!
try wrapper.write(to: rtfd, options: .atomic, originalContentsURL: nil)
let richPDF = directory.appendingPathComponent("rich.pdf")
do {
    try RichTextReportPDF.convert(reportPath: rtfd.path, toPDFAtPath: richPDF.path)
} catch {
    expect(false, "the RTFD report was refused: \(error.localizedDescription)")
}
if let document = CGPDFDocument(richPDF as CFURL), let page = document.page(at: 1) {
    expect(document.numberOfPages == 1, "the RTFD is one page: \(document.numberOfPages)")
    expect(words(pdfText(richPDF)) == words(rich.string), "the RTFD text is in the PDF: \(pdfText(richPDF))")
    var resources: CGPDFDictionaryRef?
    var xobjects: CGPDFDictionaryRef?
    let hasImage = CGPDFDictionaryGetDictionary(page.dictionary!, "Resources", &resources)
        && CGPDFDictionaryGetDictionary(resources!, "XObject", &xobjects)
        && CGPDFDictionaryGetCount(xobjects!) > 0
    expect(hasImage, "the attached image is drawn on the page")
} else {
    expect(false, "the RTFD PDF is not readable")
}

// An empty report is still a PDF.
let empty = directory.appendingPathComponent("empty.rtf")
try NSAttributedString(string: "").data(from: NSRange(location: 0, length: 0),
                                        documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]).write(to: empty)
let emptyPDF = directory.appendingPathComponent("empty.pdf")
do {
    try RichTextReportPDF.convert(reportPath: empty.path, toPDFAtPath: emptyPDF.path)
    expect(CGPDFDocument(emptyPDF as CFURL)?.numberOfPages == 1, "an empty report is one empty page")
} catch {
    expect(false, "an empty report was refused: \(error.localizedDescription)")
}

// Not a report at all: an error, nothing written, nothing left behind.
let broken = directory.appendingPathComponent("broken.rtf")
try Data([0x00, 0x01, 0x02, 0xff, 0xfe]).write(to: broken)
let brokenPDF = directory.appendingPathComponent("broken.pdf")
do {
    try RichTextReportPDF.convert(reportPath: broken.path, toPDFAtPath: brokenPDF.path)
    expect(false, "a file that is not RTF was converted")
} catch {
    expect(!error.localizedDescription.isEmpty, "the refusal says why")
}
expect(!FileManager.default.fileExists(atPath: brokenPDF.path), "a refused conversion writes no PDF")
let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: directory.path))?.filter { $0.hasPrefix(".horos-report-") } ?? []
expect(leftovers.isEmpty, "no half-written PDF is left: \(leftovers)")

// A destination that already holds a PDF is replaced.
let existing = directory.appendingPathComponent("existing.pdf")
try Data("not a pdf at all".utf8).write(to: existing)
do {
    try RichTextReportPDF.convert(reportPath: rtf.path, toPDFAtPath: existing.path)
    expect(CGPDFDocument(existing as CFURL) != nil, "the destination holds this report's PDF")
} catch {
    expect(false, "replacing a destination failed: \(error.localizedDescription)")
}

// A TXT report with accents, in the 8 bits of a Windows system: nothing in the file says so.
let accents = "Conclusão: opacificação em lobo médio à direita. Coração, ÀÉÎÕÜ ñ ß.\r\nSegunda linha\tcom medida.\r\n"
func txt(_ name: String, _ data: Data) -> (URL, URL) {
    let source = directory.appendingPathComponent(name + ".txt")
    try! data.write(to: source)
    return (source, directory.appendingPathComponent(name + "-txt.pdf"))
}
for (name, encoding, text) in [("windows-1252", String.Encoding.windowsCP1252, accents + "“Aspas” – 5 € …"), ("latin-1", .isoLatin1, accents),
                               ("utf-8", .utf8, accents + "≥ 3 mm"), ("utf-16", .utf16, accents + "≥ 3 mm")] {
    let (source, output) = txt(name, text.data(using: encoding)!)
    do {
        try RichTextReportPDF.convert(reportPath: source.path, toPDFAtPath: output.path)
        expect(words(pdfText(output)) == words(text), "\(name): the PDF reads \(pdfText(output))")
    } catch {
        expect(false, "a TXT in \(name) was refused: \(error.localizedDescription)")
    }
}
// Not a text: refused, and the PDF that was there stays.
for (name, data) in [("nulls", Data("Laudo\0 com nulos".utf8)), ("nulls and accents", accents.data(using: .windowsCP1252)! + [0, 1]),
                     ("utf-16 without its mark", accents.data(using: .utf16LittleEndian)!)] {
    let (source, output) = txt(name, data)
    try Data("the PDF of before".utf8).write(to: output)
    do {
        try RichTextReportPDF.convert(reportPath: source.path, toPDFAtPath: output.path)
        expect(false, "a TXT with \(name) was converted")
    } catch {
        expect(error.localizedDescription.hasPrefix("The report could not be read as TXT:"), "\(name) is refused with: \(error.localizedDescription)")
    }
    expect((try? String(contentsOf: output, encoding: .utf8)) == "the PDF of before", "\(name): the PDF that was there did not stay")
}

// The headers, the footers and the pictures of an RTF of Word, which the system's reader leaves out.
/// A picture of one colour above and another below, in hexadecimal.
func picture(_ type: NSBitmapImageRep.FileType, _ above: NSColor, _ below: NSColor) -> String {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 40, pixelsHigh: 20, bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false,
                                  isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    for y in 0..<20 { for x in 0..<40 { bitmap.setColor(y < 10 ? above : below, atX: x, y: y) } }
    return bitmap.representation(using: type, properties: [:])!.map { String(format: "%02x", $0) }.joined()
}
/// How many points of page `number` of a PDF, drawn at one pixel a point, are near a colour, and the first and last row of them from the top.
func ink(_ url: URL, page number: Int = 1, _ colour: (Int, Int, Int)) -> (count: Int, top: Int, bottom: Int) {
    let width = 612, height = 792
    var pixels = [UInt8](repeating: 255, count: width * height * 4)
    pixels.withUnsafeMutableBytes { bytes in
        let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        if let page = CGPDFDocument(url as CFURL)?.page(at: number) { context.drawPDFPage(page) }
    }
    var count = 0, top = height, bottom = 0
    for i in stride(from: 0, to: pixels.count, by: 4)
    where abs(Int(pixels[i]) - colour.0) < 60 && abs(Int(pixels[i + 1]) - colour.1) < 60 && abs(Int(pixels[i + 2]) - colour.2) < 60 {
        count += 1
        top = min(top, i / 4 / width)
        bottom = max(bottom, i / 4 / width)
    }
    return (count, top, bottom)
}
let blueColour = NSColor(deviceRed: 0, green: 0, blue: 1, alpha: 1), greenColour = NSColor(deviceRed: 0, green: 0.6, blue: 0, alpha: 1)
let redColour = NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1)
let png = picture(.png, blueColour, blueColour), jpeg = picture(.jpeg, greenColour, redColour)
let letterhead = "{\\header\\pard\\plain\\f0\\fs24 HOSPITAL MODELO - Paciente TESTE\\par}"
    + "{\\footer\\pard\\plain\\f0\\fs20 Dr. Fulano CRM 000, folha {\\field{\\*\\fldinst {\\b  PAGE  \\\\* MERGEFORMAT }}{\\fldrslt {\\b 9}{\\b 9}}} de "
    + "{\\field{\\*\\fldinst NUMPAGES}{\\fldrslt 99}}\\par}"
func converted(_ name: String, _ content: String) throws -> URL {
    let source = directory.appendingPathComponent(name + ".rtf"), output = directory.appendingPathComponent(name + "-parts.pdf")
    try Data(("{\\rtf1\\ansi\\ansicpg1252\\deff0{\\fonttbl{\\f0\\fswiss Helvetica;}}{\\colortbl;\\red0\\green0\\blue0;}\\paperw12240\\paperh15840"
              + "\\margl1440\\margr1440\\margt1440\\margb1440\\headery720\\footery720" + content + "}").utf8).write(to: source)
    try? FileManager.default.removeItem(at: output)
    try RichTextReportPDF.convert(reportPath: source.path, toPDFAtPath: output.path)
    return output
}
do {
    // As Word writes them: the picture once more in its older form beside it, 100 x 50 points, and a JPEG at half its size of 200 x 100.
    let pictures = "{\\*\\shppict{\\pict{\\*\\picprop{\\sp{\\sn a}{\\sv 1}}}\\picscalex100\\picscaley100\\picwgoal2000\\pichgoal1000\\pngblip\\bliptag1{\\*\\blipuid 00ff}\n\(png)}}"
        + "{\\nonshppict{\\pict\\picwgoal2000\\pichgoal1000\\wmetafile8 0102}}"
    let small = "{\\pict\\jpegblip\\picscalex50\\picscaley50\\picwgoal4000\\pichgoal2000 \(jpeg)}"
    let lines = (1...70).map { "Linha \($0) do laudo.\\par " }.joined()
    let output = try converted("letterhead", letterhead + "\\pard\\plain\\f0\\fs24 Tomografia de torax.\\par \(pictures)\\par\\pard\\sl-240\\slmult0 \(small)\\par\\pard "
                               + lines + "Impressao: normal.\\par")
    let document = PDFDocument(url: output)!
    expect(document.pageCount > 1, "a long report with a letterhead takes more than a page: \(document.pageCount)")
    for number in 0..<document.pageCount {
        let text = document.page(at: number)!.string ?? ""
        expect(text.contains("HOSPITAL MODELO - Paciente TESTE"), "page \(number + 1) has no header: \(text.prefix(80))")
        expect(text.contains("Dr. Fulano CRM 000, folha \(number + 1) de \(document.pageCount)"), "page \(number + 1) has no footer with its number: \(text.suffix(80))")
    }
    let text = pdfText(output)
    expect(text.contains("Tomografia de torax.") && text.contains("Linha 70 do laudo.") && text.contains("Impressao: normal.") && !text.contains("isixpicture"),
           "the text of the report is not in the PDF")
    let blue = ink(output, (0, 0, 255)), green = ink(output, (0, 153, 0)), black = ink(output, (0, 0, 0))
    expect(abs(blue.count - 5000) < 400 && blue.bottom - blue.top < 53, "the PNG is not drawn at 100 x 50 points: \(blue)")
    expect(abs(green.count - 2500) < 300 && green.top > blue.bottom, "the JPEG is not drawn at half its size below the PNG: \(green)")
    let red = ink(output, (255, 0, 0))
    expect(abs(red.count - 2500) < 300 && red.top >= green.bottom, "the JPEG is drawn upside down: \(green), \(red)")
    expect((36..<60).contains(black.top) && (725...760).contains(black.bottom), "the header and the footer are not in their margins: \(black)")
    expect(ink(output, page: 2, (0, 0, 0)).top < 60, "the header is not drawn on the second page")
} catch {
    expect(false, "an RTF with a header, a footer and pictures was refused: \(error.localizedDescription)")
}
do {
    // A first page of its own, and a header taller than the margin, with the logo: the text begins under it.
    let logo = "{\\pict\\pngblip\\picwgoal4000\\pichgoal2000 \(png)}"
    let output = try converted("title", "\\titlepg{\\headerf\\pard\\plain\\f0\\fs24 \(logo)\\par CAPA\\par}{\\header\\pard\\plain\\f0\\fs24 SEGUINTE\\par}"
                               + "\\pard\\plain\\f0\\fs24 {\\cf1 Corpo}\\par " + (1...80).map { "Linha \($0).\\par " }.joined())
    let document = PDFDocument(url: output)!
    let first = document.page(at: 0)!.string ?? "", second = document.page(at: 1)?.string ?? ""
    expect(first.contains("CAPA") && !first.contains("SEGUINTE") && second.contains("SEGUINTE") && !second.contains("CAPA"), "the first page has not a header of its own")
    let blue = ink(output, (0, 0, 255)), body = document.findString("Corpo", withOptions: []).first?.bounds(for: document.page(at: 0)!) ?? .zero
    expect(blue.top >= 36 && blue.bottom < 150 && 792 - body.maxY > CGFloat(blue.bottom), "the text is drawn over a tall header: \(blue), text at \(body)")
    // Cropped by half, and wider than the page: it fits.
    let wide = try converted("wide", "\\pard\\plain\\f0\\fs24 {\\pict\\pngblip\\picwgoal40000\\pichgoal8000\\piccropl20000 \(png)}\\par Fim.\\par")
    let drawn = ink(wide, (0, 0, 255))
    expect(CGPDFDocument(wide as CFURL)?.numberOfPages == 1 && abs(drawn.bottom - drawn.top - 183) < 6, "a picture wider than the page: \(drawn)")
} catch {
    expect(false, "an RTF with a header of its first page was refused: \(error.localizedDescription)")
}
// What is not drawn is said by its name, and there is no PDF.
for (name, content, part) in [("wmf", "{\\pict\\wmetafile8\\picwgoal100\\pichgoal100 0102}", "pictures that are not PNG or JPEG"),
                              ("emf", "{\\*\\shppict{\\pict\\emfblip 0102}}{\\nonshppict{\\pict\\wmetafile8 0102}}", "pictures that are not PNG or JPEG"),
                              ("damaged", "{\\pict\\pngblip 01020304}", "pictures that are not PNG or JPEG"),
                              ("box", "{\\shp{\\*\\shpinst\\shpleft0{\\shptxt Assinado\\par}}{\\shprslt Assinado}}", "shapes or text boxes"),
                              ("header box", "{\\header\\pard{\\shp{\\*\\shpinst{\\shptxt HOSPITAL}}}\\par}", "shapes or text boxes"),
                              ("object", "{\\object\\objemb{\\*\\objdata 00}{\\result texto}}", "objects of other applications"),
                              ("footnote", "{\\footnote nota}", "footnotes"),
                              ("sections", "{\\header A\\par}um\\sect\\sectd{\\header B\\par}dois", "headers or footers that change between sections")] {
    do {
        let output = try converted(name, "\\pard\\plain\\f0 Texto. " + content + "\\par")
        expect(false, "\(name): a PDF was made without it: \(pdfText(output))")
    } catch {
        expect(error.localizedDescription.contains(part), "\(name): the refusal does not say what is missing: \(error.localizedDescription)")
    }
    expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent(name + "-parts.pdf").path), "\(name): a PDF was left")
}

// The page is the same in dark mode, whatever the colour of the text.
/// The first page of a PDF drawn on white: every pixel, and how many are not white.
func page(_ url: URL) -> (pixels: [UInt8], ink: Int, red: Int) {
    let width = 612, height = 792
    var pixels = [UInt8](repeating: 255, count: width * height * 4)
    pixels.withUnsafeMutableBytes { bytes in
        let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        if let page = CGPDFDocument(url as CFURL)?.page(at: 1) { context.drawPDFPage(page) }
    }
    var ink = 0, red = 0
    for i in stride(from: 0, to: pixels.count, by: 4) {
        if pixels[i] < 128 || pixels[i + 1] < 128 || pixels[i + 2] < 128 { ink += 1 }
        if pixels[i] > 128 && pixels[i + 1] < 128 { red += 1 }
    }
    return (pixels, ink, red)
}
func rtf(_ colours: String, _ use: String) -> Data {
    Data(("{\\rtf1\\ansi{\\fonttbl\\f0\\fswiss Helvetica;}" + colours + "\\f0\\fs36" + use + " Conclusao: nodulo de 12 mm.}").utf8)
}
let typed = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
typed.isRichText = false
typed.string = "Conclusao: nodulo de 12 mm."
let colours: [(String, Data)] = [
    ("no colour", rtf("", "")),
    ("black", rtf("{\\colortbl;\\red0\\green0\\blue0;}", "\\cf1")),
    ("red", rtf("{\\colortbl;\\red255\\green0\\blue0;}", "\\cf1")),
    ("the system's text colour", rtf("{\\colortbl;\\red255\\green255\\blue255;\\red0\\green0\\blue0;}{\\*\\expandedcolortbl;;\\cssrgb\\c0\\c0\\c0\\cname textColor;}", "\\cf2")),
    ("typed in a text view", typed.rtf(from: NSRange(location: 0, length: (typed.string as NSString).length))!),
]
let application = NSApplication.shared
for (name, data) in colours {
    let source = directory.appendingPathComponent("colour.rtf")
    try data.write(to: source)
    var pages: [String: (pixels: [UInt8], ink: Int, red: Int)] = [:]
    for appearance in [NSAppearance.Name.aqua, .darkAqua] {
        application.appearance = NSAppearance(named: appearance)
        for thread in ["main", "background"] {
            let output = directory.appendingPathComponent("\(appearance.rawValue)-\(thread).pdf")
            let input = source.path
            let convert: @Sendable () -> Void = { try? RichTextReportPDF.convert(reportPath: input, toPDFAtPath: output.path) }
            if thread == "main" {
                application.effectiveAppearance.performAsCurrentDrawingAppearance(convert)
            } else {
                let done = DispatchSemaphore(value: 0)
                Thread { convert(); done.signal() }.start()
                done.wait()
            }
            pages["\(appearance == .aqua ? "light" : "dark") \(thread)"] = page(output)
        }
    }
    let light = pages["light main"]!
    expect(light.ink > 200, "\(name): the report has ink in light mode: \(light.ink)")
    expect((light.red > 200) == (name == "red"), "\(name): the colour of the text is the report's own")
    for (where_, other) in pages.sorted(by: { $0.key < $1.key }) {
        expect(other.pixels == light.pixels, "\(name): the page converted in \(where_) is not the one of light mode: \(other.ink) pixels of ink, not \(light.ink)")
    }
}
print(failed ? "FAILED" : "ok")
exit(failed ? 1 : 0)
'''

if not failures:
    with tempfile.TemporaryDirectory(prefix='horos-report-pdf-') as temporary:
        work = Path(temporary)
        (work / 'main.swift').write_text(driver)
        binary = work / 'reportpdf'
        built = subprocess.run(['xcrun', 'swiftc', '-module-name', 'ReportPDF', '-framework', 'PDFKit', *module_flags('IsiXDatabase', work / 'modules'),
                                str(root / 'Horos/Sources/RichTextReportPDF.swift'), str(work / 'main.swift'), '-o', str(binary)],
                               capture_output=True, text=True)
        if built.returncode != 0:
            failures.append('RichTextReportPDF.swift does not build: ' + built.stderr[-2000:])
        else:
            data = work / 'reports'
            data.mkdir()
            run = subprocess.run([str(binary), str(data)], capture_output=True, text=True, timeout=120)
            if run.returncode != 0:
                failures.append((run.stdout + run.stderr).strip())

if failures:
    print('\n'.join(f if f.startswith('FAIL') else 'FAIL: ' + f for f in failures))
    raise SystemExit(1)
print('reports: RTF and RTFD drawn into readable PDFs, the same in light and dark mode, a refusal leaves none, every caller treats it as a failure')
