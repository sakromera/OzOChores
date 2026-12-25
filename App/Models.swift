import CryptoKit
import Foundation
import ImageIO

struct Household: Equatable, Codable, Sendable {
    let id: String
    let name: String
    let currency: String
    let digits: Int
    let timeZone: String
    let createdAt: Date
    let adminUid: String
    var rules: HouseholdRules

    init(
        id: String = "household",
        name: String,
        currency: String,
        digits: Int,
        timeZone: String,
        createdAt: Date,
        adminUid: String = "",
        rules: HouseholdRules = HouseholdRules()
    ) {
        self.id = id
        self.name = name
        self.currency = currency
        self.digits = digits
        self.timeZone = timeZone
        self.createdAt = createdAt
        self.adminUid = adminUid
        self.rules = rules
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        currency = try c.decode(String.self, forKey: .currency)
        digits = try c.decode(Int.self, forKey: .digits)
        timeZone = try c.decode(String.self, forKey: .timeZone)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        adminUid = try c.decode(String.self, forKey: .adminUid)
        rules = try c.decodeIfPresent(HouseholdRules.self, forKey: .rules) ?? HouseholdRules()
    }

    var zone: TimeZone? { TimeZone(identifier: timeZone) }

    /// Stable per-household fingerprint distinguishing different household instances even when CloudKit uses the same zone name.
    var instanceKey: String {
        let ms = Int64((createdAt.timeIntervalSince1970 * 1_000).rounded(.down))
        return String(DomainValidation.sha256Hex(Data("\(id)|\(adminUid)|\(ms)".utf8)).prefix(24))
    }

    /// Whether both are the same household rather than one deleted and created again. The creation time can lose a
    /// fraction of a second on its way through iCloud, so it only has to be close.
    func isSameHousehold(as other: Household) -> Bool {
        id == other.id && adminUid == other.adminUid && abs(createdAt.timeIntervalSince(other.createdAt)) < 1
    }

    var localizedTimeZoneName: String {
        guard let zone else { return timeZone }
        return zone.localizedName(for: .generic, locale: .current) ?? timeZone.replacingOccurrences(of: "_", with: " ")
    }

    /// Start of the household's creation day in its own time zone so members can log morning chores on setup day.
    var earliestCompletionDate: Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone ?? .gmt
        return calendar.startOfDay(for: createdAt)
    }

    func dayKey(for date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone ?? .gmt
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    func dayLabel(for date: Date, relativeTo now: Date = Date()) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone ?? .gmt
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        let formatter = DateFormatter()
        formatter.timeZone = calendar.timeZone
        formatter.setLocalizedDateFormatFromTemplate("EEEMMMd")
        return formatter.string(from: date)
    }

    /// "Yesterday, Wed, Tue". Only for the last week, because it leaves out the date.
    func dayNames(_ days: [Date], relativeTo now: Date = Date()) -> String {
        days.map { day in
            let label = dayLabel(for: day, relativeTo: now)
            return ["Today", "Yesterday"].contains(label)
                ? label
                : day.formatted(Date.FormatStyle(timeZone: zone ?? .gmt).weekday(.abbreviated))
        }
        .joined(separator: ", ")
    }

    /// Recent calendar days (newest first, up to `maxDays`) that can still be submitted: on or after household creation,
    /// within the family's late-submission limit, and in unlocked weeks.
    func recentOpenDays(endingAt now: Date, maxDays: Int = 7, lockedWeeks: Set<String> = []) -> [Date] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone ?? .gmt
        let todayStart = calendar.startOfDay(for: now)
        var days: [Date] = []
        let dayCount = min(maxDays, rules.lateSubmissionDays.map { $0 + 1 } ?? maxDays)
        for offset in 0..<dayCount {
            guard let dayStart = calendar.date(byAdding: .day, value: -offset, to: todayStart) else { continue }
            guard dayStart >= earliestCompletionDate else { break }
            let probe = calendar.date(byAdding: .hour, value: 12, to: dayStart) ?? dayStart
            let weekKey = week(containing: probe)
            if !lockedWeeks.contains(weekKey) {
                days.append(probe)
            }
        }
        return days
    }

    /// Day weeks start on at `date` (1 = Sunday … 7 = Saturday).
    func weekStartDay(on date: Date) -> Int {
        rules.weekStartDay(on: dayKey(for: date))
    }

    static func weekdayName(_ weekday: Int) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = .current
        return calendar.standaloneWeekdaySymbols[weekday - 1]
    }

    /// Key of the reward week containing `date`: the "YYYY-MM-DD" of its first day.
    func week(containing date: Date) -> String {
        rules.week(containing: dayKey(for: date))
    }

    /// Applies an admin's edits on top of the current rules, so two admins changing different rules both keep their change.
    func rules(applying changes: [HouseholdRuleChange], now: Date = Date()) throws -> HouseholdRules {
        var updated = rules
        for change in changes {
            switch change {
            case .maxPhotosPerSide(let count) where HouseholdRules.photosPerSideRange.contains(count):
                updated.maxPhotosPerSide = count
            case .photoGapWarningHours(let hours) where (0...72).contains(hours):
                updated.photoGapWarningHours = hours
            case .lateSubmissionDays(let days) where (0...90).contains(days ?? 0):
                updated.lateSubmissionDays = days
            case .requireRejectionComment(let required):
                updated.requireRejectionComment = required
            case .largeRewardMultiplier(let multiplier) where multiplier == 0 || (2...100).contains(multiplier):
                updated.largeRewardMultiplier = multiplier
            case .weekStartDay(let weekday) where (1...7).contains(weekday):
                updated.scheduleWeekStart(weekday, today: dayKey(for: now))
            case .quickFinishMinutes(let minutes) where (0...60).contains(minutes):
                updated.quickFinishMinutes = minutes
            default:
                throw AppError.validation("That house rule value isn’t supported.")
            }
        }
        return updated
    }

    /// Midnight at the start of a "YYYY-MM-DD" day in the household's time zone.
    func date(fromDayKey key: String) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone ?? .gmt
        return DayKey.components(key).flatMap(calendar.date(from:))
    }

    /// Formats a "YYYY-MM-DD" week key as a human-readable range like "Dec 20 – Dec 26".
    func weekRangeLabel(for weekKey: String) -> String {
        guard let start = date(fromDayKey: weekKey), let end = date(fromDayKey: rules.lastDay(ofWeek: weekKey)) else {
            return "Week of \(weekKey)"
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone ?? .gmt
        let startFmt = DateFormatter()
        startFmt.timeZone = calendar.timeZone
        startFmt.setLocalizedDateFormatFromTemplate("MMMd")
        let endFmt = DateFormatter()
        endFmt.timeZone = calendar.timeZone
        let sameMonth = calendar.component(.month, from: start) == calendar.component(.month, from: end)
        let sameYear = calendar.component(.year, from: start) == calendar.component(.year, from: Date())
        if sameMonth {
            endFmt.setLocalizedDateFormatFromTemplate(sameYear ? "d" : "dy")
        } else {
            endFmt.setLocalizedDateFormatFromTemplate(sameYear ? "MMMd" : "MMMdy")
        }
        return "\(startFmt.string(from: start)) – \(endFmt.string(from: end))"
    }

    var scale: Decimal {
        (0..<digits).reduce(Decimal(1)) { result, _ in result * 10 }
    }

    func money(_ minor: Int) -> String {
        (Decimal(minor) / scale).formatted(.currency(code: currency).precision(.fractionLength(digits)))
    }

    func signedMoney(_ minor: Int) -> String {
        if minor > 0 { return "+\(money(minor))" }
        if minor < 0 { return "-\(money(-minor))" }
        return money(0)
    }

    func minorUnits(_ input: String, locale: Locale = .current) throws -> Int {
        let pieces = input.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: locale.decimalSeparator ?? ".")
        let fraction = pieces.count == 2 ? pieces[1] : ""
        let characters = pieces.joined()
        let numbers = characters.compactMap { character -> Int? in
            guard character.unicodeScalars.count == 1,
                  character.unicodeScalars.first?.properties.numericType == .decimal else { return nil }
            return character.wholeNumberValue
        }
        guard pieces.count <= 2, !numbers.isEmpty, numbers.count == characters.count else {
            throw AppError.validation("Enter a valid reward amount without thousands separators.")
        }
        guard fraction.count <= digits else {
            throw AppError.validation("Use at most \(digits) decimal places for \(currency).")
        }
        let minor = numbers.map(String.init).joined() + String(repeating: "0", count: digits - fraction.count)
        guard let units = Int(minor), (1...DomainValidation.maxChoreMinor).contains(units) else {
            throw AppError.validation("Enter a reward greater than zero and within the allowed limit.")
        }
        return units
    }

    /// Parses a non-negative amount (allowing 0) for review-time reward overrides.
    func nonNegativeMinorUnits(_ input: String, locale: Locale = .current) throws -> Int {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw AppError.validation("Enter a reward amount (0 or greater).")
        }
        if trimmed.hasPrefix("-") {
            throw AppError.validation("A reward can’t be negative. Use Bonus or deduction instead.")
        }
        let pieces = trimmed.components(separatedBy: locale.decimalSeparator ?? ".")
        let fraction = pieces.count == 2 ? pieces[1] : ""
        let characters = pieces.joined()
        let numbers = characters.compactMap { character -> Int? in
            guard character.unicodeScalars.count == 1,
                  character.unicodeScalars.first?.properties.numericType == .decimal else { return nil }
            return character.wholeNumberValue
        }
        guard pieces.count <= 2, !numbers.isEmpty, numbers.count == characters.count else {
            throw AppError.validation("Enter a valid number without thousands separators.")
        }
        guard fraction.count <= digits else {
            throw AppError.validation("Use at most \(digits) decimal places for \(currency).")
        }
        let minor = numbers.map(String.init).joined() + String(repeating: "0", count: digits - fraction.count)
        guard let units = Int(minor), (0...DomainValidation.maxChoreMinor).contains(units) else {
            throw AppError.validation("Enter a reward between 0 and the allowed limit.")
        }
        return units
    }

    func signedMinorUnits(_ input: String, locale: Locale = .current) throws -> Int {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw AppError.validation("Enter a reward amount.")
        }
        let isNegative: Bool
        let magnitudeInput: String
        if trimmed.hasPrefix("-") || trimmed.hasPrefix("\u{2212}") {
            isNegative = true
            magnitudeInput = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
        } else if trimmed.hasPrefix("+") {
            isNegative = false
            magnitudeInput = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            isNegative = false
            magnitudeInput = trimmed
        }
        guard !magnitudeInput.isEmpty,
              !magnitudeInput.hasPrefix("+"),
              !magnitudeInput.hasPrefix("-"),
              !magnitudeInput.hasPrefix("\u{2212}") else {
            throw AppError.validation("Enter a valid non-zero reward amount.")
        }
        let magnitude = try minorUnits(magnitudeInput, locale: locale)
        return isNegative ? -magnitude : magnitude
    }

    static func currencyDigits(for code: String) throws -> Int {
        guard Locale.commonISOCurrencyCodes.contains(code) else {
            throw AppError.validation("Choose a supported currency.")
        }
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = code
        formatter.locale = Locale(identifier: "en_US_POSIX")
        let digits = formatter.maximumFractionDigits
        guard (0...4).contains(digits) else {
            throw AppError.validation("This currency is not supported.")
        }
        return digits
    }
}

