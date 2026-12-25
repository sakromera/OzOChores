import CloudKit
import Foundation
#if DEBUG
import UIKit
#endif

/// In-memory backend for unit tests and local simulator UI runs (`--local`).
final class LocalBackend: HouseholdBackend, @unchecked Sendable {
    let supportsSharing = false
    private let lock = NSLock()
    private var uid: String
    private var household: Household?
    private var members: [String: Member] = [:]
    private var chores: [String: Chore] = [:]
    private struct StagedPhotoRecord {
        let uid: String
        let submissionId: String
        let side: PhotoSide
        let sha256: String
        let data: Data
    }

    private var submissions: [String: Submission] = [:]
    private var photos: [String: ([Data], [Data])] = [:]
    private var stagedPhotos: [String: StagedPhotoRecord] = [:]
    private var payouts: [String: RewardPayout] = [:]
    private var deductions: [String: RewardDeduction] = [:]
    private var adHocRewards: [String: AdHocReward] = [:]
    private var incidents: [String: Incident] = [:]
    private var incidentEvidence: [String: IncidentEvidence] = [:]
    var nowProvider: () -> Date = { Date() }
    var uploadPhotoInterceptor: ((String) throws -> Void)?
    var refreshInterceptor: (() throws -> Void)?

    init(uid: String = "local-admin") {
        self.uid = uid
    }

    func switchUser(uid: String) {
        lock.withLock { self.uid = uid }
    }

    func addMember(uid: String, displayName: String, role: String = "member") {
        lock.withLock {
            members[uid] = Member(id: uid, displayName: displayName, role: role, active: true)
        }
    }

    func currentAccountUID() async -> String? {
        lock.withLock { uid }
    }

    func discover() async throws -> DiscoveryResult {
        try lock.withLock {
            guard let household else { return .onboarding(uid: uid) }
            guard let member = members[uid], member.active else {
                if members[uid] == nil {
                    return .needsProfile(household: household, uid: uid)
                }
                return .onboarding(uid: uid)
            }
            return .ready(try snapshotLocked())
        }
    }

    func refresh() async throws -> HouseholdSnapshot {
        try refreshInterceptor?()
        return try lock.withLock { try snapshotLocked() }
    }

    func createHousehold(displayName: String, name: String, currency: String, timeZone: String) async throws -> HouseholdSnapshot {
        let cleanDisplayName = try DomainValidation.text(displayName, label: "Your name")
        let cleanName = try DomainValidation.text(name, label: "Household name")
        let digits = try Household.currencyDigits(for: currency)
        let cleanZone = try DomainValidation.timeZone(timeZone)
        return try lock.withLock {
            guard household == nil else {
                throw AppError.validation("You already belong to a household.")
            }
            household = Household(
                name: cleanName,
                currency: currency,
                digits: digits,
                timeZone: cleanZone,
                createdAt: nowProvider(),
                adminUid: uid
            )
            members[uid] = Member(id: uid, displayName: cleanDisplayName, role: "admin", active: true)
            return try snapshotLocked()
        }
    }

    func completeJoin(displayName: String) async throws -> HouseholdSnapshot {
        let cleanName = try DomainValidation.text(displayName, label: "Your name")
        return try lock.withLock {
            guard household != nil else {
                throw AppError.validation("Create or join a household first.")
            }
            members[uid] = Member(id: uid, displayName: cleanName, role: "member", active: true)
            return try snapshotLocked()
        }
    }

    func leaveHousehold() async throws {
        try lock.withLock {
            let household = try requireHouseholdLocked()
            guard household.adminUid != uid else {
                throw AppError.validation("The household owner cannot leave. Delete the household instead.")
            }
            if let existing = members[uid] {
                members[uid] = Member(
                    id: existing.id,
                    displayName: existing.displayName,
                    role: existing.role,
                    active: false,
                    payoutMethod: existing.payoutMethod,
                    payoutDestination: existing.payoutDestination,
                    payoutLabel: existing.payoutLabel
                )
            }
        }
    }

    func deleteHousehold() async throws {
        try lock.withLock {
            let household = try requireHouseholdLocked()
            guard household.adminUid == uid else {
                throw AppError.validation("Only the household owner can delete the household.")
            }
            self.household = nil
            members.removeAll()
            chores.removeAll()
            submissions.removeAll()
            photos.removeAll()
            stagedPhotos.removeAll()
            payouts.removeAll()
            deductions.removeAll()
            adHocRewards.removeAll()
            incidents.removeAll()
            incidentEvidence.removeAll()
        }
    }

    func acceptShare(metadata: CKShare.Metadata) async throws -> DiscoveryResult {
        throw AppError.message("iCloud sharing is unavailable in local test mode.")
    }

    func acceptShare(url: URL) async throws -> DiscoveryResult {
        _ = try DomainValidation.validateShareURL(url)
        throw AppError.message("iCloud sharing is unavailable in local test mode.")
    }

    func fetchOrCreateShare() async throws -> (CKShare, CKContainer) {
        throw AppError.message("iCloud sharing is unavailable in local test mode.")
    }

    func fetchOrCreateLinkShare() async throws -> (URL, CKShare, CKContainer) {
        throw AppError.message("iCloud sharing is unavailable in local test mode.")
    }

    func isShareLinkActive() async -> Bool { false }

    func saveChore(
        choreId: String,
        isNew: Bool,
        title: String,
        amountMinor: Int,
        details: String?,
        dailyLimit: Int?,
        dailyLimitScope: DailyLimitScope,
        shortTaskThresholdMinutes: Int? = nil
    ) async throws -> HouseholdSnapshot {
        let clean = try DomainValidation.chore(Chore(
            id: choreId,
            title: title,
            amountMinor: amountMinor,
            active: true,
            details: details,
            dailyLimit: dailyLimit,
            dailyLimitScope: dailyLimitScope,
            shortTaskThresholdMinutes: shortTaskThresholdMinutes
        ))
        return try lock.withLock {
            try requireAdminLocked()
            guard isNew || chores[choreId] != nil else {
                throw AppError.validation("Chore not found.")
            }
            chores[choreId] = Chore(
                id: choreId,
                title: clean.title,
                amountMinor: clean.amountMinor,
                active: chores[choreId]?.active ?? true,
                details: clean.details,
                dailyLimit: clean.dailyLimit,
                dailyLimitScope: clean.dailyLimitScope,
                shortTaskThresholdMinutes: clean.shortTaskThresholdMinutes
            )
            return try snapshotLocked()
        }
    }

