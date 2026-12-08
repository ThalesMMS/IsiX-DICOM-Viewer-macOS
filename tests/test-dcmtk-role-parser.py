#!/usr/bin/env python3
"""ASan regression for the actual pinned upstream role parser compiled into Horos."""
from pathlib import Path
import subprocess, tempfile
from dcmtk_build import dcmtk_source
root=Path(__file__).resolve().parents[1]
# The parser and the structures it fills come from the same pinned original
# source the recipe compiles, so the extracted code matches its own layout.
dcmtk=dcmtk_source()
s=(dcmtk/'dcmnet/libsrc/dulparse.cc').read_text()
a=s.index('static OFCondition\nparseSCUSCPRole',s.index('/* parseSCUSCPRole'))
b=s.index('\n/* parseExtNeg',a)
header=(dcmtk/'dcmnet/include/dcmtk/dcmnet/dulstruc.h').read_text()
end=header.index('}   PRV_SCUSCPROLE;')+len('}   PRV_SCUSCPROLE;')
struct=header[header.rfind('typedef struct {',0,end):end]
max_start=s.index('static OFCondition\nparseMaxPDU',s.index('/* parseMaxPDU'))
max_end=s.index('\n/* parseDummy',max_start)
struct_start=header.index('typedef struct dul_maxlength {')
struct_end=header.index('}   DUL_MAXLENGTH;')+len('}   DUL_MAXLENGTH;')
code=r'''
#include <cstring>
#include <vector>
#include <cassert>
#include <cstdio>
#define DICOM_UI_LENGTH 64
#define DCMNET_WARN(message) do {} while (0)
#define DCMNET_TRACE(message) do {} while (0)
#define EXTRACT_LONG_BIG(p,v) v=((unsigned int)(p)[0]<<24)|((unsigned int)(p)[1]<<16)|((unsigned int)(p)[2]<<8)|(p)[3]
#define EXTRACT_SHORT_BIG(p,v) v=((unsigned short)(p)[0]<<8)|(p)[1]
struct OFCondition { bool success; bool good()const{return success;} bool bad()const{return !success;} };
static const OFCondition EC_Normal={true};
static OFCondition makeLengthError(const char*,unsigned int,unsigned int=0,unsigned int=0){return {false};}
STRUCT
MAXSTRUCT
METHOD
MAXMETHOD
int main(){
 for(unsigned int n=0;n<=65535;n++) {
  unsigned char input[8]={0x51,0,(unsigned char)(n>>8),(unsigned char)n,0,0,0x40,0};
  DUL_MAXLENGTH maximum={}; unsigned long consumed=0;
  assert(parseMaxPDU(&maximum,input,&consumed,sizeof input).good()==(n<=4));
  if(n==4){assert(consumed==8);assert(maximum.maxLength==16384);}
 }
 for(unsigned int n=0;n<8;n++) {
  std::vector<unsigned char> input(n,0);
  DUL_MAXLENGTH maximum={};unsigned long consumed=0;
  assert(parseMaxPDU(&maximum,input.data(),&consumed,n).bad());
 }

 for(unsigned int n: {1u,63u,64u,256u,65u,65531u}) {
  std::vector<unsigned char> input(n+8, '1');
  input[0]=0x54; input[1]=0; input[2]=(n+4)>>8; input[3]=(n+4)&255;
  input[4]=n>>8;input[5]=n&255;input[n+6]=1;input[n+7]=0;
  PRV_SCUSCPROLE *role=new PRV_SCUSCPROLE{}; unsigned long consumed=0;
  auto result=parseSCUSCPRole(role,input.data(),&consumed,input.size());
  assert(result.good()); assert(strlen(role->SOPClassUID)<=64);
  if(n<=64){assert(strlen(role->SOPClassUID)==n); assert(role->SCURole==1 && role->SCPRole==0);assert(consumed==input.size());}
  delete role;
  for(unsigned int available=0;available<input.size();available++){
   std::vector<unsigned char> truncated(input.begin(),input.begin()+available);
   PRV_SCUSCPROLE shortRole={};
   assert(parseSCUSCPRole(&shortRole,truncated.data(),&consumed,available).bad());
  }
 }
 puts("PASS: upstream parser stays within buffers for oversized roles and truncated prefixes under ASan/UBSan; host policy rejects malformed negotiation before service work");
}
'''.replace('MAXSTRUCT',header[struct_start:struct_end]).replace('STRUCT',struct).replace('MAXMETHOD',s[max_start:max_end]).replace('METHOD',s[a:b])
with tempfile.TemporaryDirectory(prefix='horos-role-parser-') as folder:
 p=Path(folder);(p/'test.cc').write_text(code)
 subprocess.run(['xcrun','clang++','-std=c++11','-fsanitize=address,undefined',str(p/'test.cc'),'-o',str(p/'test')],check=True)
 subprocess.run([str(p/'test')],check=True)

