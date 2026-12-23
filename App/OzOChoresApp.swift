import BackgroundTasks
import CloudKit
import Observation
import SwiftUI
import UIKit
import UserNotifications

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    static let refreshTaskID = "com.sakromera.ozochores.refresh"
    @MainActor static weak var activeStore: ChoresStore?

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.refreshTaskID, using: nil) { task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            Self.scheduleBackgroundRefresh()
            Task { @MainActor in
                var completed = false
                let finish: @MainActor (Bool) -> Void = { success in
                    guard !completed else { return }
                    completed = true
                    refreshTask.setTaskCompleted(success: success)
                }
                let work = Task { @MainActor in
                    guard let store = Self.activeStore else {
                        finish(false)
                        return
                    }
                    let outcome = await store.performBackgroundSync()
                    finish(outcome != .failed)
                }
                refreshTask.expirationHandler = {
                    Task { @MainActor in
                        work.cancel()
                        finish(false)
                    }
                }
            }
        }
        #if !targetEnvironment(simulator)
        application.registerForRemoteNotifications()
        #endif
        return true
    }

    static func scheduleBackgroundRefresh() {
        #if !targetEnvironment(simulator)
        let request = BGAppRefreshTaskRequest(identifier: refreshTaskID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(request)
        #endif
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound, .badge])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else {
            completionHandler()
            return
        }
        let request = response.notification.request
        if let parsed = AppNotificationRoute.parse(
            userInfo: request.content.userInfo,
            identifier: request.identifier
        ) {
            Task { @MainActor in
                NotificationRouteInbox.shared.receive(
                    route: parsed.route,
                    householdKey: parsed.householdKey,
                    recipientUid: parsed.recipientUid
                )
            }
        }
        completionHandler()
    }

    func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        Task { @MainActor in
            HouseholdNotificationManager.shared.markPushRegistered()
        }
    }

    func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError error: Error
    ) {
        let message = error.localizedDescription
        Task { @MainActor in
            HouseholdNotificationManager.shared.markPushFailed(message)
        }
    }

    func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any],
        fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
    ) {
        guard CKNotification(fromRemoteNotificationDictionary: userInfo) != nil else {
            completionHandler(.noData)
            return
        }
        Task { @MainActor in
            guard let store = Self.activeStore else {
                completionHandler(.noData)
                return
            }
            switch await store.performBackgroundSync() {
            case .newData: completionHandler(.newData)
            case .noData: completionHandler(.noData)
            case .failed: completionHandler(.failed)
            }
        }
    }

    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        config.delegateClass = ShareSceneDelegate.self
        return config
    }

    func application(
        _ application: UIApplication,
        userDidAcceptCloudKitShareWith cloudKitShareMetadata: CKShare.Metadata
    ) {
        Task { @MainActor in
            ShareInbox.shared.receive(cloudKitShareMetadata)
        }
    }
}

final class ShareSceneDelegate: NSObject, UIWindowSceneDelegate {
    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        if let metadata = connectionOptions.cloudKitShareMetadata {
            Task { @MainActor in
                ShareInbox.shared.receive(metadata)
            }
        }
    }

    func windowScene(
        _ windowScene: UIWindowScene,
        userDidAcceptCloudKitShareWith cloudKitShareMetadata: CKShare.Metadata
    ) {
        Task { @MainActor in
            ShareInbox.shared.receive(cloudKitShareMetadata)
        }
    }
}

@main
struct OzOChoresApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store: ChoresStore
    @StateObject private var shareInbox = ShareInbox.shared
    @StateObject private var notificationInbox = NotificationRouteInbox.shared
    @StateObject private var themeManager = ThemeManager()

    init() {
        let backend: HouseholdBackend
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--demo-member") {
            backend = LocalBackend.demoSeeded(asMember: true)
        } else if args.contains("--demo") {
            backend = LocalBackend.demoSeeded(asMember: false)
        } else if args.contains("--local") {
            backend = LocalBackend()
        } else {
            backend = CloudKitBackend()
        }
        #else
        backend = CloudKitBackend()
        #endif
        let createdStore = ChoresStore(backend: backend)
        AppDelegate.activeStore = createdStore
        _store = StateObject(wrappedValue: createdStore)
    }

    var body: some Scene {
        WindowGroup {
            SessionView()
                .environmentObject(store)
                .environmentObject(shareInbox)
                .environmentObject(notificationInbox)
                .environmentObject(themeManager)
                .tint(themeManager.theme.accent)
                .preferredColorScheme(themeManager.colorSchemePreference.swiftUIScheme)
        }
    }
}

