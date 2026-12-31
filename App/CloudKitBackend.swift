import CloudKit
import Foundation

struct HouseholdSnapshot: Equatable, Codable, Sendable {
    let uid: String
    let household: Household
    let member: Member
    let isOwner: Bool
    let members: [Member]
    let chores: [Chore]
    let submissions: [Submission]
    let payouts: [RewardPayout]
    let deductions: [RewardDeduction]
    let adHocRewards: [AdHocReward]
    let incidents: [Incident]

    init(
        uid: String,
        household: Household,
        member: Member,
        isOwner: Bool,
        members: [Member],
        chores: [Chore],
        submissions: [Submission],
        payouts: [RewardPayout],
        deductions: [RewardDeduction] = [],
        adHocRewards: [AdHocReward] = [],
        incidents: [Incident] = []
    ) {
        self.uid = uid
        self.household = household
        self.member = member
        self.isOwner = isOwner
        self.members = members
        self.chores = chores
        self.submissions = submissions
        self.payouts = payouts
        self.deductions = deductions
        self.adHocRewards = adHocRewards
        self.incidents = incidents
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        uid = try c.decode(String.self, forKey: .uid)
        household = try c.decode(Household.self, forKey: .household)
        member = try c.decode(Member.self, forKey: .member)
        isOwner = try c.decode(Bool.self, forKey: .isOwner)
        members = try c.decode([Member].self, forKey: .members)
        chores = try c.decode([Chore].self, forKey: .chores)
        submissions = try c.decode([Submission].self, forKey: .submissions)
        payouts = try c.decode([RewardPayout].self, forKey: .payouts)
        deductions = try c.decodeIfPresent([RewardDeduction].self, forKey: .deductions) ?? []
        adHocRewards = try c.decodeIfPresent([AdHocReward].self, forKey: .adHocRewards) ?? []
        incidents = try c.decodeIfPresent([Incident].self, forKey: .incidents) ?? []
    }
}

enum DiscoveryResult: Sendable {
    case iCloudUnavailable(String)
    case onboarding(uid: String)
    case needsProfile(household: Household, uid: String)
    case ready(HouseholdSnapshot)
}

struct StagedProofPhoto: Sendable {
    let id: String
    let side: PhotoSide
    let capturedAt: Date
    let data: Data
}

protocol HouseholdBackend: AnyObject, Sendable {
    var supportsSharing: Bool { get }
    func currentAccountUID() async -> String?
    func discover() async throws -> DiscoveryResult
    func refresh() async throws -> HouseholdSnapshot
    func createHousehold(displayName: String, name: String, currency: String, timeZone: String) async throws -> HouseholdSnapshot
    func completeJoin(displayName: String) async throws -> HouseholdSnapshot
    func leaveHousehold() async throws
    func deleteHousehold() async throws
    func acceptShare(metadata: CKShare.Metadata) async throws -> DiscoveryResult
    func acceptShare(url: URL) async throws -> DiscoveryResult
    func fetchOrCreateShare() async throws -> (CKShare, CKContainer)
    func fetchOrCreateLinkShare() async throws -> (URL, CKShare, CKContainer)
    func isShareLinkActive() async -> Bool
    func saveChore(
        choreId: String,
        isNew: Bool,
        title: String,
        amountMinor: Int,
        details: String?,
        dailyLimit: Int?,
        dailyLimitScope: DailyLimitScope,
        shortTaskThresholdMinutes: Int?
    ) async throws -> HouseholdSnapshot
    /// Adds every chore or none. Chores whose ID already exists are left exactly as they are, so it is safe to repeat.
    func addChores(_ chores: [Chore]) async throws -> HouseholdSnapshot
    func archiveChore(choreId: String) async throws -> HouseholdSnapshot
    func restoreChore(choreId: String) async throws -> HouseholdSnapshot
    func updateHouseholdRules(_ changes: [HouseholdRuleChange]) async throws -> HouseholdSnapshot
    func updateMemberRole(memberId: String, isAdmin: Bool) async throws -> HouseholdSnapshot
    func updateMemberPayout(
        memberId: String,
        method: PayoutMethodKind?,
        destination: String?,
        label: String?,
        expectedPrevious: MemberPayoutSnapshot?
    ) async throws -> HouseholdSnapshot
    func removeMember(memberId: String) async throws -> HouseholdSnapshot
    func uploadProofPhoto(
        submissionId: String,
        photoId: String,
        side: PhotoSide,
        capturedAt: Date,
        data: Data
    ) async throws
    func deleteStagedProofPhotos(photoIds: [String], submissionId: String) async
    func submitMulti(
        submissionId: String,
        choreId: String,
        expectedMinor: Int,
        before: [StagedProofPhoto],
        after: [StagedProofPhoto]
    ) async throws -> HouseholdSnapshot
    func submit(
        submissionId: String,
        choreId: String,
        beforeCapturedAt: Date,
        afterCapturedAt: Date,
        expectedMinor: Int,
        before: Data,
        after: Data
    ) async throws -> HouseholdSnapshot
    func correct(submissionId: String, completedAt: Date, revision: Int) async throws -> HouseholdSnapshot
    func withdrawSubmission(submissionId: String, revision: Int) async throws -> HouseholdSnapshot
    func review(
        submissionId: String,
        status: SubmissionStatus,
        revision: Int,
        rejectionReason: String?,
        grantedAmountMinor: Int?
    ) async throws -> HouseholdSnapshot
    func proof(submissionId: String) async throws -> (Data, Data)
    func proofSets(submissionId: String) async throws -> (before: [Data], after: [Data])
    func purgePaidWeekPhotos(uid: String, week: String) async throws -> HouseholdSnapshot
    func addDeduction(
        deductionId: String,
        uid: String,
        reason: String,
        amountMinor: Int,
        occurredAt: Date
    ) async throws -> HouseholdSnapshot
    func removeDeduction(deductionId: String) async throws -> HouseholdSnapshot
    /// Records money handed over for the current week without closing it. Undone with `removeDeduction`.
    func recordEarlyPayment(_ payment: EarlyPayment) async throws -> HouseholdSnapshot
    func addAdHocReward(
        rewardId: String,
        uid: String,
        reason: String,
        amountMinor: Int,
        occurredAt: Date
    ) async throws -> HouseholdSnapshot
    /// Undoes a bonus or deduction. For an incident's transfer, both members' entries are undone together.
    func reverseAdHocReward(rewardId: String, reason: String?) async throws -> HouseholdSnapshot
    /// Sends a member's report for review. When an admin records it, the money moves right away.
    func createIncident(_ draft: IncidentDraft) async throws -> HouseholdSnapshot
    /// Approves with a final amount and moves the money, or rejects when `approvedMinor` is nil.
    func reviewIncident(incidentId: String, approvedMinor: Int?, comment: String?) async throws -> HouseholdSnapshot
    func incidentEvidence(incidentId: String) async throws -> IncidentEvidence
    func preparePayout(uid: String, week: String, expectedMinor: Int) async throws -> HouseholdSnapshot
    func oneStepPay(uid: String, week: String, expectedMinor: Int, paymentMethod: PayoutMethodKind?) async throws -> HouseholdSnapshot
    func pay(uid: String, week: String, expectedMinor: Int, payoutId: String, paymentMethod: PayoutMethodKind?) async throws -> HouseholdSnapshot
    func cancelPayout(uid: String, week: String, payoutId: String) async throws -> HouseholdSnapshot
}

