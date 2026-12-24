import Foundation
import UIKit

struct SavedDraftPhoto: Codable, Equatable, Identifiable {
    let id: String
    var capturedAt: Date
    var uploaded: Bool
}

struct SavedSubmissionDraft: Codable, Equatable {
    let choreId: String
    var submissionId: String
    var completedAt: Date
    var attemptedAmount: Int?
    var hasBefore: Bool
    var hasAfter: Bool
    var beforeCapturedAt: Date?
    var afterCapturedAt: Date?
    var beforePhotos: [SavedDraftPhoto]
    var afterPhotos: [SavedDraftPhoto]

    init(
        choreId: String,
        submissionId: String,
        completedAt: Date,
        attemptedAmount: Int?,
        hasBefore: Bool,
        hasAfter: Bool,
        beforeCapturedAt: Date?,
        afterCapturedAt: Date?,
        beforePhotos: [SavedDraftPhoto] = [],
        afterPhotos: [SavedDraftPhoto] = []
    ) {
        self.choreId = choreId
        self.submissionId = submissionId
        self.completedAt = completedAt
        self.attemptedAmount = attemptedAmount
        self.hasBefore = hasBefore
        self.hasAfter = hasAfter
        self.beforeCapturedAt = beforeCapturedAt
        self.afterCapturedAt = afterCapturedAt
        self.beforePhotos = beforePhotos
        self.afterPhotos = afterPhotos
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        choreId = try c.decode(String.self, forKey: .choreId)
        submissionId = try c.decode(String.self, forKey: .submissionId)
        completedAt = try c.decode(Date.self, forKey: .completedAt)
        attemptedAmount = try c.decodeIfPresent(Int.self, forKey: .attemptedAmount)
        hasBefore = try c.decodeIfPresent(Bool.self, forKey: .hasBefore) ?? false
        hasAfter = try c.decodeIfPresent(Bool.self, forKey: .hasAfter) ?? false
        beforeCapturedAt = try c.decodeIfPresent(Date.self, forKey: .beforeCapturedAt)
        afterCapturedAt = try c.decodeIfPresent(Date.self, forKey: .afterCapturedAt)
        beforePhotos = try c.decodeIfPresent([SavedDraftPhoto].self, forKey: .beforePhotos) ?? []
        afterPhotos = try c.decodeIfPresent([SavedDraftPhoto].self, forKey: .afterPhotos) ?? []
    }
}

/// Account-scoped persistence for in-progress chore submissions (supports multi-photo Start/Finish capture).
final class SubmissionDraftStore {
    static let shared = SubmissionDraftStore()
    private let fm = FileManager.default

    private func folder(uid: String, choreId: String) -> URL {
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        let uidHash = String(DomainValidation.sha256Hex(Data(uid.utf8)).prefix(24))
        let choreHash = String(DomainValidation.sha256Hex(Data(choreId.utf8)).prefix(24))
        return base
            .appendingPathComponent("OzOChoresDrafts", isDirectory: true)
            .appendingPathComponent(uidHash, isDirectory: true)
            .appendingPathComponent(choreHash, isDirectory: true)
    }

    private func photoFileName(id: String) -> String {
        let safe = String(DomainValidation.sha256Hex(Data(id.utf8)).prefix(24))
        return "photo_\(safe).jpg"
    }

