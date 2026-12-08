import Foundation

/// Turns runs and failures into text for the window, the clipboard and the log.
///
/// Patient names never appear: a study is named by its description and date,
/// and by its Study Instance UID.
public enum BackupReportFormatter {
    /// A short name for a study: its description and date, or its UID.
    public static func title(of study: BackupStudy) -> String {
        var parts: [String] = []
        if let description = study.studyDescription?.trimmingCharacters(in: .whitespaces), !description.isEmpty {
            parts.append(description)
        }
        if let date = study.studyDate {
            parts.append(date.formatted(date: .numeric, time: .omitted))
        }
        return parts.isEmpty ? study.studyInstanceUID : parts.joined(separator: " – ")
    }

    public static func stageName(_ stage: BackupFailure.Stage) -> String {
        L10n.string("stage.\(stage.rawValue)")
    }

    /// `Stage: message (sent 3 of 5 files)`.
    public static func describe(_ failure: BackupFailure) -> String {
        var text = "\(stageName(failure.stage)): \(failure.message)"
        let files = failure.sentInstances + failure.failedInstances
        if failure.failedInstances > 0, files > 0 {
            text += " " + L10n.format("report.partialFiles", failure.sentInstances, files)
        }
        return text
    }

    /// The one-line summary of a finished run.
    public static func summary(of report: BackupReport) -> String {
        switch report.status {
        case .succeeded:
            L10n.format("status.succeeded", report.sentCount, report.skippedCount)
        case .finishedWithFailures:
            L10n.format("status.finishedWithFailures", report.sentCount, report.skippedCount, report.failures.count)
        case .cancelled:
            L10n.format("status.cancelled", report.results.count, report.totalStudies)
        case .stopped:
            L10n.format("status.stoppedEarly", report.stopReason ?? "")
        }
    }

    /// The whole report, one line per failed study, for the clipboard or a ticket.
    public static func text(for report: BackupReport, destinationName: String) -> String {
        let interval = DateInterval(start: report.startedAt, end: max(report.startedAt, report.finishedAt))
        var lines = [
            L10n.string("report.heading"),
            L10n.format("report.destination", destinationName),
            L10n.format("report.period",
                        report.startedAt.formatted(date: .abbreviated, time: .standard),
                        report.finishedAt.formatted(date: .abbreviated, time: .standard),
                        Duration.seconds(interval.duration).formatted(.time(pattern: .hourMinuteSecond))),
            summary(of: report),
            L10n.format("report.counts", report.totalStudies, report.sentCount, report.skippedCount,
                        report.failures.count, report.notProcessedCount)
        ]
        if !report.failures.isEmpty {
            lines.append("")
            lines.append(L10n.string("report.failures"))
            for result in report.failures {
                guard let failure = result.failure else { continue }
                lines.append(L10n.format("report.failureLine", title(of: result.study), result.study.studyInstanceUID,
                                         result.attempts, describe(failure)))
            }
        }
        return lines.joined(separator: "\n")
    }
}