actor CloudKitBackend: HouseholdBackend {
    static let containerID = "iCloud.com.sakromera.ozochores"

    private enum RecordType {
        static let household = "Household"
        static let member = "Member"
        static let chore = "Chore"
        static let submission = "Submission"
        static let submissionPhoto = "SubmissionPhoto"
        static let payout = "RewardPayout"
        static let deduction = "RewardDeduction"
        static let adHocReward = "AdHocReward"
        static let choreDayLock = "ChoreDayLock"
        static let incident = "Incident"
    }

    private static let metadataKeys: [CKRecord.FieldKey] = [
        "name", "currency", "digits", "timeZone", "createdAt", "adminUid", "rulesJson",
        "uid", "displayName", "role", "memberActive", "payoutMethod", "payoutDestination", "payoutCardNumber", "payoutLabel",
        "title", "amountMinor", "active", "details", "dailyLimit", "dailyLimitScope", "shortTaskThresholdMinutes",
        "choreId", "status", "completedAt", "submittedAt", "reviewedAt", "reviewedByUid", "week", "revision", "fingerprint", "rejectionReason", "adminComment", "reviewHistoryJson", "originalAmountMinor", "photosPurged", "beforeCapturedAt", "afterCapturedAt", "beforePhotoIds", "afterPhotoIds",
        "reason", "occurredAt", "createdByUid", "isPayment", "reversedAt", "reversedByUid", "reversalReason",
        "state", "payoutId", "lockedMinor", "paidAt", "paidMinor", "paidByUid", "paymentMethod", "touchNonce",
        "incidentJson",
    ]

    nonisolated let supportsSharing = true
    private let containerIdentifier: String
    /// Made when it's first needed, because a Mac refuses it to unit tests, which don't have the iCloud entitlement.
    private lazy var container = CKContainer(identifier: containerIdentifier)
    private var activeDatabase: CKDatabase?
    private var activeZoneID: CKRecordZone.ID?
    private var activeIsOwner = false
    private var activeIsAdmin = false
    private var currentUID: String?
    private var cachedRecords: [CKRecord.ID: CKRecord] = [:]
    private var zoneChangeToken: CKServerChangeToken?
    private var cacheContextToken = UUID()
    private var isFetchingZone = false
    private var zoneFetchWaiters: [CheckedContinuation<Void, Never>] = []
    private var registeredSubscriptionScopes: Set<Int> = []

    init(containerIdentifier: String = CloudKitBackend.containerID) {
        self.containerIdentifier = containerIdentifier
    }

    func currentAccountUID() async -> String? {
        guard (try? await container.accountStatus()) == .available else { return nil }
        return try? await container.userRecordID().recordName
    }

    func discover() async throws -> DiscoveryResult {
        do {
            let status = try await container.accountStatus()
            try Task.checkCancellation()
            switch status {
            case .available:
                break
            case .noAccount:
                clearContext()
                return .iCloudUnavailable("Sign in to iCloud in Settings on this iPhone to sync chores with your family.")
            case .restricted:
                clearContext()
                return .iCloudUnavailable("iCloud is restricted on this iPhone. Check Screen Time or device settings.")
            case .temporarilyUnavailable, .couldNotDetermine:
                // Thrown like being offline, so a household that's already on screen stays there.
                throw AppError.message("iCloud is temporarily unavailable. Check your connection and try again.")
            @unknown default:
                clearContext()
                return .iCloudUnavailable("iCloud is currently unavailable on this iPhone.")
            }

            let uid = try await container.userRecordID().recordName
            try Task.checkCancellation()

            if let found = try await locateHousehold(in: container.privateCloudDatabase) {
                try Task.checkCancellation()
                cachedRecords.removeAll()
                zoneChangeToken = nil
                cacheContextToken = UUID()
                let result = try await loadOrPromptProfile(
                    database: container.privateCloudDatabase,
                    zoneID: found.zoneID,
                    uid: uid,
                    isOwner: true,
                    allowReactivation: false
                )
                try Task.checkCancellation()
                currentUID = uid
                activeDatabase = container.privateCloudDatabase
                activeZoneID = found.zoneID
                activeIsOwner = true
                activeIsAdmin = true
                registerSubscriptionBestEffort(in: container.privateCloudDatabase)
                return result
            }

            if let found = try await locateHousehold(in: container.sharedCloudDatabase) {
                try Task.checkCancellation()
                cachedRecords.removeAll()
                zoneChangeToken = nil
                cacheContextToken = UUID()
                let result = try await loadOrPromptProfile(
                    database: container.sharedCloudDatabase,
                    zoneID: found.zoneID,
                    uid: uid,
                    isOwner: false,
                    allowReactivation: false
                )
                try Task.checkCancellation()
                if case .onboarding = result {
                    // Clean up the removed member's shared-zone link so they are free to create or join another household.
                    let shareID = CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: found.zoneID)
                    _ = try? await container.sharedCloudDatabase.deleteRecord(withID: shareID)
                    clearContext()
                    currentUID = uid
                    return result
                }
                currentUID = uid
                activeDatabase = container.sharedCloudDatabase
                activeZoneID = found.zoneID
                activeIsOwner = false
                if case .ready(let snap) = result {
                    activeIsAdmin = snap.member.isAdmin
                } else {
                    activeIsAdmin = false
                }
                registerSubscriptionBestEffort(in: container.sharedCloudDatabase)
                return result
            }

            try Task.checkCancellation()
            clearContext()
            currentUID = uid
            return .onboarding(uid: uid)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw mapError(error)
        }
    }

    func refresh() async throws -> HouseholdSnapshot {
        do {
            let context = try requireContext()
            switch try await container.accountStatus() {
            case .available:
                break
            case .temporarilyUnavailable, .couldNotDetermine:
                // Not a sign of another account, so the household and anything being typed stay on screen.
                throw AppError.message("iCloud is temporarily unavailable. Check your connection and try again.")
            default:
                throw AppError.accountChanged
            }
            let liveUID = try await container.userRecordID().recordName
            guard liveUID == context.uid else {
                throw AppError.accountChanged
            }
            let snapshot = try await fetchSnapshot(
                database: context.database,
                zoneID: context.zoneID,
                uid: context.uid,
                isOwner: context.isOwner,
                incremental: true
            )
            activeIsAdmin = snapshot.member.isAdmin
            registerSubscriptionBestEffort(in: context.database)
            return snapshot
        } catch let error as CKError where error.code == .zoneNotFound || error.code == .userDeletedZone || error.code == .permissionFailure {
            throw AppError.accessRevoked
        } catch {
            throw mapError(error)
        }
    }

    func createHousehold(displayName: String, name: String, currency: String, timeZone: String) async throws -> HouseholdSnapshot {
        let cleanDisplayName = try DomainValidation.text(displayName, label: "Your name")
        let cleanName = try DomainValidation.text(name, label: "Household name")
        let digits = try Household.currencyDigits(for: currency)
        let cleanZone = try DomainValidation.timeZone(timeZone)

        do {
            let uid: String
            if let existing = currentUID {
                uid = existing
            } else {
                uid = try await container.userRecordID().recordName
                currentUID = uid
            }

            let existingPrivate = try await locateHousehold(in: container.privateCloudDatabase)
            if let existingPrivate {
                // Resume cleanly if a previous create already committed on iCloud.
                cachedRecords.removeAll()
                zoneChangeToken = nil
                cacheContextToken = UUID()
                activeDatabase = container.privateCloudDatabase
                activeZoneID = existingPrivate.zoneID
                activeIsOwner = true
                activeIsAdmin = true
                return try await fetchSnapshot(
                    database: container.privateCloudDatabase,
                    zoneID: existingPrivate.zoneID,
                    uid: uid,
                    isOwner: true,
                    incremental: false
                )
            }
            let existingShared = try await locateHousehold(in: container.sharedCloudDatabase)
            if existingShared != nil {
                throw AppError.validation("You already belong to a household. Leave it first in Family settings.")
            }

            // Deterministic owner zone prevents concurrent or retried creates from making duplicate households.
            let zone = CKRecordZone(zoneName: "OzOChoresHousehold")
            let savedZone = try await container.privateCloudDatabase.save(zone)

            let createdAt = Date()
            let householdRecord = CKRecord(
                recordType: RecordType.household,
                recordID: CKRecord.ID(recordName: "household", zoneID: savedZone.zoneID)
            )
            householdRecord["name"] = cleanName as CKRecordValue
            householdRecord["currency"] = currency as CKRecordValue
            householdRecord["digits"] = Int64(digits) as CKRecordValue
            householdRecord["timeZone"] = cleanZone as CKRecordValue
            householdRecord["createdAt"] = createdAt as CKRecordValue
            householdRecord["adminUid"] = uid as CKRecordValue

            let memberRecord = CKRecord(
                recordType: RecordType.member,
                recordID: memberRecordID(uid: uid, zoneID: savedZone.zoneID)
            )
            memberRecord["uid"] = uid as CKRecordValue
            memberRecord["displayName"] = cleanDisplayName as CKRecordValue
            memberRecord["role"] = "admin" as CKRecordValue
            memberRecord["memberActive"] = Int64(1) as CKRecordValue

            let confirmed = try await saveRecords([householdRecord, memberRecord], in: container.privateCloudDatabase)

            cachedRecords.removeAll()
            for record in confirmed {
                cachedRecords[record.recordID] = record
            }
            zoneChangeToken = nil
            cacheContextToken = UUID()
            activeDatabase = container.privateCloudDatabase
            activeZoneID = savedZone.zoneID
            activeIsOwner = true
            activeIsAdmin = true
            registerSubscriptionBestEffort(in: container.privateCloudDatabase)

            let household = Household(
                id: savedZone.zoneID.zoneName,
                name: cleanName,
                currency: currency,
                digits: digits,
                timeZone: cleanZone,
                createdAt: createdAt,
                adminUid: uid
            )
            let adminMember = Member(id: uid, displayName: cleanDisplayName, role: "admin", active: true)
            return HouseholdSnapshot(
                uid: uid,
                household: household,
                member: adminMember,
                isOwner: true,
                members: [adminMember],
                chores: [],
                submissions: [],
                payouts: []
            )
        } catch {
            throw mapError(error)
        }
    }

    func acceptShare(metadata: CKShare.Metadata) async throws -> DiscoveryResult {
        do {
            let status = try await container.accountStatus()
            guard status == .available else {
                clearContext()
                return .iCloudUnavailable("Sign in to iCloud in Settings on this iPhone to accept a family invite.")
            }
            let uid = try await container.userRecordID().recordName

            let targetZoneID = metadata.share.recordID.zoneID
            if let existingPrivate = try await locateHousehold(in: container.privateCloudDatabase),
               existingPrivate.zoneID != targetZoneID {
                throw AppError.validation("You already belong to a household. Leave or delete it first in Settings.")
            }
            if let existingShared = try await locateHousehold(in: container.sharedCloudDatabase),
               existingShared.zoneID != targetZoneID {
                throw AppError.validation("You already belong to a household. Leave it first in Settings.")
            }

            let accepted = try await container.accept(metadata)
            let zoneID = accepted.recordID.zoneID
            let isOwner = zoneID.ownerName == CKCurrentUserDefaultName || zoneID.ownerName == uid
            let database = isOwner ? container.privateCloudDatabase : container.sharedCloudDatabase
            cachedRecords.removeAll()
            zoneChangeToken = nil
            cacheContextToken = UUID()
            currentUID = uid
            activeDatabase = database
            activeZoneID = zoneID
            activeIsOwner = isOwner
            let result = try await loadOrPromptProfile(
                database: database,
                zoneID: zoneID,
                uid: uid,
                isOwner: isOwner,
                allowReactivation: true
            )
            if case .ready(let snap) = result {
                activeIsAdmin = snap.member.isAdmin
            } else {
                activeIsAdmin = isOwner
            }
            registerSubscriptionBestEffort(in: database)
            return result
        } catch {
            throw mapError(error)
        }
    }

    func completeJoin(displayName: String) async throws -> HouseholdSnapshot {
        let cleanName = try DomainValidation.text(displayName, label: "Your name")
        do {
            let context = try requireContext()
            let recordID = memberRecordID(uid: context.uid, zoneID: context.zoneID)
            let record: CKRecord
            if let existing = try await fetchOptionalRecord(id: recordID, in: context.database) {
                record = existing
            } else {
                record = CKRecord(recordType: RecordType.member, recordID: recordID)
                record["uid"] = context.uid as CKRecordValue
                record["role"] = (context.isOwner ? "admin" : "member") as CKRecordValue
            }
            record["displayName"] = cleanName as CKRecordValue
            record["memberActive"] = Int64(1) as CKRecordValue
            try await saveRecords([record], in: context.database)
            let snapshot = try await fetchSnapshot(
                database: context.database,
                zoneID: context.zoneID,
                uid: context.uid,
                isOwner: context.isOwner,
                incremental: true
            )
            activeIsAdmin = snapshot.member.isAdmin
            return snapshot
        } catch {
            throw mapError(error)
        }
    }

    func leaveHousehold() async throws {
        do {
            let context = try requireContext()
            guard !context.isOwner else {
                throw AppError.validation("The household owner cannot leave. Delete the household instead.")
            }
            if let memberRecord = try? await fetchOptionalRecord(
                id: memberRecordID(uid: context.uid, zoneID: context.zoneID),
                in: context.database
            ) {
                memberRecord["memberActive"] = Int64(0) as CKRecordValue
                try? await saveRecords([memberRecord], in: context.database)
            }
            let shareID = CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: context.zoneID)
            _ = try await context.database.deleteRecord(withID: shareID)
            clearContext()
        } catch {
            throw mapError(error)
        }
    }

    func deleteHousehold() async throws {
        do {
            let context = try requireContext()
            guard context.isOwner else {
                throw AppError.validation("Only the household owner can delete the household.")
            }
            _ = try await container.privateCloudDatabase.deleteRecordZone(withID: context.zoneID)
            clearContext()
        } catch {
            throw mapError(error)
        }
    }

    func acceptShare(url: URL) async throws -> DiscoveryResult {
        let validURL = try DomainValidation.validateShareURL(url)
        do {
            let metadata = try await container.shareMetadata(for: validURL)
            return try await acceptShare(metadata: metadata)
        } catch {
            throw mapError(error)
        }
    }

    func fetchOrCreateShare() async throws -> (CKShare, CKContainer) {
        do {
            let context = try requireContext()
            guard context.isOwner else {
                throw AppError.validation("Only the household owner can manage iCloud sharing.")
            }
            let shareID = CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: context.zoneID)
            if let existing = try await fetchOptionalRecord(id: shareID, in: context.database) as? CKShare {
                return (existing, container)
            }
            let householdRecord = try await context.database.record(
                for: CKRecord.ID(recordName: "household", zoneID: context.zoneID)
            )
            let householdName = householdRecord["name"] as? String ?? "OzOChores"
            let share = CKShare(recordZoneID: context.zoneID)
            share[CKShare.SystemFieldKey.title] = "\(householdName) Chores" as CKRecordValue
            share.publicPermission = .none
            let saved = try await context.database.save(share)
            guard let savedShare = saved as? CKShare else {
                throw AppError.message("Could not prepare iCloud family sharing.")
            }
            return (savedShare, container)
        } catch {
            throw mapError(error)
        }
    }

    func fetchOrCreateLinkShare() async throws -> (URL, CKShare, CKContainer) {
        do {
            let context = try requireContext()
            guard context.isOwner else {
                throw AppError.validation("Only the household owner can invite family members.")
            }
            let shareID = CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: context.zoneID)
            let share: CKShare
            if let existing = try await fetchOptionalRecord(id: shareID, in: context.database) as? CKShare {
                share = existing
            } else {
                let householdRecord = try await context.database.record(
                    for: CKRecord.ID(recordName: "household", zoneID: context.zoneID)
                )
                let householdName = householdRecord["name"] as? String ?? "OzOChores"
                share = CKShare(recordZoneID: context.zoneID)
                share[CKShare.SystemFieldKey.title] = "\(householdName) Chores" as CKRecordValue
            }
            let savedShare: CKShare
            if share.publicPermission != .readWrite || share.url == nil {
                share.publicPermission = .readWrite
                guard let updated = try await context.database.save(share) as? CKShare else {
                    throw AppError.message("Could not prepare iCloud family invite link.")
                }
                savedShare = updated
            } else {
                savedShare = share
            }
            guard let url = savedShare.url else {
                throw AppError.message("iCloud did not return an invitation link. Try again.")
            }
            return (url, savedShare, container)
        } catch {
            throw mapError(error)
        }
    }

    func isShareLinkActive() async -> Bool {
        guard let context = try? requireContext(), context.isOwner else { return false }
        let shareID = CKRecord.ID(recordName: CKRecordNameZoneWideShare, zoneID: context.zoneID)
        guard let share = try? await fetchOptionalRecord(id: shareID, in: context.database) as? CKShare else {
            return false
        }
        return share.publicPermission == .readWrite
    }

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
        do {
            let context = try requireContext()
            guard context.isAdmin else {
                throw AppError.validation("Only a household admin can manage chores.")
            }
            let recordID = choreRecordID(choreId, zoneID: context.zoneID)
            let record: CKRecord
            if isNew {
                if let existing = try await fetchOptionalRecord(id: recordID, in: context.database) {
                    record = existing
                } else {
                    record = CKRecord(recordType: RecordType.chore, recordID: recordID)
                    record["active"] = Int64(1) as CKRecordValue
                }
            } else {
                record = try await context.database.record(for: recordID)
            }
            fill(record, with: clean)
            let confirmed = try await saveRecords([record], in: context.database)
            return try snapshotAfterCommit(saving: confirmed, deleting: [], context: context)
        } catch {
            throw mapError(error)
        }
    }

    private func fill(_ record: CKRecord, with chore: Chore) {
        record["title"] = chore.title as CKRecordValue
        record["amountMinor"] = Int64(chore.amountMinor) as CKRecordValue
        record["details"] = chore.details as CKRecordValue?
        record["dailyLimit"] = chore.dailyLimit.map(Int64.init) as CKRecordValue?
        record["dailyLimitScope"] = chore.dailyLimitScope.rawValue as CKRecordValue
        record["shortTaskThresholdMinutes"] = chore.shortTaskThresholdMinutes.map(Int64.init) as CKRecordValue?
        record["assignedToUid"] = nil
    }

    func addChores(_ chores: [Chore]) async throws -> HouseholdSnapshot {
        let clean = try chores.map(DomainValidation.chore)
        do {
            let context = try requireContext()
            for attempt in 0..<3 {
                let caller = try parseMember(try await context.database.record(
                    for: memberRecordID(uid: context.uid, zoneID: context.zoneID)
                ))
                guard caller.active else { throw AppError.accessRevoked }
                guard context.isOwner || caller.isAdmin else {
                    throw AppError.validation("Only a household admin can manage chores.")
                }
                // Already there means an earlier try reached iCloud, or another admin added it first.
                var existing: [CKRecord] = []
                var new: [CKRecord] = []
                let found = try await context.database.records(for: clean.map { choreRecordID($0.id, zoneID: context.zoneID) })
                for chore in clean {
                    let recordID = choreRecordID(chore.id, zoneID: context.zoneID)
                    switch found[recordID] {
                    case .success(let record):
                        existing.append(record)
                    case .failure(let error as CKError) where error.code == .unknownItem:
                        let record = CKRecord(recordType: RecordType.chore, recordID: recordID)
                        record["active"] = Int64(1) as CKRecordValue
                        fill(record, with: chore)
                        new.append(record)
                    case .failure(let error):
                        throw error
                    case nil:
                        throw AppError.message("Could not check your chores in iCloud. Please try again.")
                    }
                }
                guard context.contextToken == cacheContextToken else { throw AppError.accountChanged }
                do {
                    let confirmed = new.isEmpty ? [] : try await saveRecords(new, in: context.database)
                    // A sync during the save may already have brought in newer copies of the existing ones.
                    let unseen = existing.filter { cachedRecords[$0.recordID] == nil }
                    return try snapshotAfterCommit(saving: unseen + confirmed, deleting: [], context: context)
                } catch let ckError as CKError where attempt < 2 && isRetryableServerConflict(ckError) {
                    continue
                }
            }
            throw AppError.message("Another admin is adding chores. Please try again.")
        } catch {
            throw mapError(error)
        }
    }

    func archiveChore(choreId: String) async throws -> HouseholdSnapshot {
        try await setChoreActive(choreId: choreId, active: false)
    }

    func restoreChore(choreId: String) async throws -> HouseholdSnapshot {
        try await setChoreActive(choreId: choreId, active: true)
    }

    private func setChoreActive(choreId: String, active: Bool) async throws -> HouseholdSnapshot {
        do {
            let context = try requireContext()
            guard context.isAdmin else {
                throw AppError.validation("Only a household admin can manage chores.")
            }
            let record = try await context.database.record(for: choreRecordID(choreId, zoneID: context.zoneID))
            record["active"] = Int64(active ? 1 : 0) as CKRecordValue
            let confirmed = try await saveRecords([record], in: context.database)
            return try snapshotAfterCommit(saving: confirmed, deleting: [], context: context)
        } catch {
            throw mapError(error)
        }
    }

    func updateHouseholdRules(_ changes: [HouseholdRuleChange]) async throws -> HouseholdSnapshot {
        do {
            let context = try requireContext()
            let caller = try parseMember(try await context.database.record(
                for: memberRecordID(uid: context.uid, zoneID: context.zoneID)
            ))
            guard caller.active else { throw AppError.accessRevoked }
            guard context.isOwner || caller.isAdmin else {
                throw AppError.validation("Only a household admin can change house rules.")
            }
            // iCloud's own timestamps stop a phone with a slow clock from moving days that have already begun.
            let records = try await fetchAllMetadataRecords(in: context.database, zoneID: context.zoneID, incremental: true)
            let now = max(Date(), records.compactMap(\.modificationDate).max() ?? .distantPast)
            for attempt in 0..<3 {
                let record = try await context.database.record(
                    for: CKRecord.ID(recordName: "household", zoneID: context.zoneID)
                )
                guard context.contextToken == cacheContextToken else { throw AppError.accountChanged }
                record["rulesJson"] = try parseHousehold(record).rules(applying: changes, now: now).json() as CKRecordValue
                do {
                    let confirmed = try await saveRecords([record], in: context.database)
                    return try snapshotAfterCommit(saving: confirmed, deleting: [], context: context)
                } catch let ckError as CKError where attempt < 2 && isRetryableServerConflict(ckError) {
                    continue
                }
            }
            throw AppError.message("Another admin is changing the house rules. Please try again.")
        } catch {
            throw mapError(error)
        }
    }

    func updateMemberRole(memberId: String, isAdmin: Bool) async throws -> HouseholdSnapshot {
        do {
            let context = try requireContext()
            guard context.isOwner else {
                throw AppError.validation("Only the household owner can change member roles.")
            }
            guard memberId != context.uid else {
                throw AppError.validation("The household owner’s role cannot be changed.")
            }
            let record = try await context.database.record(for: memberRecordID(uid: memberId, zoneID: context.zoneID))
            record["role"] = (isAdmin ? "admin" : "member") as CKRecordValue
            let confirmed = try await saveRecords([record], in: context.database)
            return try snapshotAfterCommit(saving: confirmed, deleting: [], context: context)
        } catch {
            throw mapError(error)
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
        do {
            let context = try requireContext()
            // Verify live caller role and active status from CloudKit instead of relying solely on cached context.isAdmin.
            let callerRecord = try await context.database.record(
                for: memberRecordID(uid: context.uid, zoneID: context.zoneID)
            )
            let caller = try parseMember(callerRecord)
            guard caller.active else {
                throw AppError.accessRevoked
            }
            let liveIsAdmin = context.isOwner || caller.isAdmin
            guard liveIsAdmin || memberId == context.uid else {
                throw AppError.validation("You can only update your own payout method.")
            }

            let targetRecord: CKRecord = if memberId == context.uid {
                callerRecord
            } else {
                try await context.database.record(for: memberRecordID(uid: memberId, zoneID: context.zoneID))
            }
            let liveTarget = try parseMember(targetRecord)
            if let expectedPrevious, liveTarget.payoutSnapshot != expectedPrevious {
                throw AppError.payoutConflict
            }
            guard context.contextToken == cacheContextToken else {
                throw AppError.accountChanged
            }
            targetRecord["payoutMethod"] = parsed?.method.rawValue as CKRecordValue?
            // Card numbers go in a field that's encrypted on this device before it's sent to iCloud.
            let card = PayoutInputParser.cardNumber(from: parsed?.destination)
            targetRecord["payoutDestination"] = (card == nil ? parsed?.destination : nil) as CKRecordValue?
            targetRecord.encryptedValues["payoutCardNumber"] = card as CKRecordValue?
            targetRecord["payoutLabel"] = parsed?.label as CKRecordValue?
            let confirmed = try await saveRecords([targetRecord], in: context.database)
            return try snapshotAfterCommit(saving: confirmed, deleting: [], context: context)
        } catch {
            throw mapError(error)
        }
    }

    func removeMember(memberId: String) async throws -> HouseholdSnapshot {
        do {
            let context = try requireContext()
            guard context.isOwner else {
                throw AppError.validation("Only the household owner can remove members.")
            }
            guard memberId != context.uid else {
                throw AppError.validation("The household owner cannot be removed.")
            }
            let record = try await context.database.record(for: memberRecordID(uid: memberId, zoneID: context.zoneID))
            record["memberActive"] = Int64(0) as CKRecordValue
            let confirmed = try await saveRecords([record], in: context.database)
            return try snapshotAfterCommit(saving: confirmed, deleting: [], context: context)
        } catch {
            throw mapError(error)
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
        do {
            let context = try requireContext()
            guard !context.isAdmin else {
                throw AppError.validation("Family admins review chores and cannot submit chores for rewards.")
            }
            let recID = submissionPhotoRecordID(photoId, zoneID: context.zoneID)
            if let existing = try await fetchOptionalRecord(id: recID, in: context.database) {
                if existing["uid"] as? String == context.uid,
                   existing["submissionId"] as? String == submissionId,
                   existing["side"] as? String == side.rawValue,
                   existing["sha256"] as? String == digest {
                    return
                }
                throw AppError.validation("This photo upload ID is already in use by a different photo.")
            }
            let tempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("proof-\(UUID().uuidString).jpg")
            defer { try? FileManager.default.removeItem(at: tempURL) }
            try data.write(to: tempURL, options: [.atomic, .completeFileProtection])

            let record = CKRecord(recordType: RecordType.submissionPhoto, recordID: recID)
            record["submissionId"] = submissionId as CKRecordValue
            record["uid"] = context.uid as CKRecordValue
            record["side"] = side.rawValue as CKRecordValue
            record["capturedAt"] = capturedAt as CKRecordValue
            record["sha256"] = digest as CKRecordValue
            record["photoAsset"] = CKAsset(fileURL: tempURL)
            _ = try await saveRecords([record], in: context.database)
        } catch {
            throw mapError(error)
        }
    }

    func deleteStagedProofPhotos(photoIds: [String], submissionId: String) async {
        guard !photoIds.isEmpty, let context = try? requireContext(), !context.isAdmin else { return }
        // Never delete photos belonging to an already-finalized submission.
        if (try? await fetchOptionalRecord(id: submissionRecordID(submissionId, zoneID: context.zoneID), in: context.database)) != nil {
            return
        }
        var deletableIDs: [CKRecord.ID] = []
        for pid in Set(photoIds) {
            let recID = submissionPhotoRecordID(pid, zoneID: context.zoneID)
            if let existing = try? await fetchOptionalRecord(id: recID, in: context.database),
               existing["uid"] as? String == context.uid,
               existing["submissionId"] as? String == submissionId {
                deletableIDs.append(recID)
            }
        }
        guard !deletableIDs.isEmpty else { return }
        _ = try? await modifyRecords(saving: [], deleting: deletableIDs, in: context.database)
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

        do {
            let context = try requireContext()
            guard !context.isAdmin else {
                throw AppError.validation("Family admins review chores and cannot submit chores for rewards.")
            }
            let subRecordID = submissionRecordID(submissionId, zoneID: context.zoneID)

            if let existing = try await fetchOptionalRecord(id: subRecordID, in: context.database) {
                let existingUID = existing["uid"] as? String
                let existingFingerprint = existing["fingerprint"] as? String
                guard existingUID == context.uid else {
                    throw AppError.validation("This submission ID is already in use.")
                }
                guard existingFingerprint == fingerprint else { throw AppError.alreadySubmitted }
                return try await fetchSnapshot(
                    database: context.database,
                    zoneID: context.zoneID,
                    uid: context.uid,
                    isOwner: context.isOwner,
                    incremental: true
                )
            }

            let householdRecord = try await context.database.record(
                for: CKRecord.ID(recordName: "household", zoneID: context.zoneID)
            )
            let household = try parseHousehold(householdRecord)
            try DomainValidation.validateProofSets(
                before: beforeDataList,
                after: afterDataList,
                maxPerSide: household.rules.maxPhotosPerSide
            )
            let (beforeCapturedAt, afterCapturedAt, completedAt, week) = try DomainValidation.validateMultiPhotoTimestamps(
                before: before.map(\.capturedAt),
                after: after.map(\.capturedAt),
                household: household
            )

            let choreRecord = try await context.database.record(for: choreRecordID(choreId, zoneID: context.zoneID))
            let chore = try parseChore(choreRecord)
            guard chore.active else {
                throw AppError.validation("This chore is no longer active.")
            }
            guard chore.amountMinor == expectedMinor else {
                throw AppError.validation("The chore reward changed. Check the new amount and try again.")
            }

            let ledgerRecord = try await prepareOpenLedgerRecord(
                uid: context.uid,
                week: week,
                database: context.database,
                zoneID: context.zoneID
            )

            var extraLockRecords: [CKRecord] = []
            if let dailyLimit = chore.dailyLimit {
                let targetDay = household.dayKey(for: completedAt)
                if chore.dailyLimitScope == .household {
                    // Versioned household-day lock ensures two members racing simultaneously cannot both bypass a family daily limit.
                    extraLockRecords.append(try await prepareChoreDayLockRecord(
                        choreId: choreId,
                        dayKey: targetDay,
                        database: context.database,
                        zoneID: context.zoneID
                    ))
                }
                let records = try await fetchAllMetadataRecords(in: context.database, zoneID: context.zoneID, incremental: true)
                let existingSubmissions = records.filter { $0.recordType == RecordType.submission }.compactMap { try? parseSubmission($0) }
                let countToday = existingSubmissions.filter {
                    let matchesScope = chore.dailyLimitScope == .household || $0.uid == context.uid
                    return matchesScope && $0.choreId == choreId && $0.status != .rejected
                        && household.dayKey(for: $0.completedAt) == targetDay
                }.count
                guard countToday < dailyLimit else {
                    if chore.dailyLimitScope == .household {
                        throw AppError.validation("This chore can be submitted at most \(dailyLimit) time\(dailyLimit == 1 ? "" : "s") per day for the whole family.")
                    }
                    throw AppError.validation("This chore can be submitted at most \(dailyLimit) time\(dailyLimit == 1 ? "" : "s") per day per member.")
                }
            }

            // Ensure every photo ID is unique within the submission and matches its verified content digest in CloudKit.
            let allStagedPhotos = before + after
            guard Set(allStagedPhotos.map(\.id)).count == allStagedPhotos.count else {
                throw AppError.validation("Duplicate photo upload IDs detected in this submission.")
            }

            let tempDir = FileManager.default.temporaryDirectory
            var tempURLs: [URL] = []
            defer {
                for url in tempURLs { try? FileManager.default.removeItem(at: url) }
            }

            var missingPhotoRecords: [CKRecord] = []
            for photo in allStagedPhotos {
                let recID = submissionPhotoRecordID(photo.id, zoneID: context.zoneID)
                let expectedDigest = DomainValidation.sha256Hex(photo.data)
                if let existing = try await fetchOptionalRecord(id: recID, in: context.database) {
                    guard existing["uid"] as? String == context.uid,
                          existing["submissionId"] as? String == submissionId,
                          existing["side"] as? String == photo.side.rawValue,
                          existing["sha256"] as? String == expectedDigest else {
                        throw AppError.validation("Uploaded photo metadata did not match. Retry sending your submission.")
                    }
                } else {
                    let fileURL = tempDir.appendingPathComponent("proof-\(UUID().uuidString).jpg")
                    try photo.data.write(to: fileURL, options: [.atomic, .completeFileProtection])
                    tempURLs.append(fileURL)
                    let photoRecord = CKRecord(recordType: RecordType.submissionPhoto, recordID: recID)
                    photoRecord["submissionId"] = submissionId as CKRecordValue
                    photoRecord["uid"] = context.uid as CKRecordValue
                    photoRecord["side"] = photo.side.rawValue as CKRecordValue
                    photoRecord["capturedAt"] = photo.capturedAt as CKRecordValue
                    photoRecord["sha256"] = expectedDigest as CKRecordValue
                    photoRecord["photoAsset"] = CKAsset(fileURL: fileURL)
                    missingPhotoRecords.append(photoRecord)
                }
            }

            // Keep first before/after photo on legacy Submission asset fields for backwards compatibility.
            let legacyBeforeURL = tempDir.appendingPathComponent("before-\(UUID().uuidString).jpg")
            let legacyAfterURL = tempDir.appendingPathComponent("after-\(UUID().uuidString).jpg")
            try before[0].data.write(to: legacyBeforeURL, options: [.atomic, .completeFileProtection])
            try after[0].data.write(to: legacyAfterURL, options: [.atomic, .completeFileProtection])
            tempURLs.append(contentsOf: [legacyBeforeURL, legacyAfterURL])

            let record = CKRecord(recordType: RecordType.submission, recordID: subRecordID)
            record["uid"] = context.uid as CKRecordValue
            record["choreId"] = choreId as CKRecordValue
            record["title"] = chore.title as CKRecordValue
            record["amountMinor"] = Int64(chore.amountMinor) as CKRecordValue
            record["status"] = SubmissionStatus.pending.rawValue as CKRecordValue
            record["completedAt"] = completedAt as CKRecordValue
            record["beforeCapturedAt"] = beforeCapturedAt as CKRecordValue
            record["afterCapturedAt"] = afterCapturedAt as CKRecordValue
            record["submittedAt"] = Date() as CKRecordValue
            record["week"] = week as CKRecordValue
            record["revision"] = Int64(0) as CKRecordValue
            record["fingerprint"] = fingerprint as CKRecordValue
            record["beforePhotoIds"] = before.map(\.id) as CKRecordValue
            record["afterPhotoIds"] = after.map(\.id) as CKRecordValue
            record["beforePhoto"] = CKAsset(fileURL: legacyBeforeURL)
            record["afterPhoto"] = CKAsset(fileURL: legacyAfterURL)

            let confirmed = try await saveRecords([record, ledgerRecord] + extraLockRecords + missingPhotoRecords, in: context.database)
            return try snapshotAfterCommit(saving: confirmed, deleting: [], context: context)
        } catch {
            throw mapError(error)
        }
    }

    func correct(submissionId: String, completedAt: Date, revision: Int) async throws -> HouseholdSnapshot {
        do {
            let context = try requireContext()
            guard !context.isAdmin else {
                throw AppError.validation("Family admins review chores and cannot submit chores for rewards.")
            }
            let householdRecord = try await context.database.record(
                for: CKRecord.ID(recordName: "household", zoneID: context.zoneID)
            )
            let household = try parseHousehold(householdRecord)
            let nextWeek = try DomainValidation.completion(completedAt, household: household)

            let record = try await context.database.record(for: submissionRecordID(submissionId, zoneID: context.zoneID))
            let submission = try parseSubmission(record)
            guard submission.uid == context.uid else {
                throw AppError.validation("You cannot change this submission.")
            }
            guard submission.status == .pending else {
                throw AppError.validation("Only pending submissions can be corrected.")
            }
            guard submission.revision == revision else {
                throw AppError.validation("This submission changed. Refresh before updating the completion time.")
            }
            try DomainValidation.validateLateness(
                of: completedAt,
                submittedAt: submission.submittedAt ?? Date(),
                household: household
            )

            var toSave: [CKRecord] = [record]
            let sourceLedger = try await prepareOpenLedgerRecord(
                uid: submission.uid,
                week: submission.week,
                database: context.database,
                zoneID: context.zoneID
            )
            toSave.append(sourceLedger)
            if nextWeek != submission.week {
                let destLedger = try await prepareOpenLedgerRecord(
                    uid: submission.uid,
                    week: nextWeek,
                    database: context.database,
                    zoneID: context.zoneID
                )
                toSave.append(destLedger)
            }

            if let choreRecord = try await fetchOptionalRecord(id: choreRecordID(submission.choreId, zoneID: context.zoneID), in: context.database),
               let chore = try? parseChore(choreRecord),
               let dailyLimit = chore.dailyLimit {
                let targetDay = household.dayKey(for: completedAt)
                if chore.dailyLimitScope == .household {
                    toSave.append(try await prepareChoreDayLockRecord(
                        choreId: submission.choreId,
                        dayKey: targetDay,
                        database: context.database,
                        zoneID: context.zoneID
                    ))
                }
                let records = try await fetchAllMetadataRecords(in: context.database, zoneID: context.zoneID, incremental: true)
                let existingSubmissions = records.filter { $0.recordType == RecordType.submission }.compactMap { try? parseSubmission($0) }
                let countOnTargetDay = existingSubmissions.filter {
                    let matchesScope = chore.dailyLimitScope == .household || $0.uid == context.uid
                    return $0.id != submissionId && matchesScope && $0.choreId == submission.choreId && $0.status != .rejected
                        && household.dayKey(for: $0.completedAt) == targetDay
                }.count
                guard countOnTargetDay < dailyLimit else {
                    if chore.dailyLimitScope == .household {
                        throw AppError.validation("This chore can be submitted at most \(dailyLimit) time\(dailyLimit == 1 ? "" : "s") per day for the whole family.")
                    }
                    throw AppError.validation("This chore can be submitted at most \(dailyLimit) time\(dailyLimit == 1 ? "" : "s") per day per member.")
                }
            }

            record["completedAt"] = completedAt as CKRecordValue
            record["week"] = nextWeek as CKRecordValue
            record["revision"] = Int64(submission.revision + 1) as CKRecordValue
            let confirmed = try await saveRecords(toSave, in: context.database)
            return try snapshotAfterCommit(saving: confirmed, deleting: [], context: context)
        } catch {
            throw mapError(error)
        }
    }

    func withdrawSubmission(submissionId: String, revision: Int) async throws -> HouseholdSnapshot {
        do {
            let context = try requireContext()
            guard !context.isAdmin else {
                throw AppError.validation("Family admins cannot withdraw member submissions.")
            }
            let subID = submissionRecordID(submissionId, zoneID: context.zoneID)
            let record = try await context.database.record(for: subID)
            let submission = try parseSubmission(record)
            guard submission.uid == context.uid else {
                throw AppError.validation("You can only withdraw your own submissions.")
            }
            guard submission.status == .pending else {
                throw AppError.validation("Only pending submissions can be withdrawn.")
            }
            guard submission.revision == revision else {
                throw AppError.validation("This submission changed. Refresh before withdrawing.")
            }
            let ledgerRecord = try await prepareOpenLedgerRecord(
                uid: submission.uid,
                week: submission.week,
                database: context.database,
                zoneID: context.zoneID
            )
            let photoRecordIDs = (submission.beforePhotoIds + submission.afterPhotoIds)
                .map { submissionPhotoRecordID($0, zoneID: context.zoneID) }
            let deleteIDs = [subID] + photoRecordIDs
            let confirmed = try await modifyRecords(saving: [ledgerRecord], deleting: deleteIDs, in: context.database)
            return try snapshotAfterCommit(saving: confirmed, deleting: deleteIDs, context: context)
        } catch {
            throw mapError(error)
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
        do {
            let context = try requireContext()
            let callerRecord = try await context.database.record(
                for: memberRecordID(uid: context.uid, zoneID: context.zoneID)
            )
            let caller = try parseMember(callerRecord)
            guard caller.active else { throw AppError.accessRevoked }
            guard context.isOwner || caller.isAdmin else {
                throw AppError.validation("Only a household admin can review submissions.")
            }
            if status == .rejected && cleanComment == nil {
                let householdRecord = try await context.database.record(
                    for: CKRecord.ID(recordName: "household", zoneID: context.zoneID)
                )
                if try parseHousehold(householdRecord).rules.requireRejectionComment {
                    throw AppError.validation("Add a comment explaining the rejection.")
                }
            }
            let record = try await context.database.record(for: submissionRecordID(submissionId, zoneID: context.zoneID))
            let submission = try parseSubmission(record)
            guard submission.uid != context.uid else {
                throw AppError.validation("Family admins cannot review their own submissions.")
            }
            let ledgerRecord = try await prepareOpenLedgerRecord(
                uid: submission.uid,
                week: submission.week,
                database: context.database,
                zoneID: context.zoneID
            )

            let usualAmount = submission.usualAmountMinor
            // Rejections never apply a reward override and leave the submission at its usual amount.
            let targetAmount: Int = status == .approved
                ? (grantedAmountMinor ?? submission.amountMinor)
                : usualAmount

            if submission.status == status
                && submission.amountMinor == targetAmount
                && submission.displayComment == cleanComment {
                return try snapshotAfterCommit(saving: [record], deleting: [], context: context)
            }
            guard submission.status != .rejected else {
                throw AppError.validation("Ask the member to submit again.")
            }
            guard submission.revision == revision else {
                throw AppError.validation("The submission changed. Check the latest details before reviewing it.")
            }

            let now = Date()
            var history = submission.reviewHistory
            if history.isEmpty && submission.status != .pending {
                history.append(ReviewRecord(
                    status: submission.status,
                    comment: submission.displayComment,
                    reviewedByUid: submission.reviewedByUid,
                    reviewedAt: (record["reviewedAt"] as? Date) ?? submission.completedAt,
                    grantedAmountMinor: submission.status == .approved ? submission.amountMinor : nil
                ))
            }
            history.append(ReviewRecord(
                status: status,
                comment: cleanComment,
                reviewedByUid: context.uid,
                reviewedAt: now,
                grantedAmountMinor: status == .approved ? targetAmount : nil
            ))

            record["status"] = status.rawValue as CKRecordValue
            record["amountMinor"] = Int64(targetAmount) as CKRecordValue
            if status == .approved && (submission.originalAmountMinor != nil || targetAmount != usualAmount) {
                record["originalAmountMinor"] = Int64(usualAmount) as CKRecordValue
            }
            record["reviewedAt"] = now as CKRecordValue
            record["reviewedByUid"] = context.uid as CKRecordValue
            record["revision"] = Int64(submission.revision + 1) as CKRecordValue
            record["adminComment"] = cleanComment as CKRecordValue?
            record["rejectionReason"] = (status == .rejected ? cleanComment : nil) as CKRecordValue?
            if let encodedHistory = try? JSONEncoder().encode(history),
               let historyString = String(data: encodedHistory, encoding: .utf8) {
                record["reviewHistoryJson"] = historyString as CKRecordValue
            }
            let confirmed = try await saveRecords([record, ledgerRecord], in: context.database)
            return try snapshotAfterCommit(saving: confirmed, deleting: [], context: context)
        } catch {
            throw mapError(error)
        }
    }

    func proof(submissionId: String) async throws -> (Data, Data) {
        let sets = try await proofSets(submissionId: submissionId)
        guard let firstBefore = sets.before.first, let firstAfter = sets.after.first else {
            throw AppError.message("Proof photos could not be downloaded from iCloud.")
        }
        return (firstBefore, firstAfter)
    }

    func proofSets(submissionId: String) async throws -> (before: [Data], after: [Data]) {
        do {
            let context = try requireContext()
            let record = try await context.database.record(for: submissionRecordID(submissionId, zoneID: context.zoneID))
            let submission = try parseSubmission(record)
            guard context.isAdmin || submission.uid == context.uid else {
                throw AppError.validation("You cannot view this proof.")
            }
            guard !submission.photosPurged else {
                throw AppError.validation("Proof photos for this paid week were cleared to save iCloud storage.")
            }

            func loadPhotoList(ids: [String], legacyKey: String) async throws -> [Data] {
                if !ids.isEmpty {
                    var loaded: [Data] = []
                    for photoId in ids {
                        guard let photoRecord = try await fetchOptionalRecord(
                            id: submissionPhotoRecordID(photoId, zoneID: context.zoneID),
                            in: context.database
                        ),
                              let asset = photoRecord["photoAsset"] as? CKAsset,
                              let url = asset.fileURL,
                              let data = try? Data(contentsOf: url),
                              data.count <= DomainValidation.maxPhotoBytes else {
                            throw AppError.message("One or more proof photos could not be downloaded from iCloud. Tap Retry.")
                        }
                        loaded.append(data)
                    }
                    return loaded
                }
                guard let legacyAsset = record[legacyKey] as? CKAsset,
                      let legacyURL = legacyAsset.fileURL else {
                    throw AppError.message("Proof photos could not be downloaded from iCloud.")
                }
                let data = try Data(contentsOf: legacyURL)
                guard data.count <= DomainValidation.maxPhotoBytes else {
                    throw AppError.message("Proof photos exceeded the allowed size.")
                }
                return [data]
            }

            let beforeList = try await loadPhotoList(ids: submission.beforePhotoIds, legacyKey: "beforePhoto")
            let afterList = try await loadPhotoList(ids: submission.afterPhotoIds, legacyKey: "afterPhoto")
            return (beforeList, afterList)
        } catch {
            throw mapError(error)
        }
    }

    func purgePaidWeekPhotos(uid: String, week: String) async throws -> HouseholdSnapshot {
        do {
            let context = try requireContext()
            guard context.isAdmin else {
                throw AppError.validation("Only a household admin can clear paid-week photos.")
            }
            let payoutRecord = try await context.database.record(for: payoutRecordID(uid: uid, week: week, zoneID: context.zoneID))
            let payout = try parsePayout(payoutRecord)
            guard payout.state == "paid", payout.paidAt != nil else {
                throw AppError.validation("Only photos from paid weeks can be cleared.")
            }
            let records = try await fetchAllMetadataRecords(in: context.database, zoneID: context.zoneID, incremental: true)
            let targets = records
                .filter { $0.recordType == RecordType.submission }
                .compactMap { record -> (CKRecord.ID, [String])? in
                    guard let sub = try? parseSubmission(record),
                          sub.uid == uid, sub.week == week, !sub.photosPurged else { return nil }
                    return (record.recordID, sub.beforePhotoIds + sub.afterPhotoIds)
                }
            var toSave: [CKRecord] = []
            var photoDeleteIDs: [CKRecord.ID] = []
            for (id, photoIds) in targets {
                let fresh = try await context.database.record(for: id)
                fresh["beforePhoto"] = nil
                fresh["afterPhoto"] = nil
                fresh["photosPurged"] = Int64(1) as CKRecordValue
                toSave.append(fresh)
                photoDeleteIDs.append(contentsOf: photoIds.map { submissionPhotoRecordID($0, zoneID: context.zoneID) })
            }
            guard !toSave.isEmpty else {
                return try snapshotAfterCommit(saving: [], deleting: [], context: context)
            }
            let confirmed = try await modifyRecords(saving: toSave, deleting: photoDeleteIDs, in: context.database)
            return try snapshotAfterCommit(saving: confirmed, deleting: photoDeleteIDs, context: context)
        } catch {
            throw mapError(error)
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
        do {
            let context = try requireContext()
            guard context.isAdmin else {
                throw AppError.validation("Only a household admin can record deductions.")
            }
            let householdRecord = try await context.database.record(
                for: CKRecord.ID(recordName: "household", zoneID: context.zoneID)
            )
            let household = try parseHousehold(householdRecord)
            guard targetUID != household.adminUid && targetUID != context.uid else {
                throw AppError.validation("Deductions can only be applied to family members.")
            }
            let week = try DomainValidation.completion(occurredAt, household: household)
            let dedID = deductionRecordID(deductionId, zoneID: context.zoneID)
            if let existing = try await fetchOptionalRecord(id: dedID, in: context.database) {
                return try snapshotAfterCommit(saving: [existing], deleting: [], context: context)
            }
            let ledgerRecord = try await prepareOpenLedgerRecord(
                uid: targetUID,
                week: week,
                database: context.database,
                zoneID: context.zoneID
            )
            let record = CKRecord(recordType: RecordType.deduction, recordID: dedID)
            record["uid"] = targetUID as CKRecordValue
            record["reason"] = cleanReason as CKRecordValue
            record["amountMinor"] = Int64(amountMinor) as CKRecordValue
            record["occurredAt"] = occurredAt as CKRecordValue
            record["week"] = week as CKRecordValue
            record["createdByUid"] = context.uid as CKRecordValue
            let confirmed = try await saveRecords([record, ledgerRecord], in: context.database)
            return try snapshotAfterCommit(saving: confirmed, deleting: [], context: context)
        } catch {
            throw mapError(error)
        }
    }

    func removeDeduction(deductionId: String) async throws -> HouseholdSnapshot {
        do {
            let context = try requireContext()
            guard context.isAdmin else {
                throw AppError.validation("Only a household admin can remove deductions.")
            }
            let dedID = deductionRecordID(deductionId, zoneID: context.zoneID)
            guard let record = try await fetchOptionalRecord(id: dedID, in: context.database) else {
                return try snapshotAfterCommit(saving: [], deleting: [dedID], context: context)
            }
            let deduction = try parseDeduction(record)
            let ledgerRecord = try await prepareOpenLedgerRecord(
                uid: deduction.uid,
                week: deduction.week,
                database: context.database,
                zoneID: context.zoneID
            )
            let confirmed = try await modifyRecords(saving: [ledgerRecord], deleting: [dedID], in: context.database)
            return try snapshotAfterCommit(saving: confirmed, deleting: [dedID], context: context)
        } catch {
            throw mapError(error)
        }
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
        do {
            let context = try requireContext()
            let callerRecord = try await context.database.record(
                for: memberRecordID(uid: context.uid, zoneID: context.zoneID)
            )
            let caller = try parseMember(callerRecord)
            guard caller.active else { throw AppError.accessRevoked }
            guard context.isOwner || caller.isAdmin else {
                throw AppError.validation("Only a household admin can give ad-hoc rewards.")
            }

            let householdRecord = try await context.database.record(
                for: CKRecord.ID(recordName: "household", zoneID: context.zoneID)
            )
            let household = try parseHousehold(householdRecord)
            guard targetUID != household.adminUid && targetUID != context.uid else {
                throw AppError.validation("Ad-hoc rewards can only be given to non-admin family members.")
            }
            guard let targetRecord = try await fetchOptionalRecord(
                id: memberRecordID(uid: targetUID, zoneID: context.zoneID),
                in: context.database
            ) else {
                throw AppError.validation("Member not found.")
            }
            let targetMember = try parseMember(targetRecord)
            guard targetMember.active else {
                throw AppError.validation("Ad-hoc rewards can only be given to active family members.")
            }
            guard !targetMember.isAdmin else {
                throw AppError.validation("Ad-hoc rewards can only be given to non-admin family members.")
            }

            let week = try DomainValidation.completion(occurredAt, household: household)
            let recID = adHocRewardRecordID(rewardId, zoneID: context.zoneID)
            if let existingRecord = try await fetchOptionalRecord(id: recID, in: context.database) {
                let existing = try parseAdHocReward(existingRecord)
                guard existing.uid == targetUID,
                      existing.amountMinor == amountMinor,
                      existing.week == week,
                      existing.reason == cleanReason else {
                    throw AppError.validation("A different reward was already recorded from this form. Refresh Rewards to review or reverse it.")
                }
                return try snapshotAfterCommit(saving: [existingRecord], deleting: [], context: context)
            }

            // Retry open-ledger contention so two admins giving simultaneous rewards to the same member both succeed.
            for attempt in 0..<3 {
                let ledgerRecord = try await prepareOpenLedgerRecord(
                    uid: targetUID,
                    week: week,
                    database: context.database,
                    zoneID: context.zoneID
                )
                let record = CKRecord(recordType: RecordType.adHocReward, recordID: recID)
                record["uid"] = targetUID as CKRecordValue
                record["reason"] = cleanReason as CKRecordValue
                record["amountMinor"] = Int64(amountMinor) as CKRecordValue
                record["occurredAt"] = occurredAt as CKRecordValue
                record["week"] = week as CKRecordValue
                record["createdByUid"] = context.uid as CKRecordValue
                do {
                    let confirmed = try await saveRecords([record, ledgerRecord], in: context.database)
                    return try snapshotAfterCommit(saving: confirmed, deleting: [], context: context)
                } catch let ckError as CKError where attempt < 2 && isRetryableServerConflict(ckError) {
                    if let existingRecord = try await fetchOptionalRecord(id: recID, in: context.database) {
                        let existing = try parseAdHocReward(existingRecord)
                        guard existing.uid == targetUID,
                              existing.amountMinor == amountMinor,
                              existing.week == week,
                              existing.reason == cleanReason else {
                            throw AppError.validation("A different reward was already recorded from this form. Refresh Rewards to review or reverse it.")
                        }
                        return try snapshotAfterCommit(saving: [existingRecord], deleting: [], context: context)
                    }
                    continue
                }
            }
            throw AppError.message("Could not save reward due to a simultaneous update. Please try again.")
        } catch {
            throw mapError(error)
        }
    }

    func reverseAdHocReward(rewardId: String, reason: String?) async throws -> HouseholdSnapshot {
        let cleanReason = try DomainValidation.optionalText(reason, label: "Reversal reason", max: 120)
        do {
            let context = try requireContext()
            let callerRecord = try await context.database.record(
                for: memberRecordID(uid: context.uid, zoneID: context.zoneID)
            )
            let caller = try parseMember(callerRecord)
            guard caller.active else { throw AppError.accessRevoked }
            guard context.isOwner || caller.isAdmin else {
                throw AppError.validation("Only a household admin can reverse rewards.")
            }

            let recIDs = AdHocReward.reversedTogether(with: rewardId).map { adHocRewardRecordID($0, zoneID: context.zoneID) }
            for attempt in 0..<3 {
                var records: [CKRecord] = []
                for recID in recIDs {
                    records.append(try await context.database.record(for: recID))
                }
                let open = try records.filter { try !parseAdHocReward($0).isReversed }
                guard !open.isEmpty else {
                    return try snapshotAfterCommit(saving: records, deleting: [], context: context)
                }
                var saving = open
                let now = Date()
                for record in open {
                    let reward = try parseAdHocReward(record)
                    saving.append(try await prepareOpenLedgerRecord(
                        uid: reward.uid,
                        week: reward.week,
                        database: context.database,
                        zoneID: context.zoneID
                    ))
                    record["reversedAt"] = now as CKRecordValue
                    record["reversedByUid"] = context.uid as CKRecordValue
                    record["reversalReason"] = cleanReason as CKRecordValue?
                }
                do {
                    let confirmed = try await saveRecords(saving, in: context.database)
                    return try snapshotAfterCommit(saving: confirmed, deleting: [], context: context)
                } catch let ckError as CKError where attempt < 2 && isRetryableServerConflict(ckError) {
                    continue
                }
            }
            throw AppError.message("Could not reverse reward due to a simultaneous update. Please try again.")
        } catch {
            throw mapError(error)
        }
    }

    // MARK: - Misbehavior incidents

    func createIncident(_ draft: IncidentDraft) async throws -> HouseholdSnapshot {
        do {
            let context = try requireContext()
            let recID = incidentRecordID(draft.id, zoneID: context.zoneID)
            for attempt in 0..<3 {
                if let existing = try await fetchOptionalRecord(id: recID, in: context.database) {
                    try draft.matches(try parseIncident(existing), createdBy: context.uid)
                    return try await fetchSnapshot(
                        database: context.database,
                        zoneID: context.zoneID,
                        uid: context.uid,
                        isOwner: context.isOwner,
                        incremental: true
                    )
                }
                let (household, members) = try await freshMembers(
                    [context.uid, draft.accusedUid, draft.affectedUid].compactMap { $0 },
                    context: context
                )
                let incident = try draft.incident(by: context.uid, household: household, members: members, now: Date())
                let record = CKRecord(recordType: RecordType.incident, recordID: recID)

                var tempURLs: [URL] = []
                defer {
                    for url in tempURLs { try? FileManager.default.removeItem(at: url) }
                }
                for (key, data, type) in [("photoAsset", draft.photo, "jpg"), ("voiceAsset", draft.voice, "m4a")] {
                    guard let data else { continue }
                    let url = FileManager.default.temporaryDirectory.appendingPathComponent("incident-\(UUID().uuidString).\(type)")
                    tempURLs.append(url)
                    try data.write(to: url, options: [.atomic, .completeFileProtection])
                    record[key] = CKAsset(fileURL: url)
                }
                do {
                    return try await save(incident, to: record, household: household, members: members, context: context)
                } catch let ckError as CKError where attempt < 2 && isRetryableServerConflict(ckError) {
                    continue
                }
            }
            throw AppError.message("Could not save this because of a simultaneous update. Please try again.")
        } catch {
            throw mapError(error)
        }
    }

    func reviewIncident(incidentId: String, approvedMinor: Int?, comment: String?) async throws -> HouseholdSnapshot {
        do {
            let context = try requireContext()
            for attempt in 0..<3 {
                let record = try await context.database.record(for: incidentRecordID(incidentId, zoneID: context.zoneID))
                let incident = try parseIncident(record)
                let (household, members) = try await freshMembers(
                    [context.uid, incident.accusedUid, incident.affectedUid].compactMap { $0 },
                    context: context
                )
                let caller = members.first { $0.id == context.uid }
                guard caller?.active != false else { throw AppError.accessRevoked }
                guard context.isOwner || caller?.isAdmin == true else {
                    throw AppError.validation("Only a household admin can review reports.")
                }
                let reviewed = try incident.reviewed(
                    approvedMinor: approvedMinor,
                    comment: comment,
                    by: context.uid,
                    household: household,
                    now: Date()
                )
                do {
                    return try await save(reviewed, to: record, household: household, members: members, context: context)
                } catch let ckError as CKError where attempt < 2 && isRetryableServerConflict(ckError) {
                    continue
                }
            }
            throw AppError.message("Could not save the decision because of a simultaneous update. Please try again.")
        } catch {
            throw mapError(error)
        }
    }

    func incidentEvidence(incidentId: String) async throws -> IncidentEvidence {
        do {
            let context = try requireContext()
            let record = try await context.database.record(for: incidentRecordID(incidentId, zoneID: context.zoneID))
            let incident = try parseIncident(record)
            guard context.isAdmin || incident.involves(context.uid) else {
                throw AppError.validation("You cannot view this report.")
            }
            func load(_ key: String, expected: Bool) throws -> Data? {
                guard expected else { return nil }
                guard let url = (record[key] as? CKAsset)?.fileURL else {
                    throw AppError.message("The photo or recording could not be downloaded from iCloud.")
                }
                return try Data(contentsOf: url)
            }
            return IncidentEvidence(
                photo: try load("photoAsset", expected: incident.hasPhoto),
                voice: try load("voiceAsset", expected: incident.voiceSeconds != nil)
            )
        } catch {
            throw mapError(error)
        }
    }

    private func freshMembers(_ uids: [String], context: Context) async throws -> (Household, [Member]) {
        let householdRecord = try await context.database.record(
            for: CKRecord.ID(recordName: "household", zoneID: context.zoneID)
        )
        var members: [Member] = []
        for uid in Set(uids) {
            if let record = try await fetchOptionalRecord(id: memberRecordID(uid: uid, zoneID: context.zoneID), in: context.database) {
                members.append(try parseMember(record))
            }
        }
        return (try parseHousehold(householdRecord), members)
    }

    /// Saves the incident together with any money it moves, so one never exists without the other.
    private func save(
        _ incident: Incident,
        to record: CKRecord,
        household: Household,
        members: [Member],
        context: Context
    ) async throws -> HouseholdSnapshot {
        record["incidentJson"] = String(decoding: try JSONEncoder().encode(incident), as: UTF8.self) as CKRecordValue
        var saving = [record]
        for reward in try incident.transfer(members: members, household: household) {
            let entry = CKRecord(
                recordType: RecordType.adHocReward,
                recordID: adHocRewardRecordID(reward.id, zoneID: context.zoneID)
            )
            entry["uid"] = reward.uid as CKRecordValue
            entry["reason"] = reward.reason as CKRecordValue
            entry["amountMinor"] = Int64(reward.amountMinor) as CKRecordValue
            entry["occurredAt"] = reward.occurredAt as CKRecordValue
            entry["week"] = reward.week as CKRecordValue
            entry["createdByUid"] = reward.createdByUid as CKRecordValue
            saving.append(entry)
            saving.append(try await prepareOpenLedgerRecord(
                uid: reward.uid,
                week: reward.week,
                database: context.database,
                zoneID: context.zoneID
            ))
        }
        let confirmed = try await saveRecords(saving, in: context.database)
        return try snapshotAfterCommit(saving: confirmed, deleting: [], context: context)
    }

    private func isRetryableServerConflict(_ error: CKError) -> Bool {
        if error.code == .serverRecordChanged { return true }
        if error.code == .partialFailure, let partials = error.partialErrorsByItemID?.values {
            return partials.contains { ($0 as? CKError)?.code == .serverRecordChanged }
        }
        return false
    }

    func preparePayout(uid: String, week: String, expectedMinor: Int) async throws -> HouseholdSnapshot {
        try await transitionOpenWeekToPayout(
            uid: uid,
            week: week,
            expectedMinor: expectedMinor,
            markPaidImmediately: false,
            paymentMethod: nil
        )
    }

    func oneStepPay(
        uid: String,
        week: String,
        expectedMinor: Int,
        paymentMethod: PayoutMethodKind? = nil
    ) async throws -> HouseholdSnapshot {
        try await transitionOpenWeekToPayout(
            uid: uid,
            week: week,
            expectedMinor: expectedMinor,
            markPaidImmediately: true,
            paymentMethod: paymentMethod
        )
    }

    /// A member's week worked out from records read just now. Saving the week's payout record from this same read fails
    /// if anything about the week changed in between.
    private func freshRewardWeek(
        uid: String,
        week: String,
        context: Context
    ) async throws -> (records: [CKRecord], snapshot: HouseholdSnapshot, target: RewardWeek?) {
        let records = try await fetchAllMetadataRecords(in: context.database, zoneID: context.zoneID, incremental: false)
        guard let householdRecord = records.first(where: { $0.recordType == RecordType.household }) else {
            throw AppError.message("Household record not found in iCloud.")
        }
        let household = try parseHousehold(householdRecord)
        if uid == household.adminUid || uid == context.uid {
            throw AppError.validation("Family admins cannot pay rewards to themselves.")
        }
        let members = records.filter { $0.recordType == RecordType.member }.compactMap { try? parseMember($0) }
        let caller = members.first { $0.id == context.uid }
        guard context.isOwner || (caller?.active == true && caller?.isAdmin == true) else {
            throw AppError.validation("Only a household admin can manage payments.")
        }
        let member = caller ?? Member(id: context.uid, displayName: "Admin", role: "admin")
        let snapshot = try buildSnapshot(
            records: records,
            uid: context.uid,
            isOwner: context.isOwner,
            household: household,
            member: member,
            members: members
        )
        let target = RewardLedger.weeks(
            submissions: snapshot.submissions,
            payouts: snapshot.payouts,
            deductions: snapshot.deductions,
            adHocRewards: snapshot.adHocRewards,
            household: household
        ).first { $0.uid == uid && $0.week == week }
        return (records, snapshot, target)
    }

    func recordEarlyPayment(_ payment: EarlyPayment) async throws -> HouseholdSnapshot {
        do {
            let context = try requireContext()
            guard context.isAdmin else {
                throw AppError.validation("Only a household admin can record payments.")
            }
            // The money may already be sent, so a change to the week at the same moment is retried instead of failing.
            for attempt in 0..<3 {
                let (records, snapshot, target) = try await freshRewardWeek(uid: payment.uid, week: payment.week, context: context)
                if let existing = snapshot.deductions.first(where: { $0.id == payment.id }) {
                    guard existing.uid == payment.uid, existing.week == payment.week, existing.amountMinor == payment.amountMinor else {
                        throw AppError.validation("This payment was already recorded as \(snapshot.household.money(existing.amountMinor)). Undo it in the week’s activity to change it.")
                    }
                    return snapshot
                }
                try DomainValidation.validateEarlyPayment(payment, target: target, household: snapshot.household)

                let record = CKRecord(
                    recordType: RecordType.deduction,
                    recordID: deductionRecordID(payment.id, zoneID: context.zoneID)
                )
                record["uid"] = payment.uid as CKRecordValue
                record["reason"] = RewardDeduction.paymentReason(payment.method) as CKRecordValue
                record["amountMinor"] = Int64(payment.amountMinor) as CKRecordValue
                record["occurredAt"] = Date() as CKRecordValue
                record["week"] = payment.week as CKRecordValue
                record["createdByUid"] = context.uid as CKRecordValue
                record["isPayment"] = Int64(1) as CKRecordValue
                record["paymentMethod"] = payment.method?.rawValue as CKRecordValue?

                let ledgerID = payoutRecordID(uid: payment.uid, week: payment.week, zoneID: context.zoneID)
                let ledger: CKRecord
                if let existing = records.first(where: { $0.recordID == ledgerID })?.copy() as? CKRecord {
                    ledger = existing
                } else {
                    ledger = CKRecord(recordType: RecordType.payout, recordID: ledgerID)
                    ledger["uid"] = payment.uid as CKRecordValue
                    ledger["week"] = payment.week as CKRecordValue
                    ledger["state"] = "open" as CKRecordValue
                }
                ledger["touchNonce"] = UUID().uuidString as CKRecordValue
                do {
                    let confirmed = try await saveRecords([record, ledger], in: context.database)
                    return try snapshotAfterCommit(saving: confirmed, deleting: [], context: context)
                } catch let ckError as CKError where attempt < 2 && isRetryableServerConflict(ckError) {
                    continue
                }
            }
            throw AppError.message("Could not record the payment because this week keeps changing. Please try again.")
        } catch {
            throw mapError(error)
        }
    }

    private func transitionOpenWeekToPayout(
        uid: String,
        week: String,
        expectedMinor: Int,
        markPaidImmediately: Bool,
        paymentMethod: PayoutMethodKind?
    ) async throws -> HouseholdSnapshot {
        do {
            let context = try requireContext()
            guard context.isAdmin else {
                throw AppError.validation("Only a household admin can manage payments.")
            }
            let (records, snapshot, target) = try await freshRewardWeek(uid: uid, week: week, context: context)
            guard week < snapshot.household.week(containing: Date()) else {
                throw AppError.validation("Only closed weeks can be paid.")
            }
            guard let target else {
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
            if markPaidImmediately && target.payoutId != nil {
                throw AppError.validation("This week is locked for payment. Refresh and confirm the locked payout instead.")
            }
            if !markPaidImmediately && target.payoutId != nil {
                return snapshot
            }

            let payoutID = payoutRecordID(uid: uid, week: week, zoneID: context.zoneID)
            let record = (records.first(where: { $0.recordID == payoutID })?.copy() as? CKRecord)
                ?? CKRecord(recordType: RecordType.payout, recordID: payoutID)
            record["uid"] = uid as CKRecordValue
            record["week"] = week as CKRecordValue
            record["payoutId"] = (target.payoutId ?? UUID().uuidString) as CKRecordValue
            record["lockedMinor"] = Int64(target.approvedMinor) as CKRecordValue
            if markPaidImmediately {
                record["state"] = "paid" as CKRecordValue
                record["paidAt"] = Date() as CKRecordValue
                record["paidMinor"] = Int64(target.approvedMinor) as CKRecordValue
                record["paidByUid"] = context.uid as CKRecordValue
                record["paymentMethod"] = paymentMethod?.rawValue as CKRecordValue?
            } else {
                record["state"] = "prepared" as CKRecordValue
                record["paidAt"] = nil
                record["paidMinor"] = nil
                record["paidByUid"] = nil
                record["paymentMethod"] = nil
            }
            record["touchNonce"] = UUID().uuidString as CKRecordValue
            let confirmed = try await saveRecords([record], in: context.database)
            return try snapshotAfterCommit(saving: confirmed, deleting: [], context: context)
        } catch {
            throw mapError(error)
        }
    }

    func pay(
        uid: String,
        week: String,
        expectedMinor: Int,
        payoutId: String,
        paymentMethod: PayoutMethodKind? = nil
    ) async throws -> HouseholdSnapshot {
        do {
            let context = try requireContext()
            guard context.isAdmin else {
                throw AppError.validation("Only a household admin can mark payments.")
            }
            let record = try await context.database.record(for: payoutRecordID(uid: uid, week: week, zoneID: context.zoneID))
            let payout = try parsePayout(record)
            if payout.state == "paid" && payout.payoutId == payoutId {
                return try snapshotAfterCommit(saving: [record], deleting: [], context: context)
            }
            guard payout.state != "paid", payout.paidAt == nil else {
                throw AppError.validation("This reward week has already been paid.")
            }
            guard payout.state == "prepared", payout.payoutId == payoutId, let lockedMinor = payout.lockedMinor else {
                throw AppError.validation("Check the latest prepared payment.")
            }
            guard lockedMinor == expectedMinor else {
                throw AppError.validation("The weekly total changed. Check the latest balance.")
            }

            record["state"] = "paid" as CKRecordValue
            record["paidAt"] = Date() as CKRecordValue
            record["paidMinor"] = Int64(lockedMinor) as CKRecordValue
            record["paidByUid"] = context.uid as CKRecordValue
            record["paymentMethod"] = paymentMethod?.rawValue as CKRecordValue?
            record["touchNonce"] = UUID().uuidString as CKRecordValue
            let confirmed = try await saveRecords([record], in: context.database)
            return try snapshotAfterCommit(saving: confirmed, deleting: [], context: context)
        } catch {
            throw mapError(error)
        }
    }

    func cancelPayout(uid: String, week: String, payoutId: String) async throws -> HouseholdSnapshot {
        do {
            let context = try requireContext()
            guard context.isAdmin else {
                throw AppError.validation("Only a household admin can cancel preparation.")
            }
            let id = payoutRecordID(uid: uid, week: week, zoneID: context.zoneID)
            guard let record = try await fetchOptionalRecord(id: id, in: context.database) else {
                return try snapshotAfterCommit(saving: [], deleting: [], context: context)
            }
            let payout = try parsePayout(record)
            guard payout.state != "paid", payout.paidAt == nil else {
                throw AppError.validation("This reward week has already been paid.")
            }
            if payout.state == "open" {
                return try snapshotAfterCommit(saving: [record], deleting: [], context: context)
            }
            guard payout.payoutId == payoutId else {
                throw AppError.validation("The prepared payment changed. Check the latest details.")
            }

            record["state"] = "open" as CKRecordValue
            record["payoutId"] = nil
            record["lockedMinor"] = nil
            record["paidByUid"] = nil
            record["paymentMethod"] = nil
            record["touchNonce"] = UUID().uuidString as CKRecordValue
            let confirmed = try await saveRecords([record], in: context.database)
            return try snapshotAfterCommit(saving: confirmed, deleting: [], context: context)
        } catch {
            throw mapError(error)
        }
    }

    // MARK: - Helpers

    private struct Context {
        let database: CKDatabase
        let zoneID: CKRecordZone.ID
        let uid: String
        let isOwner: Bool
        let isAdmin: Bool
        let contextToken: UUID
    }

    private func clearContext() {
        activeDatabase = nil
        activeZoneID = nil
        activeIsOwner = false
        activeIsAdmin = false
        currentUID = nil
        cachedRecords.removeAll()
        zoneChangeToken = nil
        cacheContextToken = UUID()
    }

    private func requireContext() throws -> Context {
        guard let database = activeDatabase, let zoneID = activeZoneID, let uid = currentUID else {
            // Not a validation error: that would tell the submission form its earlier attempt was never saved.
            throw AppError.message("Not connected to iCloud yet. Check your connection and try again.")
        }
        return Context(
            database: database,
            zoneID: zoneID,
            uid: uid,
            isOwner: activeIsOwner,
            isAdmin: activeIsAdmin,
            contextToken: cacheContextToken
        )
    }

    private func registerSubscriptionBestEffort(in database: CKDatabase) {
        let scope = database.databaseScope.rawValue
        guard !registeredSubscriptionScopes.contains(scope) else { return }
        registeredSubscriptionScopes.insert(scope)
        Task {
            let subscription = CKDatabaseSubscription(subscriptionID: "ozochores-db-\(scope)")
            let info = CKSubscription.NotificationInfo()
            info.shouldSendContentAvailable = true
            subscription.notificationInfo = info
            do {
                _ = try await database.modifySubscriptions(saving: [subscription], deleting: [])
            } catch {
                // Allow retry on a subsequent refresh if subscription registration failed transiently.
                await self.clearSubscriptionRegistration(scope: scope)
            }
        }
    }

    private func clearSubscriptionRegistration(scope: Int) {
        registeredSubscriptionScopes.remove(scope)
    }

    private func locateHousehold(in database: CKDatabase) async throws -> CKRecordZone? {
        let zones = try await database.allRecordZones()
        for zone in zones where zone.zoneID.zoneName != CKRecordZone.default().zoneID.zoneName {
            let householdID = CKRecord.ID(recordName: "household", zoneID: zone.zoneID)
            if try await fetchOptionalRecord(id: householdID, in: database) != nil {
                return zone
            }
        }
        return nil
    }

    private func loadOrPromptProfile(
        database: CKDatabase,
        zoneID: CKRecordZone.ID,
        uid: String,
        isOwner: Bool,
        allowReactivation: Bool
    ) async throws -> DiscoveryResult {
        let records = try await fetchAllMetadataRecords(in: database, zoneID: zoneID, incremental: false)
        guard let householdRecord = records.first(where: { $0.recordType == RecordType.household }) else {
            return .onboarding(uid: uid)
        }
        let household = try parseHousehold(householdRecord)
        let members = records.filter { $0.recordType == RecordType.member }.compactMap { try? parseMember($0) }
        guard let member = members.first(where: { $0.id == uid }) else {
            return .needsProfile(household: household, uid: uid)
        }
        guard member.active else {
            return allowReactivation ? .needsProfile(household: household, uid: uid) : .onboarding(uid: uid)
        }
        let snapshot = try buildSnapshot(
            records: records,
            uid: uid,
            isOwner: isOwner,
            household: household,
            member: member,
            members: members
        )
        return .ready(snapshot)
    }

    private func fetchSnapshot(
        database: CKDatabase,
        zoneID: CKRecordZone.ID,
        uid: String,
        isOwner: Bool,
        incremental: Bool
    ) async throws -> HouseholdSnapshot {
        let records = try await fetchAllMetadataRecords(in: database, zoneID: zoneID, incremental: incremental)
        guard let householdRecord = records.first(where: { $0.recordType == RecordType.household }) else {
            throw AppError.accessRevoked
        }
        let household = try parseHousehold(householdRecord)
        let members = records.filter { $0.recordType == RecordType.member }.compactMap { try? parseMember($0) }
        if let member = members.first(where: { $0.id == uid }) {
            guard member.active else {
                throw AppError.accessRevoked
            }
            return try buildSnapshot(
                records: records,
                uid: uid,
                isOwner: isOwner,
                household: household,
                member: member,
                members: members
            )
        }
        let fallback = Member(id: uid, displayName: isOwner ? "Admin" : "Member", role: isOwner ? "admin" : "member")
        return try buildSnapshot(
            records: records,
            uid: uid,
            isOwner: isOwner,
            household: household,
            member: fallback,
            members: members
        )
    }

    private func buildSnapshot(
        records: [CKRecord],
        uid: String,
        isOwner: Bool,
        household: Household,
        member: Member,
        members: [Member]
    ) throws -> HouseholdSnapshot {
        guard household.zone != nil, (0...4).contains(household.digits) else {
            throw AppError.message("The household’s currency or time zone is not supported on this device.")
        }
        let chores = records
            .filter { $0.recordType == RecordType.chore }
            .compactMap { try? parseChore($0) }
        let submissions = records
            .filter { $0.recordType == RecordType.submission }
            .compactMap { try? parseSubmission($0) }
        let payouts = records
            .filter { $0.recordType == RecordType.payout }
            .compactMap { try? parsePayout($0) }
        let deductions = records
            .filter { $0.recordType == RecordType.deduction }
            .compactMap { try? parseDeduction($0) }
        let adHocRewards = records
            .filter { $0.recordType == RecordType.adHocReward }
            .compactMap { try? parseAdHocReward($0) }
        let incidents = records
            .filter { $0.recordType == RecordType.incident }
            .compactMap { try? parseIncident($0) }
        return HouseholdSnapshot(
            uid: uid,
            household: household,
            member: member,
            isOwner: isOwner,
            members: members,
            chores: chores,
            submissions: submissions,
            payouts: payouts,
            deductions: deductions,
            adHocRewards: adHocRewards,
            incidents: incidents
        )
    }

    private func acquireZoneFetchLock() async {
        while isFetchingZone {
            await withCheckedContinuation { continuation in
                zoneFetchWaiters.append(continuation)
            }
        }
        isFetchingZone = true
    }

    private func releaseZoneFetchLock() {
        isFetchingZone = false
        if !zoneFetchWaiters.isEmpty {
            let next = zoneFetchWaiters.removeFirst()
            next.resume()
        }
    }

    private func fetchAllMetadataRecords(
        in database: CKDatabase,
        zoneID: CKRecordZone.ID,
        incremental: Bool
    ) async throws -> [CKRecord] {
        await acquireZoneFetchLock()
        defer { releaseZoneFetchLock() }

        let startContext = cacheContextToken
        let tokenToUse = incremental ? zoneChangeToken : nil
        do {
            let delta = try await executeZoneChanges(in: database, zoneID: zoneID, previousToken: tokenToUse)
            guard cacheContextToken == startContext else {
                throw CancellationError()
            }
            if tokenToUse == nil {
                cachedRecords.removeAll()
            }
            for record in delta.changed {
                cachedRecords[record.recordID] = record
            }
            for deletedID in delta.deleted {
                cachedRecords.removeValue(forKey: deletedID)
            }
            zoneChangeToken = delta.newToken
            return Array(cachedRecords.values)
        } catch let error as CKError where error.code == .changeTokenExpired && tokenToUse != nil {
            guard cacheContextToken == startContext else {
                throw CancellationError()
            }
            zoneChangeToken = nil
            cachedRecords.removeAll()
            let delta = try await executeZoneChanges(in: database, zoneID: zoneID, previousToken: nil)
            guard cacheContextToken == startContext else {
                throw CancellationError()
            }
            for record in delta.changed {
                cachedRecords[record.recordID] = record
            }
            zoneChangeToken = delta.newToken
            return Array(cachedRecords.values)
        }
    }

    private struct ZoneDelta {
        let changed: [CKRecord]
        let deleted: [CKRecord.ID]
        let newToken: CKServerChangeToken?
    }

    private func executeZoneChanges(
        in database: CKDatabase,
        zoneID: CKRecordZone.ID,
        previousToken: CKServerChangeToken?
    ) async throws -> ZoneDelta {
        try await withCheckedThrowingContinuation { continuation in
            let config = CKFetchRecordZoneChangesOperation.ZoneConfiguration()
            config.desiredKeys = Self.metadataKeys
            config.previousServerChangeToken = previousToken
            let operation = CKFetchRecordZoneChangesOperation(
                recordZoneIDs: [zoneID],
                configurationsByRecordZoneID: [zoneID: config]
            )
            operation.fetchAllChanges = true

            let lock = NSLock()
            var changed: [CKRecord.ID: CKRecord] = [:]
            var deleted: [CKRecord.ID] = []
            var nextToken: CKServerChangeToken? = previousToken
            var recordError: Error?
            var zoneError: Error?

            operation.recordWasChangedBlock = { _, result in
                lock.lock()
                switch result {
                case .success(let record):
                    changed[record.recordID] = record
                case .failure(let error):
                    if recordError == nil { recordError = error }
                }
                lock.unlock()
            }
            operation.recordWithIDWasDeletedBlock = { recordID, _ in
                lock.lock()
                deleted.append(recordID)
                changed.removeValue(forKey: recordID)
                lock.unlock()
            }
            operation.recordZoneFetchResultBlock = { _, result in
                lock.lock()
                switch result {
                case .success(let (serverChangeToken, _, _)):
                    nextToken = serverChangeToken
                case .failure(let error):
                    if zoneError == nil { zoneError = error }
                }
                lock.unlock()
            }
            operation.fetchRecordZoneChangesResultBlock = { result in
                lock.lock()
                let delta = ZoneDelta(changed: Array(changed.values), deleted: deleted, newToken: nextToken)
                let capturedError = recordError ?? zoneError
                lock.unlock()
                switch result {
                case .success:
                    if let capturedError {
                        continuation.resume(throwing: capturedError)
                    } else {
                        continuation.resume(returning: delta)
                    }
                case .failure(let error):
                    continuation.resume(throwing: capturedError ?? error)
                }
            }
            database.add(operation)
        }
    }

    private func fetchOptionalRecord(id: CKRecord.ID, in database: CKDatabase) async throws -> CKRecord? {
        do {
            return try await database.record(for: id)
        } catch let error as CKError where error.code == .unknownItem || error.code == .zoneNotFound {
            return nil
        }
    }

    private func saveRecords(_ records: [CKRecord], in database: CKDatabase) async throws -> [CKRecord] {
        try await modifyRecords(saving: records, deleting: [], in: database)
    }

    /// When one record stops a batch, the others only report that the batch failed. This is the one that says why.
    static func cause(of failures: [Error]) -> Error? {
        failures.first { ($0 as? CKError)?.code != .batchRequestFailed } ?? failures.first
    }

    private func modifyRecords(
        saving records: [CKRecord],
        deleting deleteIDs: [CKRecord.ID],
        in database: CKDatabase
    ) async throws -> [CKRecord] {
        let (saveResults, deleteResults) = try await database.modifyRecords(
            saving: records,
            deleting: deleteIDs,
            savePolicy: .ifServerRecordUnchanged,
            atomically: true
        )
        var confirmed: [CKRecord] = []
        var failures: [Error] = []
        for (_, result) in saveResults {
            switch result {
            case .success(let saved):
                confirmed.append(saved)
            case .failure(let error):
                failures.append(error)
            }
        }
        for (_, result) in deleteResults {
            if case .failure(let error) = result {
                failures.append(error)
            }
        }
        if let error = Self.cause(of: failures) { throw error }
        return confirmed
    }

    /// Applies server-confirmed records directly to the local zone cache so committed writes never appear failed due to a follow-up network hiccup.
    private func snapshotAfterCommit(
        saving confirmed: [CKRecord],
        deleting deletedIDs: [CKRecord.ID],
        context: Context
    ) throws -> HouseholdSnapshot {
        guard context.contextToken == cacheContextToken else {
            throw AppError.accountChanged
        }
        for record in confirmed {
            cachedRecords[record.recordID] = record
        }
        for id in deletedIDs {
            cachedRecords.removeValue(forKey: id)
        }
        let records = Array(cachedRecords.values)
        guard let householdRecord = records.first(where: { $0.recordType == RecordType.household }) else {
            throw AppError.accessRevoked
        }
        let household = try parseHousehold(householdRecord)
        let members = records.filter { $0.recordType == RecordType.member }.compactMap { try? parseMember($0) }
        let member = members.first(where: { $0.id == context.uid }) ?? Member(
            id: context.uid,
            displayName: context.isOwner ? "Admin" : "Member",
            role: context.isAdmin ? "admin" : "member"
        )
        return try buildSnapshot(
            records: records,
            uid: context.uid,
            isOwner: context.isOwner,
            household: household,
            member: member,
            members: members
        )
    }

    private func prepareOpenLedgerRecord(
        uid: String,
        week: String,
        database: CKDatabase,
        zoneID: CKRecordZone.ID
    ) async throws -> CKRecord {
        let id = payoutRecordID(uid: uid, week: week, zoneID: zoneID)
        let record: CKRecord
        if let existing = try await fetchOptionalRecord(id: id, in: database) {
            let state = existing["state"] as? String ?? (existing["paidAt"] != nil ? "paid" : "prepared")
            if state == "paid" || existing["paidAt"] as? Date != nil {
                throw AppError.validation("This reward week has already been paid.")
            }
            if state == "prepared" || existing["payoutId"] as? String != nil {
                throw AppError.validation("This week is locked while a parent pays it.")
            }
            record = existing
        } else {
            record = CKRecord(recordType: RecordType.payout, recordID: id)
            record["uid"] = uid as CKRecordValue
            record["week"] = week as CKRecordValue
            record["state"] = "open" as CKRecordValue
        }
        record["touchNonce"] = UUID().uuidString as CKRecordValue
        return record
    }

    private func prepareChoreDayLockRecord(
        choreId: String,
        dayKey: String,
        database: CKDatabase,
        zoneID: CKRecordZone.ID
    ) async throws -> CKRecord {
        let id = CKRecord.ID(recordName: "daylock_\(choreId)_\(dayKey)", zoneID: zoneID)
        let record: CKRecord
        if let existing = try await fetchOptionalRecord(id: id, in: database) {
            record = existing
        } else {
            record = CKRecord(recordType: RecordType.choreDayLock, recordID: id)
            record["choreId"] = choreId as CKRecordValue
        }
        record["touchNonce"] = UUID().uuidString as CKRecordValue
        return record
    }

    private func memberRecordID(uid: String, zoneID: CKRecordZone.ID) -> CKRecord.ID {
        CKRecord.ID(recordName: "member_\(uid)", zoneID: zoneID)
    }

    private func choreRecordID(_ id: String, zoneID: CKRecordZone.ID) -> CKRecord.ID {
        CKRecord.ID(recordName: "chore_\(id)", zoneID: zoneID)
    }

    private func submissionRecordID(_ id: String, zoneID: CKRecordZone.ID) -> CKRecord.ID {
        CKRecord.ID(recordName: "sub_\(id)", zoneID: zoneID)
    }

    private func submissionPhotoRecordID(_ id: String, zoneID: CKRecordZone.ID) -> CKRecord.ID {
        CKRecord.ID(recordName: "photo_\(id)", zoneID: zoneID)
    }

    private func payoutRecordID(uid: String, week: String, zoneID: CKRecordZone.ID) -> CKRecord.ID {
        CKRecord.ID(recordName: "payout_\(week)_\(uid)", zoneID: zoneID)
    }

    private func deductionRecordID(_ id: String, zoneID: CKRecordZone.ID) -> CKRecord.ID {
        CKRecord.ID(recordName: "deduction_\(id)", zoneID: zoneID)
    }

    private func adHocRewardRecordID(_ id: String, zoneID: CKRecordZone.ID) -> CKRecord.ID {
        CKRecord.ID(recordName: "adhoc_\(id)", zoneID: zoneID)
    }

    private func incidentRecordID(_ id: String, zoneID: CKRecordZone.ID) -> CKRecord.ID {
        CKRecord.ID(recordName: "incident_\(id)", zoneID: zoneID)
    }

    private func stripPrefix(_ prefix: String, from recordName: String) -> String {
        recordName.hasPrefix(prefix) ? String(recordName.dropFirst(prefix.count)) : recordName
    }

    private func parseHousehold(_ record: CKRecord) throws -> Household {
        guard let name = record["name"] as? String,
              let currency = record["currency"] as? String,
              let digits = record["digits"] as? Int64,
              let timeZone = record["timeZone"] as? String,
              let createdAt = record["createdAt"] as? Date else {
            throw AppError.message("Household data in iCloud is incomplete.")
        }
        return Household(
            id: record.recordID.zoneID.zoneName,
            name: name,
            currency: currency,
            digits: Int(digits),
            timeZone: timeZone,
            createdAt: createdAt,
            adminUid: record["adminUid"] as? String ?? "",
            rules: HouseholdRules(json: record["rulesJson"] as? String)
        )
    }

    private func parseMember(_ record: CKRecord) throws -> Member {
        guard let uid = record["uid"] as? String,
              let displayName = record["displayName"] as? String,
              let role = record["role"] as? String else {
            throw AppError.message("Member data in iCloud is incomplete.")
        }
        let activeFlag = record["memberActive"] as? Int64
        return Member(
            id: uid,
            displayName: displayName,
            role: role,
            active: activeFlag != 0,
            payoutMethod: PayoutMethodKind.decodeLenient(record["payoutMethod"] as? String),
            payoutDestination: record["payoutDestination"] as? String ?? record.encryptedValues["payoutCardNumber"] as? String,
            payoutLabel: record["payoutLabel"] as? String
        )
    }

    private func parseChore(_ record: CKRecord) throws -> Chore {
        guard let title = record["title"] as? String,
              let amountMinor = record["amountMinor"] as? Int64,
              let active = record["active"] as? Int64 else {
            throw AppError.message("Chore data in iCloud is incomplete.")
        }
        let scopeRaw = record["dailyLimitScope"] as? String
        return Chore(
            id: stripPrefix("chore_", from: record.recordID.recordName),
            title: title,
            amountMinor: Int(amountMinor),
            active: active != 0,
            details: record["details"] as? String,
            dailyLimit: (record["dailyLimit"] as? Int64).map(Int.init),
            dailyLimitScope: scopeRaw.flatMap(DailyLimitScope.init(rawValue:)) ?? .perMember,
            shortTaskThresholdMinutes: (record["shortTaskThresholdMinutes"] as? Int64).map(Int.init)
        )
    }

    private func parseSubmission(_ record: CKRecord) throws -> Submission {
        guard let uid = record["uid"] as? String,
              let choreId = record["choreId"] as? String,
              let title = record["title"] as? String,
              let amountMinor = record["amountMinor"] as? Int64,
              let statusRaw = record["status"] as? String,
              let status = SubmissionStatus(rawValue: statusRaw),
              let completedAt = record["completedAt"] as? Date,
              let week = record["week"] as? String,
              let revision = record["revision"] as? Int64 else {
            throw AppError.message("Submission data in iCloud is incomplete.")
        }
        let history: [ReviewRecord] = {
            guard let raw = record["reviewHistoryJson"] as? String,
                  let data = raw.data(using: .utf8),
                  let decoded = try? JSONDecoder().decode([ReviewRecord].self, from: data) else {
                return []
            }
            return decoded
        }()
        return Submission(
            id: stripPrefix("sub_", from: record.recordID.recordName),
            uid: uid,
            choreId: choreId,
            title: title,
            amountMinor: Int(amountMinor),
            originalAmountMinor: (record["originalAmountMinor"] as? Int64).map(Int.init),
            status: status,
            completedAt: completedAt,
            submittedAt: record["submittedAt"] as? Date,
            week: week,
            revision: Int(revision),
            fingerprint: record["fingerprint"] as? String ?? "",
            rejectionReason: record["rejectionReason"] as? String,
            adminComment: record["adminComment"] as? String,
            reviewHistory: history,
            photosPurged: (record["photosPurged"] as? Int64 ?? 0) != 0,
            beforeCapturedAt: record["beforeCapturedAt"] as? Date,
            afterCapturedAt: record["afterCapturedAt"] as? Date,
            reviewedByUid: record["reviewedByUid"] as? String,
            beforePhotoIds: record["beforePhotoIds"] as? [String] ?? [],
            afterPhotoIds: record["afterPhotoIds"] as? [String] ?? []
        )
    }

    private func parsePayout(_ record: CKRecord) throws -> RewardPayout {
        guard let uid = record["uid"] as? String,
              let week = record["week"] as? String else {
            throw AppError.message("Payout data in iCloud is incomplete.")
        }
        let paidAt = record["paidAt"] as? Date
        let payoutId = record["payoutId"] as? String
        let state = record["state"] as? String ?? (paidAt != nil ? "paid" : (payoutId != nil ? "prepared" : "open"))
        return RewardPayout(
            id: "\(week)_\(uid)",
            uid: uid,
            week: week,
            state: state,
            payoutId: payoutId,
            lockedMinor: (record["lockedMinor"] as? Int64).map(Int.init),
            paidAt: paidAt,
            paidMinor: (record["paidMinor"] as? Int64).map(Int.init),
            paidByUid: record["paidByUid"] as? String,
            paymentMethod: PayoutMethodKind.decodeLenient(record["paymentMethod"] as? String)
        )
    }

    private func parseDeduction(_ record: CKRecord) throws -> RewardDeduction {
        guard let uid = record["uid"] as? String,
              let reason = record["reason"] as? String,
              let amountMinor = record["amountMinor"] as? Int64,
              let occurredAt = record["occurredAt"] as? Date,
              let week = record["week"] as? String else {
            throw AppError.message("Deduction data in iCloud is incomplete.")
        }
        return RewardDeduction(
            id: stripPrefix("deduction_", from: record.recordID.recordName),
            uid: uid,
            reason: reason,
            amountMinor: Int(amountMinor),
            occurredAt: occurredAt,
            week: week,
            createdByUid: record["createdByUid"] as? String ?? "",
            isPayment: (record["isPayment"] as? Int64 ?? 0) != 0,
            paymentMethod: PayoutMethodKind.decodeLenient(record["paymentMethod"] as? String)
        )
    }

    private func parseAdHocReward(_ record: CKRecord) throws -> AdHocReward {
        guard let uid = record["uid"] as? String,
              let reason = record["reason"] as? String,
              let amountMinor = record["amountMinor"] as? Int64,
              let occurredAt = record["occurredAt"] as? Date,
              let week = record["week"] as? String else {
            throw AppError.message("Ad-hoc reward data in iCloud is incomplete.")
        }
        return AdHocReward(
            id: stripPrefix("adhoc_", from: record.recordID.recordName),
            uid: uid,
            reason: reason,
            amountMinor: Int(amountMinor),
            occurredAt: occurredAt,
            week: week,
            createdByUid: record["createdByUid"] as? String ?? "",
            reversedAt: record["reversedAt"] as? Date,
            reversedByUid: record["reversedByUid"] as? String,
            reversalReason: record["reversalReason"] as? String
        )
    }

    private func parseIncident(_ record: CKRecord) throws -> Incident {
        guard let json = record["incidentJson"] as? String else {
            throw AppError.message("Misbehavior report data in iCloud is incomplete.")
        }
        return try JSONDecoder().decode(Incident.self, from: Data(json.utf8))
    }

    private func mapError(_ error: Error) -> Error {
        if error is AppError { return error }
        guard let ckError = error as? CKError else { return error }
        switch ckError.code {
        case .networkUnavailable, .networkFailure:
            return AppError.message("No internet connection. Check your connection and try again.")
        case .notAuthenticated:
            return AppError.message("Sign in to iCloud in Settings on this iPhone and try again.")
        case .quotaExceeded:
            return AppError.message("Your iCloud storage is full. Free up space and try again.")
        case .serverRecordChanged:
            return AppError.message("Someone else updated this item. Pull to refresh and try again.")
        case .permissionFailure:
            return AppError.validation("You don’t have permission to make this change.")
        case .zoneNotFound, .userDeletedZone:
            return AppError.message("This household is no longer available in iCloud.")
        case .partialFailure:
            if let cause = Self.cause(of: Array(ckError.partialErrorsByItemID?.values ?? [:].values)) {
                return mapError(cause)
            }
            return AppError.message("Could not sync with iCloud. Please try again.")
        default:
            return AppError.message(ckError.localizedDescription)
        }
    }
}