/// Family-wide policies an admin can change in Settings → House rules. The defaults are the app's original fixed rules.
struct HouseholdRules: Equatable, Codable, Sendable {
    static let photosPerSideRange = 1...4

    var maxPhotosPerSide = 2
    /// Hours between Before and After photos before the member sees a warning; 0 turns it off.
    var photoGapWarningHours = 3
    /// Days after doing a chore that it can still be submitted; nil allows any day in an unpaid week.
    var lateSubmissionDays: Int?
    var requireRejectionComment = false
    /// Granting more than this many times the usual reward asks the admin to confirm; 0 turns it off.
    var largeRewardMultiplier = 3
    /// Chores finished faster than this are pointed out to parents; 0 turns it off. Nil until a parent sets it, because
    /// it used to be saved on each phone.
    var quickFinishMinutes: Int?
    /// Every change of the day weeks start on, oldest first. Weeks start on Sunday before the first change.
    var weekStarts: [WeekStart] = []

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = HouseholdRules()
        maxPhotosPerSide = try c.decodeIfPresent(Int.self, forKey: .maxPhotosPerSide) ?? defaults.maxPhotosPerSide
        photoGapWarningHours = try c.decodeIfPresent(Int.self, forKey: .photoGapWarningHours) ?? defaults.photoGapWarningHours
        lateSubmissionDays = try c.decodeIfPresent(Int.self, forKey: .lateSubmissionDays)
        requireRejectionComment = try c.decodeIfPresent(Bool.self, forKey: .requireRejectionComment) ?? defaults.requireRejectionComment
        largeRewardMultiplier = try c.decodeIfPresent(Int.self, forKey: .largeRewardMultiplier) ?? defaults.largeRewardMultiplier
        quickFinishMinutes = try c.decodeIfPresent(Int.self, forKey: .quickFinishMinutes)
        weekStarts = try c.decodeIfPresent([WeekStart].self, forKey: .weekStarts) ?? defaults.weekStarts
    }

    /// Unreadable rules fall back to the defaults so they can never lock a family out of its household.
    init(json: String?) {
        self = json.flatMap { try? JSONDecoder().decode(HouseholdRules.self, from: Data($0.utf8)) } ?? HouseholdRules()
    }

    func json() throws -> String {
        String(decoding: try JSONEncoder().encode(self), as: UTF8.self)
    }

    var lateSubmissionLimitText: String? {
        guard let days = lateSubmissionDays else { return nil }
        if days == 0 { return "Chores must be sent on the day they’re done." }
        return "Chores must be sent within \(days) day\(days == 1 ? "" : "s") of being done."
    }

    func isLongPhotoGap(before: Date, after: Date) -> Bool {
        photoGapWarningHours > 0 && after.timeIntervalSince(before) > TimeInterval(photoGapWarningHours * 3600)
    }

    func isLargeReward(_ amountMinor: Int, usualMinor: Int) -> Bool {
        largeRewardMultiplier > 0 && usualMinor > 0 && amountMinor > usualMinor * largeRewardMultiplier
    }
}

/// Reward weeks, worked out on "YYYY-MM-DD" day keys.
extension HouseholdRules {
    /// Shortest week a change of start day may create; fewer leftover days join the week before them.
    private static let shortestWeek = 4

    /// The day weeks start on once every scheduled change has begun (1 = Sunday … 7 = Saturday).
    var latestWeekStartDay: Int { weekStarts.last?.weekday ?? 1 }

