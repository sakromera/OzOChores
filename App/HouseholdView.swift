import CloudKit
import SwiftUI
import UIKit
import UserNotifications

struct HouseholdView: View {
    @EnvironmentObject private var store: ChoresStore
    let household: Household
    let member: Member
    @State private var selectedTab: MainTab = {
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--tab-chores") { return .chores }
        if args.contains("--tab-rewards") { return .rewards }
        #endif
        return .home
    }()
    @State private var selectedRewardMemberID: String?
    @State private var showingSettings = false

    var body: some View {
        let pendingCount = member.isAdmin ? store.submissions.filter { $0.status == .pending }.count : 0

        TabView(selection: $selectedTab) {
            NavigationStack {
                HomeView(
                    household: household,
                    member: member,
                    selectedTab: $selectedTab,
                    selectedRewardMemberID: $selectedRewardMemberID,
                    onOpenSettings: { showingSettings = true }
                )
            }
            .tabItem { Label("Home", systemImage: "house") }
            .tag(MainTab.home)
            .badge(pendingCount)

            NavigationStack {
                ChoreCatalog(
                    household: household,
                    isAdmin: member.isAdmin,
                    onOpenSettings: { showingSettings = true }
                )
            }
            .tabItem { Label("Chores", systemImage: "checklist") }
            .tag(MainTab.chores)

            NavigationStack {
                RewardsView(
                    household: household,
                    isAdmin: member.isAdmin,
                    selectedMember: $selectedRewardMemberID,
                    onOpenSettings: { showingSettings = true }
                )
            }
            .tabItem { Label("Rewards", systemImage: "gift") }
            .tag(MainTab.rewards)
        }
        .sheet(isPresented: $showingSettings) {
            NavigationStack {
                HouseholdSettings(household: household, member: member)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showingSettings = false }
                        }
                    }
            }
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

