#!/usr/bin/env python3
"""Role selection is built per presentation context, and C-GET asks for SCP.

A C-GET carries its C-STORE sub-operations back over the same association, so the
requestor proposes the storage SOP classes with the SCP role; an SCP that sees no
role selection stores nothing and reports it. Horos asks for that role in
-addPresentationContext:abstractSyntax:.

constructSCUSCPRoles, in the DCMTK the project compiled before, built the
role selection sub-items with two flags declared once outside the loop and only
ever set. A context asking for SCU therefore left scuRole at 1 for every context
after it, so later SCP contexts went out as SCU/SCP - a different negotiation
from the one asked for, and one the standard gives a different meaning.

This compiles both the real requestor code and the real role construction, drives
the construction with contexts in orders that expose the carry-over, and checks
the encoded sub-items.

The contexts the requestor proposes are listed too, in the three forms of role
and for each preferred syntax: the storage classes as they were, and four
contexts more, with the video syntaxes alone, for the classes videos come in.

The listener of another copy of the application answers those contexts with the
profile it takes associations by: H.264 for the ones of video, so that such a
video has a context to come on, and for the others the syntax it always took.

A C-GET that asks for its videos again proposes the four classes alone, with a
context for each of the nine video syntaxes, in the three forms of role: the
listener accepts each in its syntax, so HEVC, MPEG-2 and every level of H.264
have a context.
"""
from pathlib import Path
from dcmtk_build import dcmtk_flags, dcmtk_source
import re
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
# The library source is the pinned original archive the recipe compiles; the
# driver includes the installed public headers through dcmtk_flags.
dcmtk = dcmtk_source()
failures = []

# --- what Horos asks for -----------------------------------------------------
# The query node reaches DCMTK through its adapter, which proposes the contexts.
source = (root / 'Horos/Sources/Adapters/DCMTK/IsiXDCMTKQueryRetrieveSCU.mm').read_text()
SIGNATURE = ('- (OFCondition)addPresentationContextsForAbstractSyntax:(const char *)abstractSyntax\n'
             '                                preferredTransferSyntax:(E_TransferSyntax)preferred\n{')
start = source.index(SIGNATURE)
requestor = source[start:source.index('\n}\n', start)]
# The storage contexts of a C-GET, and only those, are proposed as Storage SCP.
storage = re.search(r'if \(IsiXDCMTKIsGet\(abstractSyntax\)\) \{.*?\n    \}', requestor, re.S)
is_get = source[source.index('static BOOL IsiXDCMTKIsGet('):]
is_get = is_get[:is_get.index('\n}\n')]
if not storage:
    failures.append('the C-GET branch that adds the storage contexts is gone')
elif 'ASC_SC_ROLE_SCP' not in storage.group(0):
    failures.append('the C-GET storage contexts no longer ask for the Storage SCP role')
for model in ('UID_GETPatientRootQueryRetrieveInformationModel',
              'UID_GETStudyRootQueryRetrieveInformationModel',
              'UID_GETPatientStudyOnlyQueryRetrieveInformationModel'):
    if storage and model not in is_get:
        failures.append('%s does not reach the storage contexts' % model)
if requestor.count('ASC_SC_ROLE_SCP') != 1:
    failures.append('the role is proposed %d times, expected once'
                    % requestor.count('ASC_SC_ROLE_SCP'))

# --- how DCMTK encodes it ----------------------------------------------------
construct = (dcmtk / 'dcmnet/libsrc/dulconst.cc').read_text()
begin = construct.index('constructSCUSCPRoles(unsigned char type,',
                        construct.index('/* constructSCUSCPRoles'))
roles_source = construct[begin:construct.index('\n/* constructExtNeg', begin)]
begin = construct.index('constructSCUSCPSubItem(char *name,',
                        construct.index('/* constructSCUSCPSubItem'))
subitem_source = construct[begin:construct.index('\n/* streamSubItem', begin)]

