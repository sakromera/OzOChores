import Foundation
import UIKit

struct SavedSubmissionDraft: Codable, Equatable {
    let choreId: String
    var submissionId: String
    var completedAt: Date
    var attemptedAmount: Int?
    var hasBefore: Bool
    var hasAfter: Bool
    var beforeCapturedAt: Date?
    var afterCapturedAt: Date?
}

/// Account-scoped persistence for in-progress chore submissions (supports two-step Start/Finish capture).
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

    func draftChoreIDs(uid: String) -> Set<String> {
        let base = (fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory)
            .appendingPathComponent("OzOChoresDrafts", isDirectory: true)
            .appendingPathComponent(String(DomainValidation.sha256Hex(Data(uid.utf8)).prefix(24)), isDirectory: true)
        guard let folders = try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: nil) else {
            return []
        }
        var result: Set<String> = []
        for dir in folders {
            let metaURL = dir.appendingPathComponent("draft.json")
            if let data = try? Data(contentsOf: metaURL),
               let draft = try? JSONDecoder().decode(SavedSubmissionDraft.self, from: data),
               draft.hasBefore || draft.hasAfter {
                result.insert(draft.choreId)
            }
        }
        return result
    }

    func load(uid: String, choreId: String) -> (draft: SavedSubmissionDraft, before: Data?, after: Data?)? {
        let dir = folder(uid: uid, choreId: choreId)
        let metaURL = dir.appendingPathComponent("draft.json")
        guard let data = try? Data(contentsOf: metaURL),
              let draft = try? JSONDecoder().decode(SavedSubmissionDraft.self, from: data) else {
            return nil
        }
        let before = draft.hasBefore ? (try? Data(contentsOf: dir.appendingPathComponent("before.jpg"))) : nil
        let after = draft.hasAfter ? (try? Data(contentsOf: dir.appendingPathComponent("after.jpg"))) : nil
        return (draft, before, after)
    }

    func save(uid: String, draft: SavedSubmissionDraft, before: Data?, after: Data?) {
        let dir = folder(uid: uid, choreId: draft.choreId)
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let beforeURL = dir.appendingPathComponent("before.jpg")
            let afterURL = dir.appendingPathComponent("after.jpg")
            if let before {
                try before.write(to: beforeURL, options: [.atomic, .completeFileProtection])
            } else {
                try? fm.removeItem(at: beforeURL)
            }
            if let after {
                try after.write(to: afterURL, options: [.atomic, .completeFileProtection])
            } else {
                try? fm.removeItem(at: afterURL)
            }
            var meta = draft
            meta.hasBefore = before != nil
            meta.hasAfter = after != nil
            let encoded = try JSONEncoder().encode(meta)
            try encoded.write(to: dir.appendingPathComponent("draft.json"), options: [.atomic, .completeFileProtection])
        } catch {
            // Draft persistence is best-effort and never blocks submission.
        }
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

    init() {
        memory.countLimit = 40
    }

    private func directory(uid: String) -> URL {
        let base = fm.urls(for: .cachesDirectory, in: .userDomainMask).first ?? fm.temporaryDirectory
        let uidHash = String(DomainValidation.sha256Hex(Data(uid.utf8)).prefix(24))
        return base
            .appendingPathComponent("OzOChoresProofCache", isDirectory: true)
            .appendingPathComponent(uidHash, isDirectory: true)
    }

    private func fileURL(uid: String, submissionId: String, side: String) -> URL {
        let safeID = String(DomainValidation.sha256Hex(Data(submissionId.utf8)).prefix(32))
        return directory(uid: uid).appendingPathComponent("\(safeID)_\(side).jpg")
    }

    func cachedImages(uid: String, submissionId: String) -> (UIImage, UIImage)? {
        let beforeKey = "\(uid)|\(submissionId)|before" as NSString
        let afterKey = "\(uid)|\(submissionId)|after" as NSString
        if let before = memory.object(forKey: beforeKey), let after = memory.object(forKey: afterKey) {
            return (before, after)
        }
        guard let beforeData = try? Data(contentsOf: fileURL(uid: uid, submissionId: submissionId, side: "before")),
              let afterData = try? Data(contentsOf: fileURL(uid: uid, submissionId: submissionId, side: "after")),
              let beforeImg = UIImage(data: beforeData),
              let afterImg = UIImage(data: afterData) else {
            return nil
        }
        memory.setObject(beforeImg, forKey: beforeKey)
        memory.setObject(afterImg, forKey: afterKey)
        return (beforeImg, afterImg)
    }

    func store(uid: String, submissionId: String, before: Data, after: Data) -> (UIImage, UIImage)? {
        let dir = directory(uid: uid)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try? before.write(to: fileURL(uid: uid, submissionId: submissionId, side: "before"), options: [.atomic, .completeFileProtection])
        try? after.write(to: fileURL(uid: uid, submissionId: submissionId, side: "after"), options: [.atomic, .completeFileProtection])
        guard let beforeImg = UIImage(data: before), let afterImg = UIImage(data: after) else {
            return nil
        }
        memory.setObject(beforeImg, forKey: "\(uid)|\(submissionId)|before" as NSString)
        memory.setObject(afterImg, forKey: "\(uid)|\(submissionId)|after" as NSString)
        return (beforeImg, afterImg)
    }

    func clearMemory() {
        memory.removeAllObjects()
    }

    func clearAll(uid: String) {
        memory.removeAllObjects()
        try? fm.removeItem(at: directory(uid: uid))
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
            let state = CachedHouseholdState(snapshot: snapshot, syncedAt: syncedAt)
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
