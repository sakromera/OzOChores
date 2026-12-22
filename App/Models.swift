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

    init(
        id: String = "household",
        name: String,
        currency: String,
        digits: Int,
        timeZone: String,
        createdAt: Date,
        adminUid: String = ""
    ) {
        self.id = id
        self.name = name
        self.currency = currency
        self.digits = digits
        self.timeZone = timeZone
        self.createdAt = createdAt
        self.adminUid = adminUid
    }

    var zone: TimeZone? { TimeZone(identifier: timeZone) }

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

    func week(containing date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone ?? .gmt
        calendar.firstWeekday = 1
        let start = calendar.dateInterval(of: .weekOfYear, for: date)?.start ?? date
        let parts = calendar.dateComponents([.year, .month, .day], from: start)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// Formats a "YYYY-MM-DD" Sunday week key as a human-readable range like "Dec 20 – Dec 26".
    func weekRangeLabel(for weekKey: String) -> String {
        let parts = weekKey.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return "Week of \(weekKey)" }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone ?? .gmt
        guard let start = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])),
              let end = calendar.date(byAdding: .day, value: 6, to: start) else {
            return "Week of \(weekKey)"
        }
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

struct Member: Identifiable, Equatable, Codable, Sendable {
    let id: String
    let displayName: String
    let role: String
    let active: Bool

    init(id: String, displayName: String, role: String, active: Bool = true) {
        self.id = id
        self.displayName = displayName
        self.role = role
        self.active = active
    }

    var isAdmin: Bool { role == "admin" }
}

enum DailyLimitScope: String, Equatable, Codable, CaseIterable, Sendable {
    case perMember
    case household

    var shortLabel: String {
        switch self {
        case .perMember: "Each"
        case .household: "Family"
        }
    }

