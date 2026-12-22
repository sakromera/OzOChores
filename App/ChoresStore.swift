import BackgroundTasks
import CloudKit
import Combine
import Foundation
import UIKit

extension Notification.Name {
    static let ozOChoresCloudKitPush = Notification.Name("com.sakromera.ozochores.cloudKitPush")
}

@MainActor
final class ShareInbox: ObservableObject {
    static let shared = ShareInbox()
    @Published var pendingMetadata: CKShare.Metadata?

    func receive(_ metadata: CKShare.Metadata) {
        pendingMetadata = metadata
    }

    func consume() -> CKShare.Metadata? {
        defer { pendingMetadata = nil }
        return pendingMetadata
    }
}

enum BackgroundSyncResult: Sendable {
    case newData
    case noData
    case failed
}

@MainActor
final class ChoresStore: ObservableObject {
    enum Session {
        case loading
        case iCloudUnavailable(String)
        case onboarding
        case joining(Household)
        case ready(Household, Member)
        case failed(String)
    }

    enum PendingInvite {
        case metadata(CKShare.Metadata)
        case url(URL)
    }

    @Published private(set) var session: Session = .loading
    @Published private(set) var uid: String?
    @Published private(set) var isOwner = false
    @Published private(set) var chores: [Chore] = []
    @Published private(set) var archivedChores: [Chore] = []
    @Published private(set) var submissions: [Submission] = []
    @Published private(set) var weeks: [RewardWeek] = []
    @Published private(set) var deductions: [RewardDeduction] = []
    @Published private(set) var members: [Member] = []
    @Published private(set) var formerMembers: [Member] = []
    @Published private(set) var draftChoreIDs: Set<String> = []
    @Published private(set) var householdChoreCountsByDay: [String: Int] = [:]
    @Published private(set) var shareLinkActive = false
    @Published private(set) var lastSyncedAt: Date?
    @Published private(set) var isOfflineCache = false
    @Published private(set) var syncError: String?
    @Published private(set) var pendingInvite: PendingInvite?
    @Published var inviteErrorBanner: String?

    let backend: HouseholdBackend
    var supportsSharing: Bool { backend.supportsSharing }
    private var allMembersByID: [String: Member] = [:]
    private var lastKnownSnapshot: HouseholdSnapshot?
    private var pendingNotificationTasks: [Task<Void, Never>] = []
    private var pollingTask: Task<Void, Never>?
    private var sessionTask: Task<Void, Never>?
    private var sessionGeneration = UUID()
    private var nextOperationVersion: UInt64 = 0
    private var appliedVersion: UInt64 = 0
    private var accountObserver: NSObjectProtocol?

