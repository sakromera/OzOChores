import CloudKit
import CoreImage.CIFilterBuiltins
import Foundation
import MultipeerConnectivity
import NearbyInteraction
import SwiftUI
import UIKit

enum ProximityProtocol {
    static let serviceType = "ozochores-inv"
    static let tapThresholdMeters: Float = 0.18

    enum Packet: Codable, Equatable {
        case uwbToken(Data)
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
        var distanceMeters: Float?
        var invited: Bool
    }

    @Published private(set) var isActive = false
    @Published private(set) var nearbyPeers: [NearbyPeer] = []
    @Published private(set) var invitedCount = 0
    @Published private(set) var statusMessage = "Hold the top of this iPhone near a family member’s iPhone."
    @Published private(set) var errorMessage: String?

    let supportsUWB = NISession.deviceCapabilities.supportsPreciseDistanceMeasurement

    private var householdName = ""
    private var shareURL: URL?
    private var localPeerID: MCPeerID?
    private var mcSession: MCSession?
    private var advertiser: MCNearbyServiceAdvertiser?
    private var uwbSessions: [MCPeerID: NISession] = [:]
    private var peerConfigs: [MCPeerID: NINearbyPeerConfiguration] = [:]
    private var peerForUWB: [ObjectIdentifier: MCPeerID] = [:]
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
        self.statusMessage = supportsUWB
            ? "Ready — hold the top of this iPhone against the family member’s iPhone."
            : "Ready — keep the family member’s iPhone nearby and tap Send when it appears."
        advertiser.startAdvertisingPeer()
    }

    func stop() {
        advertiser?.stopAdvertisingPeer()
        advertiser?.delegate = nil
        advertiser = nil

        for session in uwbSessions.values {
            session.invalidate()
        }
        uwbSessions.removeAll()
        peerConfigs.removeAll()
        peerForUWB.removeAll()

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
            statusMessage = "Invite sent! Hold near another iPhone or tap Done."
            tearDownUWB(for: peerID)
        } catch {
            errorMessage = "Could not send invite: \(error.localizedDescription)"
        }
    }

    private func startUWB(for peerID: MCPeerID) {
        guard supportsUWB, uwbSessions[peerID] == nil else { return }
        let niSession = NISession()
        niSession.delegate = self
        uwbSessions[peerID] = niSession
        peerForUWB[ObjectIdentifier(niSession)] = peerID

        guard let token = niSession.discoveryToken,
              let tokenData = try? NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: true),
              let packetData = try? ProximityProtocol.encode(.uwbToken(tokenData)),
              let mcSession else {
            return
        }
        try? mcSession.send(packetData, toPeers: [peerID], with: .reliable)
    }

    private func tearDownUWB(for peerID: MCPeerID) {
        peerConfigs.removeValue(forKey: peerID)
        if let existing = uwbSessions.removeValue(forKey: peerID) {
            peerForUWB.removeValue(forKey: ObjectIdentifier(existing))
            existing.invalidate()
        }
    }

    private func handlePacket(_ packet: ProximityProtocol.Packet, from peerID: MCPeerID) {
        switch packet {
        case .uwbToken(let tokenData):
            guard let peerToken = try? NSKeyedUnarchiver.unarchivedObject(ofClass: NIDiscoveryToken.self, from: tokenData) else {
                return
            }
            if uwbSessions[peerID] == nil {
                startUWB(for: peerID)
            }
            let config = NINearbyPeerConfiguration(peerToken: peerToken)
            peerConfigs[peerID] = config
            uwbSessions[peerID]?.run(config)
        case .invite:
            break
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
            guard let self, let mcSession = self.mcSession, mcSession.connectedPeers.count < 6 else {
                invitationHandler(false, nil)
                return
            }
            invitationHandler(true, mcSession)
        }
    }

    nonisolated func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didNotStartAdvertisingPeer error: Error) {
        Task { @MainActor [weak self] in
            self?.errorMessage = "Could not start nearby discovery. Allow Local Network access in Settings, or use AirDrop / QR code below."
        }
    }
}

