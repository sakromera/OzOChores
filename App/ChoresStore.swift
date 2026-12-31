import BackgroundTasks
import CloudKit
import Combine
import Foundation
import SwiftUI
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
    @Published private(set) var adHocRewards: [AdHocReward] = []
    /// Every report for admins. For members, the ones they're part of.
    @Published private(set) var incidents: [Incident] = []
    @Published private(set) var members: [Member] = []
    @Published private(set) var formerMembers: [Member] = []
    /// This admin's answers to the chore setup, if they've done it on this device.
    @Published private(set) var choreSetup: ChoreSetupAnswers?
    @Published private(set) var draftChoreIDs: Set<String> = []
    @Published private(set) var householdChoreCountsByDay: [String: Int] = [:]
    @Published private(set) var shareLinkActive = false
    @Published private(set) var lastSyncedAt: Date?
    @Published private(set) var isOfflineCache = false
    @Published private(set) var syncError: String?
    @Published private(set) var pendingInvite: PendingInvite?
    @Published var inviteErrorBanner: String?

    /// The screen sending each chore right now. Sending carries on after its screen is closed, so another screen
    /// for the same chore has to wait instead of changing or sending the draft at the same time.
    @Published private(set) var sendingChores: [String: UUID] = [:]

    let backend: HouseholdBackend
    var supportsSharing: Bool { backend.supportsSharing }
    private var allMembersByID: [String: Member] = [:]
    private var lastKnownSnapshot: HouseholdSnapshot?
    private var choreSetupHousehold: Household?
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
        // Not if someone already asked for it: this load would replace that one, and it would return with nothing loaded
        Task { if sessionTask == nil { await reloadSession() } }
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
        // Without an answer, refresh() works out whether they signed out or iCloud is only unavailable for a moment.
        let liveUID = await backend.currentAccountUID()
        if case .ready = session, let currentUID = uid, liveUID == nil || liveUID == currentUID {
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
                    self.syncError = "You’re offline. Showing what was last synced."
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
            // Never leave one account's household on screen for another.
            if let liveUID = await backend.currentAccountUID(), liveUID != uid {
                guard sessionGeneration == token else { return }
                await reloadSession()
                return
            }
            // Reconnect silently in the background without tearing down cached UI or in-progress forms.
            do {
                let result = try await backend.discover()
                guard sessionGeneration == token else { return }
                applyDiscovery(result, version: version)
            } catch {
                guard sessionGeneration == token else { return }
                syncError = "You’re offline. Showing what was last synced."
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
                // The answers exist nowhere else, and are still right if this account signs in again.
                if error.isAccessRevoked { ChoreSetupStore.shared.remove(uid: currentUID) }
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
            ChoreSetupStore.shared.remove(uid: currentUID)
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
            ChoreSetupStore.shared.remove(uid: currentUID)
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
        dailyLimitScope: DailyLimitScope = .perMember,
        shortTaskThresholdMinutes: Int? = nil
    ) async throws {
        let token = sessionGeneration
        let snapshot = try await backend.saveChore(
            choreId: choreId,
            isNew: isNew,
            title: title,
            amountMinor: amountMinor,
            details: details,
            dailyLimit: dailyLimit,
            dailyLimitScope: dailyLimitScope,
            shortTaskThresholdMinutes: shortTaskThresholdMinutes
        )
        guard sessionGeneration == token else { return }
        applySnapshot(snapshot, version: allocateVersion(), syncedAt: Date(), offline: false)
    }

    /// Adds the chores that aren't in the household's list yet, all or none. Fails if the household was switched meanwhile,
    /// or if one of the admin's `own` chores has a name that's taken, since skipping it would lose what they wrote.
    func addChores(_ chores: [Chore], own: Set<String> = [], to household: Household) async throws {
        // Another admin may have added some by hand since the last sync, which only their names can tell.
        await refresh()
        guard isCurrent(household) else { throw AppError.accountChanged }
        guard syncError == nil else {
            throw AppError.message("Couldn’t check your family’s chores in iCloud. Check your connection and try again.")
        }
        let existing = self.chores + archivedChores
        let new = chores.filter { chore in !existing.contains { $0.id == chore.id } }
            .filter { chore in own.contains(chore.id) || !existing.contains { $0.title.isSameChoreName(as: chore.title) } }
        if let taken = new.first(where: { chore in existing.contains { $0.title.isSameChoreName(as: chore.title) } }) {
            throw AppError.validation("Your family already has a chore called “\(taken.title)”. Untick yours to add the rest.")
        }
        guard !new.isEmpty else { return }
        let token = sessionGeneration
        let snapshot = try await backend.addChores(new)
        guard sessionGeneration == token else { return }
        applySnapshot(snapshot, version: allocateVersion(), syncedAt: Date(), offline: false)
    }

    private func isCurrent(_ household: Household) -> Bool {
        guard case .ready(let current, _) = session else { return false }
        return current.isSameHousehold(as: household)
    }

    func saveChoreSetup(_ answers: ChoreSetupAnswers, household: Household) {
        guard isCurrent(household) else { return }
        choreSetup = answers
        if backend.supportsSharing, let uid {
            ChoreSetupStore.shared.save(answers, uid: uid, household: household)
        }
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

    func updateHouseholdRules(_ changes: [HouseholdRuleChange]) async throws {
        let token = sessionGeneration
        let snapshot = try await backend.updateHouseholdRules(changes)
        guard sessionGeneration == token else { return }
        applySnapshot(snapshot, version: allocateVersion(), syncedAt: Date(), offline: false)
    }

    func updateMemberRole(memberId: String, isAdmin: Bool) async throws {
        let token = sessionGeneration
        let snapshot = try await backend.updateMemberRole(memberId: memberId, isAdmin: isAdmin)
        guard sessionGeneration == token else { return }
        applySnapshot(snapshot, version: allocateVersion(), syncedAt: Date(), offline: false)
    }

    func updateMemberPayout(
        memberId: String,
        method: PayoutMethodKind?,
        destination: String?,
        label: String? = nil,
        expectedPrevious: MemberPayoutSnapshot? = nil
    ) async throws {
        let token = sessionGeneration
        let snapshot = try await backend.updateMemberPayout(
            memberId: memberId,
            method: method,
            destination: destination,
            label: label,
            expectedPrevious: expectedPrevious
        )
        guard sessionGeneration == token else { return }
        applySnapshot(snapshot, version: allocateVersion(), syncedAt: Date(), offline: false)
    }

    func removeMember(memberId: String) async throws {
        let token = sessionGeneration
        let snapshot = try await backend.removeMember(memberId: memberId)
        guard sessionGeneration == token else { return }
        applySnapshot(snapshot, version: allocateVersion(), syncedAt: Date(), offline: false)
    }

    func uploadProofPhoto(
        submissionId: String,
        photoId: String,
        side: PhotoSide,
        capturedAt: Date,
        data: Data
    ) async throws {
        try await backend.uploadProofPhoto(
            submissionId: submissionId,
            photoId: photoId,
            side: side,
            capturedAt: capturedAt,
            data: data
        )
    }

    func deleteStagedProofPhotos(photoIds: [String], submissionId: String) async {
        await backend.deleteStagedProofPhotos(photoIds: photoIds, submissionId: submissionId)
    }

    func submitMulti(
        submissionId: String,
        choreId: String,
        expectedMinor: Int,
        before: [StagedProofPhoto],
        after: [StagedProofPhoto]
    ) async throws {
        let token = sessionGeneration
        let submittingUID = uid
        let snapshot = try await backend.submitMulti(
            submissionId: submissionId,
            choreId: choreId,
            expectedMinor: expectedMinor,
            before: before,
            after: after
        )
        if let submittingUID {
            SubmissionDraftStore.shared.remove(uid: submittingUID, choreId: choreId)
            _ = ProofPhotoCache.shared.storeSets(
                uid: submittingUID,
                submissionId: submissionId,
                before: before.map(\.data),
                after: after.map(\.data)
            )
        }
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

    func recordEarlyPayment(_ payment: EarlyPayment) async throws {
        let token = sessionGeneration
        let snapshot = try await backend.recordEarlyPayment(payment)
        guard sessionGeneration == token else { return }
        applySnapshot(snapshot, version: allocateVersion(), syncedAt: Date(), offline: false)
    }

    func removeDeduction(deductionId: String) async throws {
        let token = sessionGeneration
        let snapshot = try await backend.removeDeduction(deductionId: deductionId)
        guard sessionGeneration == token else { return }
        applySnapshot(snapshot, version: allocateVersion(), syncedAt: Date(), offline: false)
    }

    func addAdHocReward(
        rewardId: String,
        uid targetUID: String,
        reason: String,
        amountMinor: Int,
        occurredAt: Date
    ) async throws {
        let token = sessionGeneration
        let snapshot = try await backend.addAdHocReward(
            rewardId: rewardId,
            uid: targetUID,
            reason: reason,
            amountMinor: amountMinor,
            occurredAt: occurredAt
        )
        guard sessionGeneration == token else { return }
        applySnapshot(snapshot, version: allocateVersion(), syncedAt: Date(), offline: false)
    }

    func reverseAdHocReward(rewardId: String, reason: String? = nil) async throws {
        let token = sessionGeneration
        let snapshot = try await backend.reverseAdHocReward(rewardId: rewardId, reason: reason)
        guard sessionGeneration == token else { return }
        applySnapshot(snapshot, version: allocateVersion(), syncedAt: Date(), offline: false)
    }

    func createIncident(_ draft: IncidentDraft) async throws {
        let token = sessionGeneration
        let snapshot = try await backend.createIncident(draft)
        guard sessionGeneration == token else { return }
        applySnapshot(snapshot, version: allocateVersion(), syncedAt: Date(), offline: false)
    }

    func reviewIncident(incidentId: String, approvedMinor: Int?, comment: String?) async throws {
        let token = sessionGeneration
        let snapshot = try await backend.reviewIncident(incidentId: incidentId, approvedMinor: approvedMinor, comment: comment)
        guard sessionGeneration == token else { return }
        applySnapshot(snapshot, version: allocateVersion(), syncedAt: Date(), offline: false)
    }

    /// Without bonuses that one member paid another, which are only stored alongside.
    var misbehaviors: [Incident] { incidents.filter { $0.category != .bonus } }

    /// The transfer an approved incident made. Members only see their own side of it.
    func transfer(for incident: Incident) -> AdHocReward? {
        adHocRewards.first { $0.incidentId == incident.id }
    }

    /// A member's balance for a week, as it would be with `change` added.
    func balance(of uid: String, week: String, adding change: Int) -> Int {
        guard let snapshot = lastKnownSnapshot else { return 0 }
        let extra = AdHocReward(
            id: "preview", uid: uid, reason: "", amountMinor: change, occurredAt: Date(), week: week, createdByUid: ""
        )
        return RewardLedger.weeks(
            submissions: snapshot.submissions.filter { $0.uid == uid },
            payouts: snapshot.payouts.filter { $0.uid == uid },
            deductions: snapshot.deductions.filter { $0.uid == uid },
            adHocRewards: snapshot.adHocRewards.filter { $0.uid == uid } + [extra],
            household: snapshot.household
        ).first { $0.week == week }?.balanceMinor ?? 0
    }

    /// Something a parent has to decide.
    enum Waiting: Identifiable {
        case chore(Submission)
        case report(Incident)

        var id: String {
            switch self {
            case .chore(let submission): submission.id
            case .report(let incident): incident.id
            }
        }

        var date: Date {
            switch self {
            case .chore(let submission): submission.submittedAt ?? submission.completedAt
            case .report(let incident): incident.createdAt
            }
        }
    }

    /// Everything waiting for a parent, newest first.
    var waiting: [Waiting] {
        (submissions.filter { $0.status == .pending }.map(Waiting.chore)
            + incidents.filter { $0.status == .pending }.map(Waiting.report))
            .sorted { $0.date > $1.date }
    }

    var pendingReviewCount: Int { waiting.count }

    /// Whether the person using this phone is a parent right now, which another parent can change at any time.
    var isParent: Bool { isOwner || uid.flatMap(memberRecord)?.isAdmin == true }

    func weeks(of uid: String) -> [RewardWeek] { weeks.filter { $0.uid == uid } }

    /// Without the parent's own from when they were a child here, because someone else has to pay those.
    var weeksToPay: [RewardWeek] { weeks.filter { $0.uid != uid } }

    /// Whoever has rewards to show: the children, then people who have a history but left or became a parent.
    var rewardMembers: [Member] {
        let children = members.filter { !$0.isAdmin }
        let history = Set(weeks.map(\.uid)).subtracting(children.map(\.id)).subtracting([uid ?? ""])
        return children + history.map { memberRecord(for: $0) ?? Member(id: $0, displayName: name(for: $0), role: "member", active: false) }
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    /// Parents share one color. Counting everyone who ever joined keeps the others from changing when someone leaves
    /// or changes role.
    func avatarColor(for uid: String) -> Color {
        let colors: [UInt32] = [0x2B7A3D, 0x08758A, 0x7A4FD0, 0xC2378A, 0xB8560E, 0x1D6FB8]
        guard memberRecord(for: uid)?.isAdmin == false, let index = allMembersByID.keys.sorted().firstIndex(of: uid) else {
            return Color(hex: 0x5B6B75)
        }
        return Color(hex: colors[index % colors.count])
    }

    /// The child's chores that were sent back in the last week and not sent again since, unless that week is already paid.
    func sentBackChores(now: Date) -> [Submission] {
        let paidWeeks = Set(weeks.filter { $0.payoutId != nil }.map(\.week))
        return submissions.filter { submission in
            let sentBackAt = submission.reviewHistory.last?.reviewedAt ?? submission.completedAt
            return submission.status == .rejected && !paidWeeks.contains(submission.week)
                && now.timeIntervalSince(sentBackAt) < 7 * 86_400
                && chores.contains { $0.id == submission.choreId }
                && !submissions.contains {
                    $0.id != submission.id && $0.choreId == submission.choreId && ($0.submittedAt ?? $0.completedAt) > sentBackAt
                }
        }
    }

    /// Active members who earn rewards. Unlike `members`, it includes the others when a member is signed in.
    var earningMembers: [Member] {
        allMembersByID.values
            .filter { $0.active && !$0.isAdmin }
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    func review(
        submissionId: String,
        status: SubmissionStatus,
        revision: Int,
        rejectionReason: String? = nil,
        grantedAmountMinor: Int? = nil
    ) async throws {
        let token = sessionGeneration
        let snapshot = try await backend.review(
            submissionId: submissionId,
            status: status,
            revision: revision,
            rejectionReason: rejectionReason,
            grantedAmountMinor: grantedAmountMinor
        )
        guard sessionGeneration == token else { return }
        applySnapshot(snapshot, version: allocateVersion(), syncedAt: Date(), offline: false)
    }

    func proofImageSets(for submission: Submission) async throws -> (before: [UIImage], after: [UIImage]) {
        let cacheUID = uid ?? "default"
        let expectedBefore = max(1, submission.beforePhotoIds.count)
        let expectedAfter = max(1, submission.afterPhotoIds.count)
        if let cached = ProofPhotoCache.shared.cachedPhotoSets(
            uid: cacheUID,
            submissionId: submission.id,
            expectedBeforeCount: expectedBefore,
            expectedAfterCount: expectedAfter
        ) {
            return cached
        }
        let sets = try await backend.proofSets(submissionId: submission.id)
        let decoded = try await Task.detached(priority: .userInitiated) {
            guard let images = ProofPhotoCache.shared.storeSets(
                uid: cacheUID,
                submissionId: submission.id,
                before: sets.before,
                after: sets.after
            ) else {
                throw AppError.message("One or more proof photos could not be opened.")
            }
            return images
        }.value
        return decoded
    }

    func proofImages(for submission: Submission) async throws -> (UIImage, UIImage) {
        let sets = try await proofImageSets(for: submission)
        guard let firstBefore = sets.before.first, let firstAfter = sets.after.first else {
            throw AppError.message("One or both proof photos could not be opened.")
        }
        return (firstBefore, firstAfter)
    }

    func preparePayout(uid targetUID: String, week: String, expectedMinor: Int) async throws {
        let token = sessionGeneration
        let snapshot = try await backend.preparePayout(uid: targetUID, week: week, expectedMinor: expectedMinor)
        guard sessionGeneration == token else { return }
        applySnapshot(snapshot, version: allocateVersion(), syncedAt: Date(), offline: false)
    }

    func oneStepPay(
        uid targetUID: String,
        week: String,
        expectedMinor: Int,
        paymentMethod: PayoutMethodKind? = nil
    ) async throws {
        let token = sessionGeneration
        let snapshot = try await backend.oneStepPay(
            uid: targetUID,
            week: week,
            expectedMinor: expectedMinor,
            paymentMethod: paymentMethod
        )
        guard sessionGeneration == token else { return }
        applySnapshot(snapshot, version: allocateVersion(), syncedAt: Date(), offline: false)
    }

    func pay(
        uid targetUID: String,
        week: String,
        expectedMinor: Int,
        payoutId: String,
        paymentMethod: PayoutMethodKind? = nil
    ) async throws {
        let token = sessionGeneration
        let snapshot = try await backend.pay(
            uid: targetUID,
            week: week,
            expectedMinor: expectedMinor,
            payoutId: payoutId,
            paymentMethod: paymentMethod
        )
        guard sessionGeneration == token else { return }
        applySnapshot(snapshot, version: allocateVersion(), syncedAt: Date(), offline: false)
    }

    func cancelPayout(uid targetUID: String, week: String, payoutId: String) async throws {
        let token = sessionGeneration
        let snapshot = try await backend.cancelPayout(uid: targetUID, week: week, payoutId: payoutId)
        guard sessionGeneration == token else { return }
        applySnapshot(snapshot, version: allocateVersion(), syncedAt: Date(), offline: false)
    }

    func beginSending(choreID: String, from screenID: UUID) -> Bool {
        guard sendingChores[choreID] == nil else { return false }
        sendingChores[choreID] = screenID
        return true
    }

    func endSending(choreID: String) {
        sendingChores[choreID] = nil
    }

    /// If the reply confirming a sent chore gets lost, its draft stays behind, locked, and blocks the next submission.
    /// Once iCloud shows the chore with exactly those photos, the draft has done its job.
    private func removeSentDrafts(uid: String, submissions: [Submission]) {
        for draft in SubmissionDraftStore.shared.drafts(uid: uid)
        where draft.attemptedAmount != nil && sendingChores[draft.choreId] == nil {
            let wasSent = submissions.contains {
                $0.id == draft.submissionId
                    && $0.beforePhotoIds == draft.beforePhotos.map(\.id)
                    && $0.afterPhotoIds == draft.afterPhotos.map(\.id)
            }
            if wasSent { SubmissionDraftStore.shared.remove(uid: uid, choreId: draft.choreId) }
        }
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

    /// True when the signed-in member's reward week containing `date` is paid or being paid.
    func isWeekLocked(containing date: Date, household: Household) -> Bool {
        let week = household.week(containing: date)
        return weeks.contains { $0.uid == uid && $0.week == week && $0.payoutId != nil }
    }

    /// Returns recent open calendar days (within unlocked weeks, newest first) where this chore has not hit its daily limit.
    func openRecentDays(
        for chore: Chore,
        endingAt now: Date,
        household: Household,
        maxDays: Int = 7
    ) -> [Date] {
        let lockedWeeks = Set(weeks.filter { $0.uid == uid && $0.payoutId != nil }.map(\.week))
        return household.recentOpenDays(endingAt: now, maxDays: maxDays, lockedWeeks: lockedWeeks).filter { day in
            !isDailyLimitReached(for: chore, on: day, household: household)
        }
    }

    func name(for id: String) -> String {
        allMembersByID[id]?.displayName ?? members.first { $0.id == id }?.displayName ?? "Someone who left"
    }

    func memberRecord(for id: String) -> Member? {
        allMembersByID[id] ?? members.first { $0.id == id }
    }

    /// The family's rule, or what this phone used before it became one.
    var quickFinishMinutes: Int {
        lastKnownSnapshot?.household.rules.quickFinishMinutes ?? ShortTaskThresholdSettings.adminDefaultMinutes
    }

    /// Resolves the effective short-task warning threshold (in minutes) for a chore: its own, or the family's.
    func shortTaskThresholdMinutes(for choreId: String) -> Int {
        if let chore = chores.first(where: { $0.id == choreId }) ?? archivedChores.first(where: { $0.id == choreId }),
           let custom = chore.shortTaskThresholdMinutes {
            return custom
        }
        return quickFinishMinutes
    }

    /// Admin-only short-task badge text (e.g. "Quick · 2 min") when duration is strictly below threshold; nil otherwise.
    func shortTaskFlagText(for submission: Submission) -> String? {
        let threshold = shortTaskThresholdMinutes(for: submission.choreId)
        guard submission.isShortDuration(thresholdMinutes: threshold),
              let durationText = submission.formattedDuration else {
            return nil
        }
        return "Quick · \(durationText)"
    }

    /// The same child sent the same chore more than once for one day.
    func isPossibleDuplicate(_ submission: Submission, household: Household) -> Bool {
        let day = household.dayKey(for: submission.completedAt)
        return submissions.contains {
            $0.id != submission.id && $0.uid == submission.uid && $0.choreId == submission.choreId
                && $0.status != .rejected && household.dayKey(for: $0.completedAt) == day
        }
    }

    private func applyDiscovery(_ result: DiscoveryResult, version: UInt64) {
        switch result {
        case .iCloudUnavailable(let message):
            clearData()
            session = .iCloudUnavailable(message)
        case .onboarding(let userID):
            ChoreSetupStore.shared.remove(uid: userID)
            clearData()
            uid = userID
            session = .onboarding
        case .needsProfile(let household, let userID):
            ChoreSetupStore.shared.remove(uid: userID)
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
        if !offline, let previousBaseline {
            // Saving something can bring in a report or chores that just arrived, which would otherwise never be announced.
            let events = HouseholdChangeDetector.detect(previous: previousBaseline, current: snapshot).filter {
                switch $0.route {
                case .incident, .chore, .chores: true
                default: notifyChanges
                }
            }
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
        if choreSetupHousehold?.isSameHousehold(as: snapshot.household) != true {
            choreSetupHousehold = snapshot.household
            choreSetup = backend.supportsSharing
                ? ChoreSetupStore.shared.load(uid: snapshot.uid, household: snapshot.household)
                : nil
        }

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
        let memberAdHoc = snapshot.adHocRewards.filter { ownerUID.isEmpty || $0.uid != ownerUID }
        let visibleAdHoc = snapshot.member.isAdmin
            ? memberAdHoc
            : memberAdHoc.filter { $0.uid == snapshot.uid }
        adHocRewards = visibleAdHoc.sorted { $0.occurredAt > $1.occurredAt }
        weeks = RewardLedger.weeks(
            submissions: visibleSubmissions,
            payouts: visiblePayouts,
            deductions: visibleDeductions,
            adHocRewards: visibleAdHoc,
            household: snapshot.household
        )
        incidents = snapshot.incidents
            .filter { snapshot.member.isAdmin || $0.involves(snapshot.uid) }
            .sorted { $0.createdAt > $1.createdAt }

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

        removeSentDrafts(uid: snapshot.uid, submissions: snapshot.submissions)
        refreshDrafts()
        if backend.supportsSharing {
            let pendingCount = pendingReviewCount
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
        adHocRewards = []
        incidents = []
        members = []
        formerMembers = []
        allMembersByID = [:]
        lastKnownSnapshot = nil
        choreSetup = nil
        choreSetupHousehold = nil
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