@MainActor
@Observable
final class OperationStatus {
    var error: String?
    var busy = false

    func run(_ work: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        error = nil
        busy = true
        Task {
            defer { busy = false }
            do {
                try await work()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

struct OperationFeedback: View {
    let status: OperationStatus

    var body: some View {
        if status.busy { ProgressView() }
        if let error = status.error {
            Text(error).foregroundStyle(.red).accessibilityAddTraits(.updatesFrequently)
        }
    }
}

struct SessionView: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var shareInbox: ShareInbox
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            switch store.session {
            case .loading:
                ProgressView("Connecting to iCloud…")
            case .iCloudUnavailable(let message):
                ContentUnavailableView {
                    Label("iCloud required", systemImage: "icloud.slash")
                } description: {
                    Text(message)
                } actions: {
                    Button("Try again") { Task { await store.reloadSession() } }
                        .buttonStyle(.borderedProminent)
                }
            case .onboarding:
                OnboardingView()
            case .joining(let household):
                JoinProfileView(household: household)
            case .ready(let household, let member):
                HouseholdView(household: household, member: member)
                    .environment(\.timeZone, household.zone ?? .gmt)
            case .failed(let message):
                ContentUnavailableView {
                    Label(
                        store.pendingInvite != nil ? "Could not accept invitation" : "Could not load household",
                        systemImage: "exclamationmark.icloud"
                    )
                } description: {
                    Text(message)
                } actions: {
                    if store.pendingInvite != nil {
                        Button("Retry invite") { Task { await store.retryPendingInvite() } }
                            .buttonStyle(.borderedProminent)
                        Button("Back to setup") { Task { await store.dismissPendingInvite() } }
                            .buttonStyle(.bordered)
                    } else {
                        Button("Retry") { Task { await store.reloadSession() } }
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
        }
        .onChange(of: shareInbox.pendingMetadata) { _, _ in
            if let metadata = shareInbox.consume() {
                Task { await store.acceptShare(metadata) }
            }
        }
        .onAppear {
            if let metadata = shareInbox.consume() {
                Task { await store.acceptShare(metadata) }
            }
        }
        .onOpenURL { url in
            if (try? DomainValidation.validateShareURL(url)) != nil {
                Task { await store.acceptShare(url: url) }
            }
        }
        .alert(
            "Invitation couldn’t be opened",
            isPresented: Binding(
                get: { store.inviteErrorBanner != nil },
                set: { if !$0 { store.inviteErrorBanner = nil } }
            )
        ) {
            Button("OK", role: .cancel) { store.inviteErrorBanner = nil }
        } message: {
            Text(store.inviteErrorBanner ?? "")
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                AppDelegate.scheduleBackgroundRefresh()
                return
            }
            guard phase == .active else { return }
            Task {
                switch store.session {
                case .ready:
                    await store.refresh()
                case .iCloudUnavailable, .failed:
                    await store.reloadSession()
                default:
                    break
                }
            }
        }
    }
}

private struct OnboardingView: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    @State private var operation = OperationStatus()
    @State private var joining = true
    @State private var showProximityJoin = false
    @State private var displayName = ""
    @State private var name = ""
    @State private var currency = Locale.current.currency?.identifier ?? "USD"
    @State private var timeZone = TimeZone.current.identifier

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Household setup", selection: $joining) {
                        Text("Join family").tag(true)
                        Text("Create as admin").tag(false)
                    }.pickerStyle(.segmented)
                } footer: {
                    Text(joining
                        ? "Joining a family? Tap phones with the parent/admin or accept their iCloud invite."
                        : "Setting up for your family? Create the household as the Family Admin.")
                }