extension ProximityHostSession: MCSessionDelegate {
    nonisolated func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        Task { @MainActor [weak self] in
            guard let self, self.mcSession === session else { return }
            switch state {
            case .connected:
                let alreadySent = self.sentPeers.contains(peerID)
                if !self.nearbyPeers.contains(where: { $0.peerID == peerID }) {
                    let number = self.nextPeerNumber
                    self.nextPeerNumber += 1
                    let baseName = peerID.displayName
                    let label = baseName == "iPhone" ? "Family iPhone #\(number)" : baseName
                    self.nearbyPeers.append(
                        NearbyPeer(id: UUID(), peerID: peerID, label: label, distanceMeters: nil, invited: alreadySent)
                    )
                }
                self.statusMessage = self.supportsUWB
                    ? "Nearby iPhone connected — hold phones together to tap and send, or tap Send now."
                    : "Nearby iPhone connected — tap Send now to share the invite."
                if !alreadySent {
                    self.startUWB(for: peerID)
                }
            case .notConnected:
                self.nearbyPeers.removeAll { $0.peerID == peerID }
                self.tearDownUWB(for: peerID)
                if self.nearbyPeers.isEmpty && self.isActive {
                    self.statusMessage = self.supportsUWB
                        ? "Ready — hold the top of this iPhone against the family member’s iPhone."
                        : "Ready — keep the family member’s iPhone nearby and tap Send when it appears."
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

extension ProximityHostSession: NISessionDelegate {
    nonisolated func session(_ session: NISession, didUpdate nearbyObjects: [NINearbyObject]) {
        guard let distance = nearbyObjects.first?.distance else { return }
        let sessionKey = ObjectIdentifier(session)
        Task { @MainActor [weak self] in
            guard let self, let peerID = self.peerForUWB[sessionKey] else { return }
            if let idx = self.nearbyPeers.firstIndex(where: { $0.peerID == peerID }) {
                self.nearbyPeers[idx].distanceMeters = distance
                if !self.nearbyPeers[idx].invited && distance <= ProximityProtocol.tapThresholdMeters {
                    self.sendInvite(to: peerID)
                }
            }
        }
    }

    nonisolated func session(_ session: NISession, didRemove nearbyObjects: [NINearbyObject], reason: NINearbyObject.RemovalReason) {
        let sessionKey = ObjectIdentifier(session)
        Task { @MainActor [weak self] in
            guard let self, let peerID = self.peerForUWB[sessionKey] else { return }
            if let idx = self.nearbyPeers.firstIndex(where: { $0.peerID == peerID }) {
                self.nearbyPeers[idx].distanceMeters = nil
            }
            if reason == .timeout,
               !self.sentPeers.contains(peerID),
               self.mcSession?.connectedPeers.contains(peerID) == true,
               let config = self.peerConfigs[peerID] {
                session.run(config)
            }
        }
    }

    nonisolated func session(_ session: NISession, didInvalidateWith error: Error) {
        let sessionKey = ObjectIdentifier(session)
        Task { @MainActor [weak self] in
            guard let self, let peerID = self.peerForUWB.removeValue(forKey: sessionKey) else { return }
            self.uwbSessions.removeValue(forKey: peerID)
            self.peerConfigs.removeValue(forKey: peerID)
            if let idx = self.nearbyPeers.firstIndex(where: { $0.peerID == peerID }) {
                self.nearbyPeers[idx].distanceMeters = nil
            }
        }
    }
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
    @Published private(set) var distanceMeters: Float?
    @Published private(set) var errorMessage: String?

    let supportsUWB = NISession.deviceCapabilities.supportsPreciseDistanceMeasurement

    private var localPeerID: MCPeerID?
    private var mcSession: MCSession?
    private var browser: MCNearbyServiceBrowser?
    private var niSession: NISession?
    private var peerConfig: NINearbyPeerConfiguration?
    private var adminPeer: MCPeerID?
    private var discoveredHouseholds: [MCPeerID: String] = [:]
    private var invitedAdminPeers: Set<MCPeerID> = []
    private var retryTask: Task<Void, Never>?

    func start() {
        stop()
        errorMessage = nil
        distanceMeters = nil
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
            niSession?.invalidate()
            niSession = nil
            peerConfig = nil
            distanceMeters = nil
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

        niSession?.invalidate()
        niSession = nil
        peerConfig = nil

        mcSession?.disconnect()
        mcSession?.delegate = nil
        mcSession = nil
        localPeerID = nil
        adminPeer = nil
        distanceMeters = nil
        if case .received = phase {
            return
        }
        phase = .idle
    }

    private func startUWB(with peerID: MCPeerID) {
        guard supportsUWB, niSession == nil else { return }
        let session = NISession()
        session.delegate = self
        niSession = session
        guard let token = session.discoveryToken,
              let tokenData = try? NSKeyedArchiver.archivedData(withRootObject: token, requiringSecureCoding: true),
              let packetData = try? ProximityProtocol.encode(.uwbToken(tokenData)),
              let mcSession else {
            return
        }
        try? mcSession.send(packetData, toPeers: [peerID], with: .reliable)
    }

    private func handlePacket(_ packet: ProximityProtocol.Packet, from peerID: MCPeerID) {
        guard peerID == adminPeer else { return }
        switch packet {
        case .uwbToken(let tokenData):
            guard let peerToken = try? NSKeyedUnarchiver.unarchivedObject(ofClass: NIDiscoveryToken.self, from: tokenData) else {
                return
            }
            if niSession == nil {
                startUWB(with: peerID)
            }
            let config = NINearbyPeerConfiguration(peerToken: peerToken)
            peerConfig = config
            niSession?.run(config)
        case .invite(let householdName, let shareURLString):
            guard let rawURL = URL(string: shareURLString),
                  let validURL = try? DomainValidation.validateShareURL(rawURL) else {
                errorMessage = "Received an invalid invitation link. Ask the admin to try again."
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
        let name = info?["household"] ?? "family household"
        Task { @MainActor [weak self] in
            guard let self, let mcSession = self.mcSession, self.adminPeer == nil else { return }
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
            self?.invitedAdminPeers.remove(peerID)
            self?.discoveredHouseholds.removeValue(forKey: peerID)
            self?.discoveredAdmins.removeAll { $0.peerID == peerID }
        }
    }

    nonisolated func browser(_ browser: MCNearbyServiceBrowser, didNotStartBrowsingForPeers error: Error) {
        Task { @MainActor [weak self] in
            self?.errorMessage = "Could not search for nearby iPhones. Allow Local Network access in Settings, or tap the admin’s AirDrop / QR invite instead."
        }
    }
}

extension ProximityJoinSession: MCSessionDelegate {
    nonisolated func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        Task { @MainActor [weak self] in
            guard let self, self.mcSession === session else { return }
            switch state {
            case .connected:
                if self.adminPeer != nil {
                    return
                }
                self.adminPeer = peerID
                self.browser?.stopBrowsingForPeers()
                let householdName = self.discoveredHouseholds[peerID] ?? "family household"
                self.phase = .connected(householdName: householdName)
                self.startUWB(with: peerID)
            case .notConnected:
                self.invitedAdminPeers.remove(peerID)
                if self.adminPeer == peerID {
                    self.adminPeer = nil
                    self.distanceMeters = nil
                    self.peerConfig = nil
                    self.niSession?.invalidate()
                    self.niSession = nil
                    if case .received = self.phase { return }
                    self.phase = .searching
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

extension ProximityJoinSession: NISessionDelegate {
    nonisolated func session(_ session: NISession, didUpdate nearbyObjects: [NINearbyObject]) {
        guard let distance = nearbyObjects.first?.distance else { return }
        Task { @MainActor [weak self] in
            guard let self, self.niSession === session else { return }
            self.distanceMeters = distance
        }
    }

    nonisolated func session(_ session: NISession, didRemove nearbyObjects: [NINearbyObject], reason: NINearbyObject.RemovalReason) {
        Task { @MainActor [weak self] in
            guard let self, self.niSession === session else { return }
            self.distanceMeters = nil
            if reason == .timeout,
               let adminPeer = self.adminPeer,
               self.mcSession?.connectedPeers.contains(adminPeer) == true,
               let config = self.peerConfig {
                session.run(config)
            }
        }
    }

    nonisolated func session(_ session: NISession, didInvalidateWith error: Error) {
        Task { @MainActor [weak self] in
            guard let self, self.niSession === session else { return }
            self.niSession = nil
            self.peerConfig = nil
            self.distanceMeters = nil
        }
    }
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
    let household: Household
    let shareURL: URL
    let onManageSharing: () -> Void

    @StateObject private var host = ProximityHostSession()
    @State private var pulse = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(spacing: 12) {
                        ZStack {
                            Circle()
                                .fill(Color.accentColor.opacity(0.12))
                                .frame(width: 84, height: 84)
                                .scaleEffect(!reduceMotion && pulse ? 1.18 : 0.96)
                                .animation(
                                    reduceMotion ? nil : .easeInOut(duration: 1.4).repeatForever(autoreverses: true),
                                    value: pulse
                                )
                            Image(systemName: "iphone.radiowaves.left.and.right")
                                .font(.system(size: 36))
                                .foregroundStyle(.tint)
                        }
                        Text("Tap phones together")
                            .font(.headline)
                        Text(host.statusMessage)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)

                    if let error = host.errorMessage {
                        Text(error).font(.footnote).foregroundStyle(.red)
                    }

                    ForEach(host.nearbyPeers) { peer in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(peer.label).font(.body.weight(.medium))
                                if peer.invited {
                                    Text("Invite sent")
                                        .font(.caption)
                                        .foregroundStyle(.green)
                                } else if let meters = peer.distanceMeters {
                                    Text("\(Int((meters * 100).rounded())) cm away · Hold closer to tap")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                } else {
                                    Text("Nearby iPhone detected")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if peer.invited {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                            } else {
                                Button("Send now") {
                                    host.sendInvite(to: peer.peerID)
                                }
                                .buttonStyle(.borderedProminent)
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
                        .foregroundStyle(.green)
                    }
                } header: {
                    Text("In-App Proximity Tap")
                } footer: {
                    Text("Open OzOChores on the member’s iPhone, tap Join my family → Tap phones together, then hold the tops of both iPhones together.")
                }

                Section {
                    ShareLink(
                        item: shareURL,
                        subject: Text("Join \(household.name) on OzOChores"),
                        message: Text("Tap this link to join \(household.name) in OzOChores.")
                    ) {
                        Label("AirDrop tap or send link", systemImage: "square.and.arrow.up")
                    }
                } header: {
                    Text("AirDrop “Bring Devices Together” & Messages")
                } footer: {
                    Text("Open the share sheet and bring the tops of both iPhones together to AirDrop the invite even if OzOChores isn’t open yet, or send it via Messages.")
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
                                .accessibilityLabel("Household invitation QR code")
                            Text("Point the other iPhone’s Camera app at this code to join \(household.name).")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                    } header: {
                        Text("Scan QR Code")
                    }
                }

                Section {
                    Button("Manage members & iCloud sharing", systemImage: "person.2.badge.gearshape") {
                        host.stop()
                        dismiss()
                        onManageSharing()
                    }
                } header: {
                    Text("Access & Members")
                } footer: {
                    Text("Anyone with this invite link can join your household. Use Manage members & iCloud sharing anytime to view who joined or remove access.")
                }
            }
            .themedListBackground(themeManager.theme)
            .navigationTitle("Invite family member")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear {
                pulse = true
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
    let onInviteReceived: (URL) -> Void

    @StateObject private var joiner = ProximityJoinSession()
    @State private var pulse = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    ZStack {
                        Circle()
                            .fill(Color.accentColor.opacity(0.14))
                            .frame(width: 120, height: 120)
                            .scaleEffect(!reduceMotion && pulse ? 1.15 : 0.95)
                            .animation(
                                reduceMotion ? nil : .easeInOut(duration: 1.3).repeatForever(autoreverses: true),
                                value: pulse
                            )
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
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)

                        Button("Wrong household? Search again") {
                            joiner.start()
                        }
                        .font(.footnote)
                    } else if joiner.discoveredAdmins.count > 1, case .searching = joiner.phase {
                        VStack(spacing: 10) {
                            Text("Multiple nearby households found. Choose yours:")
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(.secondary)
                            ForEach(joiner.discoveredAdmins) { admin in
                                Button("Connect to \(admin.householdName)") {
                                    joiner.connect(to: admin)
                                }
                                .buttonStyle(.borderedProminent)
                            }
                        }
                    } else if let meters = joiner.distanceMeters {
                        Label("\(Int((meters * 100).rounded())) cm away", systemImage: "wave.3.right")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Color.accentColor.opacity(0.12), in: Capsule())
                    }

                    if let error = joiner.errorMessage {
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .multilineTextAlignment(.center)
                    }

                    Text("Ask the parent who set up the family to open OzOChores and tap Invite Member on Home.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.top, 16)
                }
                .frame(maxWidth: .infinity)
                .padding(24)
            }
            .navigationTitle("Tap phones to join")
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
            .onAppear {
                pulse = true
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

    private var iconColor: Color {
        switch joiner.phase {
        case .received: .green
        default: .accentColor
        }
    }

    private var headline: String {
        switch joiner.phase {
        case .idle, .searching: "Searching for admin’s iPhone…"
        case .connected(let name): "Hold near \(name)’s admin iPhone"
        case .received(let name, _): "Join \(name)?"
        }
    }

    private var subtitle: String {
        switch joiner.phase {
        case .idle, .searching:
            "Keep this iPhone near the family admin’s iPhone while their Invite screen is open."
        case .connected:
            joiner.supportsUWB
                ? "Hold the tops of both iPhones together to receive the invitation automatically, or ask the admin to tap Send now."
                : "Connected! Ask the admin to tap Send now on their iPhone."
        case .received(let name, _):
            "Tap detected! Confirm below to join \(name)."
        }
    }
}
