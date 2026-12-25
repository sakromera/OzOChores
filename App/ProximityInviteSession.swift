import CloudKit
import CoreImage.CIFilterBuiltins
import Foundation
import MultipeerConnectivity
import SwiftUI
import UIKit

enum ProximityProtocol {
    static let serviceType = "ozochores-inv"

    enum Packet: Codable, Equatable {
        case invite(householdName: String, shareURLString: String)
    }

    static func safeUTF8(_ raw: String, maxBytes: Int, fallback: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = trimmed.isEmpty ? fallback : trimmed
        var result = ""
        for char in candidate {
            let next = result + String(char)
            if next.utf8.count > maxBytes { break }
            result = next
        }
        return result.isEmpty ? fallback : result
    }

    static func safePeerName(_ raw: String) -> String {
        safeUTF8(raw, maxBytes: 50, fallback: "iPhone")
    }

    static func safeDiscoveryValue(_ raw: String) -> String {
        safeUTF8(raw, maxBytes: 180, fallback: "Household")
    }

    static func encode(_ packet: Packet) throws -> Data {
        try JSONEncoder().encode(packet)
    }

    static func decode(_ data: Data) throws -> Packet {
        try JSONDecoder().decode(Packet.self, from: data)
    }
}

enum QRCodeGenerator {
    private static let context = CIContext()

    static func image(for string: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}

@MainActor
final class ProximityHostSession: NSObject, ObservableObject {
    struct NearbyPeer: Identifiable, Equatable {
        let id: UUID
        let peerID: MCPeerID
        let label: String
        var invited: Bool
    }

    @Published private(set) var isActive = false
    @Published private(set) var nearbyPeers: [NearbyPeer] = []
    @Published private(set) var invitedCount = 0
    @Published private(set) var statusMessage = "Keep the other iPhone close by."
    @Published private(set) var errorMessage: String?

    private var householdName = ""
    private var shareURL: URL?
    private var localPeerID: MCPeerID?
    private var mcSession: MCSession?
    private var advertiser: MCNearbyServiceAdvertiser?
    private var sentPeers: Set<MCPeerID> = []
    private var nextPeerNumber = 1

    func start(householdName: String, shareURL: URL) {
        stop()
        self.householdName = householdName
        self.shareURL = shareURL
        errorMessage = nil
        invitedCount = 0
        sentPeers = []
        nextPeerNumber = 1

        let peerID = MCPeerID(displayName: ProximityProtocol.safePeerName(UIDevice.current.name))
        let session = MCSession(peer: peerID, securityIdentity: nil, encryptionPreference: .required)
        session.delegate = self

        let safeHousehold = ProximityProtocol.safeDiscoveryValue(householdName)
        let advertiser = MCNearbyServiceAdvertiser(
            peer: peerID,
            discoveryInfo: ["role": "admin", "household": safeHousehold],
            serviceType: ProximityProtocol.serviceType
        )
        advertiser.delegate = self

        self.localPeerID = peerID
        self.mcSession = session
        self.advertiser = advertiser
        self.isActive = true
        self.statusMessage = Self.waitingMessage
        advertiser.startAdvertisingPeer()
    }

    private static let waitingMessage = "Waiting for their iPhone. On it, tap Join my family, then Join nearby."

    /// Looks again after an interruption, such as the Local Network prompt or AirDrop.
    func resumeIfWaiting() {
        guard mcSession?.connectedPeers.isEmpty == true else { return }
        advertiser?.stopAdvertisingPeer()
        advertiser?.startAdvertisingPeer()
    }

    func stop() {
        advertiser?.stopAdvertisingPeer()
        advertiser?.delegate = nil
        advertiser = nil

        mcSession?.disconnect()
        mcSession?.delegate = nil
        mcSession = nil
        localPeerID = nil
        nearbyPeers = []
        isActive = false
    }