    func weekStartDay(on day: String) -> Int {
        weekStarts.last { $0.from <= day }?.weekday ?? 1
    }

    /// First day of the week containing `day`.
    func week(containing day: String) -> String {
        let start = DayKey.adding(-((DayKey.weekday(of: day) - weekStartDay(on: day) + 7) % 7), to: day)
        if let next = weekStarts.first(where: { $0.from > day }),
           DayKey.days(from: start, to: next.from) < Self.shortestWeek {
            return DayKey.adding(-7, to: start)
        }
        return start
    }

    /// Last day of the week that starts on `week`. Only the week right before a new start day isn't 7 days long.
    func lastDay(ofWeek week: String) -> String {
        if let next = weekStarts.first(where: { $0.from > week }),
           DayKey.days(from: week, to: next.from) < 7 + Self.shortestWeek {
            return DayKey.adding(-1, to: next.from)
        }
        return DayKey.adding(6, to: week)
    }

    /// Schedules weeks to start on `weekday`. Days up to and including tomorrow never move to another week, so past and
    /// paid weeks keep their dates even if the save lands after midnight. The week before the change lasts 4 to 10 days.
    mutating func scheduleWeekStart(_ weekday: Int, today: String) {
        let settled = DayKey.adding(1, to: today)
        let upcoming = weekStarts.first { $0.from > settled }
        var updated = self
        updated.weekStarts.removeAll { $0.from > settled }
        // Upcoming changes are replaced, except one that the current week was already extended for.
        if let upcoming, updated.week(containing: settled) != week(containing: settled) {
            updated.weekStarts.append(upcoming)
        }
        if weekday != updated.latestWeekStartDay {
            let lastStart = max(updated.week(containing: settled), updated.weekStarts.last?.from ?? "")
            let nextStart = DayKey.adding(7, to: lastStart)
            let daysEarly = (DayKey.weekday(of: nextStart) - weekday + 7) % 7
            var from = DayKey.adding(-daysEarly, to: nextStart)
            if 7 - daysEarly < Self.shortestWeek || from <= settled {
                from = DayKey.adding(7, to: from)
            }
            updated.weekStarts.append(WeekStart(from: from, weekday: weekday))
        }
        self = updated
    }
}

struct WeekStart: Equatable, Codable, Sendable {
    /// "YYYY-MM-DD" of the first week that starts on `weekday`.
    let from: String
    /// 1 = Sunday … 7 = Saturday, as in `Calendar`.
    let weekday: Int
}

/// A single edited rule. Admins send only what they changed.
enum HouseholdRuleChange: Equatable, Sendable {
    case maxPhotosPerSide(Int)
    case photoGapWarningHours(Int)
    case lateSubmissionDays(Int?)
    case requireRejectionComment(Bool)
    case largeRewardMultiplier(Int)
    case weekStartDay(Int)
    case quickFinishMinutes(Int)
}

/// Day arithmetic on "YYYY-MM-DD" keys. It runs in GMT so daylight saving can never shift a day.
enum DayKey {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    static func components(_ key: String) -> DateComponents? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return DateComponents(year: parts[0], month: parts[1], day: parts[2])
    }

    private static func date(_ key: String) -> Date? {
        components(key).flatMap(calendar.date(from:))
    }

    static func adding(_ days: Int, to key: String) -> String {
        guard let date = date(key), let moved = calendar.date(byAdding: .day, value: days, to: date) else { return key }
        let parts = calendar.dateComponents([.year, .month, .day], from: moved)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static func days(from start: String, to end: String) -> Int {
        guard let start = date(start), let end = date(end) else { return 0 }
        return calendar.dateComponents([.day], from: start, to: end).day ?? 0
    }

    /// 1 = Sunday … 7 = Saturday.
    static func weekday(of key: String) -> Int {
        date(key).map { calendar.component(.weekday, from: $0) } ?? 1
    }
}

struct Member: Identifiable, Equatable, Codable, Sendable {
    let id: String
    let displayName: String
    let role: String
    let active: Bool
    let payoutMethod: PayoutMethodKind?
    let payoutDestination: String?
    let payoutLabel: String?

    init(
        id: String,
        displayName: String,
        role: String,
        active: Bool = true,
        payoutMethod: PayoutMethodKind? = nil,
        payoutDestination: String? = nil,
        payoutLabel: String? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.role = role
        self.active = active
        self.payoutMethod = payoutMethod
        self.payoutDestination = payoutDestination
        self.payoutLabel = payoutLabel
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        displayName = try c.decode(String.self, forKey: .displayName)
        role = try c.decode(String.self, forKey: .role)
        active = try c.decodeIfPresent(Bool.self, forKey: .active) ?? true
        payoutMethod = PayoutMethodKind.decodeLenient(try c.decodeIfPresent(String.self, forKey: .payoutMethod))
        payoutDestination = try c.decodeIfPresent(String.self, forKey: .payoutDestination)
        payoutLabel = try c.decodeIfPresent(String.self, forKey: .payoutLabel)
    }

    var isAdmin: Bool { role == "admin" }
}

enum DailyLimitScope: String, Equatable, Codable, CaseIterable, Sendable {
    case perMember
    case household

    var title: String {
        switch self {
        case .perMember: "Each child"
        case .household: "Whole family"
        }
    }

    /// What a daily limit means, for parents. Nil when there's no limit.
    func limitText(_ limit: Int?) -> String? {
        guard let limit else { return nil }
        let often = limit == 1 ? "Once a day" : limit == 2 ? "Twice a day" : "\(limit) times a day"
        switch self {
        case .perMember: return "\(often), each child"
        case .household: return limit == 1 ? "\(often), one person" : "\(often), all together"
        }
    }

    /// The same for the child who's choosing what to do.
    func limitTextForKids(_ limit: Int?) -> String? {
        guard let limit else { return nil }
        switch self {
        case .perMember: return limit == 1 ? "Once a day for each of you" : "Up to \(limit) times a day"
        case .household: return limit == 1 ? "First one to do it earns it" : "Up to \(limit) times a day, all of you together"
        }
    }
}

struct Chore: Identifiable, Equatable, Codable, Sendable {
    let id: String
    let title: String
    let amountMinor: Int
    let active: Bool
    let details: String?
    let dailyLimit: Int?
    let dailyLimitScope: DailyLimitScope
    /// Optional per-chore short-task flag threshold in minutes (nil = use admin default of 5 min; 0 = disabled).
    let shortTaskThresholdMinutes: Int?

    init(
        id: String,
        title: String,
        amountMinor: Int,
        active: Bool,
        details: String? = nil,
        dailyLimit: Int? = nil,
        dailyLimitScope: DailyLimitScope = .perMember,
        shortTaskThresholdMinutes: Int? = nil
    ) {
        self.id = id
        self.title = title
        self.amountMinor = amountMinor
        self.active = active
        self.details = details
        self.dailyLimit = dailyLimit
        self.dailyLimitScope = dailyLimitScope
        self.shortTaskThresholdMinutes = shortTaskThresholdMinutes
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        amountMinor = try c.decode(Int.self, forKey: .amountMinor)
        active = try c.decode(Bool.self, forKey: .active)
        details = try c.decodeIfPresent(String.self, forKey: .details)
        dailyLimit = try c.decodeIfPresent(Int.self, forKey: .dailyLimit)
        dailyLimitScope = try c.decodeIfPresent(DailyLimitScope.self, forKey: .dailyLimitScope) ?? .perMember
        shortTaskThresholdMinutes = try c.decodeIfPresent(Int.self, forKey: .shortTaskThresholdMinutes)
    }
}

