//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import AppKit

// Key-value coding read the former Objective-C class's instance variables by
// their names when no accessor had them (accessInstanceVariablesDirectly).
// The state is now in the holders: these keys read it there, as they read the
// instance variables (an outlet without loading the panels). The C arrays of
// the movie frames were never readable by key. Writing by key is left to the
// accessors and the nib's setters.

extension ViewerController {
    nonisolated public override func value(forUndefinedKey key: String) -> Any? {
        // The main thread can wait on a worker's lock. Only UI keys may dispatch to it.
        switch key {
        case "roiLock": return horos_roiLock
        case "processorsLock": return horos_processorsLock
        case "curMovieIndex": return horos_curMovieIndex
        case "maxMovieIndex": return maxMovieIndex()
        case "loadingThread": return loadingState.loadingThread
        case "windowWillClose": return loadingState.windowWillClose
        case "requestLoadingCancel": return loadingState.requestLoadingCancel
        case "postprocessed": return loadingState.postprocessed
        case "checkEverythingLoaded": return loadingState.checkEverythingLoaded
        case "convThread", "flipDataThread": return nil
        case "SavedUseFloatingThumbnailsList", "morphoFunctionPreviewApplied": return false
        default:
            guard let read = ViewerInterfaceField.reader(for: key) else { return super.value(forUndefinedKey: key) }
            return onMainActorSync { read(self) }
        }
    }
}

/// Identify the key without touching the viewer. Even a nil outlet is a
/// known field. Only the returned reader touches storage, on the same actor
/// as the nib setters, without loading panels or copying a mutable object.
private enum ViewerInterfaceField {
    typealias Reader = @MainActor @Sendable (ViewerController) -> Any?

