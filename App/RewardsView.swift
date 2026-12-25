import SwiftUI

/// Every child at once, with money that's already due first.
struct PayView: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    let household: Household
    let navigationResetToken: UUID
    @State private var payingWeek: RewardWeek?
    @State private var invite = InviteFlow()

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            list(currentWeek: household.week(containing: context.date))
        }
        .navigationTitle("Pay")
        .navigationBarTitleDisplayMode(.inline)
        .paymentSheet($payingWeek, household: household)
        .inviteSheets(invite, household: household)
        .onChange(of: navigationResetToken) { _, _ in
            invite.reset()
            payingWeek = nil
        }
    }

    private func list(currentWeek: String) -> some View {
        let people = store.rewardMembers
        return List {
            if !people.isEmpty {
                Section { hero(currentWeek: currentWeek).bareListRow() }
            }
            ForEach(people) { person in
                personSection(person, currentWeek: currentWeek)
            }
        }
        .themedListBackground(themeManager.theme)
        .refreshable { await store.refresh() }
        .overlay {
            if people.isEmpty {
                let canInvite = store.supportsSharing && store.isOwner
                ContentUnavailableView {
                    Label("Nobody to pay yet", systemImage: "banknote")
                } description: {
                    Text(canInvite
                        ? "Invite your kids, and what they earn shows up here."
                        : "What the kids earn shows up here once the parent who started the family invites them.")
                } actions: {
                    if canInvite {
                        Button("Invite someone") { invite.start(store) }
                            .filledButton()
                            .disabled(invite.operation.busy)
                        if invite.operation.busy { ProgressView() }
                    }
                }
            }
        }
    }

    private func hero(currentWeek: String) -> some View {
        let family = RewardSummary(weeks: store.weeksToPay, currentWeek: currentWeek)
        let thisWeek = household.money(family.thisWeekMinor)
        let isDue = family.readyToPayMinor > 0
        var details = [isDue ? "This week so far: \(thisWeek)" : "Nothing due from past weeks"]
        if family.awaitingReviewClosedMinor > 0 {
            details.append("\(household.money(family.awaitingReviewClosedMinor)) more once you’ve reviewed")
        }
        if family.debtMinor > 0 { details.append("The kids owe \(household.money(family.debtMinor))") }
        return HeroCard(
            title: isDue ? "Due now from past weeks" : "This week so far",
            amount: isDue ? household.money(family.readyToPayMinor) : thisWeek,
            details: details
        )
    }

    private func personSection(_ person: Member, currentWeek: String) -> some View {
        let weeks = store.weeks(of: person.id)
        let due = weeks.filter { $0.week < currentWeek && $0.isUnsettled }.sorted { $0.week < $1.week }
        return Section {
            NavigationLink {
                MoneyView(household: household, uid: person.id)
            } label: {
                HStack(spacing: 12) {
                    Avatar(uid: person.id)
                    Text(person.displayName).font(.headline)
                    Spacer(minLength: 8)
                    Text("Details").font(.subheadline.weight(.semibold)).foregroundStyle(.tint)
                }
            }

            ForEach(due) { week in
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Due from \(household.weekRangeLabel(for: week.week))")
                        Spacer(minLength: 8)
                        Text(household.money(week.approvedMinor)).monospacedDigit()
                    }
                    .font(.body.weight(.semibold))
                    WeekActions(household: household, week: week) { payingWeek = week }
                }
                .padding(.vertical, 4)
            }
            if due.isEmpty {
                HStack {
                    Text("Nothing due from past weeks").font(.subheadline).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    StatusChip("Paid up", .good)
                }
            }

            if let week = weeks.first(where: { $0.week == currentWeek }) {
                HStack {
                    Text(thisWeekText(week))
                        .font(.subheadline)
                        .foregroundStyle(week.owesMinor > 0 ? Tone.bad.color : .secondary)
                    Spacer(minLength: 8)
                    if week.approvedMinor > 0 && week.payoutId == nil {
                        Button("Pay early") { payingWeek = week }
                            .buttonStyle(.borderless)
                            .font(.subheadline.weight(.semibold))
                            .accessibilityLabel("Pay \(person.displayName) early")
                    }
                }
            }
        }
    }

    private func thisWeekText(_ week: RewardWeek) -> String {
        if week.owesMinor > 0 { return "Owes \(household.money(week.owesMinor)) this week" }
        let left = household.money(week.approvedMinor)
        return week.earlyPaidMinor > 0
            ? "This week: \(left) left, \(household.money(week.earlyPaidMinor)) paid"
            : "This week so far: \(left)"
    }
}

