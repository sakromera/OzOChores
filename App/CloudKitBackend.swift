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

    init(
        uid: String,
        household: Household,
        member: Member,
        isOwner: Bool,
        members: [Member],
        chores: [Chore],
        submissions: [Submission],
        payouts: [RewardPayout],
        deductions: [RewardDeduction] = []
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
    }
}

enum DiscoveryResult: Sendable {
    case iCloudUnavailable(String)
    case onboarding(uid: String)
    case needsProfile(household: Household, uid: String)
    case ready(HouseholdSnapshot)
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
        dailyLimitScope: DailyLimitScope
    ) async throws -> HouseholdSnapshot
    func archiveChore(choreId: String) async throws -> HouseholdSnapshot
    func restoreChore(choreId: String) async throws -> HouseholdSnapshot
    func updateMemberRole(memberId: String, isAdmin: Bool) async throws -> HouseholdSnapshot
    func removeMember(memberId: String) async throws -> HouseholdSnapshot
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
        rejectionReason: String?
    ) async throws -> HouseholdSnapshot
    func proof(submissionId: String) async throws -> (Data, Data)
    func purgePaidWeekPhotos(uid: String, week: String) async throws -> HouseholdSnapshot
    func addDeduction(
        deductionId: String,
        uid: String,
        reason: String,
        amountMinor: Int,
        occurredAt: Date
    ) async throws -> HouseholdSnapshot
    func removeDeduction(deductionId: String) async throws -> HouseholdSnapshot
    func preparePayout(uid: String, week: String, expectedMinor: Int) async throws -> HouseholdSnapshot
    func oneStepPay(uid: String, week: String, expectedMinor: Int) async throws -> HouseholdSnapshot
    func pay(uid: String, week: String, expectedMinor: Int, payoutId: String) async throws -> HouseholdSnapshot
    func cancelPayout(uid: String, week: String, payoutId: String) async throws -> HouseholdSnapshot
}

