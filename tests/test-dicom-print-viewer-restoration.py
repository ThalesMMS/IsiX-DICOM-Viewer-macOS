#!/usr/bin/env python3
"""Exercise production print preparation and restoration with a controlled viewer.

The capture turns smart cropping off and enlarges the font of the annotations
while it draws. Neither is a choice of the user: the preferences the
application stores must be, after a job that succeeded or failed, exactly
what they were, whether they held the two values or only the factory's applied
(the capture once stored both when it put them back). The drawing code still
reads the changed values during the capture, and a value given at launch is
there again afterwards. Nothing else of the DICOM print path writes a
preference but the list of printers.

What the capture changes goes through TemporaryPreference of IsiXPreferences,
the same type the print on paper uses: the method is compiled against the real
module.

The print window resizes the viewer that prints and takes the others off the
screen when it opens. Without a printer it only says so: three viewers stay on
the screen with their sizes, and when the nib is the one that finds no printer
they are put back. With one, opening and cancelling puts them back too. The
sliders of the first and last images show their image in the viewer: it shows
again the one it had, and the viewers that follow it too, once the window goes.
"""
from pathlib import Path
import subprocess
import tempfile
import isix_modules
from sources import source_text
root=Path(__file__).resolve().parent.parent
# AYNSImageToDicom is Swift: the method is compiled as it is in the
# app, against a controlled viewer declared with the shapes of the real headers.
source=source_text('AYNSImageToDicom')
start=source.index('    @objc(dicomFileListForViewer:destinationPath:options:fileList:asColorPrint:withAnnotations:)')
method=source[start:source.index('\n    //********',start)]
# What the method changes of the preferences goes through the module's type.
assert method.count('TemporaryPreference(ViewerPreferences.')==2 and method.count('.restore()')==2,'the capture changes two preferences and takes both back'
# The print window uses it too, and neither file stores anything but the printers.
controller=source_text('AYDicomPrintWindowController')
stored=[line.strip() for text in (source,controller) for line in text.splitlines() if 'UserDefaults.standard.set(' in line]
assert stored==['UserDefaults.standard.set(printers, forKey: "AYDicomPrinter")'],stored
assert controller.count('TemporaryPreference(ViewerPreferences.alwaysScaleToFit)')==controller.count('alwaysScaleToFit.restore()')==2
header=r'''
#import <AppKit/AppKit.h>
extern NSString* const OsirixGLFontChangeNotification;
@interface OSIWindow : NSObject
+ (BOOL)dontConstrainWindow;
+ (void)setDontConstrainWindow:(BOOL)v;
@end
@interface OSIWindowController : NSObject
+ (BOOL)dontEnterMagneticFunctions;
+ (BOOL)dontWindowDidChangeScreen;
+ (void)setDontEnterMagneticFunctions:(BOOL)v;
+ (void)setDontEnterWindowDidChangeScreen:(BOOL)v;
@end
@interface NSFont (QA)
+ (void)resetFont:(int)n;
@end
// One object stands for the viewer, its image view, series view, window and
// screen, as in the former test.
@interface ViewerController : NSObject
@property NSInteger curImage;
@property int rowsValue, columnsValue;
@property BOOL magneticValue, matrixVisibleValue, displayed;
@property NSRect frame;
@property(readonly) NSRect visibleFrame;
- (ViewerController*)imageView;
- (ViewerController*)seriesView;
@property(readonly) ViewerController *window, *screen;
- (int)imageRows;
- (int)imageColumns;
- (BOOL)magnetic;
- (void)setMagnetic:(BOOL)v;
- (void)setMatrixVisible:(BOOL)v;
- (BOOL)checkFrameSize;
- (float)scaleValue;
- (void)setFrame:(NSRect)frame display:(BOOL)display;
- (void)setImageRows:(int)rows columns:(int)columns;
- (void)setImageIndex:(long)index;
- (void)setIndex:(NSInteger)index;
- (void)sendSyncMessage:(NSInteger)message;
- (void)adjustSlider;
- (void)display;
@end
void QAUseDefaults(NSUserDefaults *defaults);
#import "HorosObjCException.h"
'''
stubs=r'''
#import "qa.h"
#import <objc/runtime.h>
static BOOL constrainFlag, magneticFlag, screenFlag;
NSString* const OsirixGLFontChangeNotification=@"QA font";
@implementation OSIWindow
+ (BOOL)dontConstrainWindow { return constrainFlag; }
+ (void)setDontConstrainWindow:(BOOL)v { constrainFlag=v; }
@end
@implementation OSIWindowController
+ (BOOL)dontEnterMagneticFunctions { return magneticFlag; }
+ (BOOL)dontWindowDidChangeScreen { return screenFlag; }
+ (void)setDontEnterMagneticFunctions:(BOOL)v { magneticFlag=v; }
+ (void)setDontEnterWindowDidChangeScreen:(BOOL)v { screenFlag=v; }
@end
@implementation NSFont (QA)
+ (void)resetFont:(int)n {}
@end
static NSUserDefaults *qaDefaults;
@interface NSUserDefaults (QA)
+ (NSUserDefaults*)qa_standardUserDefaults;
@end
@implementation NSUserDefaults (QA)
+ (NSUserDefaults*)qa_standardUserDefaults { return qaDefaults; }
@end
void QAUseDefaults(NSUserDefaults *defaults) {
 if(!qaDefaults) method_exchangeImplementations(class_getClassMethod([NSUserDefaults class],@selector(standardUserDefaults)),class_getClassMethod([NSUserDefaults class],@selector(qa_standardUserDefaults)));
 qaDefaults=defaults;
}
@implementation ViewerController
- (ViewerController*)imageView { return self; }
- (ViewerController*)seriesView { return self; }
- (ViewerController*)window { return self; }
- (ViewerController*)screen { return self; }
- (int)imageRows { return self.rowsValue; }
- (int)imageColumns { return self.columnsValue; }
- (BOOL)magnetic { return self.magneticValue; }
- (void)setMagnetic:(BOOL)v { self.magneticValue=v; }
- (void)setMatrixVisible:(BOOL)v { self.matrixVisibleValue=v; }
- (BOOL)checkFrameSize { return self.matrixVisibleValue; }
- (float)scaleValue { return 0.5; }
- (NSRect)visibleFrame { return NSMakeRect(0,0,1200,900); }
- (void)setFrame:(NSRect)frame display:(BOOL)display { self.frame=frame; }
- (void)setImageRows:(int)rows columns:(int)columns { self.rowsValue=rows;self.columnsValue=columns; }
- (void)setImageIndex:(long)index { self.curImage=index; }
- (void)setIndex:(NSInteger)index { self.curImage=index; }
- (void)sendSyncMessage:(NSInteger) message {}
- (void)adjustSlider {}
- (void)display { self.displayed=YES; }
@end
'''
program=r'''
import AppKit
import IsiXPreferences
final class Converter: NSObject {
 var failureMode = 0
 var seenCropping: [Bool] = [], seenFont: [Float] = []
 var previewImages: NSMutableArray! = NSMutableArray()
 var annotatedPreviewImages: NSMutableArray! = NSMutableArray()
 func _createDicomImage(with viewer: ViewerController!, toDestinationPath path: String!, asColorPrint color: Bool, withAnnotations annotations: Bool) -> String! {
  // What the drawing code reads while the image is captured.
  seenCropping.append(UserDefaults.standard[ViewerPreferences.allowSmartCropping]); seenFont.append(UserDefaults.standard[ViewerPreferences.fontSize])
  if viewer.curImage == 1 {
   if failureMode == 1 { return nil }
   if failureMode == 2 { return "" }
   if failureMode == 3 { NSException(name: NSExceptionName("QA"), reason: "synthetic render failure", userInfo: nil).raise() }
  }
  let file = (path as NSString).appendingPathComponent("\(viewer.curImage).dcm")
  try? "synthetic bytes".write(toFile: file, atomically: true, encoding: .utf8); return file
 }
METHOD
}
func check(_ v: Bool, _ what: String) { if !v { print("failed: " + what); exit(1) } }
let root = CommandLine.arguments[1]
let suite = "horos.qa.print." + UUID().uuidString
let qaDefaults = UserDefaults(suiteName: suite)!
QAUseDefaults(qaDefaults)
let launchArguments = qaDefaults.volatileDomain(forName: UserDefaults.argumentDomain)
// The two values stored by the user, or only the factory's; then one given at launch as well.
for (kept, launched) in [(true, false), (false, false), (true, true), (false, true)] { for initial in [false, true] { for failure in 0..<4 {
 OSIWindow.setDontConstrain(initial); OSIWindowController.setDontEnterMagneticFunctions(initial); OSIWindowController.setDontEnterWindowDidChangeScreen(initial)
 if kept { qaDefaults.set(initial, forKey: "allowSmartCropping"); qaDefaults.set(Float(12), forKey: "FONTSIZE") }
 else { qaDefaults.removeObject(forKey: "allowSmartCropping"); qaDefaults.removeObject(forKey: "FONTSIZE"); qaDefaults.register(defaults: ["allowSmartCropping": initial, "FONTSIZE": Float(12)]) }
 var arguments = launchArguments
 if launched { arguments["FONTSIZE"] = Float(16) }
 qaDefaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
 let font: Float = launched ? 16 : 12
 qaDefaults.set(true, forKey: "printAt100%Minimum"); qaDefaults.set(4096, forKey: "MAXWindowSize")
 let storedBefore = (qaDefaults.persistentDomain(forName: suite) ?? [:]) as NSDictionary
 check((storedBefore["FONTSIZE"] != nil) == kept && (storedBefore["allowSmartCropping"] != nil) == kept, "the case is set up: stored \(kept)")
 let viewer = ViewerController(); viewer.curImage = 7; viewer.rowsValue = 2; viewer.columnsValue = 3; viewer.magneticValue = true; viewer.matrixVisibleValue = true; viewer.frame = NSMakeRect(30, 40, 400, 300)
 let converter = Converter(); converter.failureMode = failure
 let dir = (root as NSString).appendingPathComponent("\(initial ? 1 : 0)-\(failure)")
 check((try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)) != nil, "createDirectory")
 let files = converter.dicomFileList(forViewer: viewer, destinationPath: dir, options: ["rows": 2, "columns": 3] as NSDictionary, fileList: [0, 1, 2] as NSArray, asColorPrint: false, withAnnotations: false)!
 check(files.count == (failure != 0 ? 0 : 3), "files.count==(failure?0:3)"); check((try! FileManager.default.contentsOfDirectory(atPath: dir)).count == files.count, "contents count == files.count")
 check(viewer.curImage == 7 && viewer.rowsValue == 2 && viewer.columnsValue == 3 && viewer.magneticValue && viewer.matrixVisibleValue && viewer.displayed, "viewer restored")
 check(NSEqualRects(viewer.frame, NSMakeRect(30, 40, 400, 300)), "frame restored")
 check(OSIWindow.dontConstrainWindow() == initial && OSIWindowController.dontEnterMagneticFunctions() == initial && OSIWindowController.dontWindowDidChangeScreen() == initial, "flags restored")
 let what = "stored \(kept), given at launch \(launched), smart cropping \(initial), failure \(failure)"
 check(qaDefaults.bool(forKey: "allowSmartCropping") == initial && qaDefaults.float(forKey: "FONTSIZE") == font, "preferences read as before: " + what)
 check(((qaDefaults.persistentDomain(forName: suite) ?? [:]) as NSDictionary).isEqual(storedBefore), "the stored preferences are what they were: " + what
       + " -> \((qaDefaults.persistentDomain(forName: suite) ?? [:]).filter { $0.key == "FONTSIZE" || $0.key == "allowSmartCropping" })")
 check((qaDefaults.volatileDomain(forName: UserDefaults.argumentDomain) as NSDictionary).isEqual(arguments), "what the launch gave is what it was: " + what)
 check(!converter.seenCropping.isEmpty && !converter.seenCropping.contains(true), "smart cropping is off while the images are captured: " + what)
 check(!converter.seenFont.contains(font), "the font is enlarged while the images are captured: " + what)
} } }
qaDefaults.setVolatileDomain(launchArguments, forName: UserDefaults.argumentDomain)
qaDefaults.removePersistentDomain(forName: suite)
print("PASS: success/nil/empty/exception restore index, layout, window, flags and preferences; failures discard all partial files; "
      + "the stored preferences and the launch's are untouched, kept by the user or not, while the capture reads its own values")
'''.replace('METHOD',method)
# The print window's opening and closing, as the app has them, on three viewers
# and a nib that runs the head of -awakeFromNib when the window is asked for.
def piece(start,end):
 begin=controller.index(start);return controller[begin:controller.index(end,begin)]