extension MemberPayoutConfig {
    /// "in cash" or "with Venmo"
    var withMethod: String { method == .cash ? "in cash" : "with \(effectiveDisplayName)" }
}

extension RewardWeek {
    /// A week that has ended, but still needs a parent to review, pay or close it.
    var isUnsettled: Bool {
        paidAt == nil && (approvedMinor > 0 || pendingCount > 0 || payoutId != nil || isSettledEarly)
    }
}

private struct PaymentSheet: ViewModifier {
    @EnvironmentObject private var store: ChoresStore
    @Binding var week: RewardWeek?
    let household: Household

    func body(content: Content) -> some View {
        content.sheet(item: $week) { week in
            NavigationStack {
                PayoutHandoffSheet(household: household, week: week, member: store.memberRecord(for: week.uid))
            }
            .environment(\.insideMainTabBar, false)
        }
    }
}

private extension View {
    func paymentSheet(_ week: Binding<RewardWeek?>, household: Household) -> some View {
        modifier(PaymentSheet(week: week, household: household))
    }
}

/// What a parent does next about a week that has ended.
private struct WeekActions: View {
    @EnvironmentObject private var store: ChoresStore
    let household: Household
    let week: RewardWeek
    let pay: () -> Void
    @State private var confirmingClose = false
    @State private var operation = OperationStatus()

    var body: some View {
        let amount = household.money(week.approvedMinor)
        if week.payoutId != nil {
            payButton("Finish paying \(amount)")
            Text("Locked, so nothing changes while you pay.").font(.caption).foregroundStyle(.secondary)
        } else if week.pendingCount > 0 {
            Text("\(week.pendingCount) chore\(week.pendingCount == 1 ? "" : "s") to review before you can pay.")
                .font(.subheadline)
                .foregroundStyle(Tone.waiting.color)
        } else if week.isSettledEarly {
            Button { confirmingClose = true } label: { Text("Close week").frame(maxWidth: .infinity) }
                .buttonStyle(.bordered)
                .disabled(operation.busy)
                .confirmationDialog("Close this week?", isPresented: $confirmingClose, titleVisibility: .visible) {
                    Button("Close week") {
                        operation.run { try await store.oneStepPay(uid: week.uid, week: week.week, expectedMinor: 0) }
                    }
                } message: {
                    Text("\(store.name(for: week.uid)) was already paid everything during the week. Closing it stops further changes.")
                }
            OperationFeedback(status: operation)
        } else if week.approvedMinor > 0 {
            payButton("Pay \(amount)\(method)")
        }
    }

    private var method: String {
        guard FeatureFlags.payoutMethodsEnabled, let config = store.memberRecord(for: week.uid)?.payoutConfig else { return "" }
        return " \(config.withMethod)"
    }

    private func payButton(_ title: String) -> some View {
        Button(action: pay) {
            Text(title).fontWeight(.semibold).frame(maxWidth: .infinity).padding(.vertical, 3)
        }
        .filledButton()
    }
}

