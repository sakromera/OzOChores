import AVFoundation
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
            Text(error).foregroundStyle(Tone.bad.color).accessibilityAddTraits(.updatesFrequently)
        }
    }
}

private enum OnboardingStep: Hashable {
    case start
    case join(notFound: Bool)
}

struct SessionView: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var shareInbox: ShareInbox
    @Environment(\.scenePhase) private var scenePhase
    /// Kept here because reloading the session rebuilds the onboarding screens.
    @State private var onboardingPath: [OnboardingStep] = []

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
                        .filledButton()
                }
            case .onboarding:
                OnboardingView(path: $onboardingPath)
            case .joining(let household):
                JoinProfileView(household: household)
                    .onAppear { onboardingPath = [] }
            case .ready(let household, let member):
                HouseholdView(household: household, member: member)
                    .environment(\.timeZone, household.zone ?? .gmt)
                    .onAppear { onboardingPath = [] }
            case .failed(let message):
                ContentUnavailableView {
                    Label(
                        store.pendingInvite != nil ? "Couldn’t accept the invite" : "Couldn’t load your family",
                        systemImage: "exclamationmark.icloud"
                    )
                } description: {
                    Text(message)
                } actions: {
                    if store.pendingInvite != nil {
                        Button("Retry invite") { Task { await store.retryPendingInvite() } }
                            .filledButton()
                        Button("Back to setup") {
                            onboardingPath = [.join(notFound: false)]
                            Task { await store.dismissPendingInvite() }
                        }
                            .buttonStyle(.bordered)
                    } else {
                        Button("Retry") { Task { await store.reloadSession() } }
                            .filledButton()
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
    @Environment(\.colorScheme) private var colorScheme
    @ScaledMetric(relativeTo: .largeTitle) private var badgeSize: CGFloat = 84
    @Binding var path: [OnboardingStep]

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(spacing: 12) {
                    Image(systemName: "house.fill")
                        .font(.system(size: badgeSize * 0.48))
                        .foregroundStyle(themeManager.theme.onHero)
                        .frame(width: badgeSize, height: badgeSize)
                        .background(themeManager.theme.heroGradient, in: RoundedRectangle(cornerRadius: badgeSize * 0.26, style: .continuous))
                        .padding(.top, 32)
                        .padding(.bottom, 8)
                        .accessibilityHidden(true)
                    Text("Welcome to OzOChores")
                        .font(.largeTitle.bold())
                        .accessibilityAddTraits(.isHeader)
                    Text("Kids do chores, parents approve them, and everyone sees what they’ve earned.")
                        .font(.body)
                        .foregroundStyle(.secondary)

                    Text("How would you like to begin?")
                        .font(.headline)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 32)
                    NavigationLink(value: OnboardingStep.start) {
                        SetupCard(
                            title: "Start a new family",
                            subtitle: "I’m the parent or adult in charge",
                            systemImage: "house.fill",
                            prominent: true
                        )
                    }
                    NavigationLink(value: OnboardingStep.join(notFound: false)) {
                        SetupCard(
                            title: "Join my family",
                            subtitle: "Someone already set it up",
                            systemImage: "person.2.badge.plus"
                        )
                    }
                    Text("Free, with no ads. Syncs through iCloud.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.top, 12)
                }
                .buttonStyle(.plain)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 520)
                .padding(.horizontal, 20)
                .padding(.bottom, 20)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(themeManager.theme.canvas(for: colorScheme))
            .navigationTitle("Welcome")
            .navigationDestination(for: OnboardingStep.self) { step in
                switch step {
                case .start:
                    StartFamilyView()
                case .join(let notFound):
                    JoinFamilyView(notFound: notFound) {
                        path = [.join(notFound: true)]
                        Task { await store.reloadSession() }
                    }
                }
            }
            .toolbar(.hidden, for: .navigationBar)
        }
    }
}

private struct SetupCard: View {
    @EnvironmentObject private var themeManager: ThemeManager
    let title: String
    let subtitle: String
    let systemImage: String
    var prominent = false

    var body: some View {
        let onHero = themeManager.theme.onHero
        HStack(spacing: 14) {
            Image(systemName: systemImage)
                .font(.title2)
                .foregroundStyle(prominent ? AnyShapeStyle(onHero) : AnyShapeStyle(.tint))
                .frame(minWidth: 42)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(prominent ? AnyShapeStyle(onHero) : AnyShapeStyle(.secondary))
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 4)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(prominent ? AnyShapeStyle(onHero) : AnyShapeStyle(.tertiary))
                .accessibilityHidden(true)
        }
        .foregroundStyle(prominent ? AnyShapeStyle(onHero) : AnyShapeStyle(.primary))
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            prominent
                ? AnyShapeStyle(themeManager.theme.heroGradient)
                : AnyShapeStyle(Color(uiColor: .secondarySystemGroupedBackground)),
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

private struct StartFamilyView: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    @State private var operation = OperationStatus()
    @State private var displayName = ""
    @State private var name = ""
    @State private var currency = Locale.current.currency?.identifier ?? "USD"
    @State private var timeZone = TimeZone.current.identifier