    func sendInvite(to peerID: MCPeerID) {
        guard let mcSession, let shareURL else { return }
        guard mcSession.connectedPeers.contains(peerID) else {
            errorMessage = "That iPhone disconnected before the invite could be sent."
            return
        }
        do {
            let data = try ProximityProtocol.encode(.invite(householdName: householdName, shareURLString: shareURL.absoluteString))
            try mcSession.send(data, toPeers: [peerID], with: .reliable)
            let isFirstSend = sentPeers.insert(peerID).inserted
            if isFirstSend {
                invitedCount += 1
            }
            if let idx = nearbyPeers.firstIndex(where: { $0.peerID == peerID }) {
                nearbyPeers[idx].invited = true
            }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            statusMessage = "Invite sent. They can finish joining on their iPhone."
        } catch {
            errorMessage = "Could not send invite: \(error.localizedDescription)"
        }
    }
}

extension ProximityHostSession: MCNearbyServiceAdvertiserDelegate {
    nonisolated func advertiser(
        _ advertiser: MCNearbyServiceAdvertiser,
        didReceiveInvitationFromPeer peerID: MCPeerID,
        withContext context: Data?,
        invitationHandler: @escaping (Bool, MCSession?) -> Void
    ) {
        Task { @MainActor [weak self] in
            guard let self, self.advertiser === advertiser,
                  let mcSession = self.mcSession, mcSession.connectedPeers.count < 6 else {
                invitationHandler(false, nil)
                return
            }
            invitationHandler(true, mcSession)
        }
    }

    nonisolated func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didNotStartAdvertisingPeer error: Error) {
        Task { @MainActor [weak self] in
            guard let self, self.advertiser === advertiser else { return }
            self.errorMessage = "Could not start nearby discovery. Allow Local Network access in Settings, or use AirDrop / QR code below."
        }
    }
}

extension ProximityHostSession: MCSessionDelegate {
    nonisolated func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        Task { @MainActor [weak self] in
            guard let self, self.mcSession === session else { return }
            switch state {
            case .connected:
                if !self.nearbyPeers.contains(where: { $0.peerID == peerID }) {
                    let number = self.nextPeerNumber
                    self.nextPeerNumber += 1
                    let baseName = peerID.displayName
                    let label = baseName == "iPhone" ? "Family iPhone #\(number)" : baseName
                    // A phone that got the invite doesn't come back, so one that does needs it sent again.
                    self.nearbyPeers.append(NearbyPeer(id: UUID(), peerID: peerID, label: label, invited: false))
                }
                self.statusMessage = "Found an iPhone. Tap Let in to add them to your family."
            case .notConnected:
                self.nearbyPeers.removeAll { $0.peerID == peerID }
                // They disconnect once they have the invite, so keep saying it was sent.
                if self.nearbyPeers.isEmpty && self.isActive && !self.sentPeers.contains(peerID) {
                    self.statusMessage = Self.waitingMessage
                }
            case .connecting:
                break
            @unknown default:
                break
            }
        }
    }

    nonisolated func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {}
    nonisolated func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {}
    nonisolated func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) {}
    nonisolated func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {}
}

@MainActor
final class ProximityJoinSession: NSObject, ObservableObject {
    struct DiscoveredAdmin: Identifiable, Equatable {
        let id: UUID
        let peerID: MCPeerID
        let householdName: String
    }

    enum Phase: Equatable {
        case idle
        case searching
        case connected(householdName: String)
        case received(householdName: String, url: URL)
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var discoveredAdmins: [DiscoveredAdmin] = []
    @Published private(set) var errorMessage: String?

    private var localPeerID: MCPeerID?
    private var mcSession: MCSession?
    private var browser: MCNearbyServiceBrowser?
    private var adminPeer: MCPeerID?
    private var discoveredHouseholds: [MCPeerID: String] = [:]
    private var invitedAdminPeers: Set<MCPeerID> = []
    private var retryTask: Task<Void, Never>?
    private var isConnecting = false

    func start() {
        stop()
        errorMessage = nil
        discoveredAdmins = []
        discoveredHouseholds = [:]
        invitedAdminPeers = []

        let peerID = MCPeerID(displayName: ProximityProtocol.safePeerName(UIDevice.current.name))
        let session = MCSession(peer: peerID, securityIdentity: nil, encryptionPreference: .required)
        session.delegate = self

        let browser = MCNearbyServiceBrowser(peer: peerID, serviceType: ProximityProtocol.serviceType)
        browser.delegate = self

        self.localPeerID = peerID
        self.mcSession = session
        self.browser = browser
        self.phase = .searching
        browser.startBrowsingForPeers()
    }

