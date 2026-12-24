import CloudKit
import SwiftUI
import UIKit
import UserNotifications

struct HouseholdView: View {
    private enum HomeRoute: Hashable {
        case submission(id: String)
        case incident(id: String)
    }

    private enum ChoresRoute: Hashable {
        case chore(id: String)
    }

    private enum RewardsRoute: Hashable {
        case rewardWeek(memberUID: String, weekKey: String)
    }

    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var notificationInbox: NotificationRouteInbox
    @EnvironmentObject private var themeManager: ThemeManager
    @Environment(\.colorScheme) private var colorScheme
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
    @State private var homePath = NavigationPath()
    @State private var choresPath = NavigationPath()
    @State private var rewardsPath = NavigationPath()
    @State private var homeStackID = UUID()
    @State private var choresStackID = UUID()
    @State private var rewardsStackID = UUID()
    @State private var settingsStackID = UUID()
    @State private var navigationResetToken = UUID()
    @State private var pendingRouteTask: Task<Void, Never>?
    @State private var selectedRewardMemberID: String?
    @State private var showingSettings = false

    private var liveIsAdmin: Bool {
        guard let uid = store.uid else { return member.isAdmin }
        return store.isOwner || (store.memberRecord(for: uid)?.isAdmin ?? member.isAdmin)
    }

