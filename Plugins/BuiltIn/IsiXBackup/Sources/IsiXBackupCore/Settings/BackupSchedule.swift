import Foundation

/// A daily automatic backup of all studies, at a time of the day.
public struct BackupSchedule: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    public var hour: Int
    public var minute: Int

    public init(isEnabled: Bool = false, hour: Int = 2, minute: Int = 0) {
        self.isEnabled = isEnabled
        self.hour = hour.clamped(to: 0...23)
        self.minute = minute.clamped(to: 0...59)
    }

    private enum CodingKeys: String, CodingKey { case isEnabled, hour, minute }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            isEnabled: try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false,
            hour: try container.decodeIfPresent(Int.self, forKey: .hour) ?? 2,
            minute: try container.decodeIfPresent(Int.self, forKey: .minute) ?? 0
        )
    }

    /// The first time strictly after `date` at `hour:minute` in `calendar`'s
    /// time zone; nil when the schedule is off.
    public func nextRun(after date: Date, calendar: Calendar = .current) -> Date? {
        guard isEnabled else { return nil }
        return calendar.nextDate(after: date, matching: DateComponents(hour: hour, minute: minute, second: 0),
                                 matchingPolicy: .nextTime, repeatedTimePolicy: .first, direction: .forward)
    }
}