    func connect(to admin: DiscoveredAdmin) {
        guard let browser, let mcSession else { return }
        retryTask?.cancel()
        if adminPeer != nil && adminPeer != admin.peerID {
            mcSession.disconnect()
            adminPeer = nil
        }
        invitedAdminPeers = [admin.peerID]
        browser.invitePeer(admin.peerID, to: mcSession, withContext: nil, timeout: 20)
    }

    private func scheduleRetry(for peerID: MCPeerID) {
        retryTask?.cancel()
        retryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard !Task.isCancelled,
                  let self,
                  self.adminPeer == nil,
                  self.discoveredHouseholds[peerID] != nil,
                  !self.invitedAdminPeers.contains(peerID),
                  let browser = self.browser,
                  let mcSession = self.mcSession else { return }
            self.invitedAdminPeers.insert(peerID)
            browser.invitePeer(peerID, to: mcSession, withContext: nil, timeout: 20)
        }
    }

    func stop() {
        retryTask?.cancel()
        retryTask = nil

        browser?.stopBrowsingForPeers()
        browser?.delegate = nil
        browser = nil

        mcSession?.disconnect()
        mcSession?.delegate = nil
        mcSession = nil
        localPeerID = nil
        adminPeer = nil
        isConnecting = false
        if case .received = phase {
            return
        }
        phase = .idle
    }

    /// Looks again after an interruption, such as the Local Network prompt or AirDrop.
    func resumeIfSearching() {
        guard phase == .searching, !isConnecting, mcSession?.connectedPeers.isEmpty == true else { return }
        discoveredAdmins = []
        discoveredHouseholds = [:]
        invitedAdminPeers = []
        browser?.stopBrowsingForPeers()
        browser?.startBrowsingForPeers()
    }

    private func didConnect(to peerID: MCPeerID) {
        guard adminPeer == nil else { return }
        adminPeer = peerID
        browser?.stopBrowsingForPeers()
        phase = .connected(householdName: discoveredHouseholds[peerID] ?? "your family")
    }

    private func handlePacket(_ packet: ProximityProtocol.Packet, from peerID: MCPeerID) {
        // The first packet can arrive before the connection callback has run.
        didConnect(to: peerID)
        guard peerID == adminPeer else { return }
        switch packet {
        case .invite(let householdName, let shareURLString):
            guard let rawURL = URL(string: shareURLString),
                  let validURL = try? DomainValidation.validateShareURL(rawURL) else {
                errorMessage = "That invite didn’t work. Ask the parent to try again."
                return
            }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            phase = .received(householdName: householdName, url: validURL)
            stop()
        }
    }
}

extension ProximityJoinSession: MCNearbyServiceBrowserDelegate {
    nonisolated func browser(
        _ browser: MCNearbyServiceBrowser,
        foundPeer peerID: MCPeerID,
        withDiscoveryInfo info: [String: String]?
    ) {
        guard info?["role"] == "admin" else { return }
        let name = info?["household"] ?? "your family"
        Task { @MainActor [weak self] in
            guard let self, self.browser === browser, let mcSession = self.mcSession, self.adminPeer == nil else { return }
            self.discoveredHouseholds[peerID] = name
            if !self.discoveredAdmins.contains(where: { $0.peerID == peerID }) {
                self.discoveredAdmins.append(DiscoveredAdmin(id: UUID(), peerID: peerID, householdName: name))
            }
            // Auto-connect only when a single nearby household is advertising; let the user pick if multiple are nearby.
            if self.discoveredAdmins.count == 1 && self.invitedAdminPeers.isEmpty {
                self.invitedAdminPeers.insert(peerID)
                browser.invitePeer(peerID, to: mcSession, withContext: nil, timeout: 20)
            }
        }
    }