    func addChores(_ chores: [Chore]) async throws -> HouseholdSnapshot {
        let clean = try chores.map(DomainValidation.chore)
        return try lock.withLock {
            try requireAdminLocked()
            for chore in clean where self.chores[chore.id] == nil {
                self.chores[chore.id] = chore
            }
            return try snapshotLocked()
        }
    }

    func archiveChore(choreId: String) async throws -> HouseholdSnapshot {
        try lock.withLock {
            try requireAdminLocked()
            guard let existing = chores[choreId] else {
                throw AppError.validation("Chore not found.")
            }
            chores[choreId] = Chore(
                id: choreId,
                title: existing.title,
                amountMinor: existing.amountMinor,
                active: false,
                details: existing.details,
                dailyLimit: existing.dailyLimit,
                dailyLimitScope: existing.dailyLimitScope,
                shortTaskThresholdMinutes: existing.shortTaskThresholdMinutes
            )
            return try snapshotLocked()
        }
    }

    func restoreChore(choreId: String) async throws -> HouseholdSnapshot {
        try lock.withLock {
            try requireAdminLocked()
            guard let existing = chores[choreId] else {
                throw AppError.validation("Chore not found.")
            }
            chores[choreId] = Chore(
                id: choreId,
                title: existing.title,
                amountMinor: existing.amountMinor,
                active: true,
                details: existing.details,
                dailyLimit: existing.dailyLimit,
                dailyLimitScope: existing.dailyLimitScope,
                shortTaskThresholdMinutes: existing.shortTaskThresholdMinutes
            )
            return try snapshotLocked()
        }
    }

    func updateHouseholdRules(_ changes: [HouseholdRuleChange]) async throws -> HouseholdSnapshot {
        try lock.withLock {
            try requireAdminLocked()
            var updated = try requireHouseholdLocked()
            updated.rules = try updated.rules(applying: changes, now: nowProvider())
            household = updated
            return try snapshotLocked()
        }
    }

    func updateMemberRole(memberId: String, isAdmin: Bool) async throws -> HouseholdSnapshot {
        try lock.withLock {
            try requireAdminLocked()
            let household = try requireHouseholdLocked()
            guard memberId != household.adminUid else {
                throw AppError.validation("The household owner’s role cannot be changed.")
            }
            guard let existing = members[memberId], existing.active else {
                throw AppError.validation("Member not found.")
            }
            members[memberId] = Member(
                id: existing.id,
                displayName: existing.displayName,
                role: isAdmin ? "admin" : "member",
                active: true,
                payoutMethod: existing.payoutMethod,
                payoutDestination: existing.payoutDestination,
                payoutLabel: existing.payoutLabel
            )
            return try snapshotLocked()
        }
    }

    func updateMemberPayout(
        memberId: String,
        method: PayoutMethodKind?,
        destination: String?,
        label: String?,
        expectedPrevious: MemberPayoutSnapshot? = nil
    ) async throws -> HouseholdSnapshot {
        let parsed: ParsedPayoutInput? = try method.map {
            try PayoutInputParser.parse(method: $0, rawDestination: destination, rawLabel: label)
        }
        return try lock.withLock {
            _ = try requireHouseholdLocked()
            guard let caller = members[uid], caller.active else {
                throw AppError.accessRevoked
            }
            guard caller.isAdmin || memberId == uid else {
                throw AppError.validation("You can only update your own payout method.")
            }
            guard let existing = members[memberId] else {
                throw AppError.validation("Member not found.")
            }
            if let expectedPrevious, existing.payoutSnapshot != expectedPrevious {
                throw AppError.payoutConflict
            }
            members[memberId] = Member(
                id: existing.id,
                displayName: existing.displayName,
                role: existing.role,
                active: existing.active,
                payoutMethod: parsed?.method,
                payoutDestination: parsed?.destination,
                payoutLabel: parsed?.label
            )
            return try snapshotLocked()
        }
    }

    func removeMember(memberId: String) async throws -> HouseholdSnapshot {
        try lock.withLock {
            try requireAdminLocked()
            let household = try requireHouseholdLocked()
            guard memberId != household.adminUid else {
                throw AppError.validation("The household owner cannot be removed.")
            }
            guard let existing = members[memberId] else {
                throw AppError.validation("Member not found.")
            }
            members[memberId] = Member(
                id: existing.id,
                displayName: existing.displayName,
                role: existing.role,
                active: false,
                payoutMethod: existing.payoutMethod,
                payoutDestination: existing.payoutDestination,
                payoutLabel: existing.payoutLabel
            )
            return try snapshotLocked()
        }
    }

    func uploadProofPhoto(
        submissionId: String,
        photoId: String,
        side: PhotoSide,
        capturedAt: Date,
        data: Data
    ) async throws {
        try DomainValidation.validateJPEG(data, label: side.title)
        let digest = DomainValidation.sha256Hex(data)
        try lock.withLock {
            _ = try requireHouseholdLocked()
            guard let member = members[uid], member.active, !member.isAdmin else {
                throw AppError.validation("Family admins review chores and cannot submit chores for rewards.")
            }
            if let interceptor = uploadPhotoInterceptor {
                try interceptor(photoId)
            }
            if let existing = stagedPhotos[photoId] {
                guard existing.uid == uid,
                      existing.submissionId == submissionId,
                      existing.side == side,
                      existing.sha256 == digest else {
                    throw AppError.validation("This photo upload ID is already in use by a different photo.")
                }
                return
            }
            stagedPhotos[photoId] = StagedPhotoRecord(
                uid: uid,
                submissionId: submissionId,
                side: side,
                sha256: digest,
                data: data
            )
        }
    }

    func deleteStagedProofPhotos(photoIds: [String], submissionId: String) async {
        lock.withLock {
            guard submissions[submissionId] == nil else { return }
            for pid in photoIds {
                if let existing = stagedPhotos[pid], existing.uid == uid, existing.submissionId == submissionId {
                    stagedPhotos.removeValue(forKey: pid)
                }
            }
        }
    }

