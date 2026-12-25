import AVFoundation
import ImageIO
import PhotosUI
import SwiftUI
import UIKit

enum PhotoUploadState: Equatable {
    case pending
    case uploading
    case uploaded
    case failed(String)

    var isUploading: Bool {
        if case .uploading = self { return true }
        return false
    }

    var isUploaded: Bool {
        if case .uploaded = self { return true }
        return false
    }

    var failureMessage: String? {
        if case .failed(let msg) = self { return msg }
        return nil
    }
}

struct DraftPhotoItem: Identifiable {
    let id: String
    let side: PhotoSide
    let data: Data
    let image: UIImage
    let capturedAt: Date
    let sha256: String
    var uploadState: PhotoUploadState
}

struct SubmissionForm: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let household: Household
    let chore: Chore
    @State private var beforeItems: [DraftPhotoItem] = []
    @State private var afterItems: [DraftPhotoItem] = []
    /// The side a photo is being taken or chosen for.
    @State private var photoSide = PhotoSide.before
    @State private var showCamera = false
    @State private var showLibrary = false
    @State private var picks: [PhotosPickerItem] = []
    @State private var preparingSide: PhotoSide?
    @State private var photoError: String?
    @State private var submissionID = UUID().uuidString
    @State private var attemptedAmount: Int?
    @State private var operation = OperationStatus()
    @State private var screenID = UUID()

    /// Why the chore can't be sent yet. Only a problem needs a warning; a hint says what comes next.
    private enum Blocker {
        case hint(String)
        case problem(String)
    }

    private var sendingElsewhere: Bool {
        store.sendingChores[chore.id].map { $0 != screenID } ?? false
    }

    private var hasDraft: Bool {
        !beforeItems.isEmpty || !afterItems.isEmpty
    }

    private var allPhotos: [DraftPhotoItem] {
        beforeItems + afterItems
    }

    private var earliestBefore: Date? {
        beforeItems.map(\.capturedAt).min()
    }

    private var latestAfter: Date? {
        afterItems.map(\.capturedAt).max()
    }

    private var uploadingLabels: [String] {
        labels { $0.isUploading }
    }

    private var failedLabels: [String] {
        labels { $0.failureMessage != nil }
    }

    private func labels(where matches: (PhotoUploadState) -> Bool) -> [String] {
        [beforeItems, afterItems].flatMap { items in
            items.enumerated().filter { matches($0.element.uploadState) }.map { "\($0.element.side.title) #\($0.offset + 1)" }
        }
    }

    private var isUploadingAnyPhoto: Bool {
        !uploadingLabels.isEmpty
    }

    private var hasDuplicatePhotos: Bool {
        let hashes = allPhotos.map(\.sha256)
        return Set(hashes).count != hashes.count
    }

    private func blocker(for chore: Chore, attempted: Bool) -> Blocker? {
        if sendingElsewhere { return .hint("Still sending this chore…") }
        if preparingSide != nil { return .hint("Getting your photo ready…") }
        if isUploadingAnyPhoto { return .hint("Sending your photos…") }
        if !failedLabels.isEmpty {
            return .problem("A photo wasn’t sent. Tap Retry under it, or remove it.")
        }
        // Already sent once: iCloud may have saved it, so it decides instead of rules that may have changed since.
        if attempted { return nil }
        if let photoDay = latestAfter, store.isDailyLimitReached(for: chore, on: photoDay, household: household) {
            return .problem("Your photos are from a day that’s already taken (\(household.dayLabel(for: photoDay))). Choose photos from another day.")
        }
        if beforeItems.isEmpty { return .hint("Start with the before photo.") }
        if afterItems.isEmpty { return .hint("Add the after photo, then you can send it.") }
        let maxPhotos = household.rules.maxPhotosPerSide
        if max(beforeItems.count, afterItems.count) > maxPhotos {
            return .problem("Your family allows \(maxPhotos) before and \(maxPhotos) after photo\(maxPhotos == 1 ? "" : "s"). Remove the extra ones.")
        }
        if hasDuplicatePhotos { return .problem("The photos must all be different.") }
        do {
            _ = try DomainValidation.validateMultiPhotoTimestamps(
                before: beforeItems.map(\.capturedAt),
                after: afterItems.map(\.capturedAt),
                household: household
            )
        } catch {
            return .problem(error.localizedDescription)
        }
        if let photoDay = latestAfter, store.isWeekLocked(containing: photoDay, household: household) {
            return .problem("The week of \(household.dayLabel(for: photoDay)) is already paid or being paid. Choose photos from another day.")
        }
        return nil
    }

    var body: some View {
        let current = store.chores.first { $0.id == chore.id }
        let activeChore = current ?? chore
        let amount = attemptedAmount ?? current?.amountMinor
        let attempted = attemptedAmount != nil
        let locked = attempted || operation.busy || isUploadingAnyPhoto || sendingElsewhere
        let blocker = blocker(for: activeChore, attempted: attempted)
        let longGapWarning: String? = {
            guard let beforeAt = earliestBefore, let afterAt = latestAfter,
                  household.rules.isLongPhotoGap(before: beforeAt, after: afterAt) else { return nil }
            return "Your photos are \(household.durationLabel(from: beforeAt, to: afterAt)) apart. Check that you picked the right ones. You can still send them."
        }()
        let canSubmit = blocker == nil && amount != nil && !operation.busy && !isUploadingAnyPhoto

        Form {
            Section {
                if let amount {
                    SplitRow {
                        IconTile(chore: activeChore)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("You’ll earn").font(.body.weight(.semibold))
                            Text("once a parent approves").font(.caption).foregroundStyle(.secondary)
                        }
                    } trailing: {
                        RewardPill(text: household.money(amount))
                    }
                    .accessibilityElement(children: .combine)
                } else {
                    Text("This chore is no longer available.").foregroundStyle(.secondary)
                }
                if !hasDraft { fullToday(activeChore) }
            }

            if let details = activeChore.details, !details.isEmpty {
                Section("What “done” looks like") { Text(details) }
            }

            photoSection(locked: locked)

            Section {
                if case .problem(let message) = blocker {
                    Label(message, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(Tone.waiting.color)
                } else if let longGapWarning {
                    Label(longGapWarning, systemImage: "clock.badge.exclamationmark")
                        .font(.footnote)
                        .foregroundStyle(Tone.waiting.color)
                }
                Button {
                    submitChore(amount: amount)
                } label: {
                    HStack(spacing: 8) {
                        if operation.busy || isUploadingAnyPhoto { ProgressView() }
                        Text(attempted ? "Try sending again" : "Send to a parent").fontWeight(.semibold)
                    }
                    .frame(maxWidth: .infinity)
                }
                .filledButton()
                .controlSize(.large)
                .disabled(!canSubmit)
                .bareListRow()

                if let error = operation.error {
                    Text(error).font(.footnote).foregroundStyle(Tone.bad.color)
                }
            } footer: {
                if case .hint(let message) = blocker {
                    Text(message).frame(maxWidth: .infinity)
                } else if attempted && !operation.busy && !isUploadingAnyPhoto && failedLabels.isEmpty {
                    Text("Your chore won’t be counted twice.").frame(maxWidth: .infinity)
                }
            }
        }
        .themedListBackground(themeManager.theme)
        .navigationTitle(chore.title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(operation.busy || isUploadingAnyPhoto)
        .toolbar {
            if hasDraft && !locked {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Start over", role: .destructive) { discardDraft() }
                }
            }
        }
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { captured in
                showCamera = false
                if let captured { addPhoto(captured, to: photoSide) }
            }
            .ignoresSafeArea()
        }
        .photosPicker(
            isPresented: $showLibrary,
            selection: $picks,
            maxSelectionCount: max(1, household.rules.maxPhotosPerSide - items(on: photoSide).count),
            matching: .images
        )
        .onChange(of: picks) { _, picked in
            guard !picked.isEmpty else { return }
            picks = []
            addPhotos(picked, to: photoSide)
        }
        .onAppear {
            if !operation.busy && !isUploadingAnyPhoto && preparingSide == nil { syncDraft() }
        }
        .onChange(of: sendingElsewhere) { _, stillSending in
            if !stillSending { syncDraft() }
        }
    }

    /// Only shown when today is taken, because the day comes from the photos.
    @ViewBuilder
    private func fullToday(_ chore: Chore) -> some View {
        let now = Date()
        if store.isDailyLimitReached(for: chore, on: now, household: household) {
            let mine = store.submissions.contains {
                $0.choreId == chore.id && $0.status != .rejected && household.dayKey(for: $0.completedAt) == household.dayKey(for: now)
            }
            let openDays = store.openRecentDays(for: chore, endingAt: now, household: household)
            Label {
                Text((mine ? "You already did this today." : "Someone already did this today.")
                    + (openDays.isEmpty ? "" : " You can still send photos from another day: \(household.dayNames(openDays))."))
            } icon: {
                Image(systemName: "calendar.badge.clock")
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
    }

    // MARK: - Photos

    private func items(on side: PhotoSide) -> [DraftPhotoItem] {
        side == .before ? beforeItems : afterItems
    }

    private func photoSection(locked: Bool) -> some View {
        // Side by side, very large text would leave a few letters per line.
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 20))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        let nextSide: PhotoSide? = beforeItems.isEmpty ? .before : afterItems.isEmpty ? .after : nil
        return Section {
            layout {
                photoColumn(.before, step: 1, isNext: nextSide == .before, locked: locked)
                photoColumn(.after, step: 2, isNext: nextSide == .after, locked: locked)
            }
            .padding(.vertical, 8)
            .bareListRow()
            if let nextSide, !locked, preparingSide == nil, UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button("Choose from my photos instead") { choosePhotos(for: nextSide) }
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .buttonStyle(.borderless)
                    .bareListRow()
                    .accessibilityLabel("Choose \(nextSide.title.lowercased()) photo from my photos")
            }
            if let photoError {
                Text(photoError).font(.footnote).foregroundStyle(Tone.bad.color)
            }
        } header: {
            Text("Two photos")
        } footer: {
            if let photoDay = latestAfter, household.dayKey(for: photoDay) != household.dayKey(for: Date()) {
                Text("This counts for \(household.dayLabel(for: photoDay)), when you took the photos.")
            }
        }
    }

    private func photoColumn(_ side: PhotoSide, step: Int, isNext: Bool, locked: Bool) -> some View {
        let items = items(on: side)
        let name = side.title.lowercased()
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Text("\(step) · \(side.title)")
                if !items.isEmpty {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Tone.good.color)
                        .accessibilityLabel("Added")
                }
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 6)
            ForEach(items) { photoTile($0, locked: locked) }
            if preparingSide == side {
                photoFrame { ProgressView() }
            } else if items.isEmpty {
                Button { takePhoto(for: side) } label: {
                    photoFrame {
                        VStack(spacing: 8) {
                            Image(systemName: "camera.fill").font(.title)
                            Text("Take photo").font(.subheadline.weight(.semibold))
                        }
                        .foregroundStyle(isNext ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    }
                }
                .buttonStyle(.plain)
                .disabled(!isNext || locked || preparingSide != nil)
                .accessibilityLabel("Take \(name) photo")
                Text(side == .before ? "Before you start" : "When you’ve finished")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
            } else if items.count < household.rules.maxPhotosPerSide && !locked {
                Menu {
                    if UIImagePickerController.isSourceTypeAvailable(.camera) {
                        Button("Take photo", systemImage: "camera") { takePhoto(for: side) }
                    }
                    Button("Choose from my photos", systemImage: "photo.on.rectangle") { choosePhotos(for: side) }
                } label: {
                    // A label would get the wide icon column that list rows have.
                    Text("\(Image(systemName: "plus")) Add another")
                }
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 6)
                .disabled(preparingSide != nil)
                .accessibilityLabel("Add another \(name) photo")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func photoFrame(@ViewBuilder content: () -> some View) -> some View {
        Color.clear
            .aspectRatio(3 / 4, contentMode: .fit)
            .overlay { content() }
            .background(.tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(.tint.opacity(0.7), style: StrokeStyle(lineWidth: 2, dash: [6, 5]))
            }
            .contentShape(Rectangle())
    }

    private func photoTile(_ item: DraftPhotoItem, locked: Bool) -> some View {
        let isToday = household.dayKey(for: item.capturedAt) == household.dayKey(for: Date())
        return VStack(alignment: .leading, spacing: 4) {
            PhotoTile(image: item.image, label: "\(item.side.title) photo")
                .overlay {
                    if item.uploadState.isUploading {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(.ultraThinMaterial)
                            .overlay { ProgressView("Sending…").font(.caption2.weight(.semibold)) }
                    }
                }
            Group {
                HStack(spacing: 6) {
                    Text(isToday ? household.timeOfDay(item.capturedAt) : household.relativeCompletionTime(item.capturedAt))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                    if !locked && !item.uploadState.isUploading {
                        Button("Remove") { removePhoto(item) }
                            .buttonStyle(.borderless)
                            .fontWeight(.semibold)
                            .accessibilityLabel("Remove \(item.side.title.lowercased()) photo")
                    }
                }
                .font(.caption)
                if case .uploaded = item.uploadState {
                    Label("Sent", systemImage: "checkmark.circle.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Tone.good.color)
                } else if let message = item.uploadState.failureMessage {
                    Label(message, systemImage: "exclamationmark.circle.fill")
                        .font(.caption2)
                        .foregroundStyle(Tone.bad.color)
                        .lineLimit(2)
                    Button("Retry") { retrySinglePhoto(photoID: item.id, side: item.side) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(locked)
                }
            }
            .padding(.horizontal, 6)
        }
    }

    private func takePhoto(for side: PhotoSide) {
        guard UIImagePickerController.isSourceTypeAvailable(.camera) else { return choosePhotos(for: side) }
        photoSide = side
        photoError = nil
        Task {
            if await AVCaptureDevice.requestAccess(for: .video) {
                showCamera = true
            } else {
                photoError = "Allow camera access in Settings, or choose from your photos."
            }
        }
    }

    private func choosePhotos(for side: PhotoSide) {
        photoSide = side
        photoError = nil
        showLibrary = true
    }

    private func addPhoto(_ captured: UIImage, to side: PhotoSide) {
        let snappedAt = Date()
        preparingSide = side
        Task {
            defer { preparingSide = nil }
            do {
                let scaled = PhotoEncoding.scaled(captured)
                let encoded = try await Task.detached(priority: .userInitiated) {
                    try PhotoEncoding.jpeg(scaled)
                }.value
                try append(encoded, image: UIImage(data: encoded) ?? scaled, capturedAt: snappedAt, to: side)
            } catch {
                photoError = error.localizedDescription
            }
        }
    }

    private func addPhotos(_ picked: [PhotosPickerItem], to side: PhotoSide) {
        preparingSide = side
        photoError = nil
        let zone = household.zone ?? .current
        Task { @MainActor in
            defer { preparingSide = nil }
            for pick in picked {
                guard items(on: side).count < household.rules.maxPhotosPerSide else { break }
                do {
                    guard let raw = try await pick.loadTransferable(type: Data.self) else {
                        throw AppError.message("One of the photos could not be loaded.")
                    }
                    let (data, image, capturedAt) = try await Task.detached(priority: .userInitiated) {
                        guard let date = PhotoTimestampExtractor.extractCaptureDate(from: raw, fallbackTimeZone: zone) else {
                            throw AppError.validation("This photo doesn’t say when it was taken. Take a new one, or choose the original.")
                        }
                        let thumbnail = try PhotoEncoding.thumbnail(raw)
                        let encoded = try PhotoEncoding.jpeg(thumbnail)
                        return (encoded, UIImage(data: encoded) ?? thumbnail, date)
                    }.value
                    try append(data, image: image, capturedAt: capturedAt, to: side)
                } catch {
                    photoError = photoError ?? error.localizedDescription
                }
            }
        }
    }

    private func append(_ data: Data, image: UIImage, capturedAt: Date, to side: PhotoSide) throws {
        let maxPhotos = household.rules.maxPhotosPerSide
        guard items(on: side).count < maxPhotos else {
            throw AppError.validation("You can add at most \(maxPhotos) \(side.title.lowercased()) photo\(maxPhotos == 1 ? "" : "s").")
        }
        let hash = DomainValidation.sha256Hex(data)
        guard !allPhotos.contains(where: { $0.sha256 == hash }) else {
            throw AppError.validation("You already added this photo. Each one must be different.")
        }
        let item = DraftPhotoItem(
            id: UUID().uuidString,
            side: side,
            data: data,
            image: image,
            capturedAt: capturedAt,
            sha256: hash,
            uploadState: .pending
        )
        if side == .before { beforeItems.append(item) } else { afterItems.append(item) }
        persistDraft()
    }

    private func removePhoto(_ item: DraftPhotoItem) {
        if item.uploadState.isUploaded { cleanupStagedPhotos([item.id], submissionId: submissionID) }
        beforeItems.removeAll { $0.id == item.id }
        afterItems.removeAll { $0.id == item.id }
        photoError = nil
        persistDraft()
    }

    // MARK: - Sending

    private func submitChore(amount: Int?) {
        operation.run {
            guard store.beginSending(choreID: chore.id, from: screenID) else { return }
            defer { store.endSending(choreID: chore.id) }
            guard !beforeItems.isEmpty, !afterItems.isEmpty, let amount else {
                throw AppError.validation("Add a before photo and an after photo first.")
            }
            if attemptedAmount == nil {
                try DomainValidation.validateProofSets(
                    before: beforeItems.map(\.data),
                    after: afterItems.map(\.data),
                    maxPerSide: household.rules.maxPhotosPerSide
                )
                _ = try DomainValidation.validateMultiPhotoTimestamps(
                    before: beforeItems.map(\.capturedAt),
                    after: afterItems.map(\.capturedAt),
                    household: household
                )
            }
            // From here iCloud may save the chore even if this phone never hears back, or this screen is closed while
            // sending. The draft stays locked so a retry sends exactly the same photos.
            attemptedAmount = amount
            persistDraft()

            // Upload every not-yet-uploaded photo independently so one failure never blocks the others.
            let pendingToUpload = allPhotos.filter { !$0.uploadState.isUploaded }
            if !pendingToUpload.isEmpty {
                for item in pendingToUpload {
                    setUploadState(.uploading, for: item.id, side: item.side)
                }
                let subID = submissionID
                let storeRef = store
                await withTaskGroup(of: (String, PhotoSide, Result<Void, Error>).self) { group in
                    for item in pendingToUpload {
                        group.addTask {
                            do {
                                try await storeRef.uploadProofPhoto(
                                    submissionId: subID,
                                    photoId: item.id,
                                    side: item.side,
                                    capturedAt: item.capturedAt,
                                    data: item.data
                                )
                                return (item.id, item.side, .success(()))
                            } catch {
                                return (item.id, item.side, .failure(error))
                            }
                        }
                    }
                    for await (photoID, side, result) in group {
                        switch result {
                        case .success:
                            setUploadState(.uploaded, for: photoID, side: side)
                        case .failure(let error):
                            setUploadState(.failed(error.localizedDescription), for: photoID, side: side)
                        }
                        persistDraft()
                    }
                }
            }

            // Refuse finalizing the submission if any photo failed to upload.
            guard failedLabels.isEmpty && uploadingLabels.isEmpty else {
                // Nothing was submitted, so the photos can be changed again.
                attemptedAmount = nil
                persistDraft()
                throw AppError.message("Not everything was sent: \(failedLabels.joined(separator: ", ")). Tap Retry under the photo.")
            }

            let stagedBefore = beforeItems.map {
                StagedProofPhoto(id: $0.id, side: .before, capturedAt: $0.capturedAt, data: $0.data)
            }
            let stagedAfter = afterItems.map {
                StagedProofPhoto(id: $0.id, side: .after, capturedAt: $0.capturedAt, data: $0.data)
            }
            do {
                try await store.submitMulti(
                    submissionId: submissionID,
                    choreId: chore.id,
                    expectedMinor: amount,
                    before: stagedBefore,
                    after: stagedAfter
                )
            } catch AppError.alreadySubmitted {
                // Keep the same ID: a new one would send this chore a second time.
                attemptedAmount = nil
                persistDraft()
                await store.refresh()
                throw AppError.alreadySubmitted
            } catch let error as AppError where error.isValidation {
                let previousSubID = submissionID
                let previousUploadedIDs = allPhotos.filter { $0.uploadState.isUploaded }.map(\.id)
                attemptedAmount = nil
                submissionID = UUID().uuidString
                beforeItems = beforeItems.map { item in
                    DraftPhotoItem(
                        id: UUID().uuidString,
                        side: .before,
                        data: item.data,
                        image: item.image,
                        capturedAt: item.capturedAt,
                        sha256: item.sha256,
                        uploadState: .pending
                    )
                }
                afterItems = afterItems.map { item in
                    DraftPhotoItem(
                        id: UUID().uuidString,
                        side: .after,
                        data: item.data,
                        image: item.image,
                        capturedAt: item.capturedAt,
                        sha256: item.sha256,
                        uploadState: .pending
                    )
                }
                persistDraft()
                cleanupStagedPhotos(previousUploadedIDs, submissionId: previousSubID)
                throw error
            }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            dismiss()
        }
    }

    private func retrySinglePhoto(photoID: String, side: PhotoSide) {
        guard let item = (side == .before ? beforeItems : afterItems).first(where: { $0.id == photoID }) else { return }
        guard !item.uploadState.isUploading, store.beginSending(choreID: chore.id, from: screenID) else { return }
        setUploadState(.uploading, for: photoID, side: side)
        operation.error = nil
        let subID = submissionID
        Task {
            defer { store.endSending(choreID: chore.id) }
            do {
                try await store.uploadProofPhoto(
                    submissionId: subID,
                    photoId: item.id,
                    side: side,
                    capturedAt: item.capturedAt,
                    data: item.data
                )
                setUploadState(.uploaded, for: photoID, side: side)
            } catch {
                setUploadState(.failed(error.localizedDescription), for: photoID, side: side)
            }
            persistDraft()
        }
    }

    private func setUploadState(_ state: PhotoUploadState, for photoID: String, side: PhotoSide) {
        switch side {
        case .before:
            if let idx = beforeItems.firstIndex(where: { $0.id == photoID }) {
                beforeItems[idx].uploadState = state
            }
        case .after:
            if let idx = afterItems.firstIndex(where: { $0.id == photoID }) {
                afterItems[idx].uploadState = state
            }
        }
    }

    /// The same chore can be open on two screens. Shows what the other one saved, or closes if it sent the chore.
    private func syncDraft() {
        let wasSent = store.submissions.contains { $0.id == submissionID }
        if wasSent {
            beforeItems = []
            afterItems = []
            attemptedAmount = nil
            submissionID = UUID().uuidString
        }
        restoreDraft()
        if wasSent && !hasDraft { dismiss() }
    }

    private func restoreDraft() {
        guard let uid = store.uid,
              let saved = SubmissionDraftStore.shared.loadMulti(uid: uid, choreId: chore.id) else { return }
        submissionID = saved.draft.submissionId
        attemptedAmount = saved.draft.attemptedAmount
        beforeItems = saved.before.compactMap { meta, data in
            guard let img = UIImage(data: data) else { return nil }
            return DraftPhotoItem(
                id: meta.id,
                side: .before,
                data: data,
                image: img,
                capturedAt: meta.capturedAt,
                sha256: DomainValidation.sha256Hex(data),
                uploadState: meta.uploaded ? .uploaded : .pending
            )
        }
        afterItems = saved.after.compactMap { meta, data in
            guard let img = UIImage(data: data) else { return nil }
            return DraftPhotoItem(
                id: meta.id,
                side: .after,
                data: data,
                image: img,
                capturedAt: meta.capturedAt,
                sha256: DomainValidation.sha256Hex(data),
                uploadState: meta.uploaded ? .uploaded : .pending
            )
        }
    }

    private func persistDraft() {
        guard let uid = store.uid, !sendingElsewhere else { return }
        if !hasDraft {
            SubmissionDraftStore.shared.remove(uid: uid, choreId: chore.id)
            store.refreshDrafts()
            return
        }
        let beforeSaved = beforeItems.map {
            (SavedDraftPhoto(id: $0.id, capturedAt: $0.capturedAt, uploaded: $0.uploadState.isUploaded), $0.data)
        }
        let afterSaved = afterItems.map {
            (SavedDraftPhoto(id: $0.id, capturedAt: $0.capturedAt, uploaded: $0.uploadState.isUploaded), $0.data)
        }
        let draft = SavedSubmissionDraft(
            choreId: chore.id,
            submissionId: submissionID,
            completedAt: latestAfter ?? earliestBefore ?? Date(),
            attemptedAmount: attemptedAmount,
            hasBefore: !beforeItems.isEmpty,
            hasAfter: !afterItems.isEmpty,
            beforeCapturedAt: earliestBefore,
            afterCapturedAt: latestAfter,
            beforePhotos: beforeSaved.map(\.0),
            afterPhotos: afterSaved.map(\.0)
        )
        SubmissionDraftStore.shared.saveMulti(uid: uid, draft: draft, before: beforeSaved, after: afterSaved)
        store.refreshDrafts()
    }

    private func cleanupStagedPhotos(_ photoIDs: [String], submissionId: String) {
        guard !photoIDs.isEmpty else { return }
        let storeRef = store
        Task {
            await storeRef.deleteStagedProofPhotos(photoIds: photoIDs, submissionId: submissionId)
        }
    }

    private func discardDraft() {
        let oldSubID = submissionID
        let oldUploadedIDs = allPhotos.filter { $0.uploadState.isUploaded }.map(\.id)
        beforeItems = []
        afterItems = []
        attemptedAmount = nil
        submissionID = UUID().uuidString
        operation.error = nil
        if let uid = store.uid {
            SubmissionDraftStore.shared.remove(uid: uid, choreId: chore.id)
            store.refreshDrafts()
        }
        cleanupStagedPhotos(oldUploadedIDs, submissionId: oldSubID)
    }
}

// MARK: - Activity

/// One line of a family's or a child's history.
enum ActivityItem: Identifiable {
    case submission(Submission)
    case adHoc(AdHocReward)
    case reversal(AdHocReward)
    case deduction(RewardDeduction)
    case report(Incident)

    var id: String {
        switch self {
        case .submission(let submission): "sub-\(submission.id)"
        case .adHoc(let reward): "adhoc-\(reward.id)"
        case .reversal(let reward): "adhoc-rev-\(reward.id)"
        case .deduction(let deduction): "ded-\(deduction.id)"
        case .report(let incident): "report-\(incident.id)"
        }
    }

    var date: Date {
        switch self {
        case .submission(let submission): submission.completedAt
        case .adHoc(let reward): reward.occurredAt
        case .reversal(let reward): reward.reversedAt ?? reward.occurredAt
        case .deduction(let deduction): deduction.occurredAt
        case .report(let incident): incident.occurredAt
        }
    }

    /// The reward week it counts in, which isn't always the one it was recorded in.
    func week(in household: Household) -> String {
        switch self {
        case .submission(let submission): submission.week
        case .adHoc(let reward), .reversal(let reward): reward.week
        case .deduction(let deduction): deduction.week
        case .report(let incident): household.week(containing: incident.occurredAt)
        }
    }

    /// A bonus or deduction, and its reversal as a line of its own.
    static func lines(for reward: AdHocReward) -> [ActivityItem] {
        reward.isReversed ? [.adHoc(reward), .reversal(reward)] : [.adHoc(reward)]
    }
}

extension ChoresStore {
    /// Everything that happened to a member's money in one week, newest first.
    func activity(of uid: String, week: String) -> [ActivityItem] {
        (submissions.filter { $0.uid == uid && $0.week == week }.map(ActivityItem.submission)
            + adHocRewards.filter { $0.uid == uid && $0.week == week }.flatMap(ActivityItem.lines)
            + deductions.filter { $0.uid == uid && $0.week == week }.map(ActivityItem.deduction))
            .sorted { $0.date > $1.date }
    }
}

struct LedgerRow<Leading: View, Chips: View>: View {
    let title: String
    let caption: String
    let amount: String
    var amountColor: Color = .primary
    var note: String?
    var isStruck = false
    @ViewBuilder let leading: Leading
    @ViewBuilder let chips: Chips

    var body: some View {
        SplitRow {
            leading
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.body.weight(.semibold))
                    .strikethrough(isStruck)
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                WrappingChipLayout(horizontalSpacing: 6, verticalSpacing: 4) { chips }
                if let note {
                    // A label would get the wide icon column that list rows have.
                    Text("\(Image(systemName: "text.bubble")) \(note)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        } trailing: {
            Text(amount)
                .font(.body.weight(.semibold))
                .monospacedDigit()
                .strikethrough(isStruck)
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(isStruck ? AnyShapeStyle(.secondary) : AnyShapeStyle(amountColor))
        }
    }
}

struct SubmissionRow: View {
    @EnvironmentObject private var store: ChoresStore
    let household: Household
    let submission: Submission
    /// Off on pages about one person.
    var showsName = false

    var body: some View {
        let isParent = store.isParent
        let isEarned = !isParent && submission.status == .approved
        LedgerRow(
            title: submission.title,
            caption: ((showsName ? [store.name(for: submission.uid)] : []) + [when]).joined(separator: " · "),
            amount: isEarned ? household.signedMoney(submission.amountMinor) : household.money(submission.amountMinor),
            amountColor: isEarned ? Tone.good.color : .primary,
            note: submission.displayComment
        ) {
            if showsName {
                Avatar(uid: submission.uid)
            } else {
                IconTile(choreID: submission.choreId, title: submission.title)
            }
        } chips: {
            StatusChip(submission.status.title(forParent: isParent), submission.status.tone)
            if isParent, let flag = store.shortTaskFlagText(for: submission) {
                StatusChip(flag, .waiting, symbol: "timer")
            }
            if submission.status == .approved && submission.wasRewardOverridden {
                StatusChip("Usually \(household.money(submission.usualAmountMinor))", .neutral)
            }
        }
    }

    private var when: String {
        if let sentAt = submission.submittedAt, household.dayKey(for: sentAt) != household.dayKey(for: submission.completedAt) {
            return "For \(household.dayLabel(for: submission.completedAt)), sent \(household.dayLabel(for: sentAt))"
        }
        return household.relativeCompletionTime(submission.completedAt)
    }
}

extension SubmissionStatus {
    var tone: Tone {
        switch self {
        case .pending: .waiting
        case .approved: .good
        case .rejected: .bad
        }
    }
}

struct ActivityRow: View {
    @EnvironmentObject private var store: ChoresStore
    let household: Household
    let item: ActivityItem
    var showsName = false
    /// Set by a swipe. The page shows the confirmation, because the row can disappear.
    @Binding var undoing: ActivityItem?

    var body: some View {
        switch item {
        case .submission(let submission):
            NavigationLink {
                SubmissionDetails(household: household, submissionID: submission.id)
            } label: {
                SubmissionRow(household: household, submission: submission, showsName: showsName)
            }
        case .adHoc(let reward):
            link(to: reward.incidentId) {
                let isBonus = reward.amountMinor >= 0
                line(
                    uid: reward.uid,
                    symbol: isBonus ? "gift.fill" : "minus.circle.fill",
                    title: reward.reason,
                    from: reward.createdByUid,
                    date: reward.occurredAt,
                    amount: household.signedMoney(reward.amountMinor),
                    tone: isBonus ? .good : .bad,
                    isStruck: reward.isReversed,
                    chip: reward.isReversed
                        ? StatusChip("Reversed", .neutral)
                        : StatusChip(reward.isTransfer ? "Transfer" : isBonus ? "Bonus" : "Deduction", isBonus ? .good : .bad, symbol: isBonus ? "plus" : "minus")
                )
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if canUndo(uid: reward.uid, week: reward.week) && !reward.isReversed {
                    Button("Reverse", role: .destructive) { undoing = item }
                }
            }
        case .reversal(let reward):
            line(
                uid: reward.uid,
                symbol: "arrow.uturn.backward",
                title: "Reversed: \(reward.reason)",
                from: reward.reversedByUid ?? "",
                date: reward.reversedAt ?? reward.occurredAt,
                amount: household.signedMoney(-reward.amountMinor),
                tone: .neutral,
                note: reward.reversalReason,
                chip: StatusChip("Reversal", .neutral)
            )
        case .deduction(let deduction):
            line(
                uid: deduction.uid,
                symbol: deduction.isPayment ? "banknote.fill" : "minus.circle.fill",
                title: deduction.reason,
                from: "",
                date: deduction.occurredAt,
                amount: deduction.isPayment ? household.money(deduction.amountMinor) : household.signedMoney(-deduction.amountMinor),
                tone: deduction.isPayment ? .paid : .bad,
                chip: deduction.isPayment ? StatusChip("Paid", .paid) : StatusChip("Deduction", .bad, symbol: "minus")
            )
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                if canUndo(uid: deduction.uid, week: deduction.week) {
                    Button(deduction.isPayment ? "Undo" : "Remove", role: .destructive) { undoing = item }
                }
            }
        case .report(let incident):
            NavigationLink {
                IncidentDetails(household: household, incidentID: incident.id)
            } label: {
                IncidentRow(household: household, incident: incident)
            }
        }
    }

    private func canUndo(uid: String, week: String) -> Bool {
        store.isParent && store.weeks.first { $0.uid == uid && $0.week == week }?.payoutId == nil
    }

    @ViewBuilder
    private func link(to incidentID: String?, @ViewBuilder label: () -> some View) -> some View {
        if let incidentID {
            NavigationLink { IncidentDetails(household: household, incidentID: incidentID) } label: { label() }
        } else {
            label()
        }
    }

    private func line(
        uid: String,
        symbol: String,
        title: String,
        from giver: String,
        date: Date,
        amount: String,
        tone: Tone,
        isStruck: Bool = false,
        note: String? = nil,
        chip: StatusChip
    ) -> some View {
        let parts = [showsName ? store.name(for: uid) : nil, giver.isEmpty ? nil : "By \(store.name(for: giver))", household.relativeCompletionTime(date)]
        return LedgerRow(
            title: title,
            caption: parts.compactMap { $0 }.joined(separator: " · "),
            amount: amount,
            amountColor: tone.color,
            note: note?.isEmpty == false ? note : nil,
            isStruck: isStruck
        ) {
            if showsName { Avatar(uid: uid) } else { IconTile(symbol: symbol) }
        } chips: {
            chip
        }
    }
}

/// Asks before undoing the bonus, deduction or payment that was swiped in an `ActivityRow`.
private struct UndoDialogs: ViewModifier {
    @EnvironmentObject private var store: ChoresStore
    let household: Household
    @Binding var undoing: ActivityItem?
    @State private var reason = ""
    @State private var operation = OperationStatus()

    private var deduction: RewardDeduction? {
        if case .deduction(let deduction) = undoing { deduction } else { nil }
    }

    private var reward: AdHocReward? {
        if case .adHoc(let reward) = undoing { reward } else { nil }
    }

    func body(content: Content) -> some View {
        content
            .confirmationDialog(
                deduction?.removalTitle ?? "",
                isPresented: Binding(get: { deduction != nil }, set: { if !$0 { undoing = nil } }),
                titleVisibility: .visible,
                presenting: deduction
            ) { deduction in
                Button(deduction.removalButton, role: .destructive) {
                    operation.run { try await store.removeDeduction(deductionId: deduction.id) }
                }
            } message: { deduction in
                Text(deduction.removalMessage(memberName: store.name(for: deduction.uid), household: household))
            }
            .alert(
                "Reverse this?",
                isPresented: Binding(get: { reward != nil }, set: { if !$0 { undoing = nil } }),
                presenting: reward
            ) { reward in
                TextField("Reason (optional)", text: $reason)
                Button("Reverse", role: .destructive) {
                    let note = reason
                    reason = ""
                    operation.run { try await store.reverseAdHocReward(rewardId: reward.id, reason: note) }
                }
                Button("Cancel", role: .cancel) { reason = "" }
            } message: { reward in
                Text(reward.reversalMessage(memberName: store.name(for: reward.uid), household: household))
            }
            .alert(
                "That didn’t work",
                isPresented: Binding(get: { operation.error != nil }, set: { if !$0 { operation.error = nil } })
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(operation.error ?? "")
            }
    }
}

extension View {
    func undoDialogs(_ undoing: Binding<ActivityItem?>, household: Household) -> some View {
        modifier(UndoDialogs(household: household, undoing: undoing))
    }
}

struct FamilyActivityView: View {
    private enum Filter: String, CaseIterable, Identifiable {
        case all = "Everything"
        case approved = "Approved"
        case pending = "To review"
        case rejected = "Sent back"
        case bonuses = "Bonuses"
        case deductions = "Deductions"
        case reports = "Reports"
        var id: String { rawValue }
    }

    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    let household: Household
    @State private var selectedUID = ""
    @State private var filter = Filter.all
    @State private var undoing: ActivityItem?

    var body: some View {
        let submissions = store.submissions.filter { submission in
            guard matches(submission.uid) else { return false }
            return switch filter {
            case .all: true
            case .approved: submission.status == .approved
            case .pending: submission.status == .pending
            case .rejected: submission.status == .rejected
            case .bonuses, .deductions, .reports: false
            }
        }
        let adHoc = store.adHocRewards.filter { reward in
            matches(reward.uid) && (filter == .all || filter == .bonuses && reward.amountMinor > 0 || filter == .deductions && reward.amountMinor < 0)
        }
        let deductions = store.deductions.filter { matches($0.uid) && (filter == .all || filter == .deductions && !$0.isPayment) }
        let reports = filter == .reports
            ? store.misbehaviors.filter { matches($0.accusedUid) || $0.affectedUid.map(matches) == true }
            : []
        let items = (submissions.map(ActivityItem.submission)
            + adHoc.flatMap(ActivityItem.lines)
            + deductions.map(ActivityItem.deduction)
            + reports.map(ActivityItem.report))
            .sorted { $0.date > $1.date }
        let byWeek = Dictionary(grouping: items) { $0.week(in: household) }

        List {
            Section {
                Picker("Who", selection: $selectedUID) {
                    Text("Everyone").tag("")
                    ForEach(store.rewardMembers) { Text($0.displayName).tag($0.id) }
                }
                Picker("Show", selection: $filter) {
                    ForEach(Filter.allCases) { Text($0.rawValue).tag($0) }
                }
            }

            if !items.isEmpty && filter != .reports {
                totals(submissions: submissions, adHoc: adHoc, deductions: deductions)
            }

            ForEach(byWeek.keys.sorted(by: >), id: \.self) { week in
                Section(household.weekRangeLabel(for: week)) {
                    ForEach(byWeek[week] ?? []) {
                        ActivityRow(household: household, item: $0, showsName: true, undoing: $undoing)
                    }
                }
            }
        }
        .themedListBackground(themeManager.theme)
        .refreshable { await store.refresh() }
        .overlay {
            if items.isEmpty {
                ContentUnavailableView("Nothing here yet", systemImage: "list.bullet.rectangle.portrait")
            }
        }
        .navigationTitle("Family activity")
        .navigationBarTitleDisplayMode(.inline)
        .undoDialogs($undoing, household: household)
    }

    private func matches(_ uid: String) -> Bool { selectedUID.isEmpty || uid == selectedUID }

    @ViewBuilder
    private func totals(submissions: [Submission], adHoc: [AdHocReward], deductions: [RewardDeduction]) -> some View {
        let approved = submissions.filter { $0.status == .approved }
        let bonusMinor = adHoc.filter { !$0.isReversed }.reduce(0) { $0 + max(0, $1.amountMinor) }
        let deductedMinor = deductions.filter { !$0.isPayment }.reduce(0) { $0 + $1.amountMinor }
            + adHoc.filter { !$0.isReversed }.reduce(0) { $0 + max(0, -$1.amountMinor) }
        let paidEarlyMinor = deductions.filter(\.isPayment).reduce(0) { $0 + $1.amountMinor }
        Section("Total") {
            if !approved.isEmpty {
                LabeledContent("\(approved.count) approved", value: household.money(approved.reduce(0) { $0 + $1.amountMinor }))
            }
            if bonusMinor > 0 {
                LabeledContent("Bonuses") { Text(household.signedMoney(bonusMinor)).foregroundStyle(Tone.good.color) }
            }
            if deductedMinor > 0 {
                LabeledContent("Deductions") { Text(household.signedMoney(-deductedMinor)).foregroundStyle(Tone.bad.color) }
            }
            if filter == .all && (!adHoc.isEmpty || !deductions.isEmpty) {
                let weeks = RewardLedger.weeks(
                    submissions: submissions,
                    payouts: [],
                    deductions: deductions,
                    adHocRewards: adHoc,
                    household: household
                )
                LabeledContent("Earned in total") {
                    Text(household.money(weeks.reduce(0) { $0 + $1.earnedMinor - $1.carriedMinor })).foregroundStyle(Color.primary)
                }
                .bold()
            }
            if paidEarlyMinor > 0 {
                LabeledContent("Paid before the week ended") { Text(household.money(paidEarlyMinor)).foregroundStyle(Tone.paid.color) }
            }
        }
    }
}

// MARK: - Reviewing

private struct SendBackAlert: ViewModifier {
    @Binding var isPresented: Bool
    /// What the page already has as a comment. Canceling doesn't change it.
    let comment: String
    let name: String
    let commentRequired: Bool
    let send: (String) -> Void
    @State private var text = ""

    func body(content: Content) -> some View {
        content
            .onChange(of: isPresented) { _, shown in if shown { text = comment } }
            .alert("Send it back?", isPresented: $isPresented) {
                TextField(commentRequired ? "What to fix" : "What to fix (optional)", text: $text)
                Button("Send back", role: .destructive) { send(text) }
                    .disabled(commentRequired && text.isBlank)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("\(name) can fix it and send it again.")
            }
    }
}

/// The two buttons that decide a chore or a report.
struct DecisionButtons: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let declineTitle: String
    let approveTitle: String
    var canDecline = true
    let canApprove: Bool
    let decline: () -> Void
    let approve: () -> Void

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            Button(action: decline) {
                Text(declineTitle).frame(maxWidth: .infinity).padding(.vertical, 4)
            }
            .buttonStyle(.bordered)
            .tint(Tone.bad.color)
            .disabled(!canDecline)
            Button(action: approve) {
                Text(approveTitle).lineLimit(1).minimumScaleFactor(0.7).frame(maxWidth: .infinity).padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .tint(Tone.approveFill)
            .disabled(!canApprove)
        }
        .fontWeight(.semibold)
    }
}

