//  Copyright (c) 2026 Thales Matheus M Santos (ThalesMMS)
//
//  This file is free software: you can redistribute it and/or modify it under the
//  terms of the GNU Lesser General Public License as published by the Free
//  Software Foundation, version 3 of the License.
//
//  It is distributed in the hope that it will be useful, but WITHOUT ANY
//  WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR
//  A PARTICULAR PURPOSE. See the GNU Lesser General Public License for details.

import Foundation
import Testing
import IsiXDICOMFile

/// The identifiers of the files that are not DICOM, which come from their names.
@Suite struct ImportFormatsTests {
    private func identifiers(_ name: String, in folder: String?) -> ImportFormats.NameIdentifiers {
        ImportFormats.identifiers(ofName: (name as NSString).deletingPathExtension as NSString, fullName: name, folderKey: folder)
    }

    @Test(arguments: ["1.jpg", "laudo.pdf", "IMG_0001.jpg", "12345.png"])
    func filesOfTheSameNameInTwoFoldersAreTwoStudies(name: String) {
        let one = identifiers(name, in: "aaaa"), other = identifiers(name, in: "bbbb")
        #expect(one.sopUID != other.sopUID && one.seriesID != other.seriesID && one.studyID != other.studyID)
        #expect(one == identifiers(name, in: "aaaa"), "the same file, read again")
    }

    @Test func aNumberedSequenceOfOneFolderIsOneSeries() {
        for stem in ["scan00", ""] {
            let files = (1...5).map { identifiers("\(stem)\($0).jpg", in: "aaaa") }
            #expect(Set(files.map(\.seriesID)).count == 1 && Set(files.map(\.studyID)).count == 1)
            #expect(Set(files.map(\.sopUID)).count == 5)
            #expect(files.allSatisfy { !$0.studyID.isEmpty && !$0.seriesID.isEmpty })
        }
        #expect(identifiers("scan001.jpg", in: "aaaa").imageID == "001")
        #expect(identifiers("scan001.jpg", in: "aaaa").sopUID != identifiers("scan001.png", in: "aaaa").sopUID, "two files of one folder")
        #expect(identifiers("a.png", in: "aaaa").studyID != identifiers("b.png", in: "aaaa").studyID)
    }

    /// The database packs an instance UID as digits and dots, two a byte.
    @Test func theInstanceIdentifierIsAUID() {
        for name in ["1.jpg", "laudo.pdf", "ação.png"] {
            let uid = ImportFormats.instanceIdentifier(name, folderKey: "aaaa")
            #expect(uid.utf8.count <= 64 && uid.hasPrefix("2.25.") && uid.utf8.allSatisfy { $0 == 0x2E || (0x30...0x39).contains($0) })
        }
    }

    @Test func aFileWithoutAFolderKeepsTheIdentifiersItHad() {
        let numbered = identifiers("scan001.jpg", in: nil), named = identifiers("laudo.pdf", in: nil)
        #expect(numbered.imageID == "001" && numbered.sopUID == "scan001" && numbered.seriesID == "scan" && numbered.studyID == "scan")
        #expect(named.imageID == "laudo.pdf" && named.sopUID == "laudo.pdf" && named.studyID == "laudo.pdf")
    }

    @Test func aVolumeIsCalledAsItArrivedAndIdentifiedAsItIsStored() {
        let nifti = ImportFormats.VolumeNames(storedName: "3.nii", pathKey: "00112233aabbccdd", arrivedAs: "ball.nii")
        #expect(nifti.title == "ball.nii" && nifti.patientName == "ball.nii")
        // Those of the volumes already in a database: a rebuild finds each again.
        #expect(nifti.patientID == "3.nii" && nifti.studyID == "3.nii-00112233aabbccdd")
        #expect(nifti.seriesID == "3-00112233aabbccdd" && nifti.imageID == nifti.studyID)

        // An Analyze header may name the patient; the pair keeps its name all the same.
        let named = ImportFormats.VolumeNames(storedName: "4.hdr", pathKey: "00112233aabbccdd", arrivedAs: "scan.hdr", datasetName: "SUBJ01")
        #expect(named.title == "scan.hdr" && named.patientName == "SUBJ01" && named.patientID == "SUBJ01")
        #expect(named.studyID == "SUBJ01-00112233aabbccdd" && named.seriesID == "4-00112233aabbccdd" && named.imageID == named.studyID)
        for blank in ["", " "] {
            let pair = ImportFormats.VolumeNames(storedName: "4.hdr", pathKey: "00112233aabbccdd", arrivedAs: "scan.hdr", datasetName: blank)
            #expect(pair.title == "scan.hdr" && pair.patientName == "scan.hdr" && pair.studyID == blank + "-00112233aabbccdd")
        }
    }

    @Test func volumesOfTheSameNameInTwoFoldersAreTwoStudies() {
        for dataset in [nil, "SUBJ01"] {
            // Copied into the data folder, and read where they are.
            for stored in [["3.nii", "4.nii"], ["brain.nii", "brain.nii"]] {
                let one = ImportFormats.VolumeNames(storedName: stored[0], pathKey: "00112233aabbccdd", arrivedAs: "brain.nii", datasetName: dataset)
                let other = ImportFormats.VolumeNames(storedName: stored[1], pathKey: "ddccbbaa33221100", arrivedAs: "brain.nii", datasetName: dataset)
                #expect(one.title == other.title && one.studyID != other.studyID && one.seriesID != other.seriesID && one.imageID != other.imageID)
            }
        }
    }

    @Test func theFormatsIdentifiedByName() {
        for name in ["jpg", "PDF", "tif", "MOV", "pic", "lsm"] { #expect(ImportFormats.isIdentifiedByName(name)) }
        for name in ["", "dcm", "nii", "hdr", "txt"] { #expect(!ImportFormats.isIdentifiedByName(name)) }
    }

    @Test func theFormatsASharedDatabaseTakesFromAClient() {
        for name in ["jpg", "PDF", "tif", "mov", "NII"] { #expect(ImportFormats.isTakenFromClient(name)) }
        // The first is DICOM, which comes without a name; the rest are never read.
        for name in ["", "dcm", "hdr", "img", "sql", "plist", "gz"] { #expect(!ImportFormats.isTakenFromClient(name)) }
    }
}