                if joining {
                    Section("Tap phones together") {
                        Button {
                            showProximityJoin = true
                        } label: {
                            Label("Tap phones together to join", systemImage: "iphone.radiowaves.left.and.right")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(operation.busy)
                        Text("Ask your family admin to open OzOChores and tap Family → Tap phones to invite, then hold the tops of both iPhones together.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    Section("Or join via AirDrop, QR, or link") {
                        Text("You can also bring your iPhone close to the admin’s AirDrop share sheet, scan their QR code with the Camera app, or tap an invite link sent in Messages.")
                            .font(.footnote).foregroundStyle(.secondary)
                        Button("Check iCloud again") {
                            operation.run { await store.reloadSession() }
                        }.disabled(operation.busy)
                    }
                } else {
                    Section("Family details") {
                        TextField("Your name", text: $displayName)
                        TextField("Household name", text: $name)
                        NavigationLink {
                            ChoiceList(title: "Currency", values: Locale.commonISOCurrencyCodes, selection: $currency) {
                                "\(Locale.current.localizedString(forCurrencyCode: $0) ?? $0) (\($0))"
                            }
                        } label: {
                            LabeledContent("Currency", value: currency)
                        }
                        NavigationLink {
                            ChoiceList(title: "Time zone", values: TimeZone.knownTimeZoneIdentifiers, selection: $timeZone) { id in
                                let localized = TimeZone(identifier: id)?.localizedName(for: .generic, locale: .current)
                                let readable = id.replacingOccurrences(of: "_", with: " ")
                                if let localized, localized != readable {
                                    return "\(readable) · \(localized)"
                                }
                                return readable
                            }
                        } label: {
                            LabeledContent("Time zone", value: TimeZone(identifier: timeZone)?.localizedName(for: .generic, locale: .current) ?? timeZone)
                        }
                        Text("Reward weeks start on Sunday in this time zone; you can pick another day later in Settings. The currency and time zone cannot be changed later.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    let missingYourName = displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    let missingFamilyName = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    let createMissingHint: String? = {
                        if missingYourName && missingFamilyName { return "Enter your name and household name to create your household." }
                        if missingYourName { return "Enter your name to create your household." }
                        if missingFamilyName { return "Enter a household name to create your household." }
                        return nil
                    }()
                    Section {
                        Button("Create household") {
                            operation.run {
                                try await store.createHousehold(
                                    displayName: displayName,
                                    name: name,
                                    currency: currency,
                                    timeZone: timeZone
                                )
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .buttonStyle(.borderedProminent)
                        .disabled(missingYourName || missingFamilyName || operation.busy)
                    } footer: {
                        if let createMissingHint {
                            Label(createMissingHint, systemImage: "info.circle")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                OperationFeedback(status: operation)
            }
            .themedListBackground(themeManager.theme)
            .keyboardDoneToolbar()
            .navigationTitle("Your household")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showProximityJoin) {
                MemberProximityJoinSheet { url in
                    Task { await store.acceptShare(url: url) }
                }
            }
        }
    }
}

private struct JoinProfileView: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    let household: Household
    @State private var displayName = ""
    @State private var operation = OperationStatus()

    var body: some View {
        NavigationStack {
            Form {
                Section("Welcome to \(household.name)") {
                    TextField("Your name", text: $displayName)
                    Text("Your family admin will see this name on your chore submissions and weekly rewards.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section {
                    Button("Finish joining") {
                        operation.run {
                            try await store.completeJoin(displayName: displayName)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .buttonStyle(.borderedProminent)
                    .disabled(displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || operation.busy)
                    OperationFeedback(status: operation)
                }
            }
            .themedListBackground(themeManager.theme)
            .navigationTitle("Join household")
        }
    }
}

private struct ChoiceList: View {
    let title: String
    let values: [String]
    @Binding var selection: String
    let label: (String) -> String
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    var body: some View {
        List(values.filter { search.isEmpty || label($0).localizedCaseInsensitiveContains(search) }, id: \.self) { value in
            Button {
                selection = value
                dismiss()
            } label: {
                HStack {
                    Text(label(value))
                        .foregroundStyle(.primary)
                    Spacer()
                    if value == selection {
                        Image(systemName: "checkmark")
                            .foregroundStyle(.tint)
                    }
                }
            }
        }
        .navigationTitle(title)
        .searchable(text: $search)
    }
}