/// A waiting chore on Home, with enough to approve it on the spot.
struct ReviewCard: View {
    @EnvironmentObject private var store: ChoresStore
    let household: Household
    let submission: Submission
    let onOpen: () -> Void
    @State private var photos: (UIImage, UIImage)?
    @State private var photoError: String?
    @State private var sendingBack = false
    @State private var comment = ""
    @State private var operation = OperationStatus()

    var body: some View {
        let flag = store.shortTaskFlagText(for: submission)
            ?? (store.isPossibleDuplicate(submission, household: household) ? "Sent more than once" : nil)
        let photoCount = submission.beforePhotoIds.count + submission.afterPhotoIds.count
        VStack(alignment: .leading, spacing: 12) {
            Button(action: onOpen) {
                VStack(alignment: .leading, spacing: 12) {
                    SplitRow {
                        Avatar(uid: submission.uid)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(submission.title).font(.body.weight(.semibold))
                            Text(household.reviewCaption(for: submission, name: store.name(for: submission.uid)))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } trailing: {
                        Text(household.money(submission.amountMinor))
                            .font(.body.weight(.semibold))
                            .monospacedDigit()
                    }
                    HStack(spacing: 10) {
                        photo(photos?.0, label: "Before")
                        photo(photos?.1, label: "After")
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens the whole chore")

            // Anything unusual deserves a full look before it's approved, and so do photos that don't fit here.
            if flag != nil || photoCount > 2 {
                HStack {
                    if let flag {
                        StatusChip(flag, .waiting, symbol: "exclamationmark.triangle")
                    } else {
                        StatusChip("\(photoCount) photos", .neutral, symbol: "photo.on.rectangle")
                    }
                    Spacer()
                    Button("Take a look", action: onOpen).buttonStyle(.bordered)
                }
            } else {
                DecisionButtons(
                    declineTitle: "Send back",
                    approveTitle: "Approve",
                    canDecline: !operation.busy,
                    canApprove: !operation.busy && photos != nil,
                    decline: { sendingBack = true },
                    approve: { review(.approved) }
                )
            }
            if let error = operation.error ?? photoError {
                Text(error).font(.caption).foregroundStyle(Tone.bad.color)
            }
        }
        .padding(.vertical, 4)
        .task {
            do {
                photos = try await store.proofImages(for: submission)
            } catch {
                if !Task.isCancelled { photoError = error.localizedDescription }
            }
        }
        .modifier(SendBackAlert(
            isPresented: $sendingBack,
            comment: comment,
            name: store.name(for: submission.uid),
            commentRequired: household.rules.requireRejectionComment,
            send: {
                // Kept, so it isn't lost if saving fails.
                comment = $0
                review(.rejected)
            }
        ))
    }

    private func photo(_ image: UIImage?, label: String) -> some View {
        Color.secondary.opacity(0.12)
            .frame(height: 110)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else if photoError == nil {
                    ProgressView()
                }
            }
            .clipShape(.rect(cornerRadius: 12))
            .accessibilityLabel("\(label) photo")
    }

    private func review(_ status: SubmissionStatus) {
        operation.run {
            try await store.review(
                submissionId: submission.id,
                status: status,
                revision: submission.revision,
                rejectionReason: status == .rejected ? comment : nil,
                grantedAmountMinor: status == .approved ? submission.usualAmountMinor : nil
            )
            UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
    }
}

/// Something a parent has to decide, whether it's a chore or a report.
struct ReviewPage: View {
    @EnvironmentObject private var store: ChoresStore
    let household: Household
    let id: String
    let title: String?
    /// Without it, the page around this one already shows what's next.
    var onDecided: () -> Void = {}

    var body: some View {
        if store.incidents.contains(where: { $0.id == id }) {
            IncidentDetails(household: household, incidentID: id, title: title, onDecided: onDecided)
        } else {
            SubmissionDetails(household: household, submissionID: id, title: title, onDecided: onDecided)
        }
    }
}

/// Goes through everything that's waiting for a parent, one after the other.
struct ReviewFlow: View {
    @EnvironmentObject private var store: ChoresStore
    @Environment(\.dismiss) private var dismiss
    let household: Household
    @State var id: String
    @State private var decided = 0

    var body: some View {
        let total = decided + store.waiting.count
        let isWaiting = store.waiting.contains { $0.id == id }
        ReviewPage(household: household, id: id, title: isWaiting && total > 1 ? "\(decided + 1) of \(total)" : nil) {
            guard let next = store.waiting.first(where: { $0.id != id }) else { return dismiss() }
            decided += 1
            id = next.id
        }
        .id(id)
    }
}

struct SubmissionDetails: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    @Environment(\.dismiss) private var dismiss
    let household: Household
    let submissionID: String
    /// Shown instead of the chore's name.
    var title: String?
    /// Called instead of closing the page once a parent has decided.
    var onDecided: (() -> Void)?
    @State private var operation = OperationStatus()
    @State private var photoSets: (before: [UIImage], after: [UIImage])?
    @State private var photoError: String?
    @State private var photoRequest = UUID()
    @State private var fullscreenPage: Int?
    @State private var correction: Date?
    @State private var confirmingRevision: Int?
    @State private var confirmingWithdrawRevision: Int?
    @State private var sendingBack = false
    @State private var reviewComment = ""
    @State private var reversalComment = ""
    @State private var changingReward = false
    @State private var rewardOverrideText = ""
    @State private var pendingLargeOverrideMinor: Int?
    @State private var showingAdjustRewardSheet = false
    @State private var missingLoadState: MissingLoadState = .loading
    @State private var missingRetryToken = UUID()
    @FocusState private var typing: Bool

    private enum MissingLoadState: Equatable {
        case loading
        case failed(String)
        case notFound
    }

    var body: some View {
        if let entry = store.submissions.first(where: { $0.id == submissionID }) {
            if !store.isParent && entry.uid != store.uid {
                ContentUnavailableView(
                    "You can’t see this chore",
                    systemImage: "lock",
                    description: Text("It belongs to someone else in your family.")
                )
                .themedListBackground(themeManager.theme)
                .navigationTitle("Chore")
                .navigationBarTitleDisplayMode(.inline)
            } else {
                details(entry)
            }
        } else {
            Group {
                switch missingLoadState {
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
                            missingLoadState = .loading
                            missingRetryToken = UUID()
                        }
                        .filledButton()
                    }
                case .notFound:
                    ContentUnavailableView("This chore was removed", systemImage: "doc")
                }
            }
            .themedListBackground(themeManager.theme)
            .navigationTitle(title ?? "Chore")
            .navigationBarTitleDisplayMode(.inline)
            .task(id: "\(submissionID)-\(missingRetryToken.uuidString)") {
                missingLoadState = .loading
                await store.refresh()
                guard !Task.isCancelled else { return }
                if let syncError = store.syncError {
                    missingLoadState = .failed(syncError)
                } else {
                    missingLoadState = .notFound
                }
            }
        }
    }

