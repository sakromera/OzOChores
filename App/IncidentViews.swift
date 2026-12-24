import AVFoundation
import PhotosUI
import SwiftUI

/// Records one short voice note, or plays one back.
@MainActor
@Observable
final class VoiceNote: NSObject, AVAudioRecorderDelegate, AVAudioPlayerDelegate {
    private(set) var isRecording = false
    private(set) var isPlaying = false
    private(set) var startedAt: Date?
    private(set) var data: Data?
    private(set) var seconds = 0
    var error: String?
    @ObservationIgnored private var recorder: AVAudioRecorder?
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var interruption: NSObjectProtocol?

    override init() {
        super.init()
        interruption = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
    }

    deinit {
        if let interruption { NotificationCenter.default.removeObserver(interruption) }
    }

    func load(_ data: Data, seconds: Int) {
        self.data = data
        self.seconds = seconds
    }

    func record() async {
        error = nil
        guard await AVAudioApplication.requestRecordPermission() else {
            error = "Allow microphone access in Settings to record a voice note."
            return
        }
        guard !isRecording else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .spokenAudio, options: [.defaultToSpeaker])
            try session.setActive(true)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("voice-\(UUID().uuidString).m4a")
            let recorder = try AVAudioRecorder(url: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 22_050,
                AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32_000,
            ])
            recorder.delegate = self
            guard recorder.record(forDuration: TimeInterval(IncidentDraft.maxVoiceSeconds)) else {
                throw AppError.message("Recording couldn’t start. Try again.")
            }
            self.recorder = recorder
            startedAt = Date()
            isRecording = true
        } catch {
            releaseAudio()
            self.error = error.localizedDescription
        }
    }

    func play() {
        guard let data else { return }
        error = nil
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
            try AVAudioSession.sharedInstance().setActive(true)
            let player = try AVAudioPlayer(data: data)
            player.delegate = self
            self.player = player
            isPlaying = player.play()
            if !isPlaying { throw AppError.message("") }
        } catch {
            releaseAudio()
            self.error = "This voice note couldn’t be played."
        }
    }

    func stop() {
        if let recorder {
            recorder.stop()
            finishRecording(at: recorder.url, successfully: true)
        }
        if isPlaying {
            player?.stop()
            isPlaying = false
            releaseAudio()
        }
        player = nil
    }

    func remove() {
        stop()
        data = nil
        seconds = 0
    }

    private func finishRecording(at url: URL, successfully: Bool) {
        // Stopping by hand and the recorder's own callback both end up here.
        guard isRecording else { return }
        defer { try? FileManager.default.removeItem(at: url) }
        isRecording = false
        recorder = nil
        let elapsed = startedAt.map { Date().timeIntervalSince($0) } ?? 0
        startedAt = nil
        releaseAudio()
        guard successfully, let recorded = try? Data(contentsOf: url) else {
            error = "The voice note couldn’t be saved. Record it again."
            return
        }
        data = recorded
        seconds = min(IncidentDraft.maxVoiceSeconds, max(1, Int(elapsed.rounded())))
    }

    private func releaseAudio() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    nonisolated func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        let url = recorder.url
        Task { @MainActor in self.finishRecording(at: url, successfully: flag) }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            self.isPlaying = false
            self.releaseAudio()
        }
    }
}

private struct VoicePlaybackButton: View {
    let voice: VoiceNote

    var body: some View {
        Button {
            voice.isPlaying ? voice.stop() : voice.play()
        } label: {
            Label(
                voice.isPlaying ? "Stop" : "Play voice note (\(voice.seconds) sec)",
                systemImage: voice.isPlaying ? "stop.circle.fill" : "play.circle.fill"
            )
        }
    }
}