code = r'''
#include <dcmtk/config/osconfig.h>
#include <dcmtk/ofstd/ofstd.h>
#define DCMNET_WARN(message) do {} while (0)
#include <dcmtk/dcmnet/lst.h>
#include <dcmtk/dcmnet/dul.h>
#include <dcmtk/dcmnet/dulstruc.h>
#include <cassert>
#include <cstdio>
#include <cstring>
#include <cstdlib>
static OFCondition constructSCUSCPSubItem(char *name, unsigned char type, unsigned char scuRole,
                       unsigned char scpRole, PRV_SCUSCPROLE * scuscpItem,
                       unsigned long *length);
static OFCondition
SUBITEM
static OFCondition
ROLES

// One presentation context per SOP class, in the order the caller added them.
struct Context { const char *uid; DUL_SC_ROLE role; };
static OFCondition build(const Context *contexts, int count, LST_HEAD **list, unsigned long *length){
 DUL_ASSOCIATESERVICEPARAMETERS params;
 memset(&params, 0, sizeof params);
 params.requestedPresentationContext = LST_Create();
 assert(params.requestedPresentationContext);
 for(int i=0;i<count;i++){
  DUL_PRESENTATIONCONTEXT *pc=(DUL_PRESENTATIONCONTEXT*)malloc(sizeof(DUL_PRESENTATIONCONTEXT));
  memset(pc,0,sizeof *pc);
  pc->presentationContextID=(unsigned char)(1+2*i);
  pc->proposedSCRole=contexts[i].role;
  pc->acceptedSCRole=contexts[i].role;
  strcpy(pc->abstractSyntax,contexts[i].uid);
  pc->proposedTransferSyntax=LST_Create();
  LST_Enqueue(&params.requestedPresentationContext,(LST_NODE*)pc);
 }
 *list=LST_Create();
 assert(*list);
 return constructSCUSCPRoles(DUL_TYPEASSOCIATERQ,&params,list,length);
}

static int failed=0;
static void check(const Context *contexts,int count,const char *what){
 LST_HEAD *list=NULL; unsigned long length=0;
 if(build(contexts,count,&list,&length).bad()){fprintf(stderr,"FAIL: %s: construction failed\n",what);failed=1;return;}
 int seen=0;
 PRV_SCUSCPROLE *item=(PRV_SCUSCPROLE*)LST_Head(&list);
 if(item) (void)LST_Position(&list,(LST_NODE*)item);
 while(item!=NULL){
  // The sub-items come out in the order the contexts went in, skipping the ones
  // that asked for no role at all.
  while(seen<count && contexts[seen].role==DUL_SC_ROLE_DEFAULT) seen++;
  if(seen>=count){fprintf(stderr,"FAIL: %s: more role items than contexts asked for one\n",what);failed=1;break;}
  const DUL_SC_ROLE wanted=contexts[seen].role;
  const unsigned char scu=(wanted==DUL_SC_ROLE_SCU||wanted==DUL_SC_ROLE_SCUSCP)?1:0;
  const unsigned char scp=(wanted==DUL_SC_ROLE_SCP||wanted==DUL_SC_ROLE_SCUSCP)?1:0;
  if(item->SCURole!=scu||item->SCPRole!=scp){
   fprintf(stderr,"FAIL: %s: %s went out as SCU=%d SCP=%d, expected SCU=%d SCP=%d\n",
           what,item->SOPClassUID,item->SCURole,item->SCPRole,scu,scp);failed=1;}
  if(strcmp(item->SOPClassUID,contexts[seen].uid)!=0){
   fprintf(stderr,"FAIL: %s: role item %d is for %s, expected %s\n",
           what,seen,item->SOPClassUID,contexts[seen].uid);failed=1;}
  if(item->type!=DUL_TYPESCUSCPROLE){fprintf(stderr,"FAIL: %s: sub-item type %d\n",what,item->type);failed=1;}
  if(item->length!=strlen(contexts[seen].uid)+4){
   fprintf(stderr,"FAIL: %s: sub-item length %d for a %zu character UID\n",
           what,item->length,strlen(contexts[seen].uid));failed=1;}
  seen++;
  item=(PRV_SCUSCPROLE*)LST_Next(&list);
 }
 while(seen<count && contexts[seen].role==DUL_SC_ROLE_DEFAULT) seen++;
 if(seen!=count){fprintf(stderr,"FAIL: %s: %d of %d contexts produced a role item\n",what,seen,count);failed=1;}
}

#define QR "1.2.840.10008.5.1.4.1.2.2.3"
#define CT "1.2.840.10008.5.1.4.1.1.2"
#define MR "1.2.840.10008.5.1.4.1.1.4"
#define US "1.2.840.10008.5.1.4.1.1.6.1"
#define USMF "1.2.840.10008.5.1.4.1.1.3.1"
int main(){
 // What a Horos C-GET builds: the query/retrieve context with no role, then
 // storage contexts as SCP.
 const Context cget[]={{QR,DUL_SC_ROLE_DEFAULT},{CT,DUL_SC_ROLE_SCP},{MR,DUL_SC_ROLE_SCP},
                       {US,DUL_SC_ROLE_SCP},{USMF,DUL_SC_ROLE_SCP}};
 check(cget,5,"a C-GET association");
 // An SCU context before SCP ones: scuRole used to stay 1 for all of them.
 const Context mixed[]={{CT,DUL_SC_ROLE_SCU},{MR,DUL_SC_ROLE_SCP},{US,DUL_SC_ROLE_SCP}};
 check(mixed,3,"SCU followed by SCP");
 // And the other way round, which used to leave scpRole at 1.
 const Context reverse[]={{CT,DUL_SC_ROLE_SCP},{MR,DUL_SC_ROLE_SCU},{US,DUL_SC_ROLE_SCU}};
 check(reverse,3,"SCP followed by SCU");
 // SCU/SCP sets both; nothing after it may inherit either.
 const Context both[]={{CT,DUL_SC_ROLE_SCUSCP},{MR,DUL_SC_ROLE_SCP},{US,DUL_SC_ROLE_SCU}};
 check(both,3,"SCU/SCP followed by single roles");
 // Contexts asking for no role produce no sub-item and disturb nothing.
 const Context sparse[]={{QR,DUL_SC_ROLE_DEFAULT},{CT,DUL_SC_ROLE_SCU},{MR,DUL_SC_ROLE_DEFAULT},
                         {US,DUL_SC_ROLE_SCP},{USMF,DUL_SC_ROLE_DEFAULT}};
 check(sparse,5,"roles separated by contexts without one");
 // No contexts at all is not an error.
 LST_HEAD *list=NULL; unsigned long length=1;
 const Context none[]={{QR,DUL_SC_ROLE_DEFAULT}};
 if(build(none,1,&list,&length).bad()||length!=0){fprintf(stderr,"FAIL: an association with no roles\n");failed=1;}
 if(failed) return 1;
 puts("PASS: role selection built per context across six orderings, including every "
      "combination that used to inherit a flag from the context before it");
 return 0;
}
'''.replace('SUBITEM', subitem_source).replace('ROLES', roles_source)