    /// Every saved draft's details, without loading its photos.
    func drafts(uid: String) -> [SavedSubmissionDraft] {
        let base = (fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory)
            .appendingPathComponent("OzOChoresDrafts", isDirectory: true)
            .appendingPathComponent(String(DomainValidation.sha256Hex(Data(uid.utf8)).prefix(24)), isDirectory: true)
        guard let folders = try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil) else {
            return []
        }
        return folders.compactMap { dir in
            guard let data = try? Data(contentsOf: dir.appendingPathComponent("draft.json")) else { return nil }
            return try? JSONDecoder().decode(SavedSubmissionDraft.self, from: data)
        }
    }

    func draftChoreIDs(uid: String) -> Set<String> {
        Set(drafts(uid: uid)
            .filter { $0.hasBefore || $0.hasAfter || !$0.beforePhotos.isEmpty || !$0.afterPhotos.isEmpty }
            .map(\.choreId))
    }

    func loadMulti(
        uid: String,
        choreId: String
    ) -> (draft: SavedSubmissionDraft, before: [(SavedDraftPhoto, Data)], after: [(SavedDraftPhoto, Data)])? {
        let dir = folder(uid: uid, choreId: choreId)
        let metaURL = dir.appendingPathComponent("draft.json")
        guard let data = try? Data(contentsOf: metaURL),
              let draft = try? JSONDecoder().decode(SavedSubmissionDraft.self, from: data) else {
            return nil
        }

        var beforeLoaded: [(SavedDraftPhoto, Data)] = []
        var afterLoaded: [(SavedDraftPhoto, Data)] = []

        if !draft.beforePhotos.isEmpty || !draft.afterPhotos.isEmpty {
            for item in draft.beforePhotos {
                if let jpeg = try? Data(contentsOf: dir.appendingPathComponent(photoFileName(id: item.id))) {
                    beforeLoaded.append((item, jpeg))
                }
            }
            for item in draft.afterPhotos {
                if let jpeg = try? Data(contentsOf: dir.appendingPathComponent(photoFileName(id: item.id))) {
                    afterLoaded.append((item, jpeg))
                }
            }
        } else {
            // Backwards-compatible migration for legacy single-photo drafts.
            if draft.hasBefore, let jpeg = try? Data(contentsOf: dir.appendingPathComponent("before.jpg")) {
                let item = SavedDraftPhoto(id: "legacy-before-\(draft.submissionId)", capturedAt: draft.beforeCapturedAt ?? draft.completedAt, uploaded: false)
                beforeLoaded.append((item, jpeg))
            }
            if draft.hasAfter, let jpeg = try? Data(contentsOf: dir.appendingPathComponent("after.jpg")) {
                let item = SavedDraftPhoto(id: "legacy-after-\(draft.submissionId)", capturedAt: draft.afterCapturedAt ?? draft.completedAt, uploaded: false)
                afterLoaded.append((item, jpeg))
            }
        }

        return (draft, beforeLoaded, afterLoaded)
    }

    func saveMulti(
        uid: String,
        draft: SavedSubmissionDraft,
        before: [(SavedDraftPhoto, Data)],
        after: [(SavedDraftPhoto, Data)]
    ) {
        let dir = folder(uid: uid, choreId: draft.choreId)
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            var activeFiles = Set<String>(["draft.json"])
            for (item, jpeg) in before + after {
                let name = photoFileName(id: item.id)
                activeFiles.insert(name)
                try jpeg.write(to: dir.appendingPathComponent(name), options: [.atomic, .completeFileProtection])
            }
            if let existingFiles = try? fm.contentsOfDirectory(atPath: dir.path) {
                for file in existingFiles where !activeFiles.contains(file) {
                    try? fm.removeItem(at: dir.appendingPathComponent(file))
                }
            }
            var meta = draft
            meta.beforePhotos = before.map(\.0)
            meta.afterPhotos = after.map(\.0)
            meta.hasBefore = !before.isEmpty
            meta.hasAfter = !after.isEmpty
            meta.beforeCapturedAt = before.map(\.0.capturedAt).min()
            meta.afterCapturedAt = after.map(\.0.capturedAt).max()
            let encoded = try JSONEncoder().encode(meta)
            try encoded.write(to: dir.appendingPathComponent("draft.json"), options: [.atomic, .completeFileProtection])
        } catch {
            // Draft persistence is best-effort and never blocks submission.
        }
    }

    func load(uid: String, choreId: String) -> (draft: SavedSubmissionDraft, before: Data?, after: Data?)? {
        guard let loaded = loadMulti(uid: uid, choreId: choreId) else { return nil }
        return (loaded.draft, loaded.before.first?.1, loaded.after.first?.1)
    }

    func save(uid: String, draft: SavedSubmissionDraft, before: Data?, after: Data?) {
        let bItems: [(SavedDraftPhoto, Data)] = before.map {
            [(SavedDraftPhoto(id: "b-\(draft.submissionId)", capturedAt: draft.beforeCapturedAt ?? draft.completedAt, uploaded: false), $0)]
        } ?? []
        let aItems: [(SavedDraftPhoto, Data)] = after.map {
            [(SavedDraftPhoto(id: "a-\(draft.submissionId)", capturedAt: draft.afterCapturedAt ?? draft.completedAt, uploaded: false), $0)]
        } ?? []
        saveMulti(uid: uid, draft: draft, before: bItems, after: aItems)
    }

    func remove(uid: String, choreId: String) {
        try? fm.removeItem(at: folder(uid: uid, choreId: choreId))
    }

    func clearAll(uid: String) {
        let base = (fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory)
            .appendingPathComponent("OzOChoresDrafts", isDirectory: true)
            .appendingPathComponent(String(DomainValidation.sha256Hex(Data(uid.utf8)).prefix(24)), isDirectory: true)
        try? fm.removeItem(at: base)
    }
}

/// Disk + decoded-image memory cache for immutable proof photos so they never re-download or decode on main-thread redraws.
final class ProofPhotoCache {
    static let shared = ProofPhotoCache()
    private let fm = FileManager.default
    private let memory = NSCache<NSString, UIImage>()