/// The one place an admin adds a bonus or takes money away, and where a member reports another member.
struct AdjustmentForm: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    let household: Household
    let isAdmin: Bool
    var initialMemberID: String?

    @State private var draftID = UUID().uuidString
    @State private var wantsBonus = true
    @State private var memberUID = ""
    @State private var otherUID = ""
    @State private var reason = ""
    @State private var category: MisbehaviorCategory?
    @State private var note = ""
    @State private var amount = ""
    @State private var occurredAt = Date()
    @State private var voice = VoiceNote()
    @State private var photo: (data: Data, image: UIImage)?
    @State private var photoSelection: PhotosPickerItem?
    @State private var showCamera = false
    @State private var photoError: String?
    @State private var loadingPhoto = false
    @State private var operation = OperationStatus()
    /// A save failed without a clear answer. Trying again is safe, but not for other people or as another type, which could save both.
    @State private var mayBeSaved = false

    private let bonusReasons = ["Extra helpful", "Great attitude", "Thank you", "Above and beyond", "Balance correction"]

    private var isBonus: Bool { isAdmin && wantsBonus }
    /// Who gives a bonus or gets a deduction's money. For admins, nil means the family.
    private var other: String? { isAdmin ? (otherUID.isEmpty ? nil : otherUID) : store.uid }
    private var amountMinor: Int? { try? household.minorUnits(amount) }
    /// Money that moves between two members counts now. Everything else counts in the week it happened.
    private var week: String { household.week(containing: other != nil ? Date() : occurredAt) }

    /// What saving would do to each member's week.
    private var changes: [(uid: String, change: Int)] {
        guard let amountMinor, !memberUID.isEmpty else { return [] }
        let change = isBonus ? amountMinor : -amountMinor
        return [(memberUID, change)] + (other.map { [($0, -change)] } ?? [])
    }

    private var missing: String? {
        let eligible = Set(store.earningMembers.map(\.id))
        func isBlank(_ text: String) -> Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if !eligible.contains(memberUID) { return isBonus ? "Choose who gets the bonus." : "Choose who misbehaved." }
        if let other, !eligible.contains(other) || other == memberUID {
            return isBonus ? "Choose who the money comes from." : "Choose who gets the money."
        }
        if isBonus && isBlank(reason) { return "Enter a short reason." }
        if !isBonus && category == nil { return "Choose what happened." }
        if isAdmin && !isBonus && category == .other && isBlank(note) { return "Say what happened in the note." }
        if amountMinor == nil { return "Enter an amount greater than zero." }
        if voice.isRecording { return "Stop the recording first." }
        if isAdmin, let locked = changes.first(where: { record(of: $0.uid)?.payoutId != nil }) {
            return "That week is already locked or paid for \(store.name(for: locked.uid)). Choose another date."
        }
        return nil
    }

    private var title: String { isAdmin ? "Bonus or deduction" : "Report misbehavior" }

    private var submitTitle: String {
        guard isAdmin else { return "Send report" }
        let amount = amountMinor.map { " \(household.money($0))" } ?? ""
        guard let other else { return isBonus ? "Add\(amount) bonus" : "Deduct\(amount)" }
        return "Move\(amount) to \(store.name(for: isBonus ? memberUID : other))"
    }

    var body: some View {
        Form {
            peopleSection.disabled(mayBeSaved)
            if isBonus { bonusSection } else { deductionSection }
            amountSection
            if isAdmin && !changes.isEmpty { impactSection }
            if !isBonus {
                voiceSection
                photoSection
            }
            submitSection
            OperationFeedback(status: operation)
        }
        .disabled(operation.busy)
        .themedListBackground(themeManager.theme)
        .keyboardDoneToolbar()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .interactiveDismissDisabled(operation.busy || voice.isRecording || voice.data != nil || photo != nil || !note.isEmpty)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }.disabled(operation.busy)
            }
        }
        .onAppear {
            guard memberUID.isEmpty else { return }
            let people = store.earningMembers.filter { isAdmin || $0.id != store.uid }
            if let initialMemberID, people.contains(where: { $0.id == initialMemberID }) {
                memberUID = initialMemberID
            } else if people.count == 1 {
                memberUID = people[0].id
            }
        }
        .onChange(of: memberUID) { _, uid in if uid == otherUID { otherUID = "" } }
        .onChange(of: wantsBonus) { _, _ in
            voice.stop()
            // Who gives and who gets just swapped, so the other person has to be chosen again.
            otherUID = ""
        }
        .onChange(of: scenePhase) { _, phase in if phase == .background { voice.stop() } }
        .onDisappear { voice.stop() }
        .onChange(of: photoSelection) { _, item in
            guard let item else { return }
            photoSelection = nil
            loadPhoto {
                guard let raw = try await item.loadTransferable(type: Data.self) else {
                    throw AppError.message("The photo could not be loaded.")
                }
                return try await Task.detached { try PhotoEncoding.jpeg(PhotoEncoding.thumbnail(raw)) }.value
            }
        }
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { captured in
                showCamera = false
                guard let captured else { return }
                loadPhoto {
                    let scaled = PhotoEncoding.scaled(captured)
                    return try await Task.detached { try PhotoEncoding.jpeg(scaled) }.value
                }
            }
            .ignoresSafeArea()
        }
    }

    private var peopleSection: some View {
        Section {
            if isAdmin {
                Picker("Type", selection: $wantsBonus) {
                    Text("+ Bonus").tag(true)
                    Text("− Deduction").tag(false)
                }
                .pickerStyle(.segmented)
            }
            Picker(isAdmin ? "Member" : "Who misbehaved?", selection: $memberUID) {
                Text("Choose").tag("")
                ForEach(store.earningMembers.filter { isAdmin || $0.id != store.uid }) { Text($0.displayName).tag($0.id) }
            }
            if isAdmin, !memberUID.isEmpty {
                Picker(isBonus ? "Money comes from" : "Money goes to", selection: $otherUID) {
                    Text("Family").tag("")
                    ForEach(store.earningMembers.filter { $0.id != memberUID }) { Text($0.displayName).tag($0.id) }
                }
            }
        }
    }

    private var bonusSection: some View {
        Section("What for?") {
            TextField("Reason (e.g. Helped carry groceries)", text: $reason)
            chips(bonusReasons, selected: { reason == $0 }) { reason = $0 }
            datePicker
        }
    }

    private var deductionSection: some View {
        Section("What happened?") {
            chips(MisbehaviorCategory.misbehaviors.map(\.title), selected: { category?.title == $0 }) { title in
                category = MisbehaviorCategory.misbehaviors.first { $0.title == title }
            }
            TextField(category == .other && isAdmin ? "Say what happened" : "Add a note (optional)", text: $note, axis: .vertical)
                .lineLimit(2...6)
            datePicker
        }
    }

    private var datePicker: some View {
        DatePicker(
            "When",
            selection: $occurredAt,
            in: household.earliestCompletionDate...max(Date(), household.earliestCompletionDate)
        )
    }

    private var amountSection: some View {
        Section {
            HStack {
                Text(household.currency).foregroundStyle(.secondary)
                TextField(isAdmin ? "Amount" : "Estimated amount", text: $amount)
                    .keyboardType(.decimalPad)
            }
            chips(household.quickAmountMajors.map { "\($0) \(household.currency)" }, selected: { "\(amount) \(household.currency)" == $0 }) {
                amount = String($0.prefix { $0 != " " })
            }
        } header: {
            Text(isAdmin ? "Amount" : "What should it cost?")
        } footer: {
            if !isAdmin {
                Text("An admin decides the final amount. If it’s approved, the money moves to you. The person you report can see this right away, including the note, voice note and photo.")
            }
        }
    }

    private var impactSection: some View {
        Section {
            ForEach(changes, id: \.uid) { uid, change in
                let now = store.balance(of: uid, week: week, adding: 0)
                let after = store.balance(of: uid, week: week, adding: change)
                LabeledContent(store.name(for: uid)) {
                    Text("\(household.money(now)) → \(Text(household.money(after)).bold().foregroundStyle(after < 0 ? .red : .primary))")
                }
                if after < 0 {
                    Text("\(store.name(for: uid)) will owe \(household.money(-after)). It comes out of what they earn next.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
        } header: {
            Text("Balance, \(household.weekRangeLabel(for: week))")
        } footer: {
            let shown = isBonus ? "" : ", including the note, voice note and photo"
            Text((other == nil ? "" : "Money between two members always counts in the current week. ")
                + (other == nil ? "\(store.name(for: memberUID)) can see this" : "Both members can see this") + "\(shown).")
        }
    }

    private var voiceSection: some View {
        Section("Voice note (optional)") {
            if voice.isRecording, let startedAt = voice.startedAt {
                Button(role: .destructive) { voice.stop() } label: {
                    HStack {
                        Label("Stop recording", systemImage: "stop.circle.fill")
                        Spacer()
                        Text(timerInterval: startedAt...startedAt.addingTimeInterval(TimeInterval(IncidentDraft.maxVoiceSeconds)))
                            .monospacedDigit()
                    }
                }
            } else if voice.data != nil {
                VoicePlaybackButton(voice: voice)
                Button("Remove voice note", systemImage: "trash", role: .destructive) { voice.remove() }
            } else {
                Button("Record a voice note", systemImage: "mic.fill") {
                    Task { await voice.record() }
                }
            }
            if let error = voice.error { Text(error).font(.caption).foregroundStyle(.red) }
        }
    }

    private var photoSection: some View {
        Section("Photo (optional)") {
            if let photo {
                Image(uiImage: photo.image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: 220)
                    .clipShape(.rect(cornerRadius: 12))
                    .accessibilityLabel("Proof photo")
                Button("Remove photo", systemImage: "trash", role: .destructive) { self.photo = nil }
            } else {
                if UIImagePickerController.isSourceTypeAvailable(.camera) {
                    Button("Take photo", systemImage: "camera.fill") {
                        Task {
                            if await AVCaptureDevice.requestAccess(for: .video) {
                                showCamera = true
                            } else {
                                photoError = "Allow camera access in Settings or choose from your library."
                            }
                        }
                    }
                }
                PhotosPicker(selection: $photoSelection, matching: .images) {
                    Label("Choose from library", systemImage: "photo.on.rectangle")
                }
            }
            if loadingPhoto { ProgressView() }
            if let photoError { Text(photoError).font(.caption).foregroundStyle(.red) }
        }
    }

    private var submitSection: some View {
        Section {
            Button(action: submit) {
                Text(submitTitle)
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .tint(isAdmin ? (isBonus ? .green : .red) : nil)
            .disabled(missing != nil || operation.busy || loadingPhoto)
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        } footer: {
            if let missing { Label(missing, systemImage: "info.circle") }
        }
    }

    private func record(of uid: String) -> RewardWeek? {
        store.weeks.first { $0.uid == uid && $0.week == week }
    }

    private func chips(_ titles: [String], selected: @escaping (String) -> Bool, action: @escaping (String) -> Void) -> some View {
        WrappingChipLayout {
            ForEach(titles, id: \.self) { title in
                chip(title, selected: selected(title)) { action(title) }
            }
        }
        .padding(.vertical, 2)
    }

    private func chip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.caption.weight(.semibold))
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(selected ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.12), in: Capsule())
            .foregroundStyle(selected ? Color.accentColor : .primary)
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? [.isSelected] : [])
    }

    private func loadPhoto(_ encode: @escaping @MainActor () async throws -> Data) {
        loadingPhoto = true
        photoError = nil
        Task {
            defer { loadingPhoto = false }
            do {
                let data = try await encode()
                guard let image = UIImage(data: data) else { throw AppError.message("The photo could not be opened.") }
                photo = (data, image)
            } catch {
                photoError = error.localizedDescription
            }
        }
    }

    private func submit() {
        voice.stop()
        operation.run {
            let amountMinor = try household.minorUnits(amount)
            let date = min(occurredAt, Date())
            do {
                if isBonus, other == nil {
                    try await store.addAdHocReward(
                        rewardId: draftID,
                        uid: memberUID,
                        reason: reason,
                        amountMinor: amountMinor,
                        occurredAt: date
                    )
                } else {
                    guard let category = isBonus ? .bonus : category else { return }
                    try await save(IncidentDraft(
                        id: draftID,
                        accusedUid: isBonus ? other ?? "" : memberUID,
                        affectedUid: isBonus ? memberUID : other,
                        category: category,
                        note: isBonus ? reason : note,
                        photo: isBonus ? nil : photo?.data,
                        voice: isBonus ? nil : voice.data,
                        voiceSeconds: voice.seconds,
                        amountMinor: amountMinor,
                        occurredAt: date
                    ))
                }
            } catch {
                if (error as? AppError)?.isValidation != true { mayBeSaved = true }
                throw error
            }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            dismiss()
        }
    }

    private func save(_ draft: IncidentDraft) async throws {
        do {
            try await store.createIncident(draft)
        } catch {
            // It may have been saved even though the reply was lost.
            await store.refresh()
            guard let saved = store.incidents.first(where: { $0.id == draft.id }),
                  let uid = store.uid, (try? draft.matches(saved, createdBy: uid)) != nil else { throw error }
        }
    }
}