private struct HouseholdSettings: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    @Environment(\.scenePhase) private var scenePhase
    let household: Household
    let member: Member
    @State private var inviteOperation = OperationStatus()
    @State private var syncOperation = OperationStatus()
    @State private var membershipOperation = OperationStatus()
    @State private var shareSession: ShareSession?
    @State private var linkInviteSession: LinkInviteSession?
    @State private var pendingOpenManageSharing = false
    @State private var confirmLeave = false
    @State private var confirmDelete = false
    @State private var memberToRemove: Member?
    @State private var notificationStatus: UNAuthorizationStatus = .notDetermined
    @ObservedObject private var notifications = HouseholdNotificationManager.shared

    var body: some View {
        Form {
            Section("Household") {
                LabeledContent("Name", value: household.name)
                LabeledContent("Currency", value: household.currency)
                LabeledContent("Time zone", value: household.localizedTimeZoneName)
                Text("Reward weeks start on Sunday. Payments happen outside the app.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if member.isAdmin {
                Section {
                    ForEach(store.members) { person in
                        let isOwnerPerson = person.id == household.adminUid
                        LabeledContent {
                            Text(isOwnerPerson ? "Owner · Admin" : (person.isAdmin ? "Co-Admin" : "Member"))
                                .foregroundStyle(.secondary)
                        } label: {
                            Text(person.displayName)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            if store.isOwner && !isOwnerPerson {
                                Button("Remove", role: .destructive) {
                                    memberToRemove = person
                                }
                                Button(person.isAdmin ? "Make Member" : "Make Admin") {
                                    inviteOperation.run {
                                        try await store.updateMemberRole(memberId: person.id, isAdmin: !person.isAdmin)
                                    }
                                }
                                .tint(.blue)
                            }
                        }
                    }
                    if store.supportsSharing && store.isOwner {
                        if store.shareLinkActive {
                            Label("Invite link is currently active", systemImage: "link.circle.fill")
                                .font(.footnote)
                                .foregroundStyle(.orange)
                        }
                        Button("Tap phones to invite", systemImage: "iphone.radiowaves.left.and.right") {
                            inviteOperation.run {
                                let (url, _, _) = try await store.fetchOrCreateLinkShare()
                                linkInviteSession = LinkInviteSession(url: url)
                            }
                        }.disabled(inviteOperation.busy)
                        Button("Manage iCloud sharing", systemImage: "person.2.badge.gearshape") {
                            inviteOperation.run {
                                let (share, container) = try await store.fetchOrCreateShare()
                                shareSession = ShareSession(share: share, container: container)
                            }
                        }.disabled(inviteOperation.busy)
                    }
                    OperationFeedback(status: inviteOperation)
                } header: {
                    Text("Members")
                } footer: {
                    if store.isOwner {
                        Text("Swipe a member left to promote them to Co-Admin or remove them. Hold two iPhones together (in-app proximity tap or AirDrop), scan the QR code, or use Manage iCloud sharing for private per-person invites.")
                    }
                }
                if !store.formerMembers.isEmpty {
                    Section("Former members") {
                        ForEach(store.formerMembers) { person in
                            LabeledContent(person.displayName, value: "Removed")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Section("Appearance") {
                NavigationLink {
                    ThemePickerView(household: household)
                } label: {
                    HStack(spacing: 12) {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(themeManager.theme.heroGradient)
                            .frame(width: 28, height: 28)
                            .overlay(
                                Image(systemName: "paintpalette.fill")
                                    .font(.caption)
                                    .foregroundStyle(.white)
                            )
                        LabeledContent("Theme", value: themeManager.theme.name)
                    }
                }
            }
            Section {
                LabeledContent("Alerts", value: notificationStatusLabel)
                LabeledContent("Background push", value: notifications.pushStatus.label)
                if case .failed(let message) = notifications.pushStatus {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                if notificationStatus == .notDetermined {
                    Button("Enable notifications", systemImage: "bell.badge") {
                        Task {
                            notificationStatus = await HouseholdNotificationManager.shared.requestAuthorizationExplicitly()
                        }
                    }
                } else if notificationStatus == .denied {
                    Button("Open Notification Settings", systemImage: "gear") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }
                }
            } header: {
                Text("Notifications")
            } footer: {
                Text(member.isAdmin
                    ? "Get notified when members submit chores or join, and when another admin approves, rejects, records deductions, or marks weeks paid."
                    : "Get notified when chores are approved, rejected, paid, deducted, or added by the admin.")
            }
            Section("iCloud Sync") {
                LabeledContent("Signed in as", value: member.displayName)
                if let synced = store.lastSyncedAt {
                    LabeledContent("Last synced", value: synced.formatted(date: .abbreviated, time: .shortened))
                }
                if let syncError = store.syncError {
                    Text(syncError).foregroundStyle(.red).font(.footnote)
                }
                Button("Sync now", systemImage: "arrow.clockwise") {
                    syncOperation.run { await store.refresh() }
                }.disabled(syncOperation.busy)
                OperationFeedback(status: syncOperation)
            }
            Section("Household Access") {
                if store.isOwner {
                    Button("Delete household", systemImage: "trash", role: .destructive) {
                        confirmDelete = true
                    }
                    .disabled(membershipOperation.busy)
                } else {
                    Button("Leave household", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                        confirmLeave = true
                    }
                    .disabled(membershipOperation.busy)
                }
                OperationFeedback(status: membershipOperation)
            }
        }
        .themedListBackground(themeManager.theme)
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            notificationStatus = await HouseholdNotificationManager.shared.authorizationStatus()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task {
                    notificationStatus = await HouseholdNotificationManager.shared.authorizationStatus()
                }
            }
        }
        .sheet(item: $linkInviteSession, onDismiss: {
            if pendingOpenManageSharing {
                pendingOpenManageSharing = false
                inviteOperation.run {
                    let (share, container) = try await store.fetchOrCreateShare()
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
        .confirmationDialog(
            "Remove \(memberToRemove?.displayName ?? "member")?",
            isPresented: Binding(get: { memberToRemove != nil }, set: { if !$0 { memberToRemove = nil } }),
            titleVisibility: .visible,
            presenting: memberToRemove
        ) { person in
            Button("Remove from household", role: .destructive) {
                inviteOperation.run {
                    try await store.removeMember(memberId: person.id)
                }
            }
        } message: { person in
            Text("\(person.displayName) will no longer appear in active rewards or submit chores. Also remove them in Manage iCloud sharing to revoke iCloud zone access.")
        }
        .confirmationDialog("Leave \(household.name)?", isPresented: $confirmLeave, titleVisibility: .visible) {
            Button("Leave household", role: .destructive) {
                membershipOperation.run {
                    try await store.leaveHousehold()
                }
            }
        } message: {
            Text("You will disconnect from \(household.name) on this iCloud account and return to setup. Past records remain with the family admin.")
        }
        .confirmationDialog("Delete \(household.name)?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete household permanently", role: .destructive) {
                membershipOperation.run {
                    try await store.deleteHousehold()
                }
            }
        } message: {
            Text("This permanently deletes all chores, photos, submissions, and reward history for every member in iCloud.")
        }
    }

    private var notificationStatusLabel: String {
        switch notificationStatus {
        case .authorized, .provisional, .ephemeral: "On"
        case .denied: "Off"
        default: "Not set"
        }
    }
}

private struct ChoreCatalog: View {
    private enum AdminFilter: String, CaseIterable, Identifiable {
        case active = "Active"
        case archived = "Archived"
        case all = "All"
        var id: String { rawValue }
    }

    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    let household: Household
    let isAdmin: Bool
    let onOpenSettings: () -> Void
    @State private var adding = false
    @State private var editingChore: Chore?
    @State private var showingMarketplace = false
    @State private var adminFilter: AdminFilter = .active
    @State private var searchText = ""
    @State private var choreOperation = OperationStatus()

    private func matchesSearch(_ chore: Chore) -> Bool {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return true }
        return chore.title.localizedCaseInsensitiveContains(query)
            || (chore.details?.localizedCaseInsensitiveContains(query) ?? false)
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let now = context.date
            let todayKey = household.dayKey(for: now)
            let currentWeek = household.week(containing: now)
            let submittedTodayIDs = Set(
                store.submissions
                    .filter { $0.uid == store.uid && $0.status != .rejected && household.dayKey(for: $0.completedAt) == todayKey }
                    .map(\.choreId)
            )
            let weeklyCountByChoreID: [String: Int] = isAdmin
                ? Dictionary(
                    store.submissions
                        .filter { $0.week == currentWeek && $0.status != .rejected }
                        .map { ($0.choreId, 1) },
                    uniquingKeysWith: +
                )
                : [:]
            let filteredActive = store.chores.filter(matchesSearch)
            let memberAvailable = isAdmin
                ? filteredActive
                : filteredActive.filter { !store.isDailyLimitReached(for: $0, on: now, household: household) }
            let memberDoneToday = isAdmin
                ? []
                : filteredActive.filter { store.isDailyLimitReached(for: $0, on: now, household: household) }
            let filteredArchived = isAdmin ? store.archivedChores.filter(matchesSearch) : []
            let showActiveSection = !isAdmin || adminFilter == .active || adminFilter == .all
            let showArchivedSection = isAdmin && !store.archivedChores.isEmpty && (adminFilter == .archived || adminFilter == .all)
            let hasAnyChores = !store.chores.isEmpty || (isAdmin && !store.archivedChores.isEmpty)

            List {
                if isAdmin && hasAnyChores {
                    Section {
                        Button {
                            showingMarketplace = true
                        } label: {
                            HStack(spacing: 12) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(themeManager.theme.heroGradient)
                                        .frame(width: 38, height: 38)
                                    Image(systemName: "storefront.fill")
                                        .foregroundStyle(.white)
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Chore Marketplace")
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text("Browse \(ChoreMarketplaceCatalog.all.count) common family chores & customize rewards")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .buttonStyle(.plain)
                    }

                    if !store.archivedChores.isEmpty {
                        Section {
                            Picker("Show chores", selection: $adminFilter) {
                                Text("Active (\(store.chores.count))").tag(AdminFilter.active)
                                Text("Archived (\(store.archivedChores.count))").tag(AdminFilter.archived)
                                Text("All (\(store.chores.count + store.archivedChores.count))").tag(AdminFilter.all)
                            }
                            .pickerStyle(.segmented)
                            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                            .listRowBackground(Color.clear)
                        }
                    }
                }

                if isAdmin {
                    if showActiveSection && !filteredActive.isEmpty {
                        Section("Active chores (\(filteredActive.count))") {
                            ForEach(filteredActive) { chore in
                                choreRow(
                                    chore,
                                    submittedTodayIDs: submittedTodayIDs,
                                    weeklyCompletions: weeklyCountByChoreID[chore.id] ?? 0
                                )
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    Button("Archive", role: .destructive) {
                                        choreOperation.run {
                                            try await store.archiveChore(choreId: chore.id)
                                        }
                                    }
                                    Button("Edit") {
                                        editingChore = chore
                                    }
                                    .tint(.blue)
                                }
                            }
                        }
                    } else if showActiveSection && !store.chores.isEmpty && !searchText.isEmpty && (!showArchivedSection || filteredArchived.isEmpty) {
                        Section {
                            ContentUnavailableView(
                                "No matching chores",
                                systemImage: "magnifyingglass",
                                description: Text("Try a different search term or add a new chore.")
                            )
                            .listRowBackground(Color.clear)
                        }
                    } else if adminFilter == .active && store.chores.isEmpty && !store.archivedChores.isEmpty {
                        Section("Active chores (0)") {
                            Text("No active chores. Switch to Archived to restore a chore, or tap + to add one.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if showArchivedSection {
                        Section("Archived chores (\(filteredArchived.count))") {
                            if filteredArchived.isEmpty {
                                Text("No archived chores match your search.")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            } else {
                                ForEach(filteredArchived) { chore in
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(chore.title).foregroundStyle(.secondary)
                                            Text(household.money(chore.amountMinor))
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Button("Restore") {
                                            choreOperation.run {
                                                try await store.restoreChore(choreId: chore.id)
                                            }
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                        .disabled(choreOperation.busy)
                                    }
                                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                        Button("Restore") {
                                            choreOperation.run {
                                                try await store.restoreChore(choreId: chore.id)
                                            }
                                        }
                                        .tint(.green)
                                    }
                                }
                            }
                        }
                    }
                } else {
                    if filteredActive.isEmpty && !store.chores.isEmpty && !searchText.isEmpty {
                        Section {
                            ContentUnavailableView(
                                "No matching chores",
                                systemImage: "magnifyingglass",
                                description: Text("Try a different search term.")
                            )
                            .listRowBackground(Color.clear)
                        }
                    } else {
                        if !memberAvailable.isEmpty {
                            Section(memberDoneToday.isEmpty ? "" : "Available today (\(memberAvailable.count))") {
                                ForEach(memberAvailable) { chore in
                                    choreRow(
                                        chore,
                                        submittedTodayIDs: submittedTodayIDs,
                                        weeklyCompletions: 0
                                    )
                                }
                            }
                        } else if !memberDoneToday.isEmpty && searchText.isEmpty {
                            Section("Available today") {
                                Label("All chores for today are done! Check back tomorrow.", systemImage: "checkmark.seal.fill")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        if !memberDoneToday.isEmpty {
                            Section("Done today (\(memberDoneToday.count))") {
                                ForEach(memberDoneToday) { chore in
                                    doneTodayChoreRow(
                                        chore,
                                        doneByMe: submittedTodayIDs.contains(chore.id)
                                    )
                                }
                            }
                        }
                    }
                }

                if choreOperation.error != nil {
                    Section {
                        OperationFeedback(status: choreOperation)
                    }
                }
            }
            .themedListBackground(themeManager.theme)
            .searchable(text: $searchText, prompt: "Search chores")
            .onChange(of: store.archivedChores.isEmpty) { _, isEmpty in
                if isEmpty && adminFilter != .active {
                    adminFilter = .active
                }
            }
            .refreshable { await store.refresh() }
            .overlay {
                if !hasAnyChores {
                    ContentUnavailableView {
                        Label("No chores yet", systemImage: "checklist")
                    } description: {
                        Text(isAdmin ? "Pick from common family chores in the Marketplace or create your own." : "Your family admin hasn’t added any chores yet.")
                    } actions: {
                        if isAdmin {
                            Button("Browse Chore Marketplace") { showingMarketplace = true }
                                .buttonStyle(.borderedProminent)
                            Button("Create custom chore") { adding = true }
                                .buttonStyle(.bordered)
                        }
                    }
                }
            }
        }
        .navigationTitle("Chores")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if isAdmin {
                    Button("Add chore", systemImage: "plus") { adding = true }
                }
                Button("Settings", systemImage: "gearshape", action: onOpenSettings)
            }
        }
        .sheet(isPresented: $showingMarketplace) {
            ChoreMarketplaceView(household: household)
                .environmentObject(store)
        }
        .sheet(isPresented: $adding) {
            NavigationStack { ChoreEditor(household: household, chore: nil) }
        }
        .sheet(item: $editingChore) { chore in
            NavigationStack { ChoreEditor(household: household, chore: chore) }
        }
    }

    private func doneTodayChoreRow(_ chore: Chore, doneByMe: Bool) -> some View {
        let badgeText = doneByMe ? "Done by you" : "Done today"
        let badgeColor: Color = doneByMe ? .green : .secondary
        return HStack(alignment: .center, spacing: 12) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(badgeColor)
                .font(.body)
            VStack(alignment: .leading, spacing: 4) {
                Text(chore.title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    if let limit = chore.dailyLimit {
                        HStack(spacing: 3) {
                            Image(systemName: "repeat")
                            Text("Max \(limit)/day · \(chore.dailyLimitScope.shortLabel)").lineLimit(1)
                        }
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: true, vertical: false)
                    }
                    Text(badgeText)
                        .font(.caption2.weight(.semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(badgeColor.opacity(0.15), in: Capsule())
                        .foregroundStyle(badgeColor)
                }
            }
            Spacer(minLength: 8)
            Text(household.money(chore.amountMinor))
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .layoutPriority(1)
                .foregroundStyle(.secondary)
        }
        .opacity(0.72)
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Already completed for today and unavailable to select")
    }

    private func choreRow(_ chore: Chore, submittedTodayIDs: Set<String>, weeklyCompletions: Int) -> some View {
        NavigationLink {
            if isAdmin {
                ChoreDetails(household: household, chore: chore)
            } else {
                SubmissionForm(household: household, chore: chore)
            }
        } label: {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(chore.title)
                        .font(.body.weight(.medium))
                    if let details = chore.details, !details.isEmpty {
                        Text(details)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    HStack(spacing: 8) {
                        if let limit = chore.dailyLimit {
                            HStack(spacing: 3) {
                                Image(systemName: "repeat")
                                Text("Max \(limit)/day · \(chore.dailyLimitScope.shortLabel)").lineLimit(1)
                            }
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: true, vertical: false)
                        }
                        if isAdmin && weeklyCompletions > 0 {
                            HStack(spacing: 3) {
                                Image(systemName: "checkmark.circle")
                                Text("\(weeklyCompletions)× this week").lineLimit(1)
                            }
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: true, vertical: false)
                        }
                        if !isAdmin {
                            if store.draftChoreIDs.contains(chore.id) {
                                Text("Draft saved")
                                    .font(.caption2.weight(.semibold))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.orange.opacity(0.15), in: Capsule())
                                    .foregroundStyle(.orange)
                            } else if submittedTodayIDs.contains(chore.id) {
                                Text("Submitted today")
                                    .font(.caption2.weight(.semibold))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.green.opacity(0.15), in: Capsule())
                                    .foregroundStyle(.green)
                            }
                        }
                    }
                }
                Spacer(minLength: 8)
                Text(household.money(chore.amountMinor))
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .layoutPriority(1)
                    .foregroundStyle(.tint)
            }
        }
    }
}