    nonisolated func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {
        Task { @MainActor [weak self] in
            guard let self, self.browser === browser else { return }
            self.invitedAdminPeers.remove(peerID)
            self.discoveredHouseholds.removeValue(forKey: peerID)
            self.discoveredAdmins.removeAll { $0.peerID == peerID }
        }
    }

    nonisolated func browser(_ browser: MCNearbyServiceBrowser, didNotStartBrowsingForPeers error: Error) {
        Task { @MainActor [weak self] in
            guard let self, self.browser === browser else { return }
            self.errorMessage = "Could not search for nearby iPhones. Allow Local Network access in Settings, or use the parent’s QR code or link instead."
        }
    }
}

extension ProximityJoinSession: MCSessionDelegate {
    nonisolated func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        Task { @MainActor [weak self] in
            guard let self, self.mcSession === session else { return }
            self.isConnecting = state == .connecting
            switch state {
            case .connected:
                self.didConnect(to: peerID)
            case .notConnected:
                self.invitedAdminPeers.remove(peerID)
                if self.adminPeer == peerID {
                    self.adminPeer = nil
                    if case .received = self.phase { return }
                    self.phase = .searching
                    // The parent may have reopened their screen, which shows up as a new peer.
                    self.discoveredAdmins = []
                    self.discoveredHouseholds = [:]
                    self.invitedAdminPeers = []
                    self.browser?.startBrowsingForPeers()
                }
                if case .received = self.phase { return }
                if self.adminPeer == nil, self.discoveredHouseholds[peerID] != nil {
                    self.scheduleRetry(for: peerID)
                }
            case .connecting:
                break
            @unknown default:
                break
            }
        }
    }

    nonisolated func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        guard let packet = try? ProximityProtocol.decode(data) else { return }
        Task { @MainActor [weak self] in
            guard let self, self.mcSession === session else { return }
            self.handlePacket(packet, from: peerID)
        }
    }

    nonisolated func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {}
    nonisolated func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) {}
    nonisolated func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {}
}

/// Opens the invite sheet, then iCloud sharing if the admin asks for it from there.
@MainActor
@Observable
final class InviteFlow {
    let operation = OperationStatus()
    fileprivate var linkSession: LinkInviteSession?
    fileprivate var shareSession: ShareSession?
    fileprivate var pendingManageSharing = false
    /// Held until the sharing sheet closes, because an alert can't appear over it.
    fileprivate var shareSaveError: String?
    private var token = UUID()

    func start(_ store: ChoresStore) {
        let current = token
        operation.run {
            let (url, _, _) = try await store.fetchOrCreateLinkShare()
            guard self.token == current else { return }
            self.linkSession = LinkInviteSession(url: url)
        }
    }

    func reset() {
        token = UUID()
        linkSession = nil
        shareSession = nil
        pendingManageSharing = false
        shareSaveError = nil
        operation.error = nil
    }

    fileprivate func openManageSharingIfPending(_ store: ChoresStore) {
        guard pendingManageSharing else { return }
        pendingManageSharing = false
        manageSharing(store)
    }

    func manageSharing(_ store: ChoresStore) {
        let current = token
        operation.run {
            let (share, container) = try await store.fetchOrCreateShare()
            guard self.token == current else { return }
            self.shareSession = ShareSession(share: share, container: container)
        }
    }
}

private struct InviteSheets: ViewModifier {
    @EnvironmentObject private var store: ChoresStore
    @Bindable var flow: InviteFlow
    let household: Household

    func body(content: Content) -> some View {
        content
            .sheet(item: $flow.linkSession, onDismiss: { flow.openManageSharingIfPending(store) }) { invite in
                AdminInviteSheet(
                    household: household,
                    shareURL: invite.url,
                    onManageSharing: { flow.pendingManageSharing = true }
                )
                .environmentObject(store)
            }
            .sheet(item: $flow.shareSession, onDismiss: {
                if let error = flow.shareSaveError {
                    flow.shareSaveError = nil
                    flow.operation.error = error
                }
            }) { session in
                CloudSharingSheet(
                    share: session.share,
                    container: session.container,
                    householdName: household.name,
                    onSaved: {
                        flow.shareSaveError = nil
                        Task { await store.refresh() }
                    },
                    onError: { error in
                        flow.shareSaveError = "Could not save iCloud invitation: \(error.localizedDescription)"
                    }
                )
            }
            .alert(
                "Couldn’t open the invite",
                isPresented: Binding(get: { flow.operation.error != nil }, set: { if !$0 { flow.operation.error = nil } })
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(flow.operation.error ?? "")
            }
    }
}

