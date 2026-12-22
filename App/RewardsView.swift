import SwiftUI

struct RewardsView: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    let household: Household
    let isAdmin: Bool
    @Binding var selectedMember: String?
    let onOpenSettings: () -> Void
    @State private var confirming: PaymentConfirmation?
    @State private var confirmingPurgeWeek: RewardWeek?
    @State private var confirmingDeleteDeduction: RewardDeduction?
    @State private var showingDeductionSheet = false
    @State private var operation = OperationStatus()

    private var rewardMembers: [Member] {
        var result: [Member] = store.members.filter { !$0.isAdmin }
        var seen = Set(result.map(\.id))
        let historyUIDs = Set(store.weeks.map(\.uid) + store.submissions.map(\.uid) + store.deductions.map(\.uid))
        for historyUID in historyUIDs where !seen.contains(historyUID) && historyUID != household.adminUid && historyUID != store.uid {
            seen.insert(historyUID)
            let base = store.name(for: historyUID)
            let isCoAdmin = store.members.first(where: { $0.id == historyUID })?.isAdmin == true
            let label = isCoAdmin ? "\(base) (Co-Admin)" : "\(base) (Former)"
            result.append(Member(id: historyUID, displayName: label, role: "member", active: false))
        }
        return result.sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    private var memberID: String? {
        if isAdmin {
            if let selectedMember, rewardMembers.contains(where: { $0.id == selectedMember }) {
                return selectedMember
            }
            return rewardMembers.first?.id
        }
        return store.uid
    }

    var body: some View {
        let earningMembers = rewardMembers
        Group {
            if isAdmin && earningMembers.isEmpty {
                ContentUnavailableView(
                    "No family members yet",
                    systemImage: "person.2",
                    description: Text("Family admins review chores and do not accumulate rewards. Invite family members from Home or Settings to track their weekly rewards and payouts.")
                )
            } else {
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    let current = household.week(containing: context.date)
                    let activeID = memberID
                    let weeks = store.weeks.filter { $0.uid == activeID }
                    let currentWeekItems = weeklyActivityItems(uid: activeID, week: current)
                    let thisWeek = weeks.first { $0.week == current }
                    let history = weeks.filter {
                        $0.week < current && ($0.paidAt != nil || $0.approvedMinor > 0 || $0.pendingCount > 0 || $0.deductedMinor > 0)
                    }
                    let summary = RewardSummary(weeks: weeks, currentWeek: current)

                    List {
                        if isAdmin && earningMembers.count > 1 {
                            let allSummaries = earningMembers.map { person in
                                (person, RewardSummary(weeks: store.weeks.filter { $0.uid == person.id }, currentWeek: current))
                            }
                            let familyReadyToPay = allSummaries.reduce(0) { $0 + $1.1.readyToPayMinor }
                            let familyThisWeek = allSummaries.reduce(0) { $0 + $1.1.thisWeekMinor }
                            Section("Family overview") {
                                ForEach(allSummaries, id: \.0.id) { person, personSummary in
                                    Button {
                                        selectedMember = person.id
                                    } label: {
                                        HStack {
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text(person.displayName)
                                                    .font(.body.weight(person.id == activeID ? .semibold : .regular))
                                                    .foregroundStyle(.primary)
                                                Text("This week: \(household.money(personSummary.thisWeekMinor))")
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                            }
                                            Spacer()
                                            VStack(alignment: .trailing, spacing: 2) {
                                                Text(household.money(personSummary.readyToPayMinor))
                                                    .font(.subheadline.weight(.semibold))
                                                    .monospacedDigit()
                                                    .foregroundStyle(personSummary.readyToPayMinor > 0 ? Color.accentColor : .secondary)
                                                Text("Ready to pay")
                                                    .font(.caption2)
                                                    .foregroundStyle(.secondary)
                                            }
                                            if person.id == activeID {
                                                Image(systemName: "checkmark.circle.fill")
                                                    .foregroundStyle(.tint)
                                            }
                                        }
                                    }
                                    .buttonStyle(.plain)
                                }

                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Family total ready to pay")
                                            .font(.subheadline.weight(.semibold))
                                        Text("This week (all members): \(household.money(familyThisWeek))")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text(household.money(familyReadyToPay))
                                        .font(.headline.bold())
                                        .monospacedDigit()
                                        .foregroundStyle(familyReadyToPay > 0 ? Color.accentColor : .secondary)
                                }
                                .padding(.vertical, 2)
                            }
                        } else if isAdmin, let onlyMember = earningMembers.first {
                            Section {
                                LabeledContent("Member", value: onlyMember.displayName)
                            }
                        }

                        Section {
                            let earned = thisWeek?.approvedMinor ?? 0
                            let pending = thisWeek?.pendingMinor ?? 0
                            let deducted = thisWeek?.deductedMinor ?? 0
                            let done = store.submissions.filter { $0.uid == activeID && $0.week == current && $0.status == .approved }.count
                            let pendingCount = thisWeek?.pendingCount ?? 0
                            let activeMemberName = isAdmin
                                ? earningMembers.first(where: { $0.id == activeID })?.displayName
                                : nil
                            RewardHeroCard(
                                theme: themeManager.theme,
                                memberName: activeMemberName,
                                weekLabel: household.weekRangeLabel(for: current),
                                earnedText: household.money(earned),
                                pendingText: household.money(pending),
                                deductedText: deducted > 0 ? household.money(deducted) : nil,
                                approvedCount: done,
                                pendingCount: pendingCount
                            )
                            .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                            .listRowBackground(Color.clear)
                        }

                        if isAdmin && !store.members.filter({ !$0.isAdmin }).isEmpty {
                            let targetName = store.members.first(where: { $0.id == activeID && !$0.isAdmin })?.displayName
                            Section {
                                Button {
                                    showingDeductionSheet = true
                                } label: {
                                    HStack(spacing: 12) {
                                        ZStack {
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .fill(Color.red.opacity(0.14))
                                                .frame(width: 38, height: 38)
                                            Image(systemName: "minus.circle.fill")
                                                .font(.title3)
                                                .foregroundStyle(.red)
                                        }
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text("Record misbehavior deduction")
                                                .font(.body.weight(.semibold))
                                                .foregroundStyle(.primary)
                                            Text(targetName.map { "Subtract from \($0)’s weekly reward" } ?? "Subtract from a member’s weekly reward")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer(minLength: 4)
                                        Image(systemName: "chevron.right")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.tertiary)
                                    }
                                    .padding(.vertical, 2)
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        Section("This week’s activity") {
                            if currentWeekItems.isEmpty {
                                Text("No chores or deductions recorded this week yet.")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            } else {
                                ForEach(currentWeekItems.prefix(5)) { item in
                                    activityRow(item, weekLocked: false)
                                }
                                if currentWeekItems.count > 5, let activeID {
                                    NavigationLink("See all \(currentWeekItems.count) items this week") {
                                        RewardWeekDetailView(
                                            household: household,
                                            memberUID: activeID,
                                            weekKey: current,
                                            isAdmin: isAdmin
                                        )
                                    }
                                    .font(.subheadline.weight(.medium))
                                }
                            }
                            if isAdmin {
                                NavigationLink {
                                    AdminCompletedChoresView(household: household)
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: "list.bullet.rectangle.portrait")
                                            .foregroundStyle(.tint)
                                        Text("View all family activity")
                                            .font(.subheadline.weight(.medium))
                                    }
                                }
                            }
                        }

                        Section("Accumulated") {
                            LabeledContent("Ready to pay (closed weeks)", value: household.money(summary.readyToPayMinor))
                                .foregroundStyle(summary.readyToPayMinor > 0 ? .primary : .secondary)
                            if summary.awaitingReviewClosedMinor > 0 {
                                LabeledContent("Closed weeks (waiting on review)", value: household.money(summary.awaitingReviewClosedMinor))
                                    .foregroundStyle(.orange)
                            }
                            LabeledContent("This week (in progress)", value: household.money(summary.thisWeekMinor))
                            LabeledContent("Paid to date", value: household.money(summary.paidMinor))
                            LabeledContent("Total earned", value: household.money(summary.totalMinor)).bold()
                        }

                        Section("Previous weeks") {
                            if history.isEmpty { Text("No past rewards yet.").foregroundStyle(.secondary) }
                            ForEach(history) { week in
                                VStack(alignment: .leading, spacing: 10) {
                                    HStack {
                                        Text(household.weekRangeLabel(for: week.week)).font(.headline)
                                        Spacer()
                                        weekChip(for: week)
                                    }
                                    if let paidAt = week.paidAt, let paidMinor = week.paidMinor {
                                        LabeledContent("Paid", value: household.money(paidMinor))
                                        if week.deductedMinor > 0 {
                                            LabeledContent("Deductions applied", value: "-\(household.money(week.deductedMinor))")
                                                .font(.caption)
                                                .foregroundStyle(.red)
                                        }
                                        Text("Marked paid on \(paidAt.formatted(date: .abbreviated, time: .omitted))")
                                            .foregroundStyle(.secondary).font(.caption)
                                        let hasUnpurgedPhotos = store.submissions.contains {
                                            $0.uid == week.uid && $0.week == week.week && !$0.photosPurged
                                        }
                                        if isAdmin && hasUnpurgedPhotos {
                                            Button("Clear saved proof photos", systemImage: "photo.badge.minus") {
                                                confirmingPurgeWeek = week
                                            }
                                            .buttonStyle(.bordered)
                                            .controlSize(.small)
                                            .disabled(operation.busy)
                                        }
                                    } else {
                                        LabeledContent("Net approved balance", value: household.money(week.approvedMinor))
                                        if week.deductedMinor > 0 {
                                            LabeledContent("Deductions", value: "-\(household.money(week.deductedMinor))")
                                                .font(.subheadline)
                                                .foregroundStyle(.red)
                                        }
                                        if week.hasBalanceMismatch {
                                            Label("Locked balance differs from current submissions — cancel and re-check before paying.", systemImage: "exclamationmark.triangle.fill")
                                                .font(.caption)
                                                .foregroundStyle(.orange)
                                        }
                                        if week.payoutId != nil {
                                            if isAdmin {
                                                Text("Pay \(household.money(week.approvedMinor)) outside the app, then mark this week as paid.")
                                                    .font(.footnote).foregroundStyle(.secondary)
                                                ViewThatFits(in: .horizontal) {
                                                    HStack(spacing: 10) {
                                                        Button {
                                                            confirming = PaymentConfirmation(action: .pay, week: week)
                                                        } label: {
                                                            Text("Mark as paid").lineLimit(1).fixedSize(horizontal: true, vertical: false)
                                                        }
                                                        .buttonStyle(.borderedProminent)
                                                        .controlSize(.regular)
                                                        .disabled(operation.busy)

                                                        Button(role: .destructive) {
                                                            confirming = PaymentConfirmation(action: .cancel, week: week)
                                                        } label: {
                                                            Text("Cancel lock").lineLimit(1).fixedSize(horizontal: true, vertical: false)
                                                        }
                                                        .buttonStyle(.bordered)
                                                        .controlSize(.regular)
                                                        .disabled(operation.busy)
                                                    }
                                                    VStack(spacing: 8) {
                                                        Button {
                                                            confirming = PaymentConfirmation(action: .pay, week: week)
                                                        } label: {
                                                            Text("Mark as paid").lineLimit(1).frame(maxWidth: .infinity)
                                                        }
                                                        .buttonStyle(.borderedProminent)
                                                        .disabled(operation.busy)

                                                        Button(role: .destructive) {
                                                            confirming = PaymentConfirmation(action: .cancel, week: week)
                                                        } label: {
                                                            Text("Cancel lock").lineLimit(1).frame(maxWidth: .infinity)
                                                        }
                                                        .buttonStyle(.bordered)
                                                        .disabled(operation.busy)
                                                    }
                                                }
                                            }
                                        } else if week.pendingCount > 0 {
                                            LabeledContent("Waiting on review", value: "\(week.pendingCount) pending · \(household.money(week.pendingMinor))")
                                                .font(.subheadline)
                                                .foregroundStyle(.orange)
                                        } else if isAdmin && week.approvedMinor > 0 {
                                            ViewThatFits(in: .horizontal) {
                                                HStack(spacing: 10) {
                                                    Button {
                                                        confirming = PaymentConfirmation(action: .oneStepPay, week: week)
                                                    } label: {
                                                        Text("Pay \(household.money(week.approvedMinor))").lineLimit(1).fixedSize(horizontal: true, vertical: false)
                                                    }
                                                    .buttonStyle(.borderedProminent)
                                                    .controlSize(.regular)
                                                    .disabled(operation.busy)

                                                    Button {
                                                        confirming = PaymentConfirmation(action: .prepare, week: week)
                                                    } label: {
                                                        Text("Lock first").lineLimit(1).fixedSize(horizontal: true, vertical: false)
                                                    }
                                                    .buttonStyle(.bordered)
                                                    .controlSize(.regular)
                                                    .disabled(operation.busy)
                                                }
                                                VStack(spacing: 8) {
                                                    Button {
                                                        confirming = PaymentConfirmation(action: .oneStepPay, week: week)
                                                    } label: {
                                                        Text("Pay \(household.money(week.approvedMinor))").lineLimit(1).frame(maxWidth: .infinity)
                                                    }
                                                    .buttonStyle(.borderedProminent)
                                                    .disabled(operation.busy)

                                                    Button {
                                                        confirming = PaymentConfirmation(action: .prepare, week: week)
                                                    } label: {
                                                        Text("Lock first").lineLimit(1).frame(maxWidth: .infinity)
                                                    }
                                                    .buttonStyle(.bordered)
                                                    .disabled(operation.busy)
                                                }
                                            }
                                        }
                                    }
                                    let weekItemCount = weeklyActivityItems(uid: week.uid, week: week.week).count
                                    if weekItemCount > 0 {
                                        NavigationLink {
                                            RewardWeekDetailView(
                                                household: household,
                                                memberUID: week.uid,
                                                weekKey: week.week,
                                                isAdmin: isAdmin
                                            )
                                        } label: {
                                            Text("View week breakdown (\(weekItemCount) item\(weekItemCount == 1 ? "" : "s"))")
                                                .font(.caption.weight(.medium))
                                                .foregroundStyle(.tint)
                                        }
                                    }
                                }
                                .padding(.vertical, 4)
                            }
                        }
                    }
                    .themedListBackground(themeManager.theme)
                    .refreshable { await store.refresh() }
                }
            }
        }
        .navigationTitle("Rewards")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Settings", systemImage: "gearshape", action: onOpenSettings)
            }
        }
        .sheet(isPresented: $showingDeductionSheet) {
            NavigationStack {
                RecordDeductionSheet(
                    household: household,
                    initialMemberID: memberID
                )
            }
        }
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
            "Payment error",
            isPresented: Binding(get: { operation.error != nil }, set: { if !$0 { operation.error = nil } })
        ) {
            Button("OK", role: .cancel) { operation.error = nil }
        } message: {
            Text(operation.error ?? "")
        }
        .alert(
            "Clear proof photos for \(confirmingPurgeWeek.map { household.weekRangeLabel(for: $0.week) } ?? "")?",
            isPresented: Binding(get: { confirmingPurgeWeek != nil }, set: { if !$0 { confirmingPurgeWeek = nil } }),
            presenting: confirmingPurgeWeek
        ) { week in
            Button("Clear photos", role: .destructive) {
                operation.run {
                    try await store.purgePaidWeekPhotos(uid: week.uid, week: week.week)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Before and after photos from this paid week will be deleted from iCloud to free space. Reward amounts and payment records stay intact.")
        }
        .alert(confirming?.action.title ?? "Payment", isPresented: Binding(
            get: { confirming != nil }, set: { if !$0 { confirming = nil } }
        ), presenting: confirming) { payment in
            Button(payment.action.confirmLabel, role: payment.action == .cancel ? .destructive : nil) {
                operation.run {
                    switch payment.action {
                    case .oneStepPay:
                        try await store.oneStepPay(
                            uid: payment.week.uid,
                            week: payment.week.week,
                            expectedMinor: payment.week.approvedMinor
                        )
                    case .prepare:
                        try await store.preparePayout(
                            uid: payment.week.uid,
                            week: payment.week.week,
                            expectedMinor: payment.week.approvedMinor
                        )
                    case .pay:
                        guard let payoutId = payment.week.payoutId else {
                            throw AppError.validation("Check the latest prepared payment.")
                        }
                        try await store.pay(
                            uid: payment.week.uid,
                            week: payment.week.week,
                            expectedMinor: payment.week.approvedMinor,
                            payoutId: payoutId
                        )
                    case .cancel:
                        guard let payoutId = payment.week.payoutId else {
                            throw AppError.validation("Check the latest prepared payment.")
                        }
                        try await store.cancelPayout(
                            uid: payment.week.uid,
                            week: payment.week.week,
                            payoutId: payoutId
                        )
                    }
                }
            }
            Button("Go back", role: .cancel) {}
        } message: { payment in
            let amount = household.money(payment.week.approvedMinor)
            let name = store.name(for: payment.week.uid)
            switch payment.action {
            case .oneStepPay:
                Text("Confirm you paid \(amount) to \(name) outside the app. This locks and marks the week as paid permanently.")
            case .prepare:
                Text("Lock \(name)’s week at \(amount) so nothing changes while you pay outside the app.")
            case .pay:
                Text("Confirm you’ve already paid \(amount) to \(name). Their week will stay locked.")
            case .cancel:
                Text("Only cancel if you haven’t paid. Canceling reopens the week for submissions and corrections.")
            }
        }
    }

    private func weeklyActivityItems(uid: String?, week: String) -> [WeekLedgerItem] {
        guard let uid else { return [] }
        let subs = store.submissions
            .filter { $0.uid == uid && $0.week == week }
            .map(WeekLedgerItem.submission)
        let deds = store.deductions
            .filter { $0.uid == uid && $0.week == week }
            .map(WeekLedgerItem.deduction)
        return (subs + deds).sorted { $0.date > $1.date }
    }

    @ViewBuilder
    private func activityRow(_ item: WeekLedgerItem, weekLocked: Bool) -> some View {
        switch item {
        case .submission(let submission):
            NavigationLink {
                SubmissionDetails(household: household, submissionID: submission.id, reviewing: isAdmin)
            } label: {
                SubmissionRow(
                    household: household,
                    submission: submission,
                    memberName: nil
                )
            }
        case .deduction(let deduction):
            DeductionActivityRow(
                household: household,
                deduction: deduction,
                memberName: store.name(for: deduction.uid)
            )
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if isAdmin && !weekLocked {
                    Button("Remove", role: .destructive) {
                        confirmingDeleteDeduction = deduction
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func weekChip(for week: RewardWeek) -> some View {
        let (text, color): (String, Color) = {
            if week.paidAt != nil { return ("Paid", .green) }
            if week.payoutId != nil { return ("Locked", .blue) }
            if week.pendingCount > 0 { return ("Review needed", .orange) }
            if week.approvedMinor == 0 {
                return (week.deductedMinor > 0 ? "Fully deducted" : "No balance", .secondary)
            }
            return ("Ready to pay", .accentColor)
        }()
        Text(text)
            .font(.caption2.weight(.semibold))
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }

    private struct PaymentConfirmation {
        let action: PaymentAction
        let week: RewardWeek
    }

    private enum PaymentAction {
        case oneStepPay
        case prepare
        case pay
        case cancel

        var title: String {
            switch self {
            case .oneStepPay: "Mark week as paid"
            case .prepare: "Lock week for payment"
            case .pay: "Mark as paid"
            case .cancel: "Cancel lock"
            }
        }

        var confirmLabel: String {
            switch self {
            case .oneStepPay, .pay: "Mark as paid"
            case .prepare: "Lock balance"
            case .cancel: "Cancel lock"
            }
        }
    }
}

private enum WeekLedgerItem: Identifiable {
    case submission(Submission)
    case deduction(RewardDeduction)

    var id: String {
        switch self {
        case .submission(let s): "sub-\(s.id)"
        case .deduction(let d): "ded-\(d.id)"
        }
    }

    var date: Date {
        switch self {
        case .submission(let s): s.completedAt
        case .deduction(let d): d.occurredAt
        }
    }
}

private struct RewardWeekDetailView: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    let household: Household
    let memberUID: String
    let weekKey: String
    let isAdmin: Bool
    @State private var confirmingDeleteDeduction: RewardDeduction?
    @State private var operation = OperationStatus()

    var body: some View {
        let weekSummary = store.weeks.first { $0.uid == memberUID && $0.week == weekKey }
        let weekLocked = weekSummary?.payoutId != nil
        let subs = store.submissions.filter { $0.uid == memberUID && $0.week == weekKey }
        let deds = store.deductions.filter { $0.uid == memberUID && $0.week == weekKey }
        let items: [WeekLedgerItem] = (subs.map(WeekLedgerItem.submission) + deds.map(WeekLedgerItem.deduction))
            .sorted { $0.date > $1.date }
        let approvedGross = subs.filter { $0.status == .approved }.reduce(0) { $0 + $1.amountMinor }
        let deductedTotal = deds.reduce(0) { $0 + $1.amountMinor }
        let netTotal = weekSummary?.approvedMinor ?? max(0, approvedGross - deductedTotal)

        List {
            Section("Week summary") {
                if isAdmin {
                    LabeledContent("Member", value: store.name(for: memberUID))
                }
                LabeledContent("Approved chores", value: household.money(approvedGross))
                if deductedTotal > 0 {
                    LabeledContent("Deductions", value: "-\(household.money(deductedTotal))")
                        .foregroundStyle(.red)
                }
                if let paidAt = weekSummary?.paidAt, let paidMinor = weekSummary?.paidMinor {
                    LabeledContent("Paid", value: household.money(paidMinor)).bold()
                    LabeledContent("Paid on", value: paidAt.formatted(date: .abbreviated, time: .omitted))
                } else {
                    LabeledContent("Net weekly balance", value: household.money(netTotal)).bold()
                }
            }

            Section("Activity (\(items.count))") {
                if items.isEmpty {
                    Text("No chores or deductions recorded for this week.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(items) { item in
                        switch item {
                        case .submission(let submission):
                            NavigationLink {
                                SubmissionDetails(household: household, submissionID: submission.id, reviewing: isAdmin)
                            } label: {
                                SubmissionRow(
                                    household: household,
                                    submission: submission,
                                    memberName: nil
                                )
                            }
                        case .deduction(let deduction):
                            DeductionActivityRow(
                                household: household,
                                deduction: deduction,
                                memberName: store.name(for: deduction.uid)
                            )
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                if isAdmin && !weekLocked {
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
        .themedListBackground(themeManager.theme)
        .navigationTitle(household.weekRangeLabel(for: weekKey))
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
            Text("Removing “\(deduction.reason)” restores \(household.money(deduction.amountMinor)) to \(store.name(for: deduction.uid))’s week.")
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

struct RecordDeductionSheet: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    @Environment(\.dismiss) private var dismiss
    let household: Household
    private let initialMemberID: String?
    @State private var selectedUID: String = ""
    @State private var didInitializeSelection = false
    @State private var reason = ""
    @State private var amount = ""
    @State private var occurredAt = Date()
    @State private var draftDeductionID = UUID().uuidString
    @State private var operation = OperationStatus()

    private let quickReasons = [
        "Not listening",
        "Fighting / arguing",
        "Screen time rule broken",
        "Messy room",
        "Disrespectful behavior",
    ]

    private var quickAmountMajors: [Int] {
        switch household.currency.uppercased() {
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

    init(household: Household, initialMemberID: String?) {
        self.household = household
        self.initialMemberID = initialMemberID
    }

    var body: some View {
        let activeMembers = store.members
            .filter { !$0.isAdmin }
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        let selectionValid = activeMembers.contains(where: { $0.id == selectedUID })
        let targetWeekKey = household.week(containing: occurredAt)
        let targetWeek = selectionValid ? store.weeks.first { $0.uid == selectedUID && $0.week == targetWeekKey } : nil
        let weekLocked = targetWeek?.payoutId != nil
        let currentNetMinor = targetWeek?.approvedMinor ?? 0
        let parsedAmountMinor = try? household.minorUnits(amount)
        let projectedNetMinor = parsedAmountMinor.map { max(0, currentNetMinor - $0) }
        let canSave = selectionValid
            && !weekLocked
            && !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && parsedAmountMinor != nil
            && !operation.busy

        Form {
            Section("Who is this for?") {
                Picker("Member", selection: $selectedUID) {
                    if !selectionValid {
                        Text("Select a member").tag("")
                    }
                    ForEach(activeMembers) { person in
                        let memberBalance = store.weeks.first(where: { $0.uid == person.id && $0.week == targetWeekKey })?.approvedMinor ?? 0
                        Text("\(person.displayName) · \(household.money(memberBalance))")
                            .tag(person.id)
                    }
                }
                if !selectedUID.isEmpty && !selectionValid {
                    Label("The previously selected member is no longer eligible. Choose a member above to continue.", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            Section("Reason") {
                TextField("Describe what happened", text: $reason)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(quickReasons, id: \.self) { preset in
                            Button(preset) {
                                reason = preset
                            }
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                reason == preset ? Color.red.opacity(0.16) : Color.secondary.opacity(0.12),
                                in: Capsule()
                            )
                            .foregroundStyle(reason == preset ? .red : .primary)
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
            }

            Section("Amount & week") {
                HStack {
                    Text("-\(household.currency)")
                        .foregroundStyle(.red)
                        .font(.subheadline.weight(.semibold))
                    TextField("Deduction amount (\(household.currency))", text: $amount)
                        .keyboardType(.decimalPad)
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(quickAmountMajors, id: \.self) { major in
                            let formatted = "\(major)"
                            let selected = amount.trimmingCharacters(in: .whitespacesAndNewlines) == formatted
                            Button("-\(major) \(household.currency)") {
                                amount = formatted
                            }
                            .font(.caption.weight(.semibold))
                            .monospacedDigit()
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                selected ? Color.red.opacity(0.18) : Color.secondary.opacity(0.12),
                                in: Capsule()
                            )
                            .foregroundStyle(selected ? .red : .primary)
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 2)
                }
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))

                DatePicker(
                    "Date",
                    selection: $occurredAt,
                    in: household.earliestCompletionDate...max(Date(), household.earliestCompletionDate)
                )
                LabeledContent("Applies to week", value: household.weekRangeLabel(for: targetWeekKey))
            }

            if selectionValid {
                Section("Weekly impact") {
                    if weekLocked {
                        Label("This week is already locked or paid. Deductions can only be added to open weeks.", systemImage: "lock.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    } else {
                        LabeledContent("Current week balance", value: household.money(currentNetMinor))
                        if let parsedAmountMinor, let projectedNetMinor {
                            LabeledContent("This deduction", value: "-\(household.money(parsedAmountMinor))")
                                .foregroundStyle(.red)
                            LabeledContent("New week balance", value: household.money(projectedNetMinor))
                                .bold()
                        }
                    }
                }
            }

            Section {
                Button(role: .destructive) {
                    submitDeduction(uid: selectedUID)
                } label: {
                    let buttonLabel = parsedAmountMinor.map { "Apply deduction (-\(household.money($0)))" } ?? "Apply deduction"
                    Label(buttonLabel, systemImage: "minus.circle.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(!canSave)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                .listRowBackground(Color.clear)
            } footer: {
                Text("Deductions subtract from approved rewards for that week (minimum weekly balance is \(household.money(0))).")
            }

            OperationFeedback(status: operation)
        }
        .themedListBackground(themeManager.theme)
        .navigationTitle("Record deduction")
        .navigationBarTitleDisplayMode(.inline)
        .interactiveDismissDisabled(operation.busy)
        .onAppear {
            guard !didInitializeSelection else { return }
            didInitializeSelection = true
            if let initialMemberID, activeMembers.contains(where: { $0.id == initialMemberID }) {
                selectedUID = initialMemberID
            } else {
                selectedUID = activeMembers.first?.id ?? ""
            }
        }
        .onChange(of: activeMembers.map(\.id)) { _, validIDs in
            if !selectedUID.isEmpty && !validIDs.contains(selectedUID) {
                selectedUID = ""
            }
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }.disabled(operation.busy)
            }
        }
    }

    private func submitDeduction(uid: String) {
        operation.run {
            try await store.addDeduction(
                deductionId: draftDeductionID,
                uid: uid,
                reason: reason,
                amountMinor: try household.minorUnits(amount),
                occurredAt: occurredAt
            )
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            dismiss()
        }
    }
}