actor CloudKitBackend: HouseholdBackend {
    static let containerID = "iCloud.com.sakromera.ozochores"

    private enum RecordType {
        static let household = "Household"
        static let member = "Member"
        static let chore = "Chore"
        static let submission = "Submission"
        static let payout = "RewardPayout"
        static let deduction = "RewardDeduction"
        static let choreDayLock = "ChoreDayLock"
    }

    private static let metadataKeys: [CKRecord.FieldKey] = [
        "name", "currency", "digits", "timeZone", "createdAt", "adminUid",
        "uid", "displayName", "role", "memberActive",
        "title", "amountMinor", "active", "details", "dailyLimit", "dailyLimitScope",
        "choreId", "status", "completedAt", "submittedAt", "reviewedAt", "reviewedByUid", "week", "revision", "fingerprint", "rejectionReason", "photosPurged", "beforeCapturedAt", "afterCapturedAt",
        "reason", "occurredAt", "createdByUid",
        "state", "payoutId", "lockedMinor", "paidAt", "paidMinor", "paidByUid", "touchNonce",
    ]

    nonisolated let supportsSharing = true
    private let container: CKContainer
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
        self.container = CKContainer(identifier: containerIdentifier)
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
            case .temporarilyUnavailable:
                clearContext()
                return .iCloudUnavailable("iCloud is temporarily unavailable. Check your connection and try again.")
            case .couldNotDetermine:
                clearContext()
                return .iCloudUnavailable("Could not verify your iCloud account. Check your connection and try again.")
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
            let status = try await container.accountStatus()
            guard status == .available else {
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
        dailyLimitScope: DailyLimitScope
    ) async throws -> HouseholdSnapshot {
        let cleanTitle = try DomainValidation.text(title, label: "Chore name")
        let cleanDetails = try DomainValidation.optionalText(details, label: "Instructions", max: 200)
        if let dailyLimit {
            guard (1...20).contains(dailyLimit) else {
                throw AppError.validation("Daily limit must be between 1 and 20.")
            }
        }
        guard (1...DomainValidation.maxChoreMinor).contains(amountMinor) else {
            throw AppError.validation("Enter a reward greater than zero and within the allowed limit.")
        }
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
            record["title"] = cleanTitle as CKRecordValue
            record["amountMinor"] = Int64(amountMinor) as CKRecordValue
            record["details"] = cleanDetails as CKRecordValue?
            record["dailyLimit"] = dailyLimit.map(Int64.init) as CKRecordValue?
            record["dailyLimitScope"] = dailyLimitScope.rawValue as CKRecordValue
            record["assignedToUid"] = nil
            let confirmed = try await saveRecords([record], in: context.database)
            return try snapshotAfterCommit(saving: confirmed, deleting: [], context: context)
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

    func submit(
        submissionId: String,
        choreId: String,
        beforeCapturedAt: Date,
        afterCapturedAt: Date,
        expectedMinor: Int,
        before: Data,
        after: Data
    ) async throws -> HouseholdSnapshot {
        try DomainValidation.validateProofPair(before: before, after: after)
        let fingerprint = DomainValidation.fingerprint(
            choreId: choreId,
            completedAt: afterCapturedAt,
            expectedMinor: expectedMinor,
            before: before,
            after: after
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
                guard existingUID == context.uid, existingFingerprint == fingerprint else {
                    throw AppError.validation("This submission ID is already in use.")
                }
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
            let (completedAt, week) = try DomainValidation.validatePhotoTimestamps(
                before: beforeCapturedAt,
                after: afterCapturedAt,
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

            let tempDir = FileManager.default.temporaryDirectory
            let beforeURL = tempDir.appendingPathComponent("before-\(UUID().uuidString).jpg")
            let afterURL = tempDir.appendingPathComponent("after-\(UUID().uuidString).jpg")
            defer {
                try? FileManager.default.removeItem(at: beforeURL)
                try? FileManager.default.removeItem(at: afterURL)
            }
            try before.write(to: beforeURL, options: [.atomic, .completeFileProtection])
            try after.write(to: afterURL, options: [.atomic, .completeFileProtection])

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
            record["beforePhoto"] = CKAsset(fileURL: beforeURL)
            record["afterPhoto"] = CKAsset(fileURL: afterURL)

            let confirmed = try await saveRecords([record, ledgerRecord] + extraLockRecords, in: context.database)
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
            let confirmed = try await modifyRecords(saving: [ledgerRecord], deleting: [subID], in: context.database)
            return try snapshotAfterCommit(saving: confirmed, deleting: [subID], context: context)
        } catch {
            throw mapError(error)
        }
    }

    func review(
        submissionId: String,
        status: SubmissionStatus,
        revision: Int,
        rejectionReason: String?
    ) async throws -> HouseholdSnapshot {
        guard status == .approved || status == .rejected else {
            throw AppError.validation("Invalid review status.")
        }
        let cleanReason = status == .rejected
            ? try DomainValidation.optionalText(rejectionReason, label: "Rejection reason", max: 200)
            : nil
        do {
            let context = try requireContext()
            guard context.isAdmin else {
                throw AppError.validation("Only a household admin can review submissions.")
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

            if submission.status == status && submission.rejectionReason == cleanReason {
                return try snapshotAfterCommit(saving: [record], deleting: [], context: context)
            }
            guard submission.status != .rejected else {
                throw AppError.validation("Ask the member to submit again.")
            }
            guard submission.revision == revision else {
                throw AppError.validation("The submission changed. Check the latest details before reviewing it.")
            }

            record["status"] = status.rawValue as CKRecordValue
            record["reviewedAt"] = Date() as CKRecordValue
            record["reviewedByUid"] = context.uid as CKRecordValue
            record["revision"] = Int64(submission.revision + 1) as CKRecordValue
            record["rejectionReason"] = cleanReason as CKRecordValue?
            let confirmed = try await saveRecords([record, ledgerRecord], in: context.database)
            return try snapshotAfterCommit(saving: confirmed, deleting: [], context: context)
        } catch {
            throw mapError(error)
        }
    }

    func proof(submissionId: String) async throws -> (Data, Data) {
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
            guard let beforeAsset = record["beforePhoto"] as? CKAsset,
                  let afterAsset = record["afterPhoto"] as? CKAsset,
                  let beforeURL = beforeAsset.fileURL,
                  let afterURL = afterAsset.fileURL else {
                throw AppError.message("Proof photos could not be downloaded from iCloud.")
            }
            let beforeData = try Data(contentsOf: beforeURL)
            let afterData = try Data(contentsOf: afterURL)
            guard beforeData.count <= DomainValidation.maxPhotoBytes,
                  afterData.count <= DomainValidation.maxPhotoBytes else {
                throw AppError.message("Proof photos exceeded the allowed size.")
            }
            return (beforeData, afterData)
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
            let targetIDs = records
                .filter { $0.recordType == RecordType.submission }
                .compactMap { record -> CKRecord.ID? in
                    guard let sub = try? parseSubmission(record),
                          sub.uid == uid, sub.week == week, !sub.photosPurged else { return nil }
                    return record.recordID
                }
            var toSave: [CKRecord] = []
            for id in targetIDs {
                let fresh = try await context.database.record(for: id)
                fresh["beforePhoto"] = nil
                fresh["afterPhoto"] = nil
                fresh["photosPurged"] = Int64(1) as CKRecordValue
                toSave.append(fresh)
            }
            guard !toSave.isEmpty else {
                return try snapshotAfterCommit(saving: [], deleting: [], context: context)
            }
            let confirmed = try await saveRecords(toSave, in: context.database)
            return try snapshotAfterCommit(saving: confirmed, deleting: [], context: context)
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

    func preparePayout(uid: String, week: String, expectedMinor: Int) async throws -> HouseholdSnapshot {
        try await transitionOpenWeekToPayout(uid: uid, week: week, expectedMinor: expectedMinor, markPaidImmediately: false)
    }

    func oneStepPay(uid: String, week: String, expectedMinor: Int) async throws -> HouseholdSnapshot {
        try await transitionOpenWeekToPayout(uid: uid, week: week, expectedMinor: expectedMinor, markPaidImmediately: true)
    }

    private func transitionOpenWeekToPayout(
        uid: String,
        week: String,
        expectedMinor: Int,
        markPaidImmediately: Bool
    ) async throws -> HouseholdSnapshot {
        do {
            let context = try requireContext()
            guard context.isAdmin else {
                throw AppError.validation("Only a household admin can manage payments.")
            }
            let records = try await fetchAllMetadataRecords(in: context.database, zoneID: context.zoneID, incremental: false)
            guard let householdRecord = records.first(where: { $0.recordType == RecordType.household }) else {
                throw AppError.message("Household record not found in iCloud.")
            }
            let household = try parseHousehold(householdRecord)
            guard week < household.week(containing: Date()) else {
                throw AppError.validation("Only closed weeks can be paid.")
            }

            let members = records.filter { $0.recordType == RecordType.member }.compactMap { try? parseMember($0) }
            if uid == household.adminUid || uid == context.uid {
                throw AppError.validation("Family admins cannot pay rewards to themselves.")
            }
            let member = members.first(where: { $0.id == context.uid }) ?? Member(id: context.uid, displayName: "Admin", role: "admin")
            let snapshot = try buildSnapshot(
                records: records,
                uid: context.uid,
                isOwner: context.isOwner,
                household: household,
                member: member,
                members: members
            )

            let weeks = RewardLedger.weeks(
                submissions: snapshot.submissions,
                payouts: snapshot.payouts,
                deductions: snapshot.deductions
            )
            guard let target = weeks.first(where: { $0.uid == uid && $0.week == week }) else {
                throw AppError.validation("No rewards for this week.")
            }
            guard target.paidAt == nil else {
                throw AppError.validation("This reward week has already been paid.")
            }
            guard target.approvedMinor == expectedMinor else {
                throw AppError.validation("The weekly total changed. Check the latest balance.")
            }
            guard target.pendingCount == 0, target.approvedMinor > 0 else {
                throw AppError.validation("Resolve all pending submissions and confirm there is a balance to pay.")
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
            } else {
                record["state"] = "prepared" as CKRecordValue
                record["paidAt"] = nil
                record["paidMinor"] = nil
                record["paidByUid"] = nil
            }
            record["touchNonce"] = UUID().uuidString as CKRecordValue
            let confirmed = try await saveRecords([record], in: context.database)
            return try snapshotAfterCommit(saving: confirmed, deleting: [], context: context)
        } catch {
            throw mapError(error)
        }
    }

    func pay(uid: String, week: String, expectedMinor: Int, payoutId: String) async throws -> HouseholdSnapshot {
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
            throw AppError.validation("Create or join a household first.")
        }
        return Context(database: database, zoneID: zoneID, uid: uid, isOwner: activeIsOwner, isAdmin: activeIsAdmin)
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
        return HouseholdSnapshot(
            uid: uid,
            household: household,
            member: member,
            isOwner: isOwner,
            members: members,
            chores: chores,
            submissions: submissions,
            payouts: payouts,
            deductions: deductions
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
        for (_, result) in saveResults {
            switch result {
            case .success(let saved):
                confirmed.append(saved)
            case .failure(let error):
                throw error
            }
        }
        for (_, result) in deleteResults {
            if case .failure(let error) = result {
                throw error
            }
        }
        return confirmed
    }

    /// Applies server-confirmed records directly to the local zone cache so committed writes never appear failed due to a follow-up network hiccup.
    private func snapshotAfterCommit(
        saving confirmed: [CKRecord],
        deleting deletedIDs: [CKRecord.ID],
        context: Context
    ) throws -> HouseholdSnapshot {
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
                throw AppError.validation("This reward week is locked while the admin prepares payment.")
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

    private func payoutRecordID(uid: String, week: String, zoneID: CKRecordZone.ID) -> CKRecord.ID {
        CKRecord.ID(recordName: "payout_\(week)_\(uid)", zoneID: zoneID)
    }

    private func deductionRecordID(_ id: String, zoneID: CKRecordZone.ID) -> CKRecord.ID {
        CKRecord.ID(recordName: "deduction_\(id)", zoneID: zoneID)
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
            adminUid: record["adminUid"] as? String ?? ""
        )
    }

    private func parseMember(_ record: CKRecord) throws -> Member {
        guard let uid = record["uid"] as? String,
              let displayName = record["displayName"] as? String,
              let role = record["role"] as? String else {
            throw AppError.message("Member data in iCloud is incomplete.")
        }
        let activeFlag = record["memberActive"] as? Int64
        return Member(id: uid, displayName: displayName, role: role, active: activeFlag != 0)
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
            dailyLimitScope: scopeRaw.flatMap(DailyLimitScope.init(rawValue:)) ?? .perMember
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
        return Submission(
            id: stripPrefix("sub_", from: record.recordID.recordName),
            uid: uid,
            choreId: choreId,
            title: title,
            amountMinor: Int(amountMinor),
            status: status,
            completedAt: completedAt,
            week: week,
            revision: Int(revision),
            fingerprint: record["fingerprint"] as? String ?? "",
            rejectionReason: record["rejectionReason"] as? String,
            photosPurged: (record["photosPurged"] as? Int64 ?? 0) != 0,
            beforeCapturedAt: record["beforeCapturedAt"] as? Date,
            afterCapturedAt: record["afterCapturedAt"] as? Date,
            reviewedByUid: record["reviewedByUid"] as? String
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
            paidByUid: record["paidByUid"] as? String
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
            createdByUid: record["createdByUid"] as? String ?? ""
        )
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
            if let partials = ckError.partialErrorsByItemID?.values.first {
                return mapError(partials)
            }
            return AppError.message("Could not sync with iCloud. Please try again.")
        default:
            return AppError.message(ckError.localizedDescription)
        }
    }
}