enum PhotoSide: String, Equatable, Codable, Sendable {
    case before
    case after

    var title: String { rawValue.capitalized }
}

enum SubmissionStatus: String, Equatable, Codable, Sendable {
    case pending, approved, rejected

    /// Parents and children wait for each other, so a pending chore reads differently for each.
    func title(forParent: Bool) -> String {
        switch self {
        case .pending: forParent ? "To review" : "Waiting for a parent"
        case .approved: "Approved"
        case .rejected: "Sent back"
        }
    }
}

struct ReviewRecord: Identifiable, Equatable, Codable, Sendable {
    let id: String
    let status: SubmissionStatus
    let comment: String?
    let reviewedByUid: String?
    let reviewedAt: Date
    let grantedAmountMinor: Int?

    init(
        id: String = UUID().uuidString,
        status: SubmissionStatus,
        comment: String? = nil,
        reviewedByUid: String? = nil,
        reviewedAt: Date,
        grantedAmountMinor: Int? = nil
    ) {
        self.id = id
        self.status = status
        self.comment = comment
        self.reviewedByUid = reviewedByUid
        self.reviewedAt = reviewedAt
        self.grantedAmountMinor = grantedAmountMinor
    }
}

struct Submission: Identifiable, Equatable, Codable, Sendable {
    let id: String
    let uid: String
    let choreId: String
    let title: String
    let amountMinor: Int
    let originalAmountMinor: Int?
    let status: SubmissionStatus
    let completedAt: Date
    let submittedAt: Date?
    let week: String
    let revision: Int
    let fingerprint: String
    let rejectionReason: String?
    let adminComment: String?
    let reviewHistory: [ReviewRecord]
    let photosPurged: Bool
    let beforeCapturedAt: Date?
    let afterCapturedAt: Date?
    let reviewedByUid: String?
    let beforePhotoIds: [String]
    let afterPhotoIds: [String]

    init(
        id: String,
        uid: String,
        choreId: String,
        title: String,
        amountMinor: Int,
        originalAmountMinor: Int? = nil,
        status: SubmissionStatus,
        completedAt: Date,
        submittedAt: Date? = nil,
        week: String,
        revision: Int,
        fingerprint: String,
        rejectionReason: String? = nil,
        adminComment: String? = nil,
        reviewHistory: [ReviewRecord] = [],
        photosPurged: Bool = false,
        beforeCapturedAt: Date? = nil,
        afterCapturedAt: Date? = nil,
        reviewedByUid: String? = nil,
        beforePhotoIds: [String] = [],
        afterPhotoIds: [String] = []
    ) {
        self.id = id
        self.uid = uid
        self.choreId = choreId
        self.title = title
        self.amountMinor = amountMinor
        self.originalAmountMinor = originalAmountMinor
        self.status = status
        self.completedAt = completedAt
        self.submittedAt = submittedAt
        self.week = week
        self.revision = revision
        self.fingerprint = fingerprint
        self.rejectionReason = rejectionReason
        self.adminComment = adminComment
        self.reviewHistory = reviewHistory
        self.photosPurged = photosPurged
        self.beforeCapturedAt = beforeCapturedAt
        self.afterCapturedAt = afterCapturedAt
        self.reviewedByUid = reviewedByUid
        self.beforePhotoIds = beforePhotoIds
        self.afterPhotoIds = afterPhotoIds
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        uid = try c.decode(String.self, forKey: .uid)
        choreId = try c.decode(String.self, forKey: .choreId)
        title = try c.decode(String.self, forKey: .title)
        amountMinor = try c.decode(Int.self, forKey: .amountMinor)
        originalAmountMinor = try c.decodeIfPresent(Int.self, forKey: .originalAmountMinor)
        status = try c.decode(SubmissionStatus.self, forKey: .status)
        completedAt = try c.decode(Date.self, forKey: .completedAt)
        submittedAt = try c.decodeIfPresent(Date.self, forKey: .submittedAt)
        week = try c.decode(String.self, forKey: .week)
        revision = try c.decode(Int.self, forKey: .revision)
        fingerprint = try c.decode(String.self, forKey: .fingerprint)
        rejectionReason = try c.decodeIfPresent(String.self, forKey: .rejectionReason)
        adminComment = try c.decodeIfPresent(String.self, forKey: .adminComment)
        reviewHistory = try c.decodeIfPresent([ReviewRecord].self, forKey: .reviewHistory) ?? []
        photosPurged = try c.decodeIfPresent(Bool.self, forKey: .photosPurged) ?? false
        beforeCapturedAt = try c.decodeIfPresent(Date.self, forKey: .beforeCapturedAt)
        afterCapturedAt = try c.decodeIfPresent(Date.self, forKey: .afterCapturedAt)
        reviewedByUid = try c.decodeIfPresent(String.self, forKey: .reviewedByUid)
        beforePhotoIds = try c.decodeIfPresent([String].self, forKey: .beforePhotoIds) ?? []
        afterPhotoIds = try c.decodeIfPresent([String].self, forKey: .afterPhotoIds) ?? []
    }

    var displayComment: String? {
        if let comment = adminComment?.trimmingCharacters(in: .whitespacesAndNewlines), !comment.isEmpty {
            return comment
        }
        if let legacy = rejectionReason?.trimmingCharacters(in: .whitespacesAndNewlines), !legacy.isEmpty {
            return legacy
        }
        return nil
    }

    var usualAmountMinor: Int {
        originalAmountMinor ?? amountMinor
    }

    var wasRewardOverridden: Bool {
        originalAmountMinor != nil && amountMinor != originalAmountMinor
    }

    /// Elapsed duration between Before and After photo captures in seconds; nil if missing or negative (corrupt data).
    var durationSeconds: TimeInterval? {
        guard let before = beforeCapturedAt, let after = afterCapturedAt else { return nil }
        let elapsed = after.timeIntervalSince(before)
        guard elapsed >= 0 else { return nil }
        return elapsed
    }

    /// True when a valid duration is strictly less than `thresholdMinutes` (e.g. < 5 min flagged; exactly 5:00 NOT flagged).
    func isShortDuration(thresholdMinutes: Int) -> Bool {
        guard thresholdMinutes > 0, let seconds = durationSeconds else { return false }
        return seconds < TimeInterval(thresholdMinutes * 60)
    }

    var formattedDuration: String? {
        guard let seconds = durationSeconds else { return nil }
        let totalSeconds = Int(seconds)
        if totalSeconds < 60 { return "\(totalSeconds) sec" }
        let minutes = totalSeconds / 60
        let hours = minutes / 60
        let remMin = minutes % 60
        if hours == 0 { return "\(minutes) min" }
        if remMin == 0 { return "\(hours) hr" }
        return "\(hours) hr \(remMin) min"
    }
}

struct RewardPayout: Identifiable, Equatable, Codable, Sendable {
    let id: String
    let uid: String
    let week: String
    let state: String
    let payoutId: String?
    let lockedMinor: Int?
    let paidAt: Date?
    let paidMinor: Int?
    let paidByUid: String?
    let paymentMethod: PayoutMethodKind?