with tempfile.TemporaryDirectory(prefix='horos-cget-roles-') as directory:
    path = Path(directory)
    (path / 'test.cc').write_text(code)
    command = ['xcrun', 'clang++', '-std=c++14', '-fsanitize=address,undefined',
               '-fno-sanitize-recover=all',
               str(path / 'test.cc'), *dcmtk_flags('dcmnet'),
               '-o', str(path / 'test')]
    build = subprocess.run(command, capture_output=True, text=True)
    if build.returncode != 0:
        print(build.stderr[-3000:])
        failures.append('the role construction no longer compiles on its own')
    else:
        run = subprocess.run([str(path / 'test')], capture_output=True, text=True)
        print((run.stdout or run.stderr).strip())
        if run.returncode != 0:
            failures.append('role selection is not built per context')

        # A regression mutation removes the explicit reset added upstream.
        # It must fail the same cases, without depending on an old clone's history.
        before = roles_source.replace('                  scuRole = 0;', '').replace('                  scpRole = 0;', '')
        (path / 'before.cc').write_text(code.replace(roles_source, before))
        command[command.index(str(path / 'test.cc'))] = str(path / 'before.cc')
        command[-1] = str(path / 'before')
        mutation = subprocess.run(command, capture_output=True, text=True)
        if mutation.returncode != 0:
            failures.append('the flag carry-over mutation did not compile: ' + mutation.stderr[-700:])
        else:
            was = subprocess.run([str(path / 'before')], capture_output=True, text=True)
            if was.returncode == 0:
                failures.append('the role carry-over mutation escaped the regression test')