    init(backend: HouseholdBackend) {
        self.backend = backend
        if backend.supportsSharing {
            accountObserver = NotificationCenter.default.addObserver(
                forName: .CKAccountChanged,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    await self?.handleAccountChangedNotification()
                }
            }
        }
        Task { await reloadSession() }
    }

    deinit {
        pollingTask?.cancel()
        sessionTask?.cancel()
        if let accountObserver {
            NotificationCenter.default.removeObserver(accountObserver)
        }
    }

    private func allocateVersion() -> UInt64 {
        nextOperationVersion &+= 1
        return nextOperationVersion
    }

    private func handleAccountChangedNotification() async {
        // Only tear down the UI if the signed-in iCloud account actually changed or signed out.
        let liveUID = await backend.currentAccountUID()
        if case .ready = session, let currentUID = uid, liveUID == currentUID {
            await refresh()
            return
        }
        await reloadSession()
    }

    func reloadSession() async {
        sessionTask?.cancel()
        pollingTask?.cancel()
        clearData()
        let token = UUID()
        sessionGeneration = token
        appliedVersion = 0
        session = .loading

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            let version = self.allocateVersion()
            do {
                let result = try await self.backend.discover()
                guard !Task.isCancelled, self.sessionGeneration == token else { return }
                self.applyDiscovery(result, version: version)
            } catch {
                guard !Task.isCancelled, self.sessionGeneration == token else { return }
                // Offline launch fallback: only show cached data for a verified current iCloud account.
                let verifiedUID = await self.backend.currentAccountUID()
                guard !Task.isCancelled, self.sessionGeneration == token else { return }
                if let verifiedUID,
                   let cached = HouseholdCacheStore.shared.load(uid: verifiedUID) {
                    self.applySnapshot(cached.snapshot, version: version, syncedAt: cached.syncedAt, offline: true, notifyChanges: false)
                    self.syncError = "Offline — showing last synced household data."
                } else {
                    self.session = .failed(error.localizedDescription)
                }
            }
        }
        sessionTask = task
        await task.value
    }

    /// Performs a sync suitable for background refresh or remote push, returning an accurate fetch outcome.
    func performBackgroundSync() async -> BackgroundSyncResult {
        switch session {
        case .ready:
            let previous = lastKnownSnapshot
            await refresh()
            await flushPendingNotifications()
            if syncError != nil { return .failed }
            return lastKnownSnapshot == previous ? .noData : .newData
        case .failed, .iCloudUnavailable:
            await reloadSession()
            await flushPendingNotifications()
            switch session {
            case .ready: return .newData
            case .failed: return .failed
            default: return .noData
            }
        case .loading, .onboarding, .joining:
            // Never interrupt an active launch, invite acceptance, or onboarding form.
            return .noData
        }
    }

    private func flushPendingNotifications() async {
        let tasks = pendingNotificationTasks
        pendingNotificationTasks.removeAll()
        for task in tasks {
            await task.value
        }
    }

    func refresh() async {
        guard case .ready = session else { return }
        let token = sessionGeneration
        let version = allocateVersion()
        if isOfflineCache {
            // Reconnect silently in the background without tearing down cached UI or in-progress forms.
            do {
                let result = try await backend.discover()
                guard sessionGeneration == token else { return }
                applyDiscovery(result, version: version)
            } catch {
                guard sessionGeneration == token else { return }
                syncError = "Offline — showing last synced household data."
            }
            return
        }
        do {
            let snapshot = try await backend.refresh()
            guard sessionGeneration == token else { return }
            applySnapshot(snapshot, version: version, syncedAt: Date(), offline: false, notifyChanges: true)
            if isOwner {
                shareLinkActive = await backend.isShareLinkActive()
            }
        } catch let error as AppError where error.isAccountChanged || error.isAccessRevoked {
            guard sessionGeneration == token else { return }
            if let currentUID = uid {
                HouseholdCacheStore.shared.remove(uid: currentUID)
                ProofPhotoCache.shared.clearAll(uid: currentUID)
            }
            await reloadSession()
        } catch {
            guard sessionGeneration == token else { return }
            syncError = error.localizedDescription
        }
    }

    func acceptShare(_ metadata: CKShare.Metadata) async {
        if case .ready = session {
            do {
                let result = try await backend.acceptShare(metadata: metadata)
                let version = allocateVersion()
                applyDiscovery(result, version: version)
            } catch {
                inviteErrorBanner = error.localizedDescription
            }
            return
        }
        pendingInvite = .metadata(metadata)
        await runInviteAcceptance { try await self.backend.acceptShare(metadata: metadata) }
    }

    func acceptShare(url: URL) async {
        if case .ready = session {
            do {
                let result = try await backend.acceptShare(url: url)
                let version = allocateVersion()
                applyDiscovery(result, version: version)
            } catch {
                inviteErrorBanner = error.localizedDescription
            }
            return
        }
        pendingInvite = .url(url)
        await runInviteAcceptance { try await self.backend.acceptShare(url: url) }
    }

    func retryPendingInvite() async {
        guard let pendingInvite else {
            await reloadSession()
            return
        }
        switch pendingInvite {
        case .metadata(let metadata):
            await acceptShare(metadata)
        case .url(let url):
            await acceptShare(url: url)
        }
    }

    func dismissPendingInvite() async {
        pendingInvite = nil
        await reloadSession()
    }

    private func runInviteAcceptance(_ work: @escaping () async throws -> DiscoveryResult) async {
        sessionTask?.cancel()
        pollingTask?.cancel()
        clearData()
        let token = UUID()
        sessionGeneration = token
        appliedVersion = 0
        session = .loading

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            let version = self.allocateVersion()
            do {
                let result = try await work()
                guard !Task.isCancelled, self.sessionGeneration == token else { return }
                self.pendingInvite = nil
                self.applyDiscovery(result, version: version)
            } catch {
                guard !Task.isCancelled, self.sessionGeneration == token else { return }
                self.session = .failed(error.localizedDescription)
            }
        }
        sessionTask = task
        await task.value
    }

    func createHousehold(displayName: String, name: String, currency: String, timeZone: String) async throws {
        let token = sessionGeneration
        let snapshot = try await backend.createHousehold(
            displayName: displayName,
            name: name,
            currency: currency,
            timeZone: timeZone
        )
        guard sessionGeneration == token else { return }
        applySnapshot(snapshot, version: allocateVersion(), syncedAt: Date(), offline: false)
    }

    func completeJoin(displayName: String) async throws {
        let token = sessionGeneration
        let snapshot = try await backend.completeJoin(displayName: displayName)
        guard sessionGeneration == token else { return }
        applySnapshot(snapshot, version: allocateVersion(), syncedAt: Date(), offline: false)
    }

    func leaveHousehold() async throws {
        let currentUID = uid
        try await backend.leaveHousehold()
        if let currentUID {
            HouseholdCacheStore.shared.remove(uid: currentUID)
            SubmissionDraftStore.shared.clearAll(uid: currentUID)
            ProofPhotoCache.shared.clearAll(uid: currentUID)
        }
        await reloadSession()
    }

    func deleteHousehold() async throws {
        let currentUID = uid
        try await backend.deleteHousehold()
        if let currentUID {
            HouseholdCacheStore.shared.remove(uid: currentUID)
            SubmissionDraftStore.shared.clearAll(uid: currentUID)
            ProofPhotoCache.shared.clearAll(uid: currentUID)
        }
        await reloadSession()
    }

    func fetchOrCreateShare() async throws -> (CKShare, CKContainer) {
        let result = try await backend.fetchOrCreateShare()
        shareLinkActive = await backend.isShareLinkActive()
        return result
    }

    func fetchOrCreateLinkShare() async throws -> (URL, CKShare, CKContainer) {
        let result = try await backend.fetchOrCreateLinkShare()
        shareLinkActive = true
        return result
    }

    func saveChore(
        choreId: String,
        isNew: Bool,
        title: String,
        amountMinor: Int,
        details: String? = nil,
        dailyLimit: Int? = nil,
        dailyLimitScope: DailyLimitScope = .perMember
    ) async throws {
        let token = sessionGeneration
        let snapshot = try await backend.saveChore(
            choreId: choreId,
            isNew: isNew,
            title: title,
            amountMinor: amountMinor,
            details: details,
            dailyLimit: dailyLimit,
            dailyLimitScope: dailyLimitScope
        )
        guard sessionGeneration == token else { return }
        applySnapshot(snapshot, version: allocateVersion(), syncedAt: Date(), offline: false)
    }

    func archiveChore(choreId: String) async throws {
        let token = sessionGeneration
        let snapshot = try await backend.archiveChore(choreId: choreId)
        guard sessionGeneration == token else { return }
        applySnapshot(snapshot, version: allocateVersion(), syncedAt: Date(), offline: false)
    }

    func restoreChore(choreId: String) async throws {
        let token = sessionGeneration
        let snapshot = try await backend.restoreChore(choreId: choreId)
        guard sessionGeneration == token else { return }
        applySnapshot(snapshot, version: allocateVersion(), syncedAt: Date(), offline: false)
    }

    func updateMemberRole(memberId: String, isAdmin: Bool) async throws {
        let token = sessionGeneration
        let snapshot = try await backend.updateMemberRole(memberId: memberId, isAdmin: isAdmin)
        guard sessionGeneration == token else { return }
        applySnapshot(snapshot, version: allocateVersion(), syncedAt: Date(), offline: false)
    }

    func removeMember(memberId: String) async throws {
        let token = sessionGeneration
        let snapshot = try await backend.removeMember(memberId: memberId)
        guard sessionGeneration == token else { return }
        applySnapshot(snapshot, version: allocateVersion(), syncedAt: Date(), offline: false)
    }

    func submit(
        submissionId: String,
        choreId: String,
        beforeCapturedAt: Date,
        afterCapturedAt: Date,
        expectedMinor: Int,
        before: Data,
        after: Data
    ) async throws {
        let token = sessionGeneration
        let submittingUID = uid
        let snapshot = try await backend.submit(
            submissionId: submissionId,
            choreId: choreId,
            beforeCapturedAt: beforeCapturedAt,
            afterCapturedAt: afterCapturedAt,
            expectedMinor: expectedMinor,
            before: before,
            after: after
        )
        if let submittingUID {
            SubmissionDraftStore.shared.remove(uid: submittingUID, choreId: choreId)
            _ = ProofPhotoCache.shared.store(uid: submittingUID, submissionId: submissionId, before: before, after: after)
        }
        guard sessionGeneration == token else { return }
        applySnapshot(snapshot, version: allocateVersion(), syncedAt: Date(), offline: false)
    }

    func correct(submissionId: String, completedAt: Date, revision: Int) async throws {
        let token = sessionGeneration
        let snapshot = try await backend.correct(submissionId: submissionId, completedAt: completedAt, revision: revision)
        guard sessionGeneration == token else { return }
        applySnapshot(snapshot, version: allocateVersion(), syncedAt: Date(), offline: false)
    }

    func withdrawSubmission(submissionId: String, revision: Int) async throws {
        let token = sessionGeneration
        let snapshot = try await backend.withdrawSubmission(submissionId: submissionId, revision: revision)
        guard sessionGeneration == token else { return }
        applySnapshot(snapshot, version: allocateVersion(), syncedAt: Date(), offline: false)
    }

    func purgePaidWeekPhotos(uid targetUID: String, week: String) async throws {
        let token = sessionGeneration
        let snapshot = try await backend.purgePaidWeekPhotos(uid: targetUID, week: week)
        guard sessionGeneration == token else { return }
        applySnapshot(snapshot, version: allocateVersion(), syncedAt: Date(), offline: false)
    }

    func addDeduction(
        deductionId: String,
        uid targetUID: String,
        reason: String,
        amountMinor: Int,
        occurredAt: Date
    ) async throws {
        let token = sessionGeneration
        let snapshot = try await backend.addDeduction(
            deductionId: deductionId,
            uid: targetUID,
            reason: reason,
            amountMinor: amountMinor,
            occurredAt: occurredAt
        )
        guard sessionGeneration == token else { return }
        applySnapshot(snapshot, version: allocateVersion(), syncedAt: Date(), offline: false)
    }

    func removeDeduction(deductionId: String) async throws {
        let token = sessionGeneration
        let snapshot = try await backend.removeDeduction(deductionId: deductionId)
        guard sessionGeneration == token else { return }
        applySnapshot(snapshot, version: allocateVersion(), syncedAt: Date(), offline: false)
    }

    func review(
        submissionId: String,
        status: SubmissionStatus,
        revision: Int,
        rejectionReason: String? = nil
    ) async throws {
        let token = sessionGeneration
        let snapshot = try await backend.review(
            submissionId: submissionId,
            status: status,
            revision: revision,
            rejectionReason: rejectionReason
        )
        guard sessionGeneration == token else { return }
        applySnapshot(snapshot, version: allocateVersion(), syncedAt: Date(), offline: false)
    }

    func proofImages(for submission: Submission) async throws -> (UIImage, UIImage) {
        let cacheUID = uid ?? "default"
        if let cached = ProofPhotoCache.shared.cachedImages(uid: cacheUID, submissionId: submission.id) {
            return cached
        }
        let pair = try await backend.proof(submissionId: submission.id)
        let decoded = try await Task.detached(priority: .userInitiated) {
            guard let images = ProofPhotoCache.shared.store(
                uid: cacheUID,
                submissionId: submission.id,
                before: pair.0,
                after: pair.1
            ) else {
                throw AppError.message("One or both proof photos could not be opened.")
            }
            return images
        }.value
        return decoded
    }

    func preparePayout(uid targetUID: String, week: String, expectedMinor: Int) async throws {
        let token = sessionGeneration
        let snapshot = try await backend.preparePayout(uid: targetUID, week: week, expectedMinor: expectedMinor)
        guard sessionGeneration == token else { return }
        applySnapshot(snapshot, version: allocateVersion(), syncedAt: Date(), offline: false)
    }

    func oneStepPay(uid targetUID: String, week: String, expectedMinor: Int) async throws {
        let token = sessionGeneration
        let snapshot = try await backend.oneStepPay(uid: targetUID, week: week, expectedMinor: expectedMinor)
        guard sessionGeneration == token else { return }
        applySnapshot(snapshot, version: allocateVersion(), syncedAt: Date(), offline: false)
    }

    func pay(uid targetUID: String, week: String, expectedMinor: Int, payoutId: String) async throws {
        let token = sessionGeneration
        let snapshot = try await backend.pay(uid: targetUID, week: week, expectedMinor: expectedMinor, payoutId: payoutId)
        guard sessionGeneration == token else { return }
        applySnapshot(snapshot, version: allocateVersion(), syncedAt: Date(), offline: false)
    }

    func cancelPayout(uid targetUID: String, week: String, payoutId: String) async throws {
        let token = sessionGeneration
        let snapshot = try await backend.cancelPayout(uid: targetUID, week: week, payoutId: payoutId)
        guard sessionGeneration == token else { return }
        applySnapshot(snapshot, version: allocateVersion(), syncedAt: Date(), offline: false)
    }

    func refreshDrafts() {
        guard let currentUID = uid else {
            draftChoreIDs = []
            return
        }
        draftChoreIDs = SubmissionDraftStore.shared.draftChoreIDs(uid: currentUID)
    }

    func isDailyLimitReached(for chore: Chore, on date: Date, household: Household) -> Bool {
        guard let limit = chore.dailyLimit else { return false }
        let dayKey = household.dayKey(for: date)
        if chore.dailyLimitScope == .household {
            return (householdChoreCountsByDay["\(chore.id)|\(dayKey)"] ?? 0) >= limit
        }
        let ownCount = submissions.filter {
            $0.uid == uid && $0.choreId == chore.id && $0.status != .rejected
                && household.dayKey(for: $0.completedAt) == dayKey
        }.count
        return ownCount >= limit
    }

    func name(for id: String) -> String {
        allMembersByID[id]?.displayName ?? members.first { $0.id == id }?.displayName ?? "Former member"
    }

    private func applyDiscovery(_ result: DiscoveryResult, version: UInt64) {
        switch result {
        case .iCloudUnavailable(let message):
            clearData()
            session = .iCloudUnavailable(message)
        case .onboarding(let userID):
            clearData()
            uid = userID
            session = .onboarding
        case .needsProfile(let household, let userID):
            clearData()
            uid = userID
            session = .joining(household)
        case .ready(let snapshot):
            applySnapshot(snapshot, version: version, syncedAt: Date(), offline: false, notifyChanges: true)
            if backend.supportsSharing {
                Task { @MainActor in
                    _ = await HouseholdNotificationManager.shared.requestAuthorizationIfNeeded()
                }
            }
            if snapshot.isOwner {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.shareLinkActive = await self.backend.isShareLinkActive()
                }
            }
        }
    }

    private func applySnapshot(
        _ snapshot: HouseholdSnapshot,
        version: UInt64,
        syncedAt: Date,
        offline: Bool,
        notifyChanges: Bool = false
    ) {
        guard version >= appliedVersion else { return }
        appliedVersion = version

        let previousBaseline = lastKnownSnapshot
            ?? (backend.supportsSharing ? HouseholdCacheStore.shared.load(uid: snapshot.uid)?.snapshot : nil)
        if notifyChanges && !offline, let previousBaseline {
            let events = HouseholdChangeDetector.detect(previous: previousBaseline, current: snapshot)
            if !events.isEmpty && backend.supportsSharing {
                let task = Task { @MainActor in
                    await HouseholdNotificationManager.shared.post(events: events)
                }
                pendingNotificationTasks.append(task)
            }
        }
        lastKnownSnapshot = snapshot

        uid = snapshot.uid
        isOwner = snapshot.isOwner

        chores = snapshot.chores
            .filter(\.active)
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        archivedChores = snapshot.chores
            .filter { !$0.active }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }

        allMembersByID = Dictionary(uniqueKeysWithValues: snapshot.members.map { ($0.id, $0) })
        let activeMembers = snapshot.members.filter(\.active)

        // Exclude only the household owner from reward ledgers so historical rewards of promoted/former members stay accessible.
        let ownerUID = snapshot.household.adminUid
        let memberSubmissions = snapshot.submissions.filter { ownerUID.isEmpty || $0.uid != ownerUID }

        // Privacy-preserving per-chore daily counts across the whole family (exposes only counts, never sibling identities or photos).
        var familyCounts: [String: Int] = [:]
        for sub in memberSubmissions where sub.status != .rejected {
            let key = "\(sub.choreId)|\(snapshot.household.dayKey(for: sub.completedAt))"
            familyCounts[key, default: 0] += 1
        }
        householdChoreCountsByDay = familyCounts

        let visibleSubmissions = snapshot.member.isAdmin
            ? memberSubmissions
            : memberSubmissions.filter { $0.uid == snapshot.uid }
        submissions = visibleSubmissions.sorted { $0.completedAt > $1.completedAt }

        let memberPayouts = snapshot.payouts.filter { ownerUID.isEmpty || $0.uid != ownerUID }
        let visiblePayouts = snapshot.member.isAdmin
            ? memberPayouts
            : memberPayouts.filter { $0.uid == snapshot.uid }
        let memberDeductions = snapshot.deductions.filter { ownerUID.isEmpty || $0.uid != ownerUID }
        let visibleDeductions = snapshot.member.isAdmin
            ? memberDeductions
            : memberDeductions.filter { $0.uid == snapshot.uid }
        deductions = visibleDeductions.sorted { $0.occurredAt > $1.occurredAt }
        weeks = RewardLedger.weeks(
            submissions: visibleSubmissions,
            payouts: visiblePayouts,
            deductions: visibleDeductions
        )

        if snapshot.member.isAdmin {
            members = activeMembers.sorted {
                $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
            }
            formerMembers = snapshot.members
                .filter { !$0.active }
                .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        } else {
            members = [snapshot.member]
            formerMembers = []
        }

        refreshDrafts()
        if backend.supportsSharing {
            let pendingCount = submissions.filter { $0.status == .pending }.count
            let isAdminUser = snapshot.member.isAdmin
            let badgeTask = Task { @MainActor in
                await HouseholdNotificationManager.shared.updateBadge(
                    pendingReviewCount: pendingCount,
                    isAdmin: isAdminUser
                )
            }
            pendingNotificationTasks.append(badgeTask)
        }
        lastSyncedAt = syncedAt
        isOfflineCache = offline
        if !offline {
            syncError = nil
            if backend.supportsSharing {
                HouseholdCacheStore.shared.save(snapshot: snapshot, syncedAt: syncedAt)
            }
        }
        session = .ready(snapshot.household, snapshot.member)
        startPollingIfNeeded()
    }

    private func clearData() {
        pollingTask?.cancel()
        isOwner = false
        chores = []
        archivedChores = []
        submissions = []
        weeks = []
        deductions = []
        members = []
        formerMembers = []
        allMembersByID = [:]
        lastKnownSnapshot = nil
        draftChoreIDs = []
        householdChoreCountsByDay = [:]
        shareLinkActive = false
        lastSyncedAt = nil
        isOfflineCache = false
        syncError = nil
        ProofPhotoCache.shared.clearMemory()
        if backend.supportsSharing {
            let token = sessionGeneration
            Task { @MainActor [weak self] in
                guard let self, self.sessionGeneration == token else { return }
                if case .ready = self.session { return }
                await HouseholdNotificationManager.shared.updateBadge(pendingReviewCount: 0, isAdmin: false)
            }
        }
    }

    private func startPollingIfNeeded() {
        guard pollingTask == nil || pollingTask?.isCancelled == true else { return }
        pollingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled, let self else { break }
                if case .ready = self.session {
                    await self.refresh()
                }
            }
        }
    }
}