    init(
        id: String,
        uid: String,
        week: String,
        state: String,
        payoutId: String?,
        lockedMinor: Int?,
        paidAt: Date?,
        paidMinor: Int?,
        paidByUid: String? = nil,
        paymentMethod: PayoutMethodKind? = nil
    ) {
        self.id = id
        self.uid = uid
        self.week = week
        self.state = state
        self.payoutId = payoutId
        self.lockedMinor = lockedMinor
        self.paidAt = paidAt
        self.paidMinor = paidMinor
        self.paidByUid = paidByUid
        self.paymentMethod = paymentMethod
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        uid = try c.decode(String.self, forKey: .uid)
        week = try c.decode(String.self, forKey: .week)
        state = try c.decode(String.self, forKey: .state)
        payoutId = try c.decodeIfPresent(String.self, forKey: .payoutId)
        lockedMinor = try c.decodeIfPresent(Int.self, forKey: .lockedMinor)
        paidAt = try c.decodeIfPresent(Date.self, forKey: .paidAt)
        paidMinor = try c.decodeIfPresent(Int.self, forKey: .paidMinor)
        paidByUid = try c.decodeIfPresent(String.self, forKey: .paidByUid)
        paymentMethod = PayoutMethodKind.decodeLenient(try c.decodeIfPresent(String.self, forKey: .paymentMethod))
    }
}

struct RewardDeduction: Identifiable, Equatable, Codable, Sendable {
    let id: String
    let uid: String
    let reason: String
    let amountMinor: Int
    let occurredAt: Date
    let week: String
    let createdByUid: String
    /// True for money already handed over while the week is still open, which isn't a penalty. It's stored with deductions
    /// because both lower what's left to pay, so app versions from before mid-week payments still pay only the rest.
    let isPayment: Bool
    let paymentMethod: PayoutMethodKind?

    init(
        id: String,
        uid: String,
        reason: String,
        amountMinor: Int,
        occurredAt: Date,
        week: String,
        createdByUid: String,
        isPayment: Bool = false,
        paymentMethod: PayoutMethodKind? = nil
    ) {
        self.id = id
        self.uid = uid
        self.reason = reason
        self.amountMinor = amountMinor
        self.occurredAt = occurredAt
        self.week = week
        self.createdByUid = createdByUid
        self.isPayment = isPayment
        self.paymentMethod = paymentMethod
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        uid = try c.decode(String.self, forKey: .uid)
        reason = try c.decode(String.self, forKey: .reason)
        amountMinor = try c.decode(Int.self, forKey: .amountMinor)
        occurredAt = try c.decode(Date.self, forKey: .occurredAt)
        week = try c.decode(String.self, forKey: .week)
        createdByUid = try c.decode(String.self, forKey: .createdByUid)
        isPayment = try c.decodeIfPresent(Bool.self, forKey: .isPayment) ?? false
        paymentMethod = PayoutMethodKind.decodeLenient(try c.decodeIfPresent(String.self, forKey: .paymentMethod))
    }

    /// Also what app versions from before mid-week payments show for it.
    static func paymentReason(_ method: PayoutMethodKind?) -> String {
        method.map { "Paid early via \($0.displayName)" } ?? "Paid early"
    }

    var removalTitle: String { isPayment ? "Undo this payment?" : "Remove deduction?" }
    var removalButton: String { isPayment ? "Undo payment" : "Remove deduction" }

    func removalMessage(memberName: String, household: Household) -> String {
        let amount = household.money(amountMinor), range = household.weekRangeLabel(for: week)
        return isPayment
            ? "The \(amount) recorded for \(memberName), \(range), will no longer count as paid. This doesn’t return money you already sent."
            : "Removing “\(reason)” restores \(amount) to \(memberName)’s week of \(range)."
    }
}

/// One-off admin reward (positive bonus or negative adjustment) not tied to a chore submission.
/// Reversals are recorded in place so history keeps both the original reward and its reversal visible.
struct AdHocReward: Identifiable, Equatable, Codable, Sendable {
    let id: String
    let uid: String
    let reason: String
    let amountMinor: Int
    let occurredAt: Date
    let week: String
    let createdByUid: String
    let reversedAt: Date?
    let reversedByUid: String?
    let reversalReason: String?

    init(
        id: String,
        uid: String,
        reason: String,
        amountMinor: Int,
        occurredAt: Date,
        week: String,
        createdByUid: String,
        reversedAt: Date? = nil,
        reversedByUid: String? = nil,
        reversalReason: String? = nil
    ) {
        self.id = id
        self.uid = uid
        self.reason = reason
        self.amountMinor = amountMinor
        self.occurredAt = occurredAt
        self.week = week
        self.createdByUid = createdByUid
        self.reversedAt = reversedAt
        self.reversedByUid = reversedByUid
        self.reversalReason = reversalReason
    }

    var isReversed: Bool { reversedAt != nil }

    func reversalMessage(memberName: String, household: Household) -> String {
        let amount = household.signedMoney(amountMinor)
        return !isTransfer
            ? "Reversing “\(reason)” (\(amount)) records a reversal in \(memberName)’s history so both entries stay visible."
            : "This undoes the whole transfer for both of them (\(amount) for \(memberName)). Both entries stay visible in their history."
    }
}

/// Money an admin confirms they've sent for a week that's still open.
struct EarlyPayment: Equatable, Sendable {
    let id: String
    let uid: String
    let week: String
    let amountMinor: Int
    /// What the admin saw as already paid. If that has changed since, this could be the same payment recorded twice.
    let alreadyPaidMinor: Int
    /// What the admin saw as left to pay.
    let leftMinor: Int
    let method: PayoutMethodKind?

    /// The admin was told this is more than what's left, and confirmed the money was already sent.
    var confirmsOverpaying: Bool { amountMinor > leftMinor }
}

struct RewardWeek: Identifiable, Equatable, Codable, Sendable {
    let id: String
    let uid: String
    let week: String
    /// What's left to pay, or what was locked or paid at the end of the week.
    let approvedMinor: Int
    /// Chores and bonuses minus deductions, plus what was carried in, before any payment. Below zero when the member owes money.
    let earnedMinor: Int
    /// Brought in from earlier weeks: below zero for a debt, above zero if an earlier change means too little was paid.
    let carriedMinor: Int
    /// Whether what the member owes at the end of this week moves into the next one.
    let carriesDebt: Bool
    /// Paid while the week was still open.
    let earlyPaidMinor: Int
    let adHocMinor: Int
    let bonusMinor: Int
    let deductedMinor: Int
    let negativeAdHocMinor: Int
    let hasRecordedActivity: Bool
    let pendingMinor: Int
    let pendingCount: Int
    let paidAt: Date?
    let paidMinor: Int?
    let payoutId: String?
    let paidMethod: PayoutMethodKind?
    let hasBalanceMismatch: Bool

    var totalDeductedMinor: Int { deductedMinor + negativeAdHocMinor }
    /// What the member owes: deductions beyond what they earned, or money paid early that's no longer earned.
    var owesMinor: Int { max(0, earlyPaidMinor - earnedMinor) }
    /// What was earned, or the negative balance once the member owes money.
    var headlineMinor: Int { owesMinor > 0 ? -owesMinor : earnedMinor }
    var balanceMinor: Int { owesMinor > 0 ? -owesMinor : approvedMinor }
    /// Everything was paid during the week, so there's nothing left to send before closing it.
    var isSettledEarly: Bool { payoutId == nil && earlyPaidMinor > 0 && approvedMinor == 0 && pendingCount == 0 }

