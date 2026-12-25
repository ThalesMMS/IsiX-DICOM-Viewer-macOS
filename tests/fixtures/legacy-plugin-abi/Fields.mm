//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#include <dlfcn.h>

// The legacy headers expose direct access to these fields. Each data symbol
// contains a byte offset into the real instance, including the inherited part.
// The observer must never supply a missing symbol or mask a host layout error.
using FrameLists = void *[500];
#define CPR_FIELDS(X) \
    X(CPRController, bottomTransverseView, bottomTransverseView, id) \
    X(CPRController, cprView, cprView, id) \
    X(CPRController, cprVolumeData, cprVolumeData, id) \
    X(CPRController, curvedPath, _curvedPath, id) \
    X(CPRController, curvedPathCreationMode, _curvedPathCreationMode, BOOL) \
    X(CPRController, displayInfo, _displayInfo, id) \
    X(CPRController, horizontalSplit1, horizontalSplit1, id) \
    X(CPRController, horizontalSplit2, horizontalSplit2, id) \
    X(CPRController, lowLOD, _lowLOD, BOOL) \
    X(CPRController, middleTransverseView, middleTransverseView, id) \
    X(CPRController, mprView1, mprView1, id) \
    X(CPRController, mprView2, mprView2, id) \
    X(CPRController, mprView3, mprView3, id) \
    X(CPRController, pixList, pixListStorage, FrameLists) \
    X(CPRController, popupRoi, popupRoi, id) \
    X(CPRController, qtFileArray, qtFileArray, id) \
    X(CPRController, quicktimeExportMode, quicktimeExportMode, BOOL) \
    X(CPRController, tbTools, tbTools, id) \
    X(CPRController, toolbar, toolbar, id) \
    X(CPRController, toolsMatrix, toolsMatrix, id) \
    X(CPRController, topTransverseView, topTransverseView, id) \
    X(CPRController, verticalSplit, verticalSplit, id) \
    X(CPRCurvedPath, _bezierPath, _bezierPath, id) \
    X(CPRCurvedPath, _nodes, nodeStorage, id) \
    X(CPRMPRDCMView, moveCenter, _moveCenter, BOOL) \
    X(CPRMPRDCMView, rotateLines, _rotateLines, BOOL) \
    X(CPRStraightenedView, _draggingTransverse, _draggingTransverse, BOOL) \
    X(CPRTransverseView, _curvedPath, _curvedPath, id) \
    X(CPRTransverseView, previousScale, previousScale, float) \
    X(CPRVolumeData, _floatBytes, _floatBytes, const float *) \
    X(ROIWindow, allWithSameName, allWithSameNameButton, id) \
    X(ROIWindow, comments, comments, id)

struct Field {
    const char *owner;
    const char *storage;
    size_t size;
    size_t alignment;
    const char *encoding;
    const char *symbol;
};

#define DESCRIBE(owner, sdk, storage, type) \
    {#owner, #storage, sizeof(type), alignof(type), @encode(type), "OBJC_IVAR_$_" #owner "." #sdk},
static const Field fields[] = { CPR_FIELDS(DESCRIBE) };
#undef DESCRIBE
#undef CPR_FIELDS

static bool matchesField(const Field &field)
{
    Class owner = objc_lookUpClass(field.owner);
    if (!owner) return false;
    Ivar ivar = class_getInstanceVariable(owner, field.storage);
    if (!ivar) return false;
    // Swift can leave the encoding empty for non-@objc stored properties.
    const char *encoding = ivar_getTypeEncoding(ivar);
    if (encoding && *encoding && *encoding != field.encoding[0]) return false;
    const ptrdiff_t offset = ivar_getOffset(ivar);
    if (offset <= 0 || offset > INT32_MAX || offset % field.alignment) return false;
    // Reject a Swift Array (one pointer) where clients index a C array inline.
    // A bounds check against the entire object alone misses the next field.
    size_t limit = class_getInstanceSize(owner);
    unsigned count = 0;
    Ivar *list = class_copyIvarList(owner, &count);
    bool declaredHere = false;
    for (unsigned i = 0; i < count; i++) {
        if (list[i] == ivar) declaredHere = true;
        const ptrdiff_t next = ivar_getOffset(list[i]);
        if (list[i] != ivar && next == offset) {
            free(list);
            return false;
        }
        if (next > offset && size_t(next) < limit) limit = size_t(next);
    }
    free(list);
    if (!declaredHere || size_t(offset) + field.size > limit) return false;
    auto *published = static_cast<const uintptr_t *>(dlsym(RTLD_MAIN_ONLY, field.symbol));
    return published && *published == uintptr_t(offset) && dlsym(RTLD_DEFAULT, field.symbol) == published;
}

// Call on the main thread and stop before loading the plugin on any error.
extern "C" bool IsiXVerifyLegacyFields(void)
{
    for (const Field &field : fields) {
        if (!matchesField(field)) {
            NSLog(@"Incompatible storage for %s.%s", field.owner, field.storage);
            return false;
        }
    }
    return true;
}