    var body: some View {
        let pendingCount = liveIsAdmin ? store.pendingReviewCount : 0
        let tabSurface = themeManager.theme.canvas(for: colorScheme)

        TabView(selection: $selectedTab) {
            Group {
                NavigationStack(path: $homePath) {
                    HomeView(
                        household: household,
                        member: member,
                        selectedTab: $selectedTab,
                        selectedRewardMemberID: $selectedRewardMemberID,
                        navigationResetToken: navigationResetToken,
                        onOpenSettings: { showingSettings = true }
                    )
                    .navigationDestination(for: HomeRoute.self) { route in
                        switch route {
                        case .submission(let id):
                            SubmissionDetails(
                                household: household,
                                submissionID: id,
                                reviewing: liveIsAdmin
                            )
                        case .incident(let id):
                            IncidentDetails(household: household, incidentID: id)
                        }
                    }
                }
                .id(homeStackID)
            }
            .toolbarBackground(tabSurface, for: .tabBar)
            .toolbarBackground(.visible, for: .tabBar)
            .tabItem { Label("Home", systemImage: "house") }
            .tag(MainTab.home)
            .badge(pendingCount)

            Group {
                NavigationStack(path: $choresPath) {
                    ChoreCatalog(
                        household: household,
                        isAdmin: liveIsAdmin,
                        navigationResetToken: navigationResetToken,
                        onOpenSettings: { showingSettings = true }
                    )
                    .navigationDestination(for: ChoresRoute.self) { route in
                        switch route {
                        case .chore(let id):
                            ChoreNotificationDestinationView(
                                household: household,
                                choreID: id,
                                fallbackIsAdmin: member.isAdmin
                            )
                        }
                    }
                }
                .id(choresStackID)
            }
            .toolbarBackground(tabSurface, for: .tabBar)
            .toolbarBackground(.visible, for: .tabBar)
            .tabItem { Label("Chores", systemImage: "checklist") }
            .tag(MainTab.chores)

            Group {
                NavigationStack(path: $rewardsPath) {
                    RewardsView(
                        household: household,
                        isAdmin: liveIsAdmin,
                        selectedMember: $selectedRewardMemberID,
                        navigationResetToken: navigationResetToken,
                        onOpenSettings: { showingSettings = true }
                    )
                    .navigationDestination(for: RewardsRoute.self) { route in
                        switch route {
                        case .rewardWeek(let memberUID, let weekKey):
                            RewardWeekDetailView(
                                household: household,
                                memberUID: memberUID,
                                weekKey: weekKey,
                                isAdmin: liveIsAdmin
                            )
                        }
                    }
                }
                .id(rewardsStackID)
            }
            .toolbarBackground(tabSurface, for: .tabBar)
            .toolbarBackground(.visible, for: .tabBar)
            .tabItem { Label("Rewards", systemImage: "gift") }
            .tag(MainTab.rewards)
        }
        .environment(\.insideMainTabBar, true)
        .onAppear { handlePendingNotificationIfNeeded() }
        .onChange(of: notificationInbox.pending) { _, _ in
            handlePendingNotificationIfNeeded()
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
        let dismissingSettings = showingSettings && !keepSettingsOpen
        if !keepSettingsOpen {
            showingSettings = false
        } else {
            settingsStackID = UUID()
        }
        homePath = NavigationPath()
        choresPath = NavigationPath()
        rewardsPath = NavigationPath()
        homeStackID = UUID()
        choresStackID = UUID()
        rewardsStackID = UUID()
        navigationResetToken = UUID()

        let settleDelayMs: Int = dismissingSettings ? 220 : 150

        switch pending.route {
        case .home:
            selectedTab = .home
        case .chores:
            selectedTab = .chores
        case .rewards:
            selectedTab = .rewards
        case .settings:
            selectedTab = .home
            if !keepSettingsOpen {
                pendingRouteTask = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(settleDelayMs))
                    guard !Task.isCancelled else { return }
                    showingSettings = true
                }
            }
        case .submission(let id):
            let switchingTab = selectedTab != .home
            selectedTab = .home
            pendingRouteTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(switchingTab ? max(settleDelayMs, 150) : settleDelayMs))
                guard !Task.isCancelled else { return }
                let existing = store.submissions.first { $0.id == id }
                let needsAdminCheck = !store.isOwner && liveIsAdmin && (existing == nil || existing?.uid != store.uid)
                if needsAdminCheck {
                    await store.refresh()
                    guard !Task.isCancelled else { return }
                }
                if let resolved = store.submissions.first(where: { $0.id == id }),
                   !liveIsAdmin && resolved.uid != store.uid {
                    return
                }
                homePath.append(HomeRoute.submission(id: id))
            }
        case .incident(let id):
            selectedTab = .home
            pendingRouteTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(settleDelayMs))
                guard !Task.isCancelled else { return }
                homePath.append(HomeRoute.incident(id: id))
            }
        case .chore(let id):
            let switchingTab = selectedTab != .chores
            selectedTab = .chores
            pendingRouteTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(switchingTab ? max(settleDelayMs, 150) : settleDelayMs))
                guard !Task.isCancelled else { return }
                if !store.isOwner && liveIsAdmin {
                    await store.refresh()
                    guard !Task.isCancelled else { return }
                }
                choresPath.append(ChoresRoute.chore(id: id))
            }
        case .rewardWeek(let memberUID, let weekKey):
            let switchingTab = selectedTab != .rewards
            selectedTab = .rewards
            pendingRouteTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(switchingTab ? max(settleDelayMs, 150) : settleDelayMs))
                guard !Task.isCancelled else { return }
                let targetsOtherMember = memberUID != (store.uid ?? member.id)
                if targetsOtherMember && !store.isOwner && liveIsAdmin {
                    await store.refresh()
                    guard !Task.isCancelled else { return }
                }
                guard liveIsAdmin || memberUID == (store.uid ?? member.id) else {
                    return
                }
                if liveIsAdmin {
                    selectedRewardMemberID = memberUID
                }
                rewardsPath.append(RewardsRoute.rewardWeek(memberUID: memberUID, weekKey: weekKey))
            }
        }
    }
}