    static func reader(for key: String) -> Reader? {
        switch key {
        case "openingScaleToFitRequested": return { $0._openingScaleToFitRequested }
        case "openingContentBoundsByPixels": return { $0._openingContentBoundsByPixels }
        case "toolbarPanel": return { $0._toolbarPanel }
        case "studyView": return { $0._studyView }
        case "seriesView": return { $0.horos_seriesView }
        case "previewMatrix": return { $0._previewMatrix }
        case "previewMatrixScrollView": return { $0._previewMatrixScrollView }
        case "previewRootView": return { $0._previewRootView }
        case "matrixPreviewBuilt": return { $0._matrixPreviewBuilt }
        case "highLighted": return { $0._highLighted }
        case "highLightedTimer": return { $0._highLightedTimer.wrappedValue }
        case "splitView": return { $0._splitView }
        case "splitViewAllocated": return { $0._splitViewAllocated }
        case "quicktimeWindow": return { $0._quicktimeWindow }
        case "quicktimeMode": return { $0._quicktimeMode }
        case "quicktimeInterval": return { $0._quicktimeInterval }
        case "quicktimeFrom": return { $0._quicktimeFrom }
        case "quicktimeTo": return { $0._quicktimeTo }
        case "quicktimeIntervalText": return { $0._quicktimeIntervalText }
        case "quicktimeFromText": return { $0._quicktimeFromText }
        case "quicktimeToText": return { $0._quicktimeToText }
        case "quicktimeNumber": return { $0._quicktimeNumber }
        case "quicktimeBox": return { $0._quicktimeBox }
        case "quicktimeAllViewers": return { $0._quicktimeAllViewers }
        case "imageView": return { $0.horos_imageView }
        case "windowsTiling": return { $0._windowsTiling }
        case "annotations": return { $0._annotations }
        case "seriesPopupView": return { $0._seriesPopupView }
        case "orientationView": return { $0._orientationView }
        case "orientationMatrix": return { $0._orientationMatrix }
        case "currentOrientationTool": return { $0._currentOrientationTool }
        case "originalOrientation": return { $0._originalOrientation }
        case "slider": return { $0._slider }
        case "speedSlider": return { $0._speedSlider }
        case "loopButton": return { $0._loopButton }
        case "speedView": return { $0._speedView }
        case "toolsView": return { $0._toolsView }
        case "WLWWView": return { $0._WLWWView }
        case "ReconstructionView": return { $0._ReconstructionView }
        case "ConvView": return { $0._ConvView }
        case "FusionView": return { $0._FusionView }
        case "BlendingView": return { $0._BlendingView }
        case "movieView": return { $0._movieView }
        case "serieView": return { $0._serieView }
        case "patientView": return { $0._patientView }
        case "keyImages": return { $0._keyImages }
        case "PagePad": return { $0._PagePad }
        case "RGBFactorsView": return { $0._RGBFactorsView }
        case "speedText": return { $0._speedText }
        case "wlwwPopup": return { $0._wlwwPopup }
        case "convPopup": return { $0._convPopup }
        case "clutPopup": return { $0._clutPopup }
        case "OpacityPopup": return { $0._OpacityPopup }
        case "OpacityPopupSet": return { $0._OpacityPopupSet }
        case "clutPopupSet": return { $0._clutPopupSet }
        case "convPopupSet": return { $0._convPopupSet }
        case "wlwwPopupSet": return { $0._wlwwPopupSet }
        case "seriesPopupMenu": return { $0._seriesPopupMenu }
        case "windowsTilingMenu": return { $0._windowsTilingMenu }
        case "seriesPopupContextualMenu": return { $0._seriesPopupContextualMenu }
        case "needsToBuildSeriesPopupMenu": return { $0._needsToBuildSeriesPopupMenu }
        case "needsToBuildSeriesMatrix": return { $0._needsToBuildSeriesMatrix }
        case "propagateSettingsView": return { $0._propagateSettingsView }
        case "subCtrlView": return { $0._subCtrlView }
        case "enableSubtraction": return { $0._enableSubtraction }
        case "subCtrlOnOff": return { $0._subCtrlOnOff }
        case "subCtrlMaskID": return { $0._subCtrlMaskID }
        case "subCtrlMinMax": return { $0._subCtrlMinMax }
        case "subCtrlMinMaxComputed": return { $0._subCtrlMinMaxComputed }
        case "subCtrlMaskText": return { $0._subCtrlMaskText }
        case "subCtrlOffset": return { $0._subCtrlOffset }
        case "sc1": return { $0._sc1 }
        case "sc2": return { $0._sc2 }
        case "sc3": return { $0._sc3 }
        case "sc4": return { $0._sc4 }
        case "sc5": return { $0._sc5 }
        case "sc6": return { $0._sc6 }
        case "sc7": return { $0._sc7 }
        case "sc8": return { $0._sc8 }
        case "sc9": return { $0._sc9 }
        case "subCtrlSum": return { $0._subCtrlSum }
        case "subCtrlPercent": return { $0._subCtrlPercent }
        case "subCtrlSharpenButton": return { $0._subCtrlSharpenButton }
        case "shutterOnOff": return { $0._shutterOnOff }
        case "shutterView": return { $0._shutterView }
        case "speedometer": return { $0._speedometer }
        case "statusValueToApply": return { $0._statusValueToApply }
        case "StatusView": return { $0._StatusView }
        case "CommentsField": return { $0._CommentsField }
        case "StatusPopup": return { $0._StatusPopup }
        case "CommentsWindow": return { $0._CommentsWindow }
        case "saveWindowsStateWindow": return { $0._saveWindowsStateWindow }
        case "CommentsEditField": return { $0._CommentsEditField }
        case "keyImageCheck": return { $0._keyImageCheck }
        case "ThickIntervalWindow": return { $0._ThickIntervalWindow }
        case "customInterval": return { $0._customInterval }
        case "customXSpacing": return { $0._customXSpacing }
        case "customYSpacing": return { $0._customYSpacing }
        case "customVectors": return { $0._customVectors }
        case "customOrigin": return { $0._customOrigin }
        case "setWLWWWindow": return { $0._setWLWWWindow }
        case "wlset": return { $0._wlset }
        case "fromset": return { $0._fromset }
        case "wwset": return { $0._wwset }
        case "toset": return { $0._toset }
        case "addWLWWWindow": return { $0._addWLWWWindow }
        case "newName": return { $0._newName }
        case "wl": return { $0._wl }
        case "ww": return { $0._ww }
        case "toolsMatrix": return { $0._toolsMatrix }
        case "roiSetPixWindow": return { $0._roiSetPixWindow }
        case "maxValueText": return { $0._maxValueText }
        case "minValueText": return { $0._minValueText }
        case "newValueText": return { $0._newValueText }
        case "InOutROI": return { $0._InOutROI }
        case "AllROIsRadio": return { $0._AllROIsRadio }
        case "newValueMatrix": return { $0._newValueMatrix }
        case "checkMaxValue": return { $0._checkMaxValue }
        case "checkMinValue": return { $0._checkMinValue }
        case "setROI4DSeries": return { $0._setROI4DSeries }
        case "blendingTypeWindow": return { $0._blendingTypeWindow }
        case "blendingTypeMultiply": return { $0._blendingTypeMultiply }
        case "blendingTypeSubtract": return { $0._blendingTypeSubtract }
        case "blendingTypeRGB": return { $0._blendingTypeRGB }
        case "blendingPlugins": return { $0._blendingPlugins }
        case "blendingResample": return { $0._blendingResample }
        case "roiPropaWindow": return { $0._roiPropaWindow }
        case "roiPropaMode": return { $0._roiPropaMode }
        case "roiPropaDim": return { $0._roiPropaDim }
        case "roiPropaCopy": return { $0._roiPropaCopy }
        case "roiPropaDest": return { $0._roiPropaDest }
        case "roiApplyWindow": return { $0._roiApplyWindow }
        case "roiApplyMatrix": return { $0._roiApplyMatrix }
        case "addConvWindow": return { $0._addConvWindow }
        case "convMatrix": return { $0._convMatrix }
        case "sizeMatrix": return { $0._sizeMatrix }
        case "matrixName": return { $0._matrixName }
        case "matrixNorm": return { $0._matrixNorm }
        case "addCLUTWindow": return { $0._addCLUTWindow }
        case "clutName": return { $0._clutName }
        case "clutView": return { $0._clutView }
        case "dcmExportWindow": return { $0._dcmExportWindow }
        case "dcmSelection": return { $0._dcmSelection }
        case "dcmFormat": return { $0._dcmFormat }
        case "dcmInterval": return { $0._dcmInterval }
        case "dcmFrom": return { $0._dcmFrom }
        case "dcmTo": return { $0._dcmTo }
        case "dcmIntervalText": return { $0._dcmIntervalText }
        case "dcmFromText": return { $0._dcmFromText }
        case "dcmToText": return { $0._dcmToText }
        case "dcmNumber": return { $0._dcmNumber }
        case "dcmBox": return { $0._dcmBox }
        case "dcmAllViewers": return { $0._dcmAllViewers }
        case "dcmSeriesName": return { $0._dcmSeriesName }
        case "imageExportWindow": return { $0._imageExportWindow }
        case "imageSelection": return { $0._imageSelection }
        case "imageFormat": return { $0._imageFormat }
        case "imageAllViewers": return { $0._imageAllViewers }
        case "displaySUVWindow": return { $0._displaySUVWindow }
        case "suvForm": return { $0._suvFormView }
        case "suvConversion": return { $0._suvConversion }
        case "editedRadiopharmaceuticalStartTime": return { $0._editedRadiopharmaceuticalStartDate }
        case "editedAcquisitionTime": return { $0._editedAcquisitionDate }
        case "injectionDateTime": return { $0._injectionDate }
        case "addOpacityWindow": return { $0._addOpacityWindow }
        case "OpacityName": return { $0._OpacityName }
        case "OpacityView": return { $0._OpacityView }
        case "movieTextSlide": return { $0._movieTextSlide }
        case "moviePlayStop": return { $0._moviePlayStop }
        case "movieRateSlider": return { $0._movieRateSlider }
        case "moviePosSlider": return { $0._moviePosSlider }
        case "blendingPopupMenu": return { $0._blendingPopupMenu }
        case "blendingPercentage": return { $0._blendingPercentage }
        case "blendingSlider": return { $0._blendingSlider }
        case "blendingController": return { $0._blendingController.wrappedValue }
        case "roiRenameName": return { $0._roiRenameName }
        case "roiRenameMatrix": return { $0._roiRenameMatrix }
        case "roiRenameWindow": return { $0._roiRenameWindow }
        case "curConvMenu": return { $0._curConvMenu as String? }
        case "curWLWWMenu": return { $0._curWLWWMenu as String? }
        case "curCLUTMenu": return { $0._curCLUTMenu as String? }
        case "backCurCLUTMenu": return { $0._backCurCLUTMenu as String? }
        case "curOpacityMenu": return { $0._curOpacityMenu as String? }
        case "stacksFusion": return { $0._stacksFusion }
        case "sliderFusion": return { $0._sliderFusion }
        case "activatedFusion": return { $0._activatedFusion }
        case "popFusion": return { $0._popFusion }
        case "popupRoi": return { $0._popupRoi }
        case "ReconstructionRoi": return { $0._ReconstructionRoi }
        case "buttonToolMatrix": return { $0._buttonToolMatrix }
        case "comparativesButton": return { $0._comparativesButton }
        case "flagListPODComparatives": return { $0._flagListPODComparatives }
        case "orientationVector": return { $0._orientationVector }
        case "toolbar": return { $0._toolbar }
        case "direction": return { $0._direction }
        case "factorPET2SUV": return { $0._factorPET2SUV }
        case "FullScreenOn": return { $0._FullScreenOn }
        case "FullScreenWindow": return { $0._FullScreenWindow.wrappedValue }
        case "StartingWindow": return { $0._StartingWindow.wrappedValue }
        case "contentView": return { $0._contentView.wrappedValue }
        case "timer": return { $0._timer.wrappedValue }
        case "movieTimer": return { $0._movieTimer.wrappedValue }
        case "lastTime": return { $0._lastTime }
        case "lastTimeFrame": return { $0._lastTimeFrame }
        case "lastMovieTime": return { $0._lastMovieTime }
        case "ROINamesArray": return { $0._ROINamesArray }
        case "thickSlab": return { $0._thickSlab.wrappedValue }
        case "exportDCM": return { $0._exportDCM }
        case "standardRect": return { $0._standardRect }
        case "brushROIFilterOptionsWindow": return { $0._brushROIFilterOptionsWindow }
        case "structuringElementRadiusSlider": return { $0._structuringElementRadiusSlider }
        case "structuringElementRadiusTextField": return { $0._structuringElementRadiusTextField }
        case "brushROIFilterOptionsAllWithSameName": return { $0._brushROIFilterOptionsAllWithSameName }
        case "brushROIFilterOptionsOKButton": return { $0._brushROIFilterOptionsOKButton }
        case "morphoFunction": return { $0._morphoFunction.wrappedValue }
        case "keyImagePopUpButton": return { $0._keyImagePopUpButton }
        case "displayOnlyKeyImages": return { $0._displayOnlyKeyImages }
        case "qt_to": return { $0._qt_to }
        case "qt_from": return { $0._qt_from }
        case "qt_interval": return { $0._qt_interval }
        case "qt_dimension": return { $0._qt_dimension }
        case "current_qt_interval": return { $0._current_qt_interval }
        case "qt_allViewers": return { $0._qt_allViewers }
        case "reportTemplatesView": return { $0._reportTemplatesView }
        case "reportTemplatesImageView": return { $0._reportTemplatesImageView }
        case "reportTemplatesListPopUpButton": return { $0._reportTemplatesListPopUpButton }
        case "printWindow": return { $0._printWindow }
        case "printSelection": return { $0._printSelection }
        case "printFormat": return { $0._printFormat }
        case "printInterval": return { $0._printInterval }
        case "printFrom": return { $0._printFrom }
        case "printTo": return { $0._printTo }
        case "printIntervalText": return { $0._printIntervalText }
        case "printFromText": return { $0._printFromText }
        case "printToText": return { $0._printToText }
        case "printBox": return { $0._printBox }
        case "printSettings": return { $0._printSettings }
        case "printLayout": return { $0._printLayout }
        case "printText": return { $0._printText }
        case "printPagesToPrint": return { $0._printPagesToPrint }
        case "undoQueue": return { $0._undoQueue }
        case "redoQueue": return { $0._redoQueue }
        case "titledGantry": return { $0._titledGantry }
        case "updateTilingViews": return { $0._updateTilingViews }
        case "titledGantryDegrees": return { $0._titledGantryDegrees }
        case "resampleRatio": return { $0._resampleRatio }
        case "registeredViewer": return { $0._registeredViewer.wrappedValue }
        case "blendedWindow": return { $0._blendedWindow }
        case "retainedToolbarItems": return { $0._retainedToolbarItems }
        case "nonVolumicDataWarningDisplayed": return { $0._nonVolumicDataWarningDisplayed }
        case "display12bitToolbarItemView": return { $0._display12bitToolbarItemView }
        case "display12bitToolbarItemMatrix": return { $0._display12bitToolbarItemMatrix }
        case "t12BitTimer": return { $0._t12BitTimer.wrappedValue }
        case "injectionTimeWindow": return { $0._injectionTimeWindow }
        case "isDataVolumicIn4DLevel": return { $0._isDataVolumicIn4DLevel }
        case "previousFullscreenColumns": return { $0._previousFullscreenColumns }
        case "previousFullscreenRows": return { $0._previousFullscreenRows }
        case "previousFullscreenCurImage": return { $0._previousFullscreenCurImage }
        case "previousFullscreenViewIndex": return { $0._previousFullscreenViewIndex }
        case "previousPropagate": return { $0._previousPropagate }
        case "previousScaledFit": return { $0._previousScaledFit }
        case "previousSliderStripHeight": return { $0._previousSliderStripHeight }
        case "previousFrameRect": return { $0._previousFrameRect }
        case "windowsStateName": return { $0._windowsStateName }
        case "computeInterval": return { $0._computeInterval }
        case "windowFrameToRestore": return { $0._windowFrameToRestore }
        case "scaleFitToRestore": return { $0._scaleFitToRestore }
        case "printSpoolDirectory": return { $0._printSpoolDirectory.wrappedValue }
        case "viewerView": return { $0._viewerView }
        default: return nil
        }
    }
}