# Strict protocol acceptance belongs to the application, not an upstream patch.
policy = root / 'Horos/Sources/HorosDIMSEAssociationPolicy.swift'
driver = r'''import Foundation
func word(_ n: Int) -> [UInt8] { [UInt8((n >> 8) & 255), UInt8(n & 255)] }
func item(_ kind: UInt8, _ value: [UInt8]) -> [UInt8] { [kind, 0] + word(value.count) + value }
func association(_ user: [UInt8]) -> [UInt8] {
    let body = Array(repeating: UInt8(0), count: 68) + item(0x50, user)
    return [1, 0, UInt8((body.count >> 24) & 255), UInt8((body.count >> 16) & 255)] + word(body.count) + body
}
@main struct Check {
 static func main() {
  for size in [0, 1, 63, 64, 65, 256, 65531] {
   let role = item(0x54, word(size) + Array(repeating: UInt8(49), count: size) + [1, 0])
   let data = association(role)
   precondition(DIMSEAssociationPolicy.isValid(data) == (size >= 1 && size <= 64))
   for count in 0..<data.count { precondition(!DIMSEAssociationPolicy.isValid(Array(data.prefix(count)))) }
  }
  for size in 0...65531 {
   let data = association(item(0x51, Array(repeating: UInt8(0), count: size)))
   precondition(DIMSEAssociationPolicy.isValid(data) == (size == 4))
  }
  for scu in 0...2 { for scp in 0...2 {
   precondition(DIMSEAssociationPolicy.isValid(association(item(0x54, word(5) + Array("1.2.3".utf8) + [UInt8(scu), UInt8(scp)]))) == (scu <= 1 && scp <= 1))
  }}
  for uid in [".1", "1.", "1..2", "1A2"] {
   precondition(!DIMSEAssociationPolicy.isValid(association(item(0x54, word(uid.utf8.count) + Array(uid.utf8) + [1, 0]))))
  }
  print("PASS: host rejects oversized roles, invalid role bits, all invalid maximum-PDU lengths and every truncated prefix")

  // An answer (type 2) with its presentation contexts. A context is
  // identifier, reserved, result, reserved, then its sub-items.
  let implicit = Array("1.2.840.10008.1.2".utf8)
  func answer(_ contexts: [[UInt8]], application: [UInt8] = Array("1.2.840.10008.3.1.1.1".utf8), roles: [UInt8] = []) -> [UInt8] {
   let user = item(0x51, [0, 0, 0x40, 0]) + item(0x52, Array("1.2.3.4".utf8)) + roles
   let body = Array(repeating: UInt8(0), count: 68) + item(0x10, application) + contexts.flatMap { $0 } + item(0x50, user)
   return [2, 0, UInt8((body.count >> 24) & 255), UInt8((body.count >> 16) & 255)] + word(body.count) + body
  }
  func context(_ identifier: UInt8, result: UInt8, _ subitems: [UInt8]) -> [UInt8] {
   item(0x21, [identifier, 0, result, 0] + subitems)
  }
  let accepted = context(1, result: 0, item(0x40, implicit))
  precondition(DIMSEAssociationPolicy.isValid(answer([accepted])))
  // An answer may give the roles of an accepted context or leave them out,
  // which leaves the default ones. Whichever it gives - the SCU role alone,
  // the SCP role alone, both or neither - is well formed, and is the
  // caller's to read: none is a reason to refuse the answer.
  let storage = Array("1.2.840.10008.5.1.4.1.1.2".utf8)
  let both = [accepted, context(3, result: 0, item(0x40, implicit))]
  precondition(DIMSEAssociationPolicy.isValid(answer(both)))
  for (scu, scp) in [(UInt8(1), UInt8(0)), (0, 1), (1, 1), (0, 0)] {
   precondition(DIMSEAssociationPolicy.isValid(answer(both, roles: item(0x54, word(storage.count) + storage + [scu, scp]))))
  }
  precondition(!DIMSEAssociationPolicy.isValid(answer(both, roles: item(0x54, word(storage.count) + storage + [2, 0]))))
  // What a refused context carries as transfer syntax is not negotiated and
  // is not tested: empty, not a UID, left out, or not even an item.
  let refusedBodies: [[UInt8]] = [item(0x40, []), item(0x40, Array("1..2".utf8)), item(0x40, Array("none".utf8)),
                                  item(0x40, Array(repeating: UInt8(49), count: 65)), [], [0x40, 0, 0], [0x40, 0, 0, 9, 49]]
  for result in UInt8(1)...4 { for body in refusedBodies {
   precondition(DIMSEAssociationPolicy.isValid(answer([context(3, result: result, body)])))
   precondition(DIMSEAssociationPolicy.isValid(answer([accepted, context(3, result: result, body), context(5, result: result, body)])))
   precondition(DIMSEAssociationPolicy.isValid(answer([context(3, result: result, body), accepted])))
  }}
  // The context item itself is still measured, accepted or not.
  for result in UInt8(0)...4 {
   precondition(!DIMSEAssociationPolicy.isValid(answer([item(0x21, [3, 0, result])])))
   let whole = answer([accepted, context(3, result: result, item(0x40, implicit))])
   for count in 0..<whole.count { precondition(!DIMSEAssociationPolicy.isValid(Array(whole.prefix(count)))) }
  }
  // An accepted context is tested as before, and the refusal names the item.
  for body in [item(0x40, []), item(0x40, Array("1..2".utf8)), item(0x40, Array("none".utf8)),
               item(0x40, Array(repeating: UInt8(49), count: 65)), item(0x40, [0]), item(0x40, [32, 32])] {
   for contexts in [[context(1, result: 0, body)], [context(3, result: 1, item(0x40, [])), context(1, result: 0, body)]] {
    let rejection = DIMSEAssociationPolicy.rejection(of: answer(contexts))
    precondition(rejection?.itemType == 0x40 && rejection?.containerType == 0x21)
    precondition(rejection?.offset == 74 + 4 + 21 + (contexts.count - 1) * 12 + 8)
   }
  }
  precondition(DIMSEAssociationPolicy.rejection(of: answer([accepted])) == nil)
  let application = DIMSEAssociationPolicy.rejection(of: answer([accepted], application: Array("1.2.".utf8)))
  precondition(application?.itemType == 0x10 && application?.containerType == nil && application?.offset == 74)
  let maximum = DIMSEAssociationPolicy.rejection(of: association(item(0x51, [0, 0, 0x40])))
  precondition(maximum?.itemType == 0x51 && maximum?.containerType == 0x50 && maximum?.offset == 78)
  let header = DIMSEAssociationPolicy.rejection(of: Array(answer([accepted]).dropLast()))
  precondition(header != nil && header?.itemType == nil && header?.containerType == nil)
  let short = DIMSEAssociationPolicy.rejection(of: answer([context(1, result: 0, [0x40, 0, 0])]))
  precondition(short != nil && short?.itemType == nil && short?.containerType == 0x21)
  // In a request (item 0x20) the third byte is reserved, not a result: its
  // sub-items are tested whatever it holds.
  func request(_ reserved: UInt8, _ syntax: [UInt8]) -> [UInt8] {
   var data = answer([item(0x20, [1, 0, reserved, 0] + item(0x30, Array("1.2.840.10008.1.1".utf8)) + item(0x40, syntax))])
   data[0] = 1
   return data
  }
  for reserved in UInt8(0)...4 {
   precondition(DIMSEAssociationPolicy.isValid(request(reserved, implicit)))
   precondition(!DIMSEAssociationPolicy.isValid(request(reserved, [])))
  }
  // NUL or space after a UID, up to an even length or beyond, is not part of
  // it. Filling alone, before or inside the UID is still not a UID.
  for padding in [[UInt8(0)], [32], [0, 0, 0], [32, 32], [32, 0]] {
   precondition(DIMSEAssociationPolicy.isValid(answer([context(1, result: 0, item(0x40, implicit + padding))])))
   precondition(DIMSEAssociationPolicy.isValid(answer([accepted], application: Array("1.2.840.10008.3.1.1.1".utf8) + padding)))
   precondition(DIMSEAssociationPolicy.isValid(association(item(0x52, Array("1.2.3".utf8) + padding))))
   precondition(DIMSEAssociationPolicy.isValid(association(item(0x54, word(5 + padding.count) + Array("1.2.3".utf8) + padding + [1, 0]))))
   precondition(!DIMSEAssociationPolicy.isValid(answer([context(1, result: 0, item(0x40, padding))])))
   precondition(!DIMSEAssociationPolicy.isValid(answer([context(1, result: 0, item(0x40, padding + implicit))])))
   precondition(!DIMSEAssociationPolicy.isValid(answer([context(1, result: 0, item(0x40, Array("1.2".utf8) + padding + Array(".3".utf8)))])))
   precondition(!DIMSEAssociationPolicy.isValid(answer([context(1, result: 0, item(0x40, Array("1.2.".utf8) + padding))])))
  }
  precondition(DIMSEAssociationPolicy.isValid(answer([context(1, result: 0, item(0x40, Array(repeating: UInt8(49), count: 63) + [0]))])))
  precondition(!DIMSEAssociationPolicy.isValid(answer([context(1, result: 0, item(0x40, Array(repeating: UInt8(49), count: 64) + [0]))])))
  for other in [UInt8(9), 10, 13, 255] {
   precondition(!DIMSEAssociationPolicy.isValid(answer([context(1, result: 0, item(0x40, implicit + [other]))])))
  }
  print("PASS: a refused presentation context is not tested for its transfer syntax, an accepted one is, a UID may end in NUL or space, and a refusal names the item")
 }
}
'''
with tempfile.TemporaryDirectory(prefix='horos-association-policy-') as folder:
 p=Path(folder);(p/'Check.swift').write_text(driver)
 subprocess.run(['xcrun','swiftc','-O','-parse-as-library',str(policy),str(p/'Check.swift'),'-o',str(p/'check')],check=True)
 subprocess.run([str(p/'check')],check=True)