    var body: some View {
        let missingYourName = displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let missingFamilyName = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let missingHint: String? = {
            if missingYourName && missingFamilyName { return "Enter your name and a family name to continue." }
            if missingYourName { return "Enter your name to continue." }
            if missingFamilyName { return "Enter a family name to continue." }
            return nil
        }()
        Form {
            Section {
                Group {
                    TextField("Your name", text: $displayName)
                        .textContentType(.givenName)
                    TextField("Family name", text: $name)
                }
                .submitLabel(.done)
            } header: {
                Text("About you")
            } footer: {
                Text("You’ll add chores and invite everyone next.")
            }
            Section {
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
            } header: {
                Text("Filled in from your device")
            } footer: {
                Text("Check these two. They can’t be changed later.")
            }
            Section {
                Button {
                    operation.run {
                        try await store.createHousehold(
                            displayName: displayName,
                            name: name,
                            currency: currency,
                            timeZone: timeZone
                        )
                    }
                } label: {
                    Text("Create family")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                }
                .filledButton()
                .controlSize(.large)
                .bareListRow()
                .disabled(missingYourName || missingFamilyName || operation.busy)
                OperationFeedback(status: operation)
            } footer: {
                if let missingHint {
                    Label(missingHint, systemImage: "info.circle")
                }
            }
        }
        .themedListBackground(themeManager.theme)
        .navigationTitle("Start your family")
        .navigationBarBackButtonHidden(operation.busy)
    }
}

private struct JoinFamilyView: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    @Environment(\.colorScheme) private var colorScheme
    let notFound: Bool
    let onCheckAgain: () -> Void
    @State private var showProximityJoin = false
    @State private var qrScanner = QRScanner()
    @State private var scanTask: Task<Void, Never>?
    @State private var problem: String?

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                Text("On the parent’s iPhone, open OzOChores, tap **+** on Home and choose **Invite someone**. Then pick a way to join:")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 8)
                Group {
                    Button {
                        problem = nil
                        showProximityJoin = true
                    } label: {
                        SetupCard(
                            title: "Join nearby",
                            subtitle: "Keep both iPhones close",
                            systemImage: "iphone.radiowaves.left.and.right",
                            prominent: true
                        )
                    }
                    Button(action: scanCode) {
                        SetupCard(
                            title: "Scan their QR code",
                            subtitle: "It’s on the parent’s invite screen",
                            systemImage: "qrcode.viewfinder"
                        )
                    }
                    Button(action: pasteLink) {
                        SetupCard(
                            title: "Paste an invite link",
                            subtitle: "Or just tap the link they sent you",
                            systemImage: "link"
                        )
                    }
                }
                .buttonStyle(.plain)
                if let note = problem ?? (notFound ? "No family found yet. Accept the invite on this device, wait a moment, then check again." : nil) {
                    Label(note, systemImage: "info.circle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 12)
                }
                Button("Already joined? Check again", action: onCheckAgain)
                    .padding(.top, 16)
            }
            .frame(maxWidth: 520)
            .padding(20)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(themeManager.theme.canvas(for: colorScheme))
        .navigationTitle("Join your family")
        .onDisappear {
            scanTask?.cancel()
            qrScanner.cancel()
        }
        .sheet(isPresented: $showProximityJoin) {
            MemberProximityJoinSheet { url in
                Task { await store.acceptShare(url: url) }
            }
        }
    }

    private func scanCode() {
        problem = nil
        scanTask = Task {
            let allowed = await AVCaptureDevice.requestAccess(for: .video)
            guard !Task.isCancelled else { return }
            guard allowed else {
                problem = "Allow camera access for OzOChores in Settings to scan the code."
                return
            }
            qrScanner.scan(title: "Scan invite QR code") { text in
                guard let text else {
                    problem = "This device can’t scan here. Point the Camera app at the code instead."
                    return
                }
                join(from: text, otherwise: "That isn’t an OzOChores invite. Scan the code on the parent’s invite screen.")
            }
        }
    }

    private func pasteLink() {
        join(
            from: UIPasteboard.general.string ?? UIPasteboard.general.url?.absoluteString ?? "",
            otherwise: "Copy the invite link first, then tap here again. You can also just tap the link they sent you."
        )
    }

    private func join(from text: String, otherwise message: String) {
        guard let url = DomainValidation.shareURL(in: text) else {
            problem = message
            return
        }
        problem = nil
        Task { await store.acceptShare(url: url) }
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
                Section {
                    TextField("Your name", text: $displayName)
                } footer: {
                    Text("Your family sees this name next to your chores.")
                }
                Section("Pick your color") {
                    ThemeGrid().padding(.vertical, 8).bareListRow()
                }
                Section {
                    Button {
                        operation.run {
                            try await store.completeJoin(displayName: displayName)
                        }
                    } label: {
                        Text("Finish joining").font(.headline).frame(maxWidth: .infinity)
                    }
                    .filledButton()
                    .controlSize(.large)
                    .disabled(displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || operation.busy)
                    .bareListRow()
                    OperationFeedback(status: operation)
                }
            }
            .themedListBackground(themeManager.theme)
            .navigationTitle("Join \(household.name)")
            .navigationBarTitleDisplayMode(.inline)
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