    private func details(_ entry: Submission) -> some View {
        let isParent = store.isParent
        let locked = store.weeks.first { $0.uid == entry.uid && $0.week == entry.week }?.payoutId != nil
        let canDecide = isParent && !locked && entry.status == .pending
        let commentRequired = household.rules.requireRejectionComment
        // An empty or unreadable amount leaves nothing to approve.
        let grantedMinor = changingReward ? try? household.nonNegativeMinorUnits(rewardOverrideText) : entry.usualAmountMinor

        return Form {
            if isParent { flags(entry) } else { statusForChild(entry) }
            photoSection(entry)
            if isParent {
                Section {
                    summaryForParent(entry)
                    if canDecide {
                        rewardRow(entry, grantedMinor: grantedMinor)
                        TextField(
                            "Note for \(store.name(for: entry.uid)) (\(commentRequired ? "needed to send back" : "optional"))",
                            text: $reviewComment,
                            axis: .vertical
                        )
                        .lineLimit(1...5)
                        .focused($typing)
                    } else {
                        grantedRows(entry)
                    }
                    moreDetails(entry, locked: locked)
                }
            }
            comments(entry)
            if !isParent {
                actionsForChild(entry, locked: locked)
                Section { moreDetails(entry, locked: locked) }
            }
            OperationFeedback(status: operation)
        }
        .themedListBackground(themeManager.theme)
        .keyboardDoneToolbar()
        .hidesTabs(canDecide)
        .navigationTitle(title ?? entry.title)
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            // The keyboard's own Done button would cover them.
            if canDecide && !typing {
                VStack(spacing: 6) {
                    DecisionButtons(
                        declineTitle: "Send back",
                        approveTitle: grantedMinor.map { "Approve \(household.money($0))" } ?? "Approve",
                        canDecline: !operation.busy,
                        canApprove: !operation.busy && photoSets != nil && grantedMinor != nil,
                        decline: { sendingBack = true },
                        approve: { if let grantedMinor { approve(entry, grantedMinor: grantedMinor) } }
                    )
                    if onDecided != nil && store.waiting.count > 1 {
                        Text("Then opens the next one").font(.caption).foregroundStyle(.secondary)
                    }
                }
                // Otherwise the stack squeezes the button's text, which is allowed to shrink.
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(.bar)
                .overlay(alignment: .top) { Divider() }
            }
        }
        .toolbar {
            if isParent && !locked && entry.status == .approved {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("More", systemImage: "ellipsis.circle") {
                        Button("Change the reward", systemImage: "slider.horizontal.3") {
                            showingAdjustRewardSheet = true
                        }
                        Button("Undo approval", systemImage: "arrow.uturn.backward", role: .destructive) {
                            confirmingRevision = entry.revision
                        }
                    }
                    .disabled(operation.busy)
                }
            }
        }
        .alert(
            "Is this amount right?",
            isPresented: Binding(
                get: { pendingLargeOverrideMinor != nil },
                set: { if !$0 { pendingLargeOverrideMinor = nil } }
            ),
            presenting: pendingLargeOverrideMinor
        ) { largeMinor in
            Button("Approve \(household.money(largeMinor))") {
                review(.approved, revision: entry.revision, comment: reviewComment, grantedAmountMinor: largeMinor)
            }
            Button("Go back", role: .cancel) {}
        } message: { largeMinor in
            Text("\(household.money(largeMinor)) is more than \(household.rules.largeRewardMultiplier)× the usual \(household.money(entry.usualAmountMinor)).")
        }
        .sheet(isPresented: $showingAdjustRewardSheet) {
            NavigationStack {
                AdjustSubmissionRewardSheet(household: household, entry: entry)
            }
            .environmentObject(store)
        }
        .modifier(SendBackAlert(
            isPresented: $sendingBack,
            comment: reviewComment,
            name: store.name(for: entry.uid),
            commentRequired: commentRequired,
            send: {
                // Kept in the form, so it isn't lost if saving fails.
                reviewComment = $0
                review(.rejected, revision: entry.revision, comment: $0)
            }
        ))
        .alert("Undo this approval?", isPresented: Binding(
            get: { confirmingRevision != nil }, set: { if !$0 { confirmingRevision = nil } }
        ), presenting: confirmingRevision) { revision in
            TextField(commentRequired ? "Reason" : "Reason (optional)", text: $reversalComment)
            Button("Undo approval", role: .destructive) {
                review(.rejected, revision: revision, comment: reversalComment, closes: false)
            }
            .disabled(commentRequired && reversalComment.isBlank)
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("It’s sent back to \(store.name(for: entry.uid)) and no longer counts as earned. Earlier notes stay in the history.")
        }
        .confirmationDialog("Take this chore back?", isPresented: Binding(
            get: { confirmingWithdrawRevision != nil }, set: { if !$0 { confirmingWithdrawRevision = nil } }
        ), titleVisibility: .visible, presenting: confirmingWithdrawRevision) { revision in
            Button("Take it back", role: .destructive) {
                operation.run {
                    try await store.withdrawSubmission(submissionId: submissionID, revision: revision)
                    dismiss()
                }
            }
        } message: { _ in
            Text("It’s removed together with its photos. You can send it again anytime.")
        }
        .fullScreenCover(isPresented: Binding(
            get: { fullscreenPage != nil && photoSets != nil },
            set: { if !$0 { fullscreenPage = nil } }
        )) {
            if let photoSets {
                FullscreenProofViewer(
                    before: photoSets.before,
                    after: photoSets.after,
                    initialPage: fullscreenPage ?? 0
                )
            }
        }
        .task(id: photoRequest) { await loadPhotos(entry) }
    }

    // MARK: Parts for both

    @ViewBuilder
    private func photoSection(_ entry: Submission) -> some View {
        Section {
            if entry.photosPurged {
                Label("The photos were cleared after this week was paid, to save iCloud storage.", systemImage: "photo.badge.checkmark")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else if let photoSets {
                HStack(alignment: .top, spacing: 12) {
                    photoColumn(photoSets.before, side: .before, takenAt: entry.beforeCapturedAt, firstPage: 0)
                    photoColumn(photoSets.after, side: .after, takenAt: entry.afterCapturedAt, firstPage: photoSets.before.count)
                }
                .padding(.vertical, 8)
                .bareListRow()
            } else if let photoError {
                Text(photoError).foregroundStyle(Tone.bad.color)
                Button("Try again") { photoRequest = UUID() }
            } else {
                ProgressView("Loading photos…")
                    .frame(maxWidth: .infinity, minHeight: 200)
                    .bareListRow()
            }
        }
    }

    private func photoColumn(_ images: [UIImage], side: PhotoSide, takenAt: Date?, firstPage: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(images.enumerated()), id: \.offset) { index, image in
                Button { fullscreenPage = firstPage + index } label: {
                    PhotoTile(image: image, label: "\(side.title) photo \(images.count > 1 ? "\(index + 1)" : "")")
                }
                .buttonStyle(.plain)
                .accessibilityHint("Shows it full screen")
            }
            Text([side.title, takenAt.map(household.timeOfDay)].compactMap { $0 }.joined(separator: " · "))
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func comments(_ entry: Submission) -> some View {
        if entry.reviewHistory.count > 1 {
            Section("What was said") {
                ForEach(entry.reviewHistory.reversed()) { record in
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            StatusChip(record.status.title(forParent: true), record.status.tone)
                            Text([record.reviewedByUid.map(store.name), household.relativeCompletionTime(record.reviewedAt)]
                                .compactMap { $0 }.joined(separator: " · "))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            if let granted = record.grantedAmountMinor, record.status == .approved {
                                Text(household.money(granted)).font(.caption.weight(.semibold)).monospacedDigit()
                            }
                        }
                        if let comment = record.comment, !comment.isEmpty { Text(comment) }
                    }
                    .padding(.vertical, 2)
                }
            }
        } else if let comment = entry.displayComment {
            Section("\(entry.reviewedByUid.map(store.name) ?? "A parent") says") { Text(comment) }
        }
    }

    private func moreDetails(_ entry: Submission, locked: Bool) -> some View {
        DisclosureGroup("Details") {
            LabeledContent("Day", value: household.dayLabel(for: entry.completedAt))
            if let beforeAt = entry.beforeCapturedAt, let afterAt = entry.afterCapturedAt {
                LabeledContent("Before photo", value: household.completionTime(beforeAt))
                LabeledContent("After photo", value: household.completionTime(afterAt))
                if let duration = entry.formattedDuration { LabeledContent("Took", value: duration) }
            } else {
                LabeledContent("Finished", value: household.completionTime(entry.completedAt))
            }
            if let sentAt = entry.submittedAt { LabeledContent("Sent", value: household.completionTime(sentAt)) }
            LabeledContent("Reward week", value: household.weekRangeLabel(for: entry.week))
            if locked { Label("This week is paid or being paid", systemImage: "lock") }
        }
    }

    // MARK: Parts for parents

    @ViewBuilder
    private func flags(_ entry: Submission) -> some View {
        let minutes = store.shortTaskThresholdMinutes(for: entry.choreId)
        let isQuick = entry.isShortDuration(thresholdMinutes: minutes)
        let isDuplicate = store.isPossibleDuplicate(entry, household: household)
        if isQuick || isDuplicate {
            Section {
                if isQuick, let duration = entry.formattedDuration {
                    Label("Finished in \(duration), under your \(minutes) minutes. Check the photos closely.", systemImage: "timer")
                }
                if isDuplicate {
                    Label("\(store.name(for: entry.uid)) sent this chore more than once for the same day.", systemImage: "exclamationmark.triangle.fill")
                }
            }
            .font(.footnote.weight(.medium))
            .foregroundStyle(Tone.waiting.color)
        }
    }

    @ViewBuilder
    private func summaryForParent(_ entry: Submission) -> some View {
        HStack(spacing: 12) {
            Avatar(uid: entry.uid)
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.title).font(.body.weight(.semibold))
                Text(household.reviewCaption(for: entry, name: store.name(for: entry.uid)))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if entry.status != .pending { StatusChip(entry.status.title(forParent: true), entry.status.tone) }
            }
        }
        if let instructions = (store.chores + store.archivedChores).first(where: { $0.id == entry.choreId })?.details, !instructions.isEmpty {
            Text(instructions).font(.subheadline).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func rewardRow(_ entry: Submission, grantedMinor: Int?) -> some View {
        if changingReward {
            HStack {
                Text(household.currency).foregroundStyle(.secondary)
                TextField("Reward (\(household.currency))", text: $rewardOverrideText)
                    .keyboardType(.decimalPad)
                    .focused($typing)
                Button("Usual") { changingReward = false }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Use the usual \(household.money(entry.usualAmountMinor))")
            }
            if let grantedMinor {
                let delta = grantedMinor - entry.usualAmountMinor
                Text(delta == 0
                    ? "The usual amount."
                    : "\(household.signedMoney(delta)) compared with the usual \(household.money(entry.usualAmountMinor)). It only changes this one.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("Enter 0 or more.").font(.caption).foregroundStyle(Tone.bad.color)
            }
        } else {
            SplitRow {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Reward").font(.body.weight(.semibold))
                    Text("The usual amount").font(.caption).foregroundStyle(.secondary)
                }
            } trailing: {
                HStack(spacing: 10) {
                    Text(household.money(entry.usualAmountMinor)).font(.body.weight(.semibold)).monospacedDigit()
                    Button("Change") {
                        rewardOverrideText = household.amountText(entry.usualAmountMinor)
                        changingReward = true
                    }
                    .buttonStyle(.borderless)
                    .fontWeight(.semibold)
                    .accessibilityLabel("Change the reward")
                }
            }
        }
    }

    @ViewBuilder
    private func grantedRows(_ entry: Submission) -> some View {
        if entry.status == .approved {
            LabeledContent("Reward", value: household.money(entry.amountMinor)).bold()
        }
        if entry.status != .approved || entry.wasRewardOverridden {
            LabeledContent("Usual reward", value: household.money(entry.usualAmountMinor))
        }
    }

    // MARK: Parts for children

    private func statusForChild(_ entry: Submission) -> some View {
        Section {
            HStack(spacing: 12) {
                IconTile(choreID: entry.choreId, title: entry.title)
                VStack(alignment: .leading, spacing: 6) {
                    StatusChip(entry.status.title(forParent: false), entry.status.tone)
                    switch entry.status {
                    case .pending:
                        Text("You’ll get \(household.money(entry.amountMinor)) if it’s approved.")
                    case .approved:
                        Text("You earned \(household.money(entry.amountMinor)).")
                        if entry.wasRewardOverridden {
                            Text("It usually pays \(household.money(entry.usualAmountMinor)).")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    case .rejected:
                        Text("Have another look, then send it again.")
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func actionsForChild(_ entry: Submission, locked: Bool) -> some View {
        if entry.status == .pending && !locked {
            // Chores sent by early versions have no photo times to check them against.
            if entry.afterCapturedAt == nil {
                Section("When did you finish?") {
                    DatePicker("Finished", selection: Binding(
                        get: { correction ?? entry.completedAt }, set: { correction = $0 }
                    ), in: household.earliestCompletionDate...max(Date(), household.earliestCompletionDate))
                    Button("Save time") {
                        operation.run {
                            guard let correction else { throw AppError.validation("Choose when you finished.") }
                            try await store.correct(submissionId: submissionID, completedAt: correction, revision: entry.revision)
                            self.correction = nil
                        }
                    }
                    .disabled(correction == nil || operation.busy)
                }
            }
            Section {
                Button("Take it back", role: .destructive) { confirmingWithdrawRevision = entry.revision }
                    .disabled(operation.busy)
            } footer: {
                Text("Do this if you want to change the photos.")
            }
        } else if entry.status == .rejected, let chore = store.chores.first(where: { $0.id == entry.choreId }) {
            Section {
                NavigationLink("Try again") { SubmissionForm(household: household, chore: chore) }
                    .fontWeight(.semibold)
                    .foregroundStyle(.tint)
            }
        }
    }

    // MARK: Deciding

    private func approve(_ entry: Submission, grantedMinor: Int) {
        if household.rules.isLargeReward(grantedMinor, usualMinor: entry.usualAmountMinor) {
            pendingLargeOverrideMinor = grantedMinor
        } else {
            review(.approved, revision: entry.revision, comment: reviewComment, grantedAmountMinor: grantedMinor)
        }
    }

    private func review(
        _ status: SubmissionStatus,
        revision: Int,
        comment: String,
        grantedAmountMinor: Int? = nil,
        closes: Bool = true
    ) {
        operation.run {
            try await store.review(
                submissionId: submissionID,
                status: status,
                revision: revision,
                rejectionReason: comment,
                grantedAmountMinor: grantedAmountMinor
            )
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            guard closes else { return }
            if let onDecided { onDecided() } else { dismiss() }
        }
    }

    private func loadPhotos(_ entry: Submission) async {
        guard !entry.photosPurged else { return }
        photoError = nil
        do {
            let sets = try await store.proofImageSets(for: entry)
            guard !Task.isCancelled else { return }
            photoSets = sets
        } catch {
            if !Task.isCancelled { photoError = error.localizedDescription }
        }
    }
}

/// A photo cropped to the shape phones take them in.
struct PhotoTile: View {
    let image: UIImage
    let label: String

    var body: some View {
        Color.clear
            .aspectRatio(3 / 4, contentMode: .fit)
            .overlay { Image(uiImage: image).resizable().scaledToFill() }
            .clipShape(.rect(cornerRadius: 14))
            .contentShape(Rectangle())
            .accessibilityElement()
            .accessibilityLabel(label)
            .accessibilityAddTraits(.isImage)
    }
}

private struct AdjustSubmissionRewardSheet: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    @Environment(\.dismiss) private var dismiss

    let household: Household
    let entry: Submission

    @State private var amountText: String
    @State private var note = ""
    @State private var pendingLargeMinor: Int?
    @State private var operation = OperationStatus()

    init(household: Household, entry: Submission) {
        self.household = household
        self.entry = entry
        _amountText = State(initialValue: (Decimal(entry.amountMinor) / household.scale)
            .formatted(.number.grouping(.never)))
    }

    var body: some View {
        let parsed = try? household.nonNegativeMinorUnits(amountText)
        let usual = entry.usualAmountMinor
        let canSave = parsed != nil && parsed != entry.amountMinor && !operation.busy

        Form {
            Section("Reward now") {
                LabeledContent("Usual reward", value: household.money(usual))
                LabeledContent("Given", value: household.money(entry.amountMinor))
                    .bold()
            }

            Section {
                HStack {
                    Text(household.currency)
                        .foregroundStyle(.secondary)
                        .font(.subheadline.weight(.medium))
                    TextField("New reward (\(household.currency))", text: $amountText)
                        .keyboardType(.decimalPad)
                }
                if let parsed {
                    let deltaFromUsual = parsed - usual
                    if deltaFromUsual != 0 {
                        LabeledContent("Compared with usual", value: household.signedMoney(deltaFromUsual))
                            .foregroundStyle(.secondary)
                    }
                } else if !amountText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("Enter 0 or more.")
                        .font(.caption)
                        .foregroundStyle(Tone.bad.color)
                }
                TextField("Why it changed (optional)", text: $note, axis: .vertical)
                    .lineLimit(2...4)
            } header: {
                Text("New amount")
            } footer: {
                Text("The earlier amount stays in this chore’s history.")
            }

            OperationFeedback(status: operation)
        }
        .themedListBackground(themeManager.theme)
        .keyboardDoneToolbar()
        .navigationTitle("Change the reward")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }.disabled(operation.busy)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    guard let targetMinor = try? household.nonNegativeMinorUnits(amountText) else {
                        operation.error = "Enter 0 or more."
                        return
                    }
                    if household.rules.isLargeReward(targetMinor, usualMinor: usual) {
                        pendingLargeMinor = targetMinor
                        return
                    }
                    commit(targetMinor: targetMinor)
                }
                .bold()
                .disabled(!canSave)
            }
        }
        .alert(
            "Is this amount right?",
            isPresented: Binding(
                get: { pendingLargeMinor != nil },
                set: { if !$0 { pendingLargeMinor = nil } }
            ),
            presenting: pendingLargeMinor
        ) { largeMinor in
            Button("Save \(household.money(largeMinor))") {
                commit(targetMinor: largeMinor)
            }
            Button("Go back", role: .cancel) {}
        } message: { largeMinor in
            Text("\(household.money(largeMinor)) is more than \(household.rules.largeRewardMultiplier)× the usual \(household.money(usual)).")
        }
    }

    private func commit(targetMinor: Int) {
        operation.run {
            try await store.review(
                submissionId: entry.id,
                status: .approved,
                revision: entry.revision,
                rejectionReason: note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? entry.displayComment : note,
                grantedAmountMinor: targetMinor
            )
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            dismiss()
        }
    }
}