private struct ChoreNotificationDestinationView: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    let household: Household
    let choreID: String
    let fallbackIsAdmin: Bool
    @State private var loadState: LoadState = .loading
    @State private var retryToken = UUID()

    private enum LoadState: Equatable {
        case loading
        case failed(String)
        case notFound
    }

    private var liveIsAdmin: Bool {
        guard let uid = store.uid else { return fallbackIsAdmin }
        return store.isOwner || (store.memberRecord(for: uid)?.isAdmin ?? fallbackIsAdmin)
    }

    var body: some View {
        if let chore = store.chores.first(where: { $0.id == choreID }) {
            if liveIsAdmin {
                ChoreDetails(household: household, chore: chore)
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
                        Label("Could not load chore", systemImage: "exclamationmark.icloud")
                    } description: {
                        Text(message)
                    } actions: {
                        Button("Try again") {
                            loadState = .loading
                            retryToken = UUID()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                case .notFound:
                    ContentUnavailableView(
                        "Chore unavailable",
                        systemImage: "checklist",
                        description: Text("This chore is no longer active.")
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

private struct HouseholdSettings: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    @Environment(\.scenePhase) private var scenePhase
    let household: Household
    let member: Member
    let navigationResetToken: UUID
    @State private var inviteOperation = OperationStatus()
    @State private var syncOperation = OperationStatus()
    @State private var membershipOperation = OperationStatus()
    @State private var shareSession: ShareSession?
    @State private var linkInviteSession: LinkInviteSession?
    @State private var pendingOpenManageSharing = false
    @State private var activeInviteToken = UUID()
    @State private var confirmLeave = false
    @State private var confirmDelete = false
    @State private var memberToRemove: Member?
    @State private var editingPayoutMember: Member?
    @State private var adHocRewardMember: Member?
    @State private var notificationStatus: UNAuthorizationStatus = .notDetermined
    @ObservedObject private var notifications = HouseholdNotificationManager.shared

    var body: some View {
        Form {
            Section("Household") {
                LabeledContent("Name", value: household.name)
                LabeledContent("Currency", value: household.currency)
                LabeledContent("Time zone", value: household.localizedTimeZoneName)
                Text("Reward weeks start on \(Household.weekdayName(household.weekStartDay(on: Date()))). Payments happen outside the app.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if member.isAdmin {
                Section {
                    NavigationLink {
                        HouseRulesView(household: household)
                    } label: {
                        Label("House rules", systemImage: "list.bullet.clipboard")
                    }
                } footer: {
                    Text("Photo limits, late chores, review checks, and the day reward weeks start.")
                }
                Section {
                    ForEach(store.members) { person in
                        let isOwnerPerson = person.id == household.adminUid
                        Group {
                            if !person.isAdmin && FeatureFlags.payoutMethodsEnabled {
                                Button {
                                    editingPayoutMember = person
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(person.displayName)
                                                .foregroundStyle(.primary)
                                            Text(person.payoutConfig?.summaryText ?? "Payout method: Not set")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Text("Member")
                                            .foregroundStyle(.secondary)
                                        Image(systemName: "chevron.right")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.tertiary)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            } else {
                                LabeledContent {
                                    Text(isOwnerPerson ? "Owner · Admin" : (person.isAdmin ? "Co-Admin" : "Member"))
                                        .foregroundStyle(.secondary)
                                } label: {
                                    Text(person.displayName)
                                }
                            }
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
                            if !person.isAdmin {
                                Button("Bonus / Deduct") {
                                    adHocRewardMember = person
                                }
                                .tint(.green)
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
                            let inviteToken = activeInviteToken
                            inviteOperation.run {
                                let (url, _, _) = try await store.fetchOrCreateLinkShare()
                                guard activeInviteToken == inviteToken else { return }
                                linkInviteSession = LinkInviteSession(url: url)
                            }
                        }.disabled(inviteOperation.busy)
                        Button("Manage iCloud sharing", systemImage: "person.2.badge.gearshape") {
                            let inviteToken = activeInviteToken
                            inviteOperation.run {
                                let (share, container) = try await store.fetchOrCreateShare()
                                guard activeInviteToken == inviteToken else { return }
                                shareSession = ShareSession(share: share, container: container)
                            }
                        }.disabled(inviteOperation.busy)
                    }
                    OperationFeedback(status: inviteOperation)
                } header: {
                    Text("Members")
                } footer: {
                    if store.isOwner {
                        Text(FeatureFlags.payoutMethodsEnabled
                            ? "Tap a member to edit their payout method. Swipe a member left to promote them to Co-Admin or remove them. Hold two iPhones together (in-app proximity tap or AirDrop), scan the QR code, or use Manage iCloud sharing for private per-person invites."
                            : "Swipe a member left to promote them to Co-Admin or remove them. Hold two iPhones together (in-app proximity tap or AirDrop), scan the QR code, or use Manage iCloud sharing for private per-person invites.")
                    } else if FeatureFlags.payoutMethodsEnabled {
                        Text("Tap a member to view or edit their payout method.")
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
            } else if FeatureFlags.payoutMethodsEnabled {
                let liveSelf = store.memberRecord(for: member.id) ?? member
                Section {
                    Button {
                        editingPayoutMember = liveSelf
                    } label: {
                        HStack {
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(liveSelf.payoutConfig?.effectiveDisplayName ?? "Set up payout method")
                                        .foregroundStyle(.primary)
                                    Text(liveSelf.payoutConfig?.recipientDetail
                                        ?? PayoutMethodKind.setupPromptSubtitle(for: household.currency))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            } icon: {
                                Image(systemName: liveSelf.payoutConfig?.method.systemImage ?? "creditcard.and.123")
                                    .foregroundStyle(.tint)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } header: {
                    Text("My payout method")
                } footer: {
                    Text("Stored privately in your household’s iCloud zone so family admins can send your weekly rewards.")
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
            if member.isAdmin {
                Section {
                    Picker("Flag tasks under", selection: $store.adminShortTaskThresholdMinutes) {
                        Text("Off").tag(0)
                        Text("2 minutes").tag(2)
                        Text("3 minutes").tag(3)
                        Text("5 minutes (default)").tag(5)
                        Text("10 minutes").tag(10)
                        Text("15 minutes").tag(15)
                    }
                } header: {
                    Text("Review alerts")
                } footer: {
                    Text("Submissions with Before and After photos taken faster than this threshold are highlighted for your review. You can also set a custom threshold per chore. Nothing is lowered automatically.")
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
        .sheet(item: $editingPayoutMember) { person in
            NavigationStack {
                MemberPayoutSetupSheet(
                    household: household,
                    targetMember: person,
                    isEditingSelf: !member.isAdmin && person.id == store.uid
                )
            }
            .environmentObject(store)
        }
        .sheet(item: $adHocRewardMember) { person in
            NavigationStack {
                AdjustmentForm(
                    household: household,
                    isAdmin: true,
                    initialMemberID: person.id
                )
            }
            .environment(\.insideMainTabBar, false)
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
        .onChange(of: navigationResetToken) { _, _ in
            activeInviteToken = UUID()
            pendingOpenManageSharing = false
            linkInviteSession = nil
            shareSession = nil
            editingPayoutMember = nil
            adHocRewardMember = nil
            memberToRemove = nil
            confirmLeave = false
            confirmDelete = false
            inviteOperation.error = nil
            syncOperation.error = nil
            membershipOperation.error = nil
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
    var navigationResetToken: UUID = UUID()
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
                            Section {
                                ForEach(memberDoneToday) { chore in
                                    doneTodayChoreRow(
                                        chore,
                                        doneByMe: submittedTodayIDs.contains(chore.id),
                                        openPastDays: store.openRecentDays(for: chore, endingAt: now, household: household)
                                    )
                                }
                            } header: {
                                Text("Done today (\(memberDoneToday.count))")
                            } footer: {
                                if household.rules.lateSubmissionDays != 0 {
                                    Text("Tap any chore below if you still need to submit photos from an earlier open day.")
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
            .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search chores")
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
        .navigationBarTitleDisplayMode(.inline)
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
                .environment(\.insideMainTabBar, false)
                .environmentObject(store)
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
            showingMarketplace = false
        }
    }

    private func doneTodayChoreRow(_ chore: Chore, doneByMe: Bool, openPastDays: [Date]) -> some View {
        let badgeText = doneByMe ? "Done today" : "Family limit today"
        let badgeColor: Color = doneByMe ? .green : .secondary
        let openSummary: String? = {
            guard !openPastDays.isEmpty else { return nil }
            let labels = openPastDays.prefix(3).map { household.dayLabel(for: $0) }
            let suffix = openPastDays.count > 3 ? " +\(openPastDays.count - 3) more" : ""
            return "Still open: \(labels.joined(separator: ", "))\(suffix)"
        }()
        return NavigationLink {
            SubmissionForm(household: household, chore: chore)
        } label: {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(badgeColor)
                    .font(.body)
                VStack(alignment: .leading, spacing: 4) {
                    Text(chore.title)
                        .font(.body.weight(.medium))
                    if let openSummary {
                        Text(openSummary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    ChoreTagRow {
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
                    .foregroundStyle(.tint)
            }
        }
        .accessibilityHint(openPastDays.isEmpty
            ? "Already submitted for today."
            : "Already submitted for today. Open to submit photos from another open day.")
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
                    ChoreTagRow {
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

/// Keeps a chore's tags on one line, stacking them when they'd push the row wider than the list.
private struct ChoreTagRow<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { content }
            VStack(alignment: .leading, spacing: 4) { content }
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
                    LabeledContent("Short-task alert") {
                        if let custom = current.shortTaskThresholdMinutes {
                            Text(custom == 0 ? "Off" : "Under \(custom) min")
                        } else {
                            Text("Default (under \(store.adminShortTaskThresholdMinutes) min)")
                        }
                    }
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
    let offersMarketplace: Bool
    @State private var draftChoreID = UUID().uuidString
    @State private var title: String
    @State private var amount: String
    @State private var details: String
    @State private var dailyLimit: Int
    @State private var dailyLimitScope: DailyLimitScope
    /// -1 = use admin default (nil); 0 = off; >0 = custom minutes.
    @State private var shortThresholdChoice: Int
    @State private var choosingTemplate = false
    @State private var operation = OperationStatus()
    @FocusState private var titleFocused: Bool

    init(household: Household, chore: Chore?, template: ChoreTemplate? = nil, offersMarketplace: Bool = true) {
        self.household = household
        self.chore = chore
        self.template = template
        self.offersMarketplace = offersMarketplace && chore == nil && template == nil
        let initialMinor = chore?.amountMinor ?? template?.suggestedMinor(for: household)
        _title = State(initialValue: chore?.title ?? template?.title ?? "")
        _amount = State(initialValue: initialMinor.map { Self.amountText($0, household: household) } ?? "")
        _details = State(initialValue: chore?.details ?? template?.instructions ?? "")
        _dailyLimit = State(initialValue: chore != nil ? (chore?.dailyLimit ?? 0) : (template?.dailyLimit ?? 1))
        _dailyLimitScope = State(initialValue: chore?.dailyLimitScope ?? template?.dailyLimitScope ?? .household)
        _shortThresholdChoice = State(initialValue: chore?.shortTaskThresholdMinutes ?? -1)
    }

    private static func amountText(_ minor: Int, household: Household) -> String {
        (Decimal(minor) / household.scale).formatted(.number.grouping(.never))
    }

    private func apply(_ template: ChoreTemplate) {
        title = template.title
        amount = Self.amountText(template.suggestedMinor(for: household), household: household)
        details = template.instructions
        dailyLimit = template.dailyLimit ?? 1
        dailyLimitScope = template.dailyLimitScope
    }

    var body: some View {
        let missingTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let missingAmount = amount.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let missingHint: String? = {
            if missingTitle && missingAmount { return "Enter a chore name and reward amount to enable Save." }
            if missingTitle { return "Enter a chore name to enable Save." }
            if missingAmount { return "Enter a reward amount to enable Save." }
            return nil
        }()
        let canSave = !missingTitle && !missingAmount && !operation.busy
        Form {
            if offersMarketplace {
                Section {
                    Button {
                        titleFocused = false
                        choosingTemplate = true
                    } label: {
                        Label("Choose from Marketplace", systemImage: "storefront.fill")
                    }
                    .disabled(operation.busy)
                } footer: {
                    Text("Pick one of \(ChoreMarketplaceCatalog.all.count) ready-made chores to fill in this form, or enter your own below.")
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
                Picker("Flag short completion", selection: $shortThresholdChoice) {
                    Text("Use default (\(store.adminShortTaskThresholdMinutes) min)").tag(-1)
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
                        ? "Whole family: all members combined can submit this chore up to \(dailyLimit) time\(dailyLimit == 1 ? "" : "s") per day (great for shared chores like Kitchen Cleanup or Trash)."
                        : "Each member: every family member can submit this chore up to \(dailyLimit) time\(dailyLimit == 1 ? "" : "s") per day (great for personal chores like Make Your Bed).")
                }
            }
            OperationFeedback(status: operation)
        }
        .themedListBackground(themeManager.theme)
        .keyboardDoneToolbar()
        .navigationTitle(chore != nil ? "Edit chore" : (template != nil ? "Customize chore" : "New chore"))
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
