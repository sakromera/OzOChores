import AVFoundation
import ImageIO
import PhotosUI
import SwiftUI
import UIKit

struct SubmissionForm: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    @Environment(\.dismiss) private var dismiss
    let household: Household
    let chore: Chore
    @State private var beforeData: Data?
    @State private var afterData: Data?
    @State private var beforeImage: UIImage?
    @State private var afterImage: UIImage?
    @State private var beforeCapturedAt: Date?
    @State private var afterCapturedAt: Date?
    @State private var beforeLoading = false
    @State private var afterLoading = false
    @State private var submissionID = UUID().uuidString
    @State private var attemptedAmount: Int?
    @State private var loadedDraft = false
    @State private var operation = OperationStatus()

    private var hasDraft: Bool {
        beforeData != nil || afterData != nil
    }

    var body: some View {
        let current = store.chores.first { $0.id == chore.id }
        let activeChore = current ?? chore
        let amount = attemptedAmount ?? current?.amountMinor
        let attempted = attemptedAmount != nil
        let photosIdentical = beforeData != nil && beforeData == afterData
        let effectiveDate = afterCapturedAt ?? Date()
        let dailyLimitReached = !attempted && store.isDailyLimitReached(for: activeChore, on: effectiveDate, household: household)
        let timestampError: String? = {
            guard let beforeAt = beforeCapturedAt, let afterAt = afterCapturedAt else { return nil }
            do {
                _ = try DomainValidation.validatePhotoTimestamps(before: beforeAt, after: afterAt, household: household)
                return nil
            } catch {
                return error.localizedDescription
            }
        }()
        let blockerMessage: String? = {
            if beforeLoading || afterLoading { return "Preparing photos…" }
            if dailyLimitReached, let limit = activeChore.dailyLimit {
                if activeChore.dailyLimitScope == .household {
                    return "Already completed for the whole family on this day (limit: \(limit)/day)."
                }
                return "You already reached your daily limit on this day (\(limit)/day)."
            }
            if beforeData == nil || afterData == nil { return "Add both a Before and After photo — date and time are read automatically from your photos." }
            if beforeCapturedAt == nil || afterCapturedAt == nil { return "Both photos must have a valid capture date and time." }
            if photosIdentical { return "Before and after photos must be different." }
            if let timestampError { return timestampError }
            return nil
        }()
        let canSubmit = blockerMessage == nil && amount != nil && !operation.busy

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
                        Text("Limit: \(limit) time\(limit == 1 ? "" : "s") per day (\(activeChore.dailyLimitScope.title.lowercased()))")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                if let beforeAt = beforeCapturedAt {
                    LabeledContent("Before photo taken", value: household.completionTime(beforeAt))
                }
                if let afterAt = afterCapturedAt {
                    LabeledContent("After photo taken", value: household.completionTime(afterAt))
                }
                if let beforeAt = beforeCapturedAt, let afterAt = afterCapturedAt, afterAt >= beforeAt {
                    LabeledContent("Duration", value: household.durationLabel(from: beforeAt, to: afterAt))
                }
            }

            Section {
                HStack(alignment: .top, spacing: 12) {
                    PhotoCard(
                        label: "Before",
                        fallbackTimeZone: household.zone ?? .current,
                        data: $beforeData,
                        image: $beforeImage,
                        capturedAt: $beforeCapturedAt,
                        loading: $beforeLoading,
                        disabled: attempted
                    )
                    PhotoCard(
                        label: "After",
                        fallbackTimeZone: household.zone ?? .current,
                        data: $afterData,
                        image: $afterImage,
                        capturedAt: $afterCapturedAt,
                        loading: $afterLoading,
                        disabled: attempted
                    )
                }
                .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12))
                .listRowBackground(Color.clear)
            } header: {
                Text("Before & After Photos")
            } footer: {
                Text("Date and time are extracted automatically from each photo. Before and After photos must be taken within 3 hours of each other. Your Before photo saves as a draft if you leave and come back later.")
            }

            Section {
                if let blockerMessage {
                    Label(blockerMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
                Button {
                    submitChore(amount: amount)
                } label: {
                    HStack {
                        Spacer()
                        if operation.busy {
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
                if attempted && !operation.busy {
                    Text("Still sending? Tap Retry — your chore won’t be counted twice.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        .themedListBackground(themeManager.theme)
        .navigationTitle(chore.title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(operation.busy)
        .toolbar {
            if hasDraft && !attempted && !operation.busy {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Discard draft", role: .destructive) {
                        discardDraft()
                    }
                }
            }
        }
        .onAppear { restoreDraftIfNeeded() }
        .onChange(of: beforeData) { _, _ in persistDraft() }
        .onChange(of: afterData) { _, _ in persistDraft() }
        .onChange(of: beforeCapturedAt) { _, _ in if hasDraft { persistDraft() } }
        .onChange(of: afterCapturedAt) { _, _ in if hasDraft { persistDraft() } }
    }

    private func submitChore(amount: Int?) {
        operation.run {
            guard let before = beforeData, let after = afterData,
                  let beforeAt = beforeCapturedAt, let afterAt = afterCapturedAt,
                  let amount else {
                throw AppError.validation("Add both a Before photo and an After photo with valid capture times.")
            }
            guard before != after else {
                throw AppError.validation("Before and after photos must be different.")
            }
            attemptedAmount = amount
            persistDraft()
            do {
                try await store.submit(
                    submissionId: submissionID,
                    choreId: chore.id,
                    beforeCapturedAt: beforeAt,
                    afterCapturedAt: afterAt,
                    expectedMinor: amount,
                    before: before,
                    after: after
                )
            } catch let error as AppError where error.isValidation {
                attemptedAmount = nil
                submissionID = UUID().uuidString
                persistDraft()
                throw error
            }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            dismiss()
        }
    }

    private func restoreDraftIfNeeded() {
        guard !loadedDraft, let uid = store.uid else { return }
        loadedDraft = true
        guard let saved = SubmissionDraftStore.shared.load(uid: uid, choreId: chore.id) else { return }
        submissionID = saved.draft.submissionId
        attemptedAmount = saved.draft.attemptedAmount
        beforeData = saved.before
        afterData = saved.after
        beforeCapturedAt = saved.draft.beforeCapturedAt
        afterCapturedAt = saved.draft.afterCapturedAt
        beforeImage = saved.before.flatMap(UIImage.init(data:))
        afterImage = saved.after.flatMap(UIImage.init(data:))
    }

    private func persistDraft() {
        guard let uid = store.uid else { return }
        if !hasDraft {
            SubmissionDraftStore.shared.remove(uid: uid, choreId: chore.id)
            store.refreshDrafts()
            return
        }
        let draft = SavedSubmissionDraft(
            choreId: chore.id,
            submissionId: submissionID,
            completedAt: afterCapturedAt ?? beforeCapturedAt ?? Date(),
            attemptedAmount: attemptedAmount,
            hasBefore: beforeData != nil,
            hasAfter: afterData != nil,
            beforeCapturedAt: beforeCapturedAt,
            afterCapturedAt: afterCapturedAt
        )
        SubmissionDraftStore.shared.save(uid: uid, draft: draft, before: beforeData, after: afterData)
        store.refreshDrafts()
    }

    private func discardDraft() {
        beforeData = nil
        afterData = nil
        beforeImage = nil
        afterImage = nil
        beforeCapturedAt = nil
        afterCapturedAt = nil
        attemptedAmount = nil
        submissionID = UUID().uuidString
        if let uid = store.uid {
            SubmissionDraftStore.shared.remove(uid: uid, choreId: chore.id)
            store.refreshDrafts()
        }
    }
}

struct AdminCompletedChoresView: View {
    private enum StatusFilter: String, CaseIterable, Identifiable {
        case all = "All"
        case approved = "Approved"
        case pending = "Pending"
        case rejected = "Rejected"
        case deductions = "Deductions"
        var id: String { rawValue }
    }

    private enum ActivityItem: Identifiable {
        case submission(Submission)
        case deduction(RewardDeduction)

        var id: String {
            switch self {
            case .submission(let s): "sub-\(s.id)"
            case .deduction(let d): "ded-\(d.id)"
            }
        }

        var week: String {
            switch self {
            case .submission(let s): s.week
            case .deduction(let d): d.week
            }
        }

        var date: Date {
            switch self {
            case .submission(let s): s.completedAt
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
    @State private var operation = OperationStatus()

    private var filterMembers: [Member] {
        var result: [Member] = store.members.filter { !$0.isAdmin }
        var seen = Set(result.map(\.id))
        let historyUIDs = Set(store.submissions.map(\.uid) + store.deductions.map(\.uid))
        for uid in historyUIDs where !seen.contains(uid) && uid != household.adminUid {
            seen.insert(uid)
            result.append(Member(id: uid, displayName: store.name(for: uid), role: "member", active: false))
        }
        return result.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    var body: some View {
        let filteredSubmissions: [Submission] = {
            guard statusFilter != .deductions else { return [] }
            return store.submissions.filter { submission in
                let matchesMember = selectedMemberID.isEmpty || submission.uid == selectedMemberID
                let matchesStatus: Bool
                switch statusFilter {
                case .all: matchesStatus = true
                case .approved: matchesStatus = submission.status == .approved
                case .pending: matchesStatus = submission.status == .pending
                case .rejected: matchesStatus = submission.status == .rejected
                case .deductions: matchesStatus = false
                }
                return matchesMember && matchesStatus
            }
        }()
        let filteredDeductions: [RewardDeduction] = {
            guard statusFilter == .all || statusFilter == .deductions else { return [] }
            return store.deductions.filter { deduction in
                selectedMemberID.isEmpty || deduction.uid == selectedMemberID
            }
        }()

        let items: [ActivityItem] = (
            filteredSubmissions.map(ActivityItem.submission)
            + filteredDeductions.map(ActivityItem.deduction)
        ).sorted { $0.date > $1.date }

        let groupedByWeek = Dictionary(grouping: items, by: \.week)
        let sortedWeeks = groupedByWeek.keys.sorted(by: >)
        let approvedMinor = filteredSubmissions.filter { $0.status == .approved }.reduce(0) { $0 + $1.amountMinor }
        let deductedMinor = filteredDeductions.reduce(0) { $0 + $1.amountMinor }
        let approvedCount = filteredSubmissions.filter { $0.status == .approved }.count
        let pendingCount = filteredSubmissions.filter { $0.status == .pending }.count

        Group {
            if store.submissions.isEmpty && store.deductions.isEmpty {
                ContentUnavailableView(
                    "No completed chores yet",
                    systemImage: "checkmark.seal",
                    description: Text("Chores completed by family members and recorded deductions will appear here.")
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
                            if statusFilter != .deductions {
                                LabeledContent("Submissions", value: "\(filteredSubmissions.count)")
                                LabeledContent("Approved · Pending", value: "\(approvedCount) · \(pendingCount)")
                                LabeledContent("Approved rewards", value: household.money(approvedMinor))
                            }
                            if !filteredDeductions.isEmpty {
                                LabeledContent("Deductions (\(filteredDeductions.count))", value: "-\(household.money(deductedMinor))")
                                    .foregroundStyle(.red)
                            }
                            if statusFilter == .all && !filteredDeductions.isEmpty {
                                LabeledContent("Net rewards", value: household.money(max(0, approvedMinor - deductedMinor)))
                                    .bold()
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
                                                memberName: store.name(for: submission.uid)
                                            )
                                        }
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
                                                Button("Remove", role: .destructive) {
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
            "Remove deduction?",
            isPresented: Binding(get: { confirmingDeleteDeduction != nil }, set: { if !$0 { confirmingDeleteDeduction = nil } }),
            titleVisibility: .visible,
            presenting: confirmingDeleteDeduction
        ) { deduction in
            Button("Remove deduction", role: .destructive) {
                operation.run {
                    try await store.removeDeduction(deductionId: deduction.id)
                }
            }
        } message: { deduction in
            Text("Removing “\(deduction.reason)” restores \(household.money(deduction.amountMinor)) to \(store.name(for: deduction.uid))’s week of \(household.weekRangeLabel(for: deduction.week)).")
        }
        .alert(
            "Could not remove deduction",
            isPresented: Binding(get: { operation.error != nil }, set: { if !$0 { operation.error = nil } })
        ) {
            Button("OK", role: .cancel) { operation.error = nil }
        } message: {
            Text(operation.error ?? "")
        }
    }
}

struct DeductionActivityRow: View {
    let household: Household
    let deduction: RewardDeduction
    let memberName: String

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "minus.circle.fill")
                        .foregroundStyle(.red)
                    Text(deduction.reason)
                        .font(.body.weight(.medium))
                }
                Spacer()
                Text("-\(household.money(deduction.amountMinor))")
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(.red)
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
        Text("Deduction")
            .font(.caption2.weight(.semibold))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color.red.opacity(0.15), in: Capsule())
            .foregroundStyle(.red)
    }
}

struct SubmissionRow: View {
    let household: Household
    let submission: Submission
    let memberName: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(submission.title)
                    .font(.body.weight(.medium))
                Spacer()
                Text(household.money(submission.amountMinor))
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    if let memberName {
                        Text(memberName).font(.caption.weight(.medium))
                        Text("·").foregroundStyle(.secondary)
                    }
                    Text(household.relativeCompletionTime(submission.completedAt))
                        .foregroundStyle(.secondary)
                        .font(.caption)
                    Spacer()
                    StatusBadge(status: submission.status)
                }
                VStack(alignment: .leading, spacing: 4) {
                    if let memberName {
                        Text(memberName).font(.caption.weight(.medium))
                    }
                    Text(household.relativeCompletionTime(submission.completedAt))
                        .foregroundStyle(.secondary)
                        .font(.caption)
                    StatusBadge(status: submission.status)
                }
            }
            if submission.status == .rejected, let reason = submission.rejectionReason, !reason.isEmpty {
                Text("Note: \(reason)")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 2)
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
                        memberName: reviewing ? store.name(for: submission.uid) : nil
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
    @State private var photos: (UIImage, UIImage)?
    @State private var photoError: String?
    @State private var photoRequest = UUID()
    @State private var fullscreenPage: Int?
    @State private var correction: Date?
    @State private var confirmingRevision: Int?
    @State private var confirmingWithdrawRevision: Int?
    @State private var showRejectAlert = false
    @State private var rejectionReason = ""

    var body: some View {
        if let entry = store.submissions.first(where: { $0.id == submissionID }) {
            let ledger = store.weeks.first { $0.uid == entry.uid && $0.week == entry.week }
            let locked = ledger?.payoutId != nil
            let entryDay = household.dayKey(for: entry.completedAt)
            let duplicateSameDay = reviewing && store.submissions.contains {
                $0.id != entry.id && $0.uid == entry.uid && $0.choreId == entry.choreId
                    && $0.status != .rejected && household.dayKey(for: $0.completedAt) == entryDay
            }

            Form {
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
                    } else if let photos {
                        HStack(spacing: 12) {
                            ProofThumbnailTile(label: "Before", image: photos.0) {
                                fullscreenPage = 0
                            }
                            ProofThumbnailTile(label: "After", image: photos.1) {
                                fullscreenPage = 1
                            }
                        }
                        .listRowInsets(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
                        .listRowBackground(Color.clear)
                        Text("Tap either photo to zoom and compare full screen.")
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
                    if reviewing { LabeledContent("Member", value: store.name(for: entry.uid)) }
                    LabeledContent("Status") { StatusBadge(status: entry.status) }
                    LabeledContent("Reward", value: household.money(entry.amountMinor))
                    LabeledContent("Completed", value: household.completionTime(entry.completedAt))
                    if let beforeAt = entry.beforeCapturedAt, let afterAt = entry.afterCapturedAt {
                        LabeledContent("Before photo", value: household.completionTime(beforeAt))
                        LabeledContent("After photo", value: household.completionTime(afterAt))
                        if afterAt >= beforeAt {
                            LabeledContent("Duration", value: household.durationLabel(from: beforeAt, to: afterAt))
                        }
                    }
                    LabeledContent("Reward week", value: household.weekRangeLabel(for: entry.week))
                    if entry.status == .rejected, let reason = entry.rejectionReason, !reason.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Reason for rejection").font(.caption).foregroundStyle(.secondary)
                            Text(reason).foregroundStyle(.red)
                        }
                    }
                    if locked {
                        Label(ledger?.paidAt != nil ? "This reward week is paid" : "Payment is being prepared", systemImage: "lock")
                    }
                }

                if !reviewing && entry.uid == store.uid {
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
            .navigationTitle(entry.title)
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                if reviewing && !locked && entry.status == .pending {
                    HStack(spacing: 12) {
                        Button(role: .destructive) {
                            rejectionReason = ""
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
                            review(.approved, revision: entry.revision, reason: nil, autoDismiss: true)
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
                        .disabled(operation.busy || photos == nil)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .background(.bar)
                    .overlay(alignment: .top) { Divider() }
                }
            }
            .toolbar {
                if reviewing && !locked && entry.status == .approved {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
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
            .alert("Reject chore?", isPresented: $showRejectAlert) {
                TextField("Optional note (e.g. Missed under the bed)", text: $rejectionReason)
                Button("Reject", role: .destructive) {
                    review(.rejected, revision: entry.revision, reason: rejectionReason, autoDismiss: true)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Add an optional note so \(store.name(for: entry.uid)) knows what to fix.")
            }
            .confirmationDialog("Reverse this approval?", isPresented: Binding(
                get: { confirmingRevision != nil }, set: { if !$0 { confirmingRevision = nil } }
            ), titleVisibility: .visible, presenting: confirmingRevision) { revision in
                Button("Reverse approval", role: .destructive) {
                    review(.rejected, revision: revision, reason: nil, autoDismiss: false)
                }
            } message: { _ in
                Text("The submission will be marked rejected and removed from earned rewards.")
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
                get: { fullscreenPage != nil && photos != nil },
                set: { if !$0 { fullscreenPage = nil } }
            )) {
                if let photos {
                    FullscreenProofViewer(
                        before: photos.0,
                        after: photos.1,
                        initialPage: fullscreenPage ?? 0
                    )
                }
            }
            .task(id: photoRequest) { await loadPhotos(entry) }
        } else {
            ContentUnavailableView("Submission unavailable", systemImage: "doc")
        }
    }

    private func review(_ status: SubmissionStatus, revision: Int, reason: String?, autoDismiss: Bool) {
        operation.run {
            try await store.review(
                submissionId: submissionID,
                status: status,
                revision: revision,
                rejectionReason: reason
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
            let pair = try await store.proofImages(for: entry)
            guard !Task.isCancelled else { return }
            photos = pair
        } catch {
            if !Task.isCancelled { photoError = error.localizedDescription }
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
    let before: UIImage
    let after: UIImage
    @State private var page: Int

    init(before: UIImage, after: UIImage, initialPage: Int) {
        self.before = before
        self.after = after
        _page = State(initialValue: initialPage)
    }

    var body: some View {
        NavigationStack {
            TabView(selection: $page) {
                ZoomablePhotoView(image: before, label: "Before photo")
                    .tag(0)
                ZoomablePhotoView(image: after, label: "After photo")
                    .tag(1)
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
            .background(.black)
            .navigationTitle(page == 0 ? "Before" : "After")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Picker("Photo", selection: $page) {
                        Text("Before").tag(0)
                        Text("After").tag(1)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 150)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

private struct ZoomablePhotoView: View {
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

private struct PhotoCard: View {
    let label: String
    let fallbackTimeZone: TimeZone
    @Binding var data: Data?
    @Binding var image: UIImage?
    @Binding var capturedAt: Date?
    @Binding var loading: Bool
    let disabled: Bool
    @State private var selection: PhotosPickerItem?
    @State private var showCamera = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                Text(label).font(.subheadline.weight(.semibold))
                Spacer()
                if data != nil {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                        .accessibilityLabel("\(label) photo added")
                } else {
                    Text("Required")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.orange)
                }
            }

            ZStack {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(minWidth: 0, maxWidth: .infinity)
                        .aspectRatio(4 / 3, contentMode: .fit)
                        .clipped()
                        .clipShape(.rect(cornerRadius: 10))
                        .accessibilityLabel("\(label) photo preview")
                } else {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(Color.secondary.opacity(0.12))
                        .aspectRatio(4 / 3, contentMode: .fit)
                        .overlay {
                            VStack(spacing: 4) {
                                Image(systemName: "camera.viewfinder")
                                    .font(.title2)
                                    .foregroundStyle(.secondary)
                                Text("Add \(label.lowercased())")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                }
                if loading {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(.ultraThinMaterial)
                        .aspectRatio(4 / 3, contentMode: .fit)
                        .overlay { ProgressView() }
                }
            }

            if let capturedAt {
                Text(capturedAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }

            VStack(spacing: 8) {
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
                            Text("Camera")
                                .lineLimit(1)
                        }
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 2)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(loading || disabled)
                    .accessibilityLabel("Take \(label.lowercased()) photo")
                }

                PhotosPicker(selection: $selection, matching: .images) {
                    HStack(spacing: 6) {
                        Image(systemName: "photo.on.rectangle")
                        Text("Library")
                            .lineLimit(1)
                    }
                    .font(.caption.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 2)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(loading || disabled)
                .accessibilityLabel("Choose \(label.lowercased()) photo from library")
            }

            if let error {
                Text(error)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .lineLimit(4)
            }
        }
        .padding(10)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14))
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
                        data = encoded
                        image = UIImage(data: encoded) ?? scaled
                        capturedAt = snappedAt
                    } catch {
                        self.error = error.localizedDescription
                    }
                }
            }.ignoresSafeArea()
        }
        .task(id: selection) {
            guard let selection else { return }
            loading = true
            error = nil
            defer {
                self.selection = nil
                loading = false
            }
            let tz = fallbackTimeZone
            do {
                guard let raw = try await selection.loadTransferable(type: Data.self) else {
                    throw AppError.message("This photo could not be loaded.")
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
                try Task.checkCancellation()
                data = result.0
                image = result.1
                capturedAt = result.2
            } catch is CancellationError {
                return
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

private enum PhotoEncoding {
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

private struct CameraPicker: UIViewControllerRepresentable {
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

private extension Household {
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
