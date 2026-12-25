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

/// The studies in the database and the current batch. Several image rows can
/// describe one study, but a reused UID must not join two patients.
public struct CloudReportCatalog {
    private struct Patient {
        var id = ""
        var uid = ""
        var ambiguous = false
    }

    private var patients: [String: Patient] = [:]
    private var owners: [String: String] = [:]
    private var names: Set<String> = []

    public init() {}

    public mutating func add(studyUID: String, patientID: String, patientUID: String, patientName: String, instances: [String]) {
        guard !studyUID.isEmpty else { return }
        let id = patientID.trimmingCharacters(in: .whitespaces)
        var patient = patients[studyUID] ?? Patient()
        if !id.isEmpty {
            if !patient.id.isEmpty && patient.id != id { patient.ambiguous = true }
            patient.id = id
        }
        if !patientUID.isEmpty {
            if !patient.uid.isEmpty && !ImportMatching.isSamePatient(file: patientUID, study: patient.uid) {
                patient.ambiguous = true
            }
            patient.uid = patient.uid.isEmpty ? patientUID : min(patient.uid, patientUID)
        }
        patients[studyUID] = patient
        if !patientName.isEmpty { names.insert(patientName) }
        for instance in instances { Self.record(studyUID: studyUID, for: instance, in: &owners) }
    }

    /// An empty owner records a conflict. Removing the entry would let the
    /// next image with the same instance UID silently resolve that conflict.
    public static func record(studyUID: String, for instance: String, in owners: inout [String: String]) {
        if let previous = owners[instance], previous != studyUID {
            owners[instance] = ""
        } else {
            owners[instance] = studyUID
        }
    }

    public func contains(studyUID: String) -> Bool { patients[studyUID] != nil }

    public func contains(patientName: String) -> Bool {
        !patientName.isEmpty && names.contains {
            $0.compare(patientName, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
    }

    /// The report's own study takes precedence. A change of study requires
    /// agreement between the explicit references and the owners of the
    /// referenced images, including those already in the database.
    public func target(studyUID: String, patientID: String, referencedStudies: Set<String>,
                       referencedInstances: Set<String>, databaseOwners: [String: String]) -> (studyUID: String, patientUID: String)? {
        var target = studyUID
        if !contains(studyUID: studyUID) {
            var candidates = referencedStudies
            for instance in referencedInstances {
                let local = owners[instance]
                let stored = databaseOwners[instance]
                guard local != nil || stored != nil else { return nil }
                if let local { candidates.insert(local) }
                if let stored { candidates.insert(stored) }
            }
            guard candidates.count == 1, let only = candidates.first else { return nil }
            target = only
        }
        let id = patientID.trimmingCharacters(in: .whitespaces)
        guard let patient = patients[target], !patient.ambiguous,
              id.isEmpty || patient.id.isEmpty || id == patient.id else { return nil }
        return (target, patient.uid)
    }
}