struct ChoreDetails: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    @Environment(\.dismiss) private var dismiss
    let household: Household
    let chore: Chore
    @State private var editing = false
    @State private var confirming = false
    @State private var operation = OperationStatus()

    var body: some View {
        if let current = store.chores.first(where: { $0.id == chore.id }) {
            Form {
                Section("Chore details") {
                    LabeledContent("Reward per completion", value: household.money(current.amountMinor))
                    if let details = current.details, !details.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Instructions").font(.caption).foregroundStyle(.secondary)
                            Text(details)
                        }
                    }
                    LabeledContent(
                        "Daily limit",
                        value: current.dailyLimit.map { "\($0) per day (\(current.dailyLimitScope.title.lowercased()))" } ?? "Unlimited"
                    )
                    Text("Family members select this chore with its assigned reward value and submit before and after photos for your review.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section("Manage chore") {
                    Button("Edit chore") { editing = true }
                    Button("Archive chore", role: .destructive) { confirming = true }
                        .disabled(operation.busy)
                    OperationFeedback(status: operation)
                }
            }
            .themedListBackground(themeManager.theme)
            .navigationTitle(current.title)
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $editing) { NavigationStack { ChoreEditor(household: household, chore: current) } }
            .confirmationDialog("Archive \(current.title)?", isPresented: $confirming, titleVisibility: .visible) {
                Button("Archive chore", role: .destructive) {
                    operation.run {
                        try await store.archiveChore(choreId: current.id)
                        dismiss()
                    }
                }
            } message: {
                Text("It will no longer be available to submit, and can be restored anytime from Archived chores. Past submissions keep their rewards.")
            }
        } else {
            ContentUnavailableView("Chore archived", systemImage: "archivebox")
        }
    }
}