private struct FullscreenProofViewer: View {
    @Environment(\.dismiss) private var dismiss
    let before: [UIImage]
    let after: [UIImage]
    @State private var page: Int

    private var allItems: [(side: PhotoSide, indexInSide: Int, sideCount: Int, image: UIImage)] {
        let b = before.enumerated().map { (PhotoSide.before, $0.offset + 1, before.count, $0.element) }
        let a = after.enumerated().map { (PhotoSide.after, $0.offset + 1, after.count, $0.element) }
        return b + a
    }

    private var currentSide: PhotoSide {
        page < before.count ? .before : .after
    }

    init(before: [UIImage], after: [UIImage], initialPage: Int) {
        self.before = before
        self.after = after
        let total = before.count + after.count
        let clamped = max(0, min(initialPage, max(0, total - 1)))
        _page = State(initialValue: clamped)
    }

    var body: some View {
        let items = allItems
        let currentSubtitle: String? = {
            guard items.indices.contains(page) else { return nil }
            let item = items[page]
            guard item.sideCount > 1 else { return nil }
            return "\(item.side.title) \(item.indexInSide) of \(item.sideCount)"
        }()

        ZStack {
            Color.black.ignoresSafeArea()

            TabView(selection: $page) {
                ForEach(Array(items.enumerated()), id: \.offset) { idx, item in
                    ZoomablePhotoView(
                        image: item.image,
                        label: "\(item.side.title) photo \(item.indexInSide) of \(item.sideCount)"
                    )
                    .tag(idx)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 10) {
                HStack(spacing: 12) {
                    if let currentSubtitle {
                        Text(currentSubtitle)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.85))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    } else {
                        Text("Photos")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.85))
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Button("Done") { dismiss() }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(Color.white.opacity(0.18), in: Capsule())
                        .fixedSize(horizontal: true, vertical: false)
                }

                // Equal two-half Before/After segmented control inside standard horizontal margins (no duplicate nav title).
                HStack(spacing: 4) {
                    segmentButton(side: .before, count: before.count)
                    segmentButton(side: .after, count: after.count)
                }
                .padding(3)
                .background(Color.white.opacity(0.14), in: Capsule())
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 12)
            .background(Color.black.opacity(0.92).ignoresSafeArea(edges: .top))
        }
        .preferredColorScheme(.dark)
    }

    private func segmentButton(side: PhotoSide, count: Int) -> some View {
        let selected = currentSide == side
        let label = count > 1 ? "\(side.title) (\(count))" : side.title
        return Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                page = side == .before ? 0 : before.count
            }
        } label: {
            Text(label)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .foregroundStyle(selected ? .white : .white.opacity(0.72))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .padding(.horizontal, 8)
                .background(
                    selected ? Color.white.opacity(0.26) : Color.clear,
                    in: Capsule()
                )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

struct ZoomablePhotoView: View {
    let image: UIImage
    let label: String
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1

    var body: some View {
        GeometryReader { geo in
            ScrollView([.horizontal, .vertical], showsIndicators: false) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: geo.size.width * scale, height: geo.size.height * scale)
                    .accessibilityLabel(label)
            }
            .gesture(
                MagnificationGesture()
                    .onChanged { value in
                        scale = min(max(lastScale * value, 1), 4)
                    }
                    .onEnded { _ in
                        lastScale = scale
                    }
            )
            .onTapGesture(count: 2) {
                withAnimation(.easeInOut(duration: 0.2)) {
                    scale = scale > 1.2 ? 1 : 2.5
                    lastScale = scale
                }
            }
        }
    }
}

