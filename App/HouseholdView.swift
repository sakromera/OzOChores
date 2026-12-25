import CloudKit
import SwiftUI
import UIKit
import UserNotifications

/// The tabs. Parents and children come for different things, so each gets their own.
struct HouseholdView: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var notificationInbox: NotificationRouteInbox
    @EnvironmentObject private var themeManager: ThemeManager
    @Environment(\.colorScheme) private var colorScheme
    let household: Household
    let member: Member
    @State private var selectedTab: MainTab
    @State private var homePath = NavigationPath()
    @State private var choresPath = NavigationPath()
    @State private var moneyPath = NavigationPath()
    @State private var stacksID = UUID()
    @State private var settingsStackID = UUID()
    @State private var navigationResetToken = UUID()
    @State private var pendingRouteTask: Task<Void, Never>?
    @State private var showingSettings = false

    init(household: Household, member: Member) {
        self.household = household
        self.member = member
        var tab = member.isAdmin ? MainTab.home : .chores
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--tab-chores") { tab = .chores }
        if args.contains("--tab-money") { tab = .money }
        #endif
        _selectedTab = State(initialValue: tab)
    }

    var body: some View {
        let isParent = store.isParent
        let openSettings = { showingSettings = true }

        TabView(selection: $selectedTab) {
            if isParent {
                stack($homePath) {
                    HomeView(
                        household: household,
                        selectedTab: $selectedTab,
                        path: $homePath,
                        navigationResetToken: navigationResetToken,
                        onOpenSettings: openSettings
                    )
                }
                .tabItem { Label("Home", systemImage: "house") }
                .tag(MainTab.home)
                .badge(store.pendingReviewCount)
            }

            stack($choresPath) {
                if isParent {
                    ChoreCatalog(household: household, navigationResetToken: navigationResetToken)
                } else {
                    KidChoresView(
                        household: household,
                        member: member,
                        selectedTab: $selectedTab,
                        path: $choresPath,
                        navigationResetToken: navigationResetToken,
                        onOpenSettings: openSettings
                    )
                }
            }
            .tabItem { Label("Chores", systemImage: "checklist") }
            .tag(MainTab.chores)

            stack($moneyPath) {
                if isParent {
                    PayView(household: household, navigationResetToken: navigationResetToken)
                } else {
                    MoneyView(household: household, uid: store.uid ?? member.id, navigationResetToken: navigationResetToken)
                }
            }
            .tabItem { Label(isParent ? "Pay" : "My money", systemImage: "banknote") }
            .tag(MainTab.money)
        }
        .environment(\.insideMainTabBar, true)
        .onAppear { handlePendingNotificationIfNeeded() }
        .onChange(of: notificationInbox.pending) { _, _ in
            handlePendingNotificationIfNeeded()
        }
        .onChange(of: isParent) { _, isParent in
            // Children have no Home.
            if !isParent && selectedTab == .home { selectedTab = .chores }
        }
        .onDisappear {
            pendingRouteTask?.cancel()
            pendingRouteTask = nil
        }
        .sheet(isPresented: $showingSettings) {
            NavigationStack {
                HouseholdSettings(
                    household: household,
                    member: member,
                    navigationResetToken: navigationResetToken
                )
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showingSettings = false }
                    }
                }
            }
            .id(settingsStackID)
            .environment(\.insideMainTabBar, false)
            .environmentObject(store)
        }
        .safeAreaInset(edge: .top) {
            if let error = store.syncError {
                HStack(spacing: 8) {
                    Image(systemName: store.isOfflineCache ? "wifi.slash" : "exclamationmark.icloud")
                    Text(error)
                        .font(.caption.weight(.medium))
                        .lineLimit(2)
                    Spacer()
                    Button("Retry") {
                        Task { await store.refresh() }
                    }
                    .font(.caption.bold())
                    .buttonStyle(.borderless)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.ultraThinMaterial)
                .overlay(alignment: .bottom) { Divider() }
            }
        }
    }

    private func stack(_ path: Binding<NavigationPath>, @ViewBuilder root: () -> some View) -> some View {
        let surface = themeManager.theme.canvas(for: colorScheme)
        return Group {
            NavigationStack(path: path) {
                root().navigationDestination(for: Page.self) { destination($0) }
            }
            .id(stacksID)
        }
        .toolbarBackground(surface, for: .tabBar)
        .toolbarBackground(.visible, for: .tabBar)
    }

    @ViewBuilder
    private func destination(_ page: Page) -> some View {
        switch page {
        case .waiting: WaitingList(household: household)
        case .review(let id): ReviewFlow(household: household, id: id)
        case .submission(let id): SubmissionDetails(household: household, submissionID: id)
        case .incident(let id): IncidentDetails(household: household, incidentID: id)
        case .chore(let id): ChoreNotificationDestinationView(household: household, choreID: id)
        case .week(let uid, let key): RewardWeekDetailView(household: household, memberUID: uid, weekKey: key)
        case .activity: FamilyActivityView(household: household)
        case .reports: IncidentList(household: household)
        case .earlierDays: EarlierDaysView(household: household)
        }
    }

    private func handlePendingNotificationIfNeeded() {
        guard let pending = notificationInbox.consume() else { return }
        if let targetHouseholdKey = pending.householdKey,
           !targetHouseholdKey.isEmpty,
           targetHouseholdKey != household.instanceKey {
            return
        }
        if let targetRecipient = pending.recipientUid,
           !targetRecipient.isEmpty,
           let currentUID = store.uid,
           targetRecipient != currentUID {
            return
        }
        pendingRouteTask?.cancel()

        // Reset every tab's NavigationStack identity and dismiss any open sheets/modals so
        // value-less NavigationLink destinations and child sheets never linger behind the route.
        let keepSettingsOpen = (pending.route == .settings && showingSettings)
        if !keepSettingsOpen {
            showingSettings = false
        } else {
            settingsStackID = UUID()
        }
        homePath = NavigationPath()
        choresPath = NavigationPath()
        moneyPath = NavigationPath()
        stacksID = UUID()
        navigationResetToken = UUID()

        let firstTab = store.isParent ? MainTab.home : .chores

        switch pending.route {
        case .home:
            selectedTab = firstTab
        case .chores:
            selectedTab = .chores
        case .rewards:
            selectedTab = .money
        case .settings:
            selectedTab = firstTab
            if !keepSettingsOpen {
                pendingRouteTask = Task { @MainActor in
                    await waitForReset()
                    guard !Task.isCancelled else { return }
                    showingSettings = true
                }
            }
        case .submission(let id):
            open { store.isParent ? (.home, .review(id: id)) : (.chores, .submission(id: id)) }
        case .incident(let id):
            open { store.isParent ? (.home, .review(id: id)) : (.chores, .incident(id: id)) }
        case .chore(let id):
            open { (.chores, .chore(id: id)) }
        case .rewardWeek(let memberUID, let weekKey):
            open { (.money, .week(memberUID: memberUID, key: weekKey)) }
        }
    }

    /// Waits until the tabs are rebuilt and open sheets are gone. A page that opens while one is still closing has no title.
    private func waitForReset() async {
        try? await Task.sleep(for: .milliseconds(150))
        for _ in 0..<20 where topViewController()?.presentingViewController != nil {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    /// Opens a page after everything else was reset. The pages check what this person may see.
    private func open(_ destination: @escaping () -> (MainTab, Page)) {
        selectedTab = destination().0
        pendingRouteTask = Task { @MainActor in
            await waitForReset()
            guard !Task.isCancelled else { return }
            // Another parent may have changed this person's role since the last sync, and the tabs with it.
            if store.isParent && !store.isOwner {
                await store.refresh()
                guard !Task.isCancelled else { return }
            }
            let (tab, page) = destination()
            selectedTab = tab
            switch tab {
            case .home: homePath.append(page)
            case .chores: choresPath.append(page)
            case .money: moneyPath.append(page)
            }
        }
    }
}

private struct ChoreNotificationDestinationView: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    let household: Household
    let choreID: String
    @State private var loadState: LoadState = .loading
    @State private var retryToken = UUID()

    private enum LoadState: Equatable {
        case loading
        case failed(String)
        case notFound
    }

    var body: some View {
        if let chore = store.chores.first(where: { $0.id == choreID }) {
            if store.isParent {
                ChoreEditor(household: household, chore: chore)
                    .navigationBarBackButtonHidden()
            } else {
                SubmissionForm(household: household, chore: chore)
            }
        } else {
            Group {
                switch loadState {
                case .loading:
                    ProgressView("Loading chore…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                case .failed(let message):
                    ContentUnavailableView {
                        Label("Couldn’t load this chore", systemImage: "exclamationmark.icloud")
                    } description: {
                        Text(message)
                    } actions: {
                        Button("Try again") {
                            loadState = .loading
                            retryToken = UUID()
                        }
                        .filledButton()
                    }
                case .notFound:
                    ContentUnavailableView(
                        "Not on the list anymore",
                        systemImage: "checklist",
                        description: Text("A parent took this chore off the list.")
                    )
                }
            }
            .themedListBackground(themeManager.theme)
            .navigationTitle("Chore")
            .navigationBarTitleDisplayMode(.inline)
            .task(id: "\(choreID)-\(retryToken.uuidString)") {
                loadState = .loading
                await store.refresh()
                guard !Task.isCancelled else { return }
                if let syncError = store.syncError {
                    loadState = .failed(syncError)
                } else {
                    loadState = .notFound
                }
            }
        }
    }
}

struct ShareSession: Identifiable {
    let id = UUID()
    let share: CKShare
    let container: CKContainer
}

struct CloudSharingSheet: UIViewControllerRepresentable {
    let share: CKShare
    let container: CKContainer
    let householdName: String
    let onSaved: () -> Void
    let onError: (Error) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(householdName: householdName, onSaved: onSaved, onError: onError)
    }

    func makeUIViewController(context: Context) -> UICloudSharingController {
        let controller = UICloudSharingController(share: share, container: container)
        controller.delegate = context.coordinator
        controller.availablePermissions = [.allowPrivate, .allowReadWrite]
        return controller
    }

    func updateUIViewController(_ uiViewController: UICloudSharingController, context: Context) {}

    final class Coordinator: NSObject, UICloudSharingControllerDelegate {
        let householdName: String
        let onSaved: () -> Void
        let onError: (Error) -> Void

        init(householdName: String, onSaved: @escaping () -> Void, onError: @escaping (Error) -> Void) {
            self.householdName = householdName
            self.onSaved = onSaved
            self.onError = onError
        }

        func itemTitle(for csc: UICloudSharingController) -> String? {
            "\(householdName) Chores"
        }

        func cloudSharingController(_ csc: UICloudSharingController, failedToSaveShareWithError error: Error) {
            onError(error)
        }

        func cloudSharingControllerDidSaveShare(_ csc: UICloudSharingController) {
            onSaved()
        }

        func cloudSharingControllerDidStopSharing(_ csc: UICloudSharingController) {
            onSaved()
        }
    }
}

