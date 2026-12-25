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

public enum ReportExport: String, CaseIterable, Sendable {
    case csv, json, html

    private struct Row: Encodable {
        let studyUID: String
        let outcome: String
        let attempts: Int
        let sentInstances: Int
        let sentBytes: Int64
        let stage: String
        let problem: String
        let finishedAt: String
        let manifest: InstanceManifest?

        init(_ result: StudyResult) {
            studyUID = result.study.studyInstanceUID
            attempts = result.attempts
            sentBytes = result.sentBytes
            finishedAt = result.finishedAt.ISO8601Format()
            stage = result.failure?.stage.rawValue ?? ""
            problem = ((result.failure.map { [$0.message] } ?? []) + BackupReportFormatter.leftOut(of: result)).joined(separator: " ")
            manifest = result.manifest
            switch result.outcome {
            case .sent(let count): outcome = "sent"; sentInstances = count
            case .skipped(let reason): outcome = reason.rawValue; sentInstances = 0
            case .failed(let failure): outcome = "failed"; sentInstances = failure.sentInstances
            }
        }

        var columns: [String] {
            [studyUID, outcome, String(attempts), String(sentInstances), String(sentBytes), stage, problem, finishedAt]
        }
    }

    private struct Document: Encodable {
        let destination, status, startedAt, finishedAt: String
        let database: String?
        let stopReason: String?
        let total, unprocessed: Int
        let elapsedSeconds, sourceMBPerSecond: Double
        let studies: [Row]
    }

    public func data(for report: BackupReport) throws -> Data {
        let rows = report.results.map(Row.init)
        let elapsed = max(0, report.finishedAt.timeIntervalSince(report.startedAt))
        let bytes = rows.reduce(Int64(0)) { $0 + $1.sentBytes }
        let rate = Double(bytes) / max(0.001, elapsed) / 1_000_000
        let header = ["studyUID", "outcome", "attempts", "sentInstances", "sentBytes", "stage", "problem", "finishedAt"]
        switch self {
        case .json:
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            return try encoder.encode(Document(destination: report.destinationNodeID, status: report.status.rawValue,
                                               startedAt: report.startedAt.ISO8601Format(), finishedAt: report.finishedAt.ISO8601Format(),
                                               database: report.databaseName, stopReason: report.stopReason, total: report.totalStudies,
                                               unprocessed: report.notProcessedCount, elapsedSeconds: elapsed,
                                               sourceMBPerSecond: rate, studies: rows))
        case .csv:
            let columns = ["database", "destination", "status", "total", "unprocessed", "stopReason", "elapsedSeconds", "sourceMBPerSecond"] + header
            let prefix = [report.databaseName ?? "", report.destinationNodeID, report.status.rawValue, String(report.totalStudies),
                          String(report.notProcessedCount), report.stopReason ?? "", String(elapsed), String(rate)]
            var lines = [columns.joined(separator: ",")]
            for row in rows { lines.append((prefix + row.columns).map(Self.csvCell).joined(separator: ",")) }
            if rows.isEmpty { lines.append((prefix + Array(repeating: "", count: header.count)).map(Self.csvCell).joined(separator: ",")) }
            return Data((lines.joined(separator: "\r\n") + "\r\n").utf8)
        case .html:
            let title = Self.escape(L10n.string("report.heading"))
            let summary = BackupReportFormatter.text(for: report, destinationName: report.destinationNodeID)
                + "\n" + Throughput.summary(bytes: bytes, instances: rows.filter { $0.outcome == "sent" }.reduce(0) { $0 + $1.sentInstances },
                                          elapsed: elapsed)
            var page = """
            <!doctype html><meta charset="utf-8"><title>\(title)</title>
            <style>body{font:15px system-ui;margin:2em}table{border-collapse:collapse}td,th{padding:.5em;border:1px solid #aaa}
            pre{white-space:pre-wrap}tr:nth-child(even){background:#eef4fa}</style>
            <pre>\(Self.escape(summary))</pre><table><thead><tr>
            """
            page += header.map { "<th>" + Self.escape(L10n.string("export.\($0)")) + "</th>" }.joined()
            page += "</tr></thead><tbody>"
            for row in rows {
                page += "<tr>" + row.columns.map { "<td>" + Self.escape($0) + "</td>" }.joined() + "</tr>"
            }
            return Data((page + "</tbody></table>").utf8)
        }
    }

    private static func csvCell(_ text: String) -> String {
        let first = text.trimmingCharacters(in: .whitespacesAndNewlines).first
        let prefix = first.map { "=+-@".contains($0) } == true ? "'" : ""
        return "\"" + prefix + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}

public enum Throughput {
    /// Source bytes of successful sends, including time spent hashing and verifying.
    public static func summary(bytes: Int64, instances: Int, elapsed: TimeInterval) -> String {
        let seconds = max(0, elapsed)
        let rate = Double(bytes) / max(0.001, seconds) / 1_000_000
        return L10n.format("status.rate", instances, ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file),
                           rate, Duration.seconds(seconds).formatted(.time(pattern: .hourMinuteSecond)))
    }
}