struct IncidentRow: View {
    @EnvironmentObject private var store: ChoresStore
    let household: Household
    let incident: Incident

    var body: some View {
        let state = IncidentState(incident, transfer: store.transfer(for: incident))
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label(incident.category.title, systemImage: "exclamationmark.bubble.fill")
                    .font(.body.weight(.medium))
                Spacer()
                Text(household.money(incident.amountMinor))
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .strikethrough(state.isUndone)
                    .fixedSize()
            }
            HStack(spacing: 6) {
                Text(([incident.accusedUid] + [incident.affectedUid].compactMap { $0 }).map(store.name).joined(separator: " → "))
                    .lineLimit(2)
                if incident.voiceSeconds != nil { Image(systemName: "waveform").accessibilityLabel("Has a voice note") }
                if incident.hasPhoto { Image(systemName: "photo").accessibilityLabel("Has a photo") }
                Spacer()
                Text(state.title)
                    .fontWeight(.semibold)
                    .fixedSize()
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(state.color.opacity(0.15), in: Capsule())
                    .foregroundStyle(state.color)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}

private struct IncidentState {
    let title: String
    let color: Color
    let isUndone: Bool

    init(_ incident: Incident, transfer: AdHocReward?) {
        isUndone = incident.status == .rejected || transfer?.isReversed == true
        switch incident.status {
        case .approved where transfer?.isReversed == true: (title, color) = ("Undone", .secondary)
        case .approved: (title, color) = (incident.wasRecordedByAdmin ? "Recorded" : "Approved", .green)
        case .pending: (title, color) = ("Pending", .orange)
        case .rejected: (title, color) = ("Rejected", .red)
        }
    }
}

/// The misbehavior section on both Home screens.
struct IncidentSection: View {
    @EnvironmentObject private var store: ChoresStore
    let household: Household
    let isAdmin: Bool
    /// Members report from here. Admins use Bonus / Deduction instead.
    var onReport: (() -> Void)?