extension View {
    /// Attach to a view that stays on screen when the first member joins, so the sheet isn't closed early.
    func inviteSheets(_ flow: InviteFlow, household: Household) -> some View {
        modifier(InviteSheets(flow: flow, household: household))
    }
}

struct AdminInviteSheet: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    let household: Household
    let shareURL: URL
    let onManageSharing: () -> Void

    @StateObject private var host = ProximityHostSession()

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 12) {
                        ZStack {
                            Circle()
                                .fill(.tint.opacity(0.12))
                                .frame(width: 84, height: 84)
                                .phaseAnimator(reduceMotion ? [false] : [false, true]) { circle, large in
                                    circle.scaleEffect(large ? 1.18 : 0.96)
                                } animation: { _ in .easeInOut(duration: 1.4) }
                            Image(systemName: "iphone.radiowaves.left.and.right")
                                .font(.system(size: 36))
                                .foregroundStyle(.tint)
                        }
                        Text("Invite someone nearby")
                            .font(.headline)
                        Text(host.statusMessage)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)

                    if let error = host.errorMessage {
                        Text(error).font(.footnote).foregroundStyle(Tone.bad.color)
                    }

                    ForEach(host.nearbyPeers) { peer in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(peer.label).font(.body.weight(.medium))
                                if peer.invited {
                                    Text("Invite sent")
                                        .font(.caption)
                                        .foregroundStyle(Tone.good.color)
                                } else {
                                    Text("Nearby iPhone detected")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if peer.invited {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(Tone.good.color)
                            } else {
                                Button("Let in") {
                                    host.sendInvite(to: peer.peerID)
                                }
                                .filledButton()
                                .controlSize(.small)
                            }
                        }
                    }

                    if host.invitedCount > 0 {
                        Label(
                            "Sent to \(host.invitedCount) nearby iPhone\(host.invitedCount == 1 ? "" : "s")",
                            systemImage: "checkmark.seal.fill"
                        )
                        .font(.footnote)
                        .foregroundStyle(Tone.good.color)
                    }
                } header: {
                    Text("Nearby")
                } footer: {
                    Text("Keep both iPhones close, but don’t touch them together, or iPhone opens AirDrop instead. If that happens, close it and move them a little apart.")
                }

                Section {
                    ShareLink(
                        item: shareURL,
                        subject: Text("Join \(household.name) on OzOChores"),
                        message: Text("Tap this link to join \(household.name) in OzOChores.")
                    ) {
                        Label("Send invite link", systemImage: "square.and.arrow.up")
                    }
                } header: {
                    Text("Invite link")
                } footer: {
                    Text("Send it with Messages or AirDrop. They tap the link to join.")
                }

                if let qrImage = QRCodeGenerator.image(for: shareURL.absoluteString) {
                    Section {
                        VStack(spacing: 10) {
                            Image(uiImage: qrImage)
                                .interpolation(.none)
                                .resizable()
                                .scaledToFit()
                                .frame(width: 164, height: 164)
                                .padding(10)
                                .background(.white, in: RoundedRectangle(cornerRadius: 16))
                                .accessibilityLabel("Family invite QR code")
                            Text("On the other iPhone, tap Join my family → Scan their QR code, or use the Camera app.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                    } header: {
                        Text("QR code")
                    }
                }

                Section {
                    Button("Manage iCloud sharing", systemImage: "person.2.badge.gearshape") {
                        host.stop()
                        dismiss()
                        onManageSharing()
                    }
                } header: {
                    Text("Who can join")
                } footer: {
                    Text("Anyone with this link or code can join your family. See who joined, or take away access, in Manage iCloud sharing.")
                }
            }
            .themedListBackground(themeManager.theme)
            .navigationTitle("Invite someone")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { host.resumeIfWaiting() }
            }
            .onAppear {
                host.start(householdName: household.name, shareURL: shareURL)
            }
            .onDisappear {
                host.stop()
                Task { await store.refresh() }
            }
        }
        .presentationDragIndicator(.visible)
        .environment(\.insideMainTabBar, false)
    }
}

