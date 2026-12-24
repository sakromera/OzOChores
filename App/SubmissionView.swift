import AVFoundation
import ImageIO
import PhotosUI
import SwiftUI
import UIKit

enum PhotoUploadState: Equatable {
    case pending
    case uploading
    case uploaded
    case failed(String)

    var isUploading: Bool {
        if case .uploading = self { return true }
        return false
    }

    var isUploaded: Bool {
        if case .uploaded = self { return true }
        return false
    }

    var failureMessage: String? {
        if case .failed(let msg) = self { return msg }
        return nil
    }
}

struct DraftPhotoItem: Identifiable {
    let id: String
    let side: PhotoSide
    let data: Data
    let image: UIImage
    let capturedAt: Date
    let sha256: String
    var uploadState: PhotoUploadState
}

struct SubmissionForm: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    @Environment(\.dismiss) private var dismiss
    let household: Household
    let chore: Chore
    @State private var beforeItems: [DraftPhotoItem] = []
    @State private var afterItems: [DraftPhotoItem] = []
    @State private var beforeLoading = false
    @State private var afterLoading = false
    @State private var submissionID = UUID().uuidString
    @State private var attemptedAmount: Int?
    @State private var operation = OperationStatus()
    @State private var screenID = UUID()

    private var sendingElsewhere: Bool {
        store.sendingChores[chore.id].map { $0 != screenID } ?? false
    }

    private var hasDraft: Bool {
        !beforeItems.isEmpty || !afterItems.isEmpty
    }

    private var allPhotos: [DraftPhotoItem] {
        beforeItems + afterItems
    }

    private var earliestBefore: Date? {
        beforeItems.map(\.capturedAt).min()
    }

    private var latestAfter: Date? {
        afterItems.map(\.capturedAt).max()
    }

    private var uploadingLabels: [String] {
        var result: [String] = []
        for (idx, item) in beforeItems.enumerated() where item.uploadState.isUploading {
            result.append("Before #\(idx + 1)")
        }
        for (idx, item) in afterItems.enumerated() where item.uploadState.isUploading {
            result.append("After #\(idx + 1)")
        }
        return result
    }

    private var failedLabels: [String] {
        var result: [String] = []
        for (idx, item) in beforeItems.enumerated() where item.uploadState.failureMessage != nil {
            result.append("Before #\(idx + 1)")
        }
        for (idx, item) in afterItems.enumerated() where item.uploadState.failureMessage != nil {
            result.append("After #\(idx + 1)")
        }
        return result
    }

    private var isUploadingAnyPhoto: Bool {
        !uploadingLabels.isEmpty
    }

    private var hasDuplicatePhotos: Bool {
        let hashes = allPhotos.map(\.sha256)
        return Set(hashes).count != hashes.count
    }

    var body: some View {
        let current = store.chores.first { $0.id == chore.id }
        let activeChore = current ?? chore
        let amount = attemptedAmount ?? current?.amountMinor
        let attempted = attemptedAmount != nil
        let locked = attempted || operation.busy || isUploadingAnyPhoto || sendingElsewhere
        let targetPhotoDay = latestAfter
        let todayLimitFull = store.isDailyLimitReached(for: activeChore, on: Date(), household: household)
        let dailyLimitReached = targetPhotoDay.map { store.isDailyLimitReached(for: activeChore, on: $0, household: household) } ?? false
        let openDays = store.openRecentDays(for: activeChore, endingAt: Date(), household: household)
        let maxPhotos = household.rules.maxPhotosPerSide
        let timestampError: String? = {
            guard !beforeItems.isEmpty, !afterItems.isEmpty else { return nil }
            do {
                _ = try DomainValidation.validateMultiPhotoTimestamps(
                    before: beforeItems.map(\.capturedAt),
                    after: afterItems.map(\.capturedAt),
                    household: household
                )
                return nil
            } catch {
                return error.localizedDescription
            }
        }()
        let blockerMessage: String? = {
            if sendingElsewhere { return "Still sending this chore…" }
            if beforeLoading || afterLoading { return "Preparing photos…" }
            if !uploadingLabels.isEmpty {
                return "Waiting for upload: \(uploadingLabels.joined(separator: ", "))…"
            }
            if !failedLabels.isEmpty {
                return "Upload failed for \(failedLabels.joined(separator: ", ")) — tap Retry on the failed photo or remove it."
            }
            // Already sent once: iCloud may have saved it, so it decides instead of rules that may have changed since.
            if attempted { return nil }
            if dailyLimitReached, let limit = activeChore.dailyLimit {
                let dayText = targetPhotoDay.map { household.dayLabel(for: $0) } ?? "this day"
                if activeChore.dailyLimitScope == .household {
                    return "Already completed for the whole family for \(dayText) (limit: \(limit)/day). Choose photos from another open day."
                }
                return "You already reached your daily limit for \(dayText) (\(limit)/day). Choose photos from another open day."
            }
            if beforeItems.isEmpty || afterItems.isEmpty {
                return maxPhotos == 1
                    ? "Add one Before photo and one After photo."
                    : "Add at least one Before photo and one After photo (up to \(maxPhotos) per side)."
            }
            if max(beforeItems.count, afterItems.count) > maxPhotos {
                return "Your family allows \(maxPhotos) photo\(maxPhotos == 1 ? "" : "s") per side. Remove the extra ones."
            }
            if hasDuplicatePhotos {
                return "Before and after photos must all be different."
            }
            if let timestampError { return timestampError }
            if let targetPhotoDay, store.isWeekLocked(containing: targetPhotoDay, household: household) {
                return "The reward week for \(household.dayLabel(for: targetPhotoDay)) is already paid or being paid. Choose photos from another day."
            }
            return nil
        }()
        let longGapWarning: String? = {
            guard let beforeAt = earliestBefore, let afterAt = latestAfter,
                  household.rules.isLongPhotoGap(before: beforeAt, after: afterAt) else { return nil }
            return "Your Before and After photos are \(household.durationLabel(from: beforeAt, to: afterAt)) apart. Check that you picked the right ones. You can still submit."
        }()
        let canSubmit = blockerMessage == nil && amount != nil && !operation.busy && !isUploadingAnyPhoto

        Form {
            Section("Chore") {
                if let amount {
                    LabeledContent("Assigned reward", value: household.money(amount))
                } else {
                    Text("This chore is no longer available.").foregroundStyle(.secondary)
                }
                if let details = current?.details ?? chore.details, !details.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Instructions").font(.caption).foregroundStyle(.secondary)
                        Text(details).font(.subheadline)
                    }
                }
                if let limit = activeChore.dailyLimit {
                    HStack(spacing: 6) {
                        Image(systemName: "repeat")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Text("Limit: \(limit) time\(limit == 1 ? "" : "s") per task day (\(activeChore.dailyLimitScope.title.lowercased()))")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if !openDays.isEmpty {
                        let labels = openDays.prefix(4).map { household.dayLabel(for: $0) }
                        let extra = openDays.count > 4 ? " +\(openDays.count - 4) more" : ""
                        Text("Open recent days: \(labels.joined(separator: ", "))\(extra)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if todayLimitFull && targetPhotoDay == nil {
                        Label(openDays.isEmpty
                            ? "Today’s limit is already filled."
                            : "Today’s limit is already filled, but you can still add photos taken on an earlier open day.", systemImage: "calendar.badge.clock")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                if let targetPhotoDay {
                    LabeledContent("Task day", value: household.dayLabel(for: targetPhotoDay))
                }
                if let beforeAt = earliestBefore {
                    LabeledContent("Before photo taken", value: household.completionTime(beforeAt))
                }
                if let afterAt = latestAfter {
                    LabeledContent("After photo taken", value: household.completionTime(afterAt))
                }
                if let beforeAt = earliestBefore, let afterAt = latestAfter, afterAt >= beforeAt {
                    LabeledContent("Duration", value: household.durationLabel(from: beforeAt, to: afterAt))
                }
            }

            Section {
                PhotoSideSection(
                    side: .before,
                    maxPhotos: maxPhotos,
                    fallbackTimeZone: household.zone ?? .current,
                    items: $beforeItems,
                    otherSideHashes: Set(afterItems.map(\.sha256)),
                    loading: $beforeLoading,
                    locked: locked,
                    onRetryUpload: { photoID in retrySinglePhoto(photoID: photoID, side: .before) },
                    onRemoveUploaded: { photoID in cleanupStagedPhotos([photoID], submissionId: submissionID) },
                    onChanged: persistDraft
                )
                PhotoSideSection(
                    side: .after,
                    maxPhotos: maxPhotos,
                    fallbackTimeZone: household.zone ?? .current,
                    items: $afterItems,
                    otherSideHashes: Set(beforeItems.map(\.sha256)),
                    loading: $afterLoading,
                    locked: locked,
                    onRetryUpload: { photoID in retrySinglePhoto(photoID: photoID, side: .after) },
                    onRemoveUploaded: { photoID in cleanupStagedPhotos([photoID], submissionId: submissionID) },
                    onChanged: persistDraft
                )
            } header: {
                Text(maxPhotos == 1 ? "Before & After Photos" : "Before & After Photos (up to \(maxPhotos) per side)")
            } footer: {
                Text(["Date and time are read automatically from each photo. Photos save locally as a draft and upload individually when you submit.",
                      household.rules.lateSubmissionLimitText].compactMap { $0 }.joined(separator: " "))
            }

            Section {
                if let blockerMessage {
                    Label(blockerMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                } else if let longGapWarning {
                    Label(longGapWarning, systemImage: "clock.badge.exclamationmark")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
                Button {
                    submitChore(amount: amount)
                } label: {
                    HStack {
                        Spacer()
                        if operation.busy || isUploadingAnyPhoto {
                            ProgressView().padding(.trailing, 6)
                        }
                        Text(attempted ? "Retry sending" : "Submit for approval")
                            .fontWeight(.semibold)
                        Spacer()
                    }
                    .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canSubmit)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))

                if let error = operation.error {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
                if attempted && !operation.busy && !isUploadingAnyPhoto && failedLabels.isEmpty {
                    Text("Still sending? Tap Retry — your chore won’t be counted twice.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .themedListBackground(themeManager.theme)
        .navigationTitle(chore.title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(operation.busy || isUploadingAnyPhoto)
        .toolbar {
            if hasDraft && !locked {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Discard draft", role: .destructive) {
                        discardDraft()
                    }
                }
            }
        }
        .onAppear {
            if !operation.busy && !isUploadingAnyPhoto && !beforeLoading && !afterLoading { syncDraft() }
        }
        .onChange(of: sendingElsewhere) { _, stillSending in
            if !stillSending { syncDraft() }
        }
    }

    private func submitChore(amount: Int?) {
        operation.run {
            guard store.beginSending(choreID: chore.id, from: screenID) else { return }
            defer { store.endSending(choreID: chore.id) }
            guard !beforeItems.isEmpty, !afterItems.isEmpty, let amount else {
                throw AppError.validation("Add at least one Before photo and one After photo with valid capture times.")
            }
            if attemptedAmount == nil {
                try DomainValidation.validateProofSets(
                    before: beforeItems.map(\.data),
                    after: afterItems.map(\.data),
                    maxPerSide: household.rules.maxPhotosPerSide
                )
                _ = try DomainValidation.validateMultiPhotoTimestamps(
                    before: beforeItems.map(\.capturedAt),
                    after: afterItems.map(\.capturedAt),
                    household: household
                )
            }
            // From here iCloud may save the chore even if this phone never hears back, or this screen is closed while
            // sending. The draft stays locked so a retry sends exactly the same photos.
            attemptedAmount = amount
            persistDraft()

            // Upload every not-yet-uploaded photo independently so one failure never blocks the others.
            let pendingToUpload = allPhotos.filter { !$0.uploadState.isUploaded }
            if !pendingToUpload.isEmpty {
                for item in pendingToUpload {
                    setUploadState(.uploading, for: item.id, side: item.side)
                }
                let subID = submissionID
                let storeRef = store
                await withTaskGroup(of: (String, PhotoSide, Result<Void, Error>).self) { group in
                    for item in pendingToUpload {
                        group.addTask {
                            do {
                                try await storeRef.uploadProofPhoto(
                                    submissionId: subID,
                                    photoId: item.id,
                                    side: item.side,
                                    capturedAt: item.capturedAt,
                                    data: item.data
                                )
                                return (item.id, item.side, .success(()))
                            } catch {
                                return (item.id, item.side, .failure(error))
                            }
                        }
                    }
                    for await (photoID, side, result) in group {
                        switch result {
                        case .success:
                            setUploadState(.uploaded, for: photoID, side: side)
                        case .failure(let error):
                            setUploadState(.failed(error.localizedDescription), for: photoID, side: side)
                        }
                        persistDraft()
                    }
                }
            }

            // Refuse finalizing the submission if any photo failed to upload.
            guard failedLabels.isEmpty && uploadingLabels.isEmpty else {
                // Nothing was submitted, so the photos can be changed again.
                attemptedAmount = nil
                persistDraft()
                throw AppError.message("Could not finish sending because \(failedLabels.joined(separator: ", ")) failed to upload. Tap Retry on the failed photo.")
            }

            let stagedBefore = beforeItems.map {
                StagedProofPhoto(id: $0.id, side: .before, capturedAt: $0.capturedAt, data: $0.data)
            }
            let stagedAfter = afterItems.map {
                StagedProofPhoto(id: $0.id, side: .after, capturedAt: $0.capturedAt, data: $0.data)
            }
            do {
                try await store.submitMulti(
                    submissionId: submissionID,
                    choreId: chore.id,
                    expectedMinor: amount,
                    before: stagedBefore,
                    after: stagedAfter
                )
            } catch AppError.alreadySubmitted {
                // Keep the same ID: a new one would send this chore a second time.
                attemptedAmount = nil
                persistDraft()
                await store.refresh()
                throw AppError.alreadySubmitted
            } catch let error as AppError where error.isValidation {
                let previousSubID = submissionID
                let previousUploadedIDs = allPhotos.filter { $0.uploadState.isUploaded }.map(\.id)
                attemptedAmount = nil
                submissionID = UUID().uuidString
                beforeItems = beforeItems.map { item in
                    DraftPhotoItem(
                        id: UUID().uuidString,
                        side: .before,
                        data: item.data,
                        image: item.image,
                        capturedAt: item.capturedAt,
                        sha256: item.sha256,
                        uploadState: .pending
                    )
                }
                afterItems = afterItems.map { item in
                    DraftPhotoItem(
                        id: UUID().uuidString,
                        side: .after,
                        data: item.data,
                        image: item.image,
                        capturedAt: item.capturedAt,
                        sha256: item.sha256,
                        uploadState: .pending
                    )
                }
                persistDraft()
                cleanupStagedPhotos(previousUploadedIDs, submissionId: previousSubID)
                throw error
            }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            dismiss()
        }
    }

    private func retrySinglePhoto(photoID: String, side: PhotoSide) {
        guard let item = (side == .before ? beforeItems : afterItems).first(where: { $0.id == photoID }) else { return }
        guard !item.uploadState.isUploading, store.beginSending(choreID: chore.id, from: screenID) else { return }
        setUploadState(.uploading, for: photoID, side: side)
        operation.error = nil
        let subID = submissionID
        Task {
            defer { store.endSending(choreID: chore.id) }
            do {
                try await store.uploadProofPhoto(
                    submissionId: subID,
                    photoId: item.id,
                    side: side,
                    capturedAt: item.capturedAt,
                    data: item.data
                )
                setUploadState(.uploaded, for: photoID, side: side)
            } catch {
                setUploadState(.failed(error.localizedDescription), for: photoID, side: side)
            }
            persistDraft()
        }
    }

    private func setUploadState(_ state: PhotoUploadState, for photoID: String, side: PhotoSide) {
        switch side {
        case .before:
            if let idx = beforeItems.firstIndex(where: { $0.id == photoID }) {
                beforeItems[idx].uploadState = state
            }
        case .after:
            if let idx = afterItems.firstIndex(where: { $0.id == photoID }) {
                afterItems[idx].uploadState = state
            }
        }
    }

    /// The same chore can be open on two screens. Shows what the other one saved, or closes if it sent the chore.
    private func syncDraft() {
        let wasSent = store.submissions.contains { $0.id == submissionID }
        if wasSent {
            beforeItems = []
            afterItems = []
            attemptedAmount = nil
            submissionID = UUID().uuidString
        }
        restoreDraft()
        if wasSent && !hasDraft { dismiss() }
    }

    private func restoreDraft() {
        guard let uid = store.uid,
              let saved = SubmissionDraftStore.shared.loadMulti(uid: uid, choreId: chore.id) else { return }
        submissionID = saved.draft.submissionId
        attemptedAmount = saved.draft.attemptedAmount
        beforeItems = saved.before.compactMap { meta, data in
            guard let img = UIImage(data: data) else { return nil }
            return DraftPhotoItem(
                id: meta.id,
                side: .before,
                data: data,
                image: img,
                capturedAt: meta.capturedAt,
                sha256: DomainValidation.sha256Hex(data),
                uploadState: meta.uploaded ? .uploaded : .pending
            )
        }
        afterItems = saved.after.compactMap { meta, data in
            guard let img = UIImage(data: data) else { return nil }
            return DraftPhotoItem(
                id: meta.id,
                side: .after,
                data: data,
                image: img,
                capturedAt: meta.capturedAt,
                sha256: DomainValidation.sha256Hex(data),
                uploadState: meta.uploaded ? .uploaded : .pending
            )
        }
    }

    private func persistDraft() {
        guard let uid = store.uid, !sendingElsewhere else { return }
        if !hasDraft {
            SubmissionDraftStore.shared.remove(uid: uid, choreId: chore.id)
            store.refreshDrafts()
            return
        }
        let beforeSaved = beforeItems.map {
            (SavedDraftPhoto(id: $0.id, capturedAt: $0.capturedAt, uploaded: $0.uploadState.isUploaded), $0.data)
        }
        let afterSaved = afterItems.map {
            (SavedDraftPhoto(id: $0.id, capturedAt: $0.capturedAt, uploaded: $0.uploadState.isUploaded), $0.data)
        }
        let draft = SavedSubmissionDraft(
            choreId: chore.id,
            submissionId: submissionID,
            completedAt: latestAfter ?? earliestBefore ?? Date(),
            attemptedAmount: attemptedAmount,
            hasBefore: !beforeItems.isEmpty,
            hasAfter: !afterItems.isEmpty,
            beforeCapturedAt: earliestBefore,
            afterCapturedAt: latestAfter,
            beforePhotos: beforeSaved.map(\.0),
            afterPhotos: afterSaved.map(\.0)
        )
        SubmissionDraftStore.shared.saveMulti(uid: uid, draft: draft, before: beforeSaved, after: afterSaved)
        store.refreshDrafts()
    }

    private func cleanupStagedPhotos(_ photoIDs: [String], submissionId: String) {
        guard !photoIDs.isEmpty else { return }
        let storeRef = store
        Task {
            await storeRef.deleteStagedProofPhotos(photoIds: photoIDs, submissionId: submissionId)
        }
    }

    private func discardDraft() {
        let oldSubID = submissionID
        let oldUploadedIDs = allPhotos.filter { $0.uploadState.isUploaded }.map(\.id)
        beforeItems = []
        afterItems = []
        attemptedAmount = nil
        submissionID = UUID().uuidString
        operation.error = nil
        if let uid = store.uid {
            SubmissionDraftStore.shared.remove(uid: uid, choreId: chore.id)
            store.refreshDrafts()
        }
        cleanupStagedPhotos(oldUploadedIDs, submissionId: oldSubID)
    }
}

struct AdminCompletedChoresView: View {
    private enum StatusFilter: String, CaseIterable, Identifiable {
        case all = "All"
        case approved = "Approved"
        case pending = "Pending"
        case rejected = "Rejected"
        case adHoc = "Bonuses"
        case deductions = "Deductions"
        var id: String { rawValue }
    }

    private enum ActivityItem: Identifiable {
        case submission(Submission)
        case adHocReward(AdHocReward)
        case adHocReversal(AdHocReward)
        case deduction(RewardDeduction)

        var id: String {
            switch self {
            case .submission(let s): "sub-\(s.id)"
            case .adHocReward(let r): "adhoc-\(r.id)"
            case .adHocReversal(let r): "adhoc-rev-\(r.id)"
            case .deduction(let d): "ded-\(d.id)"
            }
        }

        var week: String {
            switch self {
            case .submission(let s): s.week
            case .adHocReward(let r): r.week
            case .adHocReversal(let r): r.week
            case .deduction(let d): d.week
            }
        }

        var date: Date {
            switch self {
            case .submission(let s): s.completedAt
            case .adHocReward(let r): r.occurredAt
            case .adHocReversal(let r): r.reversedAt ?? r.occurredAt
            case .deduction(let d): d.occurredAt
            }
        }
    }

    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    let household: Household
    @State private var selectedMemberID: String = ""
    @State private var statusFilter: StatusFilter = .all
    @State private var confirmingDeleteDeduction: RewardDeduction?
    @State private var confirmingReverseAdHoc: AdHocReward?
    @State private var reversalReason = ""
    @State private var operation = OperationStatus()

    private var filterMembers: [Member] {
        var result: [Member] = store.members.filter { !$0.isAdmin }
        var seen = Set(result.map(\.id))
        let historyUIDs = Set(store.submissions.map(\.uid) + store.deductions.map(\.uid) + store.adHocRewards.map(\.uid))
        for uid in historyUIDs where !seen.contains(uid) && uid != household.adminUid {
            seen.insert(uid)
            result.append(Member(id: uid, displayName: store.name(for: uid), role: "member", active: false))
        }
        return result.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    var body: some View {
        let filteredSubmissions: [Submission] = {
            guard statusFilter != .deductions && statusFilter != .adHoc else { return [] }
            return store.submissions.filter { submission in
                let matchesMember = selectedMemberID.isEmpty || submission.uid == selectedMemberID
                let matchesStatus: Bool
                switch statusFilter {
                case .all: matchesStatus = true
                case .approved: matchesStatus = submission.status == .approved
                case .pending: matchesStatus = submission.status == .pending
                case .rejected: matchesStatus = submission.status == .rejected
                case .adHoc, .deductions: matchesStatus = false
                }
                return matchesMember && matchesStatus
            }
        }()
        let filteredAdHoc: [AdHocReward] = {
            switch statusFilter {
            case .all:
                return store.adHocRewards.filter { selectedMemberID.isEmpty || $0.uid == selectedMemberID }
            case .adHoc:
                return store.adHocRewards.filter { (selectedMemberID.isEmpty || $0.uid == selectedMemberID) && $0.amountMinor > 0 }
            case .deductions:
                return store.adHocRewards.filter { (selectedMemberID.isEmpty || $0.uid == selectedMemberID) && $0.amountMinor < 0 }
            case .approved, .pending, .rejected:
                return []
            }
        }()
        let filteredDeductions: [RewardDeduction] = {
            guard statusFilter == .all || statusFilter == .deductions else { return [] }
            return store.deductions.filter { deduction in
                (selectedMemberID.isEmpty || deduction.uid == selectedMemberID)
                    && (statusFilter == .all || !deduction.isPayment)
            }
        }()

        let adHocItems: [ActivityItem] = filteredAdHoc.flatMap { reward -> [ActivityItem] in
            var rows: [ActivityItem] = [.adHocReward(reward)]
            if reward.isReversed {
                rows.append(.adHocReversal(reward))
            }
            return rows
        }

        let items: [ActivityItem] = (
            filteredSubmissions.map(ActivityItem.submission)
            + adHocItems
            + filteredDeductions.map(ActivityItem.deduction)
        ).sorted { $0.date > $1.date }

        let groupedByWeek = Dictionary(grouping: items, by: \.week)
        let sortedWeeks = groupedByWeek.keys.sorted(by: >)
        let approvedMinor = filteredSubmissions.filter { $0.status == .approved }.reduce(0) { $0 + $1.amountMinor }
        let activeBonuses = filteredAdHoc.filter { !$0.isReversed && $0.amountMinor > 0 }
        let activeNegativeAdjustments = filteredAdHoc.filter { !$0.isReversed && $0.amountMinor < 0 }
        let bonusMinor = activeBonuses.reduce(0) { $0 + $1.amountMinor }
        let penalties = filteredDeductions.filter { !$0.isPayment }
        let earlyPayments = filteredDeductions.filter(\.isPayment)
        let totalDeductedMinor = penalties.reduce(0) { $0 + $1.amountMinor }
            + activeNegativeAdjustments.reduce(0) { $0 + (-$1.amountMinor) }
        let totalDeductionCount = penalties.count + activeNegativeAdjustments.count
        let approvedCount = filteredSubmissions.filter { $0.status == .approved }.count
        let pendingCount = filteredSubmissions.filter { $0.status == .pending }.count

        Group {
            if store.submissions.isEmpty && store.deductions.isEmpty && store.adHocRewards.isEmpty {
                ContentUnavailableView(
                    "No completed chores yet",
                    systemImage: "checkmark.seal",
                    description: Text("Chores completed by family members, ad-hoc rewards, and deductions will appear here.")
                )
            } else {
                List {
                    Section {
                        Picker("Member", selection: $selectedMemberID) {
                            Text("All members").tag("")
                            ForEach(filterMembers) { person in
                                Text(person.displayName).tag(person.id)
                            }
                        }
                        Picker("Filter", selection: $statusFilter) {
                            ForEach(StatusFilter.allCases) { option in
                                Text(option.rawValue).tag(option)
                            }
                        }
                        .pickerStyle(.menu)
                    }

                    if items.isEmpty {
                        Section {
                            ContentUnavailableView(
                                "No matching activity",
                                systemImage: "line.3.horizontal.decrease.circle",
                                description: Text("Try changing the member or status filter.")
                            )
                            .listRowBackground(Color.clear)
                        }
                    } else {
                        Section("Summary") {
                            if statusFilter != .deductions && statusFilter != .adHoc {
                                LabeledContent("Submissions", value: "\(filteredSubmissions.count)")
                                LabeledContent("Approved · Pending", value: "\(approvedCount) · \(pendingCount)")
                                LabeledContent("Approved rewards", value: household.money(approvedMinor))
                            }
                            if bonusMinor > 0 {
                                LabeledContent("Bonuses (\(activeBonuses.count))", value: household.signedMoney(bonusMinor))
                                    .foregroundStyle(.green)
                            }
                            if totalDeductionCount > 0 {
                                LabeledContent("Deductions (\(totalDeductionCount))", value: "-\(household.money(totalDeductedMinor))")
                                    .foregroundStyle(.red)
                            }
                            if statusFilter == .all && (!filteredDeductions.isEmpty || !filteredAdHoc.isEmpty) {
                                let ledgerWeeks = RewardLedger.weeks(
                                    submissions: filteredSubmissions,
                                    payouts: [],
                                    deductions: filteredDeductions,
                                    adHocRewards: filteredAdHoc,
                                    household: household
                                )
                                let netSum = ledgerWeeks.reduce(0) { $0 + $1.earnedMinor - $1.carriedMinor }
                                LabeledContent("Net rewards", value: household.money(netSum))
                                    .bold()
                            }
                            if !earlyPayments.isEmpty {
                                LabeledContent(
                                    "Paid mid-week (\(earlyPayments.count))",
                                    value: household.money(earlyPayments.reduce(0) { $0 + $1.amountMinor })
                                )
                                .foregroundStyle(.blue)
                            }
                        }

                        ForEach(sortedWeeks, id: \.self) { week in
                            Section(household.weekRangeLabel(for: week)) {
                                ForEach(groupedByWeek[week] ?? []) { item in
                                    switch item {
                                    case .submission(let submission):
                                        NavigationLink {
                                            SubmissionDetails(household: household, submissionID: submission.id, reviewing: true)
                                        } label: {
                                            SubmissionRow(
                                                household: household,
                                                submission: submission,
                                                memberName: store.name(for: submission.uid),
                                                shortTaskFlagText: store.shortTaskFlagText(for: submission)
                                            )
                                        }
                                    case .adHocReward(let reward):
                                        let weekLocked = store.weeks.first(where: {
                                            $0.uid == reward.uid && $0.week == reward.week
                                        })?.payoutId != nil
                                        AdHocRewardActivityRow(
                                            household: household,
                                            reward: reward,
                                            memberName: store.name(for: reward.uid),
                                            givenByName: reward.createdByUid.isEmpty ? nil : store.name(for: reward.createdByUid)
                                        )
                                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                            if !weekLocked && !reward.isReversed {
                                                Button("Reverse", role: .destructive) {
                                                    reversalReason = ""
                                                    confirmingReverseAdHoc = reward
                                                }
                                            }
                                        }
                                    case .adHocReversal(let reward):
                                        AdHocRewardReversalRow(
                                            household: household,
                                            reward: reward,
                                            memberName: store.name(for: reward.uid),
                                            reversedByName: reward.reversedByUid.map { store.name(for: $0) }
                                        )
                                    case .deduction(let deduction):
                                        let weekLocked = store.weeks.first(where: {
                                            $0.uid == deduction.uid && $0.week == deduction.week
                                        })?.payoutId != nil
                                        DeductionActivityRow(
                                            household: household,
                                            deduction: deduction,
                                            memberName: store.name(for: deduction.uid)
                                        )
                                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                            if !weekLocked {
                                                Button(deduction.isPayment ? "Undo" : "Remove", role: .destructive) {
                                                    confirmingDeleteDeduction = deduction
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                .themedListBackground(themeManager.theme)
                .refreshable { await store.refresh() }
            }
        }
        .navigationTitle("Family Activity")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(
            confirmingDeleteDeduction?.removalTitle ?? "",
            isPresented: Binding(get: { confirmingDeleteDeduction != nil }, set: { if !$0 { confirmingDeleteDeduction = nil } }),
            titleVisibility: .visible,
            presenting: confirmingDeleteDeduction
        ) { deduction in
            Button(deduction.removalButton, role: .destructive) {
                operation.run {
                    try await store.removeDeduction(deductionId: deduction.id)
                }
            }
        } message: { deduction in
            Text(deduction.removalMessage(memberName: store.name(for: deduction.uid), household: household))
        }
        .alert(
            "Reverse ad-hoc reward?",
            isPresented: Binding(get: { confirmingReverseAdHoc != nil }, set: { if !$0 { confirmingReverseAdHoc = nil } }),
            presenting: confirmingReverseAdHoc
        ) { reward in
            TextField("Optional reason (e.g. Entered by mistake)", text: $reversalReason)
            Button("Reverse reward", role: .destructive) {
                operation.run {
                    try await store.reverseAdHocReward(rewardId: reward.id, reason: reversalReason)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { reward in
            Text(reward.reversalMessage(memberName: store.name(for: reward.uid), household: household))
        }
        .alert(
            "Action failed",
            isPresented: Binding(get: { operation.error != nil }, set: { if !$0 { operation.error = nil } })
        ) {
            Button("OK", role: .cancel) { operation.error = nil }
        } message: {
            Text(operation.error ?? "")
        }
    }
}

struct AdHocRewardActivityRow: View {
    let household: Household
    let reward: AdHocReward
    let memberName: String?
    let givenByName: String?

    var body: some View {
        if let incidentID = reward.incidentId {
            NavigationLink { IncidentDetails(household: household, incidentID: incidentID) } label: { row }
        } else {
            row
        }
    }

    @ViewBuilder
    private var row: some View {
        let isPositive = reward.amountMinor >= 0
        let accent: Color = reward.isReversed ? .secondary : (isPositive ? .green : .red)
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: isPositive ? "gift.fill" : "minus.circle.fill")
                        .foregroundStyle(accent)
                    Text(reward.reason)
                        .font(.body.weight(.medium))
                        .strikethrough(reward.isReversed)
                        .foregroundStyle(reward.isReversed ? .secondary : .primary)
                }
                Spacer()
                Text(household.signedMoney(reward.amountMinor))
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .strikethrough(reward.isReversed)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(accent)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    if let memberName {
                        Text(memberName).font(.caption.weight(.medium))
                        Text("·").foregroundStyle(.secondary)
                    }
                    if let givenByName {
                        Text("From \(givenByName)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("·").foregroundStyle(.secondary)
                    }
                    Text(household.relativeCompletionTime(reward.occurredAt))
                        .foregroundStyle(.secondary)
                        .font(.caption)
                    Spacer()
                    rewardBadge(isPositive: isPositive, accent: accent)
                }
                VStack(alignment: .leading, spacing: 4) {
                    if let memberName {
                        Text(memberName).font(.caption.weight(.medium))
                    }
                    if let givenByName {
                        Text("From \(givenByName)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text(household.relativeCompletionTime(reward.occurredAt))
                        .foregroundStyle(.secondary)
                        .font(.caption)
                    rewardBadge(isPositive: isPositive, accent: accent)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func rewardBadge(isPositive: Bool, accent: Color) -> some View {
        let label = reward.isReversed ? "Reversed" : reward.isTransfer ? "Transfer" : (isPositive ? "Bonus" : "Deduction")
        return Text(label)
            .font(.caption2.weight(.semibold))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(accent.opacity(0.15), in: Capsule())
            .foregroundStyle(accent)
    }
}

struct AdHocRewardReversalRow: View {
    let household: Household
    let reward: AdHocReward
    let memberName: String?
    let reversedByName: String?

    var body: some View {
        let inverseMinor = -reward.amountMinor
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.uturn.backward.circle.fill")
                        .foregroundStyle(.secondary)
                    Text("Reversed: \(reward.reason)")
                        .font(.body.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(household.signedMoney(inverseMinor))
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(.secondary)
            }
            if let note = reward.reversalReason, !note.isEmpty {
                Text("Note: \(note)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    if let memberName {
                        Text(memberName).font(.caption.weight(.medium))
                        Text("·").foregroundStyle(.secondary)
                    }
                    if let reversedByName {
                        Text("By \(reversedByName)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("·").foregroundStyle(.secondary)
                    }
                    Text(household.relativeCompletionTime(reward.reversedAt ?? reward.occurredAt))
                        .foregroundStyle(.secondary)
                        .font(.caption)
                    Spacer()
                    reversalBadge
                }
                VStack(alignment: .leading, spacing: 4) {
                    if let memberName {
                        Text(memberName).font(.caption.weight(.medium))
                    }
                    if let reversedByName {
                        Text("By \(reversedByName)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text(household.relativeCompletionTime(reward.reversedAt ?? reward.occurredAt))
                        .foregroundStyle(.secondary)
                        .font(.caption)
                    reversalBadge
                }
            }
        }
        .padding(.vertical, 2)
    }

    private var reversalBadge: some View {
        Text("Reversal")
            .font(.caption2.weight(.semibold))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color.secondary.opacity(0.15), in: Capsule())
            .foregroundStyle(.secondary)
    }
}

struct DeductionActivityRow: View {
    let household: Household
    let deduction: RewardDeduction
    let memberName: String

    private var tint: Color { deduction.isPayment ? .blue : .red }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: deduction.isPayment ? "banknote.fill" : "minus.circle.fill")
                        .foregroundStyle(tint)
                    Text(deduction.reason)
                        .font(.body.weight(.medium))
                }
                Spacer()
                Text("\(deduction.isPayment ? "" : "-")\(household.money(deduction.amountMinor))")
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(tint)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    Text(memberName).font(.caption.weight(.medium))
                    Text("·").foregroundStyle(.secondary)
                    Text(household.relativeCompletionTime(deduction.occurredAt))
                        .foregroundStyle(.secondary)
                        .font(.caption)
                    Spacer()
                    deductionBadge
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(memberName).font(.caption.weight(.medium))
                    Text(household.relativeCompletionTime(deduction.occurredAt))
                        .foregroundStyle(.secondary)
                        .font(.caption)
                    deductionBadge
                }
            }
        }
        .padding(.vertical, 2)
    }

    private var deductionBadge: some View {
        Text(deduction.isPayment ? "Payment" : "Deduction")
            .font(.caption2.weight(.semibold))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(tint.opacity(0.15), in: Capsule())
            .foregroundStyle(tint)
    }
}

struct SubmissionRow: View {
    let household: Household
    let submission: Submission
    let memberName: String?
    var shortTaskFlagText: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(submission.title)
                    .font(.body.weight(.medium))
                Spacer()
                VStack(alignment: .trailing, spacing: 1) {
                    Text(household.money(submission.amountMinor))
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                    if submission.status == .approved && submission.wasRewardOverridden {
                        Text("Usual \(household.money(submission.usualAmountMinor))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
            }
            let isBackdated: Bool = {
                guard let sentAt = submission.submittedAt else { return false }
                return household.dayKey(for: sentAt) != household.dayKey(for: submission.completedAt)
            }()
            let dateCaption: String = {
                if isBackdated, let sentAt = submission.submittedAt {
                    return "For \(household.dayLabel(for: submission.completedAt)) · Sent \(household.dayLabel(for: sentAt))"
                }
                return household.relativeCompletionTime(submission.completedAt)
            }()
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    if let memberName {
                        Text(memberName).font(.caption.weight(.medium))
                        Text("·").foregroundStyle(.secondary)
                    }
                    Text(dateCaption)
                        .foregroundStyle(.secondary)
                        .font(.caption)
                    Spacer()
                    if let shortTaskFlagText {
                        shortDurationPill(shortTaskFlagText)
                    }
                    StatusBadge(status: submission.status)
                }
                VStack(alignment: .leading, spacing: 4) {
                    if let memberName {
                        Text(memberName).font(.caption.weight(.medium))
                    }
                    Text(dateCaption)
                        .foregroundStyle(.secondary)
                        .font(.caption)
                    HStack(spacing: 6) {
                        if let shortTaskFlagText {
                            shortDurationPill(shortTaskFlagText)
                        }
                        StatusBadge(status: submission.status)
                    }
                }
            }
            if let comment = submission.displayComment {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Image(systemName: "text.bubble")
                        .font(.caption2)
                        .foregroundStyle(submission.status == .rejected ? .red : .secondary)
                    Text(comment)
                        .font(.caption)
                        .foregroundStyle(submission.status == .rejected ? .red : .secondary)
                        .lineLimit(2)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private func shortDurationPill(_ text: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: "timer")
            Text(text)
        }
        .font(.caption2.weight(.semibold))
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Color.orange.opacity(0.16), in: Capsule())
        .foregroundStyle(.orange)
    }
}

private struct StatusBadge: View {
    let status: SubmissionStatus

    var body: some View {
        let color: Color = switch status {
        case .approved: .green
        case .pending: .orange
        case .rejected: .red
        }
        Text(status.title)
            .font(.caption2.weight(.semibold))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }
}

struct SubmissionList: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    let household: Household
    let reviewing: Bool
    @State private var quickOperation = OperationStatus()

    var body: some View {
        let rows = reviewing
            ? store.submissions.filter { $0.status == .pending }
            : store.submissions.filter { $0.uid == store.uid }
        List {
            ForEach(rows) { submission in
                NavigationLink {
                    SubmissionDetails(household: household, submissionID: submission.id, reviewing: reviewing)
                } label: {
                    SubmissionRow(
                        household: household,
                        submission: submission,
                        memberName: reviewing ? store.name(for: submission.uid) : nil,
                        shortTaskFlagText: reviewing ? store.shortTaskFlagText(for: submission) : nil
                    )
                }
            }
        }
        .themedListBackground(themeManager.theme)
        .refreshable { await store.refresh() }
        .overlay {
            if rows.isEmpty {
                ContentUnavailableView(
                    reviewing ? "Nothing to review" : "No activity yet",
                    systemImage: reviewing ? "checkmark.circle" : "clock",
                    description: Text(
                        reviewing
                            ? "All submitted chores have been reviewed. New member submissions will appear here."
                            : "Choose a chore in the Chores tab to submit before and after photos."
                    )
                )
            }
        }
        .navigationTitle(reviewing ? "Review" : "Activity")
    }
}

struct SubmissionDetails: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    @Environment(\.dismiss) private var dismiss
    let household: Household
    let submissionID: String
    let reviewing: Bool
    @State private var operation = OperationStatus()
    @State private var photoSets: (before: [UIImage], after: [UIImage])?
    @State private var photoError: String?
    @State private var photoRequest = UUID()
    @State private var fullscreenPage: Int?
    @State private var correction: Date?
    @State private var confirmingRevision: Int?
    @State private var confirmingWithdrawRevision: Int?
    @State private var showRejectAlert = false
    @State private var reviewComment = ""
    @State private var rejectComment = ""
    @State private var reversalComment = ""
    @State private var rewardOverrideText = ""
    @State private var didSeedOverride = false
    @State private var pendingLargeOverrideMinor: Int?
    @State private var showingAdjustRewardSheet = false
    @State private var missingLoadState: MissingLoadState = .loading
    @State private var missingRetryToken = UUID()

    private enum MissingLoadState: Equatable {
        case loading
        case failed(String)
        case notFound
    }

    private var liveIsAdmin: Bool {
        guard let uid = store.uid else { return false }
        return store.isOwner || (store.memberRecord(for: uid)?.isAdmin ?? false)
    }

    var body: some View {
        let effectiveReviewing = reviewing && liveIsAdmin
        if let entry = store.submissions.first(where: { $0.id == submissionID }) {
            if !liveIsAdmin && entry.uid != store.uid {
                ContentUnavailableView(
                    "Submission unavailable",
                    systemImage: "lock",
                    description: Text("You don’t have access to view this submission.")
                )
                .themedListBackground(themeManager.theme)
                .navigationTitle("Submission")
                .navigationBarTitleDisplayMode(.inline)
            } else {
                submissionForm(entry: entry, effectiveReviewing: effectiveReviewing)
            }
        } else {
            Group {
                switch missingLoadState {
                case .loading:
                    ProgressView("Loading submission…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .failed(let message):
                    ContentUnavailableView {
                        Label("Could not load submission", systemImage: "exclamationmark.icloud")
                    } description: {
                        Text(message)
                    } actions: {
                        Button("Try again") {
                            missingLoadState = .loading
                            missingRetryToken = UUID()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                case .notFound:
                    ContentUnavailableView("Submission unavailable", systemImage: "doc")
                }
            }
            .themedListBackground(themeManager.theme)
            .navigationTitle("Submission")
            .navigationBarTitleDisplayMode(.inline)
            .task(id: "\(submissionID)-\(missingRetryToken.uuidString)") {
                missingLoadState = .loading
                await store.refresh()
                guard !Task.isCancelled else { return }
                if let syncError = store.syncError {
                    missingLoadState = .failed(syncError)
                } else {
                    missingLoadState = .notFound
                }
            }
        }
    }

    @ViewBuilder
    private func submissionForm(entry: Submission, effectiveReviewing: Bool) -> some View {
        let ledger = store.weeks.first { $0.uid == entry.uid && $0.week == entry.week }
        let locked = ledger?.payoutId != nil
        let entryDay = household.dayKey(for: entry.completedAt)
        let duplicateSameDay = effectiveReviewing && store.submissions.contains {
            $0.id != entry.id && $0.uid == entry.uid && $0.choreId == entry.choreId
                && $0.status != .rejected && household.dayKey(for: $0.completedAt) == entryDay
        }
        let commentRequired = household.rules.requireRejectionComment
        let shortThresholdMinutes = store.shortTaskThresholdMinutes(for: entry.choreId)
        let showShortTaskWarning = effectiveReviewing && entry.isShortDuration(thresholdMinutes: shortThresholdMinutes)

        Form {
                if showShortTaskWarning, let durationText = entry.formattedDuration {
                    Section {
                        Label {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Quick completion · \(durationText)")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.orange)
                                Text(entry.status == .pending
                                    ? "Completed in under \(shortThresholdMinutes) min. Review the photos closely — you can adjust the reward below before approving."
                                    : "Completed in under \(shortThresholdMinutes) min (flagged at review).")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "timer")
                                .foregroundStyle(.orange)
                        }
                    }
                }

                if duplicateSameDay {
                    Section {
                        Label(
                            "Possible duplicate: \(store.name(for: entry.uid)) submitted \(entry.title) more than once on this day.",
                            systemImage: "exclamationmark.triangle.fill"
                        )
                        .font(.footnote)
                        .foregroundStyle(.orange)
                    }
                }

                Section("Proof photos") {
                    if entry.photosPurged {
                        Label("Proof photos were cleared after payout to save iCloud storage.", systemImage: "photo.badge.checkmark")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else if let photoSets {
                        if photoSets.before.count == 1 && photoSets.after.count == 1 {
                            HStack(spacing: 12) {
                                ProofThumbnailTile(label: "Before", image: photoSets.before[0]) {
                                    fullscreenPage = 0
                                }
                                ProofThumbnailTile(label: "After", image: photoSets.after[0]) {
                                    fullscreenPage = 1
                                }
                            }
                            .listRowInsets(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
                            .listRowBackground(Color.clear)
                        } else {
                            VStack(alignment: .leading, spacing: 14) {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text("Before (\(photoSets.before.count))")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                    LazyVGrid(
                                        columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                                        spacing: 10
                                    ) {
                                        ForEach(Array(photoSets.before.enumerated()), id: \.offset) { idx, image in
                                            ProofThumbnailTile(
                                                label: photoSets.before.count > 1 ? "Before \(idx + 1)" : "Before",
                                                image: image
                                            ) {
                                                fullscreenPage = idx
                                            }
                                        }
                                    }
                                }
                                VStack(alignment: .leading, spacing: 8) {
                                    Text("After (\(photoSets.after.count))")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                    LazyVGrid(
                                        columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                                        spacing: 10
                                    ) {
                                        ForEach(Array(photoSets.after.enumerated()), id: \.offset) { idx, image in
                                            ProofThumbnailTile(
                                                label: photoSets.after.count > 1 ? "After \(idx + 1)" : "After",
                                                image: image
                                            ) {
                                                fullscreenPage = photoSets.before.count + idx
                                            }
                                        }
                                    }
                                }
                            }
                            .listRowInsets(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
                            .listRowBackground(Color.clear)
                        }
                        Text("Tap any photo to zoom and compare full screen.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if let photoError {
                        Text(photoError).foregroundStyle(.red)
                        Button("Retry photos") { photoRequest = UUID() }
                    } else {
                        HStack {
                            Spacer()
                            ProgressView("Loading photos…")
                            Spacer()
                        }
                        .padding(.vertical, 24)
                    }
                }

                Section("Completion") {
                    if effectiveReviewing { LabeledContent("Member", value: store.name(for: entry.uid)) }
                    LabeledContent("Status") { StatusBadge(status: entry.status) }
                    if entry.status == .pending {
                        LabeledContent("Expected reward", value: household.money(entry.amountMinor))
                        Text("Final reward amount is confirmed when the admin approves this submission.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if entry.status == .approved {
                        LabeledContent("Granted reward", value: household.money(entry.amountMinor))
                            .bold()
                        if entry.wasRewardOverridden {
                            let delta = entry.amountMinor - entry.usualAmountMinor
                            LabeledContent("Usual chore reward") {
                                Text("\(household.money(entry.usualAmountMinor)) (\(household.signedMoney(delta)))")
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        }
                    } else {
                        LabeledContent("Usual reward", value: household.money(entry.usualAmountMinor))
                    }
                    LabeledContent("Task day", value: household.dayLabel(for: entry.completedAt))
                    LabeledContent("Completed", value: household.completionTime(entry.completedAt))
                    if let sentAt = entry.submittedAt,
                       household.dayKey(for: sentAt) != household.dayKey(for: entry.completedAt) {
                        LabeledContent("Submitted", value: household.completionTime(sentAt))
                    }
                    if let beforeAt = entry.beforeCapturedAt, let afterAt = entry.afterCapturedAt {
                        LabeledContent("Before photo", value: household.completionTime(beforeAt))
                        LabeledContent("After photo", value: household.completionTime(afterAt))
                        if afterAt >= beforeAt {
                            LabeledContent("Duration", value: household.durationLabel(from: beforeAt, to: afterAt))
                        }
                    }
                    LabeledContent("Reward week", value: household.weekRangeLabel(for: entry.week))
                    if locked {
                        Label(ledger?.paidAt != nil ? "This reward week is paid" : "Payment is being prepared", systemImage: "lock")
                    }
                }

                if let comment = entry.displayComment {
                    Section("Admin comment") {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 6) {
                                Image(systemName: "text.bubble.fill")
                                    .foregroundStyle(entry.status == .rejected ? .orange : Color.accentColor)
                                if let reviewerUID = entry.reviewedByUid {
                                    Text(store.name(for: reviewerUID))
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Text(comment)
                                .font(.body)
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.vertical, 2)
                    }
                }

                if entry.reviewHistory.count > 1 {
                    Section("Review history") {
                        ForEach(entry.reviewHistory.reversed()) { record in
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    StatusBadge(status: record.status)
                                    if let uid = record.reviewedByUid {
                                        Text(store.name(for: uid))
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if let granted = record.grantedAmountMinor, record.status == .approved {
                                        Text(household.money(granted))
                                            .font(.caption.weight(.semibold))
                                            .monospacedDigit()
                                    }
                                    Text(household.relativeCompletionTime(record.reviewedAt))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                if let comment = record.comment, !comment.isEmpty {
                                    Text(comment)
                                        .font(.subheadline)
                                        .foregroundStyle(.primary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }

                if effectiveReviewing && !locked && entry.status == .pending {
                    let parsedOverride = try? household.nonNegativeMinorUnits(rewardOverrideText)
                    let usualMinor = entry.usualAmountMinor
                    Section {
                        LabeledContent("Usual reward", value: household.money(usualMinor))
                            .foregroundStyle(.secondary)
                        HStack {
                            Text(household.currency)
                                .foregroundStyle(.secondary)
                                .font(.subheadline.weight(.medium))
                            TextField("Reward to grant (\(household.currency))", text: $rewardOverrideText)
                                .keyboardType(.decimalPad)
                        }
                        if let parsedOverride {
                            let delta = parsedOverride - usualMinor
                            if delta != 0 {
                                HStack {
                                    Text(delta > 0 ? "Above usual" : "Below usual")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(delta > 0 ? .green : .orange)
                                    Spacer()
                                    Text(household.signedMoney(delta))
                                        .font(.caption.weight(.semibold))
                                        .monospacedDigit()
                                        .foregroundStyle(delta > 0 ? .green : .orange)
                                }
                            }
                            if household.rules.isLargeReward(parsedOverride, usualMinor: usualMinor) {
                                Label(
                                    "More than \(household.rules.largeRewardMultiplier)× the usual reward — you’ll be asked to confirm before approving.",
                                    systemImage: "exclamationmark.triangle.fill"
                                )
                                .font(.caption)
                                .foregroundStyle(.orange)
                            }
                        } else if !rewardOverrideText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text("Enter 0 or a valid positive number without negative signs.")
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                    } header: {
                        Text("Reward for this submission")
                    } footer: {
                        Text("Adjusting here only changes this submission (0 is allowed). The chore’s usual reward stays unchanged.")
                    }

                    Section {
                        TextField(
                            commentRequired
                                ? "Comment for \(store.name(for: entry.uid)) (needed to reject)"
                                : "Optional comment for \(store.name(for: entry.uid)) (shown with approve or reject)",
                            text: $reviewComment,
                            axis: .vertical
                        )
                        .lineLimit(2...5)
                    } header: {
                        Text(commentRequired ? "Comment" : "Comment (optional)")
                    } footer: {
                        Text((commentRequired
                            ? "Rejecting needs a comment; approving doesn’t."
                            : "Leave blank to decide without a comment.")
                            + " Comments on approved chores appear as a neutral note, never as a rejection.")
                    }
                }

                if !effectiveReviewing && entry.uid == store.uid {
                    if entry.status == .pending && !locked {
                        if entry.afterCapturedAt == nil {
                            Section("Correction") {
                                DatePicker("Correct completion time", selection: Binding(
                                    get: { correction ?? entry.completedAt }, set: { correction = $0 }
                                ), in: household.earliestCompletionDate...max(Date(), household.earliestCompletionDate))
                                Button("Save time") {
                                    operation.run {
                                        guard let correction else { throw AppError.validation("Choose a corrected completion time.") }
                                        try await store.correct(
                                            submissionId: submissionID,
                                            completedAt: correction,
                                            revision: entry.revision
                                        )
                                        self.correction = nil
                                    }
                                }.disabled(correction == nil || operation.busy)
                            }
                        }
                        Section {
                            Button("Withdraw submission", role: .destructive) {
                                confirmingWithdrawRevision = entry.revision
                            }
                            .disabled(operation.busy)
                        } footer: {
                            Text("Withdrawing deletes this pending submission so you can retake photos or choose a different chore.")
                        }
                    } else if entry.status == .rejected, let chore = store.chores.first(where: { $0.id == entry.choreId }) {
                        Section {
                            NavigationLink("Record a new submission") { SubmissionForm(household: household, chore: chore) }
                        }
                    }
                }
                OperationFeedback(status: operation)
            }
            .themedListBackground(themeManager.theme)
            .keyboardDoneToolbar()
            .environment(\.insideMainTabBar, false)
            .toolbar(effectiveReviewing && !locked && entry.status == .pending ? .hidden : .automatic, for: .tabBar)
            .navigationTitle(entry.title)
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                if effectiveReviewing && !locked && entry.status == .pending {
                    HStack(spacing: 12) {
                        Button(role: .destructive) {
                            rejectComment = reviewComment
                            showRejectAlert = true
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "xmark.circle.fill")
                                Text("Reject").lineLimit(1)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                        }
                        .buttonStyle(.bordered)
                        .disabled(operation.busy)

                        Button {
                            attemptApprove(entry: entry)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "checkmark.circle.fill")
                                Text("Approve").lineLimit(1)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.green)
                        .disabled(operation.busy || photoSets == nil)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .background(.bar)
                    .overlay(alignment: .top) { Divider() }
                }
            }
            .toolbar {
                if effectiveReviewing && !locked && entry.status == .approved {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button("Adjust granted reward", systemImage: "slider.horizontal.3") {
                                showingAdjustRewardSheet = true
                            }
                            Button("Reverse approval", systemImage: "arrow.uturn.backward", role: .destructive) {
                                confirmingRevision = entry.revision
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .disabled(operation.busy)
                    }
                }
            }
            .alert(
                "Confirm large reward?",
                isPresented: Binding(
                    get: { pendingLargeOverrideMinor != nil },
                    set: { if !$0 { pendingLargeOverrideMinor = nil } }
                ),
                presenting: pendingLargeOverrideMinor
            ) { largeMinor in
                Button("Approve \(household.money(largeMinor))") {
                    review(
                        .approved,
                        revision: entry.revision,
                        reason: reviewComment,
                        grantedAmountMinor: largeMinor,
                        autoDismiss: true
                    )
                }
                Button("Go back", role: .cancel) {}
            } message: { largeMinor in
                Text("You entered \(household.money(largeMinor)), which is more than \(household.rules.largeRewardMultiplier)× the usual \(household.money(entry.usualAmountMinor)) reward. Confirm this is intentional.")
            }
            .sheet(isPresented: $showingAdjustRewardSheet) {
                NavigationStack {
                    AdjustSubmissionRewardSheet(
                        household: household,
                        entry: entry
                    )
                }
                .environmentObject(store)
            }
            .onAppear {
                if !didSeedOverride {
                    didSeedOverride = true
                    rewardOverrideText = (Decimal(entry.usualAmountMinor) / household.scale)
                        .formatted(.number.grouping(.never))
                }
            }
            .alert("Reject chore?", isPresented: $showRejectAlert) {
                TextField(commentRequired ? "Comment (e.g. Missed under the bed)" : "Optional comment (e.g. Missed under the bed)", text: $rejectComment)
                Button("Reject", role: .destructive) {
                    // Kept in the form so it isn't lost if saving fails; Cancel leaves the form's comment alone.
                    reviewComment = rejectComment
                    review(.rejected, revision: entry.revision, reason: rejectComment, autoDismiss: true)
                }
                .disabled(commentRequired && rejectComment.isBlank)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Add \(commentRequired ? "a" : "an optional") comment so \(store.name(for: entry.uid)) knows what to fix.")
            }
            .alert("Reverse this approval?", isPresented: Binding(
                get: { confirmingRevision != nil }, set: { if !$0 { confirmingRevision = nil } }
            ), presenting: confirmingRevision) { revision in
                TextField(commentRequired ? "Comment explaining the reversal" : "Optional comment explaining reversal", text: $reversalComment)
                Button("Reverse approval", role: .destructive) {
                    review(.rejected, revision: revision, reason: reversalComment, autoDismiss: false)
                }
                .disabled(commentRequired && reversalComment.isBlank)
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("The submission will be marked rejected and removed from earned rewards. Earlier comments remain visible in review history.")
            }
            .confirmationDialog("Withdraw this pending chore?", isPresented: Binding(
                get: { confirmingWithdrawRevision != nil }, set: { if !$0 { confirmingWithdrawRevision = nil } }
            ), titleVisibility: .visible, presenting: confirmingWithdrawRevision) { revision in
                Button("Withdraw submission", role: .destructive) {
                    operation.run {
                        try await store.withdrawSubmission(submissionId: submissionID, revision: revision)
                        dismiss()
                    }
                }
            } message: { _ in
                Text("This removes your pending submission and its proof photos. You can submit again anytime.")
            }
            .fullScreenCover(isPresented: Binding(
                get: { fullscreenPage != nil && photoSets != nil },
                set: { if !$0 { fullscreenPage = nil } }
            )) {
                if let photoSets {
                    FullscreenProofViewer(
                        before: photoSets.before,
                        after: photoSets.after,
                        initialPage: fullscreenPage ?? 0
                    )
                }
            }
            .task(id: photoRequest) { await loadPhotos(entry) }
    }

    private func attemptApprove(entry: Submission) {
        let trimmed = rewardOverrideText.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetMinor: Int
        if trimmed.isEmpty {
            operation.error = "Enter a reward amount (0 or greater)."
            return
        }
        do {
            targetMinor = try household.nonNegativeMinorUnits(trimmed)
        } catch {
            operation.error = error.localizedDescription
            return
        }
        operation.error = nil
        let usual = entry.usualAmountMinor
        if household.rules.isLargeReward(targetMinor, usualMinor: usual) {
            pendingLargeOverrideMinor = targetMinor
            return
        }
        review(
            .approved,
            revision: entry.revision,
            reason: reviewComment,
            grantedAmountMinor: targetMinor,
            autoDismiss: true
        )
    }

    private func review(
        _ status: SubmissionStatus,
        revision: Int,
        reason: String?,
        grantedAmountMinor: Int? = nil,
        autoDismiss: Bool
    ) {
        operation.run {
            try await store.review(
                submissionId: submissionID,
                status: status,
                revision: revision,
                rejectionReason: reason,
                grantedAmountMinor: grantedAmountMinor
            )
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            if autoDismiss {
                dismiss()
            }
        }
    }

    private func loadPhotos(_ entry: Submission) async {
        guard !entry.photosPurged else { return }
        photoError = nil
        do {
            let sets = try await store.proofImageSets(for: entry)
            guard !Task.isCancelled else { return }
            photoSets = sets
        } catch {
            if !Task.isCancelled { photoError = error.localizedDescription }
        }
    }
}

private struct AdjustSubmissionRewardSheet: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    @Environment(\.dismiss) private var dismiss

    let household: Household
    let entry: Submission

    @State private var amountText: String
    @State private var note = ""
    @State private var pendingLargeMinor: Int?
    @State private var operation = OperationStatus()

    init(household: Household, entry: Submission) {
        self.household = household
        self.entry = entry
        _amountText = State(initialValue: (Decimal(entry.amountMinor) / household.scale)
            .formatted(.number.grouping(.never)))
    }

    var body: some View {
        let parsed = try? household.nonNegativeMinorUnits(amountText)
        let usual = entry.usualAmountMinor
        let canSave = parsed != nil && parsed != entry.amountMinor && !operation.busy

        Form {
            Section("Current reward") {
                LabeledContent("Usual chore reward", value: household.money(usual))
                LabeledContent("Currently granted", value: household.money(entry.amountMinor))
                    .bold()
            }

            Section {
                HStack {
                    Text(household.currency)
                        .foregroundStyle(.secondary)
                        .font(.subheadline.weight(.medium))
                    TextField("New granted reward (\(household.currency))", text: $amountText)
                        .keyboardType(.decimalPad)
                }
                if let parsed {
                    let deltaFromUsual = parsed - usual
                    if deltaFromUsual != 0 {
                        LabeledContent("Difference from usual", value: household.signedMoney(deltaFromUsual))
                            .foregroundStyle(deltaFromUsual > 0 ? .green : .orange)
                    }
                } else if !amountText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("Enter 0 or a valid positive number.")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                TextField("Optional note explaining change", text: $note, axis: .vertical)
                    .lineLimit(2...4)
            } header: {
                Text("Revised amount")
            } footer: {
                Text("Both the previous amount and revised amount remain recorded in this submission’s review history.")
            }

            OperationFeedback(status: operation)
        }
        .themedListBackground(themeManager.theme)
        .keyboardDoneToolbar()
        .navigationTitle("Adjust granted reward")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }.disabled(operation.busy)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    guard let targetMinor = try? household.nonNegativeMinorUnits(amountText) else {
                        operation.error = "Enter 0 or a valid positive number."
                        return
                    }
                    if household.rules.isLargeReward(targetMinor, usualMinor: usual) {
                        pendingLargeMinor = targetMinor
                        return
                    }
                    commit(targetMinor: targetMinor)
                }
                .bold()
                .disabled(!canSave)
            }
        }
        .alert(
            "Confirm large reward?",
            isPresented: Binding(
                get: { pendingLargeMinor != nil },
                set: { if !$0 { pendingLargeMinor = nil } }
            ),
            presenting: pendingLargeMinor
        ) { largeMinor in
            Button("Save \(household.money(largeMinor))") {
                commit(targetMinor: largeMinor)
            }
            Button("Go back", role: .cancel) {}
        } message: { largeMinor in
            Text("You entered \(household.money(largeMinor)), which is more than \(household.rules.largeRewardMultiplier)× the usual \(household.money(usual)) reward. Confirm this is intentional.")
        }
    }

    private func commit(targetMinor: Int) {
        operation.run {
            try await store.review(
                submissionId: entry.id,
                status: .approved,
                revision: entry.revision,
                rejectionReason: note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? entry.displayComment : note,
                grantedAmountMinor: targetMinor
            )
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            dismiss()
        }
    }
}

private struct ProofThumbnailTile: View {
    let label: String
    let image: UIImage
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            ZStack(alignment: .topLeading) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(minWidth: 0, maxWidth: .infinity)
                    .aspectRatio(4 / 3, contentMode: .fit)
                    .clipped()
                    .clipShape(.rect(cornerRadius: 12))
                Text(label.uppercased())
                    .font(.caption2.bold())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(8)
            }
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(.separator, lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(label) photo. Double tap to view full screen.")
    }
}

private struct FullscreenProofViewer: View {
    @Environment(\.dismiss) private var dismiss
    let before: [UIImage]
    let after: [UIImage]
    @State private var page: Int

    private var allItems: [(side: PhotoSide, indexInSide: Int, sideCount: Int, image: UIImage)] {
        let b = before.enumerated().map { (PhotoSide.before, $0.offset + 1, before.count, $0.element) }
        let a = after.enumerated().map { (PhotoSide.after, $0.offset + 1, after.count, $0.element) }
        return b + a
    }

    private var currentSide: PhotoSide {
        page < before.count ? .before : .after
    }

    init(before: [UIImage], after: [UIImage], initialPage: Int) {
        self.before = before
        self.after = after
        let total = before.count + after.count
        let clamped = max(0, min(initialPage, max(0, total - 1)))
        _page = State(initialValue: clamped)
    }

    var body: some View {
        let items = allItems
        let currentSubtitle: String? = {
            guard items.indices.contains(page) else { return nil }
            let item = items[page]
            guard item.sideCount > 1 else { return nil }
            return "\(item.side.title) \(item.indexInSide) of \(item.sideCount)"
        }()

        ZStack {
            Color.black.ignoresSafeArea()

            TabView(selection: $page) {
                ForEach(Array(items.enumerated()), id: \.offset) { idx, item in
                    ZoomablePhotoView(
                        image: item.image,
                        label: "\(item.side.title) photo \(item.indexInSide) of \(item.sideCount)"
                    )
                    .tag(idx)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 10) {
                HStack(spacing: 12) {
                    if let currentSubtitle {
                        Text(currentSubtitle)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.85))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    } else {
                        Text("Proof Photos")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.85))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Button("Done") { dismiss() }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(Color.white.opacity(0.18), in: Capsule())
                        .fixedSize(horizontal: true, vertical: false)
                }

                // Equal two-half Before/After segmented control inside standard horizontal margins (no duplicate nav title).
                HStack(spacing: 4) {
                    segmentButton(side: .before, count: before.count)
                    segmentButton(side: .after, count: after.count)
                }
                .padding(3)
                .background(Color.white.opacity(0.14), in: Capsule())
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 12)
            .background(Color.black.opacity(0.92).ignoresSafeArea(edges: .top))
        }
        .preferredColorScheme(.dark)
    }

    private func segmentButton(side: PhotoSide, count: Int) -> some View {
        let selected = currentSide == side
        let label = count > 1 ? "\(side.title) (\(count))" : side.title
        return Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                page = side == .before ? 0 : before.count
            }
        } label: {
            Text(label)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .foregroundStyle(selected ? .white : .white.opacity(0.72))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .padding(.horizontal, 8)
                .background(
                    selected ? Color.white.opacity(0.26) : Color.clear,
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

struct ZoomablePhotoView: View {
    let image: UIImage
    let label: String
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1

    var body: some View {
        GeometryReader { geo in
            ScrollView([.horizontal, .vertical], showsIndicators: false) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: geo.size.width * scale, height: geo.size.height * scale)
                    .accessibilityLabel(label)
            }
            .gesture(
                MagnificationGesture()
                    .onChanged { value in
                        scale = min(max(lastScale * value, 1), 4)
                    }
                    .onEnded { _ in
                        lastScale = scale
                    }
            )
            .onTapGesture(count: 2) {
                withAnimation(.easeInOut(duration: 0.2)) {
                    scale = scale > 1.2 ? 1 : 2.5
                    lastScale = scale
                }
            }
        }
    }
}

private struct PhotoSideSection: View {
    let side: PhotoSide
    let maxPhotos: Int
    let fallbackTimeZone: TimeZone
    @Binding var items: [DraftPhotoItem]
    let otherSideHashes: Set<String>
    @Binding var loading: Bool
    let locked: Bool
    let onRetryUpload: (String) -> Void
    let onRemoveUploaded: (String) -> Void
    let onChanged: () -> Void

    @State private var selections: [PhotosPickerItem] = []
    @State private var showCamera = false
    @State private var error: String?

    private var remainingSlots: Int {
        max(0, maxPhotos - items.count)
    }

    private var allExistingHashes: Set<String> {
        otherSideHashes.union(items.map(\.sha256))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text(side.title)
                    .font(.subheadline.weight(.semibold))
                Text("\(items.count)/\(maxPhotos)")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer()
                if !items.isEmpty {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                        .accessibilityLabel("\(items.count) \(side.title.lowercased()) photo\(items.count == 1 ? "" : "s") added")
                } else {
                    Text("Required")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.orange)
                }
            }

            if !items.isEmpty {
                LazyVGrid(
                    columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                    spacing: 10
                ) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { idx, item in
                        VStack(alignment: .leading, spacing: 6) {
                            ZStack(alignment: .topTrailing) {
                                Image(uiImage: item.image)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(minWidth: 0, maxWidth: .infinity)
                                    .aspectRatio(4 / 3, contentMode: .fit)
                                    .clipped()
                                    .clipShape(.rect(cornerRadius: 10))
                                    .accessibilityLabel("\(side.title) photo \(idx + 1)")

                                if !locked && !item.uploadState.isUploading {
                                    Button {
                                        removeItem(id: item.id)
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.title3)
                                            .symbolRenderingMode(.palette)
                                            .foregroundStyle(.white, .black.opacity(0.65))
                                    }
                                    .buttonStyle(.plain)
                                    .padding(6)
                                    .accessibilityLabel("Remove \(side.title.lowercased()) photo \(idx + 1)")
                                }

                                if item.uploadState.isUploading {
                                    RoundedRectangle(cornerRadius: 10)
                                        .fill(.ultraThinMaterial)
                                        .overlay {
                                            VStack(spacing: 4) {
                                                ProgressView()
                                                Text("Uploading…")
                                                    .font(.caption2.weight(.semibold))
                                            }
                                        }
                                }
                            }

                            Text(item.capturedAt.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)

                            uploadStatusBadge(for: item)
                        }
                    }
                }
            }

            if loading {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Preparing \(side.title.lowercased()) photo…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if remainingSlots > 0 {
                HStack(spacing: 10) {
                    if UIImagePickerController.isSourceTypeAvailable(.camera) {
                        Button {
                            Task {
                                if await AVCaptureDevice.requestAccess(for: .video) {
                                    showCamera = true
                                } else {
                                    error = "Allow camera access in Settings or choose from Library."
                                }
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "camera.fill")
                                Text("Camera").lineLimit(1)
                            }
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(loading || locked)
                        .accessibilityLabel("Take \(side.title.lowercased()) photo")
                    }

                    PhotosPicker(
                        selection: $selections,
                        maxSelectionCount: remainingSlots,
                        matching: .images
                    ) {
                        HStack(spacing: 6) {
                            Image(systemName: "photo.on.rectangle")
                            Text(items.isEmpty ? "Library" : "Add photo").lineLimit(1)
                        }
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(loading || locked)
                    .accessibilityLabel("Choose \(side.title.lowercased()) photo from library")
                }
            }

            if let error {
                Text(error)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .lineLimit(4)
            }
        }
        .padding(.vertical, 4)
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { captured in
                showCamera = false
                guard let captured else { return }
                let snappedAt = Date()
                loading = true
                error = nil
                Task {
                    defer { loading = false }
                    do {
                        let scaled = PhotoEncoding.scaled(captured)
                        let encoded = try await Task.detached(priority: .userInitiated) {
                            try PhotoEncoding.jpeg(scaled)
                        }.value
                        let decoded = UIImage(data: encoded) ?? scaled
                        try appendEncodedPhoto(data: encoded, image: decoded, capturedAt: snappedAt)
                    } catch {
                        self.error = error.localizedDescription
                    }
                }
            }.ignoresSafeArea()
        }
        .onChange(of: selections) { _, picked in
            guard !picked.isEmpty else { return }
            selections = []
            loading = true
            error = nil
            let tz = fallbackTimeZone
            Task { @MainActor in
                defer { loading = false }
                var firstError: String?
                for pickerItem in picked {
                    guard remainingSlots > 0 else { break }
                    do {
                        guard let raw = try await pickerItem.loadTransferable(type: Data.self) else {
                            throw AppError.message("One of the selected photos could not be loaded.")
                        }
                        let result: (Data, UIImage, Date) = try await Task.detached(priority: .userInitiated) {
                            guard let extractedDate = PhotoTimestampExtractor.extractCaptureDate(from: raw, fallbackTimeZone: tz) else {
                                throw AppError.validation("This photo has no capture date/time. Use the Camera or choose an original photo from your library.")
                            }
                            let thumb = try PhotoEncoding.thumbnail(raw)
                            let encoded = try PhotoEncoding.jpeg(thumb)
                            let decoded = UIImage(data: encoded) ?? thumb
                            return (encoded, decoded, extractedDate)
                        }.value
                        try appendEncodedPhoto(data: result.0, image: result.1, capturedAt: result.2)
                    } catch {
                        if firstError == nil { firstError = error.localizedDescription }
                    }
                }
                if let firstError {
                    self.error = firstError
                }
            }
        }
    }

    @ViewBuilder
    private func uploadStatusBadge(for item: DraftPhotoItem) -> some View {
        switch item.uploadState {
        case .pending:
            EmptyView()
        case .uploading:
            Label("Uploading…", systemImage: "arrow.up.circle")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
        case .uploaded:
            Label("Uploaded", systemImage: "checkmark.circle.fill")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.green)
        case .failed(let message):
            VStack(alignment: .leading, spacing: 4) {
                Label(message, systemImage: "exclamationmark.circle.fill")
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .lineLimit(2)
                Button("Retry") {
                    onRetryUpload(item.id)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .disabled(locked)
            }
        }
    }

    private func appendEncodedPhoto(data: Data, image: UIImage, capturedAt: Date) throws {
        guard remainingSlots > 0 else {
            throw AppError.validation("You can attach at most \(maxPhotos) \(side.title.lowercased()) photo\(maxPhotos == 1 ? "" : "s").")
        }
        let hash = DomainValidation.sha256Hex(data)
        guard !allExistingHashes.contains(hash) else {
            throw AppError.validation("This photo was already added — each photo must be different.")
        }
        items.append(DraftPhotoItem(
            id: UUID().uuidString,
            side: side,
            data: data,
            image: image,
            capturedAt: capturedAt,
            sha256: hash,
            uploadState: .pending
        ))
        onChanged()
    }

    private func removeItem(id: String) {
        if let removed = items.first(where: { $0.id == id }), removed.uploadState.isUploaded {
            onRemoveUploaded(removed.id)
        }
        items.removeAll { $0.id == id }
        error = nil
        onChanged()
    }
}

enum PhotoEncoding {
    static let dimension = 1_280

    static func thumbnail(_ data: Data) throws -> UIImage {
        let settings: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: dimension,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, settings as CFDictionary) else {
            throw AppError.message("Choose a supported photo.")
        }
        return UIImage(cgImage: thumbnail)
    }

    @MainActor
    static func scaled(_ image: UIImage) -> UIImage {
        let scale = min(1, CGFloat(dimension) / max(image.size.width, image.size.height))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let options = UIGraphicsImageRendererFormat()
        options.scale = 1
        options.opaque = true
        return UIGraphicsImageRenderer(size: size, format: options).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    static func jpeg(_ image: UIImage) throws -> Data {
        for quality in [0.8, 0.65, 0.45, 0.25] {
            if let data = image.jpegData(compressionQuality: quality), data.count <= 750_000 { return data }
        }
        throw AppError.message("This photo could not be compressed. Choose a different image.")
    }
}

struct CameraPicker: UIViewControllerRepresentable {
    let result: (UIImage?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(result: result) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let result: (UIImage?) -> Void

        init(result: @escaping (UIImage?) -> Void) { self.result = result }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { result(nil) }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            result(info[.originalImage] as? UIImage)
        }
    }
}

private extension String {
    var isBlank: Bool { trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

extension Household {
    /// Common whole amounts to offer as one-tap choices.
    var quickAmountMajors: [Int] {
        switch currency.uppercased() {
        case "EGP", "INR", "TRY", "MXN", "ZAR", "PHP", "THB":
            [10, 20, 50, 100]
        case "JPY", "KRW":
            [100, 200, 500, 1000]
        case "SAR", "AED", "QAR":
            [5, 10, 20, 50]
        default:
            [1, 2, 5, 10]
        }
    }

    /// An amount as it would be typed into a text field.
    func amountText(_ minor: Int) -> String {
        (Decimal(minor) / scale).formatted(.number.grouping(.never))
    }

    func completionTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.timeZone = zone
        return formatter.string(from: date)
    }

    func relativeCompletionTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        formatter.timeZone = zone
        return formatter.string(from: date)
    }

    func durationLabel(from start: Date, to end: Date) -> String {
        let seconds = max(0, Int(end.timeIntervalSince(start)))
        if seconds < 60 { return "\(seconds) sec" }
        let minutes = seconds / 60
        let hours = minutes / 60
        let remMin = minutes % 60
        if hours == 0 { return "\(minutes) min" }
        if remMin == 0 { return "\(hours) hr" }
        return "\(hours) hr \(remMin) min"
    }
}
