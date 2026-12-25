import SwiftUI

enum MainTab: Hashable {
    case home
    case chores
    case money
}

/// Pages that cards, links and notifications can open on any tab.
enum Page: Hashable {
    case waiting
    case review(id: String)
    case submission(id: String)
    case incident(id: String)
    case chore(id: String)
    case week(memberUID: String, key: String)
    case activity
    case reports
    case earlierDays
}

/// A quiet link at the end of a page.
private struct PageLink: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderless)
        .bareListRow()
    }
}

/// A parent's first page: what's waiting for them, what they owe, and how each child is doing.
struct HomeView: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    @Environment(\.horizontalSizeClass) private var sizeClass
    let household: Household
    @Binding var selectedTab: MainTab
    @Binding var path: NavigationPath
    let navigationResetToken: UUID
    let onOpenSettings: () -> Void

    @State private var addingChore = false
    @State private var settingUpChores = false
    @State private var showingAdjustment = false
    @State private var invite = InviteFlow()
    /// What's open next to the list on iPad.
    @State private var openReview: String?

    private var canInvite: Bool { store.supportsSharing && store.isOwner }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let week = household.week(containing: context.date)
            let waiting = store.waiting
            if UIDevice.current.userInterfaceIdiom == .pad, sizeClass == .regular,
               let current = waiting.first(where: { $0.id == openReview }) ?? waiting.first {
                HStack(spacing: 0) {
                    list(currentWeek: week, openID: current.id)
                        .frame(width: 380)
                    Divider()
                    ReviewPage(household: household, id: current.id, title: household.name)
                        .id(current.id)
                        // Keeps a half-finished review open when something newer arrives.
                        .onAppear { openReview = current.id }
                }
            } else {
                list(currentWeek: week, openID: nil)
            }
        }
        .navigationTitle(household.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Menu("Add", systemImage: "plus") {
                    if !store.earningMembers.isEmpty {
                        Button("Bonus or deduction", systemImage: "plusminus") { showingAdjustment = true }
                    }
                    Button("Add a chore", systemImage: "checklist") { addingChore = true }
                    if canInvite {
                        Button("Invite someone", systemImage: "person.badge.plus") { invite.start(store) }
                    }
                }
                Button("Settings", systemImage: "gearshape", action: onOpenSettings)
            }
        }
        .sheet(isPresented: $addingChore) {
            NavigationStack { ChoreEditor(household: household, chore: nil) }
                .environment(\.insideMainTabBar, false)
        }
        .sheet(isPresented: $settingUpChores) {
            ChoreSetupView(household: household, answers: store.choreSetup)
                .environment(\.insideMainTabBar, false)
        }
        .sheet(isPresented: $showingAdjustment) {
            NavigationStack { AdjustmentForm(household: household, isAdmin: true) }
                .environment(\.insideMainTabBar, false)
        }
        .inviteSheets(invite, household: household)
        .onChange(of: navigationResetToken) { _, _ in
            addingChore = false
            settingUpChores = false
            showingAdjustment = false
            invite.reset()
        }
    }

    private func list(currentWeek: String, openID: String?) -> some View {
        let waiting = store.waiting
        let summaries = store.rewardMembers
            .map { ($0, RewardSummary(weeks: store.weeks(of: $0.id), currentWeek: currentWeek)) }
            // People who left only matter here while there's money between them and the family.
            .filter { person, summary in store.earningMembers.contains { $0.id == person.id } || summary.owedMinor > 0 || summary.debtMinor > 0 }
        return List {
            setupSection

            if !waiting.isEmpty {
                Section("Waiting for you · \(waiting.count)") {
                    ForEach(Array(waiting.prefix(5).enumerated()), id: \.element.id) { index, item in
                        waitingRow(item, showsPhotos: openID == nil && index < 3)
                            .listRowBackground(item.id == openID ? AnyView(Rectangle().fill(.tint.opacity(0.14))) : nil)
                    }
                    if waiting.count > 5 {
                        NavigationLink("See all \(waiting.count)", value: Page.waiting)
                            .font(.subheadline.weight(.medium))
                    }
                }
            }

            if !summaries.isEmpty {
                Section {
                    Button { selectedTab = .money } label: { hero(currentWeek: currentWeek) }
                        .buttonStyle(.plain)
                        .accessibilityHint("Opens Pay")
                        .bareListRow()
                }

                Section("Kids this week") {
                    ForEach(summaries, id: \.0.id) { person, summary in
                        NavigationLink {
                            MoneyView(household: household, uid: person.id)
                        } label: {
                            SplitRow {
                                Avatar(uid: person.id)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(person.displayName).font(.body.weight(.semibold))
                                    Text(weekSummary(uid: person.id, currentWeek: currentWeek))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            } trailing: {
                                Text(household.money(summary.thisWeekHeadlineMinor))
                                    .font(.body.weight(.semibold))
                                    .monospacedDigit()
                                    .foregroundStyle(summary.debtMinor > 0 ? Tone.bad.color : .primary)
                            }
                        }
                    }
                }
            }

            if !store.rewardMembers.isEmpty || !store.misbehaviors.isEmpty {
                Section {
                    PageLink(title: "All family activity") { path.append(Page.activity) }
                }
            }
        }
        .themedListBackground(themeManager.theme)
        .refreshable { await store.refresh() }
    }

    // MARK: - First day

    @ViewBuilder
    private var setupSection: some View {
        let hasChores = !store.chores.isEmpty || !store.archivedChores.isEmpty
        let hasChildren = !store.earningMembers.isEmpty
        if !hasChores || (!hasChildren && canInvite) {
            Section {
                setupStep(1, "Create your family", done: true) { EmptyView() }
                setupStep(2, "Add your first chores", detail: "Three quick questions, then pick what fits your home.", done: hasChores) {
                    Button { settingUpChores = true } label: {
                        Text("Get my chore list").frame(maxWidth: .infinity)
                    }
                    .filledButton()
                }
                if canInvite || hasChildren {
                    setupStep(3, "Invite your kids", detail: "Nearby, with a QR code, or by link.", done: hasChildren) {
                        Button { invite.start(store) } label: {
                            HStack {
                                if invite.operation.busy { ProgressView() }
                                Text("Invite someone")
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .disabled(invite.operation.busy)
                    }
                }
            } header: {
                Text("Get started")
            } footer: {
                Text("What you owe the kids shows up here after the first approved chore.")
            }
        }
    }

    private func setupStep(
        _ number: Int,
        _ title: String,
        detail: String? = nil,
        done: Bool,
        @ViewBuilder action: () -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Group {
                    if done { Image(systemName: "checkmark") } else { Text("\(number)") }
                }
                .font(.subheadline.weight(.bold))
                .foregroundStyle(done ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                .frame(width: 32, height: 32)
                .background(done ? AnyShapeStyle(Tone.approveFill) : AnyShapeStyle(.quaternary), in: Circle())
                .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.body.weight(.semibold))
                    Text(done ? "Done" : detail ?? "")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
            if !done { action() }
        }
        .padding(.vertical, 4)
    }

    // MARK: - Waiting and money

    @ViewBuilder
    private func waitingRow(_ item: ChoresStore.Waiting, showsPhotos: Bool) -> some View {
        let open = {
            if UIDevice.current.userInterfaceIdiom == .pad, sizeClass == .regular {
                openReview = item.id
            } else {
                path.append(Page.review(id: item.id))
            }
        }
        switch item {
        case .chore(let submission) where showsPhotos:
            ReviewCard(household: household, submission: submission, onOpen: open)
        case .chore(let submission):
            Button(action: open) { SubmissionRow(household: household, submission: submission, showsName: true) }
                .buttonStyle(.plain)
        case .report(let incident):
            Button(action: open) { IncidentRow(household: household, incident: incident) }
                .buttonStyle(.plain)
        }
    }

    private func hero(currentWeek: String) -> some View {
        // What one child owes doesn't lower what the others are paid, so it's shown on its own.
        let family = RewardSummary(weeks: store.weeksToPay, currentWeek: currentWeek)
        var details: [String] = []
        if family.thisWeekPaidMinor > 0 { details.append("\(household.money(family.thisWeekPaidMinor)) already paid") }
        if family.readyToPayMinor > 0 { details.append("Past weeks still due: \(household.money(family.readyToPayMinor)) ›") }
        if family.debtMinor > 0 { details.append("The kids owe \(household.money(family.debtMinor))") }
        return HeroCard(
            title: "To pay this week · \(household.weekRangeLabel(for: currentWeek))",
            amount: household.money(family.thisWeekMinor),
            details: details
        )
    }

    private func weekSummary(uid: String, currentWeek: String) -> String {
        let week = store.weeks(of: uid).first { $0.week == currentWeek }
        let approved = store.submissions.filter { $0.uid == uid && $0.week == currentWeek && $0.status == .approved }.count
        var parts = ["\(approved) approved"]
        if let week {
            if week.pendingCount > 0 { parts.append("\(week.pendingCount) waiting") }
            if week.bonusMinor > 0 { parts.append("\(household.money(week.bonusMinor)) bonus") }
            if week.totalDeductedMinor > 0 { parts.append("\(household.money(week.totalDeductedMinor)) deducted") }
            if week.earlyPaidMinor > 0 { parts.append("\(household.money(week.earlyPaidMinor)) paid") }
        }
        return parts.joined(separator: " · ")
    }
}

