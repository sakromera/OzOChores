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

/// The one place a parent adds a bonus or takes money away, and where a child tells a parent about another one.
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
        if !eligible.contains(memberUID) { return !isAdmin ? "Choose who it’s about." : isBonus ? "Choose who gets the bonus." : "Choose who loses the money." }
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

    private var title: String { isAdmin ? "Bonus or deduction" : "Tell a parent" }

    private var submitTitle: String {
        guard isAdmin else { return "Send to a parent" }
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
            Picker(!isAdmin ? "Who is it about?" : isBonus ? "For" : "From", selection: $memberUID) {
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
                TextField("Amount", text: $amount)
                    .keyboardType(.decimalPad)
            }
            chips(household.quickAmountMajors.map { "\($0) \(household.currency)" }, selected: { "\(amount) \(household.currency)" == $0 }) {
                amount = String($0.prefix { $0 != " " })
            }
        } header: {
            Text(isAdmin ? "Amount" : "How much would make it right?")
        } footer: {
            if !isAdmin { Text("A parent decides the amount. If they approve it, the money moves to you.") }
        }
    }

    private var impactSection: some View {
        Section {
            BalanceRows(household: household, changes: changes, week: week)
        } header: {
            Text("Balance, \(household.weekRangeLabel(for: week))")
        } footer: {
            let shown = isBonus ? "" : ", including the note, voice note and photo"
            Text((other == nil ? "" : "Money between two children always counts in the current week. ")
                + (other == nil ? "\(store.name(for: memberUID)) can see this" : "Both of them can see this") + "\(shown).")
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
            if let error = voice.error { Text(error).font(.caption).foregroundStyle(Tone.bad.color) }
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
            if let photoError { Text(photoError).font(.caption).foregroundStyle(Tone.bad.color) }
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
            .tint(isAdmin ? (isBonus ? Tone.approveFill : Color(hex: 0xB3261E)) : themeManager.theme.fill)
            .disabled(missing != nil || operation.busy || loadingPhoto)
            .bareListRow()
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if let missing { Label(missing, systemImage: "info.circle") }
                if !isAdmin {
                    Text("\(memberUID.isEmpty ? "The person it’s about" : store.name(for: memberUID)) can see this right away, including your note, voice note and photo.")
                }
            }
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

/// What each person's balance is now, and what a change would leave.
struct BalanceRows: View {
    @EnvironmentObject private var store: ChoresStore
    let household: Household
    let changes: [(uid: String, change: Int)]
    let week: String

    var body: some View {
        ForEach(changes, id: \.uid) { uid, change in
            let now = store.balance(of: uid, week: week, adding: 0)
            let after = store.balance(of: uid, week: week, adding: change)
            LabeledContent(store.name(for: uid)) {
                Text("\(household.money(now)) → \(Text(household.money(after)).bold().foregroundStyle(after < 0 ? Tone.bad.color : .primary))")
            }
            if after < 0 {
                Text("\(store.name(for: uid)) will owe \(household.money(-after)). It comes out of what they earn next.")
                    .font(.caption)
                    .foregroundStyle(Tone.waiting.color)
            }
        }
    }
}

struct IncidentRow: View {
    @EnvironmentObject private var store: ChoresStore
    let household: Household
    let incident: Incident

    var body: some View {
        let state = IncidentState(incident, transfer: store.transfer(for: incident), forParent: store.isParent)
        let extras = [incident.voiceSeconds != nil ? "voice note" : nil, incident.hasPhoto ? "photo" : nil].compactMap { $0 }
        LedgerRow(
            title: store.headline(for: incident),
            caption: ([incident.category.title] + extras).joined(separator: " · "),
            amount: household.money(incident.amountMinor),
            isStruck: state.isUndone
        ) {
            IconTile(symbol: "exclamationmark.bubble.fill")
        } chips: {
            StatusChip(state.title, state.tone, symbol: state.symbol)
        }
    }
}

extension ChoresStore {
    /// "Maya reported Alex", or "Deduction for Alex" when a parent recorded it.
    func headline(for incident: Incident) -> String {
        func name(_ uid: String) -> String { uid == self.uid ? "you" : self.name(for: uid) }
        guard !incident.wasRecordedByAdmin, let reporter = incident.affectedUid else {
            return "Deduction for \(name(incident.accusedUid))"
        }
        let subject = name(reporter)
        return "\(subject.prefix(1).uppercased())\(subject.dropFirst()) reported \(name(incident.accusedUid))"
    }
}

private struct IncidentState {
    let title: String
    let tone: Tone
    var symbol: String?
    let isUndone: Bool

    init(_ incident: Incident, transfer: AdHocReward?, forParent: Bool) {
        isUndone = incident.status == .rejected || transfer?.isReversed == true
        switch incident.status {
        case .approved where transfer?.isReversed == true: (title, tone) = ("Undone", .neutral)
        case .approved: (title, tone) = (incident.wasRecordedByAdmin ? "Recorded" : "Approved", .good)
        case .pending: (title, tone) = (incident.status.title(forParent: forParent), .waiting)
        // Unlike a chore, there's nothing to fix and send again.
        case .rejected: (title, tone, symbol) = ("Declined", .neutral, "xmark")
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
        .navigationTitle("Past reports")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct IncidentDetails: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    let household: Household
    let incidentID: String
    /// Shown instead of what kind of page this is.
    var title: String?
    /// Called once a parent has decided. Without it, the page stays open with the result.
    var onDecided: () -> Void = {}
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
    @FocusState private var typing: Bool

    private var isAdmin: Bool { store.isParent }

    var body: some View {
        let incident = store.incidents.first { $0.id == incidentID }
        let canDecide = isAdmin && incident?.status == .pending
        Group {
            if let incident {
                form(incident, canDecide: canDecide)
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
        .hidesTabs(canDecide)
        .navigationTitle(title ?? (incident?.category == .bonus ? "Bonus" : "Report"))
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func form(_ incident: Incident, canDecide: Bool) -> some View {
        let accused = store.name(for: incident.accusedUid)
        let affected = incident.affectedUid.map(store.name)
        let transfer = store.transfer(for: incident)
        let state = IncidentState(incident, transfer: transfer, forParent: isAdmin)
        let finalMinor = try? household.minorUnits(amount)
        let commentRequired = household.rules.requireRejectionComment
        let isBonus = incident.category == .bonus

        Form {
            Section {
                if !isBonus { Text(store.headline(for: incident)).font(.headline) }
                LabeledContent("Status") { StatusChip(state.title, state.tone, symbol: state.symbol) }
                if !isAdmin && incident.status == .pending {
                    Text("No money has changed yet. A parent will decide.").foregroundStyle(.secondary)
                }
                LabeledContent(isBonus ? "What for" : "What happened", value: isBonus ? incident.note ?? "" : incident.category.title)
                // The headline already says who reported whom.
                if isBonus {
                    LabeledContent("Money from", value: accused)
                } else if let affected, incident.wasRecordedByAdmin {
                    LabeledContent("Money to", value: affected)
                }
                LabeledContent("When", value: household.relativeCompletionTime(incident.occurredAt))
                if !incident.wasRecordedByAdmin {
                    LabeledContent("Suggested amount", value: household.money(incident.estimatedMinor))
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
                    LabeledContent("Parent’s note", value: comment)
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

            if canDecide {
                Section {
                    HStack {
                        Text(household.currency).foregroundStyle(.secondary)
                        TextField("Amount", text: $amount).keyboardType(.decimalPad).focused($typing)
                    }
                    TextField(
                        commentRequired ? "Note (needed to decline)" : "Note (optional)",
                        text: $comment,
                        axis: .vertical
                    )
                    .lineLimit(2...5)
                    .focused($typing)
                    if let finalMinor {
                        BalanceRows(
                            household: household,
                            changes: [(incident.accusedUid, -finalMinor)] + (incident.affectedUid.map { [($0, finalMinor)] } ?? []),
                            week: household.week(containing: Date())
                        )
                    }
                } header: {
                    Text("Your decision")
                } footer: {
                    Text("If you approve, the amount moves from \(accused) to \(affected ?? "the family") in this week’s balance.")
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
        .safeAreaInset(edge: .bottom) {
            // The keyboard's own Done button would cover them.
            if canDecide && !typing {
                DecisionButtons(
                    declineTitle: "Decline",
                    approveTitle: finalMinor.map { "Approve \(household.money($0))" } ?? "Approve",
                    canDecline: !operation.busy && !(commentRequired && comment.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty),
                    canApprove: !operation.busy && finalMinor != nil,
                    decline: { decide(nil) },
                    approve: { decide(finalMinor) }
                )
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(.bar)
                .overlay(alignment: .top) { Divider() }
            }
        }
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
                if let error = voice.error { Text(error).font(.caption).foregroundStyle(Tone.bad.color) }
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
                                    .filledButton()
                                    .padding()
                            }
                    }
                }
            } else if let evidenceError {
                Text(evidenceError).foregroundStyle(Tone.bad.color)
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
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            onDecided()
        }
    }
}