    var body: some View {
        // Admins already see pending reports under Needs review.
        let recent = store.misbehaviors.filter { !isAdmin || $0.status != .pending }
        let onReport = store.earningMembers.count > 1 ? onReport : nil
        if onReport != nil || !recent.isEmpty {
            Section("Misbehavior") {
                if let onReport {
                    Button("Report misbehavior", systemImage: "exclamationmark.bubble", action: onReport)
                }
                ForEach(recent.prefix(3)) { incident in
                    NavigationLink {
                        IncidentDetails(household: household, incidentID: incident.id)
                    } label: {
                        IncidentRow(household: household, incident: incident)
                    }
                }
                if recent.count > 3 {
                    NavigationLink("See all \(store.misbehaviors.count) reports") {
                        IncidentList(household: household)
                    }
                    .font(.subheadline.weight(.medium))
                }
            }
        }
    }
}

struct IncidentList: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    let household: Household

    var body: some View {
        List(store.misbehaviors) { incident in
            NavigationLink {
                IncidentDetails(household: household, incidentID: incident.id)
            } label: {
                IncidentRow(household: household, incident: incident)
            }
        }
        .themedListBackground(themeManager.theme)
        .refreshable { await store.refresh() }
        .navigationTitle("Misbehavior")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct IncidentDetails: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    let household: Household
    let incidentID: String
    @State private var evidence: IncidentEvidence?
    @State private var evidenceError: String?
    @State private var evidenceAttempt = 0
    @State private var voice = VoiceNote()
    @State private var showingPhoto = false
    @State private var amount = ""
    @State private var comment = ""
    @State private var confirmingUndo = false
    @State private var searched = false
    @State private var operation = OperationStatus()

    private var isAdmin: Bool {
        store.isOwner || store.uid.flatMap { store.memberRecord(for: $0) }?.isAdmin == true
    }

    var body: some View {
        Group {
            if let incident = store.incidents.first(where: { $0.id == incidentID }) {
                form(incident)
            } else if searched {
                ContentUnavailableView(
                    "Report unavailable",
                    systemImage: "doc",
                    description: Text(store.syncError ?? "It may have been removed.")
                )
            } else {
                ProgressView("Loading report…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .task {
                        await store.refresh()
                        searched = true
                    }
            }
        }
        .themedListBackground(themeManager.theme)
        .navigationTitle(store.incidents.first { $0.id == incidentID }?.category == .bonus ? "Bonus" : "Misbehavior")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func form(_ incident: Incident) -> some View {
        let accused = store.name(for: incident.accusedUid)
        let affected = incident.affectedUid.map(store.name)
        let transfer = store.transfer(for: incident)
        let state = IncidentState(incident, transfer: transfer)
        let commentRequired = household.rules.requireRejectionComment
        let isBonus = incident.category == .bonus

        Form {
            Section {
                LabeledContent("Status") { Text(state.title).foregroundStyle(state.color).bold() }
                LabeledContent(isBonus ? "What for" : "What happened", value: isBonus ? incident.note ?? "" : incident.category.title)
                LabeledContent(isBonus ? "Money from" : "Misbehaved", value: accused)
                if let affected, !isBonus {
                    LabeledContent(incident.wasRecordedByAdmin ? "Affected" : "Reported by", value: affected)
                }
                LabeledContent("When", value: household.completionTime(incident.occurredAt))
                if !incident.wasRecordedByAdmin {
                    LabeledContent("Estimated amount", value: household.money(incident.estimatedMinor))
                }
                if let finalMinor = incident.finalMinor {
                    LabeledContent(affected.map { "Moved to \($0)" } ?? "Moved to the family") {
                        Text(household.money(finalMinor)).bold().strikethrough(state.isUndone)
                    }
                }
                if let reviewer = incident.reviewedByUid {
                    LabeledContent(incident.wasRecordedByAdmin ? "Recorded by" : "Decided by", value: store.name(for: reviewer))
                }
                if let comment = incident.adminComment {
                    LabeledContent("Admin’s comment", value: comment)
                }
                if let reason = transfer?.reversalReason {
                    LabeledContent("Undone because", value: reason)
                }
            }

            if let note = incident.note, !isBonus {
                Section("Note") { Text(note).textSelection(.enabled) }
            }

            if incident.hasPhoto || incident.voiceSeconds != nil {
                evidenceSection(incident)
            }

            if isAdmin, incident.status == .pending {
                Section {
                    HStack {
                        Text(household.currency).foregroundStyle(.secondary)
                        TextField("Final amount", text: $amount).keyboardType(.decimalPad)
                    }
                    TextField(
                        commentRequired ? "Comment (needed to reject)" : "Comment (optional)",
                        text: $comment,
                        axis: .vertical
                    )
                    .lineLimit(2...5)
                    if let current = store.weeks.first(where: {
                        $0.uid == incident.accusedUid && $0.week == household.week(containing: Date())
                    })?.balanceMinor ?? Optional(0), let final = try? household.minorUnits(amount), final > current {
                        Text("\(accused) has \(household.money(current)) this week, so this leaves them at \(household.money(current - final)).")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                } header: {
                    Text("Your decision")
                } footer: {
                    Text("Approving takes this amount from \(accused) and gives it to \(affected ?? "the family"), in this week’s rewards.")
                }

                Section {
                    let final = try? household.minorUnits(amount)
                    Button {
                        decide(final)
                    } label: {
                        Text(final.map { "Approve and move \(household.money($0))" } ?? "Approve")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(final == nil || operation.busy)
                    Button("Reject", role: .destructive) { decide(nil) }
                        .frame(maxWidth: .infinity)
                        .disabled(operation.busy || (commentRequired && comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                }
            }

            if isAdmin, let transfer, !transfer.isReversed {
                let locked = store.weeks.contains {
                    incident.involves($0.uid) && $0.week == transfer.week && $0.payoutId != nil
                }
                let undo = affected == nil ? "Undo deduction" : "Undo transfer"
                Section {
                    Button(undo, role: .destructive) { confirmingUndo = true }
                        .disabled(operation.busy || locked)
                } footer: {
                    if locked {
                        Text("That week is already locked or paid\(affected.map { " for \(accused) or \($0)" } ?? ""). Use Bonus or deduction to correct it.")
                    }
                }
                .confirmationDialog("\(undo)?", isPresented: $confirmingUndo, titleVisibility: .visible) {
                    Button(undo, role: .destructive) {
                        operation.run { try await store.reverseAdHocReward(rewardId: transfer.id) }
                    }
                } message: {
                    Text(transfer.reversalMessage(memberName: store.name(for: transfer.uid), household: household))
                }
            }
            OperationFeedback(status: operation)
        }
        .keyboardDoneToolbar()
        .onAppear {
            if amount.isEmpty { amount = household.amountText(incident.estimatedMinor) }
        }
        .onDisappear { voice.stop() }
    }

    @ViewBuilder
    private func evidenceSection(_ incident: Incident) -> some View {
        Section("Proof") {
            if let evidence {
                if evidence.voice != nil { VoicePlaybackButton(voice: voice) }
                if let error = voice.error { Text(error).font(.caption).foregroundStyle(.red) }
                if let image = evidence.photo.flatMap(UIImage.init) {
                    Button { showingPhoto = true } label: {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(maxHeight: 260)
                            .clipShape(.rect(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Proof photo. Double tap to view full screen.")
                    .fullScreenCover(isPresented: $showingPhoto) {
                        ZoomablePhotoView(image: image, label: "Proof photo")
                            .background(Color.black)
                            .overlay(alignment: .topTrailing) {
                                Button("Done") { showingPhoto = false }
                                    .buttonStyle(.borderedProminent)
                                    .padding()
                            }
                    }
                }
            } else if let evidenceError {
                Text(evidenceError).foregroundStyle(.red)
                Button("Try again") {
                    self.evidenceError = nil
                    evidenceAttempt += 1
                }
            } else {
                ProgressView()
            }
        }
        .task(id: evidenceAttempt) {
            guard evidence == nil else { return }
            do {
                let loaded = try await store.backend.incidentEvidence(incidentId: incidentID)
                if let data = loaded.voice { voice.load(data, seconds: incident.voiceSeconds ?? 0) }
                evidence = loaded
            } catch {
                if !Task.isCancelled { evidenceError = error.localizedDescription }
            }
        }
    }

    private func decide(_ approvedMinor: Int?) {
        operation.run {
            try await store.reviewIncident(incidentId: incidentID, approvedMinor: approvedMinor, comment: comment)
        }
    }
}
