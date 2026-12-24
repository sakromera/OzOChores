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
    @State private var invite = InviteFlow()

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
                let canInvite = store.supportsSharing && store.isOwner
                ContentUnavailableView {
                    Label("No family members yet", systemImage: "person.2")
                } description: {
                    Text(canInvite
                        ? "Invite a family member to track their weekly rewards and payouts here."
                        : "Members’ weekly rewards and payouts show here once the household owner invites them.")
                } actions: {
                    if canInvite {
                        Button("Invite Member", systemImage: "person.badge.plus") { invite.start(store) }
                            .buttonStyle(.borderedProminent)
                            .disabled(invite.operation.busy)
                        if invite.operation.busy { ProgressView() }
                    }
                }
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
                                || $0.owesMinor > 0
                        )
                    }
                    let summary = RewardSummary(weeks: weeks, currentWeek: current)

                    List {
                        if isAdmin && earningMembers.count > 1 {
                            let allSummaries = earningMembers.map { person in
                                (person, RewardSummary(weeks: store.weeks.filter { $0.uid == person.id }, currentWeek: current))
                            }
                            let family = RewardSummary(weeks: store.weeks, currentWeek: current)
                            Section("Whole family") {
                                LabeledContent("To pay this week", value: household.money(family.thisWeekMinor))
                                LabeledContent("Past weeks to pay", value: household.money(family.readyToPayMinor))
                                if family.debtMinor > 0 {
                                    LabeledContent("Members owe", value: household.money(family.debtMinor))
                                        .foregroundStyle(.red)
                                }
                            }
                            Section {
                                Menu {
                                    ForEach(allSummaries, id: \.0.id) { person, personSummary in
                                        Toggle(isOn: Binding(get: { person.id == activeID }, set: { _ in selectedMember = person.id })) {
                                            Text(person.displayName)
                                            Text(memberStatus(personSummary))
                                        }
                                    }
                                } label: {
                                    LabeledContent {
                                        HStack(spacing: 4) {
                                            Text(earningMembers.first { $0.id == activeID }?.displayName ?? "Choose")
                                            Image(systemName: "chevron.up.chevron.down").font(.caption)
                                        }
                                        .foregroundStyle(.tint)
                                    } label: {
                                        Text("Member").foregroundStyle(Color.primary)
                                    }
                                }
                            }
                        } else if isAdmin, let onlyMember = earningMembers.first {
                            Section {
                                LabeledContent("Member", value: onlyMember.displayName)
                            }
                        }

                        Section {
                            let earned = thisWeek?.headlineMinor ?? 0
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
                                carriedText: thisWeek.flatMap { $0.carriedMinor != 0 ? household.signedMoney($0.carriedMinor) : nil },
                                owes: summary.debtMinor > 0,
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
                            if summary.debtMinor > 0 {
                                LabeledContent(isAdmin ? "Owes" : "You owe", value: household.money(-summary.debtMinor))
                                    .foregroundStyle(.red)
                            }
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
                                            value: household.money(week.payoutId != nil && week.earlyPaidMinor == 0 ? week.approvedMinor : week.earnedMinor)
                                        )
                                        CarriedBalanceRows(household: household, week: week)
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
                AdjustmentForm(
                    household: household,
                    isAdmin: true,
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
        .inviteSheets(invite, household: household)
        .alert(
            "Couldn’t open the invite",
            isPresented: Binding(get: { invite.operation.error != nil }, set: { if !$0 { invite.operation.error = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(invite.operation.error ?? "")
        }
        .onChange(of: navigationResetToken) { _, _ in
            invite.reset()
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
            Text(reward.reversalMessage(memberName: store.name(for: reward.uid), household: household))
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

    private func memberStatus(_ summary: RewardSummary) -> String {
        var parts = [summary.debtMinor > 0
            ? "Owes \(household.money(summary.debtMinor))"
            : "This week \(household.money(summary.thisWeekMinor))"]
        if summary.readyToPayMinor > 0 { parts.append("Past weeks \(household.money(summary.readyToPayMinor))") }
        return parts.joined(separator: " · ")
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
            if week.owesMinor > 0 && week.carriesDebt { return ("Below zero", .red) }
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
            if week.owesMinor > 0 && !week.carriesDebt {
                Text("Later changes mean \(household.money(week.owesMinor)) more was paid than earned. It isn’t taken from other weeks.")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }
}

/// What came in from earlier weeks, and what this week leaves the member owing.
private struct CarriedBalanceRows: View {
    let household: Household
    let week: RewardWeek

    var body: some View {
        if week.carriedMinor != 0 {
            LabeledContent("From earlier weeks", value: household.signedMoney(week.carriedMinor))
                .foregroundStyle(week.carriedMinor < 0 ? .red : .green)
        }
        if week.owesMinor > 0 && week.carriesDebt {
            Text("\(household.money(week.owesMinor)) is owed. It comes out of what’s earned next.")
                .font(.caption)
                .foregroundStyle(.red)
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
        let isLockedWithoutEarlyPayment = weekLocked && !hasEarlyPayment
        let netTotal = (isLockedWithoutEarlyPayment ? weekSummary?.approvedMinor : weekSummary?.earnedMinor) ?? 0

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
                        CarriedBalanceRows(household: household, week: weekSummary)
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