struct ChoreEditor: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    @Environment(\.dismiss) private var dismiss
    let household: Household
    let chore: Chore?
    let template: ChoreTemplate?
    @State private var draftChoreID = UUID().uuidString
    @State private var title: String
    @State private var amount: String
    @State private var details: String
    @State private var dailyLimit: Int
    @State private var dailyLimitScope: DailyLimitScope
    @State private var operation = OperationStatus()
    @FocusState private var titleFocused: Bool

    init(household: Household, chore: Chore?, template: ChoreTemplate? = nil) {
        self.household = household
        self.chore = chore
        self.template = template
        let initialMinor = chore?.amountMinor ?? template?.suggestedMinor(for: household)
        _title = State(initialValue: chore?.title ?? template?.title ?? "")
        _amount = State(initialValue: initialMinor.map {
            (Decimal($0) / household.scale).formatted(.number.grouping(.never))
        } ?? "")
        _details = State(initialValue: chore?.details ?? template?.instructions ?? "")
        _dailyLimit = State(initialValue: chore != nil ? (chore?.dailyLimit ?? 0) : (template?.dailyLimit ?? 1))
        _dailyLimitScope = State(initialValue: chore?.dailyLimitScope ?? template?.dailyLimitScope ?? .household)
    }

    var body: some View {
        let canSave = !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !amount.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !operation.busy
        Form {
            Section("Chore") {
                TextField("Chore name", text: $title)
                    .focused($titleFocused)
                HStack {
                    Text(household.currency)
                        .foregroundStyle(.secondary)
                        .font(.subheadline.weight(.medium))
                    TextField("Reward (\(household.currency))", text: $amount)
                        .keyboardType(.decimalPad)
                }
            }
            Section {
                TextField("What “done” looks like…", text: $details, axis: .vertical)
                    .lineLimit(2...4)
                Picker("Daily limit", selection: $dailyLimit) {
                    Text("Unlimited").tag(0)
                    Text("1× per day").tag(1)
                    Text("2× per day").tag(2)
                    Text("3× per day").tag(3)
                    Text("5× per day").tag(5)
                }
                if dailyLimit > 0 {
                    Picker("Limit applies to", selection: $dailyLimitScope) {
                        Text("Whole family").tag(DailyLimitScope.household)
                        Text("Each member").tag(DailyLimitScope.perMember)
                    }
                    .pickerStyle(.segmented)
                }
            } header: {
                Text("Optional details")
            } footer: {
                if dailyLimit > 0 {
                    Text(dailyLimitScope == .household
                        ? "Whole family: all members combined can submit this chore up to \(dailyLimit) time\(dailyLimit == 1 ? "" : "s") per day (great for shared chores like Kitchen Cleanup or Trash)."
                        : "Each member: every family member can submit this chore up to \(dailyLimit) time\(dailyLimit == 1 ? "" : "s") per day (great for personal chores like Make Your Bed).")
                }
            }
            OperationFeedback(status: operation)
        }
        .themedListBackground(themeManager.theme)
        .navigationTitle(chore != nil ? "Edit chore" : (template != nil ? "Customize chore" : "New chore"))
        .navigationBarTitleDisplayMode(.inline)
        .interactiveDismissDisabled(operation.busy)
        .onAppear {
            if chore == nil && template == nil { titleFocused = true }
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
                            dailyLimitScope: dailyLimitScope
                        )
                        dismiss()
                    }
                }.disabled(!canSave)
            }
        }
    }
}
