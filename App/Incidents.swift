import Foundation

enum MisbehaviorCategory: String, CaseIterable, Identifiable, Codable, Sendable {
    case fighting, meanWords, tookOrBroke, lying, notListening, mess, rules, other
    /// Not a misbehavior: a bonus that another member pays for. It's saved the same way because it moves money the same way.
    case bonus

    static let misbehaviors = allCases.filter { $0 != .bonus }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fighting: "Fighting or hitting"
        case .meanWords: "Mean words or teasing"
        case .tookOrBroke: "Took or broke something"
        case .lying: "Lying"
        case .notListening: "Not listening"
        case .mess: "Left a mess"
        case .rules: "Broke a family rule"
        case .other: "Something else"
        case .bonus: "Bonus"
        }
    }

    /// A category added by a newer app version still shows up here.
    init(from decoder: Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .other
    }
}

/// A misbehavior reported by a member or recorded by an admin. Approving it takes money from `accusedUid` and gives it to
/// `affectedUid`. An admin's deduction can have nobody to give it to.
struct Incident: Identifiable, Equatable, Codable, Sendable {
    let id: String
    let accusedUid: String
    let affectedUid: String?
    let createdByUid: String
    let category: MisbehaviorCategory
    let note: String?
    let hasPhoto: Bool
    let voiceSeconds: Int?
    let estimatedMinor: Int
    let occurredAt: Date
    let createdAt: Date
    let fingerprint: String
    var status: SubmissionStatus = .pending
    var finalMinor: Int?
    var adminComment: String?
    var reviewedByUid: String?
    var reviewedAt: Date?

    var amountMinor: Int { finalMinor ?? estimatedMinor }
    /// Recorded by an admin, so there was never a report to review.
    var wasRecordedByAdmin: Bool { createdByUid != affectedUid }

    /// What happened in one line, for the member's history.
    var summary: String {
        guard let note = note?.split(whereSeparator: \.isNewline).joined(separator: " ") else { return category.title }
        let short = note.count > 80 ? "\(note.prefix(79))…" : note
        return category == .other || category == .bonus ? short : "\(category.title) · \(short)"
    }

    func involves(_ uid: String) -> Bool { accusedUid == uid || affectedUid == uid }

    /// The admin's decision. An `approvedMinor` of nil rejects the report.
    func reviewed(approvedMinor: Int?, comment: String?, by uid: String, household: Household, now: Date) throws -> Incident {
        guard status == .pending else {
            throw AppError.validation("This report was already \(status.rawValue).")
        }
        if let approvedMinor { try Self.validateAmount(approvedMinor) }
        let comment = try DomainValidation.optionalText(comment, label: "Comment", max: DomainValidation.maxAdminCommentLength)
        if approvedMinor == nil, comment == nil, household.rules.requireRejectionComment {
            throw AppError.validation("Add a comment explaining the rejection.")
        }
        var updated = self
        updated.status = approvedMinor == nil ? .rejected : .approved
        updated.finalMinor = approvedMinor
        updated.adminComment = comment
        updated.reviewedByUid = uid
        updated.reviewedAt = now
        return updated
    }

    /// The ledger entries of an approved incident. A transfer counts in the week of the decision, which can't be paid or locked
    /// yet for either member. A deduction for nobody counts in the week it happened, like a bonus.
    func transfer(members: [Member], household: Household) throws -> [AdHocReward] {
        guard status == .approved, let finalMinor, let reviewedAt, let reviewedByUid else { return [] }
        let accused = try Self.earningMember(accusedUid, in: members)
        func entry(_ side: String, _ uid: String, _ amount: Int, _ reason: String, at date: Date) -> AdHocReward {
            AdHocReward(
                id: "\(AdHocReward.incidentPrefix)\(id)-\(side)", uid: uid, reason: reason, amountMinor: amount,
                occurredAt: date, week: household.week(containing: date), createdByUid: reviewedByUid
            )
        }
        guard let affectedUid else {
            return [entry(AdHocReward.deductionSide, accusedUid, -finalMinor, summary, at: occurredAt)]
        }
        let affected = try Self.earningMember(affectedUid, in: members)
        let what = category == .bonus ? summary : category.title
        return [
            entry("from", accusedUid, -finalMinor, "\(what) · to \(affected.displayName)", at: reviewedAt),
            entry("to", affectedUid, finalMinor, "\(what) · from \(accused.displayName)", at: reviewedAt),
        ]
    }

    static func earningMember(_ uid: String, in members: [Member]) throws -> Member {
        guard let member = members.first(where: { $0.id == uid }), member.active, !member.isAdmin else {
            let name = members.first { $0.id == uid }?.displayName ?? "This person"
            throw AppError.validation("\(name) isn’t an active member who earns rewards, so no money can be moved.")
        }
        return member
    }