struct MemberProximityJoinSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    let onInviteReceived: (URL) -> Void

    @StateObject private var joiner = ProximityJoinSession()
    @State private var searchIsSlow = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    ZStack {
                        Circle()
                            .fill(.tint.opacity(0.14))
                            .frame(width: 120, height: 120)
                            .phaseAnimator(reduceMotion ? [false] : [false, true]) { circle, large in
                                circle.scaleEffect(large ? 1.15 : 0.95)
                            } animation: { _ in .easeInOut(duration: 1.3) }
                        Image(systemName: iconName)
                            .font(.system(size: 48))
                            .foregroundStyle(iconColor)
                    }
                    .padding(.top, 24)

                    VStack(spacing: 8) {
                        Text(headline)
                            .font(.title2.bold())
                            .multilineTextAlignment(.center)
                        Text(subtitle)
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }

                    if case .received(let householdName, let url) = joiner.phase {
                        Button("Join \(householdName)") {
                            dismiss()
                            onInviteReceived(url)
                        }
                        .filledButton()
                        .controlSize(.large)

                        Button("Wrong family? Search again") {
                            joiner.start()
                        }
                        .font(.footnote)
                    } else if joiner.discoveredAdmins.count > 1, case .searching = joiner.phase {
                        VStack(spacing: 10) {
                            Text("There’s more than one family nearby. Choose yours:")
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(.secondary)
                            ForEach(joiner.discoveredAdmins) { admin in
                                Button("Connect to \(admin.householdName)") {
                                    joiner.connect(to: admin)
                                }
                                .filledButton()
                            }
                        }
                    }

                    if let error = joiner.errorMessage {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(Tone.bad.color)
                            .multilineTextAlignment(.center)
                    }

                    if searchIsSlow, joiner.phase == .searching {
                        Text("Still looking. Check that both iPhones have Wi-Fi and Bluetooth on, and that OzOChores is allowed in Settings → Privacy & Security → Local Network. You can also go back and scan the QR code.")
                            .font(.footnote)
                            .multilineTextAlignment(.center)
                    }

                    Text("The parent needs OzOChores open on the Invite someone page. Keep the iPhones close, but don’t touch them together.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.top, 16)
                }
                .frame(maxWidth: .infinity)
                .padding(24)
            }
            .navigationTitle("Join nearby")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .onChange(of: joiner.phase) { _, phase in
                if case .received(let name, _) = phase {
                    UIAccessibility.post(notification: .announcement, argument: "Invitation received for \(name). Tap Join \(name) to continue.")
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { joiner.resumeIfSearching() }
            }
            .task {
                try? await Task.sleep(for: .seconds(10))
                searchIsSlow = !Task.isCancelled
            }
            .onAppear {
                joiner.start()
            }
            .onDisappear {
                joiner.stop()
            }
        }
    }

    private var iconName: String {
        switch joiner.phase {
        case .received: "checkmark.circle.fill"
        case .connected: "iphone.and.arrow.left.and.arrow.right"
        default: "iphone.radiowaves.left.and.right"
        }
    }

    private var iconColor: AnyShapeStyle {
        switch joiner.phase {
        case .received: AnyShapeStyle(Tone.good.color)
        default: AnyShapeStyle(.tint)
        }
    }

    private var headline: String {
        switch joiner.phase {
        case .idle, .searching: "Looking for your family…"
        case .connected(let name): "Found \(name)"
        case .received(let name, _): "Join \(name)?"
        }
    }

    private var subtitle: String {
        switch joiner.phase {
        case .idle, .searching:
            "Keep this iPhone close to the parent’s iPhone."
        case .connected:
            "Ask the parent to tap Let in."
        case .received(let name, _):
            "Confirm below to join \(name)."
        }
    }
}