    init(
        id: String? = nil,
        uid: String,
        week: String,
        approvedMinor: Int,
        earnedMinor: Int? = nil,
        carriedMinor: Int = 0,
        carriesDebt: Bool = false,
        earlyPaidMinor: Int = 0,
        adHocMinor: Int = 0,
        bonusMinor: Int = 0,
        deductedMinor: Int = 0,
        negativeAdHocMinor: Int = 0,
        hasRecordedActivity: Bool = false,
        pendingMinor: Int,
        pendingCount: Int,
        paidAt: Date?,
        paidMinor: Int?,
        payoutId: String?,
        paidMethod: PayoutMethodKind? = nil,
        hasBalanceMismatch: Bool = false
    ) {
        self.id = id ?? "\(week)_\(uid)"
        self.uid = uid
        self.week = week
        self.approvedMinor = approvedMinor
        self.earnedMinor = earnedMinor ?? approvedMinor + earlyPaidMinor
        self.carriedMinor = carriedMinor
        self.carriesDebt = carriesDebt
        self.earlyPaidMinor = earlyPaidMinor
        self.adHocMinor = adHocMinor
        self.bonusMinor = bonusMinor
        self.deductedMinor = deductedMinor
        self.negativeAdHocMinor = negativeAdHocMinor
        self.hasRecordedActivity = hasRecordedActivity
        self.pendingMinor = pendingMinor
        self.pendingCount = pendingCount
        self.paidAt = paidAt
        self.paidMinor = paidMinor
        self.payoutId = payoutId
        self.paidMethod = paidMethod
        self.hasBalanceMismatch = hasBalanceMismatch
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        uid = try c.decode(String.self, forKey: .uid)
        week = try c.decode(String.self, forKey: .week)
        approvedMinor = try c.decode(Int.self, forKey: .approvedMinor)
        earnedMinor = try c.decodeIfPresent(Int.self, forKey: .earnedMinor) ?? approvedMinor
        carriedMinor = try c.decodeIfPresent(Int.self, forKey: .carriedMinor) ?? 0
        carriesDebt = try c.decodeIfPresent(Bool.self, forKey: .carriesDebt) ?? false
        earlyPaidMinor = try c.decodeIfPresent(Int.self, forKey: .earlyPaidMinor) ?? 0
        adHocMinor = try c.decodeIfPresent(Int.self, forKey: .adHocMinor) ?? 0
        bonusMinor = try c.decodeIfPresent(Int.self, forKey: .bonusMinor) ?? max(0, adHocMinor)
        deductedMinor = try c.decodeIfPresent(Int.self, forKey: .deductedMinor) ?? 0
        negativeAdHocMinor = try c.decodeIfPresent(Int.self, forKey: .negativeAdHocMinor) ?? max(0, -adHocMinor)
        hasRecordedActivity = try c.decodeIfPresent(Bool.self, forKey: .hasRecordedActivity) ?? false
        pendingMinor = try c.decode(Int.self, forKey: .pendingMinor)
        pendingCount = try c.decode(Int.self, forKey: .pendingCount)
        paidAt = try c.decodeIfPresent(Date.self, forKey: .paidAt)
        paidMinor = try c.decodeIfPresent(Int.self, forKey: .paidMinor)
        payoutId = try c.decodeIfPresent(String.self, forKey: .payoutId)
        paidMethod = PayoutMethodKind.decodeLenient(try c.decodeIfPresent(String.self, forKey: .paidMethod))
        hasBalanceMismatch = try c.decodeIfPresent(Bool.self, forKey: .hasBalanceMismatch) ?? false
    }
}

enum RewardLedger {
    /// Weeks that ended before negative balances existed stopped at zero, and must not turn into debts now.
    private static let debtsCarryFrom = "2026-12-24"

    static func carriesDebt(week: String, household: Household) -> Bool {
        household.rules.lastDay(ofWeek: week) >= debtsCarryFrom
    }

    /// Without a `household`, every week stands alone and stops at zero.
    static func weeks(
        submissions: [Submission],
        payouts: [RewardPayout],
        deductions: [RewardDeduction] = [],
        adHocRewards: [AdHocReward] = [],
        household: Household? = nil,
        now: Date = Date()
    ) -> [RewardWeek] {
        struct Key: Hashable {
            let uid: String
            let week: String
        }
        struct Bucket {
            var approved = 0
            var adHoc = 0
            var bonus = 0
            var negativeAdHoc = 0
            var deducted = 0
            var earlyPaid = 0
            var pending = 0
            var pendingCount = 0
            var hasActivity = false
        }
        var grouped: [Key: Bucket] = [:]
        for submission in submissions {
            let key = Key(uid: submission.uid, week: submission.week)
            var totals = grouped[key] ?? Bucket()
            totals.hasActivity = true
            switch submission.status {
            case .approved:
                totals.approved += submission.amountMinor
            case .pending:
                totals.pending += submission.amountMinor
                totals.pendingCount += 1
            case .rejected:
                break
            }
            grouped[key] = totals
        }
        for reward in adHocRewards {
            let key = Key(uid: reward.uid, week: reward.week)
            var totals = grouped[key] ?? Bucket()
            totals.hasActivity = true
            if !reward.isReversed {
                totals.adHoc += reward.amountMinor
                if reward.amountMinor > 0 {
                    totals.bonus += reward.amountMinor
                } else if reward.amountMinor < 0 {
                    totals.negativeAdHoc += -reward.amountMinor
                }
            }
            grouped[key] = totals
        }
        for deduction in deductions {
            let key = Key(uid: deduction.uid, week: deduction.week)
            var totals = grouped[key] ?? Bucket()
            totals.hasActivity = true
            if deduction.isPayment {
                totals.earlyPaid += deduction.amountMinor
            } else {
                totals.deducted += deduction.amountMinor
            }
            grouped[key] = totals
        }
        var payoutByKey: [Key: RewardPayout] = [:]
        for payout in payouts where payout.state != "open" {
            let key = Key(uid: payout.uid, week: payout.week)
            payoutByKey[key] = payout
            if grouped[key] == nil {
                grouped[key] = Bucket()
            }
        }
        let currentWeek = household.map { $0.week(containing: now) }
        var result: [RewardWeek] = []
        for (uid, keys) in Dictionary(grouping: grouped.keys, by: \.uid) {
            var carried = 0
            func add(_ week: String) {
                let key = Key(uid: uid, week: week)
                let totals = grouped[key] ?? Bucket()
                let payout = payoutByKey[key]
                let carriesDebt = household.map { Self.carriesDebt(week: week, household: $0) } ?? false
                let carriedIn = carriesDebt ? carried : 0
                let net = totals.approved + totals.adHoc - totals.deducted + carriedIn
                let earned = carriesDebt ? net : max(0, net)
                let left = earned - totals.earlyPaid
                let settled = payout?.paidMinor ?? (payout?.state == "prepared" ? payout?.lockedMinor : nil)
                // A settled week also passes on any difference from what was paid, so changing an older week later evens out.
                carried = carriesDebt ? (settled.map { left - $0 } ?? min(0, left)) : 0
                result.append(RewardWeek(
                    id: "\(week)_\(uid)",
                    uid: uid,
                    week: week,
                    approvedMinor: settled ?? max(0, left),
                    earnedMinor: earned,
                    carriedMinor: carriedIn,
                    carriesDebt: carriesDebt,
                    earlyPaidMinor: totals.earlyPaid,
                    adHocMinor: totals.adHoc,
                    bonusMinor: totals.bonus,
                    deductedMinor: totals.deducted,
                    negativeAdHocMinor: totals.negativeAdHoc,
                    hasRecordedActivity: totals.hasActivity,
                    pendingMinor: totals.pending,
                    pendingCount: totals.pendingCount,
                    paidAt: payout?.paidAt,
                    paidMinor: payout?.paidMinor,
                    payoutId: payout?.payoutId,
                    paidMethod: payout?.paidAt != nil ? payout?.paymentMethod : nil,
                    // When balances carry over, a difference from the locked amount moves to the next week instead of blocking payment.
                    hasBalanceMismatch: !carriesDebt && payout?.paidMinor == nil && settled != nil && settled != max(0, left)
                ))
            }
            let weeks = keys.map(\.week).sorted()
            weeks.forEach(add)
            // Keeps a debt in view while the member has nothing else in the current week.
            if carried != 0, let currentWeek, let last = weeks.last, last < currentWeek { add(currentWeek) }
        }
        return result
        .sorted { ($0.week, $0.uid) > ($1.week, $1.uid) }
    }
}