    static func validateAmount(_ minor: Int) throws {
        guard (1...DomainValidation.maxChoreMinor).contains(minor) else {
            throw AppError.validation("Enter an amount greater than zero and within the allowed limit.")
        }
    }
}

struct IncidentDraft: Sendable {
    static let maxVoiceSeconds = 60
    static let maxVoiceBytes = 1_000_000

    let id: String
    let accusedUid: String
    let affectedUid: String?
    let category: MisbehaviorCategory
    let note: String?
    let photo: Data?
    let voice: Data?
    let voiceSeconds: Int
    let amountMinor: Int
    let occurredAt: Date

    /// Tells a retry after a lost reply apart from a report that was changed after it was already saved.
    private var fingerprint: String {
        let parts = [
            accusedUid, affectedUid ?? "", category.rawValue, note ?? "",
            photo.map(DomainValidation.sha256Hex) ?? "", voice.map(DomainValidation.sha256Hex) ?? "",
            "\(amountMinor)", "\(Int(occurredAt.timeIntervalSince1970))",
        ]
        return DomainValidation.sha256Hex(Data(parts.joined(separator: "\u{1F}").utf8))
    }

    /// Checks whether an earlier try already saved this report.
    func matches(_ existing: Incident, createdBy uid: String) throws {
        guard existing.createdByUid == uid, existing.fingerprint == fingerprint else {
            throw AppError.validation("An earlier version of this was already saved. Close this form to see it.")
        }
    }

    /// Reports from members wait for review. What an admin records is approved right away.
    func incident(by uid: String, household: Household, members: [Member], now: Date) throws -> Incident {
        guard let caller = members.first(where: { $0.id == uid }), caller.active else { throw AppError.accessRevoked }
        guard caller.isAdmin || affectedUid == uid else {
            throw AppError.validation("You can only report something that happened to you.")
        }
        guard category != .bonus || (caller.isAdmin && affectedUid != nil) else {
            throw AppError.validation("Only an admin can give a bonus from one member to another.")
        }
        guard accusedUid != affectedUid else { throw AppError.validation("Choose two different family members.") }
        _ = try Incident.earningMember(accusedUid, in: members)
        if let affectedUid { _ = try Incident.earningMember(affectedUid, in: members) }
        try Incident.validateAmount(amountMinor)
        _ = try DomainValidation.completion(occurredAt, household: household, now: now)
        if let photo { try DomainValidation.validateJPEG(photo, label: "Proof") }
        if let voice {
            guard voice.count <= Self.maxVoiceBytes, voice.dropFirst(4).prefix(4) == Data("ftyp".utf8) else {
                throw AppError.validation("The voice recording couldn’t be used. Record it again.")
            }
        }
        let incident = Incident(
            id: id, accusedUid: accusedUid, affectedUid: affectedUid, createdByUid: uid, category: category,
            note: try DomainValidation.optionalText(note, label: "Note", max: DomainValidation.maxAdminCommentLength),
            hasPhoto: photo != nil, voiceSeconds: voice == nil ? nil : voiceSeconds,
            estimatedMinor: amountMinor, occurredAt: occurredAt, createdAt: now, fingerprint: fingerprint
        )
        return caller.isAdmin
            ? try incident.reviewed(approvedMinor: amountMinor, comment: nil, by: uid, household: household, now: now)
            : incident
    }
}

struct IncidentEvidence: Sendable {
    let photo: Data?
    let voice: Data?
}

extension AdHocReward {
    fileprivate static let incidentPrefix = "incident-"
    fileprivate static let deductionSide = "only"

    /// Set on the entries that an approved incident creates.
    var incidentId: String? { Self.incidentId(of: id) }

    /// One side of money that moved between two members, rather than a bonus or deduction for just one.
    var isTransfer: Bool { incidentId != nil && !id.hasSuffix("-\(Self.deductionSide)") }

    private static func incidentId(of rewardId: String) -> String? {
        guard rewardId.hasPrefix(incidentPrefix), let end = rewardId.lastIndex(of: "-") else { return nil }
        let start = rewardId.index(rewardId.startIndex, offsetBy: incidentPrefix.count)
        return start < end ? String(rewardId[start..<end]) : nil
    }

    /// Entries that have to be reversed together, so money taken from one member is never left with the other.
    static func reversedTogether(with rewardId: String) -> [String] {
        if rewardId.hasSuffix("-\(deductionSide)") { return [rewardId] }
        return incidentId(of: rewardId).map { ["\(incidentPrefix)\($0)-from", "\(incidentPrefix)\($0)-to"] } ?? [rewardId]
    }

    func reversed(by uid: String, reason: String?, at date: Date) -> AdHocReward {
        AdHocReward(
            id: id, uid: self.uid, reason: self.reason, amountMinor: amountMinor, occurredAt: occurredAt, week: week,
            createdByUid: createdByUid, reversedAt: date, reversedByUid: uid, reversalReason: reason
        )
    }
}