    func submit(
        submissionId: String,
        choreId: String,
        beforeCapturedAt: Date,
        afterCapturedAt: Date,
        expectedMinor: Int,
        before: Data,
        after: Data
    ) async throws -> HouseholdSnapshot {
        try await submitMulti(
            submissionId: submissionId,
            choreId: choreId,
            expectedMinor: expectedMinor,
            before: [StagedProofPhoto(id: "before-\(submissionId)-0", side: .before, capturedAt: beforeCapturedAt, data: before)],
            after: [StagedProofPhoto(id: "after-\(submissionId)-0", side: .after, capturedAt: afterCapturedAt, data: after)]
        )
    }

    func submitMulti(
        submissionId: String,
        choreId: String,
        expectedMinor: Int,
        before: [StagedProofPhoto],
        after: [StagedProofPhoto]
    ) async throws -> HouseholdSnapshot {
        let beforeDataList = before.map(\.data)
        let afterDataList = after.map(\.data)
        let latestAfter = after.map(\.capturedAt).max() ?? Date()
        let fingerprint = DomainValidation.fingerprint(
            choreId: choreId,
            completedAt: latestAfter,
            expectedMinor: expectedMinor,
            before: beforeDataList,
            after: afterDataList
        )
        return try lock.withLock {
            let household = try requireHouseholdLocked()
            guard let member = members[uid], member.active, !member.isAdmin else {
                throw AppError.validation("Family admins review chores and cannot submit chores for rewards.")
            }
            if let existing = submissions[submissionId] {
                guard existing.uid == uid else {
                    throw AppError.validation("This submission ID is already in use.")
                }
                guard existing.fingerprint == fingerprint else { throw AppError.alreadySubmitted }
                return try snapshotLocked()
            }
            try DomainValidation.validateProofSets(
                before: beforeDataList,
                after: afterDataList,
                maxPerSide: household.rules.maxPhotosPerSide
            )
            let (beforeCapturedAt, afterCapturedAt, completedAt, week) = try DomainValidation.validateMultiPhotoTimestamps(
                before: before.map(\.capturedAt),
                after: after.map(\.capturedAt),
                household: household,
                now: nowProvider()
            )
            guard let chore = chores[choreId], chore.active else {
                throw AppError.validation("This chore is no longer active.")
            }
            guard chore.amountMinor == expectedMinor else {
                throw AppError.validation("The chore reward changed. Check the new amount and try again.")
            }
            if let dailyLimit = chore.dailyLimit {
                let targetDay = household.dayKey(for: completedAt)
                let sameDayCount = submissions.values.filter {
                    let matchesScope = chore.dailyLimitScope == .household || $0.uid == uid
                    return matchesScope && $0.choreId == choreId && $0.status != .rejected
                        && household.dayKey(for: $0.completedAt) == targetDay
                }.count
                guard sameDayCount < dailyLimit else {
                    if chore.dailyLimitScope == .household {
                        throw AppError.validation("This chore can be submitted at most \(dailyLimit) time\(dailyLimit == 1 ? "" : "s") per day for the whole family.")
                    }
                    throw AppError.validation("This chore can be submitted at most \(dailyLimit) time\(dailyLimit == 1 ? "" : "s") per day per member.")
                }
            }
            try ensureUnlockedLocked(uid: uid, week: week)
            let allItems = before + after
            guard Set(allItems.map(\.id)).count == allItems.count else {
                throw AppError.validation("Duplicate photo upload IDs detected in this submission.")
            }
            for item in allItems {
                let digest = DomainValidation.sha256Hex(item.data)
                if let existing = stagedPhotos[item.id] {
                    guard existing.uid == uid,
                          existing.submissionId == submissionId,
                          existing.side == item.side,
                          existing.sha256 == digest else {
                        throw AppError.validation("Uploaded photo metadata did not match. Retry sending your submission.")
                    }
                } else {
                    stagedPhotos[item.id] = StagedPhotoRecord(
                        uid: uid,
                        submissionId: submissionId,
                        side: item.side,
                        sha256: digest,
                        data: item.data
                    )
                }
            }
            submissions[submissionId] = Submission(
                id: submissionId,
                uid: uid,
                choreId: choreId,
                title: chore.title,
                amountMinor: chore.amountMinor,
                status: .pending,
                completedAt: completedAt,
                submittedAt: nowProvider(),
                week: week,
                revision: 0,
                fingerprint: fingerprint,
                beforeCapturedAt: beforeCapturedAt,
                afterCapturedAt: afterCapturedAt,
                beforePhotoIds: before.map(\.id),
                afterPhotoIds: after.map(\.id)
            )
            photos[submissionId] = (beforeDataList, afterDataList)
            return try snapshotLocked()
        }
    }

    func correct(submissionId: String, completedAt: Date, revision: Int) async throws -> HouseholdSnapshot {
        try lock.withLock {
            let household = try requireHouseholdLocked()
            guard let member = members[uid], member.active, !member.isAdmin else {
                throw AppError.validation("Family admins review chores and cannot submit chores for rewards.")
            }
            let nextWeek = try DomainValidation.completion(completedAt, household: household, now: nowProvider())
            guard let existing = submissions[submissionId] else {
                throw AppError.validation("Submission not found.")
            }
            guard existing.uid == uid else {
                throw AppError.validation("You cannot change this submission.")
            }
            guard existing.status == .pending else {
                throw AppError.validation("Only pending submissions can be corrected.")
            }
            guard existing.revision == revision else {
                throw AppError.validation("This submission changed. Refresh before updating the completion time.")
            }
            try DomainValidation.validateLateness(
                of: completedAt,
                submittedAt: existing.submittedAt ?? nowProvider(),
                household: household
            )
            try ensureUnlockedLocked(uid: existing.uid, week: existing.week)
            if nextWeek != existing.week {
                try ensureUnlockedLocked(uid: existing.uid, week: nextWeek)
            }
            if let chore = chores[existing.choreId], let dailyLimit = chore.dailyLimit {
                let targetDay = household.dayKey(for: completedAt)
                let sameDayCount = submissions.values.filter {
                    let matchesScope = chore.dailyLimitScope == .household || $0.uid == uid
                    return $0.id != submissionId && matchesScope && $0.choreId == existing.choreId && $0.status != .rejected
                        && household.dayKey(for: $0.completedAt) == targetDay
                }.count
                guard sameDayCount < dailyLimit else {
                    if chore.dailyLimitScope == .household {
                        throw AppError.validation("This chore can be submitted at most \(dailyLimit) time\(dailyLimit == 1 ? "" : "s") per day for the whole family.")
                    }
                    throw AppError.validation("This chore can be submitted at most \(dailyLimit) time\(dailyLimit == 1 ? "" : "s") per day per member.")
                }
            }
            submissions[submissionId] = Submission(
                id: existing.id,
                uid: existing.uid,
                choreId: existing.choreId,
                title: existing.title,
                amountMinor: existing.amountMinor,
                originalAmountMinor: existing.originalAmountMinor,
                status: existing.status,
                completedAt: completedAt,
                submittedAt: existing.submittedAt,
                week: nextWeek,
                revision: existing.revision + 1,
                fingerprint: existing.fingerprint,
                rejectionReason: existing.rejectionReason,
                adminComment: existing.adminComment,
                reviewHistory: existing.reviewHistory,
                photosPurged: existing.photosPurged,
                beforeCapturedAt: existing.beforeCapturedAt,
                afterCapturedAt: existing.afterCapturedAt,
                reviewedByUid: existing.reviewedByUid,
                beforePhotoIds: existing.beforePhotoIds,
                afterPhotoIds: existing.afterPhotoIds
            )
            return try snapshotLocked()
        }
    }

