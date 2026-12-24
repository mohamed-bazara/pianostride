import Foundation
import GRDB
import MusicCore

/// The (only) user profile: ad name, sound name style and gamification level.
///
/// A line with a fixed ID 1 instead of UserDefaults: This way the profile ends up in the same backup, in the
/// same transaction (XP + attempt) and in the same observation as the rest of the progress.
public struct ProfileRecord: Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = TableName.profile
    public static let singletonID = 1

    public private(set) var id: Int = ProfileRecord.singletonID
    public var displayName: String?
    public var createdAt: Date
    /// German (C D E F G A H) or international (… A B).
    public var namingStyle: PitchNaming
    public var xp: Int
    public var level: Int
    /// Weekly goal: practice on so many days per week (1–7).
    public var weeklyGoalDays: Int
    /// Weekly streak: Number of consecutive weeks with the weekly goal achieved. (Weeks instead of days, so
    /// that a day off does not cause frustration.)
    public var streakWeeks: Int
    /// Available "Streak-Saver" for missed weeks.
    public var streakFreezes: Int
    /// Local calendar date of the last exercise.
    public var lastPracticeDate: CalendarDay?

    public init(displayName: String? = nil, createdAt: Date, namingStyle: PitchNaming = .standard,
                xp: Int = 0, level: Int = 1, weeklyGoalDays: Int = 3, streakWeeks: Int = 0,
                streakFreezes: Int = 0, lastPracticeDate: CalendarDay? = nil) {
        self.displayName = displayName
        self.createdAt = createdAt
        self.namingStyle = namingStyle
        self.xp = xp
        self.level = level
        self.weeklyGoalDays = weeklyGoalDays
        self.streakWeeks = streakWeeks
        self.streakFreezes = streakFreezes
        self.lastPracticeDate = lastPracticeDate
    }

    public enum Columns {
        public static let xp = Column(CodingKeys.xp)
        public static let level = Column(CodingKeys.level)
    }

    public func willSave(_ db: Database) throws {
        try Check.nonNegative(xp, "XP")
        try Check.nonNegative(level, "Level")
        try Check.range(weeklyGoalDays, 1...7, "Weekly goal (days)")
        try Check.nonNegative(streakWeeks, "Streak (weeks)")
        try Check.nonNegative(streakFreezes, "Streak protectors")
    }
}