# --- the contexts a C-GET proposes -------------------------------------------
def taken(opening, ending='\n}\n'):
    """A declaration of the adapter, as it is, from `opening` to its end."""
    text = source[source.index(opening):]
    return text[:text.index(ending) + len(ending)]


proposal = ''.join((taken('static const std::vector<const char *> &IsiXDCMTKGetStorageSOPClasses()'),
                    taken('static const char *const IsiXDCMTKVideoStorageSOPClasses[]', '\n};\n'),
                    taken('static const char *IsiXDCMTKVideoTransferSyntaxes[]', '\n};\n'),
                    taken('static BOOL IsiXDCMTKIsGet(')))
proposal += requestor.replace(SIGNATURE, '\nstatic OFCondition propose(const char *abstractSyntax, E_TransferSyntax preferred)\n{') + '\n}\n'
# What the listener answers the contexts of a C-GET, or of a C-STORE, by.
listener = (root / 'Horos/Sources/Adapters/DCMTK/IsiXDCMTKQueryRetrieveSCP.mm').read_text()
first = listener.index('static const char *IsiXDCMTKIncomingAssociationProfile')
profile = listener[first:listener.index('\n}\n', listener.index('IsiXDCMTKConfigureIncomingAssociationProfile(', first)) + 3]
contexts_code = r"""
typedef bool BOOL;
#include "HorosDCMTKCompatibility.h"
#include <dcmtk/config/osconfig.h>
#include <dcmtk/ofstd/ofstd.h>
#include <dcmtk/dcmdata/dcuid.h>
#include <dcmtk/dcmdata/dcxfer.h>
#include <dcmtk/dcmnet/assoc.h>
#include <dcmtk/dcmnet/lst.h>
#include <dcmtk/dcmnet/dul.h>
#include <dcmtk/dcmnet/dulstruc.h>
#include <dcmtk/dcmnet/dcasccfg.h>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <algorithm>
#include <map>
#include <set>
#include <string>
#include <vector>
static OFCondition constructSCUSCPSubItem(char *name, unsigned char type, unsigned char scuRole,
                       unsigned char scpRole, PRV_SCUSCPROLE * scuscpItem,
                       unsigned long *length);
static OFCondition
SUBITEM
static OFCondition
ROLES
static T_ASC_Parameters *_parameters;
static long _getStorageRoles;
static int _lastGetStorageContext;
static bool _getsVideosAlone;
PROPOSAL
PROFILE
static int failed = 0;
static void check(bool good, const char *what, long form, int preferred)
{
    if (good) return;
    printf("FAIL: %s (form %ld, preferred syntax %d)\n", what, form, preferred);
    failed = 1;
}
/// The syntax the listener takes for each context proposed, "" when it refuses it.
static std::vector<std::string> answers(T_ASC_Parameters *parameters, E_TransferSyntax preferred)
{
    DcmAssociationConfiguration configuration;
    T_ASC_Association association = {};
    association.params = parameters;
    if (IsiXDCMTKConfigureIncomingAssociationProfile(configuration, preferred).bad()
        || configuration.evaluateAssociationParameters(IsiXDCMTKIncomingAssociationProfile, association).bad()) exit(2);
    std::vector<std::string> taken;
    for (int i = 0; i < ASC_countPresentationContexts(parameters); i++) {
        T_ASC_PresentationContext context;
        if (ASC_getPresentationContext(parameters, i, &context).bad()) exit(2);
        taken.push_back(context.resultReason == ASC_P_ACCEPTANCE ? context.acceptedTransferSyntax : "");
    }
    return taken;
}

/// Contexts of one syntax each and of several, as a C-STORE proposes them.
static void checkStores()
{
    std::vector<std::vector<const char *>> proposals;
    std::vector<std::string> expected;
    std::vector<const char *> images, videos;
    for (int value = EXS_JPEGProcess1; value <= EXS_HighThroughputJPEG2000; value++) {
        if (value == EXS_JPIPReferenced || value == EXS_JPIPReferencedDeflate) continue;
        const char *uid = DcmXfer((E_TransferSyntax)value).getXferID();
        auto &list = value >= EXS_MPEG2MainProfileAtMainLevel && value <= EXS_HEVCMain10ProfileLevel5_1 ? videos : images;
        list.insert(list.begin(), uid);
    }
    for (const char *uid : videos) { proposals.push_back({uid}); expected.push_back(uid); }
    proposals.push_back(images); expected.push_back(UID_JPEGProcess1TransferSyntax);
    proposals.push_back(videos); expected.push_back(UID_MPEG4HighProfileLevel4_1TransferSyntax);
    std::vector<const char *> both(videos);
    both.push_back(UID_JPEG2000TransferSyntax);
    both.push_back(DcmXfer(EXS_HighThroughputJPEG2000).getXferID());
    proposals.push_back(both); expected.push_back(UID_JPEG2000TransferSyntax);
    proposals.push_back({UID_HEVCMainProfileLevel5_1TransferSyntax, UID_MPEG2MainProfileAtMainLevelTransferSyntax});
    expected.push_back(UID_MPEG2MainProfileAtMainLevelTransferSyntax);
    T_ASC_Parameters *parameters = NULL;
    if (ASC_createAssociationParameters(&parameters, ASC_DEFAULTMAXPDU, 5).bad()) exit(2);
    for (size_t i = 0; i < proposals.size(); i++)
        if (ASC_addPresentationContext(parameters, 1 + 2 * (int)i, UID_VideoEndoscopicImageStorage, proposals[i].data(),
                                       (int)proposals[i].size()).bad()) exit(2);
    check(answers(parameters, EXS_LittleEndianExplicit) == expected, "a C-STORE is answered with another syntax", 0, EXS_LittleEndianExplicit);
    ASC_destroyAssociationParameters(&parameters);
}

int main()
{
    checkStores();
    const std::vector<std::string> videoClasses = {"1.2.840.10008.5.1.4.1.1.3.1", "1.2.840.10008.5.1.4.1.1.77.1.1.1",
        "1.2.840.10008.5.1.4.1.1.77.1.2.1", "1.2.840.10008.5.1.4.1.1.77.1.4.1"};
    std::set<std::string> videoSyntaxes;
    for (int last = 100; last <= 108; last++) videoSyntaxes.insert("1.2.840.10008.1.2.4." + std::to_string(last));
    std::vector<std::string> images;
    for (int i = 0; i < numberOfDcmLongSCUStorageSOPClassUIDs; i++)
        if (dcmLongSCUStorageSOPClassUIDs[i]) images.push_back(dcmLongSCUStorageSOPClassUIDs[i]);
    if (std::find(images.begin(), images.end(), UID_LabelMapSegmentationStorage) == images.end())
        images.push_back(UID_LabelMapSegmentationStorage);
    // What is proposed for each preferred syntax: how many, the first and the last.
    struct { E_TransferSyntax preferred; size_t count; const char *first, *last; } forms[] = {
        {EXS_LittleEndianExplicit, 10, UID_LittleEndianExplicitTransferSyntax, UID_MPEG2MainProfileAtMainLevelTransferSyntax},
        {EXS_LittleEndianImplicit, 1, UID_LittleEndianImplicitTransferSyntax, UID_LittleEndianImplicitTransferSyntax},
        {EXS_JPEG2000LosslessOnly, 4, UID_JPEG2000LosslessOnlyTransferSyntax, UID_BigEndianExplicitTransferSyntax},
        {EXS_RLELossless, 9, UID_RLELosslessTransferSyntax, UID_MPEG2MainProfileAtMainLevelTransferSyntax}};
    for (_getStorageRoles = 0; _getStorageRoles < 3; _getStorageRoles++) for (auto &form : forms) {
        const int preferred = form.preferred;
        _lastGetStorageContext = 0;
        if (ASC_createAssociationParameters(&_parameters, ASC_DEFAULTMAXPDU, 5).bad()) return 2;
        check(propose(UID_GETStudyRootQueryRetrieveInformationModel, form.preferred).good(), "the contexts are not all taken",
              _getStorageRoles, preferred);
        const int count = ASC_countPresentationContexts(_parameters);
        check(count == (int)(1 + images.size() + videoClasses.size()), "another number of contexts", _getStorageRoles, preferred);
        for (int i = 0; i < count; i++) {
            T_ASC_PresentationContext context;
            if (ASC_getPresentationContext(_parameters, i, &context).bad()) return 2;
            check(context.presentationContextID == 1 + 2 * i, "an identifier out of order", _getStorageRoles, preferred);
            const std::string proposed = context.abstractSyntax;
            if (i > (int)images.size()) {
                std::set<std::string> syntaxes;
                for (int s = 0; s < context.transferSyntaxCount; s++) syntaxes.insert(context.proposedTransferSyntaxes[s]);
                check(proposed == videoClasses[i - images.size() - 1] && syntaxes == videoSyntaxes && context.transferSyntaxCount == 9,
                      "a video context is not of its class with the video syntaxes alone", _getStorageRoles, preferred);
            } else {
                check(proposed == (i ? images[i - 1] : std::string(UID_GETStudyRootQueryRetrieveInformationModel)),
                      "a context that was there has another class", _getStorageRoles, preferred);
                check(context.transferSyntaxCount == form.count && !strcmp(context.proposedTransferSyntaxes[0], form.first)
                      && !strcmp(context.proposedTransferSyntaxes[form.count - 1], form.last),
                      "a context that was there has other syntaxes", _getStorageRoles, preferred);
            }
        }
        check(_lastGetStorageContext == 2 * count - 1 && _lastGetStorageContext <= 255,
              "the last identifier is not counted, or does not fit", _getStorageRoles, preferred);
        // On the wire: one item for each class, video classes included, or none.
        LST_HEAD *list = LST_Create();
        unsigned long length = 0;
        if (constructSCUSCPRoles(DUL_TYPEASSOCIATERQ, &_parameters->DULparams, &list, &length).bad()) return 2;
        std::map<std::string, int> items;
        PRV_SCUSCPROLE *item = (PRV_SCUSCPROLE *)LST_Head(&list);
        if (item) (void)LST_Position(&list, (LST_NODE *)item);
        for (; item; item = (PRV_SCUSCPROLE *)LST_Next(&list)) {
            items[item->SOPClassUID]++;
            check(item->SCPRole == 1 && item->SCURole == (_getStorageRoles == 1 ? 1 : 0), "an item with other roles", _getStorageRoles, preferred);
        }
        check(items.size() == (_getStorageRoles == 2 ? 0 : images.size()), "another number of role items", _getStorageRoles, preferred);
        for (auto &entry : items) check(entry.second == 1, "a class with two role items", _getStorageRoles, preferred);
        for (auto &video : videoClasses) check((items.count(video) == 1) == (_getStorageRoles != 2), "a video class without its role",
                                               _getStorageRoles, preferred);
        // The listener takes H.264 of each video context; of the others, the
        // syntax it prefers and then the uncompressed ones, as ever.
        for (E_TransferSyntax own : {EXS_LittleEndianExplicit, EXS_JPEG2000LosslessOnly}) {
            ASC_destroyAssociationParameters(&_parameters);
            if (ASC_createAssociationParameters(&_parameters, ASC_DEFAULTMAXPDU, 5).bad()
                || propose(UID_GETStudyRootQueryRetrieveInformationModel, form.preferred).bad()) return 2;
            const std::vector<std::string> taken = answers(_parameters, own);
            for (int i = 1; i < count; i++) {
                T_ASC_PresentationContext context;
                if (ASC_getPresentationContext(_parameters, i, &context).bad()) return 2;
                std::string wanted;
                if (i > (int)images.size()) wanted = UID_MPEG4HighProfileLevel4_1TransferSyntax;
                else for (const char *uid : {DcmXfer(own).getXferID(), UID_LittleEndianExplicitTransferSyntax,
                                             UID_BigEndianExplicitTransferSyntax, UID_LittleEndianImplicitTransferSyntax})
                    for (int s = 0; wanted.empty() && s < context.transferSyntaxCount; s++)
                        if (!strcmp(uid, context.proposedTransferSyntaxes[s])) wanted = uid;
                check(taken[i] == wanted, i > (int)images.size() ? "the listener does not take H.264 for a video context"
                      : "the listener takes another syntax for a context of images", _getStorageRoles, preferred);
            }
        }
        ASC_destroyAssociationParameters(&_parameters);
    }
    // The videos alone, each class in each syntax.
    _getsVideosAlone = true;
    for (_getStorageRoles = 0; _getStorageRoles < 3; _getStorageRoles++) {
        const int preferred = EXS_LittleEndianExplicit;
        _lastGetStorageContext = 0;
        if (ASC_createAssociationParameters(&_parameters, ASC_DEFAULTMAXPDU, 5).bad()) return 2;
        check(propose(UID_GETStudyRootQueryRetrieveInformationModel, EXS_LittleEndianExplicit).good(), "the video contexts are not all taken",
              _getStorageRoles, preferred);
        const int count = ASC_countPresentationContexts(_parameters);
        std::set<std::string> wanted, proposed;
        for (auto &videoClass : videoClasses) for (auto &syntax : videoSyntaxes) wanted.insert(videoClass + " " + syntax);
        std::vector<std::string> single(1);
        LST_HEAD *list = LST_Create();
        unsigned long length = 0;
        if (constructSCUSCPRoles(DUL_TYPEASSOCIATERQ, &_parameters->DULparams, &list, &length).bad()) return 2;
        check(LST_Count(&list) == (_getStorageRoles == 2 ? 0ul : videoClasses.size()), "not one role item for each video class", _getStorageRoles, preferred);
        for (int i = 1; i < count; i++) {
            T_ASC_PresentationContext context;
            if (ASC_getPresentationContext(_parameters, i, &context).bad()) return 2;
            check(context.presentationContextID == 1 + 2 * i && context.transferSyntaxCount == 1, "a video context of several syntaxes", _getStorageRoles, preferred);
            single.push_back(context.proposedTransferSyntaxes[0]);
            proposed.insert(std::string(context.abstractSyntax) + " " + context.proposedTransferSyntaxes[0]);
        }
        check(proposed == wanted && count == (int)wanted.size() + 1 && _lastGetStorageContext == 2 * count - 1,
              "not a context for each class and syntax of video", _getStorageRoles, preferred);
        std::vector<std::string> taken = answers(_parameters, EXS_JPEG2000LosslessOnly);
        taken[0] = "";
        check(taken == single, "the listener does not take each video context in its syntax", _getStorageRoles, preferred);
        ASC_destroyAssociationParameters(&_parameters);
    }
    if (failed) return 1;
    puts("PASS: a C-GET proposes the storage contexts it did and four of video, in the three forms of role");
    return 0;
}
""".replace('SUBITEM', subitem_source).replace('ROLES', roles_source).replace('PROPOSAL', proposal).replace('PROFILE\n', profile)
with tempfile.TemporaryDirectory(prefix='horos-cget-contexts-') as directory:
    path = Path(directory)
    (path / 'contexts.cc').write_text(contexts_code)
    built = subprocess.run(['xcrun', 'clang++', '-std=c++17', str(path / 'contexts.cc'), *dcmtk_flags('dcmnet'),
                            '-o', str(path / 'contexts')], capture_output=True, text=True)
    if built.returncode:
        print(built.stderr[-3000:])
        failures.append('the contexts of the adapter do not compile on their own')
    else:
        listed = subprocess.run([str(path / 'contexts')], capture_output=True, text=True)
        print((listed.stdout + listed.stderr).strip())
        if listed.returncode:
            failures.append('a C-GET does not propose the contexts expected')

for failure in failures:
    print('FAIL: %s' % failure)
if failures:
    sys.exit(1)
print('ok: the C-GET storage contexts ask for the Storage SCP role, and the role selection '
      'sub-items are built from each context alone; videos have contexts of their own, which the listener takes in H.264')