    func withdrawSubmission(submissionId: String, revision: Int) async throws -> HouseholdSnapshot {
        try lock.withLock {
            guard let member = members[uid], member.active, !member.isAdmin else {
                throw AppError.validation("Family admins cannot withdraw member submissions.")
            }
            guard let existing = submissions[submissionId] else {
                throw AppError.validation("Submission not found.")
            }
            guard existing.uid == uid else {
                throw AppError.validation("You can only withdraw your own submissions.")
            }
            guard existing.status == .pending else {
                throw AppError.validation("Only pending submissions can be withdrawn.")
            }
            guard existing.revision == revision else {
                throw AppError.validation("This submission changed. Refresh before withdrawing.")
            }
            try ensureUnlockedLocked(uid: existing.uid, week: existing.week)
            submissions.removeValue(forKey: submissionId)
            photos.removeValue(forKey: submissionId)
            for pid in existing.beforePhotoIds + existing.afterPhotoIds {
                stagedPhotos.removeValue(forKey: pid)
            }
            return try snapshotLocked()
        }
    }

    func review(
        submissionId: String,
        status: SubmissionStatus,
        revision: Int,
        rejectionReason: String?,
        grantedAmountMinor: Int? = nil
    ) async throws -> HouseholdSnapshot {
        guard status == .approved || status == .rejected else {
            throw AppError.validation("Invalid review status.")
        }
        if status == .approved, let grantedAmountMinor {
            guard (0...DomainValidation.maxChoreMinor).contains(grantedAmountMinor) else {
                throw AppError.validation("Reward override must be 0 or greater and within the allowed limit.")
            }
        }
        let cleanComment = try DomainValidation.optionalText(
            rejectionReason,
            label: "Comment",
            max: DomainValidation.maxAdminCommentLength
        )
        return try lock.withLock {
            try requireAdminLocked()
            if try requireHouseholdLocked().rules.requireRejectionComment && status == .rejected && cleanComment == nil {
                throw AppError.validation("Add a comment explaining the rejection.")
            }
            guard let existing = submissions[submissionId] else {
                throw AppError.validation("Submission not found.")
            }
            guard existing.uid != uid else {
                throw AppError.validation("Family admins cannot review their own submissions.")
            }
            try ensureUnlockedLocked(uid: existing.uid, week: existing.week)
            let usualAmount = existing.usualAmountMinor
            let targetAmount: Int = status == .approved
                ? (grantedAmountMinor ?? existing.amountMinor)
                : usualAmount

            if existing.status == status
                && existing.amountMinor == targetAmount
                && existing.displayComment == cleanComment {
                return try snapshotLocked()
            }
            guard existing.status != .rejected else {
                throw AppError.validation("Ask the member to submit again.")
            }
            guard existing.revision == revision else {
                throw AppError.validation("The submission changed. Check the latest details before reviewing it.")
            }
            var history = existing.reviewHistory
            if history.isEmpty && existing.status != .pending {
                history.append(ReviewRecord(
                    status: existing.status,
                    comment: existing.displayComment,
                    reviewedByUid: existing.reviewedByUid,
                    reviewedAt: existing.completedAt,
                    grantedAmountMinor: existing.status == .approved ? existing.amountMinor : nil
                ))
            }
            history.append(ReviewRecord(
                status: status,
                comment: cleanComment,
                reviewedByUid: uid,
                reviewedAt: nowProvider(),
                grantedAmountMinor: status == .approved ? targetAmount : nil
            ))
            let storedOriginal: Int? = if status == .approved && (existing.originalAmountMinor != nil || targetAmount != usualAmount) {
                usualAmount
            } else {
                existing.originalAmountMinor
            }
            submissions[submissionId] = Submission(
                id: existing.id,
                uid: existing.uid,
                choreId: existing.choreId,
                title: existing.title,
                amountMinor: targetAmount,
                originalAmountMinor: storedOriginal,
                status: status,
                completedAt: existing.completedAt,
                submittedAt: existing.submittedAt,
                week: existing.week,
                revision: existing.revision + 1,
                fingerprint: existing.fingerprint,
                rejectionReason: status == .rejected ? cleanComment : nil,
                adminComment: cleanComment,
                reviewHistory: history,
                photosPurged: existing.photosPurged,
                beforeCapturedAt: existing.beforeCapturedAt,
                afterCapturedAt: existing.afterCapturedAt,
                reviewedByUid: uid,
                beforePhotoIds: existing.beforePhotoIds,
                afterPhotoIds: existing.afterPhotoIds
            )
            return try snapshotLocked()
        }
    }

    func proof(submissionId: String) async throws -> (Data, Data) {
        let sets = try await proofSets(submissionId: submissionId)
        guard let b = sets.before.first, let a = sets.after.first else {
            throw AppError.message("Proof photos not found.")
        }
        return (b, a)
    }