struct RewardSummary: Equatable, Sendable {
    var readyToPayMinor = 0
    var awaitingReviewClosedMinor = 0
    /// Left to pay for the current week.
    var thisWeekMinor = 0
    var thisWeekEarnedMinor = 0
    var thisWeekPaidMinor = 0
    var paidMinor = 0
    /// What the member owes the family right now.
    var debtMinor = 0
    private(set) var totalMinor = 0
    var thisWeekHeadlineMinor: Int { debtMinor > 0 ? -debtMinor : thisWeekEarnedMinor }
    var owedMinor: Int { readyToPayMinor + awaitingReviewClosedMinor + thisWeekMinor }

    init(weeks: [RewardWeek], currentWeek: String? = nil) {
        for week in weeks {
            paidMinor += week.earlyPaidMinor
            // Each week also includes what earlier weeks passed on, which was counted there.
            totalMinor += week.earnedMinor - week.carriedMinor
            if let currentWeek, week.week >= currentWeek {
                thisWeekEarnedMinor += week.earnedMinor
                thisWeekPaidMinor += week.earlyPaidMinor
                debtMinor += week.owesMinor
            }
            if week.paidAt != nil {
                paidMinor += week.paidMinor ?? week.approvedMinor
            } else if let currentWeek, week.week >= currentWeek {
                thisWeekMinor += week.approvedMinor
            } else if week.pendingCount > 0 && week.payoutId == nil {
                awaitingReviewClosedMinor += week.approvedMinor
            } else {
                readyToPayMinor += week.approvedMinor
            }
        }
    }
}

enum PhotoTimestampExtractor {
    /// Extracts the original capture date/time from EXIF or TIFF metadata before re-encoding strips metadata.
    static func extractCaptureDate(from data: Data, fallbackTimeZone: TimeZone = .current) -> Date? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            return nil
        }

        if let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            if let raw = exif[kCGImagePropertyExifDateTimeOriginal] as? String {
                let offset = exif[kCGImagePropertyExifOffsetTimeOriginal] as? String
                if let parsed = parseExifDate(raw, offset: offset, fallbackTimeZone: fallbackTimeZone) {
                    return parsed
                }
            }
            if let raw = exif[kCGImagePropertyExifDateTimeDigitized] as? String {
                let offset = exif[kCGImagePropertyExifOffsetTimeDigitized] as? String
                if let parsed = parseExifDate(raw, offset: offset, fallbackTimeZone: fallbackTimeZone) {
                    return parsed
                }
            }
        }

        if let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any],
           let raw = tiff[kCGImagePropertyTIFFDateTime] as? String {
            return parseExifDate(raw, offset: nil, fallbackTimeZone: fallbackTimeZone)
        }

        return nil
    }

    private static func parseExifDate(_ raw: String, offset: String?, fallbackTimeZone: TimeZone) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("0000:") else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        if let offset, let tz = parseOffsetTimeZone(offset) {
            formatter.timeZone = tz
        } else {
            formatter.timeZone = fallbackTimeZone
        }
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        return formatter.date(from: trimmed)
    }

    private static func parseOffsetTimeZone(_ offset: String) -> TimeZone? {
        let trimmed = offset.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "Z" || trimmed == "z" { return TimeZone(secondsFromGMT: 0) }
        guard trimmed.count == 6 else { return nil }
        let sign: Int
        if trimmed.first == "+" { sign = 1 }
        else if trimmed.first == "-" { sign = -1 }
        else { return nil }
        let parts = trimmed.dropFirst().split(separator: ":")
        guard parts.count == 2, let hours = Int(parts[0]), let minutes = Int(parts[1]),
              (0...14).contains(hours), (0...59).contains(minutes) else { return nil }
        return TimeZone(secondsFromGMT: sign * (hours * 3600 + minutes * 60))
    }
}

enum DomainValidation {
    static let maxPhotoBytes = 750_000
    static let maxChoreMinor = 100_000_000
    static let defaultShortTaskThresholdMinutes = 5
    static let maxAdminCommentLength = 500
    static let clockSkewToleranceSeconds: TimeInterval = 60