/// Everything waiting for a parent, when Home doesn't have room for all of it.
struct WaitingList: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    let household: Household

    var body: some View {
        List(store.waiting) { item in
            NavigationLink(value: Page.review(id: item.id)) {
                switch item {
                case .chore(let submission): SubmissionRow(household: household, submission: submission, showsName: true)
                case .report(let incident): IncidentRow(household: household, incident: incident)
                }
            }
        }
        .themedListBackground(themeManager.theme)
        .refreshable { await store.refresh() }
        .overlay {
            if store.waiting.isEmpty { ContentUnavailableView("All caught up", systemImage: "checkmark.circle") }
        }
        .navigationTitle("Waiting for you")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// A child's first page: what they can do, what it pays, and what they're waiting for.
struct KidChoresView: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    let household: Household
    let member: Member
    @Binding var selectedTab: MainTab
    @Binding var path: NavigationPath
    let navigationResetToken: UUID
    let onOpenSettings: () -> Void
    @State private var reporting = false
    @State private var searchText = ""

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            list(now: context.date)
        }
        .navigationTitle("Hi, \(member.displayName)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Settings", systemImage: "gearshape", action: onOpenSettings)
            }
        }
        .sheet(isPresented: $reporting) {
            NavigationStack { AdjustmentForm(household: household, isAdmin: false) }
                .environment(\.insideMainTabBar, false)
        }
        .onChange(of: navigationResetToken) { _, _ in reporting = false }
    }

    private func list(now: Date) -> some View {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let chores = store.chores.filter {
            query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) || $0.details?.localizedCaseInsensitiveContains(query) == true
        }
        let isFull = { store.isDailyLimitReached(for: $0, on: now, household: household) }
        let started = chores.filter { store.draftChoreIDs.contains($0.id) }
        let toDo = chores.filter { !store.draftChoreIDs.contains($0.id) && !isFull($0) }
        let today = household.dayKey(for: now)
        let isToday = { household.dayKey(for: $0.completedAt) == today } as (Submission) -> Bool
        let sent = store.submissions.filter { $0.status == .pending || $0.status == .approved && isToday($0) }
        let takenToday = chores.filter { chore in
            isFull(chore) && !started.contains(chore) && !sent.contains { $0.choreId == chore.id && isToday($0) }
        }
        let sentBack = store.sentBackChores(now: now)
        let reportsAboutMe = store.misbehaviors.filter { $0.status == .pending && $0.accusedUid == store.uid }

        return List {
            Section {
                Button { selectedTab = .money } label: { hero(currentWeek: household.week(containing: now)) }
                    .buttonStyle(.plain)
                    .accessibilityHint("Opens My money")
                    .bareListRow()
            }

            if !reportsAboutMe.isEmpty {
                Section("About you") {
                    ForEach(reportsAboutMe) { report in
                        NavigationLink {
                            IncidentDetails(household: household, incidentID: report.id)
                        } label: {
                            choreRow(
                                icon: IconTile(symbol: "exclamationmark.bubble.fill"),
                                title: "\(report.affectedUid.map(store.name) ?? "Someone") reported you",
                                caption: "\(report.category.title). No money has changed yet."
                            )
                        }
                    }
                }
            }

            if !started.isEmpty || !sentBack.isEmpty {
                Section("Finish these") {
                    ForEach(started) { chore in
                        NavigationLink {
                            SubmissionForm(household: household, chore: chore)
                        } label: {
                            choreRow(
                                icon: IconTile(chore: chore),
                                title: chore.title,
                                caption: "You started this. Finish it and send it."
                            )
                        }
                    }
                    ForEach(sentBack) { submission in
                        NavigationLink {
                            SubmissionDetails(household: household, submissionID: submission.id)
                        } label: {
                            SubmissionRow(household: household, submission: submission)
                        }
                    }
                }
            }

            Section("To do today") {
                if store.chores.isEmpty {
                    Text("No chores yet. A parent can add some.").foregroundStyle(.secondary)
                } else if toDo.isEmpty {
                    Label(
                        query.isEmpty ? "All done for today. Come back tomorrow!" : "Nothing found. Try another word.",
                        systemImage: query.isEmpty ? "checkmark.seal.fill" : "magnifyingglass"
                    )
                    .foregroundStyle(.secondary)
                }
                ForEach(toDo) { chore in
                    NavigationLink {
                        SubmissionForm(household: household, chore: chore)
                    } label: {
                        choreRow(
                            icon: IconTile(chore: chore),
                            title: chore.title,
                            caption: chore.dailyLimitScope.limitTextForKids(chore.dailyLimit)
                        ) {
                            RewardPill(text: household.money(chore.amountMinor))
                        }
                    }
                }
            }

            if query.isEmpty && (!sent.isEmpty || !takenToday.isEmpty) {
                Section("Sent and done") {
                    ForEach(sent) { submission in
                        NavigationLink {
                            SubmissionDetails(household: household, submissionID: submission.id)
                        } label: {
                            SubmissionRow(household: household, submission: submission)
                        }
                    }
                    ForEach(takenToday) { chore in
                        choreRow(icon: IconTile(chore: chore), title: chore.title, caption: "Someone already did this today")
                    }
                }
            }

            if query.isEmpty {
                Section {
                    if store.chores.contains(where: { isFull($0) && !openDays(for: $0, now: now).isEmpty }) {
                        PageLink(title: "Did one on another day? Send it") { path.append(Page.earlierDays) }
                    }
                    if store.earningMembers.count > 1 {
                        PageLink(title: "Something happened? Tell a parent") { reporting = true }
                    }
                    if !store.misbehaviors.isEmpty {
                        PageLink(title: "Past reports") { path.append(Page.reports) }
                    }
                }
            }
        }
        .themedListBackground(themeManager.theme)
        .choreSearch($searchText, among: store.chores.count)
        .refreshable { await store.refresh() }
    }

    private func openDays(for chore: Chore, now: Date) -> [Date] {
        store.openRecentDays(for: chore, endingAt: now, household: household)
    }

    private func hero(currentWeek: String) -> some View {
        let week = store.weeks.first { $0.week == currentWeek }
        var details = [(week?.owesMinor ?? 0) > 0 ? "you owe this right now" : "earned this week"]
        if let week {
            if week.pendingMinor > 0 { details.append("+ \(household.money(week.pendingMinor)) waiting for a parent") }
            if week.totalDeductedMinor > 0 { details.append("\(household.money(week.totalDeductedMinor)) was taken off") }
            if week.carriedMinor != 0 { details.append("\(household.signedMoney(week.carriedMinor)) from earlier weeks") }
            if week.earlyPaidMinor > 0 { details.append("\(household.money(week.earlyPaidMinor)) already paid") }
        }
        return HeroCard(amount: household.money(week?.headlineMinor ?? 0), details: details, showsStar: true)
    }

    private func choreRow(
        icon: IconTile,
        title: String,
        caption: String?,
        @ViewBuilder trailing: () -> some View = { EmptyView() }
    ) -> some View {
        SplitRow {
            icon
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.body.weight(.semibold))
                if let caption {
                    Text(caption).font(.caption).foregroundStyle(.secondary)
                }
            }
        } trailing: {
            trailing()
        }
    }
}

/// Chores that are full today but can still be sent for a day this week.
struct EarlierDaysView: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    let household: Household

    var body: some View {
        let now = Date()
        let chores = store.chores.compactMap { chore -> (Chore, [Date])? in
            guard store.isDailyLimitReached(for: chore, on: now, household: household) else { return nil }
            let days = store.openRecentDays(for: chore, endingAt: now, household: household)
            return days.isEmpty ? nil : (chore, days)
        }
        List {
            Section {
                ForEach(chores, id: \.0.id) { chore, days in
                    NavigationLink {
                        SubmissionForm(household: household, chore: chore)
                    } label: {
                        SplitRow {
                            IconTile(chore: chore)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(chore.title).font(.body.weight(.semibold))
                                Text(household.dayNames(days)).font(.caption).foregroundStyle(.secondary)
                            }
                        } trailing: {
                            RewardPill(text: household.money(chore.amountMinor))
                        }
                    }
                }
            } footer: {
                Text("Pick photos you took on one of these days. The day comes from the photos.")
            }
        }
        .themedListBackground(themeManager.theme)
        .navigationTitle("Another day")
        .navigationBarTitleDisplayMode(.inline)
    }
}