    func proofSets(submissionId: String) async throws -> (before: [Data], after: [Data]) {
        try lock.withLock {
            guard let member = members[uid], member.active, let submission = submissions[submissionId] else {
                throw AppError.validation("You cannot view this proof.")
            }
            guard member.isAdmin || submission.uid == uid else {
                throw AppError.validation("You cannot view this proof.")
            }
            guard !submission.photosPurged else {
                throw AppError.validation("Proof photos for this paid week were cleared to save iCloud storage.")
            }
            if !submission.beforePhotoIds.isEmpty || !submission.afterPhotoIds.isEmpty {
                let before = submission.beforePhotoIds.compactMap { stagedPhotos[$0]?.data }
                let after = submission.afterPhotoIds.compactMap { stagedPhotos[$0]?.data }
                guard before.count == submission.beforePhotoIds.count,
                      after.count == submission.afterPhotoIds.count,
                      !before.isEmpty, !after.isEmpty else {
                    throw AppError.message("One or more proof photos could not be loaded.")
                }
                return (before, after)
            }
            guard let pair = photos[submissionId], !pair.0.isEmpty, !pair.1.isEmpty else {
                throw AppError.message("Proof photos not found.")
            }
            return (pair.0, pair.1)
        }
    }

    func purgePaidWeekPhotos(uid targetUID: String, week: String) async throws -> HouseholdSnapshot {
        try lock.withLock {
            try requireAdminLocked()
            let key = "\(week)_\(targetUID)"
            guard let payout = payouts[key], payout.state == "paid", payout.paidAt != nil else {
                throw AppError.validation("Only photos from paid weeks can be cleared.")
            }
            for (id, sub) in submissions where sub.uid == targetUID && sub.week == week && !sub.photosPurged {
                submissions[id] = Submission(
                    id: sub.id,
                    uid: sub.uid,
                    choreId: sub.choreId,
                    title: sub.title,
                    amountMinor: sub.amountMinor,
                    originalAmountMinor: sub.originalAmountMinor,
                    status: sub.status,
                    completedAt: sub.completedAt,
                    submittedAt: sub.submittedAt,
                    week: sub.week,
                    revision: sub.revision,
                    fingerprint: sub.fingerprint,
                    rejectionReason: sub.rejectionReason,
                    adminComment: sub.adminComment,
                    reviewHistory: sub.reviewHistory,
                    photosPurged: true,
                    beforeCapturedAt: sub.beforeCapturedAt,
                    afterCapturedAt: sub.afterCapturedAt,
                    reviewedByUid: sub.reviewedByUid
                )
                photos.removeValue(forKey: id)
                for pid in sub.beforePhotoIds + sub.afterPhotoIds {
                    stagedPhotos.removeValue(forKey: pid)
                }
            }
            return try snapshotLocked()
        }
    }

    func addDeduction(
        deductionId: String,
        uid targetUID: String,
        reason: String,
        amountMinor: Int,
        occurredAt: Date
    ) async throws -> HouseholdSnapshot {
        let cleanReason = try DomainValidation.text(reason, label: "Reason", max: 120)
        guard (1...DomainValidation.maxChoreMinor).contains(amountMinor) else {
            throw AppError.validation("Enter a deduction amount greater than zero and within the allowed limit.")
        }
        return try lock.withLock {
            try requireAdminLocked()
            let household = try requireHouseholdLocked()
            guard targetUID != household.adminUid && targetUID != uid else {
                throw AppError.validation("Deductions can only be applied to family members.")
            }
            if deductions[deductionId] != nil {
                return try snapshotLocked()
            }
            let week = try DomainValidation.completion(occurredAt, household: household, now: nowProvider())
            try ensureUnlockedLocked(uid: targetUID, week: week)
            deductions[deductionId] = RewardDeduction(
                id: deductionId,
                uid: targetUID,
                reason: cleanReason,
                amountMinor: amountMinor,
                occurredAt: occurredAt,
                week: week,
                createdByUid: uid
            )
            return try snapshotLocked()
        }
    }

    func removeDeduction(deductionId: String) async throws -> HouseholdSnapshot {
        try lock.withLock {
            try requireAdminLocked()
            guard let existing = deductions[deductionId] else {
                return try snapshotLocked()
            }
            try ensureUnlockedLocked(uid: existing.uid, week: existing.week)
            deductions.removeValue(forKey: deductionId)
            return try snapshotLocked()
        }
    }

    func recordEarlyPayment(_ payment: EarlyPayment) async throws -> HouseholdSnapshot {
        try lock.withLock {
            try requireAdminLocked()
            let household = try requireHouseholdLocked()
            guard payment.uid != household.adminUid && payment.uid != uid else {
                throw AppError.validation("Family admins cannot pay rewards to themselves.")
            }
            if let existing = deductions[payment.id] {
                guard existing.uid == payment.uid, existing.week == payment.week, existing.amountMinor == payment.amountMinor else {
                    throw AppError.validation("This payment was already recorded as \(household.money(existing.amountMinor)). Undo it in the week’s activity to change it.")
                }
                return try snapshotLocked()
            }
            try DomainValidation.validateEarlyPayment(
                payment,
                target: rewardWeekLocked(uid: payment.uid, week: payment.week),
                household: household
            )
            deductions[payment.id] = RewardDeduction(
                id: payment.id,
                uid: payment.uid,
                reason: RewardDeduction.paymentReason(payment.method),
                amountMinor: payment.amountMinor,
                occurredAt: nowProvider(),
                week: payment.week,
                createdByUid: uid,
                isPayment: true,
                paymentMethod: payment.method
            )
            return try snapshotLocked()
        }
    }

    private func rewardWeekLocked(uid targetUID: String, week: String) -> RewardWeek? {
        RewardLedger.weeks(
            submissions: Array(submissions.values),
            payouts: Array(payouts.values),
            deductions: Array(deductions.values),
            adHocRewards: Array(adHocRewards.values),
            household: household,
            now: nowProvider()
        ).first { $0.uid == targetUID && $0.week == week }
    }