opening=(piece('    private class var configuredPrinters','    @objc public class func updateAllPreferencesFormat')
         +piece('    private func setUp() {','    //\n    //- (void) windowWillClose')
         +piece('    @IBAction public func cancel(','    @IBAction public func printImages(').replace('@IBAction public ','')
         +piece('    @IBAction public func exportDICOMSlider(','    private var seriesRange').replace('@IBAction public ',''))
awake=piece('            let printers = m_PrinterController?.arrangedObjects','            // set default printer & printer state to off')
window_program=r'''
import AppKit
import IsiXPreferences
final class Window: NSObject {
 var frame = NSRect.zero, visible = true, screen: Int? = 0
 func orderOut(_ sender: Any?) { visible = false }
 func orderFront(_ sender: Any?) { visible = true }
 func makeKeyAndOrderFront(_ sender: Any?) { visible = true }
 func center() {}
}
final class ViewerController: NSObject {
 static var all: [ViewerController] = []
 static func get2DViewers() -> NSMutableArray? { NSMutableArray(array: all) }
 static func getDisplayed2DViewers() -> NSMutableArray? { NSMutableArray(array: all.filter { $0.window!.visible }) }
 let window: Window? = Window()
 func imageView() -> ViewerController? { self }
 func isScaledFit() -> Bool { false }
 func scaleToFit() {}
 var curImage = 6, flippedData = false, synced = 6, slider = 6
 func pixList() -> NSMutableArray? { NSMutableArray(array: Array(0..<10)) }
 func setIndex(_ index: Int) { curImage = index }
 func sendSyncMessage(_ inc: Int) { if inc == 0 { synced = curImage } }
 func adjustSlider() { slider = curImage }
}
enum AppController {
 static func usefullRect(for screen: Int?) -> NSRect { NSMakeRect(0, 0, 1600, 900) }
 static func resizeWindow(withAnimation window: Window?, newSize: NSRect) { window?.frame = newSize }
}
enum HorosAlertPanel {
 static var said: [String] = []
 static func run(title: String, message: String, defaultButton: String?, alternateButton: String?, otherButton: String?) -> Int { said.append(message); return 1 }
}
final class PrinterList { var arrangedObjects: Any; init(_ printers: NSArray) { arrangedObjects = printers } }
final class AYDicomPrintWindowController: NSObject {
 static func updateAllPreferencesFormat() {}
 var m_PrinterOnImage: NSImage?, m_PrinterOffImage: NSImage?, windowFrameToRestore = NSRect.zero, scaleFitToRestore = false, imageToRestore: Int?
 let eAllImages = 1, m_ImageSelection: NSMatrix? = NSMatrix(frame: .zero, mode: .radioModeMatrix, prototype: NSButtonCell(), numberOfRows: 1, numberOfColumns: 1)
 let entireSeriesFrom: NSSlider? = NSSlider(value: 7, minValue: 1, maxValue: 10, target: nil, action: nil), entireSeriesTo: NSSlider? = NSSlider(value: 10, minValue: 1, maxValue: 10, target: nil, action: nil)
 let entireSeriesFromText: NSTextField? = NSTextField(), entireSeriesToText: NSTextField? = NSTextField()
 func setPages(_ sender: Any?) {}
 weak var m_CurrentViewer: ViewerController?
 var m_PrinterController: PrinterList?, nibPrinters = NSArray(), loaded = false, closed = false
 func _currentViewer() -> ViewerController? { ViewerController.all.first }
 func close() { closed = true }
 var window: Window? { if !loaded { loaded = true; m_PrinterController = PrinterList(nibPrinters); awake() }; return Window() }
 func open() { setUp() }
 func awake() {
AWAKE
  opened()
 }
 var opened: () -> Void = {}
OPENING
}
func check(_ v: Bool, _ what: String) { if !v { print("failed: " + what); exit(1) } }
_ = NSApplication.shared
let frames = [NSMakeRect(10, 20, 700, 400), NSMakeRect(720, 20, 500, 300), NSMakeRect(10, 430, 640, 480)]
let printer = NSArray(object: ["printerName": "QA"])
// The printers of the preferences, and those the nib's controller has.
for (stored, shown, flipped, what) in [(NSArray(), NSArray(), false, "no printer"), (printer, NSArray(), false, "no printer in the nib"), (printer, printer, false, "a printer"), (printer, printer, true, "a printer, flipped series")] {
 UserDefaults.standard.register(defaults: ["AYDicomPrinter": stored, "SquareWindowForPrinting": true])
 HorosAlertPanel.said = []
 ViewerController.all = frames.map { let viewer = ViewerController(); viewer.window!.frame = $0; viewer.flippedData = flipped; return viewer }
 func untouched() -> Bool { zip(ViewerController.all, frames).allSatisfy { $0.window!.visible && NSEqualRects($0.window!.frame, $1) } }
 let controller = AYDicomPrintWindowController(); controller.nibPrinters = shown
 var modal = 0
 controller.opened = {
  modal += 1
  check(NSEqualSizes(ViewerController.all[0].window!.frame.size, NSMakeSize(900, 900)) && ViewerController.all.map { $0.window!.visible } == [true, false, false],
        what + ": the window opens with the viewer squared and the others off the screen")
  controller.m_ImageSelection!.selectCell(atRow: 0, column: 0)
  controller.m_ImageSelection!.selectedCell()!.tag = controller.eAllImages
  for (slider, image) in [(controller.entireSeriesFrom!, 1), (controller.entireSeriesTo!, 4)] {
   slider.integerValue = image
   controller.exportDICOMSlider(slider)
   check(ViewerController.all[0].curImage == (flipped ? 10 - image : image - 1), what + ": the viewer shows the image of the slider")
  }
  controller.cancel(nil)
 }
 controller.open()
 check(untouched(), what + ": the three viewers are on the screen with their sizes: \(ViewerController.all.map { ($0.window!.visible, $0.window!.frame) })")
 let shownAfter = ViewerController.all[0]
 check([shownAfter.curImage, shownAfter.synced, shownAfter.slider] == [6, 6, 6], what + ": the viewer, those that follow it and its slider are on the image it showed: \([shownAfter.curImage, shownAfter.synced, shownAfter.slider])")
 check(HorosAlertPanel.said.count == (shown.count == 0 ? 1 : 0) && modal == shown.count, what + ": told \(HorosAlertPanel.said), opened \(modal) times")
 check(controller.loaded == (stored.count > 0) && controller.closed == controller.loaded, what + ": the nib is loaded only with a printer, and its window closed")
}
print("PASS: without a printer the three viewers stay on the screen with their sizes and the user is told once; with one, cancelling puts them back, on the image the viewer showed")
'''.replace('AWAKE',awake).replace('OPENING',opening)
with tempfile.TemporaryDirectory(prefix='horos-print-restore-') as directory:
 p=Path(directory);(p/'qa.h').write_text(header);(p/'stubs.m').write_text(stubs);(p/'main.swift').write_text(program)
 for name,src in [('stubs.o',p/'stubs.m'),('exception.o',root/'Horos/Sources/HorosObjCException.m')]:
  subprocess.run(['xcrun','clang','-c','-fobjc-arc','-fsanitize=address','-I',str(p),'-I',str(root/'Horos/Sources'),str(src),'-o',str(p/name)],check=True)
 subprocess.run(['xcrun','swiftc','-sanitize=address','-Xcc','-I'+str(root/'Horos/Sources'),'-import-objc-header',str(p/'qa.h'),str(p/'main.swift'),str(p/'stubs.o'),str(p/'exception.o'),
                 *isix_modules.module_flags('IsiXPreferences',p/'modules'),'-o',str(p/'test')],check=True)
 subprocess.run([str(p/'test'),str(p)],check=True)
 (p/'window').mkdir();(p/'window/main.swift').write_text(window_program)
 subprocess.run(['xcrun','swiftc',str(p/'window/main.swift'),*isix_modules.module_flags('IsiXPreferences',p/'modules'),'-o',str(p/'window/test')],check=True)
 subprocess.run([str(p/'window/test')],check=True)