    private struct CacheManifest: Codable {
        let beforeCount: Int
        let afterCount: Int
    }

    init() {
        memory.countLimit = 80
    }

    private func directory(uid: String) -> URL {
        let base = fm.urls(for: .cachesDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        let uidHash = String(DomainValidation.sha256Hex(Data(uid.utf8)).prefix(24))
        return base
            .appendingPathComponent("OzOChoresProofCache", isDirectory: true)
            .appendingPathComponent(uidHash, isDirectory: true)
    }

    private func fileURL(uid: String, submissionId: String, side: String, index: Int) -> URL {
        let safeID = String(DomainValidation.sha256Hex(Data(submissionId.utf8)).prefix(32))
        return directory(uid: uid).appendingPathComponent("\(safeID)_\(side)_\(index).jpg")
    }

    private func manifestURL(uid: String, submissionId: String) -> URL {
        let safeID = String(DomainValidation.sha256Hex(Data(submissionId.utf8)).prefix(32))
        return directory(uid: uid).appendingPathComponent("\(safeID)_manifest.json")
    }

    func cachedPhotoSets(
        uid: String,
        submissionId: String,
        expectedBeforeCount: Int,
        expectedAfterCount: Int
    ) -> (before: [UIImage], after: [UIImage])? {
        let bCount: Int
        let aCount: Int
        if let manifestData = try? Data(contentsOf: manifestURL(uid: uid, submissionId: submissionId)),
           let manifest = try? JSONDecoder().decode(CacheManifest.self, from: manifestData) {
            guard manifest.beforeCount >= expectedBeforeCount,
                  manifest.afterCount >= expectedAfterCount,
                  manifest.beforeCount > 0, manifest.afterCount > 0 else {
                return nil
            }
            bCount = manifest.beforeCount
            aCount = manifest.afterCount
        } else {
            guard expectedBeforeCount <= 1 && expectedAfterCount <= 1 else { return nil }
            bCount = 1
            aCount = 1
        }

        func loadSide(_ side: String, count: Int) -> [UIImage]? {
            var images: [UIImage] = []
            for idx in 0..<count {
                let key = "\(uid)|\(submissionId)|\(side)|\(idx)" as NSString
                if let mem = memory.object(forKey: key) {
                    images.append(mem)
                    continue
                }
                let url = fileURL(uid: uid, submissionId: submissionId, side: side, index: idx)
                let legacyURL = directory(uid: uid).appendingPathComponent(
                    "\(String(DomainValidation.sha256Hex(Data(submissionId.utf8)).prefix(32)))_\(side).jpg"
                )
                let data = (try? Data(contentsOf: url)) ?? (idx == 0 ? (try? Data(contentsOf: legacyURL)) : nil)
                guard let data, let img = UIImage(data: data) else { return nil }
                memory.setObject(img, forKey: key)
                images.append(img)
            }
            return images
        }

        guard let before = loadSide("before", count: bCount),
              let after = loadSide("after", count: aCount) else {
            return nil
        }
        return (before, after)
    }

    func storeSets(
        uid: String,
        submissionId: String,
        before: [Data],
        after: [Data]
    ) -> (before: [UIImage], after: [UIImage])? {
        guard !before.isEmpty, !after.isEmpty else { return nil }
        let dir = directory(uid: uid)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)

        var beforeImages: [UIImage] = []
        for (idx, data) in before.enumerated() {
            try? data.write(to: fileURL(uid: uid, submissionId: submissionId, side: "before", index: idx), options: [.atomic, .completeFileProtection])
            guard let img = UIImage(data: data) else { return nil }
            memory.setObject(img, forKey: "\(uid)|\(submissionId)|before|\(idx)" as NSString)
            beforeImages.append(img)
        }

        var afterImages: [UIImage] = []
        for (idx, data) in after.enumerated() {
            try? data.write(to: fileURL(uid: uid, submissionId: submissionId, side: "after", index: idx), options: [.atomic, .completeFileProtection])
            guard let img = UIImage(data: data) else { return nil }
            memory.setObject(img, forKey: "\(uid)|\(submissionId)|after|\(idx)" as NSString)
            afterImages.append(img)
        }

        if let encoded = try? JSONEncoder().encode(CacheManifest(beforeCount: before.count, afterCount: after.count)) {
            try? encoded.write(to: manifestURL(uid: uid, submissionId: submissionId), options: [.atomic, .completeFileProtection])
        }
        return (beforeImages, afterImages)
    }