    func addAdHocReward(
        rewardId: String,
        uid targetUID: String,
        reason: String,
        amountMinor: Int,
        occurredAt: Date
    ) async throws -> HouseholdSnapshot {
        let cleanReason = try DomainValidation.text(reason, label: "Reason", max: 120)
        guard amountMinor != 0, abs(amountMinor) <= DomainValidation.maxChoreMinor else {
            throw AppError.validation("Enter a non-zero reward amount within the allowed limit.")
        }
        return try lock.withLock {
            try requireAdminLocked()
            let household = try requireHouseholdLocked()
            guard targetUID != household.adminUid && targetUID != uid else {
                throw AppError.validation("Ad-hoc rewards can only be given to non-admin family members.")
            }
            guard let target = members[targetUID] else {
                throw AppError.validation("Member not found.")
            }
            guard target.active else {
                throw AppError.validation("Ad-hoc rewards can only be given to active family members.")
            }
            guard !target.isAdmin else {
                throw AppError.validation("Ad-hoc rewards can only be given to non-admin family members.")
            }
            let week = try DomainValidation.completion(occurredAt, household: household, now: nowProvider())
            if let existing = adHocRewards[rewardId] {
                guard existing.uid == targetUID,
                      existing.amountMinor == amountMinor,
                      existing.week == week,
                      existing.reason == cleanReason else {
                    throw AppError.validation("A different reward was already recorded from this form. Refresh Rewards to review or reverse it.")
                }
                return try snapshotLocked()
            }
            try ensureUnlockedLocked(uid: targetUID, week: week)
            adHocRewards[rewardId] = AdHocReward(
                id: rewardId,
                uid: targetUID,
                reason: cleanReason,
                amountMinor: amountMinor,
                occurredAt: occurredAt,
                week: week,
                createdByUid: uid
            )
            return try snapshotLocked()
        }
    }

    func reverseAdHocReward(rewardId: String, reason: String?) async throws -> HouseholdSnapshot {
        let cleanReason = try DomainValidation.optionalText(reason, label: "Reversal reason", max: 120)
        return try lock.withLock {
            try requireAdminLocked()
            let existing = AdHocReward.reversedTogether(with: rewardId).compactMap { adHocRewards[$0] }
            guard !existing.isEmpty else {
                throw AppError.validation("Reward not found.")
            }
            let open = existing.filter { !$0.isReversed }
            for reward in open { try ensureUnlockedLocked(uid: reward.uid, week: reward.week) }
            for reward in open {
                adHocRewards[reward.id] = reward.reversed(by: uid, reason: cleanReason, at: nowProvider())
            }
            return try snapshotLocked()
        }
    }

    func createIncident(_ draft: IncidentDraft) async throws -> HouseholdSnapshot {
        try lock.withLock {
            let household = try requireHouseholdLocked()
            if let existing = incidents[draft.id] {
                try draft.matches(existing, createdBy: uid)
                return try snapshotLocked()
            }
            try saveLocked(try draft.incident(by: uid, household: household, members: Array(members.values), now: nowProvider()))
            incidentEvidence[draft.id] = IncidentEvidence(photo: draft.photo, voice: draft.voice)
            return try snapshotLocked()
        }
    }

    func reviewIncident(incidentId: String, approvedMinor: Int?, comment: String?) async throws -> HouseholdSnapshot {
        try lock.withLock {
            try requireAdminLocked()
            guard let existing = incidents[incidentId] else { throw AppError.validation("Report not found.") }
            try saveLocked(try existing.reviewed(
                approvedMinor: approvedMinor,
                comment: comment,
                by: uid,
                household: try requireHouseholdLocked(),
                now: nowProvider()
            ))
            return try snapshotLocked()
        }
    }

    func incidentEvidence(incidentId: String) async throws -> IncidentEvidence {
        try lock.withLock {
            guard let incident = incidents[incidentId], let evidence = incidentEvidence[incidentId],
                  members[uid]?.isAdmin == true || incident.involves(uid) else {
                throw AppError.validation("You cannot view this report.")
            }
            return evidence
        }
    }

    private func saveLocked(_ incident: Incident) throws {
        let entries = try incident.transfer(members: Array(members.values), household: try requireHouseholdLocked())
        for entry in entries { try ensureUnlockedLocked(uid: entry.uid, week: entry.week) }
        for entry in entries { adHocRewards[entry.id] = entry }
        incidents[incident.id] = incident
    }

    func preparePayout(uid targetUID: String, week: String, expectedMinor: Int) async throws -> HouseholdSnapshot {
        try lock.withLock {
            try requireAdminLocked()
            try validatePayableWeekLocked(targetUID: targetUID, week: week, expectedMinor: expectedMinor)
            let key = "\(week)_\(targetUID)"
            if payouts[key]?.state != "prepared" {
                payouts[key] = RewardPayout(
                    id: key,
                    uid: targetUID,
                    week: week,
                    state: "prepared",
                    payoutId: UUID().uuidString,
                    lockedMinor: expectedMinor,
                    paidAt: nil,
                    paidMinor: nil
                )
            }
            return try snapshotLocked()
        }
    }

    func oneStepPay(
        uid targetUID: String,
        week: String,
        expectedMinor: Int,
        paymentMethod: PayoutMethodKind? = nil
    ) async throws -> HouseholdSnapshot {
        try lock.withLock {
            try requireAdminLocked()
            try validatePayableWeekLocked(targetUID: targetUID, week: week, expectedMinor: expectedMinor)
            let key = "\(week)_\(targetUID)"
            if let existing = payouts[key], existing.state == "prepared" || existing.payoutId != nil {
                throw AppError.validation("This week is locked for payment. Refresh and confirm the locked payout instead.")
            }
            payouts[key] = RewardPayout(
                id: key,
                uid: targetUID,
                week: week,
                state: "paid",
                payoutId: payouts[key]?.payoutId ?? UUID().uuidString,
                lockedMinor: expectedMinor,
                paidAt: nowProvider(),
                paidMinor: expectedMinor,
                paidByUid: uid,
                paymentMethod: paymentMethod
            )
            return try snapshotLocked()
        }
    }

    func pay(
        uid targetUID: String,
        week: String,
        expectedMinor: Int,
        payoutId: String,
        paymentMethod: PayoutMethodKind? = nil
    ) async throws -> HouseholdSnapshot {
        try lock.withLock {
            try requireAdminLocked()
            let key = "\(week)_\(targetUID)"
            guard let existing = payouts[key] else {
                throw AppError.validation("Check the latest prepared payment.")
            }
            if existing.state == "paid" && existing.payoutId == payoutId {
                return try snapshotLocked()
            }
            guard existing.state != "paid", existing.paidAt == nil else {
                throw AppError.validation("This reward week has already been paid.")
            }
            guard existing.state == "prepared", existing.payoutId == payoutId, let lockedMinor = existing.lockedMinor else {
                throw AppError.validation("Check the latest prepared payment.")
            }
            guard lockedMinor == expectedMinor else {
                throw AppError.validation("The weekly total changed. Check the latest balance.")
            }
            payouts[key] = RewardPayout(
                id: existing.id,
                uid: existing.uid,
                week: existing.week,
                state: "paid",
                payoutId: existing.payoutId,
                lockedMinor: lockedMinor,
                paidAt: nowProvider(),
                paidMinor: lockedMinor,
                paidByUid: uid,
                paymentMethod: paymentMethod
            )
            return try snapshotLocked()
        }
    }

