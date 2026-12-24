import SwiftUI

struct RewardsView: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    let household: Household
    let isAdmin: Bool
    @Binding var selectedMember: String?
    var navigationResetToken: UUID = UUID()
    let onOpenSettings: () -> Void
    @State private var confirming: PaymentConfirmation?
    @State private var confirmingMarkPaid: MarkPaidRequest?
    @State private var confirmingPurgeWeek: RewardWeek?
    @State private var confirmingDeleteDeduction: RewardDeduction?
    @State private var confirmingReverseAdHoc: AdHocReward?
    @State private var reversalReason = ""
    @State private var showingAdjustmentSheet = false
    @State private var payoutSetupMember: Member?
    @State private var handoffWeek: RewardWeek?
    @State private var operation = OperationStatus()

    private var rewardMembers: [Member] {
        var result: [Member] = store.members.filter { !$0.isAdmin }
        var seen = Set(result.map(\.id))
        let historyUIDs = Set(
            store.weeks.map(\.uid)
            + store.submissions.map(\.uid)
            + store.deductions.map(\.uid)
            + store.adHocRewards.map(\.uid)
        )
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
                        $0.week < current && (
                            $0.paidAt != nil
                                || $0.approvedMinor > 0
                                || $0.pendingCount > 0
                                || $0.totalDeductedMinor > 0
                                || $0.bonusMinor > 0
                                || $0.hasRecordedActivity
                        )
                    }
                    let summary = RewardSummary(weeks: weeks, currentWeek: current)

                    List {
                        if isAdmin && earningMembers.count > 1 {
                            let allSummaries = earningMembers.map { person in
                                (person, RewardSummary(weeks: store.weeks.filter { $0.uid == person.id }, currentWeek: current))
                            }
                            let familyReadyToPay = allSummaries.reduce(0) { $0 + $1.1.readyToPayMinor }
                            let familyThisWeek = allSummaries.reduce(0) { $0 + $1.1.thisWeekEarnedMinor }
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
                                                Text("This week: \(household.money(personSummary.thisWeekEarnedMinor))"
                                                    + (personSummary.thisWeekPaidMinor > 0 ? " · \(household.money(personSummary.thisWeekPaidMinor)) paid" : ""))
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
                                        .contentShape(Rectangle())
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
                            let earned = thisWeek?.earnedMinor ?? 0
                            let alreadyPaid = thisWeek?.earlyPaidMinor ?? 0
                            let pending = thisWeek?.pendingMinor ?? 0
                            let bonuses = thisWeek?.bonusMinor ?? 0
                            let deducted = thisWeek?.totalDeductedMinor ?? 0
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
                                adHocText: bonuses > 0 ? household.signedMoney(bonuses) : nil,
                                deductedText: deducted > 0 ? household.money(deducted) : nil,
                                paidText: alreadyPaid > 0 ? household.money(alreadyPaid) : nil,
                                approvedCount: done,
                                pendingCount: pendingCount
                            )
                            .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                            .listRowBackground(Color.clear)
                        }

                        if isAdmin, let thisWeek, thisWeek.approvedMinor > 0 {
                            Section {
                                Button {
                                    handoffWeek = thisWeek
                                } label: {
                                    HStack {
                                        Image(systemName: "banknote.fill")
                                        Text("Pay \(household.money(thisWeek.approvedMinor)) now")
                                    }
                                    .font(.headline)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 4)
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(operation.busy)
                                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                                .listRowBackground(Color.clear)
                            } footer: {
                                Text("Pay all or part of it. The week stays open, and only what’s left is due at the end.")
                            }
                        }

                        if FeatureFlags.payoutMethodsEnabled,
                           let activeID, let payoutTarget = store.memberRecord(for: activeID),
                           isAdmin || payoutTarget.id == store.uid {
                            Section {
                                Button {
                                    payoutSetupMember = payoutTarget
                                } label: {
                                    HStack(spacing: 12) {
                                        let config = payoutTarget.payoutConfig
                                        ZStack {
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .fill(Color.accentColor.opacity(0.14))
                                                .frame(width: 38, height: 38)
                                            Image(systemName: config?.method.systemImage ?? "creditcard.and.123")
                                                .font(.title3)
                                                .foregroundStyle(.tint)
                                        }
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(config != nil ? config!.effectiveDisplayName : "Set up payout method")
                                                .font(.body.weight(.semibold))
                                                .foregroundStyle(.primary)
                                            Text(config?.recipientDetail
                                                ?? (config != nil ? config!.method.shortHint : PayoutMethodKind.setupPromptSubtitle(for: household.currency)))
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(2)
                                        }
                                        Spacer(minLength: 4)
                                        Text(config != nil ? "Edit" : "Add")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.tint)
                                        Image(systemName: "chevron.right")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.tertiary)
                                    }
                                    .padding(.vertical, 2)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            } header: {
                                Text(isAdmin ? "\(payoutTarget.displayName)’s payout method" : "My payout method")
                            }
                        }

                        if isAdmin && !store.members.filter({ !$0.isAdmin }).isEmpty {
                            let targetName = store.members.first(where: { $0.id == activeID && !$0.isAdmin })?.displayName
                            Section {
                                Button {
                                    showingAdjustmentSheet = true
                                } label: {
                                    HStack(spacing: 12) {
                                        ZStack {
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .fill(Color.accentColor.opacity(0.14))
                                                .frame(width: 38, height: 38)
                                            Image(systemName: "plusminus.circle.fill")
                                                .font(.title3)
                                                .foregroundStyle(.tint)
                                        }
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text("Bonus or deduction")
                                                .font(.body.weight(.semibold))
                                                .foregroundStyle(.primary)
                                            Text(targetName.map { "Add a bonus or deduction for \($0)" } ?? "Add a bonus or misbehavior deduction")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer(minLength: 4)
                                        Image(systemName: "chevron.right")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.tertiary)
                                    }
                                    .padding(.vertical, 2)
                                    .contentShape(Rectangle())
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
                            LabeledContent("This week (not paid yet)", value: household.money(summary.thisWeekMinor))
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
                                        LabeledContent("Paid", value: household.money(paidMinor + week.earlyPaidMinor))
                                        if week.earlyPaidMinor > 0 {
                                            LabeledContent("Paid during the week", value: household.money(week.earlyPaidMinor))
                                                .font(.caption)
                                                .foregroundStyle(.blue)
                                        }
                                        if week.bonusMinor > 0 {
                                            LabeledContent("Bonuses included", value: household.signedMoney(week.bonusMinor))
                                                .font(.caption)
                                                .foregroundStyle(.green)
                                        }
                                        if week.totalDeductedMinor > 0 {
                                            LabeledContent("Deductions applied", value: "-\(household.money(week.totalDeductedMinor))")
                                                .font(.caption)
                                                .foregroundStyle(.red)
                                        }
                                        let methodPart = week.paidMethod.map { " via \($0.displayName)" } ?? ""
                                        Text("Marked paid\(methodPart) on \(paidAt.formatted(date: .abbreviated, time: .omitted))")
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
                                        let memberConfig = FeatureFlags.payoutMethodsEnabled
                                            ? store.memberRecord(for: week.uid)?.payoutConfig
                                            : nil
                                        let hasGuidedHandoff = memberConfig?.canUseGuidedHandoff == true
                                        LabeledContent(
                                            "Net approved balance",
                                            value: household.money(week.earlyPaidMinor > 0 ? week.earnedMinor : week.approvedMinor)
                                        )
                                        if week.bonusMinor > 0 {
                                            LabeledContent("Bonuses", value: household.signedMoney(week.bonusMinor))
                                                .font(.subheadline)
                                                .foregroundStyle(.green)
                                        }
                                        if week.totalDeductedMinor > 0 {
                                            LabeledContent("Deductions", value: "-\(household.money(week.totalDeductedMinor))")
                                                .font(.subheadline)
                                                .foregroundStyle(.red)
                                        }
                                        EarlyPaymentRows(household: household, week: week)
                                        if week.hasBalanceMismatch {
                                            Label("Locked balance differs from current submissions — cancel and re-check before paying.", systemImage: "exclamationmark.triangle.fill")
                                                .font(.caption)
                                                .foregroundStyle(.orange)
                                        }
                                        if week.payoutId != nil {
                                            if isAdmin {
                                                Text("Pay \(household.money(week.approvedMinor)) outside the app, then mark this week as paid.")
                                                    .font(.footnote).foregroundStyle(.secondary)
                                                if let config = memberConfig, hasGuidedHandoff {
                                                    Button {
                                                        handoffWeek = week
                                                    } label: {
                                                        HStack {
                                                            Image(systemName: config.method.systemImage)
                                                            Text("Send via \(config.effectiveDisplayName)")
                                                        }
                                                        .lineLimit(1)
                                                        .frame(maxWidth: .infinity)
                                                    }
                                                    .buttonStyle(.borderedProminent)
                                                    .disabled(operation.busy || week.hasBalanceMismatch)
                                                }
                                                ViewThatFits(in: .horizontal) {
                                                    HStack(spacing: 10) {
                                                        if hasGuidedHandoff {
                                                            Button {
                                                                confirmingMarkPaid = MarkPaidRequest(week: week, isLockedPayout: true)
                                                            } label: {
                                                                Text("Mark as paid").lineLimit(1).fixedSize(horizontal: true, vertical: false)
                                                            }
                                                            .buttonStyle(.bordered)
                                                            .controlSize(.regular)
                                                            .disabled(operation.busy || week.hasBalanceMismatch)
                                                        } else {
                                                            Button {
                                                                confirmingMarkPaid = MarkPaidRequest(week: week, isLockedPayout: true)
                                                            } label: {
                                                                Text("Mark as paid").lineLimit(1).fixedSize(horizontal: true, vertical: false)
                                                            }
                                                            .buttonStyle(.borderedProminent)
                                                            .controlSize(.regular)
                                                            .disabled(operation.busy || week.hasBalanceMismatch)
                                                        }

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
                                                        if hasGuidedHandoff {
                                                            Button {
                                                                confirmingMarkPaid = MarkPaidRequest(week: week, isLockedPayout: true)
                                                            } label: {
                                                                Text("Mark as paid").lineLimit(1).frame(maxWidth: .infinity)
                                                            }
                                                            .buttonStyle(.bordered)
                                                            .disabled(operation.busy || week.hasBalanceMismatch)
                                                        } else {
                                                            Button {
                                                                confirmingMarkPaid = MarkPaidRequest(week: week, isLockedPayout: true)
                                                            } label: {
                                                                Text("Mark as paid").lineLimit(1).frame(maxWidth: .infinity)
                                                            }
                                                            .buttonStyle(.borderedProminent)
                                                            .disabled(operation.busy || week.hasBalanceMismatch)
                                                        }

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
                                        } else if isAdmin && week.isSettledEarly {
                                            Button {
                                                confirming = PaymentConfirmation(action: .close, week: week)
                                            } label: {
                                                Text("Close week").frame(maxWidth: .infinity)
                                            }
                                            .buttonStyle(.bordered)
                                            .disabled(operation.busy)
                                        } else if isAdmin && week.approvedMinor > 0 {
                                            if let config = memberConfig, hasGuidedHandoff {
                                                Button {
                                                    handoffWeek = week
                                                } label: {
                                                    HStack {
                                                        Image(systemName: config.method.systemImage)
                                                        Text("Send \(household.money(week.approvedMinor)) via \(config.effectiveDisplayName)")
                                                    }
                                                    .lineLimit(1)
                                                    .frame(maxWidth: .infinity)
                                                }
                                                .buttonStyle(.borderedProminent)
                                                .disabled(operation.busy)
                                            }
                                            ViewThatFits(in: .horizontal) {
                                                HStack(spacing: 10) {
                                                    if hasGuidedHandoff {
                                                        Button {
                                                            confirmingMarkPaid = MarkPaidRequest(week: week, isLockedPayout: false)
                                                        } label: {
                                                            Text("Mark as paid").lineLimit(1).fixedSize(horizontal: true, vertical: false)
                                                        }
                                                        .buttonStyle(.bordered)
                                                        .controlSize(.regular)
                                                        .disabled(operation.busy)
                                                    } else {
                                                        Button {
                                                            confirmingMarkPaid = MarkPaidRequest(week: week, isLockedPayout: false)
                                                        } label: {
                                                            Text("Pay \(household.money(week.approvedMinor))").lineLimit(1).fixedSize(horizontal: true, vertical: false)
                                                        }
                                                        .buttonStyle(.borderedProminent)
                                                        .controlSize(.regular)
                                                        .disabled(operation.busy)
                                                    }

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
                                                    if hasGuidedHandoff {
                                                        Button {
                                                            confirmingMarkPaid = MarkPaidRequest(week: week, isLockedPayout: false)
                                                        } label: {
                                                            Text("Mark as paid").lineLimit(1).frame(maxWidth: .infinity)
                                                        }
                                                        .buttonStyle(.bordered)
                                                        .disabled(operation.busy)
                                                    } else {
                                                        Button {
                                                            confirmingMarkPaid = MarkPaidRequest(week: week, isLockedPayout: false)
                                                        } label: {
                                                            Text("Pay \(household.money(week.approvedMinor))").lineLimit(1).frame(maxWidth: .infinity)
                                                        }
                                                        .buttonStyle(.borderedProminent)
                                                        .disabled(operation.busy)
                                                    }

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
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Settings", systemImage: "gearshape", action: onOpenSettings)
            }
        }
        .sheet(isPresented: $showingAdjustmentSheet) {
            NavigationStack {
                RewardAdjustmentSheet(
                    household: household,
                    initialMemberID: memberID
                )
            }
            .environment(\.insideMainTabBar, false)
        }
        .sheet(item: $payoutSetupMember) { person in
            NavigationStack {
                MemberPayoutSetupSheet(
                    household: household,
                    targetMember: person,
                    isEditingSelf: !isAdmin && person.id == store.uid
                )
            }
            .environment(\.insideMainTabBar, false)
            .environmentObject(store)
        }
        .sheet(item: $handoffWeek) { week in
            NavigationStack {
                PayoutHandoffSheet(
                    household: household,
                    week: week,
                    member: store.memberRecord(for: week.uid)
                )
            }
            .environment(\.insideMainTabBar, false)
            .environmentObject(store)
        }
        .sheet(item: $confirmingMarkPaid) { request in
            NavigationStack {
                ConfirmMarkPaidSheet(
                    household: household,
                    week: request.week,
                    member: store.memberRecord(for: request.week.uid),
                    isLockedPayout: request.isLockedPayout
                )
            }
            .environment(\.insideMainTabBar, false)
            .environmentObject(store)
        }
        .onChange(of: navigationResetToken) { _, _ in
            showingAdjustmentSheet = false
            payoutSetupMember = nil
            handoffWeek = nil
            confirmingMarkPaid = nil
            confirming = nil
            confirmingPurgeWeek = nil
            confirmingDeleteDeduction = nil
            confirmingReverseAdHoc = nil
            operation.error = nil
        }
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
            Text("Reversing “\(reward.reason)” (\(household.signedMoney(reward.amountMinor))) records a reversal in \(store.name(for: reward.uid))’s history so both entries remain visible.")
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
                    case .prepare:
                        try await store.preparePayout(
                            uid: payment.week.uid,
                            week: payment.week.week,
                            expectedMinor: payment.week.approvedMinor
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
                    case .close:
                        try await store.oneStepPay(uid: payment.week.uid, week: payment.week.week, expectedMinor: 0)
                    }
                }
            }
            Button("Go back", role: .cancel) {}
        } message: { payment in
            let amount = household.money(payment.week.approvedMinor)
            let name = store.name(for: payment.week.uid)
            switch payment.action {
            case .prepare:
                Text("Lock \(name)’s week at \(amount) so nothing changes while you pay outside the app.")
            case .cancel:
                Text("Only cancel if you haven’t paid. Canceling reopens the week for submissions and corrections.")
            case .close:
                Text("\(name) was already paid everything during the week. Closing it stops further changes and lets you clear its photos.")
            }
        }
    }

    private func weeklyActivityItems(uid: String?, week: String) -> [WeekLedgerItem] {
        guard let uid else { return [] }
        let subs = store.submissions
            .filter { $0.uid == uid && $0.week == week }
            .map(WeekLedgerItem.submission)
        let adHoc = store.adHocRewards
            .filter { $0.uid == uid && $0.week == week }
            .flatMap { reward -> [WeekLedgerItem] in
                var rows: [WeekLedgerItem] = [.adHocReward(reward)]
                if reward.isReversed { rows.append(.adHocReversal(reward)) }
                return rows
            }
        let deds = store.deductions
            .filter { $0.uid == uid && $0.week == week }
            .map(WeekLedgerItem.deduction)
        return (subs + adHoc + deds).sorted { $0.date > $1.date }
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
                    memberName: nil,
                    shortTaskFlagText: isAdmin ? store.shortTaskFlagText(for: submission) : nil
                )
            }
        case .adHocReward(let reward):
            AdHocRewardActivityRow(
                household: household,
                reward: reward,
                memberName: nil,
                givenByName: reward.createdByUid.isEmpty ? nil : store.name(for: reward.createdByUid)
            )
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if isAdmin && !weekLocked && !reward.isReversed {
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
                memberName: nil,
                reversedByName: reward.reversedByUid.map { store.name(for: $0) }
            )
        case .deduction(let deduction):
            DeductionActivityRow(
                household: household,
                deduction: deduction,
                memberName: store.name(for: deduction.uid)
            )
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if isAdmin && !weekLocked {
                    Button(deduction.isPayment ? "Undo" : "Remove", role: .destructive) {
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
                if week.earlyPaidMinor > 0 { return ("Paid", .green) }
                return (week.totalDeductedMinor > 0 ? "Fully deducted" : "No balance", .secondary)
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

    private struct MarkPaidRequest: Identifiable {
        let week: RewardWeek
        let isLockedPayout: Bool
        var id: String { "\(week.id)-\(isLockedPayout)" }
    }

    private struct PaymentConfirmation {
        let action: PaymentAction
        let week: RewardWeek
    }

    private enum PaymentAction {
        case prepare
        case cancel
        case close

        var title: String {
            switch self {
            case .prepare: "Lock week for payment"
            case .cancel: "Cancel lock"
            case .close: "Close this week?"
            }
        }

        var confirmLabel: String {
            switch self {
            case .prepare: "Lock balance"
            case .cancel: "Cancel lock"
            case .close: "Close week"
            }
        }
    }
}

/// What was handed over while the week was open, and what that leaves to pay.
private struct EarlyPaymentRows: View {
    let household: Household
    let week: RewardWeek

    var body: some View {
        if week.earlyPaidMinor > 0 {
            LabeledContent("Paid during the week", value: household.money(week.earlyPaidMinor))
                .foregroundStyle(.blue)
            LabeledContent("Left to pay", value: household.money(week.approvedMinor)).bold()
            if week.overpaidMinor > 0 {
                Text("Later changes mean \(household.money(week.overpaidMinor)) more was paid than earned. It isn’t taken from other weeks.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }
}

private enum WeekLedgerItem: Identifiable {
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

    var date: Date {
        switch self {
        case .submission(let s): s.completedAt
        case .adHocReward(let r): r.occurredAt
        case .adHocReversal(let r): r.reversedAt ?? r.occurredAt
        case .deduction(let d): d.occurredAt
        }
    }
}

struct RewardWeekDetailView: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    let household: Household
    let memberUID: String
    let weekKey: String
    let isAdmin: Bool
    @State private var confirmingDeleteDeduction: RewardDeduction?
    @State private var confirmingReverseAdHoc: AdHocReward?
    @State private var reversalReason = ""
    @State private var operation = OperationStatus()

    var body: some View {
        let liveIsAdmin = isAdmin && (store.isOwner || store.memberRecord(for: store.uid ?? "")?.isAdmin == true)
        let canViewMember = liveIsAdmin || memberUID == store.uid

        Group {
            if !canViewMember {
                ContentUnavailableView(
                    "Rewards unavailable",
                    systemImage: "lock",
                    description: Text("You don’t have access to view this member’s rewards.")
                )
                .themedListBackground(themeManager.theme)
                .navigationTitle(household.weekRangeLabel(for: weekKey))
                .navigationBarTitleDisplayMode(.inline)
            } else {
                detailList(effectiveIsAdmin: liveIsAdmin)
            }
        }
    }

    @ViewBuilder
    private func detailList(effectiveIsAdmin: Bool) -> some View {
        let weekSummary = store.weeks.first { $0.uid == memberUID && $0.week == weekKey }
        let weekLocked = weekSummary?.payoutId != nil
        let subs = store.submissions.filter { $0.uid == memberUID && $0.week == weekKey }
        let adHoc = store.adHocRewards.filter { $0.uid == memberUID && $0.week == weekKey }
        let deds = store.deductions.filter { $0.uid == memberUID && $0.week == weekKey }
        let adHocItems: [WeekLedgerItem] = adHoc.flatMap { reward -> [WeekLedgerItem] in
            var rows: [WeekLedgerItem] = [.adHocReward(reward)]
            if reward.isReversed { rows.append(.adHocReversal(reward)) }
            return rows
        }
        let items: [WeekLedgerItem] = (subs.map(WeekLedgerItem.submission) + adHocItems + deds.map(WeekLedgerItem.deduction))
            .sorted { $0.date > $1.date }
        let approvedGross = subs.filter { $0.status == .approved }.reduce(0) { $0 + $1.amountMinor }
        let bonusTotal = adHoc.filter { !$0.isReversed && $0.amountMinor > 0 }.reduce(0) { $0 + $1.amountMinor }
        let negativeAdHocTotal = adHoc.filter { !$0.isReversed && $0.amountMinor < 0 }.reduce(0) { $0 + (-$1.amountMinor) }
        let deductedTotal = deds.filter { !$0.isPayment }.reduce(0) { $0 + $1.amountMinor } + negativeAdHocTotal
        let hasEarlyPayment = (weekSummary?.earlyPaidMinor ?? 0) > 0
        let netTotal = (hasEarlyPayment ? weekSummary?.earnedMinor : weekSummary?.approvedMinor)
            ?? max(0, approvedGross + bonusTotal - deductedTotal)

        List {
            Section("Week summary") {
                if effectiveIsAdmin {
                    LabeledContent("Member", value: store.name(for: memberUID))
                }
                LabeledContent("Approved chores", value: household.money(approvedGross))
                if bonusTotal > 0 {
                    LabeledContent("Bonuses", value: household.signedMoney(bonusTotal))
                        .foregroundStyle(.green)
                }
                if deductedTotal > 0 {
                    LabeledContent("Deductions", value: "-\(household.money(deductedTotal))")
                        .foregroundStyle(.red)
                }
                if let weekSummary, let paidAt = weekSummary.paidAt, let paidMinor = weekSummary.paidMinor {
                    LabeledContent("Paid", value: household.money(paidMinor + weekSummary.earlyPaidMinor)).bold()
                    if hasEarlyPayment {
                        LabeledContent("Paid during the week", value: household.money(weekSummary.earlyPaidMinor))
                            .foregroundStyle(.blue)
                    }
                    if let method = weekSummary.paidMethod {
                        LabeledContent("Method", value: method.displayName)
                    }
                    LabeledContent("Paid on", value: paidAt.formatted(date: .abbreviated, time: .omitted))
                } else {
                    LabeledContent("Net weekly balance", value: household.money(netTotal)).bold()
                    if let weekSummary {
                        EarlyPaymentRows(household: household, week: weekSummary)
                    }
                }
            }

            Section("Activity (\(items.count))") {
                if items.isEmpty {
                    Text("No chores, ad-hoc rewards, or deductions recorded for this week.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(items) { item in
                        switch item {
                        case .submission(let submission):
                            NavigationLink {
                                SubmissionDetails(household: household, submissionID: submission.id, reviewing: effectiveIsAdmin)
                            } label: {
                                SubmissionRow(
                                    household: household,
                                    submission: submission,
                                    memberName: nil,
                                    shortTaskFlagText: effectiveIsAdmin ? store.shortTaskFlagText(for: submission) : nil
                                )
                            }
                        case .adHocReward(let reward):
                            AdHocRewardActivityRow(
                                household: household,
                                reward: reward,
                                memberName: nil,
                                givenByName: reward.createdByUid.isEmpty ? nil : store.name(for: reward.createdByUid)
                            )
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                if effectiveIsAdmin && !weekLocked && !reward.isReversed {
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
                                memberName: nil,
                                reversedByName: reward.reversedByUid.map { store.name(for: $0) }
                            )
                        case .deduction(let deduction):
                            DeductionActivityRow(
                                household: household,
                                deduction: deduction,
                                memberName: store.name(for: deduction.uid)
                            )
                            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                if effectiveIsAdmin && !weekLocked {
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
        .themedListBackground(themeManager.theme)
        .navigationTitle(household.weekRangeLabel(for: weekKey))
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
            Text("Reversing “\(reward.reason)” (\(household.signedMoney(reward.amountMinor))) records a reversal in \(store.name(for: reward.uid))’s history so both entries remain visible.")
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

/// Unified admin sheet for both ad-hoc bonuses (+) and misbehavior deductions (-).
struct RewardAdjustmentSheet: View {
    private enum Direction: String, CaseIterable, Identifiable {
        case bonus = "+ Bonus"
        case deduction = "− Deduction"
        var id: String { rawValue }
    }

    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    @Environment(\.dismiss) private var dismiss
    let household: Household
    private let initialMemberID: String?
    @State private var selectedUID: String = ""
    @State private var didInitializeSelection = false
    @State private var direction: Direction = .bonus
    @State private var reason = ""
    @State private var amount = ""
    @State private var occurredAt = Date()
    @State private var draftRewardID = UUID().uuidString
    @State private var operation = OperationStatus()

    private let bonusQuickReasons = [
        "Extra helpful",
        "Great attitude",
        "Thank you",
        "Balance correction",
        "Above and beyond",
    ]

    private let deductionQuickReasons = [
        "Not listening",
        "Fighting / arguing",
        "Screen time rule broken",
        "Messy room",
        "Disrespectful behavior",
    ]

    private var quickReasons: [String] {
        direction == .bonus ? bonusQuickReasons : deductionQuickReasons
    }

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

    private func parseEnteredSignedMinor() throws -> Int {
        let trimmed = amount.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw AppError.validation("Enter a reward or deduction amount.")
        }
        if trimmed.hasPrefix("-") || trimmed.hasPrefix("\u{2212}") || trimmed.hasPrefix("+") {
            return try household.signedMinorUnits(trimmed)
        }
        let magnitude = try household.minorUnits(trimmed)
        return direction == .bonus ? magnitude : -magnitude
    }

    private func parsedSignedMinor() -> Int? {
        try? parseEnteredSignedMinor()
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
        let rawWeekNet: Int = {
            guard selectionValid else { return 0 }
            let approvedSubs = store.submissions
                .filter { $0.uid == selectedUID && $0.week == targetWeekKey && $0.status == .approved }
                .reduce(0) { $0 + $1.amountMinor }
            let activeAdHoc = store.adHocRewards
                .filter { $0.uid == selectedUID && $0.week == targetWeekKey && !$0.isReversed }
                .reduce(0) { $0 + $1.amountMinor }
            let deds = store.deductions
                .filter { $0.uid == selectedUID && $0.week == targetWeekKey }
                .reduce(0) { $0 + $1.amountMinor }
            return approvedSubs + activeAdHoc - deds
        }()
        let signedMinor = parsedSignedMinor()
        let projectedNetMinor = signedMinor.map { max(0, rawWeekNet + $0) }
        let isPositive = (signedMinor ?? (direction == .bonus ? 1 : -1)) >= 0
        let accentColor: Color = isPositive ? .green : .red
        let trimmedAmount = amount.trimmingCharacters(in: .whitespacesAndNewlines)
        let amountHint: String? = {
            if trimmedAmount.isEmpty { return nil }
            if signedMinor == nil {
                return "Enter a valid non-zero amount for \(household.currency)."
            }
            return nil
        }()
        let canSave = selectionValid
            && !weekLocked
            && !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && signedMinor != nil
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
                    Label("The previously selected member is no longer eligible. Choose an active member above.", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            Section("Type & amount") {
                Picker("Adjustment type", selection: $direction) {
                    ForEach(Direction.allCases) { option in
                        Text(option.rawValue).tag(option)
                    }
                }
                .pickerStyle(.segmented)

                HStack {
                    Text("\(isPositive ? "+" : "-")\(household.currency)")
                        .foregroundStyle(accentColor)
                        .font(.subheadline.weight(.semibold))
                    TextField(
                        isPositive ? "Bonus amount (\(household.currency))" : "Deduction amount (\(household.currency))",
                        text: $amount
                    )
                    .keyboardType(.decimalPad)
                }

                if let amountHint {
                    Text(amountHint)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                WrappingChipLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                    ForEach(quickAmountMajors, id: \.self) { major in
                        let formatted = "\(major)"
                        let selected = trimmedAmount == formatted
                        let prefix = isPositive ? "+" : "-"
                        Button("\(prefix)\(major) \(household.currency)") {
                            amount = formatted
                        }
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            selected ? accentColor.opacity(0.18) : Color.secondary.opacity(0.12),
                            in: Capsule()
                        )
                        .foregroundStyle(selected ? accentColor : .primary)
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 2)
            }

            Section("Reason & week") {
                TextField(
                    isPositive ? "Reason (e.g. Helped carry groceries)" : "Reason (e.g. Screen time rule broken)",
                    text: $reason
                )
                WrappingChipLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                    ForEach(quickReasons, id: \.self) { preset in
                        Button(preset) {
                            reason = preset
                        }
                        .font(.caption.weight(.medium))
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            reason == preset ? accentColor.opacity(0.16) : Color.secondary.opacity(0.12),
                            in: Capsule()
                        )
                        .foregroundStyle(reason == preset ? accentColor : .primary)
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 2)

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
                        Label("This week is already locked or paid. Bonuses and deductions can only be added to open weeks.", systemImage: "lock.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    } else {
                        LabeledContent("Current week balance", value: household.money(currentNetMinor))
                        if let signedMinor, let projectedNetMinor {
                            LabeledContent(
                                signedMinor >= 0 ? "This bonus" : "This deduction",
                                value: household.signedMoney(signedMinor)
                            )
                            .foregroundStyle(signedMinor >= 0 ? .green : .red)
                            LabeledContent("New week balance", value: household.money(projectedNetMinor))
                                .bold()
                            if let paid = targetWeek?.earlyPaidMinor, paid > 0, rawWeekNet + signedMinor < 0 {
                                Text("\(household.money(paid)) was already paid this week, so only what’s left can be deducted.")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            }
                        }
                    }
                }
            }

            Section {
                let missingReason = reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                if !canSave && !operation.busy {
                    let hint: String = {
                        if !selectionValid { return "Select a family member." }
                        if weekLocked { return "This week is already locked or paid." }
                        if missingReason && signedMinor == nil { return "Enter a non-zero amount and a short reason." }
                        if signedMinor == nil { return "Enter a valid non-zero amount." }
                        return "Enter a short reason."
                    }()
                    Label(hint, systemImage: "info.circle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Button(role: isPositive ? nil : .destructive) {
                    submitAdjustment(uid: selectedUID)
                } label: {
                    let buttonLabel: String = {
                        if let signedMinor {
                            return signedMinor >= 0
                                ? "Add bonus (\(household.signedMoney(signedMinor)))"
                                : "Apply deduction (\(household.signedMoney(signedMinor)))"
                        }
                        return isPositive ? "Add bonus" : "Apply deduction"
                    }()
                    Label(buttonLabel, systemImage: isPositive ? "gift.fill" : "minus.circle.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.borderedProminent)
                .tint(accentColor)
                .disabled(!canSave)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                .listRowBackground(Color.clear)
            } footer: {
                Text("Recorded separately from chores (minimum weekly balance is \(household.money(0))). Swipe left in an open week to reverse while keeping both entries in history.")
            }

            OperationFeedback(status: operation)
        }
        .themedListBackground(themeManager.theme)
        .keyboardDoneToolbar()
        .navigationTitle("Bonus or deduction")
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
        .onChange(of: direction) { oldDirection, _ in
            let oldPresets = oldDirection == .bonus ? bonusQuickReasons : deductionQuickReasons
            if oldPresets.contains(reason) {
                reason = ""
            }
            let trimmed = amount.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("+") || trimmed.hasPrefix("-") || trimmed.hasPrefix("\u{2212}") {
                let remainder = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
                if !remainder.hasPrefix("+") && !remainder.hasPrefix("-") && !remainder.hasPrefix("\u{2212}") {
                    amount = remainder
                }
            }
        }
        .onChange(of: amount) { _, newValue in
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let first = trimmed.first, first == "-" || first == "\u{2212}" || first == "+" else { return }
            let remainder = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
            // Never strip multiple/conflicting signs like "+-5"; leave them intact so validation rejects them explicitly.
            guard !remainder.hasPrefix("+"), !remainder.hasPrefix("-"), !remainder.hasPrefix("\u{2212}") else { return }
            direction = (first == "+") ? .bonus : .deduction
            amount = remainder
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

    private func submitAdjustment(uid: String) {
        operation.run {
            let signed = try parseEnteredSignedMinor()
            try await store.addAdHocReward(
                rewardId: draftRewardID,
                uid: uid,
                reason: reason,
                amountMinor: signed,
                occurredAt: occurredAt
            )
            UINotificationFeedbackGenerator().notificationOccurred(signed >= 0 ? .success : .warning)
            dismiss()
        }
    }
}