    var title: String {
        switch self {
        case .perMember: "Each member"
        case .household: "Whole family"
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

    init(
        id: String,
        title: String,
        amountMinor: Int,
        active: Bool,
        details: String? = nil,
        dailyLimit: Int? = nil,
        dailyLimitScope: DailyLimitScope = .perMember
    ) {
        self.id = id
        self.title = title
        self.amountMinor = amountMinor
        self.active = active
        self.details = details
        self.dailyLimit = dailyLimit
        self.dailyLimitScope = dailyLimitScope
    }
}

enum SubmissionStatus: String, Equatable, Codable, Sendable {
    case pending, approved, rejected
    var title: String { rawValue.capitalized }
}

struct Submission: Identifiable, Equatable, Codable, Sendable {
    let id: String
    let uid: String
    let choreId: String
    let title: String
    let amountMinor: Int
    let status: SubmissionStatus
    let completedAt: Date
    let week: String
    let revision: Int
    let fingerprint: String
    let rejectionReason: String?
    let photosPurged: Bool
    let beforeCapturedAt: Date?
    let afterCapturedAt: Date?
    let reviewedByUid: String?

    init(
        id: String,
        uid: String,
        choreId: String,
        title: String,
        amountMinor: Int,
        status: SubmissionStatus,
        completedAt: Date,
        week: String,
        revision: Int,
        fingerprint: String,
        rejectionReason: String? = nil,
        photosPurged: Bool = false,
        beforeCapturedAt: Date? = nil,
        afterCapturedAt: Date? = nil,
        reviewedByUid: String? = nil
    ) {
        self.id = id
        self.uid = uid
        self.choreId = choreId
        self.title = title
        self.amountMinor = amountMinor
        self.status = status
        self.completedAt = completedAt
        self.week = week
        self.revision = revision
        self.fingerprint = fingerprint
        self.rejectionReason = rejectionReason
        self.photosPurged = photosPurged
        self.beforeCapturedAt = beforeCapturedAt
        self.afterCapturedAt = afterCapturedAt
        self.reviewedByUid = reviewedByUid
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

    init(
        id: String,
        uid: String,
        week: String,
        state: String,
        payoutId: String?,
        lockedMinor: Int?,
        paidAt: Date?,
        paidMinor: Int?,
        paidByUid: String? = nil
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
}

struct RewardWeek: Identifiable, Equatable, Codable, Sendable {
    let id: String
    let uid: String
    let week: String
    let approvedMinor: Int
    let deductedMinor: Int
    let pendingMinor: Int
    let pendingCount: Int
    let paidAt: Date?
    let paidMinor: Int?
    let payoutId: String?
    let hasBalanceMismatch: Bool

    init(
        id: String? = nil,
        uid: String,
        week: String,
        approvedMinor: Int,
        deductedMinor: Int = 0,
        pendingMinor: Int,
        pendingCount: Int,
        paidAt: Date?,
        paidMinor: Int?,
        payoutId: String?,
        hasBalanceMismatch: Bool = false
    ) {
        self.id = id ?? "\(week)_\(uid)"
        self.uid = uid
        self.week = week
        self.approvedMinor = approvedMinor
        self.deductedMinor = deductedMinor
        self.pendingMinor = pendingMinor
        self.pendingCount = pendingCount
        self.paidAt = paidAt
        self.paidMinor = paidMinor
        self.payoutId = payoutId
        self.hasBalanceMismatch = hasBalanceMismatch
    }
}

enum RewardLedger {
    static func weeks(
        submissions: [Submission],
        payouts: [RewardPayout],
        deductions: [RewardDeduction] = []
    ) -> [RewardWeek] {
        struct Key: Hashable {
            let uid: String
            let week: String
        }
        var grouped: [Key: (approved: Int, deducted: Int, pending: Int, pendingCount: Int)] = [:]
        for submission in submissions {
            let key = Key(uid: submission.uid, week: submission.week)
            var totals = grouped[key] ?? (0, 0, 0, 0)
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
        for deduction in deductions {
            let key = Key(uid: deduction.uid, week: deduction.week)
            var totals = grouped[key] ?? (0, 0, 0, 0)
            totals.deducted += deduction.amountMinor
            grouped[key] = totals
        }
        var payoutByKey: [Key: RewardPayout] = [:]
        for payout in payouts where payout.state != "open" {
            let key = Key(uid: payout.uid, week: payout.week)
            payoutByKey[key] = payout
            if grouped[key] == nil {
                grouped[key] = (0, 0, 0, 0)
            }
        }
        return grouped.map { key, totals in
            let payout = payoutByKey[key]
            let netApproved = max(0, totals.approved - totals.deducted)
            let approved: Int
            let mismatch: Bool
            if let paidMinor = payout?.paidMinor {
                approved = paidMinor
                mismatch = false
            } else if payout?.state == "prepared", let lockedMinor = payout?.lockedMinor {
                approved = lockedMinor
                mismatch = lockedMinor != netApproved
            } else {
                approved = netApproved
                mismatch = false
            }
            return RewardWeek(
                id: "\(key.week)_\(key.uid)",
                uid: key.uid,
                week: key.week,
                approvedMinor: approved,
                deductedMinor: totals.deducted,
                pendingMinor: totals.pending,
                pendingCount: totals.pendingCount,
                paidAt: payout?.paidAt,
                paidMinor: payout?.paidMinor,
                payoutId: payout?.payoutId,
                hasBalanceMismatch: mismatch
            )
        }
        .sorted { ($0.week, $0.uid) > ($1.week, $1.uid) }
    }
}

struct RewardSummary: Equatable, Sendable {
    var readyToPayMinor = 0
    var awaitingReviewClosedMinor = 0
    var thisWeekMinor = 0
    var paidMinor = 0
    var owedMinor: Int { readyToPayMinor + awaitingReviewClosedMinor + thisWeekMinor }
    var totalMinor: Int { owedMinor + paidMinor }

    init(weeks: [RewardWeek], currentWeek: String? = nil) {
        for week in weeks {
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
    /// Before and After photos must be taken within 3 hours of each other (covers same-day chores & late-night chores across midnight).
    static let maxBeforeAfterGapSeconds: TimeInterval = 3 * 3600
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

    /// Validates extracted Before & After photo timestamps and returns the normalized completion date + reward week key.
    static func validatePhotoTimestamps(
        before: Date,
        after: Date,
        household: Household,
        now: Date = Date()
    ) throws -> (completedAt: Date, week: String) {
        let maxNow = now.addingTimeInterval(clockSkewToleranceSeconds)
        guard before <= maxNow, after <= maxNow else {
            throw AppError.validation("Photo timestamps cannot be in the future.")
        }
        guard after >= before else {
            throw AppError.validation("The After photo must be taken after the Before photo.")
        }
        let gap = after.timeIntervalSince(before)
        guard gap <= maxBeforeAfterGapSeconds else {
            throw AppError.validation("Before and After photos must be taken within 3 hours of each other.")
        }
        let completedAt = min(after, now)
        guard before >= household.earliestCompletionDate, completedAt >= household.earliestCompletionDate else {
            throw AppError.validation("Photos must be taken on or after the day the household was created.")
        }
        return (completedAt, household.week(containing: completedAt))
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

    static func validateProofPair(before: Data, after: Data) throws {
        try validateJPEG(before, label: "Before")
        try validateJPEG(after, label: "After")
        guard sha256Hex(before) != sha256Hex(after) else {
            throw AppError.validation("Before and after photos must be different.")
        }
    }

    static func validateShareURL(_ url: URL) throws -> URL {
        guard let scheme = url.scheme?.lowercased(), scheme == "https",
              let host = url.host?.lowercased(), host == "www.icloud.com" || host == "icloud.com",
              url.path.hasPrefix("/share/") else {
            throw AppError.validation("This is not a valid iCloud household invitation link.")
        }
        return url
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
        let ms = Int64((completedAt.timeIntervalSince1970 * 1_000).rounded(.down))
        let payload = "\(choreId)|\(ms)|\(expectedMinor)|\(sha256Hex(before))|\(sha256Hex(after))"
        return sha256Hex(Data(payload.utf8))
    }
}

enum AppError: LocalizedError {
    case message(String)
    case validation(String)
    case accountChanged
    case accessRevoked

    var isValidation: Bool {
        if case .validation = self { return true }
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
        case .accountChanged: "Your iCloud account changed. Reloading household…"
        case .accessRevoked: "You no longer have access to this household."
        }
    }
}