    func cancelPayout(uid targetUID: String, week: String, payoutId: String) async throws -> HouseholdSnapshot {
        try lock.withLock {
            try requireAdminLocked()
            let key = "\(week)_\(targetUID)"
            guard let existing = payouts[key], existing.state != "open" else {
                return try snapshotLocked()
            }
            guard existing.state != "paid", existing.paidAt == nil else {
                throw AppError.validation("This reward week has already been paid.")
            }
            guard existing.payoutId == payoutId else {
                throw AppError.validation("The prepared payment changed. Check the latest details.")
            }
            payouts[key] = RewardPayout(
                id: existing.id,
                uid: existing.uid,
                week: existing.week,
                state: "open",
                payoutId: nil,
                lockedMinor: nil,
                paidAt: nil,
                paidMinor: nil
            )
            return try snapshotLocked()
        }
    }

    private func validatePayableWeekLocked(targetUID: String, week: String, expectedMinor: Int) throws {
        let household = try requireHouseholdLocked()
        if targetUID == household.adminUid || targetUID == uid {
            throw AppError.validation("Family admins cannot pay rewards to themselves.")
        }
        guard week < household.week(containing: nowProvider()) else {
            throw AppError.validation("Only closed weeks can be paid.")
        }
        guard let target = rewardWeekLocked(uid: targetUID, week: week) else {
            throw AppError.validation("No rewards for this week.")
        }
        guard target.paidAt == nil else {
            throw AppError.validation("This reward week has already been paid.")
        }
        guard target.approvedMinor == expectedMinor else {
            throw AppError.validation("The weekly total changed. Check the latest balance.")
        }
        guard target.isSettledEarly || (target.pendingCount == 0 && target.approvedMinor > 0) else {
            throw AppError.validation("Review every chore of this week first, and check that there’s something to pay.")
        }
    }

    private func requireHouseholdLocked() throws -> Household {
        guard let household else { throw AppError.validation("Create or join a household first.") }
        return household
    }

    private func requireAdminLocked() throws {
        guard let member = members[uid], member.active, member.isAdmin else {
            throw AppError.validation("Only a household admin can do this.")
        }
    }

    private func ensureUnlockedLocked(uid targetUID: String, week: String) throws {
        guard let payout = payouts["\(week)_\(targetUID)"], payout.state != "open" else { return }
        if payout.state == "paid" || payout.paidAt != nil {
            throw AppError.validation("This reward week has already been paid.")
        }
        throw AppError.validation("This week is locked while a parent pays it.")
    }

    private func snapshotLocked() throws -> HouseholdSnapshot {
        let household = try requireHouseholdLocked()
        guard let member = members[uid], member.active else {
            throw AppError.accessRevoked
        }
        return HouseholdSnapshot(
            uid: uid,
            household: household,
            member: member,
            isOwner: household.adminUid == uid,
            members: Array(members.values),
            chores: Array(chores.values),
            submissions: Array(submissions.values),
            payouts: Array(payouts.values),
            deductions: Array(deductions.values),
            adHocRewards: Array(adHocRewards.values),
            incidents: Array(incidents.values)
        )
    }
}