    static func text(_ value: String, label: String, max: Int = 80) throws -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= max else {
            throw AppError.validation("\(label) must be between 1 and \(max) characters.")
        }
        return trimmed
    }

    static func optionalText(_ value: String?, label: String, max: Int = 200) throws -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }
        guard trimmed.count <= max else {
            throw AppError.validation("\(label) must be at most \(max) characters.")
        }
        return trimmed
    }

    static func chore(_ chore: Chore) throws -> Chore {
        let title = try text(chore.title, label: "Chore name")
        let details = try optionalText(chore.details, label: "Instructions", max: 200)
        if let dailyLimit = chore.dailyLimit {
            guard (1...20).contains(dailyLimit) else {
                throw AppError.validation("Daily limit must be between 1 and 20.")
            }
        }
        if let minutes = chore.shortTaskThresholdMinutes {
            guard (0...60).contains(minutes) else {
                throw AppError.validation("Short-task flag threshold must be between 0 and 60 minutes.")
            }
        }
        guard (1...maxChoreMinor).contains(chore.amountMinor) else {
            throw AppError.validation("Enter a reward greater than zero and within the allowed limit.")
        }
        return Chore(
            id: chore.id,
            title: title,
            amountMinor: chore.amountMinor,
            active: chore.active,
            details: details,
            dailyLimit: chore.dailyLimit,
            dailyLimitScope: chore.dailyLimitScope,
            shortTaskThresholdMinutes: chore.shortTaskThresholdMinutes
        )
    }

    static func timeZone(_ value: String) throws -> String {
        let trimmed = try text(value, label: "Time zone", max: 120)
        guard !trimmed.hasPrefix("+"), !trimmed.hasPrefix("-"), TimeZone(identifier: trimmed) != nil else {
            throw AppError.validation("Choose a valid named time zone.")
        }
        return trimmed
    }

    static func completion(_ date: Date, household: Household, now: Date = Date()) throws -> String {
        guard date >= household.earliestCompletionDate, date <= now else {
            throw AppError.validation("Completion must be between household creation day and now.")
        }
        return household.week(containing: date)
    }

    static func validateMultiPhotoTimestamps(
        before: [Date],
        after: [Date],
        household: Household,
        now: Date = Date()
    ) throws -> (beforeCapturedAt: Date, afterCapturedAt: Date, completedAt: Date, week: String) {
        guard !before.isEmpty, !after.isEmpty else {
            throw AppError.validation("Add at least one Before photo and one After photo with valid capture times.")
        }
        let maxNow = now.addingTimeInterval(clockSkewToleranceSeconds)
        for date in before + after {
            guard date <= maxNow else {
                throw AppError.validation("Photo timestamps cannot be in the future.")
            }
            guard date >= household.earliestCompletionDate else {
                throw AppError.validation("Photos must be taken on or after the day your family was set up.")
            }
        }
        let earliestBefore = before.min()!
        let latestBefore = before.max()!
        let earliestAfter = after.min()!
        let latestAfter = after.max()!
        guard earliestAfter >= latestBefore, latestAfter >= earliestBefore else {
            throw AppError.validation("All After photos must be taken after the Before photos.")
        }
        let completedAt = min(latestAfter, now)
        try validateLateness(of: completedAt, submittedAt: now, household: household)
        return (earliestBefore, latestAfter, completedAt, household.week(containing: completedAt))
    }

    /// A mid-week payment never closes the week, so it can only cover what's been earned so far. The week may have ended
    /// minutes ago: the money could already be sent, so refusing to record it would lose track of a real payment.
    static func validateEarlyPayment(_ payment: EarlyPayment, target: RewardWeek?, household: Household) throws {
        guard target?.payoutId == nil else {
            throw AppError.validation("This week is already locked or paid. Check it in Pay.")
        }
        let alreadyPaid = target?.earlyPaidMinor ?? 0
        guard payment.alreadyPaidMinor == alreadyPaid else {
            throw AppError.validation("This week’s payments just changed: \(household.money(alreadyPaid)) is now recorded as paid. Check that it doesn’t include this one before you record it.")
        }
        guard (1...maxChoreMinor).contains(payment.amountMinor) else {
            throw AppError.validation("Enter an amount greater than zero.")
        }
        let left = target?.approvedMinor ?? 0
        guard payment.amountMinor <= left || payment.confirmsOverpaying else {
            throw AppError.validation(left > 0
                ? "Only \(household.money(left)) is left to pay for this week now."
                : "Nothing is left to pay for this week right now.")
        }
    }

    static func validateLateness(of completedAt: Date, submittedAt: Date, household: Household) throws {
        guard let limit = household.rules.lateSubmissionDays, let message = household.rules.lateSubmissionLimitText else { return }
        let daysLate = DayKey.days(from: household.dayKey(for: completedAt), to: household.dayKey(for: submittedAt))
        guard daysLate <= limit else { throw AppError.validation(message) }
    }

    static func validateJPEG(_ data: Data, label: String) throws {
        guard data.count >= 5, data.count <= maxPhotoBytes,
              data[0] == 0xFF, data[1] == 0xD8, data[2] == 0xFF,
              data[data.count - 2] == 0xFF, data[data.count - 1] == 0xD9 else {
            throw AppError.validation("\(label) photo must be a valid JPEG under 750 KB.")
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 1280, height <= 1280 else {
            throw AppError.validation("\(label) photo could not be opened or exceeds 1280px.")
        }
    }

    static func validateProofSets(before: [Data], after: [Data], maxPerSide: Int) throws {
        for (side, photos) in [("Before", before), ("After", after)] {
            guard !photos.isEmpty, photos.count <= maxPerSide else {
                throw AppError.validation(maxPerSide == 1
                    ? "Attach one \(side) photo."
                    : "Attach between 1 and \(maxPerSide) \(side) photos.")
            }
        }
        var seenHashes = Set<String>()
        for (idx, data) in before.enumerated() {
            try validateJPEG(data, label: before.count == 1 ? "Before" : "Before #\(idx + 1)")
            let hash = sha256Hex(data)
            guard seenHashes.insert(hash).inserted else {
                throw AppError.validation("Each photo in a submission must be different (duplicate Before photo detected).")
            }
        }
        for (idx, data) in after.enumerated() {
            try validateJPEG(data, label: after.count == 1 ? "After" : "After #\(idx + 1)")
            let hash = sha256Hex(data)
            guard seenHashes.insert(hash).inserted else {
                throw AppError.validation("Before and after photos must all be different (duplicate photo detected).")
            }
        }
    }

    static func validateShareURL(_ url: URL) throws -> URL {
        guard let scheme = url.scheme?.lowercased(), scheme == "https",
              let host = url.host?.lowercased(), host == "www.icloud.com" || host == "icloud.com",
              url.path.hasPrefix("/share/") else {
            throw AppError.validation("This is not a valid OzOChores invitation link.")
        }
        return url
    }

    /// Finds an invite link in scanned or pasted text, which may include the message around it.
    static func shareURL(in text: String) -> URL? {
        text.split(whereSeparator: \.isWhitespace).lazy
            .compactMap { URL(string: String($0)) }
            .compactMap { try? validateShareURL($0) }
            .first
    }

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func fingerprint(
        choreId: String,
        completedAt: Date,
        expectedMinor: Int,
        before: Data,
        after: Data
    ) -> String {
        fingerprint(choreId: choreId, completedAt: completedAt, expectedMinor: expectedMinor, before: [before], after: [after])
    }

    static func fingerprint(
        choreId: String,
        completedAt: Date,
        expectedMinor: Int,
        before: [Data],
        after: [Data]
    ) -> String {
        let ms = Int64((completedAt.timeIntervalSince1970 * 1_000).rounded(.down))
        let beforeHex = before.map(sha256Hex).joined(separator: ",")
        let afterHex = after.map(sha256Hex).joined(separator: ",")
        let payload = "\(choreId)|\(ms)|\(expectedMinor)|\(beforeHex)|\(afterHex)"
        return sha256Hex(Data(payload.utf8))
    }
}

enum ShortTaskThresholdSettings {
    static let defaultsKey = "ozochores.adminShortTaskThresholdMinutes"

    /// Admin-configurable default threshold in minutes (0 = disabled, default = 5 minutes).
    static var adminDefaultMinutes: Int {
        get {
            guard UserDefaults.standard.object(forKey: defaultsKey) != nil else {
                return DomainValidation.defaultShortTaskThresholdMinutes
            }
            return max(0, min(UserDefaults.standard.integer(forKey: defaultsKey), 60))
        }
        set {
            UserDefaults.standard.set(max(0, min(newValue, 60)), forKey: defaultsKey)
        }
    }
}

enum AppError: LocalizedError {
    case message(String)
    case validation(String)
    case payoutConflict
    case alreadySubmitted
    case accountChanged
    case accessRevoked

    var isValidation: Bool {
        if case .validation = self { return true }
        return false
    }

    var isPayoutConflict: Bool {
        if case .payoutConflict = self { return true }
        return false
    }

    var isAccountChanged: Bool {
        if case .accountChanged = self { return true }
        return false
    }

    var isAccessRevoked: Bool {
        if case .accessRevoked = self { return true }
        return false
    }

    var errorDescription: String? {
        switch self {
        case .message(let message), .validation(let message): message
        case .payoutConflict: "Payout details were updated on another device. Reload the latest details or overwrite them."
        case .alreadySubmitted: "This chore was already sent with other photos. To send these instead, take that one back first."
        case .accountChanged: "Your iCloud account changed. Reloading your family…"
        case .accessRevoked: "You no longer have access to this family."
        }
    }
}