enum PhotoEncoding {
    static let dimension = 1_280

    static func thumbnail(_ data: Data) throws -> UIImage {
        let settings: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: dimension,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, settings as CFDictionary) else {
            throw AppError.message("Choose a supported photo.")
        }
        return UIImage(cgImage: thumbnail)
    }

    @MainActor
    static func scaled(_ image: UIImage) -> UIImage {
        let scale = min(1, CGFloat(dimension) / max(image.size.width, image.size.height))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let options = UIGraphicsImageRendererFormat()
        options.scale = 1
        options.opaque = true
        return UIGraphicsImageRenderer(size: size, format: options).image { _ in
            image.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    static func jpeg(_ image: UIImage) throws -> Data {
        for quality in [0.8, 0.65, 0.45, 0.25] {
            if let data = image.jpegData(compressionQuality: quality), data.count <= 750_000 { return data }
        }
        throw AppError.message("This photo could not be compressed. Choose a different image.")
    }
}

struct CameraPicker: UIViewControllerRepresentable {
    let result: (UIImage?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(result: result) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let result: (UIImage?) -> Void

        init(result: @escaping (UIImage?) -> Void) { self.result = result }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { result(nil) }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            result(info[.originalImage] as? UIImage)
        }
    }
}

private extension String {
    var isBlank: Bool { trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

extension Household {
    /// Common whole amounts to offer as one-tap choices.
    var quickAmountMajors: [Int] {
        switch currency.uppercased() {
        case "EGP", "INR", "TRY", "MXN", "ZAR", "PHP", "THB":
            [10, 20, 50, 100]
        case "JPY", "KRW":
            [100, 200, 500, 1000]
        case "SAR", "AED", "QAR":
            [5, 10, 20, 50]
        default:
            [1, 2, 5, 10]
        }
    }

    /// An amount as it would be typed into a text field.
    func amountText(_ minor: Int) -> String {
        (Decimal(minor) / scale).formatted(.number.grouping(.never))
    }

    func completionTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.timeZone = zone
        return formatter.string(from: date)
    }

    func timeOfDay(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        formatter.timeZone = zone
        return formatter.string(from: date)
    }

    /// "Alex · Today, 12:58 PM · took 30 min"
    func reviewCaption(for submission: Submission, name: String) -> String {
        [name, relativeCompletionTime(submission.completedAt), submission.formattedDuration.map { "took \($0)" }]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    /// "Yesterday, 12:58 PM" or "Thu, Dec 17, 12:58 PM"
    func relativeCompletionTime(_ date: Date) -> String {
        "\(dayLabel(for: date)), \(timeOfDay(date))"
    }

    func durationLabel(from start: Date, to end: Date) -> String {
        let seconds = max(0, Int(end.timeIntervalSince(start)))
        if seconds < 60 { return "\(seconds) sec" }
        let minutes = seconds / 60
        let hours = minutes / 60
        let remMin = minutes % 60
        if hours == 0 { return "\(minutes) min" }
        if remMin == 0 { return "\(hours) hr" }
        return "\(hours) hr \(remMin) min"
    }
}