#if DEBUG
extension LocalBackend {
    static func demoSeeded(asMember: Bool = false) -> LocalBackend {
        let backend = LocalBackend(uid: asMember ? "kid-alex" : "admin-dad")
        let now = Date()
        let cal = Calendar(identifier: .gregorian)
        let lastWeekDate = cal.date(byAdding: .day, value: -8, to: now) ?? now
        let twoWeeksAgo = cal.date(byAdding: .day, value: -15, to: now) ?? now
        let household = Household(
            id: "demo-household",
            name: "Our Family",
            currency: "USD",
            digits: 2,
            timeZone: TimeZone.current.identifier,
            createdAt: cal.date(byAdding: .day, value: -30, to: now) ?? now,
            adminUid: "admin-dad"
        )
        let thisWeek = household.week(containing: now)
        let lastWeek = household.week(containing: lastWeekDate)
        let earlierWeek = household.week(containing: twoWeeksAgo)

        /// A kitchen counter with things on it, so pages with photos look the way they do with real ones.
        func makeSamplePhoto(_ things: [(symbol: String, x: Double, y: Double, size: Double, turn: Double, color: UIColor)]) -> Data {
            UIGraphicsImageRenderer(size: CGSize(width: 600, height: 800)).jpegData(withCompressionQuality: 0.85) { ctx in
                UIColor(hue: 0.11, saturation: 0.12, brightness: 0.95, alpha: 1).setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: 600, height: 800))
                UIColor(hue: 0.08, saturation: 0.36, brightness: 0.74, alpha: 1).setFill()
                ctx.fill(CGRect(x: 0, y: 440, width: 600, height: 360))
                for thing in things {
                    let configuration = UIImage.SymbolConfiguration(pointSize: thing.size)
                    guard let image = UIImage(systemName: thing.symbol, withConfiguration: configuration)?.withTintColor(thing.color) else { continue }
                    ctx.cgContext.saveGState()
                    ctx.cgContext.translateBy(x: thing.x, y: thing.y)
                    ctx.cgContext.rotate(by: thing.turn)
                    image.draw(at: CGPoint(x: -image.size.width / 2, y: -image.size.height / 2))
                    ctx.cgContext.restoreGState()
                }
            }
        }

        let beforePhoto = makeSamplePhoto([
            ("frying.pan.fill", 190, 330, 130, -0.2, .darkGray), ("takeoutbag.and.cup.and.straw.fill", 440, 340, 120, 0.15, .systemRed),
            ("mug.fill", 110, 520, 90, 0.5, .systemBlue), ("fork.knife", 280, 520, 100, 1.2, .gray), ("cup.and.saucer.fill", 460, 530, 100, -0.3, .white),
        ])
        let afterPhoto = makeSamplePhoto([
            ("sink.fill", 300, 400, 200, 0, .systemGray), ("sparkles", 130, 300, 100, 0, .systemYellow), ("sparkles", 480, 540, 80, 0, .white),
        ])
        let brokenPhoto = makeSamplePhoto([("headphones", 300, 420, 240, 0.7, .darkGray)])

        backend.lock.withLock {
            backend.household = household
            backend.members = [
                "admin-dad": Member(id: "admin-dad", displayName: "Dad", role: "admin"),
                "admin-mom": Member(id: "admin-mom", displayName: "Mom", role: "admin"),
                "kid-alex": Member(id: "kid-alex", displayName: "Alex", role: "member", payoutMethod: .appleCash, payoutDestination: "+15550101234"),
                "kid-maya": Member(id: "kid-maya", displayName: "Maya", role: "member", payoutMethod: .venmo, payoutDestination: "maya-chores"),
                "kid-sam": Member(id: "kid-sam", displayName: "Sam", role: "member", payoutMethod: .cash),
            ]
            backend.chores = [
                "c1": Chore(id: "c1", title: "Kitchen Dinner Cleanup", amountMinor: 800, active: true, details: "Clear table, load dishwasher, and wipe counters.", dailyLimit: 1, dailyLimitScope: .household),
                "c2": Chore(id: "c2", title: "Make Your Bed", amountMinor: 300, active: true, details: "Straighten duvet, fluff pillows, clear clutter.", dailyLimit: 1, dailyLimitScope: .perMember),
                "c3": Chore(id: "c3", title: "Tidy Living Room Sofa & Cushions", amountMinor: 500, active: true, details: "Straighten cushions, fold throws, wipe coffee table.", dailyLimit: 1, dailyLimitScope: .household),
                "c4": Chore(id: "c4", title: "Clean Bathroom Sink & Mirror", amountMinor: 500, active: true, details: "Wipe mirror streak-free, scrub sink, fold hand towel.", dailyLimit: 1, dailyLimitScope: .perMember),
                "c5": Chore(id: "c5", title: "Organize Entry Hallway & Shoe Rack", amountMinor: 400, active: true, details: "Pair all shoes neatly on rack and clear floor.", dailyLimit: 1, dailyLimitScope: .household),
                "c6": Chore(id: "c6", title: "Vacuum Living Room & Rug", amountMinor: 700, active: true, details: "Clear floor items and vacuum rugs and corners.", dailyLimit: 1, dailyLimitScope: .household),
            ]
            let twoHoursAgo = cal.date(byAdding: .hour, value: -2, to: now) ?? now
            let oneHourAgo = cal.date(byAdding: .hour, value: -1, to: now) ?? now
            let thirtyMinsAgo = cal.date(byAdding: .minute, value: -30, to: now) ?? now
            backend.submissions = [
                "s1": Submission(id: "s1", uid: "kid-alex", choreId: "c1", title: "Kitchen Dinner Cleanup", amountMinor: 800, status: .pending, completedAt: thirtyMinsAgo, week: thisWeek, revision: 0, fingerprint: "demo1", beforeCapturedAt: oneHourAgo, afterCapturedAt: thirtyMinsAgo),
                "s2": Submission(id: "s2", uid: "kid-alex", choreId: "c2", title: "Make Your Bed", amountMinor: 300, status: .approved, completedAt: twoHoursAgo, week: thisWeek, revision: 1, fingerprint: "demo2", reviewedByUid: "admin-mom"),
                "s3": Submission(id: "s3", uid: "kid-alex", choreId: "c3", title: "Tidy Living Room Sofa & Cushions", amountMinor: 500, status: .approved, completedAt: twoHoursAgo, week: thisWeek, revision: 1, fingerprint: "demo3", reviewedByUid: "admin-dad"),
                "s4": Submission(id: "s4", uid: "kid-maya", choreId: "c4", title: "Clean Bathroom Sink & Mirror", amountMinor: 500, status: .approved, completedAt: oneHourAgo, week: thisWeek, revision: 1, fingerprint: "demo4", reviewedByUid: "admin-dad"),
                "s5": Submission(id: "s5", uid: "kid-sam", choreId: "c5", title: "Organize Entry Hallway & Shoe Rack", amountMinor: 400, status: .approved, completedAt: twoHoursAgo, week: thisWeek, revision: 1, fingerprint: "demo5", reviewedByUid: "admin-mom"),
                "s6": Submission(id: "s6", uid: "kid-alex", choreId: "c1", title: "Kitchen Dinner Cleanup", amountMinor: 1800, status: .approved, completedAt: lastWeekDate, week: lastWeek, revision: 1, fingerprint: "demo6", reviewedByUid: "admin-dad"),
                "s7": Submission(id: "s7", uid: "kid-maya", choreId: "c6", title: "Vacuum Living Room & Rug", amountMinor: 1400, status: .approved, completedAt: lastWeekDate, week: lastWeek, revision: 1, fingerprint: "demo7", reviewedByUid: "admin-dad"),
                "s8": Submission(id: "s8", uid: "kid-alex", choreId: "c6", title: "Vacuum Living Room & Rug", amountMinor: 2200, status: .approved, completedAt: twoWeeksAgo, week: earlierWeek, revision: 1, fingerprint: "demo8", reviewedByUid: "admin-dad"),
            ]
            backend.photos["s1"] = ([beforePhoto], [afterPhoto])
            backend.photos["s2"] = ([beforePhoto], [afterPhoto])
            backend.deductions = [
                "d1": RewardDeduction(id: "d1", uid: "kid-sam", reason: "Screen time rule broken", amountMinor: 100, occurredAt: oneHourAgo, week: thisWeek, createdByUid: "admin-dad")
            ]
            backend.incidents = [
                "i1": Incident(
                    id: "i1", accusedUid: "kid-alex", affectedUid: "kid-maya", createdByUid: "kid-maya", category: .tookOrBroke,
                    note: "Alex broke my headphones.", hasPhoto: true, voiceSeconds: nil, estimatedMinor: 1000,
                    occurredAt: twoHoursAgo, createdAt: oneHourAgo, fingerprint: "demo-i1"
                )
            ]
            backend.incidentEvidence["i1"] = IncidentEvidence(photo: brokenPhoto, voice: nil)
            backend.payouts = [
                "\(earlierWeek)_kid-alex": RewardPayout(id: "\(earlierWeek)_kid-alex", uid: "kid-alex", week: earlierWeek, state: "paid", payoutId: "pay-1", lockedMinor: 2200, paidAt: lastWeekDate, paidMinor: 2200, paidByUid: "admin-dad", paymentMethod: .appleCash)
            ]
        }
        return backend
    }
}
#endif
