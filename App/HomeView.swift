import CloudKit
import SwiftUI

enum MainTab: Hashable {
    case home
    case chores
    case rewards
}

struct HomeView: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    let household: Household
    let member: Member
    @Binding var selectedTab: MainTab
    @Binding var selectedRewardMemberID: String?
    var navigationResetToken: UUID = UUID()
    let onOpenSettings: () -> Void

    @State private var addingChore = false
    @State private var showingMarketplace = false
    @State private var showingAdjustmentSheet = false
    @State private var inviteOperation = OperationStatus()
    @State private var linkInviteSession: LinkInviteSession?
    @State private var shareSession: ShareSession?
    @State private var pendingOpenManageSharing = false
    @State private var activeInviteToken = UUID()

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let currentWeek = household.week(containing: context.date)
            if member.isAdmin {
                adminBody(currentWeek: currentWeek, now: context.date)
            } else {
                memberBody(currentWeek: currentWeek, now: context.date)
            }
        }
        .navigationTitle(household.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Settings", systemImage: "gearshape", action: onOpenSettings)
            }
        }
        .sheet(isPresented: $addingChore) {
            NavigationStack { ChoreEditor(household: household, chore: nil) }
                .environment(\.insideMainTabBar, false)
        }
        .sheet(isPresented: $showingMarketplace) {
            ChoreMarketplaceView(household: household) {
                selectedTab = .chores
            }
            .environment(\.insideMainTabBar, false)
            .environmentObject(store)
        }
        .sheet(isPresented: $showingAdjustmentSheet) {
            NavigationStack {
                AdjustmentForm(
                    household: household,
                    isAdmin: member.isAdmin,
                    initialMemberID: member.isAdmin ? selectedRewardMemberID : nil
                )
            }
            .environment(\.insideMainTabBar, false)
        }
        .sheet(item: $linkInviteSession, onDismiss: {
            if pendingOpenManageSharing {
                pendingOpenManageSharing = false
                let inviteToken = activeInviteToken
                inviteOperation.run {
                    let (share, container) = try await store.fetchOrCreateShare()
                    guard activeInviteToken == inviteToken else { return }
                    shareSession = ShareSession(share: share, container: container)
                }
            }
        }) { invite in
            AdminInviteSheet(
                household: household,
                shareURL: invite.url,
                onManageSharing: {
                    pendingOpenManageSharing = true
                }
            )
            .environmentObject(store)
        }
        .sheet(item: $shareSession) { session in
            CloudSharingSheet(
                share: session.share,
                container: session.container,
                householdName: household.name,
                onSaved: {
                    Task { await store.refresh() }
                },
                onError: { error in
                    inviteOperation.error = "Could not save iCloud invitation: \(error.localizedDescription)"
                }
            )
        }
        .onChange(of: navigationResetToken) { _, _ in
            activeInviteToken = UUID()
            addingChore = false
            showingMarketplace = false
            showingAdjustmentSheet = false
            linkInviteSession = nil
            shareSession = nil
            pendingOpenManageSharing = false
            inviteOperation.error = nil
        }
    }

    // MARK: - Admin Home

    private var activeEarningMembers: [Member] {
        store.members
            .filter { !$0.isAdmin }
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
    }

    private var rewardMembersForAdmin: [Member] {
        var result = activeEarningMembers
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

    @ViewBuilder
    private func adminBody(currentWeek: String, now: Date) -> some View {
        let pendingSubmissions = store.submissions.filter { $0.status == .pending }
        let pendingIncidents = store.incidents.filter { $0.status == .pending }
        let pendingReviewCount = store.pendingReviewCount
        let earningMembers = rewardMembersForAdmin
        let memberSummaries = earningMembers.map { person -> (Member, RewardSummary, RewardWeek?) in
            let personWeeks = store.weeks.filter { $0.uid == person.id }
            let summary = RewardSummary(weeks: personWeeks, currentWeek: currentWeek)
            let thisWeek = personWeeks.first { $0.week == currentWeek }
            return (person, summary, thisWeek)
        }
        // What one member owes doesn't lower what the others are paid, so it's shown on its own.
        let family = RewardSummary(weeks: store.weeks, currentWeek: currentWeek)
        let recentItems = recentFamilyActivity()

        List {
            if pendingReviewCount > 0 {
                Section {
                    ForEach(pendingIncidents) { incident in
                        NavigationLink {
                            IncidentDetails(household: household, incidentID: incident.id)
                        } label: {
                            IncidentRow(household: household, incident: incident)
                        }
                    }
                    ForEach(pendingSubmissions.prefix(5)) { submission in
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
                    }
                    if pendingSubmissions.count > 5 {
                        NavigationLink("See all \(pendingSubmissions.count) pending chores") {
                            SubmissionList(household: household, reviewing: true)
                        }
                        .font(.subheadline.weight(.medium))
                    }
                } header: {
                    HStack(spacing: 6) {
                        Text("Needs review (\(pendingReviewCount))")
                    }
                }
            }

            Section {
                Button {
                    selectedTab = .rewards
                } label: {
                    AdminPulseCard(
                        theme: themeManager.theme,
                        weekLabel: household.weekRangeLabel(for: currentWeek),
                        toPayText: household.money(family.thisWeekMinor),
                        paidText: family.thisWeekPaidMinor > 0 ? household.money(family.thisWeekPaidMinor) : nil,
                        pastWeeksText: family.readyToPayMinor > 0 ? household.money(family.readyToPayMinor) : nil,
                        pendingCount: pendingReviewCount,
                        debtText: family.debtMinor > 0 ? household.money(family.debtMinor) : nil
                    )
                }
                .buttonStyle(.plain)
                .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                .listRowBackground(Color.clear)
            }

            if activeEarningMembers.isEmpty && store.supportsSharing && store.isOwner {
                Section {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(Color.accentColor.opacity(0.15))
                                    .frame(width: 38, height: 38)
                                Image(systemName: "person.badge.plus")
                                    .foregroundStyle(.tint)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Invite your family")
                                    .font(.headline)
                                Text("Tap two iPhones together or scan a QR code so members can submit chores.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Button {
                            launchInviteSheet()
                        } label: {
                            Label("Tap phones to invite", systemImage: "iphone.radiowaves.left.and.right")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(inviteOperation.busy)
                        OperationFeedback(status: inviteOperation)
                    }
                    .padding(.vertical, 4)
                }
            }

            Section("Quick actions") {
                LazyVGrid(
                    columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                    spacing: 10
                ) {
                    QuickActionTile(
                        title: "Add Chore",
                        subtitle: "Custom reward",
                        systemImage: "plus.circle.fill",
                        tint: themeManager.theme.accent
                    ) {
                        addingChore = true
                    }

                    if !activeEarningMembers.isEmpty {
                        QuickActionTile(
                            title: "Bonus / Deduction",
                            subtitle: "Reward or penalty",
                            systemImage: "plusminus.circle.fill",
                            tint: themeManager.theme.positive
                        ) {
                            showingAdjustmentSheet = true
                        }
                    } else {
                        QuickActionTile(
                            title: "Settings",
                            subtitle: "Theme & alerts",
                            systemImage: "gearshape.fill",
                            tint: .gray
                        ) {
                            onOpenSettings()
                        }
                    }

                    QuickActionTile(
                        title: "Marketplace",
                        subtitle: "\(ChoreMarketplaceCatalog.all.count) chore ideas",
                        systemImage: "storefront.fill",
                        tint: themeManager.theme.rewardGold
                    ) {
                        showingMarketplace = true
                    }

                    if store.supportsSharing && store.isOwner {
                        QuickActionTile(
                            title: "Invite Member",
                            subtitle: "Tap phones or QR",
                            systemImage: "iphone.radiowaves.left.and.right",
                            tint: themeManager.theme.secondaryAccent,
                            disabled: inviteOperation.busy
                        ) {
                            launchInviteSheet()
                        }
                    } else {
                        QuickActionTile(
                            title: "Chores Catalog",
                            subtitle: "\(store.chores.count) active",
                            systemImage: "checklist",
                            tint: themeManager.theme.positive
                        ) {
                            selectedTab = .chores
                        }
                    }
                }
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                .listRowBackground(Color.clear)

                if inviteOperation.error != nil {
                    OperationFeedback(status: inviteOperation)
                }
            }

            if !memberSummaries.isEmpty {
                Section("Family this week") {
                    ForEach(memberSummaries, id: \.0.id) { person, summary, thisWeek in
                        Button {
                            selectedRewardMemberID = person.id
                            selectedTab = .rewards
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(person.displayName)
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text(adminMemberSubtitle(uid: person.id, currentWeek: currentWeek, thisWeek: thisWeek))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                VStack(alignment: .trailing, spacing: 2) {
                                    Text(household.money(summary.thisWeekHeadlineMinor))
                                        .font(.subheadline.weight(.semibold))
                                        .monospacedDigit()
                                        .foregroundStyle(summary.debtMinor > 0 ? Color.red : .primary)
                                    if summary.readyToPayMinor > 0 {
                                        Text("Ready: \(household.money(summary.readyToPayMinor))")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(Color.accentColor)
                                            .monospacedDigit()
                                    } else {
                                        Text(summary.debtMinor > 0 ? "Owes" : "This week")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            IncidentSection(household: household, isAdmin: true)

            let totalChoresCount = store.chores.count + store.archivedChores.count
            Section("Added chores (\(store.chores.count))") {
                if store.chores.isEmpty && store.archivedChores.isEmpty {
                    Text("No chores added yet. Use Add Chore or Marketplace above to build your family list.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(store.chores.prefix(4)) { chore in
                        NavigationLink {
                            ChoreDetails(household: household, chore: chore)
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(chore.title)
                                        .font(.body.weight(.medium))
                                    if let limit = chore.dailyLimit {
                                        Text("Max \(limit)/day · \(chore.dailyLimitScope.title)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    } else if let details = chore.details, !details.isEmpty {
                                        Text(details)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 8)
                                Text(household.money(chore.amountMinor))
                                    .font(.subheadline.weight(.semibold))
                                    .monospacedDigit()
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                    .foregroundStyle(.tint)
                            }
                        }
                    }
                    Button {
                        selectedTab = .chores
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "checklist")
                                .foregroundStyle(.tint)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Manage all added chores (\(totalChoresCount))")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.primary)
                                if !store.archivedChores.isEmpty {
                                    Text("\(store.chores.count) active · \(store.archivedChores.count) archived")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }

            Section("Recent activity") {
                if recentItems.isEmpty {
                    Text("Completed chores and deductions will appear here.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(recentItems.prefix(5)) { item in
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
                        case .deduction(let deduction):
                            DeductionActivityRow(
                                household: household,
                                deduction: deduction,
                                memberName: store.name(for: deduction.uid)
                            )
                        case .adHocReward(let reward):
                            AdHocRewardActivityRow(
                                household: household,
                                reward: reward,
                                memberName: store.name(for: reward.uid),
                                givenByName: reward.createdByUid.isEmpty ? nil : store.name(for: reward.createdByUid)
                            )
                        case .adHocReversal(let reward):
                            AdHocRewardReversalRow(
                                household: household,
                                reward: reward,
                                memberName: store.name(for: reward.uid),
                                reversedByName: reward.reversedByUid.map { store.name(for: $0) }
                            )
                        }
                    }
                }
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
        .themedListBackground(themeManager.theme)
        .refreshable { await store.refresh() }
    }

    private func adminMemberSubtitle(uid: String, currentWeek: String, thisWeek: RewardWeek?) -> String {
        let approved = store.submissions.filter { $0.uid == uid && $0.week == currentWeek && $0.status == .approved }.count
        let pending = thisWeek?.pendingCount ?? 0
        let bonuses = thisWeek?.bonusMinor ?? 0
        let deducted = thisWeek?.totalDeductedMinor ?? 0
        var parts: [String] = []
        parts.append("\(approved) approved")
        if pending > 0 { parts.append("\(pending) pending") }
        if bonuses > 0 { parts.append(household.signedMoney(bonuses)) }
        if deducted > 0 { parts.append("-\(household.money(deducted))") }
        if let paid = thisWeek?.earlyPaidMinor, paid > 0 { parts.append("\(household.money(paid)) paid") }
        return parts.joined(separator: " · ")
    }

    private func recentFamilyActivity() -> [HomeActivityItem] {
        let subs = store.submissions.map(HomeActivityItem.submission)
        let adHoc = store.adHocRewards.flatMap { reward -> [HomeActivityItem] in
            var rows: [HomeActivityItem] = [.adHocReward(reward)]
            if reward.isReversed { rows.append(.adHocReversal(reward)) }
            return rows
        }
        let deds = store.deductions.map(HomeActivityItem.deduction)
        return (subs + adHoc + deds).sorted { $0.date > $1.date }
    }

    private func launchInviteSheet() {
        let inviteToken = activeInviteToken
        inviteOperation.run {
            let (url, _, _) = try await store.fetchOrCreateLinkShare()
            guard activeInviteToken == inviteToken else { return }
            linkInviteSession = LinkInviteSession(url: url)
        }
    }

    // MARK: - Member Home

    @ViewBuilder
    private func memberBody(currentWeek: String, now: Date) -> some View {
        let myWeeks = store.weeks.filter { $0.uid == store.uid }
        let thisWeek = myWeeks.first { $0.week == currentWeek }
        let earned = thisWeek?.headlineMinor ?? 0
        let alreadyPaid = thisWeek?.earlyPaidMinor ?? 0
        let pending = thisWeek?.pendingMinor ?? 0
        let bonuses = thisWeek?.bonusMinor ?? 0
        let deducted = thisWeek?.totalDeductedMinor ?? 0
        let doneCount = store.submissions.filter {
            $0.uid == store.uid && $0.week == currentWeek && $0.status == .approved
        }.count
        let pendingCount = thisWeek?.pendingCount ?? 0

        let draftChores = store.chores.filter {
            store.draftChoreIDs.contains($0.id)
        }
        let lockedWeeks = Set(myWeeks.filter { $0.payoutId != nil }.map(\.week))
        let actionableRejected = store.submissions.filter {
            $0.uid == store.uid && $0.status == .rejected && !lockedWeeks.contains($0.week)
        }
        let availableChoresCount = store.chores.filter { !store.isDailyLimitReached(for: $0, on: now, household: household) }.count
        let quickStartChores = suggestedQuickStartChores(now: now)
        let myActivity = memberActivityItems()

        List {
            Section {
                Button {
                    selectedTab = .rewards
                } label: {
                    VStack(spacing: 0) {
                        RewardHeroCard(
                            theme: themeManager.theme,
                            memberName: nil,
                            weekLabel: household.weekRangeLabel(for: currentWeek),
                            earnedText: household.money(earned),
                            pendingText: household.money(pending),
                            adHocText: bonuses > 0 ? household.signedMoney(bonuses) : nil,
                            deductedText: deducted > 0 ? household.money(deducted) : nil,
                            paidText: alreadyPaid > 0 ? household.money(alreadyPaid) : nil,
                            carriedText: thisWeek.flatMap { $0.carriedMinor != 0 ? household.signedMoney($0.carriedMinor) : nil },
                            owes: (thisWeek?.owesMinor ?? 0) > 0,
                            approvedCount: doneCount,
                            pendingCount: pendingCount
                        )
                    }
                }
                .buttonStyle(.plain)
                .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                .listRowBackground(Color.clear)
            }

            if !draftChores.isEmpty || !actionableRejected.isEmpty {
                Section("Needs attention") {
                    ForEach(draftChores) { chore in
                        NavigationLink {
                            SubmissionForm(household: household, chore: chore)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "camera.badge.clock.fill")
                                    .foregroundStyle(.orange)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Finish \(chore.title)")
                                        .font(.body.weight(.medium))
                                    Text("Before photo saved — add After photo to submit")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text("Draft")
                                    .font(.caption2.weight(.semibold))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.orange.opacity(0.15), in: Capsule())
                                    .foregroundStyle(.orange)
                            }
                            .padding(.vertical, 2)
                        }
                    }

                    ForEach(actionableRejected.prefix(3)) { submission in
                        NavigationLink {
                            SubmissionDetails(household: household, submissionID: submission.id, reviewing: false)
                        } label: {
                            SubmissionRow(
                                household: household,
                                submission: submission,
                                memberName: nil
                            )
                        }
                    }
                }
            }

            Section("Quick start") {
                if store.chores.isEmpty {
                    Text("Your family admin hasn’t added any chores yet.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    if quickStartChores.isEmpty {
                        Text("All available chores have reached today’s limit.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(quickStartChores) { chore in
                            NavigationLink {
                                SubmissionForm(household: household, chore: chore)
                            } label: {
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(chore.title)
                                            .font(.body.weight(.medium))
                                        if let details = chore.details, !details.isEmpty {
                                            Text(details)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                    }
                                    Spacer(minLength: 8)
                                    Text(household.money(chore.amountMinor))
                                        .font(.subheadline.weight(.semibold))
                                        .monospacedDigit()
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                        .foregroundStyle(.tint)
                                }
                            }
                        }
                    }
                    Button {
                        selectedTab = .chores
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "checklist")
                                .foregroundStyle(.tint)
                            Text("Browse all chores (\(availableChoresCount) available)")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }

            IncidentSection(household: household, isAdmin: false) { showingAdjustmentSheet = true }

            Section("My activity") {
                if myActivity.isEmpty {
                    Text("Chores you submit, ad-hoc rewards, and weekly deductions will show up here.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(myActivity.prefix(6)) { item in
                        switch item {
                        case .submission(let submission):
                            NavigationLink {
                                SubmissionDetails(household: household, submissionID: submission.id, reviewing: false)
                            } label: {
                                SubmissionRow(
                                    household: household,
                                    submission: submission,
                                    memberName: nil
                                )
                            }
                        case .adHocReward(let reward):
                            AdHocRewardActivityRow(
                                household: household,
                                reward: reward,
                                memberName: nil,
                                givenByName: reward.createdByUid.isEmpty ? nil : store.name(for: reward.createdByUid)
                            )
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
                                memberName: member.displayName
                            )
                        }
                    }
                    if myActivity.count > 6 {
                        NavigationLink("View all activity (\(myActivity.count))") {
                            MemberActivityHistoryView(household: household, member: member)
                        }
                        .font(.subheadline.weight(.medium))
                    }
                }
            }
        }
        .themedListBackground(themeManager.theme)
        .refreshable { await store.refresh() }
    }

    private func suggestedQuickStartChores(now: Date) -> [Chore] {
        let eligible = store.chores.filter { !store.isDailyLimitReached(for: $0, on: now, household: household) }
        return Array(eligible.prefix(3))
    }

    private func memberActivityItems() -> [HomeActivityItem] {
        let subs = store.submissions
            .filter { $0.uid == store.uid }
            .map(HomeActivityItem.submission)
        let adHoc = store.adHocRewards
            .filter { $0.uid == store.uid }
            .flatMap { reward -> [HomeActivityItem] in
                var rows: [HomeActivityItem] = [.adHocReward(reward)]
                if reward.isReversed { rows.append(.adHocReversal(reward)) }
                return rows
            }
        let deds = store.deductions
            .filter { $0.uid == store.uid }
            .map(HomeActivityItem.deduction)
        return (subs + adHoc + deds).sorted { $0.date > $1.date }
    }
}

private enum HomeActivityItem: Identifiable {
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

    var week: String {
        switch self {
        case .submission(let s): s.week
        case .adHocReward(let r): r.week
        case .adHocReversal(let r): r.week
        case .deduction(let d): d.week
        }
    }
}

private struct AdminPulseCard: View {
    let theme: AppTheme
    let weekLabel: String
    let toPayText: String
    let paidText: String?
    let pastWeeksText: String?
    let pendingCount: Int
    let debtText: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("To pay this week · \(weekLabel)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.88))
                    Text(toPayText)
                        .font(.system(.title, design: .rounded, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    if let paidText {
                        Text("Already paid \(paidText)")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white.opacity(0.9))
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.white.opacity(0.85))
            }

            if pastWeeksText != nil || debtText != nil || pendingCount > 0 {
                WrappingChipLayout {
                    if let pastWeeksText {
                        pulsePill(icon: "banknote.fill", text: "Past weeks to pay: \(pastWeeksText)", emphasized: true)
                    }
                    if let debtText {
                        pulsePill(icon: "arrow.uturn.left.circle.fill", text: "Members owe: \(debtText)", emphasized: false)
                    }
                    if pendingCount > 0 {
                        pulsePill(icon: "clock.badge.exclamationmark", text: "\(pendingCount) to review", emphasized: true)
                    }
                }
            }
        }
        .padding(18)
        .background(theme.heroGradient, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .shadow(color: theme.heroStart.opacity(0.24), radius: 12, y: 6)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens Rewards")
    }

    private func pulsePill(icon: String, text: String, emphasized: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.caption2.weight(.semibold))
            Text(text)
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            Color.white.opacity(emphasized ? 0.28 : 0.18),
            in: Capsule()
        )
    }
}

private struct QuickActionTile: View {
    let title: String
    let subtitle: String
    let systemImage: String
    let tint: Color
    var disabled: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(tint.opacity(0.16))
                        .frame(width: 36, height: 36)
                    Image(systemName: systemImage)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(tint)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(
                Color(uiColor: .secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .opacity(disabled ? 0.55 : 1)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .accessibilityLabel(title)
        .accessibilityHint(subtitle)
    }
}

private struct MemberActivityHistoryView: View {
    private enum Filter: String, CaseIterable, Identifiable {
        case all = "All"
        case pending = "Pending"
        case approved = "Approved"
        case rejected = "Rejected"
        case adHoc = "Bonuses"
        case deductions = "Deductions"
        var id: String { rawValue }
    }

    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    let household: Household
    let member: Member
    @State private var filter: Filter = .all

    var body: some View {
        let submissions: [Submission] = {
            guard filter != .deductions && filter != .adHoc else { return [] }
            return store.submissions.filter { submission in
                guard submission.uid == store.uid else { return false }
                switch filter {
                case .all: return true
                case .pending: return submission.status == .pending
                case .approved: return submission.status == .approved
                case .rejected: return submission.status == .rejected
                case .adHoc, .deductions: return false
                }
            }
        }()
        let adHoc: [AdHocReward] = {
            switch filter {
            case .all:
                return store.adHocRewards.filter { $0.uid == store.uid }
            case .adHoc:
                return store.adHocRewards.filter { $0.uid == store.uid && $0.amountMinor > 0 }
            case .deductions:
                return store.adHocRewards.filter { $0.uid == store.uid && $0.amountMinor < 0 }
            case .pending, .approved, .rejected:
                return []
            }
        }()
        let adHocItems: [HomeActivityItem] = adHoc.flatMap { reward -> [HomeActivityItem] in
            var rows: [HomeActivityItem] = [.adHocReward(reward)]
            if reward.isReversed { rows.append(.adHocReversal(reward)) }
            return rows
        }
        let deductions: [RewardDeduction] = {
            guard filter == .all || filter == .deductions else { return [] }
            return store.deductions.filter { $0.uid == store.uid && (filter == .all || !$0.isPayment) }
        }()
        let items = (submissions.map(HomeActivityItem.submission) + adHocItems + deductions.map(HomeActivityItem.deduction))
            .sorted { $0.date > $1.date }
        let grouped = Dictionary(grouping: items, by: \.week)
        let sortedWeeks = grouped.keys.sorted(by: >)

        List {
            Section {
                Picker("Filter", selection: $filter) {
                    ForEach(Filter.allCases) { option in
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
                        description: Text("Try choosing a different filter.")
                    )
                    .listRowBackground(Color.clear)
                }
            } else {
                ForEach(sortedWeeks, id: \.self) { week in
                    Section(household.weekRangeLabel(for: week)) {
                        ForEach(grouped[week] ?? []) { item in
                            switch item {
                            case .submission(let submission):
                                NavigationLink {
                                    SubmissionDetails(household: household, submissionID: submission.id, reviewing: false)
                                } label: {
                                    SubmissionRow(
                                        household: household,
                                        submission: submission,
                                        memberName: nil
                                    )
                                }
                            case .adHocReward(let reward):
                                AdHocRewardActivityRow(
                                    household: household,
                                    reward: reward,
                                    memberName: nil,
                                    givenByName: reward.createdByUid.isEmpty ? nil : store.name(for: reward.createdByUid)
                                )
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
                                    memberName: member.displayName
                                )
                            }
                        }
                    }
                }
            }
        }
        .themedListBackground(themeManager.theme)
        .navigationTitle("My Activity")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await store.refresh() }
    }
}
