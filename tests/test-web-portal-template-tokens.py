#!/usr/bin/env python3
"""The portal's templates survive malformed tokens.

- `%%` is an empty token: -evaluateTokens: read its first character and
  raised. It is not a token now, and stays in the page as it is.
- An IF or a FOREACH without its parts (`%IF%`, `%IF:%`, `%FOREACH%`,
  `%FOREACH:list%`), an IF operand that is a lone `"`, and a FOREACH that is
  not a block raised on the missing part, on the first character of an empty
  condition, on a negative range, or on -appendString: nil. An empty condition
  is not satisfied; such a FOREACH lists nothing.
- A FOREACH over what is not a collection sent it
  -countByEnumeratingWithState:objects:count: and raised. It lists nothing.
- The log said "WebPortalRosponse".
- keyroisimages.html asked for the number of images of a series the page does
  not name, and every link opened the series as loose images, one request for
  each. The link of a series of more than 9 images opens it as a movie, as in
  the page of the study.

The template engine (WebPortalResponse's token evaluation and its helpers) is
taken as it is from WebPortalResponse.swift and compiled with the real
HorosObjCException and stubs for the application classes around it. Every
template is evaluated on its own, so an exception shows as that case failing.

`<git revision>` as an optional argument reads the sources from that revision,
the negative control.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
revision = sys.argv[1] if len(sys.argv) > 1 else None


def read(path):
    if revision:
        return subprocess.check_output(['git', '-C', str(root), 'show', f'{revision}:{path}']).decode()
    return (root / path).read_text()


def between(text, start, end, name):
    at = text.find(start)
    stop = text.find(end, at + len(start)) if at >= 0 else -1
    if at < 0 or stop < 0:
        print(f'FAIL: {name} is not where the test expects it')
        sys.exit(1)
    return text[at:stop]


response = read('Horos/Sources/WebPortalResponse.swift')
nitrogen = read('Nitrogen/Sources/NSString+N2.swift')
xml_escaping = (between(nitrogen, '    private static let xmlEscapes', '\n    ]\n', 'the escapes') + '\n    ]\n'
                + between(nitrogen, '    @objc(xmlEscapedString:)', '    @objc func ASCIIString()', 'xmlEscapedString'))
connection = read('Horos/Sources/WebPortalConnection.swift')
parameter_helpers = '\n'.join(between(connection, signature, '\n}\n', signature) + '\n}\n' for signature in (
    'private func messagePercentEscaped(', 'private func setObject(', 'private func addObject(')
    + (('func raiseInvalidArgument(',) if '\nfunc raiseInvalidArgument(' in connection else ()))
parameter_codec = between(connection, '    @objc(FormatParams:)', '    @objc(alive:)', 'portal parameter codec')
# The lock is an NSRecursiveLock; an earlier revision names it otherwise.
helpers_start = ('/// The former `@synchronized(WebPortalResponseLock)`' if '/// The former `@synchronized(WebPortalResponseLock)`' in response
                 else '/// The object of the former `@synchronized(WebPortalResponseLock)`.')
helpers = between(response, helpers_start,
                  '// MARK: - WebPortalResponse', 'the template helpers')
engine = between(response, '    /// Not in the header; kept under its former selector.\n    @objc(object:valueForKeyPath:context:)',
                 '\n}\n\n// MARK: - WebPortalProxy', 'the template engine')

BRIDGING = '#import <Foundation/Foundation.h>\n#import "HorosObjCException.h"\n'

ENGINE_MAIN = r'''
import CoreData
import Foundation

class WebPortalUser: NSObject {}
final class WebPortalConnection: NSObject { let templateLock = NSRecursiveLock() }
class DicomStudy: NSObject {}
class DicomSeries: NSObject {}
class WebPortalProxyObjectTransformer: NSObject {
    required override init() { super.init() }
    class func create() -> Any! { self.init() }
}
final class StringTransformer: WebPortalProxyObjectTransformer {}
final class DateTransformer: WebPortalProxyObjectTransformer {}
final class WebPortalUserTransformer: WebPortalProxyObjectTransformer {}
final class DicomStudyTransformer: WebPortalProxyObjectTransformer {}
final class DicomSeriesTransformer: WebPortalProxyObjectTransformer {}
/// The proxy answers the object's own values; the transformers are not under test.
final class WebPortalProxy: NSObject {
    let object: NSObject?
    init(_ o: NSObject?) { object = o }
    class func create(with o: NSObject!, transformer t: Any!) -> Any! { WebPortalProxy(o) }
    func valueCatchingException(forKey key: String?, context: Any?) -> (AnyObject?, NSException?) {
        var value: AnyObject?
        do {
            try HorosObjCException.perform { value = self.object?.value(forKey: key ?? "") as AnyObject? }
        } catch {
            return (nil, (error as NSError).userInfo[HorosObjCExceptionKey] as? NSException)
        }
        return (value, nil)
    }
}

HELPERS

// NSString+N2, as the engine uses it.
extension NSString {
XML_ESCAPING
    func components(withLength length: Int) -> NSArray { [self] }
}

extension NSMutableString {
    func n2ReplaceOccurrences(of target: NSString, with replacement: NSString) {
        replaceOccurrences(of: target as String, with: replacement as String, options: .literal, range: NSRange(location: 0, length: length))
    }
}

final class WebPortalResponse: NSObject {
ENGINE
}

PARAMETER_HELPERS
final class ParameterCodec: NSObject {
PARAMETER_CODEC
}
let special = "space é 日本 +%&=/?:#[]@!$'()*,;"
let formatted = ParameterCodec.FormatParams(["key +&=": special, "repeat": ["first+", "second%"], "empty": ""])
let decoded = ParameterCodec.ExtractParams(formatted)!
precondition(decoded["key +&="] as? String == special && decoded["empty"] as? String == "")
precondition(decoded["repeat"] as? [String] == ["first+", "second%"])
let raw = ParameterCodec.ExtractParams("a=one=two&plus=a+b&literal=a%2Bb&percent=%2520&missing&empty=")!
precondition(raw["a"] as? String == "one=two" && raw["plus"] as? String == "a b")
precondition(raw["literal"] as? String == "a+b" && raw["percent"] as? String == "%20")
precondition(raw["missing"] is NSNull && raw["empty"] as? String == "")
precondition(ParameterCodec.ExtractParams("%GG=value")!.count == 0)
var invalidRaised = false
do { try HorosObjCException.perform { _ = ParameterCodec.ExtractParams("a=%GG") } }
catch { invalidRaised = true }
precondition(invalidRaised)
let destination = "fe80%3A%3A1:104:AE%20%2B%2520:1.2.840"
let outer = ParameterCodec.FormatParams(["dicomDestination": destination])
// The parts of a destination keep their own encoding, which PortalSendDestination undoes.
precondition(ParameterCodec.ExtractParams(outer)!["dicomDestination"] as? String == destination)
print("PASS: actual portal FormatParams/ExtractParams preserve reserved characters, repeated/empty fields, form plus and one decoding layer")
let tokens: NSDictionary = ["name": "Ann", "same": ["name": "Ann"], "other": ["name": "Bob"], "special": special, "list": [1, 2], "markup": "</title><img src=x onerror=\"a('1')\"> É &amp; %name%", "flag": true, "off": false, "count": 2]
let cases: [(String, String)] = [
    ("100%% sure %name%", "100%% sure Ann"),
    ("<%%>", "<%%>"),
    ("a%IF%b", "ab"),
    ("a%[IF:%yes%]IF:%b", "ab"),
    ("a%[IF%yes%ELSE:%no%]IF%b", "anob"),
    ("a%[IF:\"==x%yes%]IF:\"==x%b", "ab"),
    ("a%[FOREACH%x%]FOREACH%b", "ab"),
    ("a%[FOREACH:list%x%]FOREACH:list%b", "ab"),
    ("<%FOREACH:list:i%>", "<>"),
    ("<%[FOREACH:name:i%[%i%]%]FOREACH:name:i%>", "<>"),
    // What well-formed templates do is unchanged.
    ("<%[FOREACH:list:i%(%i%)%]FOREACH:list:i%>", "<(1)(2)>"),
    ("%[IF:flag%Y%ELSE:flag%N%]IF:flag%%[IF:off%Y%ELSE:off%N%]IF:off%%[IF:!off%!%]IF:!off%", "YN!"),
    ("%[IF:count>1%many%]IF:count>1%%[IF:name==\"Ann\"%=%]IF:name==\"Ann\"%", "many="),
    ("%X:name%%U:name% 50% off", "AnnAnn 50% off"),
    // A negated comparison, as the page of a study names another patient.
    ("<%[IF:!same.name==name%%X:same.name% - %]IF:!same.name==name%>", "<>"),
    ("<%[IF:!other.name==name%%X:other.name% - %]IF:!other.name==name%>", "<Bob - >"),
    // Outside text shown as text, as the page title is.
    ("<title>%X:markup%</title>", "<title>&lt;/title&gt;&lt;img src=x onerror=&quot;a(&#39;1&#39;)&quot;&gt; É &amp;amp; %name%</title>"),
    ("%U:special%", "space%20%C3%A9%20%E6%97%A5%E6%9C%AC%20%2B%25%26%3D%2F%3F%3A%23%5B%5D%40%21%24%27%28%29%2A%2C%3B"),
    ("%URLENC:special%", "space%20%C3%A9%20%E6%97%A5%E6%9C%AC%20%2B%25%26%3D%2F%3F%3A%23%5B%5D%40%21%24%27%28%29%2A%2C%3B"),
]
// A slow lookup on one connection must not stall the next connection.
final class SyntheticValue: NSObject {
    @objc dynamic var value: String {
        Thread.sleep(forTimeInterval: 0.001)
        return "sample"
    }
}
func requests(_ parallel: Bool) {
    let start = DispatchTime.now().uptimeNanoseconds
    let work: @Sendable (Int) -> Void = { _ in
        let source = SyntheticValue()
        let connection = WebPortalConnection()
        for _ in 0..<24 {
            precondition(WebPortalResponse.object(source, valueForKeyPath: "value", context: connection) as? String == "sample")
        }
    }
    if parallel { DispatchQueue.concurrentPerform(iterations: 4, execute: work) }
    else { for i in 0..<4 { work(i) } }
    print("Synthetic KVC reads, parallel=\(parallel): \(Double(DispatchTime.now().uptimeNanoseconds-start)/1e6) ms")
}
requests(false)
requests(true)
func keyImage(_ number: Int) -> NSDictionary {
    ["XID": "image\(number)", "series": ["XID": "series\(number)", "noFiles": number, "seriesExtension": ""]]
}
let keyImages = NSMutableString(string: try! String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8))
WebPortalResponse.mutableString(keyImages, evaluateTokensWith: ["Study": ["roiAndKeyImages": [600, 10, 9, 5].map(keyImage)]], context: nil)
let links = (keyImages as String).components(separatedBy: "<a href=\"series?").dropFirst().map { $0.components(separatedBy: "\"")[0] }
if links.count != 4 { print("case keyroisimages.html => links \(links)") }
for (link, (number, loose)) in zip(links, [(600, false), (10, false), (9, true), (5, true)]) {
    if link.hasPrefix("xid=series\(number)&"), link.contains("frames=yes") == loose { print("ok key image of \(number)") }
    else { print("case keyroisimages.html, a series of \(number) images => \(link)") }
}
for (template, expected) in cases {
    let string = NSMutableString(string: template)
    var raised: String? = nil
    do {
        try HorosObjCException.perform {
            WebPortalResponse.mutableString(string, evaluateTokensWith: tokens, context: nil)
        }
    } catch {
        let e = (error as NSError).userInfo[HorosObjCExceptionKey] as? NSException
        raised = "\(e?.name.rawValue ?? "?"): \(e?.reason ?? "")"
    }
    if let raised {
        print("case \(template) => raised \(raised)")
    } else if (string as String) != expected {
        print("case \(template) => \(string), expected \(expected)")
    } else {
        print("ok \(template)")
    }
}
'''.replace('PARAMETER_HELPERS', parameter_helpers).replace('PARAMETER_CODEC', parameter_codec).replace('HELPERS', helpers).replace('ENGINE', engine).replace('XML_ESCAPING', xml_escaping)


def build_and_run(tmp, name, main):
    p = Path(tmp)
    source = p / 'main.swift'
    source.write_text(main)
    build = subprocess.run(['xcrun', 'swiftc', '-module-name', 'Horos', '-import-objc-header', str(p / 'bridging.h'),
                            '-Xcc', '-I' + str(root / 'Horos/Sources'), str(source),
                            str(p / 'HorosObjCException.o'), '-o', str(p / name)], capture_output=True, text=True)
    if build.returncode != 0:
        print(build.stderr[-4000:])
        print(f'FAIL: the {name} harness did not compile')
        sys.exit(1)
    pages = p / 'keyroisimages.html'
    pages.write_text(read('Horos/Resources/WebServicesHTML/English/keyroisimages.html'))
    run = subprocess.run([str(p / name), str(pages)], capture_output=True, text=True, timeout=120)
    print(run.stdout.strip())
    if run.returncode != 0:
        print(run.stderr[-2000:])
    return run


with tempfile.TemporaryDirectory(prefix='horos-portal-tokens-') as tmp:
    (Path(tmp) / 'bridging.h').write_text(BRIDGING)
    subprocess.run(['xcrun', 'clang', '-c', '-fno-objc-arc', '-I', str(root / 'Horos/Sources'),
                    str(root / 'Horos/Sources/HorosObjCException.m'), '-o', str(Path(tmp) / 'HorosObjCException.o')],
                   check=True)
    engine_run = build_and_run(tmp, 'engine', ENGINE_MAIN)

failures = []
if engine_run.returncode != 0:
    failures.append('the template harness crashed')
for line in re.findall(r'^case (.*)$', engine_run.stdout, re.M):
    failures.append(f'template {line}')
if len(re.findall(r'^ok ', engine_run.stdout, re.M)) != 23:
    failures.append('not every template was evaluated')

if 'WebPortalRosponse' in response:
    failures.append('the log still says WebPortalRosponse')

for failure in failures:
    print('FAIL:', failure)
if failures:
    sys.exit(1)
print('PASS: malformed IF/FOREACH tokens and %% render instead of raising; the log names WebPortalResponse; a key image of a long series opens it as a movie')