struct LinkInviteSession: Identifiable {
    let id = UUID()
    let url: URL
}

// MARK: - Settings

private struct HouseholdSettings: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    @Environment(\.scenePhase) private var scenePhase
    let household: Household
    let member: Member
    let navigationResetToken: UUID
    @State private var membershipOperation = OperationStatus()
    @State private var invite = InviteFlow()
    @State private var confirmLeave = false
    @State private var confirmDelete = false
    @State private var notificationStatus: UNAuthorizationStatus = .notDetermined

    var body: some View {
        Form {
            if store.isParent {
                familySection
                Section {
                    NavigationLink {
                        HouseRulesView(household: household)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("House rules")
                            Text("Photos, late chores, quick finishes, week start")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Section("This \(UIDevice.current.model)") {
                NavigationLink {
                    ThemePickerView(household: household)
                } label: {
                    LabeledContent("Color", value: themeManager.theme.name)
                }
                NavigationLink {
                    NotificationSettings(status: $notificationStatus)
                } label: {
                    LabeledContent("Notifications", value: notificationStatus.label)
                }
            }
            Section {
                NavigationLink {
                    ICloudSettings(household: household, member: member, invite: invite)
                } label: {
                    LabeledContent("iCloud", value: store.syncError == nil ? "Up to date" : "Needs attention")
                }
                if store.isOwner {
                    Button("Delete family", role: .destructive) { confirmDelete = true }
                        .disabled(membershipOperation.busy)
                } else {
                    Button("Leave family", role: .destructive) { confirmLeave = true }
                        .disabled(membershipOperation.busy)
                }
                OperationFeedback(status: membershipOperation)
            } header: {
                Text("Account")
            } footer: {
                Text("\(household.name) uses \(household.currency) and \(household.localizedTimeZoneName). Payments happen outside the app.")
            }
        }
        .themedListBackground(themeManager.theme)
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: scenePhase) {
            // They may have changed it in the Settings app.
            notificationStatus = await HouseholdNotificationManager.shared.authorizationStatus()
        }
        .inviteSheets(invite, household: household)
        .onChange(of: navigationResetToken) { _, _ in
            invite.reset()
            confirmLeave = false
            confirmDelete = false
            membershipOperation.error = nil
        }
        .confirmationDialog("Leave \(household.name)?", isPresented: $confirmLeave, titleVisibility: .visible) {
            Button("Leave family", role: .destructive) {
                membershipOperation.run {
                    try await store.leaveHousehold()
                }
            }
        } message: {
            Text("This iCloud account no longer sees \(household.name). What you did before stays with the family.")
        }
        .confirmationDialog("Delete \(household.name)?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete family for good", role: .destructive) {
                membershipOperation.run {
                    try await store.deleteHousehold()
                }
            }
        } message: {
            Text("This permanently deletes all chores, photos and reward history in iCloud, for everyone.")
        }
    }

    private var familySection: some View {
        Section("Family") {
            ForEach(store.members.filter { !$0.isAdmin } + store.members.filter(\.isAdmin)) { person in
                if person.isAdmin && (!store.isOwner || person.id == household.adminUid) {
                    personRow(person)
                } else {
                    NavigationLink {
                        if person.isAdmin {
                            ParentPage(household: household, person: person)
                        } else {
                            MoneyView(household: household, uid: person.id)
                        }
                    } label: {
                        personRow(person)
                    }
                }
            }
            if !store.formerMembers.isEmpty {
                DisclosureGroup("People who left (\(store.formerMembers.count))") {
                    ForEach(store.formerMembers) { person in
                        NavigationLink(person.displayName) { MoneyView(household: household, uid: person.id) }
                    }
                }
            }
            if store.supportsSharing && store.isOwner {
                Button("Invite someone", systemImage: "person.badge.plus") { invite.start(store) }
                    .disabled(invite.operation.busy)
            }
        }
    }

    private func personRow(_ person: Member) -> some View {
        HStack(spacing: 12) {
            Avatar(uid: person.id)
            VStack(alignment: .leading, spacing: 2) {
                Text(person.displayName)
                Text(person.isAdmin
                    ? (person.id == household.adminUid ? "Parent, started the family" : "Parent")
                    : person.payoutConfig.map { "Paid \($0.withMethod)" } ?? "No way to get paid yet")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private extension UNAuthorizationStatus {
    var label: String {
        switch self {
        case .authorized, .provisional, .ephemeral: "On"
        case .denied: "Off"
        default: "Not set"
        }
    }
}

private struct NotificationSettings: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    @ObservedObject private var notifications = HouseholdNotificationManager.shared
    @Binding var status: UNAuthorizationStatus

    var body: some View {
        Form {
            Section {
                LabeledContent("Notifications", value: status.label)
                if status == .notDetermined {
                    Button("Turn on notifications") {
                        Task { status = await notifications.requestAuthorizationExplicitly() }
                    }
                } else if status == .denied {
                    Button("Open Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }
                }
            } footer: {
                Text(store.isParent
                    ? "You hear when someone sends a chore, reports something or joins, and when another parent decides or pays."
                    : "You hear when a chore is approved or sent back, when you’re paid, and when there’s a new chore.")
            }
            if case .failed(let message) = notifications.pushStatus {
                Section("Notifications may arrive late") { Text(message).foregroundStyle(.secondary) }
            }
        }
        .themedListBackground(themeManager.theme)
        .navigationTitle("Notifications")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct ICloudSettings: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    let household: Household
    let member: Member
    let invite: InviteFlow
    @State private var syncOperation = OperationStatus()

    var body: some View {
        Form {
            Section {
                LabeledContent("Signed in as", value: member.displayName)
                if let synced = store.lastSyncedAt {
                    LabeledContent("Last synced", value: synced.formatted(date: .abbreviated, time: .shortened))
                }
                if let syncError = store.syncError {
                    Text(syncError).font(.footnote).foregroundStyle(Tone.bad.color)
                }
                Button("Sync now") {
                    syncOperation.run { await store.refresh() }
                }
                .disabled(syncOperation.busy)
                OperationFeedback(status: syncOperation)
            }
            if store.supportsSharing && store.isOwner {
                Section {
                    Button("Manage iCloud sharing") { invite.manageSharing(store) }
                        .disabled(invite.operation.busy)
                } footer: {
                    Text("See who joined, invite someone privately, or take away access."
                        + (store.shareLinkActive ? " Your invite link still works, so anyone who has it can join." : ""))
                }
            }
        }
        .themedListBackground(themeManager.theme)
        .navigationTitle("iCloud")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Another parent, for the person who started the family.
private struct ParentPage: View {
    @EnvironmentObject private var themeManager: ThemeManager
    let household: Household
    let person: Member

    var body: some View {
        Form { RoleSection(household: household, person: person) }
            .themedListBackground(themeManager.theme)
            .navigationTitle(person.displayName)
            .navigationBarTitleDisplayMode(.inline)
    }
}

/// Lets the person who started the family change what someone can do, or remove them.
struct RoleSection: View {
    @EnvironmentObject private var store: ChoresStore
    @Environment(\.dismiss) private var dismiss
    let household: Household
    let person: Member
    @State private var confirmingRole = false
    @State private var confirmingRemoval = false
    @State private var operation = OperationStatus()

    var body: some View {
        let name = person.displayName
        if store.isOwner && person.id != household.adminUid && person.active {
            Section {
                Button(person.isAdmin ? "Change to a child" : "Make \(name) a parent") { confirmingRole = true }
                    .confirmationDialog(
                        person.isAdmin ? "Change \(name) to a child?" : "Make \(name) a parent?",
                        isPresented: $confirmingRole,
                        titleVisibility: .visible
                    ) {
                        Button(person.isAdmin ? "Change to a child" : "Make a parent") {
                            operation.run {
                                try await store.updateMemberRole(memberId: person.id, isAdmin: !person.isAdmin)
                                dismiss()
                            }
                        }
                    } message: {
                        Text(person.isAdmin
                            ? "\(name) can do chores and earn, but no longer approve or pay."
                            : "\(name) can approve chores, change rewards and record payments, but no longer earn.")
                    }
                Button("Remove from the family", role: .destructive) { confirmingRemoval = true }
                    .confirmationDialog("Remove \(name)?", isPresented: $confirmingRemoval, titleVisibility: .visible) {
                        Button("Remove from the family", role: .destructive) {
                            operation.run {
                                try await store.removeMember(memberId: person.id)
                                dismiss()
                            }
                        }
                    } message: {
                        Text("\(name) can no longer do chores or see the family. Also remove them in Settings → iCloud → Manage iCloud sharing, to take away their access in iCloud.")
                    }
                OperationFeedback(status: operation)
            }
            .disabled(operation.busy)
        }
    }
}

// MARK: - Chores

/// The family's chores by room, where parents add, change and archive them.
private struct ChoreCatalog: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    let household: Household
    let navigationResetToken: UUID
    @State private var adding = false
    @State private var editingChore: Chore?
    @State private var showingIdeas = false
    @State private var settingUp = false
    @State private var searchText = ""
    @State private var choreOperation = OperationStatus()

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            list(currentWeek: household.week(containing: context.date))
        }
        .navigationTitle("Chores")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu("Add chores", systemImage: "plus") {
                    Button("Write my own chore", systemImage: "square.and.pencil") { adding = true }
                    Button("Pick from \(ChoreMarketplaceCatalog.all.count) ideas", systemImage: "lightbulb") { showingIdeas = true }
                    Button(
                        store.choreSetup == nil ? "Set up for my home" : "Update home & budget",
                        systemImage: "wand.and.stars"
                    ) { settingUp = true }
                }
            }
        }
        .sheet(isPresented: $showingIdeas) {
            ChoreMarketplaceView(household: household)
                .environment(\.insideMainTabBar, false)
                .environmentObject(store)
        }
        .sheet(isPresented: $settingUp) {
            ChoreSetupView(household: household, answers: store.choreSetup)
                .environment(\.insideMainTabBar, false)
        }
        .sheet(isPresented: $adding) {
            NavigationStack { ChoreEditor(household: household, chore: nil) }
                .environment(\.insideMainTabBar, false)
        }
        .sheet(item: $editingChore) { chore in
            NavigationStack { ChoreEditor(household: household, chore: chore) }
                .environment(\.insideMainTabBar, false)
        }
        .onChange(of: navigationResetToken) { _, _ in
            adding = false
            editingChore = nil
            showingIdeas = false
            settingUp = false
        }
    }

    private func list(currentWeek: String) -> some View {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let chores = store.chores.filter {
            query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) || $0.details?.localizedCaseInsensitiveContains(query) == true
        }
        let rooms = Dictionary(grouping: chores) { ChoreMarketplaceCatalog.category(id: $0.id, title: $0.title) }
        let timesThisWeek = Dictionary(
            store.submissions.filter { $0.week == currentWeek && $0.status != .rejected }.map { ($0.choreId, 1) },
            uniquingKeysWith: +
        )
        return List {
            if let error = choreOperation.error {
                Section { Text(error).font(.footnote).foregroundStyle(Tone.bad.color) }
            }
            ForEach(ChoreCategory.allCases.map(Optional.init) + [nil], id: \.self) { room in
                if let chores = rooms[room] {
                    Section(room?.rawValue ?? (rooms.count > 1 ? "Other chores" : "Your chores")) {
                        ForEach(chores) { row($0, timesThisWeek: timesThisWeek[$0.id] ?? 0) }
                    }
                }
            }
            if !store.archivedChores.isEmpty && query.isEmpty {
                Section {
                    NavigationLink("Archived chores (\(store.archivedChores.count))") { ArchivedChores(household: household) }
                }
            }
        }
        .themedListBackground(themeManager.theme)
        .choreSearch($searchText, among: store.chores.count)
        .refreshable { await store.refresh() }
        .overlay {
            if store.chores.isEmpty && store.archivedChores.isEmpty {
                ContentUnavailableView {
                    Label("No chores yet", systemImage: "checklist")
                } description: {
                    Text("Answer three quick questions to get a list for your home, or add chores one by one.")
                } actions: {
                    Button("Get my chore list") { settingUp = true }.filledButton()
                    Button("Pick from chore ideas") { showingIdeas = true }.buttonStyle(.bordered)
                    Button("Write my own chore") { adding = true }.buttonStyle(.borderless)
                }
            } else if chores.isEmpty && !query.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
    }

    private func row(_ chore: Chore, timesThisWeek: Int) -> some View {
        let notes = [
            chore.dailyLimitScope.limitText(chore.dailyLimit),
            timesThisWeek > 0 ? "\(timesThisWeek)× this week" : nil,
        ].compactMap { $0 }
        return Button { editingChore = chore } label: {
            SplitRow {
                IconTile(chore: chore)
                VStack(alignment: .leading, spacing: 2) {
                    Text(chore.title).font(.body.weight(.semibold))
                    if !notes.isEmpty {
                        Text(notes.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                    }
                }
            } trailing: {
                Text(household.money(chore.amountMinor))
                    .font(.body.weight(.semibold))
                    .monospacedDigit()
                    .fixedSize()
            }
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens it for changes")
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("Archive", role: .destructive) {
                choreOperation.run { try await store.archiveChore(choreId: chore.id) }
            }
        }
    }
}

private struct ArchivedChores: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    let household: Household
    @State private var operation = OperationStatus()

    var body: some View {
        List {
            Section {
                ForEach(store.archivedChores) { chore in
                    SplitRow {
                        IconTile(chore: chore)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(chore.title)
                            Text(household.money(chore.amountMinor)).font(.caption).foregroundStyle(.secondary)
                        }
                    } trailing: {
                        Button("Restore") {
                            operation.run { try await store.restoreChore(choreId: chore.id) }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(operation.busy)
                        .accessibilityLabel("Restore \(chore.title)")
                    }
                }
                OperationFeedback(status: operation)
            } footer: {
                Text("Nobody can do archived chores. Rewards already earned from them stay.")
            }
        }
        .themedListBackground(themeManager.theme)
        .overlay {
            if store.archivedChores.isEmpty { ContentUnavailableView("Nothing archived", systemImage: "archivebox") }
        }
        .navigationTitle("Archived chores")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct ChoreEditor: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    @Environment(\.dismiss) private var dismiss
    let household: Household
    let chore: Chore?
    let template: ChoreTemplate?
    let offersIdeas: Bool
    @State private var draftChoreID = UUID().uuidString
    @State private var title: String
    @State private var amount: String
    @State private var details: String
    @State private var dailyLimit: Int
    @State private var dailyLimitScope: DailyLimitScope
    /// -1 = use admin default (nil); 0 = off; >0 = custom minutes.
    @State private var shortThresholdChoice: Int
    @State private var choosingTemplate = false
    @State private var confirmingArchive = false
    @State private var operation = OperationStatus()
    @FocusState private var titleFocused: Bool

    /// `templateMinor` is what `template` should pay.
    init(
        household: Household,
        chore: Chore?,
        template: ChoreTemplate? = nil,
        templateMinor: Int? = nil
    ) {
        self.household = household
        self.chore = chore
        self.template = template
        offersIdeas = chore == nil && template == nil
        let initialMinor = chore?.amountMinor ?? templateMinor
        _title = State(initialValue: chore?.title ?? template?.title ?? "")
        _amount = State(initialValue: initialMinor.map { household.amountText($0) } ?? "")
        _details = State(initialValue: chore?.details ?? template?.instructions ?? "")
        _dailyLimit = State(initialValue: chore != nil ? (chore?.dailyLimit ?? 0) : (template?.dailyLimit ?? 1))
        _dailyLimitScope = State(initialValue: chore?.dailyLimitScope ?? template?.dailyLimitScope ?? .household)
        _shortThresholdChoice = State(initialValue: chore?.shortTaskThresholdMinutes ?? -1)
    }

    private func apply(_ template: ChoreTemplate, minor: Int) {
        title = template.title
        amount = household.amountText(minor)
        details = template.instructions
        dailyLimit = template.dailyLimit ?? 1
        dailyLimitScope = template.dailyLimitScope
    }

    var body: some View {
        let missingTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let missingAmount = amount.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let missingHint: String? = {
            if missingTitle && missingAmount { return "Add a name and a reward to save it." }
            if missingTitle { return "Add a name to save it." }
            if missingAmount { return "Add a reward to save it." }
            return nil
        }()
        let canSave = !missingTitle && !missingAmount && !operation.busy
        Form {
            if offersIdeas {
                Section {
                    Button {
                        titleFocused = false
                        choosingTemplate = true
                    } label: {
                        Label("Choose from chore ideas", systemImage: "lightbulb")
                    }
                    .disabled(operation.busy)
                } footer: {
                    Text("Pick one of \(ChoreMarketplaceCatalog.all.count) ideas to fill in this form, or write your own below.")
                }
            }
            Section {
                TextField("Chore name", text: $title)
                    .focused($titleFocused)
                HStack {
                    Text(household.currency)
                        .foregroundStyle(.secondary)
                        .font(.subheadline.weight(.medium))
                    TextField("Reward (\(household.currency))", text: $amount)
                        .keyboardType(.decimalPad)
                }
            } header: {
                Text("Chore")
            } footer: {
                if let missingHint {
                    Label(missingHint, systemImage: "info.circle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            Section {
                TextField("What “done” looks like…", text: $details, axis: .vertical)
                    .lineLimit(2...4)
                Picker("How often", selection: $dailyLimit) {
                    Text("No limit").tag(0)
                    Text("Once a day").tag(1)
                    Text("Twice a day").tag(2)
                    Text("3 times a day").tag(3)
                    Text("5 times a day").tag(5)
                }
                if dailyLimit > 0 {
                    Picker("Limit applies to", selection: $dailyLimitScope) {
                        ForEach(DailyLimitScope.allCases.reversed(), id: \.self) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
                Picker("Flag quick finishes", selection: $shortThresholdChoice) {
                    Text(store.quickFinishMinutes == 0 ? "House rule (off)" : "House rule (\(store.quickFinishMinutes) min)").tag(-1)
                    Text("Off").tag(0)
                    Text("Under 2 min").tag(2)
                    Text("Under 3 min").tag(3)
                    Text("Under 5 min").tag(5)
                    Text("Under 10 min").tag(10)
                    Text("Under 15 min").tag(15)
                }
            } header: {
                Text("Optional details")
            } footer: {
                if dailyLimit > 0 {
                    Text(dailyLimitScope == .household
                        ? "Whole family: good for shared chores, like taking out the trash. The first to do it earns it."
                        : "Each child: good for personal chores, like making a bed. Everyone can earn it.")
                }
            }
            if let chore {
                Section {
                    Button("Archive chore", role: .destructive) { confirmingArchive = true }
                        .disabled(operation.busy)
                        .confirmationDialog("Archive \(chore.title)?", isPresented: $confirmingArchive, titleVisibility: .visible) {
                            Button("Archive chore", role: .destructive) {
                                operation.run {
                                    try await store.archiveChore(choreId: chore.id)
                                    dismiss()
                                }
                            }
                        } message: {
                            Text("Nobody can do it anymore. You can restore it anytime, and rewards already earned from it stay.")
                        }
                }
            }
            OperationFeedback(status: operation)
        }
        .themedListBackground(themeManager.theme)
        .keyboardDoneToolbar()
        .navigationTitle(chore != nil ? "Edit chore" : (template != nil ? "Add chore" : "New chore"))
        .navigationBarTitleDisplayMode(.inline)
        .interactiveDismissDisabled(operation.busy)
        .onAppear {
            if chore == nil && template == nil { titleFocused = true }
        }
        .sheet(isPresented: $choosingTemplate) {
            ChoreMarketplaceView(household: household, onSelect: apply)
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(operation.busy) }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    operation.run {
                        try await store.saveChore(
                            choreId: chore?.id ?? draftChoreID,
                            isNew: chore == nil,
                            title: title,
                            amountMinor: try household.minorUnits(amount),
                            details: details,
                            dailyLimit: dailyLimit > 0 ? dailyLimit : nil,
                            dailyLimitScope: dailyLimitScope,
                            shortTaskThresholdMinutes: shortThresholdChoice >= 0 ? shortThresholdChoice : nil
                        )
                        dismiss()
                    }
                }.disabled(!canSave)
            }
        }
    }
}