    func cachedImages(uid: String, submissionId: String) -> (UIImage, UIImage)? {
        guard let sets = cachedPhotoSets(uid: uid, submissionId: submissionId, expectedBeforeCount: 1, expectedAfterCount: 1),
              let b = sets.before.first, let a = sets.after.first else {
            return nil
        }
        return (b, a)
    }

    func store(uid: String, submissionId: String, before: Data, after: Data) -> (UIImage, UIImage)? {
        guard let sets = storeSets(uid: uid, submissionId: submissionId, before: [before], after: [after]),
              let b = sets.before.first, let a = sets.after.first else {
            return nil
        }
        return (b, a)
    }

    func clearMemory() {
        memory.removeAllObjects()
    }

    func clearAll(uid: String) {
        memory.removeAllObjects()
        try? fm.removeItem(at: directory(uid: uid))
    }
}

private extension HouseholdSnapshot {
    /// Card numbers are never written to this file, which is included in device backups. They come back with the next sync.
    var withoutCardNumbers: HouseholdSnapshot {
        func redacted(_ person: Member) -> Member {
            guard PayoutInputParser.cardNumber(from: person.payoutDestination) != nil else { return person }
            return Member(
                id: person.id,
                displayName: person.displayName,
                role: person.role,
                active: person.active,
                payoutMethod: person.payoutMethod,
                payoutLabel: person.payoutConfig?.recipientDetail
            )
        }
        return HouseholdSnapshot(
            uid: uid,
            household: household,
            member: redacted(member),
            isOwner: isOwner,
            members: members.map(redacted),
            chores: chores,
            submissions: submissions,
            payouts: payouts,
            deductions: deductions,
            adHocRewards: adHocRewards,
            incidents: incidents
        )
    }
}

struct CachedHouseholdState: Codable, Sendable {
    let snapshot: HouseholdSnapshot
    let syncedAt: Date
}

/// Persists the most recent household snapshot per account for instant offline launch.
final class HouseholdCacheStore {
    static let shared = HouseholdCacheStore()
    private let fm = FileManager.default

    private var rootDir: URL {
        (fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory)
            .appendingPathComponent("OzOChoresCache", isDirectory: true)
    }

    private func fileURL(uid: String) -> URL {
        let hash = String(DomainValidation.sha256Hex(Data(uid.utf8)).prefix(24))
        return rootDir.appendingPathComponent("household_\(hash).json")
    }

    func save(snapshot: HouseholdSnapshot, syncedAt: Date) {
        do {
            try fm.createDirectory(at: rootDir, withIntermediateDirectories: true)
            let state = CachedHouseholdState(snapshot: snapshot.withoutCardNumbers, syncedAt: syncedAt)
            let data = try JSONEncoder().encode(state)
            try data.write(to: fileURL(uid: snapshot.uid), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            // Best-effort offline cache.
        }
    }

    func load(uid: String) -> CachedHouseholdState? {
        guard let data = try? Data(contentsOf: fileURL(uid: uid)) else { return nil }
        return try? JSONDecoder().decode(CachedHouseholdState.self, from: data)
    }

    func remove(uid: String) {
        try? fm.removeItem(at: fileURL(uid: uid))
    }
}

/// Keeps an admin's chore setup answers on this device only. They include children's ages, so they stay out of backups.
final class ChoreSetupStore {
    static let shared = ChoreSetupStore()
    private let fm = FileManager.default

    private struct SavedSetup: Codable {
        let household: Household
        let answers: ChoreSetupAnswers
    }

    private func directory() throws -> URL {
        var url = (fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory)
            .appendingPathComponent("OzOChoresSetup", isDirectory: true)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
        return url
    }

    private func fileURL(uid: String) throws -> URL {
        let hash = String(DomainValidation.sha256Hex(Data(uid.utf8)).prefix(24))
        return try directory().appendingPathComponent("setup_\(hash).json")
    }

    func save(_ answers: ChoreSetupAnswers, uid: String, household: Household) {
        do {
            let data = try JSONEncoder().encode(SavedSetup(household: household, answers: answers))
            try data.write(to: fileURL(uid: uid), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            // Best effort: the admin can answer again.
        }
    }

    /// Deletes the answers if they were for another household, since this account has left it.
    func load(uid: String, household: Household) -> ChoreSetupAnswers? {
        guard let data = try? Data(contentsOf: fileURL(uid: uid)) else { return nil }
        guard let saved = try? JSONDecoder().decode(SavedSetup.self, from: data),
              saved.household.isSameHousehold(as: household) else {
            remove(uid: uid)
            return nil
        }
        return saved.answers
    }

    func remove(uid: String) {
        try? fm.removeItem(at: fileURL(uid: uid))
    }
}