/// One person's money. Children see their own, and parents see it as that child's page.
struct MoneyView: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    let household: Household
    let uid: String
    var navigationResetToken: UUID?
    @State private var showingAdjustment = false
    @State private var editingPayout: Member?
    @State private var undoing: ActivityItem?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            list(currentWeek: household.week(containing: context.date))
        }
        .navigationTitle(store.isParent ? store.name(for: uid) : "My money")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showingAdjustment) {
            NavigationStack { AdjustmentForm(household: household, isAdmin: true, initialMemberID: uid) }
                .environment(\.insideMainTabBar, false)
        }
        .sheet(item: $editingPayout) { person in
            NavigationStack {
                MemberPayoutSetupSheet(household: household, targetMember: person, isEditingSelf: !store.isParent)
            }
            .environment(\.insideMainTabBar, false)
        }
        .undoDialogs($undoing, household: household)
        .onChange(of: navigationResetToken) { _, _ in
            showingAdjustment = false
            editingPayout = nil
            undoing = nil
        }
    }

    private func list(currentWeek: String) -> some View {
        let isParent = store.isParent
        let person = store.memberRecord(for: uid)
        let isEarning = store.earningMembers.contains { $0.id == uid }
        let weeks = store.weeks(of: uid)
        let summary = RewardSummary(weeks: weeks, currentWeek: currentWeek)
        let past = weeks.filter {
            $0.week < currentWeek && ($0.paidAt != nil || $0.isUnsettled || $0.hasRecordedActivity || $0.owesMinor > 0)
        }
        return List {
            Section { (isParent ? heroForParent(summary, weeks: weeks, currentWeek: currentWeek) : hero(summary)).bareListRow() }

            if isParent && isEarning {
                Section {
                    Button { showingAdjustment = true } label: {
                        HStack(spacing: 12) {
                            IconTile(symbol: "plusminus")
                            Text("Bonus or deduction").foregroundStyle(.primary)
                        }
                    }
                }
            }

            if isParent {
                let items = store.activity(of: uid, week: currentWeek)
                Section("This week") {
                    if items.isEmpty { Text("Nothing yet this week.").foregroundStyle(.secondary) }
                    ForEach(items.prefix(5)) { ActivityRow(household: household, item: $0, undoing: $undoing) }
                    if items.count > 5 || weeks.contains(where: { $0.week == currentWeek }) {
                        NavigationLink(items.count > 5 ? "See all \(items.count)" : "How it adds up") {
                            RewardWeekDetailView(household: household, memberUID: uid, weekKey: currentWeek)
                        }
                        .font(.subheadline.weight(.medium))
                    }
                }
                if !past.isEmpty {
                    Section("Past weeks") { ForEach(past) { weekLink($0) } }
                }
            } else {
                Section("My weeks") {
                    thisWeekLink(weeks.first { $0.week == currentWeek }, key: currentWeek)
                    ForEach(past) { weekLink($0) }
                }
            }

            if FeatureFlags.payoutMethodsEnabled, let person, isEarning {
                Section(isParent ? "How \(person.displayName) gets paid" : "How I get paid") {
                    Button { editingPayout = person } label: {
                        SplitRow {
                            IconTile(symbol: person.payoutConfig?.method.systemImage ?? "creditcard")
                            VStack(alignment: .leading, spacing: 2) {
                                Text(person.payoutConfig?.effectiveDisplayName ?? "Not chosen yet").font(.body.weight(.semibold))
                                Text(person.payoutConfig == nil
                                    ? PayoutMethodKind.setupPromptSubtitle(for: household.currency)
                                    : person.payoutConfig?.recipientDetail ?? "")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } trailing: {
                            Text(person.payoutConfig == nil ? "Add" : "Change")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.tint)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }

            if summary.totalMinor != 0 || summary.paidMinor != 0 {
                Section("All time") {
                    LabeledContent("Earned", value: household.money(summary.totalMinor))
                    LabeledContent("Paid", value: household.money(summary.paidMinor))
                }
            }

            if let person { RoleSection(household: household, person: person) }
        }
        .themedListBackground(themeManager.theme)
        .refreshable { await store.refresh() }
    }

    private func hero(_ summary: RewardSummary) -> HeroCard {
        let past = summary.readyToPayMinor + summary.awaitingReviewClosedMinor
        var details: [String] = []
        if past > 0 { details.append("\(household.money(past)) from past weeks") }
        if summary.debtMinor > 0 {
            details.append("You owe \(household.money(summary.debtMinor)) this week. It comes out of what you earn next.")
        } else {
            details.append("\(household.money(summary.thisWeekMinor)) this week so far")
        }
        return HeroCard(title: "Still to be paid", amount: household.money(summary.owedMinor), details: details)
    }

    private func heroForParent(_ summary: RewardSummary, weeks: [RewardWeek], currentWeek: String) -> HeroCard {
        let week = weeks.first { $0.week == currentWeek }
        var details: [String] = []
        if let week, week.pendingMinor > 0 { details.append("+ \(household.money(week.pendingMinor)) waiting for you") }
        if summary.thisWeekPaidMinor > 0 { details.append("\(household.money(summary.thisWeekPaidMinor)) already paid") }
        if summary.readyToPayMinor > 0 { details.append("\(household.money(summary.readyToPayMinor)) due from past weeks") }
        return HeroCard(
            title: summary.debtMinor > 0 ? "Owes this week" : "This week so far",
            amount: household.money(summary.thisWeekHeadlineMinor),
            details: details
        )
    }

    private func thisWeekLink(_ week: RewardWeek?, key: String) -> some View {
        let approved = store.submissions.filter { $0.uid == uid && $0.week == key && $0.status == .approved }.count
        let waiting = week?.pendingCount ?? 0
        return NavigationLink {
            RewardWeekDetailView(household: household, memberUID: uid, weekKey: key)
        } label: {
            SplitRow {
                VStack(alignment: .leading, spacing: 3) {
                    Text("This week").font(.body.weight(.semibold))
                    Text("\(household.weekRangeLabel(for: key)) · \(approved) approved\(waiting > 0 ? ", \(waiting) waiting" : "")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } trailing: {
                amount(week?.headlineMinor ?? 0)
            }
        }
    }

    private func weekLink(_ week: RewardWeek) -> some View {
        NavigationLink {
            RewardWeekDetailView(household: household, memberUID: uid, weekKey: week.week)
        } label: {
            SplitRow {
                VStack(alignment: .leading, spacing: 5) {
                    Text(household.weekRangeLabel(for: week.week)).font(.body.weight(.semibold))
                    chip(for: week)
                }
            } trailing: {
                amount(week.paidMinor.map { $0 + week.earlyPaidMinor } ?? week.headlineMinor)
            }
        }
    }

    private func amount(_ minor: Int) -> some View {
        Text(household.money(minor))
            .font(.body.weight(.semibold))
            .monospacedDigit()
            .fixedSize()
            .foregroundStyle(minor < 0 ? Tone.bad.color : .primary)
    }

    private func chip(for week: RewardWeek) -> StatusChip {
        let isParent = store.isParent
        if let paidAt = week.paidAt { return StatusChip("Paid \(paidAt.formatted(.dateTime.month().day()))", .paid) }
        if week.payoutId != nil { return StatusChip(isParent ? "Locked to pay" : "Being paid", .paid, symbol: "lock") }
        if week.pendingCount > 0 { return StatusChip(SubmissionStatus.pending.title(forParent: isParent), .waiting) }
        if week.owesMinor > 0 && week.carriesDebt { return StatusChip("Below zero", .bad, symbol: "minus") }
        if week.approvedMinor > 0 { return StatusChip(isParent ? "Due" : "Waiting to be paid", .waiting) }
        return week.earlyPaidMinor > 0 ? StatusChip("Paid", .paid) : StatusChip("Nothing to pay", .neutral)
    }
}

/// How one week added up, and everything that happened in it.
struct RewardWeekDetailView: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    let household: Household
    let memberUID: String
    let weekKey: String
    @State private var undoing: ActivityItem?
    @State private var payingWeek: RewardWeek?
    @State private var confirmingPurge = false
    @State private var operation = OperationStatus()

    var body: some View {
        Group {
            if store.isParent || memberUID == store.uid {
                list
            } else {
                ContentUnavailableView(
                    "You can’t see this week",
                    systemImage: "lock",
                    description: Text("It belongs to someone else in your family.")
                )
                .themedListBackground(themeManager.theme)
            }
        }
        .navigationTitle(household.weekRangeLabel(for: weekKey))
        .navigationBarTitleDisplayMode(.inline)
        .paymentSheet($payingWeek, household: household)
        .undoDialogs($undoing, household: household)
    }

    private var list: some View {
        let isParent = store.isParent
        let week = store.weeks(of: memberUID).first { $0.week == weekKey }
        let items = store.activity(of: memberUID, week: weekKey)
        let submissions = store.submissions.filter { $0.uid == memberUID && $0.week == weekKey }
        let choresMinor = submissions.filter { $0.status == .approved }.reduce(0) { $0 + $1.amountMinor }

        return List {
            Section {
                if isParent {
                    HStack(spacing: 12) {
                        Avatar(uid: memberUID)
                        Text(store.name(for: memberUID)).font(.headline)
                    }
                }
                LabeledContent("Approved chores", value: household.money(choresMinor))
                if let week { totals(week) }
            }

            if isParent, let week, week.isUnsettled, weekKey < household.week(containing: Date()) {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        WeekActions(household: household, week: week) { payingWeek = week }
                    }
                }
            }

            Section("What happened") {
                if items.isEmpty { Text("Nothing this week.").foregroundStyle(.secondary) }
                ForEach(items) { ActivityRow(household: household, item: $0, undoing: $undoing) }
            }

            if isParent, week?.paidAt != nil, submissions.contains(where: { !$0.photosPurged }) {
                Section {
                    Button("Clear saved photos", role: .destructive) { confirmingPurge = true }
                        .disabled(operation.busy)
                        .confirmationDialog("Clear this week’s photos?", isPresented: $confirmingPurge, titleVisibility: .visible) {
                            Button("Clear photos", role: .destructive) {
                                operation.run { try await store.purgePaidWeekPhotos(uid: memberUID, week: weekKey) }
                            }
                        } message: {
                            Text("The before and after photos are deleted from iCloud. Amounts and payments stay.")
                        }
                    OperationFeedback(status: operation)
                } footer: {
                    Text("This frees up space in iCloud.")
                }
            }
        }
        .themedListBackground(themeManager.theme)
        .refreshable { await store.refresh() }
    }

    @ViewBuilder
    private func totals(_ week: RewardWeek) -> some View {
        let isLocked = week.payoutId != nil && week.earlyPaidMinor == 0
        if week.bonusMinor > 0 { signedRow("Bonuses", week.bonusMinor) }
        if week.totalDeductedMinor > 0 { signedRow("Deductions", -week.totalDeductedMinor) }
        if week.carriedMinor != 0 { signedRow("From earlier weeks", week.carriedMinor) }
        if let paidAt = week.paidAt, let paidMinor = week.paidMinor {
            totalRow("Paid", paidMinor + week.earlyPaidMinor)
            if week.earlyPaidMinor > 0 { LabeledContent("Paid during the week", value: household.money(week.earlyPaidMinor)) }
            Text("Paid on \(paidAt.formatted(date: .abbreviated, time: .omitted))\(week.paidMethod.map { " with \($0.displayName)" } ?? "")")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            totalRow("Total for the week", isLocked ? week.approvedMinor : week.earnedMinor)
            if week.earlyPaidMinor > 0 {
                LabeledContent("Paid during the week", value: household.money(week.earlyPaidMinor))
                totalRow("Left to pay", week.approvedMinor)
            }
            if week.owesMinor > 0 {
                Text(week.carriesDebt
                    ? "\(household.money(week.owesMinor)) is owed. It comes out of what’s earned next."
                    : "Later changes mean \(household.money(week.owesMinor)) more was paid than earned. It isn’t taken from other weeks.")
                    .font(.caption)
                    .foregroundStyle(Tone.waiting.color)
            }
            if week.hasBalanceMismatch {
                Label("The week changed after it was locked. Cancel the lock before you pay.", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(Tone.waiting.color)
            }
        }
    }

    private func totalRow(_ title: String, _ minor: Int) -> some View {
        LabeledContent(title) { Text(household.money(minor)).foregroundStyle(Color.primary) }.bold()
    }

    private func signedRow(_ title: String, _ minor: Int) -> some View {
        LabeledContent(title) {
            Text(household.signedMoney(minor)).foregroundStyle(minor > 0 ? Tone.good.color : Tone.bad.color)
        }
    }
}
