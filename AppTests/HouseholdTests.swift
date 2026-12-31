import Foundation
import ImageIO
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import XCTest
@testable import OzOChores

final class HouseholdTests: XCTestCase {
    private func makeJPEG(color: UIColor, exifDate: String? = nil, exifOffset: String? = nil) -> Data {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 16, height: 16))
        let img = renderer.image { ctx in
            color.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        }
        guard let exifDate, let cgImage = img.cgImage else {
            return img.jpegData(compressionQuality: 0.8)!
        }
        let mutableData = NSMutableData()
        let dest = CGImageDestinationCreateWithData(mutableData, UTType.jpeg.identifier as CFString, 1, nil)!
        var exif: [CFString: Any] = [kCGImagePropertyExifDateTimeOriginal: exifDate]
        if let exifOffset {
            exif[kCGImagePropertyExifOffsetTimeOriginal] = exifOffset
        }
        let props: [CFString: Any] = [kCGImagePropertyExifDictionary: exif]
        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        CGImageDestinationFinalize(dest)
        return mutableData as Data
    }

    func testWeekChangesAtSundayMidnightInHouseholdTimeZone() throws {
        let household = Household(name: "Family", currency: "USD", digits: 2,
                                  timeZone: "America/Los_Angeles", createdAt: .distantPast)
        let before = try Date("2026-03-08T07:59:59Z", strategy: .iso8601)
        let after = try Date("2026-03-08T08:00:00Z", strategy: .iso8601)
        let nextWeek = try Date("2026-03-15T07:00:00Z", strategy: .iso8601)
        XCTAssertEqual(household.week(containing: before), "2026-03-01")
        XCTAssertEqual(household.week(containing: after), "2026-03-08")
        XCTAssertEqual(household.week(containing: nextWeek), "2026-03-15")
        XCTAssertTrue(household.weekRangeLabel(for: "2026-03-08").contains("8"))
        XCTAssertTrue(household.weekRangeLabel(for: "2026-03-08").contains("14"))
    }

    func testRewardSummarySeparatesReadyToPayThisWeekAndPaid() {
        func week(_ key: String, approved: Int, pendingCount: Int = 0, paid: Int?) -> RewardWeek {
            RewardWeek(uid: "kid", week: key, approvedMinor: approved, pendingMinor: pendingCount * 300, pendingCount: pendingCount,
                       paidAt: paid == nil ? nil : .now, paidMinor: paid, payoutId: nil)
        }
        let summary = RewardSummary(weeks: [
            week("2026-02-22", approved: 500, paid: 500),
            week("2026-03-01", approved: 400, pendingCount: 1, paid: nil),
            week("2026-03-08", approved: 700, pendingCount: 0, paid: nil),
            week("2026-03-15", approved: 250, pendingCount: 1, paid: nil),
        ], currentWeek: "2026-03-15")
        XCTAssertEqual(summary.paidMinor, 500)
        XCTAssertEqual(summary.readyToPayMinor, 700)
        XCTAssertEqual(summary.awaitingReviewClosedMinor, 400)
        XCTAssertEqual(summary.thisWeekMinor, 250)
        XCTAssertEqual(summary.owedMinor, 1350)
        XCTAssertEqual(summary.totalMinor, 1850)
    }

    func testPreparedPayoutDisplaysLockedBalanceAndFlagsMismatch() {
        let sub = Submission(
            id: "s1", uid: "kid", choreId: "c1", title: "Dishes", amountMinor: 600,
            status: .approved, completedAt: .now, week: "2026-03-01", revision: 1, fingerprint: "fp"
        )
        let payout = RewardPayout(
            id: "2026-03-01_kid", uid: "kid", week: "2026-03-01", state: "prepared",
            payoutId: "p1", lockedMinor: 500, paidAt: nil, paidMinor: nil
        )
        let week = RewardLedger.weeks(submissions: [sub], payouts: [payout]).first
        XCTAssertEqual(week?.approvedMinor, 500)
        XCTAssertEqual(week?.hasBalanceMismatch, true)
    }

    func testAmountUsesCurrencyPrecisionAndLocalSeparatorsWithoutRounding() throws {
        let kwd = Household(name: "Family", currency: "KWD", digits: 3,
                            timeZone: "UTC", createdAt: .distantPast)
        let german = Locale(identifier: "de_DE")
        XCTAssertEqual(try kwd.minorUnits("2,005", locale: german), 2005)
        XCTAssertThrowsError(try kwd.minorUnits("2,0005", locale: german))
        XCTAssertThrowsError(try kwd.minorUnits("0", locale: german))
        XCTAssertThrowsError(try kwd.minorUnits("2,005abc", locale: german))
    }

    func testSubmissionRetryPriceSnapshotDailyLimitReviewAndPayoutLockout() async throws {
        let sampleBeforeJPEG = makeJPEG(color: .systemRed)
        let sampleAfterJPEG = makeJPEG(color: .systemGreen)
        let badJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0xFF, 0xD9])

        let backend = LocalBackend(uid: "admin")
        let createdAt = try Date("2026-03-01T10:00:00Z", strategy: .iso8601)
        let sameDayMorning = try Date("2026-03-01T08:00:00Z", strategy: .iso8601)
        let completionTime = try Date("2026-03-03T15:00:00Z", strategy: .iso8601)
        let nextWeekNow = try Date("2026-03-10T12:00:00Z", strategy: .iso8601)
        backend.nowProvider = { createdAt }

        _ = try await backend.createHousehold(displayName: "Admin", name: "Omera", currency: "USD", timeZone: "UTC")
        backend.addMember(uid: "kid1", displayName: "Kid 1")
        backend.addMember(uid: "kid2", displayName: "Kid 2")

        let choreSnap = try await backend.saveChore(
            choreId: "chore-1", isNew: true, title: "Dishes", amountMinor: 500,
            details: "Load dishwasher and wipe counter", dailyLimit: 1, dailyLimitScope: .perMember
        )
        let choreRetry = try await backend.saveChore(
            choreId: "chore-1", isNew: true, title: "Dishes", amountMinor: 500,
            details: "Load dishwasher and wipe counter", dailyLimit: 1, dailyLimitScope: .perMember
        )
        XCTAssertEqual(choreRetry.chores.count, 1)
        let choreId = try XCTUnwrap(choreSnap.chores.first?.id)

        // Archive and restore chore
        _ = try await backend.archiveChore(choreId: choreId)
        let restored = try await backend.restoreChore(choreId: choreId)
        XCTAssertTrue(restored.chores.first?.active == true)

        backend.nowProvider = { nextWeekNow }

        // Admin cannot submit chores
        do {
            _ = try await backend.submit(
                submissionId: "admin-sub", choreId: choreId,
                beforeCapturedAt: completionTime.addingTimeInterval(-600), afterCapturedAt: completionTime,
                expectedMinor: 500, before: sampleBeforeJPEG, after: sampleAfterJPEG
            )
            XCTFail("Expected admin submission to be rejected")
        } catch {}

        // Non-admin member cannot create chores
        backend.switchUser(uid: "kid1")
        do {
            _ = try await backend.saveChore(choreId: "kid-chore", isNew: true, title: "Fake", amountMinor: 9999, details: nil, dailyLimit: nil, dailyLimitScope: .perMember)
            XCTFail("Expected member chore creation to be rejected")
        } catch {}

        // Corrupted JPEG bytes that fail ImageIO decoding must be rejected
        do {
            _ = try await backend.submit(
                submissionId: "bad-jpeg", choreId: choreId,
                beforeCapturedAt: completionTime.addingTimeInterval(-600), afterCapturedAt: completionTime,
                expectedMinor: 500, before: badJPEG, after: sampleAfterJPEG
            )
            XCTFail("Expected undecodable JPEG to be rejected")
        } catch {}

        // Identical before and after photos must be blocked
        do {
            _ = try await backend.submit(
                submissionId: "same-photo-sub", choreId: choreId,
                beforeCapturedAt: completionTime.addingTimeInterval(-600), afterCapturedAt: completionTime,
                expectedMinor: 500, before: sampleBeforeJPEG, after: sampleBeforeJPEG
            )
            XCTFail("Expected identical before/after photos to be rejected")
        } catch {}

        // Setup-day morning completion (before exact creation minute) is allowed
        _ = try await backend.submit(
            submissionId: "sub-morning", choreId: choreId,
            beforeCapturedAt: sameDayMorning.addingTimeInterval(-900), afterCapturedAt: sameDayMorning,
            expectedMinor: 500, before: sampleBeforeJPEG, after: sampleAfterJPEG
        )

        // Submit and retry with identical submissionId — must not duplicate
        _ = try await backend.submit(
            submissionId: "sub-1", choreId: choreId,
            beforeCapturedAt: completionTime.addingTimeInterval(-900), afterCapturedAt: completionTime,
            expectedMinor: 500, before: sampleBeforeJPEG, after: sampleAfterJPEG
        )
        let retrySnap = try await backend.submit(
            submissionId: "sub-1", choreId: choreId,
            beforeCapturedAt: completionTime.addingTimeInterval(-900), afterCapturedAt: completionTime,
            expectedMinor: 500, before: sampleBeforeJPEG, after: sampleAfterJPEG
        )
        XCTAssertEqual(retrySnap.submissions.count, 2)

        // Daily limit of 1 blocks a second distinct submission on the same day
        do {
            _ = try await backend.submit(
                submissionId: "sub-1-dup", choreId: choreId,
                beforeCapturedAt: completionTime.addingTimeInterval(-300), afterCapturedAt: completionTime.addingTimeInterval(60),
                expectedMinor: 500, before: sampleBeforeJPEG, after: sampleAfterJPEG
            )
            XCTFail("Expected daily limit to reject second submission on same day")
        } catch {}

        // Moving morning submission onto completionTime's day must also be blocked by daily limit
        do {
            _ = try await backend.correct(submissionId: "sub-morning", completedAt: completionTime.addingTimeInterval(120), revision: 0)
            XCTFail("Expected daily limit to block moving submission onto a full day")
        } catch {}

        // Member can withdraw a pending submission on an open week and re-submit
        _ = try await backend.submit(
            submissionId: "sub-withdraw", choreId: choreId,
            beforeCapturedAt: completionTime.addingTimeInterval(85_500), afterCapturedAt: completionTime.addingTimeInterval(86_400),
            expectedMinor: 500, before: sampleBeforeJPEG, after: sampleAfterJPEG
        )
        let afterWithdraw = try await backend.withdrawSubmission(submissionId: "sub-withdraw", revision: 0)
        XCTAssertNil(afterWithdraw.submissions.first(where: { $0.id == "sub-withdraw" }))

        // Sibling cannot view kid1's proof photos
        backend.switchUser(uid: "kid2")
        do {
            _ = try await backend.proof(submissionId: "sub-1")
            XCTFail("Expected sibling proof access to fail")
        } catch {}

        // Admin rejects morning submission with a reason, approves sub-1
        backend.switchUser(uid: "admin")
        _ = try await backend.saveChore(choreId: choreId, isNew: false, title: "Wash dishes", amountMinor: 900, details: nil, dailyLimit: 1, dailyLimitScope: .perMember)

        let rejected = try await backend.review(submissionId: "sub-morning", status: .rejected, revision: 0, rejectionReason: "Missed the pans")
        XCTAssertEqual(rejected.submissions.first(where: { $0.id == "sub-morning" })?.rejectionReason, "Missed the pans")

        // Cannot prepare payout while pending submission exists
        do {
            _ = try await backend.preparePayout(uid: "kid1", week: "2026-03-01", expectedMinor: 500)
            XCTFail("Expected preparePayout to reject while pending")
        } catch {}

        // Approve sub-1 and verify snapshotted 500 amount
        let approved = try await backend.review(submissionId: "sub-1", status: .approved, revision: 0, rejectionReason: nil)
        let weeks = RewardLedger.weeks(submissions: approved.submissions, payouts: approved.payouts)
        XCTAssertEqual(weeks.first?.approvedMinor, 500)

        // Prepare payment locks the week
        let prepared = try await backend.preparePayout(uid: "kid1", week: "2026-03-01", expectedMinor: 500)
        let payoutId = try XCTUnwrap(prepared.payouts.first?.payoutId)

        // Reversing approval is blocked while payment is prepared
        do {
            _ = try await backend.review(submissionId: "sub-1", status: .rejected, revision: 1, rejectionReason: nil)
            XCTFail("Expected review to fail when week is locked")
        } catch {}

        // Cancel preparation, then mark paid via one-step pay
        _ = try await backend.cancelPayout(uid: "kid1", week: "2026-03-01", payoutId: payoutId)
        let paid = try await backend.oneStepPay(uid: "kid1", week: "2026-03-01", expectedMinor: 500)
        let paidWeek = try XCTUnwrap(RewardLedger.weeks(submissions: paid.submissions, payouts: paid.payouts).first)
        XCTAssertEqual(paidWeek.paidMinor, 500)
        XCTAssertNotNil(paidWeek.paidAt)

        // Admin can purge paid-week proof photos while preserving the paid ledger
        let purged = try await backend.purgePaidWeekPhotos(uid: "kid1", week: "2026-03-01")
        XCTAssertTrue(purged.submissions.first(where: { $0.id == "sub-1" })?.photosPurged == true)
        XCTAssertEqual(RewardLedger.weeks(submissions: purged.submissions, payouts: purged.payouts).first?.paidMinor, 500)
        do {
            _ = try await backend.proof(submissionId: "sub-1")
            XCTFail("Expected purged proof fetch to throw")
        } catch {}

        // Co-admin promotion & member removal & leave
        let promoted = try await backend.updateMemberRole(memberId: "kid2", isAdmin: true)
        XCTAssertTrue(promoted.members.first(where: { $0.id == "kid2" })?.isAdmin == true)

        backend.switchUser(uid: "kid2")
        try await backend.leaveHousehold()
        backend.switchUser(uid: "admin")
        try await backend.deleteHousehold()
    }

    func testShareURLValidationAndProximityPackets() throws {
        let valid = try XCTUnwrap(URL(string: "https://www.icloud.com/share/0a1b2c3d#Omera_Chores"))
        XCTAssertEqual(try DomainValidation.validateShareURL(valid), valid)

        let badHost = try XCTUnwrap(URL(string: "https://evil.example.com/share/123"))
        XCTAssertThrowsError(try DomainValidation.validateShareURL(badHost))

        let badScheme = try XCTUnwrap(URL(string: "http://www.icloud.com/share/123"))
        XCTAssertThrowsError(try DomainValidation.validateShareURL(badScheme))

        let badPath = try XCTUnwrap(URL(string: "https://www.icloud.com/notes/123"))
        XCTAssertThrowsError(try DomainValidation.validateShareURL(badPath))

        XCTAssertEqual(DomainValidation.shareURL(in: "Tap this link to join Omera in OzOChores.\n\(valid.absoluteString) "), valid)
        XCTAssertNil(DomainValidation.shareURL(in: "https://evil.example.com/share/123"))
        XCTAssertNil(DomainValidation.shareURL(in: ""))

        let packet = ProximityProtocol.Packet.invite(householdName: "Omera", shareURLString: valid.absoluteString)
        let encoded = try ProximityProtocol.encode(packet)
        XCTAssertEqual(try ProximityProtocol.decode(encoded), packet)

        let longName = String(repeating: "FamilyPhone", count: 10)
        XCTAssertLessThanOrEqual(ProximityProtocol.safePeerName(longName).utf8.count, 50)
        XCTAssertEqual(ProximityProtocol.safePeerName("   "), "iPhone")

        let emojiName = String(repeating: "👨‍👩‍👧‍👦", count: 15)
        XCTAssertLessThanOrEqual(ProximityProtocol.safeDiscoveryValue(emojiName).utf8.count, 180)
    }

    func testChangeDetectorGeneratesAdminAndMemberNotifications() throws {
        let household = Household(id: "h1", name: "Omera", currency: "EGP", digits: 2, timeZone: "UTC", createdAt: .distantPast, adminUid: "admin")
        let admin = Member(id: "admin", displayName: "Parent", role: "admin")
        let kid = Member(id: "kid", displayName: "Omar", role: "member")
        let chore1 = Chore(id: "c1", title: "Kitchen Cleanup", amountMinor: 5000, active: true)
        let pendingSub = Submission(
            id: "s1", uid: "kid", choreId: "c1", title: "Kitchen Cleanup", amountMinor: 5000,
            status: .pending, completedAt: .now, week: "2026-12-20", revision: 0, fingerprint: "fp1"
        )

        // Admin receives notification when member joins and submits a chore
        let adminBefore = HouseholdSnapshot(
            uid: "admin", household: household, member: admin, isOwner: true,
            members: [admin], chores: [chore1], submissions: [], payouts: []
        )
        let adminAfter = HouseholdSnapshot(
            uid: "admin", household: household, member: admin, isOwner: true,
            members: [admin, kid], chores: [chore1], submissions: [pendingSub], payouts: []
        )
        let adminEvents = HouseholdChangeDetector.detect(previous: adminBefore, current: adminAfter)
        XCTAssertEqual(adminEvents.count, 2)
        XCTAssertTrue(adminEvents.contains { $0.title.contains("Omar sent Kitchen Cleanup") })
        XCTAssertTrue(adminEvents.contains { $0.title.contains("Omar joined Omera") })

        // Member receives notifications when chore approved, paid, or new chore added
        let approvedSub = Submission(
            id: "s1", uid: "kid", choreId: "c1", title: "Kitchen Cleanup", amountMinor: 5000,
            status: .approved, completedAt: .now, week: "2026-12-20", revision: 1, fingerprint: "fp1"
        )
        let paidPayout = RewardPayout(
            id: "2026-12-20_kid", uid: "kid", week: "2026-12-20", state: "paid",
            payoutId: "p1", lockedMinor: 5000, paidAt: .now, paidMinor: 5000
        )
        let newChore = Chore(id: "c2", title: "Trash", amountMinor: 2000, active: true)
        let kidBefore = HouseholdSnapshot(
            uid: "kid", household: household, member: kid, isOwner: false,
            members: [admin, kid], chores: [chore1], submissions: [pendingSub], payouts: []
        )
        let kidAfter = HouseholdSnapshot(
            uid: "kid", household: household, member: kid, isOwner: false,
            members: [admin, kid], chores: [chore1, newChore], submissions: [approvedSub], payouts: [paidPayout]
        )
        let kidEvents = HouseholdChangeDetector.detect(previous: kidBefore, current: kidAfter)
        XCTAssertEqual(kidEvents.count, 3)
        XCTAssertTrue(kidEvents.contains { $0.title.contains("Chore approved!") })
        XCTAssertTrue(kidEvents.contains { $0.title.contains("Reward paid:") })
        XCTAssertTrue(kidEvents.contains { $0.title.contains("New chore available") })

        // Overflow summary preserves count and preview when >5 alerts arrive together
        let overflow = HouseholdNotificationManager.overflowSummary(for: kidEvents)
        XCTAssertEqual(overflow.title, "3 more updates in OzOChores")
        XCTAssertFalse(overflow.body.isEmpty)
    }

    func testChangeDetectorNotifiesOtherAdminsOfCoAdminActionsAndSuppressesSelf() {
        let household = Household(id: "h1", name: "Omera", currency: "EGP", digits: 2, timeZone: "UTC", createdAt: .distantPast, adminUid: "owner")
        let owner = Member(id: "owner", displayName: "Dad", role: "admin")
        let coAdmin = Member(id: "coadmin", displayName: "Mom", role: "admin")
        let kid = Member(id: "kid", displayName: "Omar", role: "member")
        let chore = Chore(id: "c1", title: "Dishes", amountMinor: 5000, active: true)
        let pending1 = Submission(
            id: "s1", uid: "kid", choreId: "c1", title: "Dishes", amountMinor: 5000,
            status: .pending, completedAt: .now, week: "2026-12-20", revision: 0, fingerprint: "fp1"
        )
        let pending2 = Submission(
            id: "s2", uid: "kid", choreId: "c1", title: "Laundry", amountMinor: 3000,
            status: .pending, completedAt: .now, week: "2026-12-20", revision: 0, fingerprint: "fp2"
        )
        let oldDeduction = RewardDeduction(
            id: "d-old", uid: "kid", reason: "Old penalty", amountMinor: 1000,
            occurredAt: .now, week: "2026-12-20", createdByUid: "owner"
        )
        let approved1 = Submission(
            id: "s1", uid: "kid", choreId: "c1", title: "Dishes", amountMinor: 5000,
            status: .approved, completedAt: .now, week: "2026-12-20", revision: 1, fingerprint: "fp1",
            reviewedByUid: "coadmin"
        )
        let rejected2 = Submission(
            id: "s2", uid: "kid", choreId: "c1", title: "Laundry", amountMinor: 3000,
            status: .rejected, completedAt: .now, week: "2026-12-20", revision: 1, fingerprint: "fp2",
            rejectionReason: "Fold the towels", reviewedByUid: "coadmin"
        )
        let newDeduction = RewardDeduction(
            id: "d-new", uid: "kid", reason: "Not listening", amountMinor: 2000,
            occurredAt: .now, week: "2026-12-20", createdByUid: "coadmin"
        )
        let paidPayout = RewardPayout(
            id: "2026-12-13_kid", uid: "kid", week: "2026-12-13", state: "paid",
            payoutId: "p1", lockedMinor: 8000, paidAt: .now, paidMinor: 8000, paidByUid: "coadmin"
        )

        let ownerBefore = HouseholdSnapshot(
            uid: "owner", household: household, member: owner, isOwner: true,
            members: [owner, coAdmin, kid], chores: [chore],
            submissions: [pending1, pending2], payouts: [], deductions: [oldDeduction]
        )
        let ownerAfter = HouseholdSnapshot(
            uid: "owner", household: household, member: owner, isOwner: true,
            members: [owner, coAdmin, kid], chores: [chore],
            submissions: [approved1, rejected2], payouts: [paidPayout], deductions: [newDeduction]
        )
        let ownerEvents = HouseholdChangeDetector.detect(previous: ownerBefore, current: ownerAfter)
        XCTAssertEqual(ownerEvents.count, 5)
        XCTAssertTrue(ownerEvents.contains { $0.title == "Mom approved Omar’s Dishes" })
        XCTAssertTrue(ownerEvents.contains { $0.title == "Mom sent back Omar’s Laundry" && $0.body == "Note: Fold the towels" })
        XCTAssertTrue(ownerEvents.contains { $0.title == "Mom recorded a deduction for Omar" })
        XCTAssertTrue(ownerEvents.contains { $0.title == "Deduction removed for Omar" })
        XCTAssertTrue(ownerEvents.contains { $0.title == "Mom marked Omar’s week paid" })

        // Co-admin who performed the actions does NOT receive self-notifications (even across multiple devices)
        let coAdminBefore = HouseholdSnapshot(
            uid: "coadmin", household: household, member: coAdmin, isOwner: false,
            members: [owner, coAdmin, kid], chores: [chore],
            submissions: [pending1, pending2], payouts: [], deductions: []
        )
        let coAdminAfter = HouseholdSnapshot(
            uid: "coadmin", household: household, member: coAdmin, isOwner: false,
            members: [owner, coAdmin, kid], chores: [chore],
            submissions: [approved1, rejected2], payouts: [paidPayout], deductions: [newDeduction]
        )
        let coAdminEvents = HouseholdChangeDetector.detect(previous: coAdminBefore, current: coAdminAfter)
        XCTAssertTrue(coAdminEvents.isEmpty)
    }

    func testChoreMarketplaceTemplatesHaveUniqueIDsAndValidSuggestedRewards() {
        let ids = Set(ChoreMarketplaceCatalog.all.map(\.id))
        XCTAssertEqual(ids.count, ChoreMarketplaceCatalog.all.count)
        XCTAssertGreaterThanOrEqual(ChoreMarketplaceCatalog.all.count, 25)

        let egp = Household(name: "Omera", currency: "EGP", digits: 2, timeZone: "Africa/Cairo", createdAt: .distantPast)
        let usd = Household(name: "Family", currency: "USD", digits: 2, timeZone: "UTC", createdAt: .distantPast)
        let jpy = Household(name: "Tokyo", currency: "JPY", digits: 0, timeZone: "Asia/Tokyo", createdAt: .distantPast)

        for template in ChoreMarketplaceCatalog.all {
            XCTAssertFalse(template.title.isEmpty)
            XCTAssertFalse(template.instructions.isEmpty)
            for household in [egp, usd, jpy] {
                XCTAssertGreaterThan(ChoreRates(household: household)[template.effort], 0)
            }
        }
        // Shared kitchen chore defaults to whole-family limit; personal bed chore defaults to per-member limit.
        XCTAssertEqual(
            ChoreMarketplaceCatalog.all.first(where: { $0.id == "kitchen-dinner-cleanup" })?.dailyLimitScope,
            .household
        )
        XCTAssertEqual(
            ChoreMarketplaceCatalog.all.first(where: { $0.id == "bedroom-make-bed" })?.dailyLimitScope,
            .perMember
        )
    }

    func testHouseholdWideDailyLimitBlocksOtherMembersWhilePerMemberAllowsEach() async throws {
        let before = makeJPEG(color: .systemBlue)
        let after = makeJPEG(color: .systemYellow)
        let backend = LocalBackend(uid: "admin")
        let day1 = try Date("2026-04-06T12:00:00Z", strategy: .iso8601)
        let day2 = try Date("2026-04-07T12:00:00Z", strategy: .iso8601)
        backend.nowProvider = { day1 }

        _ = try await backend.createHousehold(displayName: "Admin", name: "Omera", currency: "EGP", timeZone: "UTC")
        backend.addMember(uid: "kid1", displayName: "Kid 1")
        backend.addMember(uid: "kid2", displayName: "Kid 2")

        _ = try await backend.saveChore(
            choreId: "shared-kitchen", isNew: true, title: "Kitchen Cleanup", amountMinor: 5000,
            details: nil, dailyLimit: 1, dailyLimitScope: .household
        )
        _ = try await backend.saveChore(
            choreId: "make-bed", isNew: true, title: "Make Your Bed", amountMinor: 2000,
            details: nil, dailyLimit: 1, dailyLimitScope: .perMember
        )

        backend.nowProvider = { day2 }

        // Kid 1 claims shared kitchen chore on day1
        backend.switchUser(uid: "kid1")
        _ = try await backend.submit(
            submissionId: "k1-kitchen-d1", choreId: "shared-kitchen",
            beforeCapturedAt: day1.addingTimeInterval(-900), afterCapturedAt: day1,
            expectedMinor: 5000, before: before, after: after
        )

        // Kid 2 is blocked from claiming the shared kitchen chore on day1
        backend.switchUser(uid: "kid2")
        do {
            _ = try await backend.submit(
                submissionId: "k2-kitchen-d1", choreId: "shared-kitchen",
                beforeCapturedAt: day1, afterCapturedAt: day1.addingTimeInterval(600),
                expectedMinor: 5000, before: before, after: after
            )
            XCTFail("Expected whole-family daily limit to block second member on same day")
        } catch {}

        // Kid 2 CAN claim shared kitchen chore on day2, but CANNOT correct it back onto day1
        _ = try await backend.submit(
            submissionId: "k2-kitchen-d2", choreId: "shared-kitchen",
            beforeCapturedAt: day2.addingTimeInterval(-900), afterCapturedAt: day2,
            expectedMinor: 5000, before: before, after: after
        )
        do {
            _ = try await backend.correct(submissionId: "k2-kitchen-d2", completedAt: day1.addingTimeInterval(1200), revision: 0)
            XCTFail("Expected whole-family daily limit to block moving submission onto full day")
        } catch {}

        // If Kid 1 withdraws their day1 submission, Kid 2 CAN now claim day1
        backend.switchUser(uid: "kid1")
        _ = try await backend.withdrawSubmission(submissionId: "k1-kitchen-d1", revision: 0)

        backend.switchUser(uid: "kid2")
        _ = try await backend.submit(
            submissionId: "k2-kitchen-d1-after-withdraw", choreId: "shared-kitchen",
            beforeCapturedAt: day1.addingTimeInterval(-900), afterCapturedAt: day1,
            expectedMinor: 5000, before: before, after: after
        )

        // For per-member chores, both Kid 1 and Kid 2 can submit on the same day
        backend.switchUser(uid: "kid1")
        _ = try await backend.submit(
            submissionId: "k1-bed-d1", choreId: "make-bed",
            beforeCapturedAt: day1.addingTimeInterval(-600), afterCapturedAt: day1,
            expectedMinor: 2000, before: before, after: after
        )
        backend.switchUser(uid: "kid2")
        _ = try await backend.submit(
            submissionId: "k2-bed-d1", choreId: "make-bed",
            beforeCapturedAt: day1.addingTimeInterval(-600), afterCapturedAt: day1,
            expectedMinor: 2000, before: before, after: after
        )
    }

    func testPhotoExifTimestampExtractionAndLongGapWarning() throws {
        let withExif = makeJPEG(color: .systemTeal, exifDate: "2026:12:22 13:20:00", exifOffset: "+02:00")
        let withoutExif = makeJPEG(color: .systemGray)

        let extracted = try XCTUnwrap(PhotoTimestampExtractor.extractCaptureDate(from: withExif, fallbackTimeZone: .gmt))
        let expected = try Date("2026-12-22T11:20:00Z", strategy: .iso8601)
        XCTAssertEqual(extracted.timeIntervalSince1970, expected.timeIntervalSince1970, accuracy: 1.0)
        XCTAssertNil(PhotoTimestampExtractor.extractCaptureDate(from: withoutExif, fallbackTimeZone: .gmt))

        let household = Household(name: "Omera", currency: "EGP", digits: 2, timeZone: "Africa/Cairo", createdAt: .distantPast)
        let now = try Date("2026-12-22T14:00:00Z", strategy: .iso8601)

        func completion(_ before: Date, _ after: Date) throws -> Date {
            try DomainValidation.validateMultiPhotoTimestamps(before: [before], after: [after], household: household, now: now).completedAt
        }

        // 25 minutes apart on same day: valid
        let b1 = try Date("2026-12-22T11:00:00Z", strategy: .iso8601)
        let a1 = try Date("2026-12-22T11:25:00Z", strategy: .iso8601)
        XCTAssertEqual(try completion(b1, a1), a1)

        // 45 minutes crossing midnight: valid
        let bMidnight = try Date("2026-12-21T21:45:00Z", strategy: .iso8601) // 23:45 Cairo
        let aMidnight = try Date("2026-12-21T22:30:00Z", strategy: .iso8601) // 00:30 Cairo
        _ = try completion(bMidnight, aMidnight)

        // After before Before: rejected
        XCTAssertThrowsError(try completion(a1, b1))

        // More than 3 hours apart: the member is warned but can still submit
        let morning = try Date("2026-12-22T08:00:00Z", strategy: .iso8601)
        let threeHours = morning.addingTimeInterval(3 * 3600)
        XCTAssertFalse(household.rules.isLongPhotoGap(before: morning, after: threeHours))
        XCTAssertTrue(household.rules.isLongPhotoGap(before: morning, after: threeHours.addingTimeInterval(1)))
        XCTAssertEqual(try completion(morning, threeHours.addingTimeInterval(7200)), threeHours.addingTimeInterval(7200))

        var rules = household.rules
        rules.photoGapWarningHours = 0
        XCTAssertFalse(rules.isLongPhotoGap(before: morning, after: morning.addingTimeInterval(40 * 3600)))
    }

    func testChangingWeekStartOnlyMovesFutureDaysAndNeverOverlapsWeeks() throws {
        let noon = try Date("2026-12-20T12:00:00Z", strategy: .iso8601)
        func day(_ offset: Int) -> Date { noon.addingTimeInterval(TimeInterval(offset * 86400)) }

        func check(_ old: Household, _ new: Household, today: Int, target: Int, line: UInt = #line) throws {
            // Tomorrow stays put too, so a save that lands after midnight can't move a day that has begun
            for offset in -14...(today + 1) {
                XCTAssertEqual(new.week(containing: day(offset)), old.week(containing: day(offset)), "settled day moved", line: line)
            }
            // Walk forward: each week follows the one before it, lasts 4–10 days, and its label ends the day before the next one.
            var start = -14
            for offset in -13...45 where new.week(containing: day(offset)) != new.week(containing: day(offset - 1)) {
                XCTAssertEqual(new.week(containing: day(offset)), new.dayKey(for: day(offset)), line: line)
                if start > -14 {
                    XCTAssertTrue((4...10).contains(offset - start), "\(offset - start)-day week", line: line)
                    let lastDay = String(new.dayKey(for: day(offset - 1)).suffix(2).drop { $0 == "0" })
                    XCTAssertTrue(new.weekRangeLabel(for: new.week(containing: day(start))).contains(lastDay), line: line)
                }
                start = offset
            }
            XCTAssertEqual(DayKey.weekday(of: new.week(containing: day(45))), target, line: line)
        }

        let sundays = Household(name: "Omera", currency: "EGP", digits: 2, timeZone: "UTC", createdAt: .distantPast)
        for today in 0...6 {
            for target in 1...7 {
                var changed = sundays
                changed.rules = try sundays.rules(applying: [.weekStartDay(target)], now: day(today))
                try check(sundays, changed, today: today, target: target)
            }
        }

        // Picking the old day again before the change begins cancels it
        var saturdays = sundays
        saturdays.rules = try sundays.rules(applying: [.weekStartDay(7)], now: day(3))
        XCTAssertEqual(saturdays.rules.weekStarts, [WeekStart(from: "2026-12-26", weekday: 7)])
        XCTAssertEqual(try saturdays.rules(applying: [.weekStartDay(1)], now: day(4)), sundays.rules)

        // Changing again on a day the current week was already extended to cover must not move that day,
        // and going back to the change that extended it drops the newer one
        var wednesdays = sundays
        wednesdays.rules = try sundays.rules(applying: [.weekStartDay(4)], now: day(3))
        XCTAssertEqual(wednesdays.rules.weekStarts, [WeekStart(from: "2026-12-30", weekday: 4)])
        XCTAssertEqual(wednesdays.week(containing: day(7)), "2026-12-20")
        for target in 1...7 {
            var changed = wednesdays
            changed.rules = try wednesdays.rules(applying: [.weekStartDay(target)], now: day(7))
            try check(wednesdays, changed, today: 7, target: target)
            XCTAssertEqual(try changed.rules(applying: [.weekStartDay(4)], now: day(7)), wednesdays.rules)
        }
    }

    func testHouseRulesAreAdminOnlyMergeEditsAndReadOlderData() async throws {
        let backend = LocalBackend(uid: "admin")
        _ = try await backend.createHousehold(displayName: "Dad", name: "Omera", currency: "USD", timeZone: "UTC")
        backend.addMember(uid: "mom", displayName: "Mom", role: "admin")
        backend.addMember(uid: "kid1", displayName: "Omar")

        backend.switchUser(uid: "kid1")
        do {
            _ = try await backend.updateHouseholdRules([.maxPhotosPerSide(4)])
            XCTFail("Expected a member changing house rules to fail")
        } catch {}

        // Each admin only sends what they changed, so neither undoes the other
        backend.switchUser(uid: "admin")
        _ = try await backend.updateHouseholdRules([.maxPhotosPerSide(3), .lateSubmissionDays(1), .quickFinishMinutes(10)])
        backend.switchUser(uid: "mom")
        let merged = try await backend.updateHouseholdRules([.lateSubmissionDays(nil), .requireRejectionComment(true)]).household.rules
        XCTAssertEqual(merged.maxPhotosPerSide, 3)
        XCTAssertEqual(merged.quickFinishMinutes, 10)
        XCTAssertNil(merged.lateSubmissionDays)
        XCTAssertTrue(merged.requireRejectionComment)

        for bad: HouseholdRuleChange in [.maxPhotosPerSide(0), .maxPhotosPerSide(5), .photoGapWarningHours(-1), .lateSubmissionDays(-1), .largeRewardMultiplier(1), .weekStartDay(8), .quickFinishMinutes(-1), .quickFinishMinutes(61)] {
            do {
                _ = try await backend.updateHouseholdRules([bad])
                XCTFail("Expected \(bad) to be refused")
            } catch {}
        }
        let current = try await backend.refresh().household
        XCTAssertEqual(current.rules, merged)

        // Saved rules survive a round trip; data from before house rules existed, or that can't be read, uses the defaults
        XCTAssertEqual(HouseholdRules(json: try merged.json()), merged)
        XCTAssertEqual(HouseholdRules(json: nil), HouseholdRules())
        XCTAssertEqual(HouseholdRules(json: "not json"), HouseholdRules())
        XCTAssertEqual(HouseholdRules(json: #"{"maxPhotosPerSide":1}"#).photoGapWarningHours, 3)
        XCTAssertNil(HouseholdRules(json: #"{"maxPhotosPerSide":1}"#).quickFinishMinutes)
        var cached = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(current)) as? [String: Any])
        cached.removeValue(forKey: "rules")
        let decoded = try JSONDecoder().decode(Household.self, from: JSONSerialization.data(withJSONObject: cached))
        XCTAssertEqual(decoded.rules, HouseholdRules())
        XCTAssertEqual(decoded.instanceKey, current.instanceKey)
    }

    func testResendingDifferentPhotosForASentChoreNeverCreatesASecondSubmission() async throws {
        let now = try Date("2026-12-23T18:00:00Z", strategy: .iso8601)
        let backend = LocalBackend(uid: "admin")
        backend.nowProvider = { now }
        _ = try await backend.createHousehold(displayName: "Dad", name: "Omera", currency: "USD", timeZone: "UTC")
        backend.addMember(uid: "kid1", displayName: "Omar")
        _ = try await backend.saveChore(choreId: "c1", isNew: true, title: "Dishes", amountMinor: 500, details: nil, dailyLimit: nil, dailyLimitScope: .perMember)
        backend.switchUser(uid: "kid1")

        func send(before: UIColor) async throws -> [Submission] {
            try await backend.submit(
                submissionId: "s1", choreId: "c1",
                beforeCapturedAt: now.addingTimeInterval(-600), afterCapturedAt: now,
                expectedMinor: 500, before: makeJPEG(color: before), after: makeJPEG(color: .systemGreen)
            ).submissions
        }

        let first = try await send(before: .systemRed)
        let retried = try await send(before: .systemRed)
        XCTAssertEqual(retried, first)
        do {
            _ = try await send(before: .systemBlue)
            XCTFail("Expected different photos under a sent ID to be refused")
        } catch AppError.alreadySubmitted {}

        _ = try await backend.withdrawSubmission(submissionId: "s1", revision: 0)
        let replaced = try await send(before: .systemBlue)
        XCTAssertEqual(replaced.count, 1)
    }

    func testLostRepliesNeverUnlockOrStrandASentChore() async throws {
        let before = makeJPEG(color: .systemRed), after = makeJPEG(color: .systemGreen)
        let now = try Date("2026-12-23T18:00:00Z", strategy: .iso8601)

        // Being offline proves nothing about an earlier attempt, so the form must not treat it as "never saved"
        do {
            _ = try await CloudKitBackend().submitMulti(submissionId: "s1", choreId: "c1", expectedMinor: 500, before: [], after: [])
            XCTFail("Expected sending without an iCloud connection to fail")
        } catch let error as AppError {
            XCTAssertFalse(error.isValidation)
        }

        // The chore reached iCloud but its draft was never cleared: the next sync clears it, and only it
        let kid = "kid-\(UUID().uuidString)"
        defer { SubmissionDraftStore.shared.clearAll(uid: kid) }
        let backend = LocalBackend(uid: "admin")
        backend.nowProvider = { now }
        _ = try await backend.createHousehold(displayName: "Dad", name: "Omera", currency: "USD", timeZone: "UTC")
        backend.addMember(uid: kid, displayName: "Omar")
        for chore in ["sent", "changed", "unsent"] {
            _ = try await backend.saveChore(choreId: chore, isNew: true, title: chore, amountMinor: 500, details: nil, dailyLimit: nil, dailyLimitScope: .perMember)
        }
        backend.switchUser(uid: kid)
        for chore in ["sent", "changed", "unsent"] {
            if chore != "unsent" {
                _ = try await backend.submitMulti(
                    submissionId: "id-\(chore)", choreId: chore, expectedMinor: 500,
                    before: [StagedProofPhoto(id: "b-\(chore)", side: .before, capturedAt: now.addingTimeInterval(-600), data: before)],
                    after: [StagedProofPhoto(id: "a-\(chore)", side: .after, capturedAt: now, data: after)]
                )
            }
            let draft = SavedSubmissionDraft(
                choreId: chore, submissionId: "id-\(chore)", completedAt: now, attemptedAmount: 500,
                hasBefore: true, hasAfter: true, beforeCapturedAt: nil, afterCapturedAt: nil
            )
            let beforeID = chore == "changed" ? "b-new" : "b-\(chore)"
            SubmissionDraftStore.shared.saveMulti(
                uid: kid, draft: draft,
                before: [(SavedDraftPhoto(id: beforeID, capturedAt: now, uploaded: true), before)],
                after: [(SavedDraftPhoto(id: "a-\(chore)", capturedAt: now, uploaded: true), after)]
            )
        }
        let store = await MainActor.run { ChoresStore(backend: backend) }
        await store.reloadSession()
        let remaining = await MainActor.run { store.draftChoreIDs }
        XCTAssertEqual(remaining, ["changed", "unsent"])
    }

    func testHouseRulesAreEnforcedWhenSubmittingReviewingAndPaying() async throws {
        let shots = [UIColor.systemRed, .systemOrange, .systemYellow, .systemGreen, .systemBlue, .systemPurple].map { makeJPEG(color: $0) }
        let now = try Date("2026-12-23T18:00:00Z", strategy: .iso8601)   // Wednesday
        let backend = LocalBackend(uid: "admin")
        backend.nowProvider = { now.addingTimeInterval(-10 * 86400) }
        _ = try await backend.createHousehold(displayName: "Dad", name: "Omera", currency: "USD", timeZone: "UTC")
        backend.addMember(uid: "kid1", displayName: "Omar")
        _ = try await backend.saveChore(choreId: "c1", isNew: true, title: "Dishes", amountMinor: 500, details: nil, dailyLimit: nil, dailyLimitScope: .perMember)
        backend.nowProvider = { now }

        func rule(_ change: HouseholdRuleChange) async throws {
            backend.switchUser(uid: "admin")
            _ = try await backend.updateHouseholdRules([change])
            backend.switchUser(uid: "kid1")
        }
        func submit(_ id: String, photosPerSide: Int = 1, gap: TimeInterval = 600, at finished: Date) async throws -> Submission? {
            func staged(_ side: PhotoSide, _ data: ArraySlice<Data>, _ time: Date) -> [StagedProofPhoto] {
                data.enumerated().map { StagedProofPhoto(id: "\(id)-\(side.rawValue)-\($0)", side: side, capturedAt: time, data: $1) }
            }
            return try await backend.submitMulti(
                submissionId: id, choreId: "c1", expectedMinor: 500,
                before: staged(.before, shots[0..<photosPerSide], finished.addingTimeInterval(-gap)),
                after: staged(.after, shots[3..<(3 + photosPerSide)], finished)
            ).submissions.first { $0.id == id }
        }
        func assertRefused(_ message: String, _ work: () async throws -> Submission?) async {
            do { _ = try await work(); XCTFail("Expected refusal: \(message)") } catch {}
        }

        // A 5-hour gap is only a warning
        backend.switchUser(uid: "kid1")
        let longGap = try await submit("long-gap", gap: 5 * 3600, at: now)
        XCTAssertEqual(longGap?.durationSeconds, 5 * 3600)

        // Photos per side
        try await rule(.maxPhotosPerSide(1))
        await assertRefused("two photos with a limit of one") { try await submit("two", photosPerSide: 2, at: now) }
        try await rule(.maxPhotosPerSide(3))
        let three = try await submit("three", photosPerSide: 3, at: now)
        XCTAssertEqual(three?.beforePhotoIds.count, 3)

        // Late submissions
        let twoDaysAgo = now.addingTimeInterval(-2 * 86400)
        try await rule(.lateSubmissionDays(1))
        await assertRefused("two days late with a limit of one") { try await submit("late", at: twoDaysAgo) }
        _ = try await submit("yesterday", at: now.addingTimeInterval(-86400))
        let limited = try await backend.refresh().household
        XCTAssertEqual(limited.recentOpenDays(endingAt: now).map(limited.dayKey(for:)), ["2026-12-23", "2026-12-22"])
        try await rule(.lateSubmissionDays(nil))
        _ = try await submit("late", at: twoDaysAgo)

        // Rejecting needs a comment, approving doesn't
        try await rule(.requireRejectionComment(true))
        backend.switchUser(uid: "admin")
        await assertRefused("rejecting without a comment") {
            try await backend.review(submissionId: "late", status: .rejected, revision: 0, rejectionReason: "  ").submissions.first
        }
        _ = try await backend.review(submissionId: "late", status: .rejected, revision: 0, rejectionReason: "Too blurry")
        for id in ["long-gap", "three", "yesterday"] {
            _ = try await backend.review(submissionId: id, status: .approved, revision: 0, rejectionReason: nil)
        }

        // Large rewards are double-checked only above the multiplier
        let rules = limited.rules
        XCTAssertFalse(rules.isLargeReward(1500, usualMinor: 500))
        XCTAssertTrue(rules.isLargeReward(1501, usualMinor: 500))

        // Weeks move to Saturday on Dec 26: the shortened week closes a day early, and paying it leaves the new week open
        try await rule(.weekStartDay(7))
        let saturday = try Date("2026-12-26T09:00:00Z", strategy: .iso8601)
        backend.nowProvider = { saturday }
        let first = try await submit("new-week", at: saturday)
        XCTAssertEqual(first?.week, "2026-12-26")
        backend.switchUser(uid: "admin")
        let paid = try await backend.oneStepPay(uid: "kid1", week: "2026-12-20", expectedMinor: 1500)
        XCTAssertNotNil(paid.payouts.first { $0.week == "2026-12-20" }?.paidAt)
        backend.switchUser(uid: "kid1")
        await assertRefused("a day in the paid week") { try await submit("paid-week", at: twoDaysAgo) }
        _ = try await submit("new-week-2", at: saturday)
    }

    func testAllFourAppThemesHaveDistinctMetadataAndIconMappings() {
        XCTAssertEqual(AppTheme.allCases.count, 4)
        XCTAssertNil(AppTheme.oceanMint.alternateIconName)
        XCTAssertEqual(AppTheme.sunnyFamily.alternateIconName, "AppIconSunny")
        XCTAssertEqual(AppTheme.royalBerry.alternateIconName, "AppIconRoyal")
        XCTAssertEqual(AppTheme.botanicalSage.alternateIconName, "AppIconSage")
        for theme in AppTheme.allCases {
            XCTAssertFalse(theme.name.isEmpty)
        }
    }

    func testTextIsReadableInEveryThemeAndMode() {
        func luminance(_ color: Color, _ style: UIUserInterfaceStyle) -> Double {
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
            UIColor(color).resolvedColor(with: UITraitCollection(userInterfaceStyle: style))
                .getRed(&red, green: &green, blue: &blue, alpha: nil)
            return zip([red, green, blue], [0.2126, 0.7152, 0.0722]).reduce(0) { sum, part in
                let value = Double(part.0)
                return sum + part.1 * (value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4))
            }
        }
        func assertReadable(_ text: Color, on background: Color, _ style: UIUserInterfaceStyle, _ label: String, line: UInt = #line) {
            let both = [luminance(text, style), luminance(background, style)].sorted()
            // The accessibility guideline for normal text.
            XCTAssertGreaterThanOrEqual((both[1] + 0.05) / (both[0] + 0.05), 4.5, label, line: line)
        }
        let card = Color(uiColor: .secondarySystemGroupedBackground)
        for style in [UIUserInterfaceStyle.light, .dark] {
            for theme in AppTheme.allCases {
                let label = "\(theme.name), \(style == .dark ? "dark" : "light")"
                let canvas = theme.canvas(for: style == .dark ? .dark : .light)
                for background in [card, canvas] {
                    assertReadable(theme.accent, on: background, style, "Links in \(label)")
                    for tone in [Tone.waiting, .good, .bad, .paid] {
                        assertReadable(tone.color, on: background, style, "\(tone) messages in \(label)")
                    }
                }
                assertReadable(.white, on: theme.fill, style, "Buttons in \(label)")
                for color in theme.heroColors { assertReadable(theme.onHero, on: color, style, "The top card in \(label)") }
            }
            for tone in [Tone.waiting, .good, .bad, .paid] {
                assertReadable(tone.color, on: tone.background, style, "\(tone) badge")
            }
            assertReadable(.white, on: Tone.approveFill, style, "Approve button")
        }
    }

    func testWeeklyDeductionsReduceBalanceClampAtZeroBlockPaidWeeksAndNotifyMember() async throws {
        let before = makeJPEG(color: .systemIndigo)
        let after = makeJPEG(color: .systemMint)
        let backend = LocalBackend(uid: "admin")
        let week1Day = try Date("2026-04-06T12:00:00Z", strategy: .iso8601)
        let week2Day = try Date("2026-04-14T12:00:00Z", strategy: .iso8601)
        backend.nowProvider = { week1Day }

        _ = try await backend.createHousehold(displayName: "Admin", name: "Omera", currency: "EGP", timeZone: "UTC")
        backend.addMember(uid: "kid1", displayName: "Omar")
        _ = try await backend.saveChore(
            choreId: "c1", isNew: true, title: "Dishes", amountMinor: 5000,
            details: nil, dailyLimit: nil, dailyLimitScope: .perMember
        )

        backend.nowProvider = { week2Day }
        backend.switchUser(uid: "kid1")
        _ = try await backend.submit(
            submissionId: "s1", choreId: "c1",
            beforeCapturedAt: week1Day.addingTimeInterval(-600), afterCapturedAt: week1Day,
            expectedMinor: 5000, before: before, after: after
        )

        backend.switchUser(uid: "admin")
        let approved = try await backend.review(submissionId: "s1", status: .approved, revision: 0, rejectionReason: nil)

        // Record a 2000 deduction -> net weekly balance becomes 3000
        let afterDeduct = try await backend.addDeduction(
            deductionId: "d1", uid: "kid1", reason: "Fighting", amountMinor: 2000, occurredAt: week1Day
        )
        let weekAfterDeduct = try XCTUnwrap(
            RewardLedger.weeks(submissions: afterDeduct.submissions, payouts: afterDeduct.payouts, deductions: afterDeduct.deductions).first
        )
        XCTAssertEqual(weekAfterDeduct.deductedMinor, 2000)
        XCTAssertEqual(weekAfterDeduct.approvedMinor, 3000)

        // Member notification detector announces the deduction
        let kidPrev = HouseholdSnapshot(
            uid: "kid1", household: approved.household, member: Member(id: "kid1", displayName: "Omar", role: "member"),
            isOwner: false, members: approved.members, chores: approved.chores,
            submissions: approved.submissions, payouts: approved.payouts, deductions: []
        )
        let kidCurr = HouseholdSnapshot(
            uid: "kid1", household: afterDeduct.household, member: Member(id: "kid1", displayName: "Omar", role: "member"),
            isOwner: false, members: afterDeduct.members, chores: afterDeduct.chores,
            submissions: afterDeduct.submissions, payouts: afterDeduct.payouts, deductions: afterDeduct.deductions
        )
        let events = HouseholdChangeDetector.detect(previous: kidPrev, current: kidCurr)
        XCTAssertTrue(events.contains { $0.title.contains("Reward deduction:") && $0.body.contains("Fighting") })

        // Large second deduction clamps net balance at 0 (never negative)
        let afterBigDeduct = try await backend.addDeduction(
            deductionId: "d2", uid: "kid1", reason: "Broke rule", amountMinor: 9000, occurredAt: week1Day
        )
        let clampedWeek = try XCTUnwrap(
            RewardLedger.weeks(submissions: afterBigDeduct.submissions, payouts: afterBigDeduct.payouts, deductions: afterBigDeduct.deductions).first
        )
        XCTAssertEqual(clampedWeek.deductedMinor, 11000)
        XCTAssertEqual(clampedWeek.approvedMinor, 0)

        // Removing the second deduction restores net balance to 3000
        let restored = try await backend.removeDeduction(deductionId: "d2")
        let restoredWeek = try XCTUnwrap(
            RewardLedger.weeks(submissions: restored.submissions, payouts: restored.payouts, deductions: restored.deductions).first
        )
        XCTAssertEqual(restoredWeek.approvedMinor, 3000)

        // Pay out the 3000 net week -> adding or removing deductions on that paid week is now blocked
        _ = try await backend.oneStepPay(uid: "kid1", week: restoredWeek.week, expectedMinor: 3000)
        do {
            _ = try await backend.addDeduction(deductionId: "d3", uid: "kid1", reason: "Late", amountMinor: 500, occurredAt: week1Day)
            XCTFail("Expected deduction on paid week to fail")
        } catch {}
        do {
            _ = try await backend.removeDeduction(deductionId: "d1")
            XCTFail("Expected removing deduction on paid week to fail")
        } catch {}
    }

    func testMidWeekPaymentsKeepTheWeekOpenAndOnlyTheRestIsDue() async throws {
        let monday = try Date("2026-04-06T12:00:00Z", strategy: .iso8601)
        let nextWeek = try Date("2026-04-14T12:00:00Z", strategy: .iso8601)
        let (backend, approve) = try await makePaidFamily(startingAt: monday)
        func week(_ key: String = "2026-04-05", in snapshot: HouseholdSnapshot) throws -> RewardWeek {
            try XCTUnwrap(RewardLedger.weeks(
                submissions: snapshot.submissions, payouts: snapshot.payouts,
                deductions: snapshot.deductions, adHocRewards: snapshot.adHocRewards
            ).first { $0.week == key })
        }
        func pay(_ id: String, _ amount: Int, to uid: String = "kid1", alreadyPaid: Int = 0) async throws -> HouseholdSnapshot {
            try await backend.recordEarlyPayment(EarlyPayment(
                id: id, uid: uid, week: "2026-04-05", amountMinor: amount,
                alreadyPaidMinor: alreadyPaid, leftMinor: amount, method: .instapay
            ))
        }
        func assertRefused(_ reason: String, line: UInt = #line, _ work: () async throws -> HouseholdSnapshot) async {
            do { _ = try await work(); XCTFail("Expected refusal: \(reason)", line: line) } catch {
                XCTAssertTrue(error.localizedDescription.contains(reason), error.localizedDescription, line: line)
            }
        }

        _ = try await approve("s1", monday)
        _ = try await approve("s2", monday)
        backend.addMember(uid: "kid2", displayName: "Maya")
        backend.switchUser(uid: "kid2")
        await assertRefused("Only a household admin") { try await pay("p0", 1000) }
        backend.switchUser(uid: "admin")
        await assertRefused("is left to pay") { try await pay("p0", 10001) }
        await assertRefused("greater than zero") { try await pay("p0", 0) }
        await assertRefused("to themselves") { try await pay("p0", 1000, to: "admin") }

        // Part of the week is paid, and a retry after a lost reply doesn't count twice
        _ = try await pay("p1", 4000)
        let retried = try week(in: try await pay("p1", 4000))
        XCTAssertEqual([retried.earnedMinor, retried.earlyPaidMinor, retried.approvedMinor], [10000, 4000, 6000])
        XCTAssertNil(retried.payoutId)
        await assertRefused("already recorded as") { try await pay("p1", 3000) }
        await assertRefused("is left to pay") { try await pay("p2", 6001, alreadyPaid: 4000) }

        // Recording it again from a screen that hasn't seen the first payment is caught, even though it would fit
        await assertRefused("just changed") { try await pay("p2", 4000) }

        // The week is still open: more chores and deductions change what's left
        _ = try await approve("s3", monday)
        let open = try await backend.addDeduction(deductionId: "d1", uid: "kid1", reason: "Messy", amountMinor: 2000, occurredAt: monday)
        let summary = RewardSummary(weeks: [try week(in: open)], currentWeek: "2026-04-05")
        XCTAssertEqual([summary.thisWeekEarnedMinor, summary.thisWeekPaidMinor, summary.thisWeekMinor], [13000, 4000, 9000])
        XCTAssertEqual([summary.paidMinor, summary.totalMinor], [4000, 13000])
        XCTAssertEqual(try week(in: open).totalDeductedMinor, 2000)

        // Only the rest is due when the week ends, and closing it locks the earlier payment too
        backend.nowProvider = { nextWeek }
        await assertRefused("weekly total changed") { try await backend.oneStepPay(uid: "kid1", week: "2026-04-05", expectedMinor: 13000) }
        let closed = try await backend.oneStepPay(uid: "kid1", week: "2026-04-05", expectedMinor: 9000)
        let total = RewardSummary(weeks: [try week(in: closed)], currentWeek: "2026-04-12")
        XCTAssertEqual([total.paidMinor, total.totalMinor, total.owedMinor], [13000, 13000, 0])
        await assertRefused("already locked or paid") { try await pay("p3", 100, alreadyPaid: 4000) }
        await assertRefused("already been paid") { try await backend.removeDeduction(deductionId: "p1") }
    }

    func testAWeekFullyPaidEarlyCanBeUndoneOverpaidAndClosed() async throws {
        let monday = try Date("2026-04-06T12:00:00Z", strategy: .iso8601)
        let nextWeek = try Date("2026-04-14T12:00:00Z", strategy: .iso8601)
        let (backend, approve) = try await makePaidFamily(startingAt: monday)
        func weeks(_ snapshot: HouseholdSnapshot) -> [String: RewardWeek] {
            Dictionary(uniqueKeysWithValues: RewardLedger.weeks(
                submissions: snapshot.submissions, payouts: snapshot.payouts, deductions: snapshot.deductions
            ).map { ($0.week, $0) })
        }
        func pay(_ id: String, _ amount: Int, sawLeft: Int? = nil) async throws -> RewardWeek? {
            weeks(try await backend.recordEarlyPayment(EarlyPayment(
                id: id, uid: "kid1", week: "2026-04-05", amountMinor: amount,
                alreadyPaidMinor: 0, leftMinor: sawLeft ?? amount, method: nil
            )))["2026-04-05"]
        }

        _ = try await approve("s1", monday)
        let settled = try await pay("p1", 5000)
        XCTAssertEqual(settled?.approvedMinor, 0)
        XCTAssertEqual(settled?.isSettledEarly, true)

        // A later deduction can't take back money that was already paid, and doesn't follow the member into the next week
        let deducted = weeks(try await backend.addDeduction(deductionId: "d1", uid: "kid1", reason: "Messy", amountMinor: 1500, occurredAt: monday))
        XCTAssertEqual(deducted["2026-04-05"]?.owesMinor, 1500)
        XCTAssertEqual(deducted["2026-04-05"]?.approvedMinor, 0)
        XCTAssertEqual(RewardSummary(weeks: Array(deducted.values), currentWeek: "2026-04-05").totalMinor, 3500)
        backend.nowProvider = { nextWeek }
        let later = weeks(try await approve("s2", nextWeek))
        XCTAssertEqual(later["2026-04-12"]?.approvedMinor, 5000)

        // Undoing puts back only what's still earned
        let undone = weeks(try await backend.removeDeduction(deductionId: "p1"))
        XCTAssertEqual(undone["2026-04-05"]?.approvedMinor, 3500)

        // Money sent before the deduction arrived is recorded in full, but only when the admin confirms it's more than what's left.
        // The week ended minutes ago, which doesn't matter as long as it isn't closed.
        do { _ = try await pay("p2", 5000); XCTFail("Expected a warning about the changed balance") } catch {}
        let sentInFull = try await pay("p2", 5000, sawLeft: 3500)
        XCTAssertEqual(sentInFull?.owesMinor, 1500)
        _ = try await backend.removeDeduction(deductionId: "p2")
        let repaid = try await pay("p3", 3500)
        XCTAssertEqual(repaid?.isSettledEarly, true)

        // With nothing left to send, the week can still be closed and its photos cleared
        let closed = try await backend.oneStepPay(uid: "kid1", week: "2026-04-05", expectedMinor: 0)
        XCTAssertEqual(closed.payouts.first { $0.week == "2026-04-05" }?.paidMinor, 0)
        let purged = try await backend.purgePaidWeekPhotos(uid: "kid1", week: "2026-04-05")
        XCTAssertEqual(purged.submissions.first { $0.id == "s1" }?.photosPurged, true)
    }

    @MainActor
    func testParentsSeeWhatIsWaitingAndEveryoneWithMoneyLeft() async throws {
        let now = try Date("2026-07-06T12:00:00Z", strategy: .iso8601)
        let before = makeJPEG(color: .systemIndigo), after = makeJPEG(color: .systemMint)
        let (backend, approve) = try await makePaidFamily(startingAt: now)
        backend.addMember(uid: "kid2", displayName: "Maya")
        _ = try await approve("omars", now)
        backend.switchUser(uid: "kid2")
        func send(_ id: String, minute: Double) async throws {
            let time = now.addingTimeInterval(minute * 60)
            backend.nowProvider = { time }
            _ = try await backend.submit(
                submissionId: id, choreId: "c1", beforeCapturedAt: now.addingTimeInterval(-600), afterCapturedAt: now,
                expectedMinor: 5000, before: before, after: after
            )
        }
        try await send("first", minute: 1)
        backend.nowProvider = { now.addingTimeInterval(120) }
        _ = try await backend.createIncident(incidentDraft("report", at: now))
        try await send("second", minute: 3)

        backend.switchUser(uid: "admin")
        let store = ChoresStore(backend: backend)
        await store.reloadSession()
        let household = try await backend.refresh().household
        func isDuplicate(_ id: String) throws -> Bool {
            store.isPossibleDuplicate(try XCTUnwrap(store.submissions.first { $0.id == id }), household: household)
        }
        XCTAssertEqual(store.waiting.map(\.id), ["second", "report", "first"])
        XCTAssertTrue(try isDuplicate("first"))
        XCTAssertFalse(try isDuplicate("omars"))
        try await store.review(submissionId: "second", status: .rejected, revision: 0)
        XCTAssertEqual(store.waiting.map(\.id), ["report", "first"])
        XCTAssertFalse(try isDuplicate("first"))

        // Someone who left stays in Pay after the children, with a week that's open until it's paid
        try await store.removeMember(memberId: "kid1")
        XCTAssertEqual(store.rewardMembers.map(\.displayName), ["Maya", "Omar"])
        XCTAssertEqual((store.weeks(of: "kid1") + store.weeks(of: "kid2")).map(\.isUnsettled), [true, true])
        backend.nowProvider = { now.addingTimeInterval(7 * 86_400) }
        try await store.oneStepPay(uid: "kid1", week: "2026-07-05", expectedMinor: 5000)
        XCTAssertEqual(store.weeks(of: "kid1").map(\.isUnsettled), [false])
    }

    @MainActor
    func testSentBackChoresStayInViewUntilTheyAreRedone() async throws {
        let now = try Date("2026-07-06T12:00:00Z", strategy: .iso8601)
        let before = makeJPEG(color: .systemIndigo), after = makeJPEG(color: .systemMint)
        let (backend, _) = try await makePaidFamily(startingAt: now)
        func send(_ id: String, day: Double) async throws {
            let time = now.addingTimeInterval(day * 86_400)
            backend.nowProvider = { time }
            backend.switchUser(uid: "kid1")
            _ = try await backend.submit(
                submissionId: id, choreId: "c1", beforeCapturedAt: time.addingTimeInterval(-600), afterCapturedAt: time,
                expectedMinor: 5000, before: before, after: after
            )
        }
        // An hour after that day's chores were sent
        func sendBack(_ id: String, day: Double) async throws {
            backend.nowProvider = { now.addingTimeInterval(day * 86_400 + 3_600) }
            backend.switchUser(uid: "admin")
            _ = try await backend.review(submissionId: id, status: .rejected, revision: 0, rejectionReason: "Not yet")
        }
        func inView(day: Double) async throws -> [String] {
            backend.switchUser(uid: "kid1")
            let store = ChoresStore(backend: backend)
            await store.reloadSession()
            return store.sentBackChores(now: now.addingTimeInterval(day * 86_400 + 7_200)).map(\.id)
        }
        try await send("monday", day: 0)
        try await sendBack("monday", day: 0)
        var ids = try await inView(day: 0)
        XCTAssertEqual(ids, ["monday"])
        // Redone, even though it was on another day
        try await send("tuesday", day: 1)
        try await send("tuesday-again", day: 1)
        ids = try await inView(day: 1)
        XCTAssertEqual(ids, [])
        // The second one was sent before the first was sent back, so it didn't redo it
        try await sendBack("tuesday", day: 1)
        ids = try await inView(day: 7)
        XCTAssertEqual(ids, ["tuesday"])
        ids = try await inView(day: 9)
        XCTAssertEqual(ids, [])
        backend.switchUser(uid: "admin")
        _ = try await backend.archiveChore(choreId: "c1")
        ids = try await inView(day: 2)
        XCTAssertEqual(ids, [])
    }

    /// A new store also starts loading by itself, which must not replace this reload.
    @MainActor
    func testReloadReturnsOnceTheDataIsLoaded() async throws {
        let (backend, _) = try await makePaidFamily(startingAt: Date("2026-07-06T12:00:00Z", strategy: .iso8601))
        var notLoaded = 0
        for _ in 0..<300 {
            let store = ChoresStore(backend: backend)
            await store.reloadSession()
            if store.chores.isEmpty { notLoaded += 1 }
        }
        XCTAssertEqual(notLoaded, 0, "of 300 reloads returned without data")
    }

    func testOpenDaysAreNamedInTheFamilysTimeZone() throws {
        let household = Household(name: "Omera", currency: "USD", digits: 2, timeZone: "Pacific/Auckland", createdAt: .distantPast)
        // Thursday, Dec 24 in Auckland, but still Wednesday in UTC
        let now = try Date("2026-12-23T20:00:00Z", strategy: .iso8601)
        let days = [1, 3].map { now.addingTimeInterval(-$0 * 86_400) }
        XCTAssertEqual(household.dayNames(days, relativeTo: now), "Yesterday, Mon")
    }

    private func incidentDraft(
        _ id: String, accused: String = "kid1", affected: String? = "kid2", amount: Int = 2000,
        note: String? = "Took my bike", photo: Data? = nil, voice: Data? = nil, at date: Date
    ) -> IncidentDraft {
        IncidentDraft(id: id, accusedUid: accused, affectedUid: affected, category: .tookOrBroke, note: note, photo: photo,
                      voice: voice, voiceSeconds: 4, amountMinor: amount, occurredAt: date)
    }

    private func ledger(_ snapshot: HouseholdSnapshot, _ uid: String, now: Date) -> [String: RewardWeek] {
        Dictionary(uniqueKeysWithValues: RewardLedger.weeks(
            submissions: snapshot.submissions, payouts: snapshot.payouts, deductions: snapshot.deductions,
            adHocRewards: snapshot.adHocRewards, household: snapshot.household, now: now
        ).filter { $0.uid == uid }.map { ($0.week, $0) })
    }

    func testIncidentReportReviewMovesTheFinalAmountOnceAndUndoesBothSides() async throws {
        let now = try Date("2027-01-04T12:00:00Z", strategy: .iso8601)
        let week = "2027-01-03"
        let (backend, _) = try await makePaidFamily(startingAt: now)
        backend.addMember(uid: "kid2", displayName: "Maya")
        backend.addMember(uid: "kid3", displayName: "Sam")
        func assertRefused(_ reason: String, line: UInt = #line, _ work: () async throws -> Any) async {
            do { _ = try await work(); XCTFail("Expected refusal: \(reason)", line: line) } catch {
                XCTAssertTrue(error.localizedDescription.contains(reason), error.localizedDescription, line: line)
            }
        }
        let photo = makeJPEG(color: .systemRed)
        let voice = Data([0, 0, 0, 24]) + Data("ftypM4A ".utf8)

        // Members can only report what happened to them, about another member
        backend.switchUser(uid: "kid2")
        await assertRefused("happened to you") { try await backend.createIncident(self.incidentDraft("x", affected: "kid3", at: now)) }
        await assertRefused("two different") { try await backend.createIncident(self.incidentDraft("x", accused: "kid2", at: now)) }
        await assertRefused("isn’t an active member") { try await backend.createIncident(self.incidentDraft("x", accused: "admin", at: now)) }
        await assertRefused("Record it again") { try await backend.createIncident(self.incidentDraft("x", voice: Data("nope".utf8), at: now)) }

        // A report moves nothing yet. A retry is recognized, and a changed report under the same ID isn't lost silently
        let report = incidentDraft("i1", photo: photo, voice: voice, at: now)
        _ = try await backend.createIncident(report)
        let reported = try await backend.createIncident(report)
        XCTAssertEqual(reported.incidents.map(\.status), [.pending])
        XCTAssertTrue(reported.adHocRewards.isEmpty)
        await assertRefused("already saved") { try await backend.createIncident(self.incidentDraft("i1", amount: 9000, at: now)) }
        await assertRefused("Only a household admin") { try await backend.reviewIncident(incidentId: "i1", approvedMinor: 2000, comment: nil) }

        // Both members involved can open the proof, but not other members
        backend.switchUser(uid: "kid1")
        let evidence = try await backend.incidentEvidence(incidentId: "i1")
        XCTAssertEqual([evidence.photo, evidence.voice], [photo, voice])
        backend.switchUser(uid: "kid3")
        await assertRefused("cannot view") { try await backend.incidentEvidence(incidentId: "i1") }

        // The admin's amount counts, not the estimate, and it can't be decided twice
        backend.switchUser(uid: "admin")
        await assertRefused("greater than zero") { try await backend.reviewIncident(incidentId: "i1", approvedMinor: 0, comment: nil) }
        let approved = try await backend.reviewIncident(incidentId: "i1", approvedMinor: 1500, comment: "Give it back")
        XCTAssertEqual(ledger(approved, "kid1", now: now)[week]?.balanceMinor, -1500)
        XCTAssertEqual(ledger(approved, "kid2", now: now)[week]?.balanceMinor, 1500)
        XCTAssertEqual(approved.adHocRewards.compactMap(\.incidentId), ["i1", "i1"])
        await assertRefused("already approved") { try await backend.reviewIncident(incidentId: "i1", approvedMinor: nil, comment: nil) }

        // Undoing one side undoes the other
        let entry = try XCTUnwrap(approved.adHocRewards.first)
        let undone = try await backend.reverseAdHocReward(rewardId: entry.id, reason: "Mistake")
        XCTAssertEqual(undone.adHocRewards.filter(\.isReversed).count, 2)
        XCTAssertEqual(ledger(undone, "kid1", now: now)[week]?.balanceMinor, 0)
        XCTAssertEqual(ledger(undone, "kid2", now: now)[week]?.balanceMinor, 0)

        // What an admin records moves money right away, even for something that happened in an earlier week
        let recorded = try await backend.createIncident(incidentDraft("i2", amount: 700, at: now))
        XCTAssertEqual(recorded.incidents.first { $0.id == "i2" }?.status, .approved)
        XCTAssertEqual(ledger(recorded, "kid2", now: now)[week]?.balanceMinor, 700)

        // Rejecting moves nothing and follows the comment rule. Someone who left can't be charged
        backend.switchUser(uid: "kid2")
        _ = try await backend.createIncident(incidentDraft("i3", at: now))
        _ = try await backend.createIncident(incidentDraft("i4", accused: "kid3", at: now))
        backend.switchUser(uid: "admin")
        _ = try await backend.updateHouseholdRules([.requireRejectionComment(true)])
        await assertRefused("explaining the rejection") { try await backend.reviewIncident(incidentId: "i3", approvedMinor: nil, comment: " ") }
        let rejected = try await backend.reviewIncident(incidentId: "i3", approvedMinor: nil, comment: "Both of you did it")
        XCTAssertEqual(rejected.incidents.first { $0.id == "i3" }?.status, .rejected)
        XCTAssertEqual(rejected.adHocRewards.count, 4)
        _ = try await backend.removeMember(memberId: "kid3")
        await assertRefused("Sam isn’t an active member") { try await backend.reviewIncident(incidentId: "i4", approvedMinor: 100, comment: nil) }
        let afterRemoval = try await backend.refresh()
        XCTAssertEqual(afterRemoval.incidents.first { $0.id == "i4" }?.status, .pending)
    }

    func testDeductionWithNoRecipientCountsWhenItHappenedAndIsUndoneAlone() async throws {
        let first = try Date("2027-01-04T12:00:00Z", strategy: .iso8601), second = first.addingTimeInterval(7 * 86_400)
        let (backend, approve) = try await makePaidFamily(startingAt: first)
        let approved = try await approve("s1", first)
        backend.nowProvider = { second }

        // Only an admin can take money without giving it to someone
        backend.switchUser(uid: "kid1")
        do { _ = try await backend.createIncident(incidentDraft("x", affected: nil, at: first)); XCTFail("Expected refusal") } catch {}
        backend.switchUser(uid: "admin")

        // It works with one child, and counts in the week it happened so last week's pay can still be lowered
        let deducted = try await backend.createIncident(incidentDraft("i1", affected: nil, note: "Broke\nthe lamp", at: first))
        let entry = try XCTUnwrap(deducted.adHocRewards.first)
        XCTAssertEqual(deducted.adHocRewards.count, 1)
        XCTAssertEqual([entry.week, entry.reason, entry.incidentId], ["2027-01-03", "Took or broke something · Broke the lamp", "i1"])
        XCTAssertFalse(entry.isTransfer)
        XCTAssertEqual(ledger(deducted, "kid1", now: second)["2027-01-03"]?.approvedMinor, 3000)

        // The member and other admins each hear about it once
        func snapshot(_ uid: String, role: String, _ from: HouseholdSnapshot) -> HouseholdSnapshot {
            HouseholdSnapshot(uid: uid, household: from.household, member: Member(id: uid, displayName: uid, role: role), isOwner: false,
                              members: from.members, chores: from.chores, submissions: from.submissions, payouts: from.payouts,
                              adHocRewards: from.adHocRewards, incidents: from.incidents)
        }
        let amount = deducted.household.money(2000)
        for (uid, role, title) in [("kid1", "member", "Reward deduction: -\(amount)"), ("mom", "admin", "\(amount) deducted from Omar")] {
            let events = HouseholdChangeDetector.detect(previous: snapshot(uid, role: role, approved), current: snapshot(uid, role: role, deducted))
            XCTAssertEqual(events.map(\.title), [title])
        }

        let undone = try await backend.reverseAdHocReward(rewardId: entry.id, reason: nil)
        XCTAssertEqual(undone.adHocRewards.map(\.isReversed), [true])
        XCTAssertEqual(ledger(undone, "kid1", now: second)["2027-01-03"]?.approvedMinor, 5000)

        // A paid week can't be changed, and a refused deduction leaves nothing behind
        _ = try await backend.oneStepPay(uid: "kid1", week: "2027-01-03", expectedMinor: 5000)
        do { _ = try await backend.createIncident(incidentDraft("i2", affected: nil, at: first)); XCTFail("Expected refusal") } catch {}
        let afterRefusal = try await backend.refresh()
        XCTAssertEqual(afterRefusal.incidents.map(\.id), ["i1"])
    }

    func testBonusPaidByAnotherMemberMovesMoneyAndIsNotAMisbehavior() async throws {
        let now = try Date("2027-01-04T12:00:00Z", strategy: .iso8601), week = "2027-01-03"
        let (backend, _) = try await makePaidFamily(startingAt: now)
        backend.addMember(uid: "kid2", displayName: "Maya")
        func bonus(_ id: String, from payer: String, to member: String?) -> IncidentDraft {
            IncidentDraft(id: id, accusedUid: payer, affectedUid: member, category: .bonus, note: "Helped with homework", photo: nil,
                          voice: nil, voiceSeconds: 0, amountMinor: 500, occurredAt: now)
        }
        // A member can't take a bonus from someone else, and one the family pays isn't a transfer
        backend.switchUser(uid: "kid2")
        do { _ = try await backend.createIncident(bonus("x", from: "kid1", to: "kid2")); XCTFail("Expected refusal") } catch {}
        backend.switchUser(uid: "admin")
        do { _ = try await backend.createIncident(bonus("x", from: "kid1", to: nil)); XCTFail("Expected refusal") } catch {}

        let before = try await backend.refresh()
        let given = try await backend.createIncident(bonus("b1", from: "kid1", to: "kid2"))
        XCTAssertEqual(ledger(given, "kid1", now: now)[week]?.balanceMinor, -500)
        XCTAssertEqual(ledger(given, "kid2", now: now)[week]?.balanceMinor, 500)
        XCTAssertEqual(Set(given.adHocRewards.map(\.reason)), ["Helped with homework · to Maya", "Helped with homework · from Omar"])

        func asMember(_ snapshot: HouseholdSnapshot) -> HouseholdSnapshot {
            HouseholdSnapshot(uid: "kid2", household: snapshot.household, member: Member(id: "kid2", displayName: "Maya", role: "member"),
                              isOwner: false, members: snapshot.members, chores: snapshot.chores, submissions: [], payouts: [],
                              adHocRewards: snapshot.adHocRewards, incidents: snapshot.incidents)
        }
        let events = HouseholdChangeDetector.detect(previous: asMember(before), current: asMember(given))
        XCTAssertEqual(events.map(\.body), ["Helped with homework"])

        let undone = try await backend.reverseAdHocReward(rewardId: try XCTUnwrap(given.adHocRewards.first).id, reason: nil)
        XCTAssertEqual(undone.adHocRewards.filter(\.isReversed).count, 2)
        // Undone before Maya's phone synced, so it's never announced as money she got
        let late = HouseholdChangeDetector.detect(previous: asMember(before), current: asMember(undone))
        XCTAssertEqual(late.map(\.title), ["Bonus or deduction reversed"])
    }

    func testDebtCarriesIntoLaterWeeksAndEvensOutWhenAnOlderWeekChanges() async throws {
        let first = try Date("2027-01-04T12:00:00Z", strategy: .iso8601)
        let second = first.addingTimeInterval(7 * 86_400), third = second.addingTimeInterval(7 * 86_400)
        let fourth = third.addingTimeInterval(7 * 86_400)
        let (backend, approve) = try await makePaidFamily(startingAt: first)

        // Owing 3000 with nothing else recorded stays in view in the next week
        _ = try await approve("s1", first)
        let owing = try await backend.addDeduction(deductionId: "d1", uid: "kid1", reason: "Broke it", amountMinor: 8000, occurredAt: first)
        XCTAssertEqual(ledger(owing, "kid1", now: first)["2027-01-03"]?.balanceMinor, -3000)
        let quiet = ledger(owing, "kid1", now: second)
        XCTAssertEqual(quiet["2027-01-10"]?.balanceMinor, -3000)
        XCTAssertEqual(quiet["2027-01-03"]?.approvedMinor, 0)
        let debt = RewardSummary(weeks: Array(quiet.values), currentWeek: "2027-01-10")
        XCTAssertEqual([debt.debtMinor, debt.owedMinor, debt.totalMinor], [3000, 0, -3000])

        // It comes out of what's earned next, and only the rest can be paid
        backend.nowProvider = { second }
        _ = try await approve("s2", second)
        backend.nowProvider = { third }
        do {
            _ = try await backend.oneStepPay(uid: "kid1", week: "2027-01-10", expectedMinor: 5000)
            XCTFail("Expected the debt to be taken off first")
        } catch {}
        let paid = try await backend.oneStepPay(uid: "kid1", week: "2027-01-10", expectedMinor: 2000)
        XCTAssertNil(ledger(paid, "kid1", now: third)["2027-01-17"])

        // Forgiving the old deduction later gives back both what that week earned and what was taken from the next one
        let forgiven = try await backend.removeDeduction(deductionId: "d1")
        let evened = ledger(forgiven, "kid1", now: third)
        XCTAssertEqual(evened["2027-01-03"]?.approvedMinor, 5000)
        XCTAssertEqual(evened["2027-01-17"]?.approvedMinor, 3000)
        XCTAssertEqual(RewardSummary(weeks: Array(evened.values), currentWeek: "2027-01-17").totalMinor, 10000)

        // A week locked before an older one changed is still paid as locked, and the difference moves on
        let locked = RewardPayout(id: "2027-01-10_kid1", uid: "kid1", week: "2027-01-10", state: "prepared", payoutId: "x",
                                  lockedMinor: 2000, paidAt: nil, paidMinor: nil)
        let whileLocked = Dictionary(uniqueKeysWithValues: RewardLedger.weeks(
            submissions: forgiven.submissions, payouts: [locked], household: forgiven.household, now: third
        ).map { ($0.week, $0) })
        XCTAssertEqual(whileLocked["2027-01-10"]?.approvedMinor, 2000)
        XCTAssertEqual(whileLocked["2027-01-10"]?.hasBalanceMismatch, false)
        XCTAssertEqual(whileLocked["2027-01-17"]?.approvedMinor, 3000)

        // Money already paid mid-week that's no longer earned is owed too
        _ = try await approve("s3", third)
        _ = try await backend.recordEarlyPayment(EarlyPayment(
            id: "p1", uid: "kid1", week: "2027-01-17", amountMinor: 8000, alreadyPaidMinor: 0, leftMinor: 8000, method: nil
        ))
        let overpaid = try await backend.addDeduction(deductionId: "d2", uid: "kid1", reason: "Messy", amountMinor: 1000, occurredAt: third)
        XCTAssertEqual(ledger(overpaid, "kid1", now: third)["2027-01-17"]?.balanceMinor, -1000)
        XCTAssertEqual(ledger(overpaid, "kid1", now: fourth)["2027-01-24"]?.balanceMinor, -1000)
    }

    func testIncidentsNotifyEveryoneInvolvedOnceAndOlderCachesStillLoad() throws {
        let household = Household(name: "Omera", currency: "EGP", digits: 2, timeZone: "UTC", createdAt: .distantPast, adminUid: "admin")
        let members = [
            Member(id: "admin", displayName: "Dad", role: "admin"), Member(id: "mom", displayName: "Mom", role: "admin"),
            Member(id: "kid1", displayName: "Omar", role: "member"), Member(id: "kid2", displayName: "Maya", role: "member"),
            Member(id: "kid3", displayName: "Sam", role: "member"),
        ]
        let now = Date()
        func snapshot(_ uid: String, _ incidents: [Incident], _ rewards: [AdHocReward] = []) -> HouseholdSnapshot {
            HouseholdSnapshot(uid: uid, household: household, member: members.first { $0.id == uid }!, isOwner: uid == "admin",
                              members: members, chores: [], submissions: [], payouts: [], adHocRewards: rewards, incidents: incidents)
        }
        func titles(_ uid: String, from old: HouseholdSnapshot, to new: HouseholdSnapshot) -> [String] {
            HouseholdChangeDetector.detect(previous: old, current: new).map(\.title)
        }
        let pending = try incidentDraft("i1", at: now).incident(by: "kid2", household: household, members: members, now: now)
        let approved = try pending.reviewed(approvedMinor: 1500, comment: nil, by: "mom", household: household, now: now)
        let transfer = try approved.transfer(members: members, household: household)

        for (uid, sent) in [("admin", ["Maya reported Omar"]), ("kid1", ["Maya reported you"]), ("kid2", []), ("kid3", [])] {
            XCTAssertEqual(titles(uid, from: snapshot(uid, []), to: snapshot(uid, [pending])), sent)
        }
        let amount = household.money(1500)
        for (uid, sent) in [
            ("admin", ["\(amount) moved from Omar to Maya"]), ("mom", []), ("kid1", ["\(amount) went to Maya"]),
            ("kid2", ["You got \(amount) from Omar"]), ("kid3", []),
        ] {
            XCTAssertEqual(titles(uid, from: snapshot(uid, [pending]), to: snapshot(uid, [approved], transfer)), sent)
        }
        let undone = transfer.map { $0.reversed(by: "mom", reason: nil, at: now) }
        for (uid, count) in [("admin", 1), ("kid1", 1), ("kid2", 1), ("kid3", 0)] {
            XCTAssertEqual(titles(uid, from: snapshot(uid, [approved], transfer), to: snapshot(uid, [approved], undone)).count, count)
        }

        let undo = HouseholdChangeDetector.detect(
            previous: snapshot("kid1", [approved], transfer), current: snapshot("kid1", [approved], undone)
        )
        let route = AppNotificationRoute.incident(id: "i1")
        XCTAssertEqual(undo.map(\.route), [route])
        XCTAssertEqual(AppNotificationRoute.parse(userInfo: route.userInfo(householdKey: "h"), identifier: "x")?.route, route)

        var cached = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot("kid1", [approved]))) as? [String: Any])
        XCTAssertEqual(try JSONDecoder().decode(HouseholdSnapshot.self, from: JSONSerialization.data(withJSONObject: cached)).incidents, [approved])
        cached["incidents"] = nil
        XCTAssertEqual(try JSONDecoder().decode(HouseholdSnapshot.self, from: JSONSerialization.data(withJSONObject: cached)).incidents, [])
    }

    func testMidWeekPaymentsNotifyAsPaymentsAndOlderCachesStillLoad() throws {
        let household = Household(id: "h1", name: "Omera", currency: "EGP", digits: 2, timeZone: "UTC", createdAt: .distantPast, adminUid: "dad")
        let people = [
            Member(id: "dad", displayName: "Dad", role: "admin"),
            Member(id: "mom", displayName: "Mom", role: "admin"),
            Member(id: "kid", displayName: "Omar", role: "member"),
        ]
        let payment = RewardDeduction(
            id: "p1", uid: "kid", reason: RewardDeduction.paymentReason(.instapay), amountMinor: 4000, occurredAt: .now,
            week: "2026-12-20", createdByUid: "dad", isPayment: true, paymentMethod: .instapay
        )
        func events(for index: Int, from before: [RewardDeduction], to after: [RewardDeduction], payouts: [RewardPayout] = []) -> [String] {
            func snapshot(_ deductions: [RewardDeduction], _ payouts: [RewardPayout]) -> HouseholdSnapshot {
                HouseholdSnapshot(
                    uid: people[index].id, household: household, member: people[index], isOwner: index == 0,
                    members: people, chores: [], submissions: [], payouts: payouts, deductions: deductions
                )
            }
            return HouseholdChangeDetector.detect(previous: snapshot(before, []), current: snapshot(after, payouts))
                .map { "\($0.title) | \($0.body)" }
        }
        let amount = household.money(4000)
        let recorded = try XCTUnwrap(events(for: 2, from: [], to: [payment]).first)
        XCTAssertTrue(recorded.hasPrefix("Reward paid: \(amount) | Paid early via InstaPay"), recorded)
        XCTAssertTrue(recorded.contains("still open"), recorded)
        XCTAssertEqual(events(for: 2, from: [payment], to: []).first?.hasPrefix("Payment undone: \(amount)"), true)
        XCTAssertEqual(events(for: 1, from: [], to: [payment]).first?.hasPrefix("Dad paid Omar \(amount)"), true)
        XCTAssertEqual(events(for: 0, from: [], to: [payment]), [])

        // Closing a week that was already fully paid never announces a payment of zero
        let closed = RewardPayout(
            id: "2026-12-20_kid", uid: "kid", week: "2026-12-20", state: "paid", payoutId: "x",
            lockedMinor: 0, paidAt: .now, paidMinor: 0, paidByUid: "dad"
        )
        XCTAssertEqual(events(for: 2, from: [payment], to: [payment], payouts: [closed]).first?.hasPrefix("Week closed"), true)

        // Deductions saved before mid-week payments existed stay deductions
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(payment)) as? [String: Any])
        json["isPayment"] = nil
        json["paymentMethod"] = nil
        let older = try JSONDecoder().decode(RewardDeduction.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertFalse(older.isPayment)
        XCTAssertEqual(older.amountMinor, 4000)
    }

    /// An admin and one member with a 50.00 chore, plus a helper that submits and approves it for a given day.
    private func makePaidFamily(
        startingAt start: Date
    ) async throws -> (LocalBackend, (_ id: String, _ day: Date) async throws -> HouseholdSnapshot) {
        let before = makeJPEG(color: .systemIndigo), after = makeJPEG(color: .systemMint)
        let backend = LocalBackend(uid: "admin")
        backend.nowProvider = { start }
        _ = try await backend.createHousehold(displayName: "Admin", name: "Omera", currency: "EGP", timeZone: "UTC")
        backend.addMember(uid: "kid1", displayName: "Omar")
        _ = try await backend.saveChore(
            choreId: "c1", isNew: true, title: "Dishes", amountMinor: 5000, details: nil, dailyLimit: nil, dailyLimitScope: .perMember
        )
        return (backend, { id, day in
            backend.switchUser(uid: "kid1")
            _ = try await backend.submit(
                submissionId: id, choreId: "c1", beforeCapturedAt: day.addingTimeInterval(-600), afterCapturedAt: day,
                expectedMinor: 5000, before: before, after: after
            )
            backend.switchUser(uid: "admin")
            return try await backend.review(submissionId: id, status: .approved, revision: 0, rejectionReason: nil)
        })
    }

    func testInstaPayAndTeldaPayoutParsingAndSecurity() throws {
        // Multi-line share sheet text from InstaPay mobile app
        let rawShare = """
        https://ipn.eg/S/Omar.Ali/instapay/2DcFGv
        Click the link to send money to
        omar.ali@instapay
        Powered by InstaPay
        """
        let instaLink = try PayoutInputParser.parse(method: .instapay, rawDestination: rawShare)
        XCTAssertEqual(instaLink.destination, "https://ipn.eg/S/Omar.Ali/instapay/2DcFGv")
        XCTAssertEqual(instaLink.label, "omar.ali@instapay")

        // Plain IPA fallback
        let instaIPA = try PayoutInputParser.parse(method: .instapay, rawDestination: "  Alice@InstaPay ")
        XCTAssertEqual(instaIPA.destination, "alice@instapay")
        XCTAssertNil(instaIPA.label)

        // Phishing / insecure / conflicting URLs rejected
        XCTAssertThrowsError(try PayoutInputParser.parse(method: .instapay, rawDestination: "http://ipn.eg/S/alice/instapay/2DcFGv"))
        XCTAssertThrowsError(try PayoutInputParser.parse(method: .instapay, rawDestination: "https://ipn.eg.evil.com/S/alice/instapay/2DcFGv"))
        XCTAssertThrowsError(try PayoutInputParser.parse(method: .instapay, rawDestination: "https://ipn.eg@evil.com/S/alice/instapay/2DcFGv"))
        XCTAssertThrowsError(try PayoutInputParser.parse(method: .instapay, rawDestination: "https://ipn.eg:8443/S/alice/instapay/2DcFGv"))
        XCTAssertThrowsError(try PayoutInputParser.parse(method: .instapay, rawDestination: "https://evil.com/pay"))
        XCTAssertThrowsError(try PayoutInputParser.parse(method: .instapay, rawDestination: "https://ipn.eg/S/alice/instapay/2DcFGv\nbob@instapay"))

        // The link in an InstaPay QR code carries a signature that has to survive untouched, with nothing added to it
        let qr = "https://ipn.eg/C/Q/Omar.Ali/instapay?ISIGN=CzdxuQ9z5WXzjznxt4ttXVtnganfI3XVQ79J4Yc7/c2rl5GZr9MFRZPvWdFX6409+8ehiX+DlbXjH2nBJ5sdrUv3sXlPMyUlM095sfc="
        let qrLink = try PayoutInputParser.parse(method: .instapay, rawDestination: qr)
        XCTAssertEqual(qrLink.destination, qr)
        XCTAssertEqual(qrLink.label, "omar.ali@instapay")
        for altered in [
            "https://ipn.eg/C/Q/omar/instapay", "https://ipn.eg/C/Q/omar/instapay?ISIGN=",
            "https://ipn.eg/C/Q/omar/instapay?ISIGN=abc&AMOUNT=500", "https://ipn.eg.evil.com/C/Q/omar/instapay?ISIGN=abc",
            "https://ipn.eg/C/Q/omar/instapay?ISIGN=abc%", "https://ipn.eg/C//Q/omar/instapay?ISIGN=abc",
            "https://ipn.eg/C/Q/%256Fmar/instapay?ISIGN=abc",
        ] {
            XCTAssertThrowsError(try PayoutInputParser.parse(method: .instapay, rawDestination: altered), altered)
        }

        // Explicit default HTTPS port :443 normalizes cleanly
        let instaPort443 = try PayoutInputParser.parse(method: .instapay, rawDestination: "https://ipn.eg:443/S/alice/instapay/2DcFGv")
        XCTAssertEqual(instaPort443.destination, "https://ipn.eg/S/alice/instapay/2DcFGv")
        XCTAssertEqual(instaPort443.label, "alice@instapay")

        // Telda Universal Links, trailing-period handle preservation, @handle, and Arabic-Indic Egyptian digits
        let teldaLink = try PayoutInputParser.parse(method: .telda, rawDestination: "https://telda.me:443/omar_eg")
        XCTAssertEqual(teldaLink.destination, "https://telda.me/omar_eg")
        XCTAssertEqual(teldaLink.label, "@omar_eg")

        let teldaTrailingDot = try PayoutInputParser.parse(method: .telda, rawDestination: "https://telda.me/omar.")
        XCTAssertEqual(teldaTrailingDot.destination, "https://telda.me/omar.")
        XCTAssertEqual(teldaTrailingDot.label, "@omar.")

        let teldaShortLink = try PayoutInputParser.parse(method: .telda, rawDestination: "https://links.telda.app/abc123")
        XCTAssertEqual(teldaShortLink.destination, "https://links.telda.app/abc123")

        let teldaHandle = try PayoutInputParser.parse(method: .telda, rawDestination: "omar.eg")
        XCTAssertEqual(teldaHandle.destination, "@omar.eg")

        let teldaPhone = try PayoutInputParser.parse(method: .telda, rawDestination: "+20 101 234 5678")
        XCTAssertEqual(teldaPhone.destination, "+201012345678")

        let arabicIndicWallet = try PayoutInputParser.parse(method: .mobileWallet, rawDestination: "٠١٠١٢٣٤٥٦٧٨", rawLabel: "Vodafone Cash")
        XCTAssertEqual(arabicIndicWallet.destination, "01012345678")
        XCTAssertEqual(arabicIndicWallet.label, "Vodafone Cash")

        let arabicIndicTelda = try PayoutInputParser.parse(method: .telda, rawDestination: "+٢٠ ١٠١ ٢٣٤ ٥٦٧٨")
        XCTAssertEqual(arabicIndicTelda.destination, "+201012345678")
        XCTAssertThrowsError(try PayoutInputParser.parse(method: .mobileWallet, rawDestination: "0101234567²"))

        // Non-profile / reserved provider routes rejected
        XCTAssertThrowsError(try PayoutInputParser.parse(method: .venmo, rawDestination: "https://venmo.com/about"))
        XCTAssertThrowsError(try PayoutInputParser.parse(method: .venmo, rawDestination: "https://venmo.com/legal/us-user-agreement"))
        XCTAssertThrowsError(try PayoutInputParser.parse(method: .cashApp, rawDestination: "https://cash.app/help"))
        XCTAssertThrowsError(try PayoutInputParser.parse(method: .payPal, rawDestination: "https://paypal.me/signin"))
        XCTAssertThrowsError(try PayoutInputParser.parse(method: .telda, rawDestination: "https://telda.me.evil.com/omar"))
        XCTAssertThrowsError(try PayoutInputParser.parse(method: .customLink, rawDestination: "javascript:alert(1)"))
        XCTAssertThrowsError(try PayoutInputParser.parse(method: .customLink, rawDestination: "http://revolut.me/omar"))
    }

    func testInstaPayAcceptsCardAndMobileNumbersAndKeepsCardsPrivate() throws {
        func instapay(_ raw: String) throws -> String? {
            try PayoutInputParser.parse(method: .instapay, rawDestination: raw).destination
        }
        // Cards: typed with spaces, dashes, or Arabic digits, and checked for typos
        let card = "4111111111111111"
        for typed in ["4111 1111 1111 1111", "4111-1111-1111-1111", "٤١١١ ١١١١ ١١١١ ١١١١"] {
            XCTAssertEqual(try instapay(typed), card, typed)
        }
        for wrong in ["4111 1111 1111 1112", "4111 1111 1111 111", "0000 0000 0000 0000", "4111 1111 1111 1111 123"] {
            XCTAssertThrowsError(try instapay(wrong), wrong)
        }

        // Mobile numbers: every way a contact card stores them, including the invisible marks iOS adds
        for saved in [
            "010 1234 5678", "+20 10 1234 5678", "0020 10 12345678", "+20 010 1234 5678", "٠١٠١٢٣٤٥٦٧٨",
            "\u{202A}+20 10 1234 5678\u{202C}", "\u{2066}010\u{2011}1234\u{2011}5678\u{2069}", "(010)\u{00A0}1234-5678",
        ] {
            XCTAssertEqual(try instapay(saved), "01012345678", saved)
            XCTAssertEqual(try PayoutInputParser.parse(method: .mobileWallet, rawDestination: saved).destination, "01012345678", saved)
        }
        for wrong in ["+1 555 123 4567", "02 2345 6789", "013 1234 5678", "010 1234 567"] {
            XCTAssertThrowsError(try instapay(wrong), wrong)
        }

        // Links that name a person open InstaPay on them, exactly as InstaPay wrote them
        let egyptHouse = Household(name: "Omera", currency: "EGP", digits: 2, timeZone: "Africa/Cairo", createdAt: .distantPast)
        func plan(_ destination: String) -> PayoutLaunchPlan {
            PayoutActionBuilder.launchPlan(
                config: MemberPayoutConfig(method: .instapay, destination: destination, label: nil),
                amountMinor: 15000, household: egyptHouse, weekKey: "2026-12-13", memberName: "Omar"
            )
        }
        for link in [
            "https://ipn.eg/S/omar/instapay/2DcFGv", "https://ipn.eg/C/Q/omar/instapay?ISIGN=MEQCIA+b/c9Qzw==",
            "https://ipn.eg/C/Q/omar/instapay?ISIGN=MEQCIA%2Bb%2Fc9Qzw%3D%3D",
        ] {
            XCTAssertEqual(plan(link).launchURL?.absoluteString, link)
            XCTAssertNil(plan(link).appStoreID)
        }

        // The full card number is only shown where it's needed to pay, and is what gets copied
        let summary = MemberPayoutConfig(method: .instapay, destination: card, label: nil).summaryText
        XCTAssertEqual(summary, "InstaPay · Card ending in 1111")
        let cardPlan = plan(card)
        XCTAssertEqual(cardPlan.recipientToCopyOnLaunch, card)
        XCTAssertEqual(cardPlan.copyItems.first?.displayValue, "4111 1111 1111 1111")
        XCTAssertFalse(cardPlan.guidance.contains(card))
        for destination in [card, "01012345678", "omar@instapay"] {
            XCTAssertEqual(plan(destination).recipientToCopyOnLaunch, destination)
            // InstaPay rejects any link that doesn't name a person, so none is opened
            XCTAssertNil(plan(destination).launchURL)
            XCTAssertEqual(plan(destination).appStoreID, "1592108795")
        }

        // Card numbers never reach the offline copy on disk. Other payout details do.
        let link = "https://ipn.eg/S/omar/instapay/2DcFGv"
        let me = Member(id: "cache-test", displayName: "Dad", role: "admin", payoutMethod: .instapay, payoutDestination: card)
        let kid = Member(id: "kid", displayName: "Omar", role: "member", payoutMethod: .instapay, payoutDestination: link, payoutLabel: "omar@instapay")
        HouseholdCacheStore.shared.save(snapshot: HouseholdSnapshot(
            uid: me.id, household: egyptHouse, member: me, isOwner: true, members: [me, kid], chores: [], submissions: [], payouts: []
        ), syncedAt: .now)
        defer { HouseholdCacheStore.shared.remove(uid: me.id) }
        let cached = try XCTUnwrap(HouseholdCacheStore.shared.load(uid: me.id)?.snapshot)
        XCTAssertNil(cached.member.payoutDestination)
        let waiting = try XCTUnwrap(cached.member.payoutConfig)
        XCTAssertEqual(waiting.summaryText, summary)
        let waitingPlan = PayoutActionBuilder.launchPlan(
            config: waiting, amountMinor: 15000, household: egyptHouse, weekKey: "2026-12-13", memberName: "Omar"
        )
        XCTAssertEqual(waitingPlan.blockingWarning, "Waiting to sync the card number.")
        XCTAssertNil(waitingPlan.launchURL)
        XCTAssertEqual(cached.members.map(\.payoutDestination), [nil, link])
        XCTAssertEqual(cached.members.map(\.payoutMethod), [.instapay, .instapay])
    }

    func testCurrencyAwareOrderingAndLaunchPlanGeneration() throws {
        XCTAssertEqual(
            PayoutMethodKind.primaryMethods(for: "EGP"),
            [.instapay, .telda, .mobileWallet, .cash]
        )
        XCTAssertEqual(
            PayoutMethodKind.primaryMethods(for: "USD"),
            [.appleCash, .venmo, .cashApp, .payPal, .cash, .customLink]
        )
        XCTAssertEqual(
            Set(PayoutMethodKind.ordered(for: "EGP")),
            Set(PayoutMethodKind.allCases)
        )

        // Exact integer-math formatting across 0, 2, 3 decimal currencies
        XCTAssertEqual(PayoutActionBuilder.exactDecimalAmount(minor: 15000, digits: 2), "150.00")
        XCTAssertEqual(PayoutActionBuilder.clipboardAmount(minor: 15000, digits: 2), "150")
        XCTAssertEqual(PayoutActionBuilder.clipboardAmount(minor: 15050, digits: 2), "150.50")
        XCTAssertEqual(PayoutActionBuilder.exactDecimalAmount(minor: 2005, digits: 3), "2.005")
        XCTAssertEqual(PayoutActionBuilder.exactDecimalAmount(minor: 500, digits: 0), "500")

        let egyptHouse = Household(name: "Omera", currency: "EGP", digits: 2, timeZone: "Africa/Cairo", createdAt: .distantPast)
        let instaPlan = PayoutActionBuilder.launchPlan(
            config: MemberPayoutConfig(method: .instapay, destination: "https://ipn.eg/S/omar/instapay/2DcFGv", label: "omar@instapay"),
            amountMinor: 15000,
            household: egyptHouse,
            weekKey: "2026-12-13",
            memberName: "Omar"
        )
        XCTAssertEqual(instaPlan.launchURL?.absoluteString, "https://ipn.eg/S/omar/instapay/2DcFGv")
        XCTAssertNil(instaPlan.appStoreID)
        XCTAssertTrue(instaPlan.autoCopyAmountOnLaunch)
        XCTAssertEqual(instaPlan.clipboardAmount, "150")

        let teldaHandlePlan = PayoutActionBuilder.launchPlan(
            config: MemberPayoutConfig(method: .telda, destination: "@omar", label: nil),
            amountMinor: 7550,
            household: egyptHouse,
            weekKey: "2026-12-13",
            memberName: "Omar"
        )
        XCTAssertEqual(teldaHandlePlan.launchURL?.absoluteString, "https://telda.me/")
        XCTAssertEqual(teldaHandlePlan.clipboardAmount, "75.50")

        let usHouse = Household(name: "Family", currency: "USD", digits: 2, timeZone: "America/Los_Angeles", createdAt: .distantPast)
        let venmoPlan = PayoutActionBuilder.launchPlan(
            config: MemberPayoutConfig(method: .venmo, destination: "alex_k", label: nil),
            amountMinor: 1250,
            household: usHouse,
            weekKey: "2026-12-13",
            memberName: "Alex"
        )
        let venmoURL = try XCTUnwrap(venmoPlan.launchURL)
        XCTAssertEqual(venmoURL.host, "venmo.com")
        XCTAssertEqual(venmoURL.path, "/alex_k")
        XCTAssertTrue(venmoURL.absoluteString.contains("txn=pay"))
        XCTAssertTrue(venmoURL.absoluteString.contains("amount=12.50"))

        let cashAppPlan = PayoutActionBuilder.launchPlan(
            config: MemberPayoutConfig(method: .cashApp, destination: "alexk", label: nil),
            amountMinor: 1250,
            household: usHouse,
            weekKey: "2026-12-13",
            memberName: "Alex"
        )
        XCTAssertEqual(cashAppPlan.launchURL?.absoluteString, "https://cash.app/$alexk/12.50")

        let paypalPlan = PayoutActionBuilder.launchPlan(
            config: MemberPayoutConfig(method: .payPal, destination: "alexk", label: nil),
            amountMinor: 1250,
            household: usHouse,
            weekKey: "2026-12-13",
            memberName: "Alex"
        )
        XCTAssertEqual(paypalPlan.launchURL?.absoluteString, "https://paypal.me/alexk/12.50USD")

        let appleCashPlan = PayoutActionBuilder.launchPlan(
            config: MemberPayoutConfig(method: .appleCash, destination: "+15551234567", label: nil),
            amountMinor: 1250,
            household: usHouse,
            weekKey: "2026-12-13",
            memberName: "Alex"
        )
        XCTAssertTrue(appleCashPlan.usesMessagesCompose)
        XCTAssertEqual(appleCashPlan.messageRecipient, "+15551234567")
        XCTAssertTrue(appleCashPlan.messageBody?.contains("OzO Chores") == true)

        // Currency mismatch fails closed (e.g., EGP household cannot prefill USD Venmo; USD cannot launch EGP InstaPay)
        let mismatchVenmo = PayoutActionBuilder.launchPlan(
            config: MemberPayoutConfig(method: .venmo, destination: "alex_k", label: nil),
            amountMinor: 15000,
            household: egyptHouse,
            weekKey: "2026-12-13",
            memberName: "Alex"
        )
        XCTAssertNil(mismatchVenmo.launchURL)
        XCTAssertNotNil(mismatchVenmo.blockingWarning)

        let mismatchInstaPay = PayoutActionBuilder.launchPlan(
            config: MemberPayoutConfig(method: .instapay, destination: "https://ipn.eg/S/omar/instapay/2DcFGv", label: "omar@instapay"),
            amountMinor: 1500,
            household: usHouse,
            weekKey: "2026-12-13",
            memberName: "Omar"
        )
        XCTAssertNil(mismatchInstaPay.launchURL)
        XCTAssertNotNil(mismatchInstaPay.blockingWarning)

        // Tampered synced CloudKit destinations fail closed at launch time
        let tamperedCustom = PayoutActionBuilder.launchPlan(
            config: MemberPayoutConfig(method: .customLink, destination: "javascript:alert(1)", label: "Bank"),
            amountMinor: 1500,
            household: usHouse,
            weekKey: "2026-12-13",
            memberName: "Alex"
        )
        XCTAssertNil(tamperedCustom.launchURL)
        XCTAssertNotNil(tamperedCustom.blockingWarning)
        XCTAssertTrue(tamperedCustom.copyItems.isEmpty)

        let tamperedInstaPay = PayoutActionBuilder.launchPlan(
            config: MemberPayoutConfig(method: .instapay, destination: "https://ipn.eg/bad/route", label: nil),
            amountMinor: 15000,
            household: egyptHouse,
            weekKey: "2026-12-13",
            memberName: "Omar"
        )
        XCTAssertNil(tamperedInstaPay.launchURL)
        XCTAssertNotNil(tamperedInstaPay.blockingWarning)

        // Long valid InstaPay (35+ char handle -> 44+ char derived IPA label) and Telda (40 char handle -> 41 char label) succeed end-to-end
        let longInstaHandle = String(repeating: "a", count: 35)
        let parsedLongInsta = try PayoutInputParser.parse(
            method: .instapay,
            rawDestination: "https://ipn.eg/S/\(longInstaHandle)/instapay/AbC123"
        )
        let longInstaPlan = PayoutActionBuilder.launchPlan(
            config: MemberPayoutConfig(method: .instapay, destination: parsedLongInsta.destination, label: parsedLongInsta.label),
            amountMinor: 15000,
            household: egyptHouse,
            weekKey: "2026-12-13",
            memberName: "Omar"
        )
        XCTAssertNil(longInstaPlan.blockingWarning)
        XCTAssertEqual(longInstaPlan.launchURL?.absoluteString, "https://ipn.eg/S/\(longInstaHandle)/instapay/AbC123")

        let longTeldaHandle = String(repeating: "b", count: 40)
        let parsedLongTelda = try PayoutInputParser.parse(
            method: .telda,
            rawDestination: "https://telda.me/\(longTeldaHandle)"
        )
        let longTeldaPlan = PayoutActionBuilder.launchPlan(
            config: MemberPayoutConfig(method: .telda, destination: parsedLongTelda.destination, label: parsedLongTelda.label),
            amountMinor: 15000,
            household: egyptHouse,
            weekKey: "2026-12-13",
            memberName: "Omar"
        )
        XCTAssertNil(longTeldaPlan.blockingWarning)
        XCTAssertEqual(longTeldaPlan.launchURL?.absoluteString, "https://telda.me/\(longTeldaHandle)")
    }

    func testPayoutMethodAuthorizationPersistenceAndBackwardsCompatibleDecoding() async throws {
        let before = makeJPEG(color: .systemOrange)
        let after = makeJPEG(color: .systemBlue)
        let backend = LocalBackend(uid: "admin")
        let week1Day = try Date("2026-04-06T12:00:00Z", strategy: .iso8601)
        let week2Day = try Date("2026-04-14T12:00:00Z", strategy: .iso8601)
        backend.nowProvider = { week1Day }

        _ = try await backend.createHousehold(displayName: "Admin", name: "Omera", currency: "EGP", timeZone: "Africa/Cairo")
        backend.addMember(uid: "kid1", displayName: "Omar")
        backend.addMember(uid: "kid2", displayName: "Ziad")
        _ = try await backend.saveChore(
            choreId: "c1", isNew: true, title: "Tidy Room", amountMinor: 10000,
            details: nil, dailyLimit: nil, dailyLimitScope: .perMember
        )

        // Member can update their own payout method
        backend.switchUser(uid: "kid1")
        let selfUpdated = try await backend.updateMemberPayout(
            memberId: "kid1",
            method: .instapay,
            destination: "https://ipn.eg/S/omar/instapay/ABC999\nomar@instapay",
            label: nil
        )
        let omar = try XCTUnwrap(selfUpdated.members.first { $0.id == "kid1" })
        XCTAssertEqual(omar.payoutMethod, .instapay)
        XCTAssertEqual(omar.payoutDestination, "https://ipn.eg/S/omar/instapay/ABC999")
        XCTAssertEqual(omar.payoutLabel, "omar@instapay")

        // Stale optimistic snapshot is rejected with payoutConflict instead of silently overwriting
        backend.switchUser(uid: "admin")
        do {
            _ = try await backend.updateMemberPayout(
                memberId: "kid1",
                method: .cash,
                destination: nil,
                label: nil,
                expectedPrevious: MemberPayoutSnapshot(method: nil, destination: nil, label: nil)
            )
            XCTFail("Expected stale expectedPrevious payout update to fail with conflict")
        } catch let error as AppError {
            XCTAssertTrue(error.isPayoutConflict)
        }

        // Member cannot update a sibling's payout method
        backend.switchUser(uid: "kid1")
        do {
            _ = try await backend.updateMemberPayout(
                memberId: "kid2",
                method: .telda,
                destination: "@ziad",
                label: nil
            )
            XCTFail("Expected member updating sibling payout method to fail")
        } catch {}

        // Admin can update any member's payout method and changing role preserves payout profile
        backend.switchUser(uid: "admin")
        _ = try await backend.updateMemberPayout(memberId: "kid2", method: .telda, destination: "@ziad", label: nil)
        let promoted = try await backend.updateMemberRole(memberId: "kid2", isAdmin: true)
        XCTAssertEqual(promoted.members.first { $0.id == "kid2" }?.payoutMethod, .telda)
        XCTAssertEqual(promoted.members.first { $0.id == "kid2" }?.payoutDestination, "@ziad")

        // Submit, approve, lock, and pay with recorded paymentMethod
        backend.nowProvider = { week2Day }
        backend.switchUser(uid: "kid1")
        _ = try await backend.submit(
            submissionId: "s-pay", choreId: "c1",
            beforeCapturedAt: week1Day.addingTimeInterval(-600), afterCapturedAt: week1Day,
            expectedMinor: 10000, before: before, after: after
        )

        backend.switchUser(uid: "admin")
        let approved = try await backend.review(submissionId: "s-pay", status: .approved, revision: 0, rejectionReason: nil)
        let weekKey = try XCTUnwrap(approved.submissions.first?.week)

        let prepared = try await backend.preparePayout(uid: "kid1", week: weekKey, expectedMinor: 10000)
        let payoutId = try XCTUnwrap(prepared.payouts.first?.payoutId)
        let paid = try await backend.pay(
            uid: "kid1",
            week: weekKey,
            expectedMinor: 10000,
            payoutId: payoutId,
            paymentMethod: .instapay
        )
        let paidWeek = try XCTUnwrap(
            RewardLedger.weeks(submissions: paid.submissions, payouts: paid.payouts, deductions: paid.deductions).first
        )
        XCTAssertEqual(paidWeek.paidMethod, .instapay)

        // Member notification includes recorded payment method
        let kidPrev = HouseholdSnapshot(
            uid: "kid1", household: approved.household, member: omar,
            isOwner: false, members: approved.members, chores: approved.chores,
            submissions: approved.submissions, payouts: approved.payouts, deductions: []
        )
        let kidPaid = HouseholdSnapshot(
            uid: "kid1", household: paid.household, member: omar,
            isOwner: false, members: paid.members, chores: paid.chores,
            submissions: paid.submissions, payouts: paid.payouts, deductions: []
        )
        let paidEvents = HouseholdChangeDetector.detect(previous: kidPrev, current: kidPaid)
        XCTAssertTrue(paidEvents.contains { $0.body.contains("via InstaPay") })

        // Backwards & forward compatibility for legacy/future cached JSON
        let legacyMemberJSON = Data(#"{"id":"m1","displayName":"Legacy","role":"member","active":true}"#.utf8)
        let legacyMember = try JSONDecoder().decode(Member.self, from: legacyMemberJSON)
        XCTAssertNil(legacyMember.payoutMethod)

        let futureMemberJSON = Data(#"{"id":"m2","displayName":"Future","role":"member","active":true,"payoutMethod":"futureRail2030","payoutDestination":"xyz"}"#.utf8)
        let futureMember = try JSONDecoder().decode(Member.self, from: futureMemberJSON)
        XCTAssertNil(futureMember.payoutMethod)
        XCTAssertEqual(futureMember.payoutDestination, "xyz")

        let futurePayoutJSON = Data(#"{"id":"2026-04-05_m1","uid":"m1","week":"2026-04-05","state":"paid","paymentMethod":"unknownRail"}"#.utf8)
        let futurePayout = try JSONDecoder().decode(RewardPayout.self, from: futurePayoutJSON)
        XCTAssertNil(futurePayout.paymentMethod)
    }

    func testAdHocRewardsPositiveNegativeIdempotencyReversalAuthorizationAndNotifications() async throws {
        let backend = LocalBackend(uid: "admin")
        let week1Day = try Date("2026-05-04T12:00:00Z", strategy: .iso8601)
        let week2Day = try Date("2026-05-12T12:00:00Z", strategy: .iso8601)
        backend.nowProvider = { week1Day }

        _ = try await backend.createHousehold(displayName: "Dad", name: "Omera", currency: "USD", timeZone: "UTC")
        backend.addMember(uid: "mom", displayName: "Mom", role: "admin")
        backend.addMember(uid: "kid1", displayName: "Omar")
        backend.addMember(uid: "kid2", displayName: "Ziad")

        let household = try await backend.refresh().household
        XCTAssertEqual(try household.signedMinorUnits("5.50", locale: Locale(identifier: "en_US")), 550)
        XCTAssertEqual(try household.signedMinorUnits("-3.25", locale: Locale(identifier: "en_US")), -325)
        XCTAssertEqual(try household.signedMinorUnits("\u{2212}3.25", locale: Locale(identifier: "en_US")), -325)
        XCTAssertThrowsError(try household.signedMinorUnits("", locale: Locale(identifier: "en_US")))
        XCTAssertThrowsError(try household.signedMinorUnits("0", locale: Locale(identifier: "en_US")))
        XCTAssertThrowsError(try household.signedMinorUnits("-0", locale: Locale(identifier: "en_US")))
        XCTAssertThrowsError(try household.signedMinorUnits("+-5", locale: Locale(identifier: "en_US")))
        XCTAssertThrowsError(try household.signedMinorUnits("--5", locale: Locale(identifier: "en_US")))

        // Admin cannot give ad-hoc reward to self or another admin
        do {
            _ = try await backend.addAdHocReward(rewardId: "bad-self", uid: "admin", reason: "Bonus", amountMinor: 500, occurredAt: week1Day)
            XCTFail("Expected self ad-hoc reward to fail")
        } catch {}
        do {
            _ = try await backend.addAdHocReward(rewardId: "bad-coadmin", uid: "mom", reason: "Bonus", amountMinor: 500, occurredAt: week1Day)
            XCTFail("Expected co-admin ad-hoc reward to fail")
        } catch {}

        // Removed member cannot receive ad-hoc reward
        _ = try await backend.removeMember(memberId: "kid2")
        do {
            _ = try await backend.addAdHocReward(rewardId: "bad-removed", uid: "kid2", reason: "Bonus", amountMinor: 500, occurredAt: week1Day)
            XCTFail("Expected inactive member ad-hoc reward to fail")
        } catch {}

        // Zero amount refused
        do {
            _ = try await backend.addAdHocReward(rewardId: "bad-zero", uid: "kid1", reason: "Zero", amountMinor: 0, occurredAt: week1Day)
            XCTFail("Expected zero ad-hoc reward to fail")
        } catch {}

        // Member with zero submissions gets immediate balance from ad-hoc bonus; duplicate rewardId is idempotent
        let baseline = try await backend.refresh()
        let first = try await backend.addAdHocReward(rewardId: "bonus-1", uid: "kid1", reason: "Helped carry groceries", amountMinor: 1000, occurredAt: week1Day)
        let dup = try await backend.addAdHocReward(rewardId: "bonus-1", uid: "kid1", reason: "Helped carry groceries", amountMinor: 1000, occurredAt: week1Day)
        XCTAssertEqual(dup.adHocRewards.count, 1)
        let weekAfterFirst = try XCTUnwrap(
            RewardLedger.weeks(submissions: dup.submissions, payouts: dup.payouts, deductions: dup.deductions, adHocRewards: dup.adHocRewards).first
        )
        XCTAssertEqual(weekAfterFirst.approvedMinor, 1000)
        XCTAssertEqual(weekAfterFirst.adHocMinor, 1000)

        // Second admin simultaneously adds a negative adjustment -> both persist cleanly
        backend.switchUser(uid: "mom")
        let withNeg = try await backend.addAdHocReward(rewardId: "adj-1", uid: "kid1", reason: "Correction", amountMinor: -250, occurredAt: week1Day)
        XCTAssertEqual(withNeg.adHocRewards.count, 2)
        let weekAfterNeg = try XCTUnwrap(
            RewardLedger.weeks(submissions: withNeg.submissions, payouts: withNeg.payouts, deductions: withNeg.deductions, adHocRewards: withNeg.adHocRewards).first
        )
        XCTAssertEqual(weekAfterNeg.approvedMinor, 750)
        XCTAssertEqual(weekAfterNeg.adHocMinor, 750)

        // Member notification fired via existing change detector
        let omar = try XCTUnwrap(first.members.first { $0.id == "kid1" })
        let kidPrev = HouseholdSnapshot(
            uid: "kid1", household: baseline.household, member: omar, isOwner: false,
            members: baseline.members, chores: baseline.chores, submissions: [], payouts: [], deductions: [], adHocRewards: []
        )
        let kidAfterBonus = HouseholdSnapshot(
            uid: "kid1", household: first.household, member: omar, isOwner: false,
            members: first.members, chores: first.chores, submissions: [], payouts: [], deductions: [], adHocRewards: first.adHocRewards
        )
        let grantEvents = HouseholdChangeDetector.detect(previous: kidPrev, current: kidAfterBonus)
        XCTAssertTrue(grantEvents.contains { $0.title.contains("Bonus reward:") && $0.body.contains("Helped carry groceries") })

        // Reversing keeps the record with reversal metadata instead of deleting it, and notifies member
        backend.switchUser(uid: "admin")
        let reversed = try await backend.reverseAdHocReward(rewardId: "adj-1", reason: "Wrong amount")
        XCTAssertEqual(reversed.adHocRewards.count, 2)
        let reversedRecord = try XCTUnwrap(reversed.adHocRewards.first { $0.id == "adj-1" })
        XCTAssertTrue(reversedRecord.isReversed)
        XCTAssertEqual(reversedRecord.reversedByUid, "admin")
        XCTAssertEqual(reversedRecord.reversalReason, "Wrong amount")
        let weekAfterReverse = try XCTUnwrap(
            RewardLedger.weeks(submissions: reversed.submissions, payouts: reversed.payouts, deductions: reversed.deductions, adHocRewards: reversed.adHocRewards).first
        )
        XCTAssertEqual(weekAfterReverse.approvedMinor, 1000)

        let kidBeforeRev = HouseholdSnapshot(
            uid: "kid1", household: withNeg.household, member: omar, isOwner: false,
            members: withNeg.members, chores: withNeg.chores, submissions: [], payouts: [], deductions: [], adHocRewards: withNeg.adHocRewards
        )
        let kidAfterRev = HouseholdSnapshot(
            uid: "kid1", household: reversed.household, member: omar, isOwner: false,
            members: reversed.members, chores: reversed.chores, submissions: [], payouts: [], deductions: [], adHocRewards: reversed.adHocRewards
        )
        let revEvents = HouseholdChangeDetector.detect(previous: kidBeforeRev, current: kidAfterRev)
        XCTAssertTrue(revEvents.contains { $0.title.contains("Reward reversed:") && $0.body.contains("Wrong amount") })

        // Paying the closed week includes ad-hoc rewards and blocks further additions or reversals
        backend.nowProvider = { week2Day }
        _ = try await backend.oneStepPay(uid: "kid1", week: weekAfterReverse.week, expectedMinor: 1000)
        do {
            _ = try await backend.reverseAdHocReward(rewardId: "bonus-1", reason: "Too late")
            XCTFail("Expected reversing ad-hoc reward on paid week to fail")
        } catch {}
    }

    func testMultiPhotoPerSideValidationPerPhotoUploadRetryDraftPersistenceAndProofSets() async throws {
        let maxPerSide = HouseholdRules().maxPhotosPerSide
        XCTAssertEqual(maxPerSide, 2)
        let b1 = makeJPEG(color: .systemRed)
        let b2 = makeJPEG(color: .systemOrange)
        let b3 = makeJPEG(color: .systemYellow)
        let a1 = makeJPEG(color: .systemGreen)
        let a2 = makeJPEG(color: .systemBlue)

        // Cap enforcement and duplicate detection
        XCTAssertNoThrow(try DomainValidation.validateProofSets(before: [b1, b2], after: [a1, a2], maxPerSide: maxPerSide))
        XCTAssertThrowsError(try DomainValidation.validateProofSets(before: [], after: [a1], maxPerSide: maxPerSide))
        XCTAssertThrowsError(try DomainValidation.validateProofSets(before: [b1, b2, b3], after: [a1], maxPerSide: maxPerSide))
        XCTAssertThrowsError(try DomainValidation.validateProofSets(before: [b1, b1], after: [a1], maxPerSide: maxPerSide))
        XCTAssertThrowsError(try DomainValidation.validateProofSets(before: [b1], after: [b1], maxPerSide: maxPerSide))

        let backend = LocalBackend(uid: "admin")
        let t0 = try Date("2026-06-02T10:00:00Z", strategy: .iso8601)
        let t1 = t0.addingTimeInterval(120)
        let t2 = t0.addingTimeInterval(900)
        let t3 = t0.addingTimeInterval(1200)
        backend.nowProvider = { t3.addingTimeInterval(60) }

        _ = try await backend.createHousehold(displayName: "Admin", name: "Omera", currency: "USD", timeZone: "UTC")
        backend.addMember(uid: "kid1", displayName: "Omar")
        _ = try await backend.saveChore(
            choreId: "c-multi", isNew: true, title: "Clean Room", amountMinor: 600,
            details: nil, dailyLimit: 1, dailyLimitScope: .perMember
        )

        // Simulate one photo failing independently without blocking others, then succeeding on retry
        backend.switchUser(uid: "kid1")
        var failOnce = true
        backend.uploadPhotoInterceptor = { photoId in
            if photoId == "p-b2" && failOnce {
                failOnce = false
                throw AppError.message("Simulated network drop")
            }
        }
        try await backend.uploadProofPhoto(submissionId: "sub-m1", photoId: "p-b1", side: .before, capturedAt: t0, data: b1)
        do {
            try await backend.uploadProofPhoto(submissionId: "sub-m1", photoId: "p-b2", side: .before, capturedAt: t1, data: b2)
            XCTFail("Expected simulated upload failure on p-b2")
        } catch {}
        try await backend.uploadProofPhoto(submissionId: "sub-m1", photoId: "p-a1", side: .after, capturedAt: t2, data: a1)
        try await backend.uploadProofPhoto(submissionId: "sub-m1", photoId: "p-a2", side: .after, capturedAt: t3, data: a2)
        // Retry failed photo succeeds
        try await backend.uploadProofPhoto(submissionId: "sub-m1", photoId: "p-b2", side: .before, capturedAt: t1, data: b2)

        let snap = try await backend.submitMulti(
            submissionId: "sub-m1",
            choreId: "c-multi",
            expectedMinor: 600,
            before: [
                StagedProofPhoto(id: "p-b1", side: .before, capturedAt: t0, data: b1),
                StagedProofPhoto(id: "p-b2", side: .before, capturedAt: t1, data: b2),
            ],
            after: [
                StagedProofPhoto(id: "p-a1", side: .after, capturedAt: t2, data: a1),
                StagedProofPhoto(id: "p-a2", side: .after, capturedAt: t3, data: a2),
            ]
        )
        let savedSub = try XCTUnwrap(snap.submissions.first { $0.id == "sub-m1" })
        XCTAssertEqual(savedSub.beforePhotoIds, ["p-b1", "p-b2"])
        XCTAssertEqual(savedSub.afterPhotoIds, ["p-a1", "p-a2"])
        XCTAssertEqual(savedSub.beforeCapturedAt, t0)
        XCTAssertEqual(savedSub.afterCapturedAt, t3)

        // Admin retrieves all photos grouped by side
        backend.switchUser(uid: "admin")
        let sets = try await backend.proofSets(submissionId: "sub-m1")
        XCTAssertEqual(sets.before, [b1, b2])
        XCTAssertEqual(sets.after, [a1, a2])

        // Multi-photo draft persistence across screen exit / app restart
        let testUID = "draft-test-\(UUID().uuidString)"
        let draftMeta = SavedSubmissionDraft(
            choreId: "c-multi",
            submissionId: "sub-draft",
            completedAt: t3,
            attemptedAmount: nil,
            hasBefore: true,
            hasAfter: true,
            beforeCapturedAt: t0,
            afterCapturedAt: t3
        )
        SubmissionDraftStore.shared.saveMulti(
            uid: testUID,
            draft: draftMeta,
            before: [
                (SavedDraftPhoto(id: "d-b1", capturedAt: t0, uploaded: true), b1),
                (SavedDraftPhoto(id: "d-b2", capturedAt: t1, uploaded: false), b2),
            ],
            after: [(SavedDraftPhoto(id: "d-a1", capturedAt: t2, uploaded: false), a1)]
        )
        let loadedDraft = try XCTUnwrap(SubmissionDraftStore.shared.loadMulti(uid: testUID, choreId: "c-multi"))
        XCTAssertEqual(loadedDraft.before.count, 2)
        XCTAssertTrue(loadedDraft.before[0].0.uploaded)
        XCTAssertFalse(loadedDraft.before[1].0.uploaded)
        XCTAssertEqual(loadedDraft.after.count, 1)
        SubmissionDraftStore.shared.clearAll(uid: testUID)
    }

    func testAdminCommentOnApproveAndRejectWhitespaceHandlingHistoryAndResubmission() async throws {
        let before = makeJPEG(color: .systemIndigo)
        let after = makeJPEG(color: .systemMint)
        let backend = LocalBackend(uid: "admin")
        let t0 = try Date("2026-06-10T10:00:00Z", strategy: .iso8601)
        let t1 = t0.addingTimeInterval(900)
        backend.nowProvider = { t1.addingTimeInterval(60) }

        _ = try await backend.createHousehold(displayName: "Dad", name: "Omera", currency: "USD", timeZone: "UTC")
        backend.addMember(uid: "kid1", displayName: "Omar")
        _ = try await backend.saveChore(
            choreId: "c1", isNew: true, title: "Wash Dishes", amountMinor: 500,
            details: nil, dailyLimit: 2, dailyLimitScope: .perMember
        )

        // Submit and approve with whitespace-only comment -> stored as nil
        backend.switchUser(uid: "kid1")
        _ = try await backend.submit(
            submissionId: "sub-ws", choreId: "c1",
            beforeCapturedAt: t0, afterCapturedAt: t1,
            expectedMinor: 500, before: before, after: after
        )
        backend.switchUser(uid: "admin")
        let wsApproved = try await backend.review(submissionId: "sub-ws", status: .approved, revision: 0, rejectionReason: "   \n  ")
        let wsSub = try XCTUnwrap(wsApproved.submissions.first { $0.id == "sub-ws" })
        XCTAssertNil(wsSub.adminComment)
        XCTAssertNil(wsSub.displayComment)

        // Submit second chore, approve with comment, verify notification carries comment and rejectionReason is nil
        backend.switchUser(uid: "kid1")
        let beforeSnap = try await backend.submit(
            submissionId: "sub-c", choreId: "c1",
            beforeCapturedAt: t0, afterCapturedAt: t1,
            expectedMinor: 500, before: before, after: after
        )
        backend.switchUser(uid: "admin")
        let approved = try await backend.review(submissionId: "sub-c", status: .approved, revision: 0, rejectionReason: "Great job wiping the counter!")
        let approvedSub = try XCTUnwrap(approved.submissions.first { $0.id == "sub-c" })
        XCTAssertEqual(approvedSub.adminComment, "Great job wiping the counter!")
        XCTAssertNil(approvedSub.rejectionReason)
        XCTAssertEqual(approvedSub.reviewHistory.count, 1)

        let omar = try XCTUnwrap(approved.members.first { $0.id == "kid1" })
        let kidPrev = HouseholdSnapshot(
            uid: "kid1", household: beforeSnap.household, member: omar, isOwner: false,
            members: beforeSnap.members, chores: beforeSnap.chores, submissions: beforeSnap.submissions, payouts: []
        )
        let kidApproved = HouseholdSnapshot(
            uid: "kid1", household: approved.household, member: omar, isOwner: false,
            members: approved.members, chores: approved.chores, submissions: approved.submissions, payouts: []
        )
        let events = HouseholdChangeDetector.detect(previous: kidPrev, current: kidApproved)
        XCTAssertTrue(events.contains { $0.title.contains("Chore approved!") && $0.body.contains("Great job wiping the counter!") })

        // Reversing approval with a second comment preserves both comments in reviewHistory
        let reversed = try await backend.review(submissionId: "sub-c", status: .rejected, revision: approvedSub.revision, rejectionReason: "Actually missed the pan in the oven")
        let reversedSub = try XCTUnwrap(reversed.submissions.first { $0.id == "sub-c" })
        XCTAssertEqual(reversedSub.reviewHistory.count, 2)
        XCTAssertEqual(reversedSub.reviewHistory[0].status, .approved)
        XCTAssertEqual(reversedSub.reviewHistory[0].comment, "Great job wiping the counter!")
        XCTAssertEqual(reversedSub.reviewHistory[1].status, .rejected)
        XCTAssertEqual(reversedSub.reviewHistory[1].comment, "Actually missed the pan in the oven")

        // Resubmission starts clean with no leaked comments
        backend.switchUser(uid: "kid1")
        let resubSnap = try await backend.submit(
            submissionId: "sub-resub", choreId: "c1",
            beforeCapturedAt: t0, afterCapturedAt: t1,
            expectedMinor: 500, before: before, after: after
        )
        let resub = try XCTUnwrap(resubSnap.submissions.first { $0.id == "sub-resub" })
        XCTAssertNil(resub.displayComment)
        XCTAssertTrue(resub.reviewHistory.isEmpty)
    }

    func testReviewTimeRewardOverrideZeroPostApprovalAuditAndRejectionSafety() async throws {
        let before = makeJPEG(color: .systemTeal)
        let after = makeJPEG(color: .systemPink)
        let backend = LocalBackend(uid: "admin")
        let t0 = try Date("2026-06-15T10:00:00Z", strategy: .iso8601)
        let t1 = t0.addingTimeInterval(900)
        backend.nowProvider = { t1.addingTimeInterval(60) }

        _ = try await backend.createHousehold(displayName: "Dad", name: "Omera", currency: "USD", timeZone: "UTC")
        backend.addMember(uid: "kid1", displayName: "Omar")
        _ = try await backend.saveChore(
            choreId: "c1", isNew: true, title: "Clean Kitchen", amountMinor: 500,
            details: nil, dailyLimit: 5, dailyLimitScope: .perMember
        )
        let household = try await backend.refresh().household

        // nonNegativeMinorUnits allows 0, rejects negative & garbage
        XCTAssertEqual(try household.nonNegativeMinorUnits("0", locale: Locale(identifier: "en_US")), 0)
        XCTAssertEqual(try household.nonNegativeMinorUnits("7.50", locale: Locale(identifier: "en_US")), 750)
        XCTAssertThrowsError(try household.nonNegativeMinorUnits("-1", locale: Locale(identifier: "en_US")))
        XCTAssertThrowsError(try household.nonNegativeMinorUnits("abc", locale: Locale(identifier: "en_US")))

        // Submit three chores
        backend.switchUser(uid: "kid1")
        _ = try await backend.submit(submissionId: "s-up", choreId: "c1", beforeCapturedAt: t0, afterCapturedAt: t1, expectedMinor: 500, before: before, after: after)
        _ = try await backend.submit(submissionId: "s-zero", choreId: "c1", beforeCapturedAt: t0, afterCapturedAt: t1, expectedMinor: 500, before: before, after: after)
        _ = try await backend.submit(submissionId: "s-rej", choreId: "c1", beforeCapturedAt: t0, afterCapturedAt: t1, expectedMinor: 500, before: before, after: after)

        backend.switchUser(uid: "admin")
        // Negative override refused
        do {
            _ = try await backend.review(submissionId: "s-up", status: .approved, revision: 0, rejectionReason: nil, grantedAmountMinor: -100)
            XCTFail("Expected negative reward override to fail")
        } catch {}

        // Approve higher override (800 instead of 500) -> chore catalog stays 500
        let upSnap = try await backend.review(submissionId: "s-up", status: .approved, revision: 0, rejectionReason: "Spotless!", grantedAmountMinor: 800)
        let upSub = try XCTUnwrap(upSnap.submissions.first { $0.id == "s-up" })
        XCTAssertEqual(upSub.amountMinor, 800)
        XCTAssertEqual(upSub.originalAmountMinor, 500)
        XCTAssertTrue(upSub.wasRewardOverridden)
        XCTAssertEqual(upSnap.chores.first?.amountMinor, 500)

        // Post-approval edit with stale revision fails; with current revision records audit log of both amounts
        do {
            _ = try await backend.review(submissionId: "s-up", status: .approved, revision: 0, rejectionReason: nil, grantedAmountMinor: 650)
            XCTFail("Expected stale revision post-approval edit to fail")
        } catch {}
        let editedSnap = try await backend.review(submissionId: "s-up", status: .approved, revision: upSub.revision, rejectionReason: "Adjusted to fair amount", grantedAmountMinor: 650)
        let editedSub = try XCTUnwrap(editedSnap.submissions.first { $0.id == "s-up" })
        XCTAssertEqual(editedSub.amountMinor, 650)
        XCTAssertEqual(editedSub.originalAmountMinor, 500)
        XCTAssertEqual(editedSub.reviewHistory.count, 2)
        XCTAssertEqual(editedSub.reviewHistory[0].grantedAmountMinor, 800)
        XCTAssertEqual(editedSub.reviewHistory[1].grantedAmountMinor, 650)

        // Approve with 0 reward
        let zeroSnap = try await backend.review(submissionId: "s-zero", status: .approved, revision: 0, rejectionReason: "Partial effort", grantedAmountMinor: 0)
        let zeroSub = try XCTUnwrap(zeroSnap.submissions.first { $0.id == "s-zero" })
        XCTAssertEqual(zeroSub.amountMinor, 0)
        XCTAssertEqual(zeroSub.originalAmountMinor, 500)

        // Rejected submission ignores override and never moves totals
        let rejSnap = try await backend.review(submissionId: "s-rej", status: .rejected, revision: 0, rejectionReason: "Redo", grantedAmountMinor: 9999)
        let rejSub = try XCTUnwrap(rejSnap.submissions.first { $0.id == "s-rej" })
        XCTAssertEqual(rejSub.amountMinor, 500)
        XCTAssertNil(rejSub.originalAmountMinor)

        // Ledger total uses granted amounts only (650 + 0 = 650)
        let week = try XCTUnwrap(RewardLedger.weeks(submissions: rejSnap.submissions, payouts: rejSnap.payouts).first)
        XCTAssertEqual(week.approvedMinor, 650)

        // Editing chore's catalog reward later never rewrites granted amounts
        let updatedChoreSnap = try await backend.saveChore(
            choreId: "c1", isNew: false, title: "Clean Kitchen", amountMinor: 1200,
            details: nil, dailyLimit: 5, dailyLimitScope: .perMember
        )
        XCTAssertEqual(updatedChoreSnap.submissions.first { $0.id == "s-up" }?.amountMinor, 650)
    }

    func testMultipleOnceADaySubmissionsForDifferentTaskDaysOnSameDayAndSubmittedAtTracking() async throws {
        let before = makeJPEG(color: .systemRed)
        let after = makeJPEG(color: .systemGreen)
        let backend = LocalBackend(uid: "admin")
        let createdAt = try Date("2026-07-01T08:00:00Z", strategy: .iso8601)
        let day1 = try Date("2026-07-01T15:00:00Z", strategy: .iso8601)
        let day2 = try Date("2026-07-02T15:00:00Z", strategy: .iso8601)
        let day3 = try Date("2026-07-03T18:00:00Z", strategy: .iso8601)
        let futureDay = try Date("2026-07-04T15:00:00Z", strategy: .iso8601)
        backend.nowProvider = { createdAt }

        _ = try await backend.createHousehold(displayName: "Admin", name: "Omera", currency: "USD", timeZone: "UTC")
        backend.addMember(uid: "kid1", displayName: "Omar")
        _ = try await backend.saveChore(
            choreId: "daily-bed", isNew: true, title: "Make Bed", amountMinor: 300,
            details: nil, dailyLimit: 1, dailyLimitScope: .perMember
        )

        // On day3, member submits BOTH day3 AND missed day2 (two once-a-day submissions on the same calendar day)
        backend.nowProvider = { day3 }
        backend.switchUser(uid: "kid1")
        _ = try await backend.submit(
            submissionId: "bed-day3", choreId: "daily-bed",
            beforeCapturedAt: day3.addingTimeInterval(-600), afterCapturedAt: day3,
            expectedMinor: 300, before: before, after: after
        )
        let snapAfterDay2 = try await backend.submit(
            submissionId: "bed-day2", choreId: "daily-bed",
            beforeCapturedAt: day2.addingTimeInterval(-600), afterCapturedAt: day2,
            expectedMinor: 300, before: before, after: after
        )
        let day2Sub = try XCTUnwrap(snapAfterDay2.submissions.first { $0.id == "bed-day2" })
        XCTAssertEqual(snapAfterDay2.household.dayKey(for: day2Sub.completedAt), "2026-07-02")
        XCTAssertEqual(day2Sub.submittedAt.map { snapAfterDay2.household.dayKey(for: $0) }, "2026-07-03")

        // Same task + same task day (day2 again) is still refused
        do {
            _ = try await backend.submit(
                submissionId: "bed-day2-dup", choreId: "daily-bed",
                beforeCapturedAt: day2.addingTimeInterval(-500), afterCapturedAt: day2.addingTimeInterval(60),
                expectedMinor: 300, before: before, after: after
            )
            XCTFail("Expected duplicate same-chore same-day submission to fail")
        } catch {}

        // Future day is refused
        do {
            _ = try await backend.submit(
                submissionId: "bed-future", choreId: "daily-bed",
                beforeCapturedAt: futureDay.addingTimeInterval(-600), afterCapturedAt: futureDay,
                expectedMinor: 300, before: before, after: after
            )
            XCTFail("Expected future-day submission to fail")
        } catch {}

        // Rejecting day2 allows resubmitting for day2
        backend.switchUser(uid: "admin")
        _ = try await backend.review(submissionId: "bed-day2", status: .rejected, revision: 0, rejectionReason: "Blurry")
        backend.switchUser(uid: "kid1")
        _ = try await backend.submit(
            submissionId: "bed-day2-resub", choreId: "daily-bed",
            beforeCapturedAt: day2.addingTimeInterval(-600), afterCapturedAt: day2,
            expectedMinor: 300, before: before, after: after
        )

        // recentOpenDays lists only days >= earliestCompletionDate (day3, day2, day1) and respects ChoresStore openRecentDays
        let store = await MainActor.run { ChoresStore(backend: backend) }
        await store.reloadSession()
        let openDays = await MainActor.run {
            store.openRecentDays(for: store.chores[0], endingAt: day3, household: snapAfterDay2.household)
        }
        // day3 and day2 are filled; day1 is still open
        XCTAssertEqual(openDays.map { snapAfterDay2.household.dayKey(for: $0) }, ["2026-07-01"])
        _ = day1
    }

    func testShortTaskFlagBoundaryZeroNegativeMissingAndPerChoreOverrides() async throws {
        XCTAssertEqual(DomainValidation.defaultShortTaskThresholdMinutes, 5)
        let base = try Date("2026-07-10T10:00:00Z", strategy: .iso8601)

        func makeSub(id: String, choreId: String = "c-default", before: Date?, after: Date?) -> Submission {
            Submission(
                id: id, uid: "kid1", choreId: choreId, title: "Tidy", amountMinor: 500,
                status: .pending, completedAt: after ?? base, week: "2026-07-05",
                revision: 0, fingerprint: "fp-\(id)", beforeCapturedAt: before, afterCapturedAt: after
            )
        }

        // Strict < 5 min boundary: 0s and 299s flagged; exact 300s (5:00) NOT flagged
        XCTAssertTrue(makeSub(id: "zero", before: base, after: base).isShortDuration(thresholdMinutes: 5))
        XCTAssertTrue(makeSub(id: "299s", before: base, after: base.addingTimeInterval(299)).isShortDuration(thresholdMinutes: 5))
        XCTAssertFalse(makeSub(id: "300s", before: base, after: base.addingTimeInterval(300)).isShortDuration(thresholdMinutes: 5))
        XCTAssertFalse(makeSub(id: "600s", before: base, after: base.addingTimeInterval(600)).isShortDuration(thresholdMinutes: 5))

        // Missing or corrupt negative duration is NOT flagged
        XCTAssertFalse(makeSub(id: "missing", before: nil, after: nil).isShortDuration(thresholdMinutes: 5))
        XCTAssertFalse(makeSub(id: "negative", before: base.addingTimeInterval(60), after: base).isShortDuration(thresholdMinutes: 5))
        XCTAssertNil(makeSub(id: "negative2", before: base.addingTimeInterval(60), after: base).durationSeconds)

        // Per-chore custom threshold & Off (0) override admin default in ChoresStore
        let backend = LocalBackend(uid: "admin")
        backend.nowProvider = { base }
        _ = try await backend.createHousehold(displayName: "Admin", name: "Omera", currency: "USD", timeZone: "UTC")
        _ = try await backend.saveChore(
            choreId: "c-default", isNew: true, title: "Dishes", amountMinor: 500,
            details: nil, dailyLimit: 1, dailyLimitScope: .perMember, shortTaskThresholdMinutes: nil
        )
        _ = try await backend.saveChore(
            choreId: "c-10m", isNew: true, title: "Deep Clean", amountMinor: 1000,
            details: nil, dailyLimit: 1, dailyLimitScope: .perMember, shortTaskThresholdMinutes: 10
        )
        _ = try await backend.saveChore(
            choreId: "c-off", isNew: true, title: "Feed Pet", amountMinor: 200,
            details: nil, dailyLimit: 1, dailyLimitScope: .perMember, shortTaskThresholdMinutes: 0
        )

        let savedDefault = ShortTaskThresholdSettings.adminDefaultMinutes
        defer { ShortTaskThresholdSettings.adminDefaultMinutes = savedDefault }
        ShortTaskThresholdSettings.adminDefaultMinutes = 5

        let store = await MainActor.run { ChoresStore(backend: backend) }
        await store.reloadSession()

        let sevenMinDefault = makeSub(id: "s7d", choreId: "c-default", before: base, after: base.addingTimeInterval(420))
        let sevenMinCustom10 = makeSub(id: "s7c", choreId: "c-10m", before: base, after: base.addingTimeInterval(420))
        let oneMinOff = makeSub(id: "s1o", choreId: "c-off", before: base, after: base.addingTimeInterval(60))

        await MainActor.run {
            XCTAssertNil(store.shortTaskFlagText(for: sevenMinDefault))
            XCTAssertEqual(store.shortTaskFlagText(for: sevenMinCustom10), "Quick · 7 min")
            XCTAssertNil(store.shortTaskFlagText(for: oneMinOff))
            // Reward is never lowered automatically
            XCTAssertEqual(sevenMinCustom10.amountMinor, 500)
        }

        // Once a parent sets it for the family, it's used instead of what this phone had, and a chore's own setting still wins
        try await store.updateHouseholdRules([.quickFinishMinutes(8)])
        await MainActor.run {
            XCTAssertEqual(store.shortTaskFlagText(for: sevenMinDefault), "Quick · 7 min")
            XCTAssertNil(store.shortTaskFlagText(for: oneMinOff))
        }
    }

    func testPass1ReviewFixesTimestampOrderPhotoIdBindingAdHocConflictOneStepPayAndCatchUpNotifications() async throws {
        let b1 = makeJPEG(color: .systemRed)
        let b2 = makeJPEG(color: .systemOrange)
        let a1 = makeJPEG(color: .systemGreen)
        let base = try Date("2026-08-03T10:00:00Z", strategy: .iso8601)
        let household = Household(name: "Omera", currency: "USD", digits: 2, timeZone: "UTC", createdAt: base.addingTimeInterval(-86400))

        // Issue 5: Before photo taken after an After photo is rejected
        XCTAssertThrowsError(try DomainValidation.validateMultiPhotoTimestamps(
            before: [base, base.addingTimeInterval(3600)],
            after: [base.addingTimeInterval(60)],
            household: household,
            now: base.addingTimeInterval(7200)
        ))

        let backend = LocalBackend(uid: "admin")
        backend.nowProvider = { base.addingTimeInterval(7200) }
        _ = try await backend.createHousehold(displayName: "Dad", name: "Omera", currency: "USD", timeZone: "UTC")
        backend.addMember(uid: "kid1", displayName: "Omar")
        _ = try await backend.saveChore(choreId: "c1", isNew: true, title: "Dishes", amountMinor: 500, details: nil, dailyLimit: 3, dailyLimitScope: .perMember)

        // Issue 3 & 6: Staged photo ID collision with different bytes/submission is rejected, and staged cleanup removes uncommitted photo
        backend.switchUser(uid: "kid1")
        try await backend.uploadProofPhoto(submissionId: "sub-x", photoId: "pid-1", side: .before, capturedAt: base, data: b1)
        do {
            try await backend.uploadProofPhoto(submissionId: "sub-x", photoId: "pid-1", side: .before, capturedAt: base, data: b2)
            XCTFail("Expected mismatched photo bytes under same photoId to fail")
        } catch {}
        await backend.deleteStagedProofPhotos(photoIds: ["pid-1"], submissionId: "sub-x")
        // After cleanup, re-uploading under pid-1 with new data works cleanly
        try await backend.uploadProofPhoto(submissionId: "sub-y", photoId: "pid-1", side: .before, capturedAt: base, data: b2)

        // Issue 10: Ad-hoc reward retry with changed payload under same ID is rejected
        backend.switchUser(uid: "admin")
        _ = try await backend.addAdHocReward(rewardId: "adhoc-id", uid: "kid1", reason: "Bonus", amountMinor: 500, occurredAt: base)
        do {
            _ = try await backend.addAdHocReward(rewardId: "adhoc-id", uid: "kid1", reason: "Bonus", amountMinor: 900, occurredAt: base)
            XCTFail("Expected mismatched payload under reused adHoc rewardId to fail")
        } catch {}

        // Issue 7: oneStepPay refuses consuming an already-prepared lock
        let nextWeek = base.addingTimeInterval(8 * 86400)
        backend.nowProvider = { nextWeek }
        let prepared = try await backend.preparePayout(uid: "kid1", week: household.week(containing: base), expectedMinor: 500)
        XCTAssertNotNil(prepared.payouts.first?.payoutId)
        do {
            _ = try await backend.oneStepPay(uid: "kid1", week: household.week(containing: base), expectedMinor: 500)
            XCTFail("Expected oneStepPay on already-locked week to fail")
        } catch {}

        // Issue 12: Offline catch-up seeing a brand-new already-reversed ad-hoc reward emits reversal notice (not standalone grant)
        let reversedReward = AdHocReward(
            id: "rev-catchup", uid: "kid1", reason: "Mistake", amountMinor: -1000,
            occurredAt: base, week: household.week(containing: base), createdByUid: "admin",
            reversedAt: base.addingTimeInterval(120), reversedByUid: "admin", reversalReason: "Entered twice"
        )
        let omar = Member(id: "kid1", displayName: "Omar", role: "member")
        let snapPrev = HouseholdSnapshot(uid: "kid1", household: household, member: omar, isOwner: false, members: [omar], chores: [], submissions: [], payouts: [], deductions: [], adHocRewards: [])
        let snapCurr = HouseholdSnapshot(uid: "kid1", household: household, member: omar, isOwner: false, members: [omar], chores: [], submissions: [], payouts: [], deductions: [], adHocRewards: [reversedReward])
        let catchUpEvents = HouseholdChangeDetector.detect(previous: snapPrev, current: snapCurr)
        XCTAssertEqual(catchUpEvents.count, 1)
        XCTAssertTrue(catchUpEvents[0].title.contains("reversed"))

        // Offsetting bonus (+500) + deduction (-500) keeps bonusMinor, totalDeductedMinor, and hasRecordedActivity visible
        let offsettingWeeks = RewardLedger.weeks(
            submissions: [],
            payouts: [],
            deductions: [],
            adHocRewards: [
                AdHocReward(id: "off-plus", uid: "kid1", reason: "Bonus", amountMinor: 500, occurredAt: base, week: "2026-08-02", createdByUid: "admin"),
                AdHocReward(id: "off-minus", uid: "kid1", reason: "Penalty", amountMinor: -500, occurredAt: base, week: "2026-08-02", createdByUid: "admin"),
            ]
        )
        let offsetting = try XCTUnwrap(offsettingWeeks.first)
        XCTAssertEqual(offsetting.approvedMinor, 0)
        XCTAssertEqual(offsetting.bonusMinor, 500)
        XCTAssertEqual(offsetting.totalDeductedMinor, 500)
        XCTAssertTrue(offsetting.hasRecordedActivity)

        // Week with only a reversed adjustment still sets hasRecordedActivity so it remains visible in history
        let reversedOnlyWeeks = RewardLedger.weeks(submissions: [], payouts: [], deductions: [], adHocRewards: [reversedReward])
        let revOnly = try XCTUnwrap(reversedOnlyWeeks.first)
        XCTAssertEqual(revOnly.approvedMinor, 0)
        XCTAssertTrue(revOnly.hasRecordedActivity)
        _ = a1
    }

    func testNotificationRoutesRoundTripLegacyIdentifierParsingAndInbox() async throws {
        // Distinct CloudKit households sharing the fixed zone name still produce distinct instanceKeys
        let h1 = Household(
            id: "OzOChoresHousehold",
            name: "First",
            currency: "USD",
            digits: 2,
            timeZone: "UTC",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            adminUid: "owner-1"
        )
        let h2 = Household(
            id: "OzOChoresHousehold",
            name: "Recreated",
            currency: "USD",
            digits: 2,
            timeZone: "UTC",
            createdAt: Date(timeIntervalSince1970: 1_700_001_000),
            adminUid: "owner-1"
        )
        XCTAssertNotEqual(h1.instanceKey, h2.instanceKey)

        let routes: [AppNotificationRoute] = [
            .submission(id: "sub-uuid-1234"),
            .rewardWeek(memberUID: "kid_1", weekKey: "2026-12-20"),
            .chore(id: "chore-abc-99"),
            .settings,
            .home,
            .rewards,
            .chores,
        ]
        for route in routes {
            let info = route.userInfo(householdKey: h1.instanceKey, recipientUid: "kid_1")
            let parsed = try XCTUnwrap(AppNotificationRoute.parse(userInfo: info, identifier: "ignored"))
            XCTAssertEqual(parsed.route, route)
            XCTAssertEqual(parsed.householdKey, h1.instanceKey)
            XCTAssertEqual(parsed.recipientUid, "kid_1")
        }

        // Legacy notification identifiers without userInfo fall back safely to top-level tabs
        // (never extracting arbitrary cross-household IDs or failing on hyphenated UUIDs)
        XCTAssertEqual(
            AppNotificationRoute.parse(userInfo: [:], identifier: "admin-sub-new-abc-def-123")?.route,
            .home
        )
        XCTAssertEqual(
            AppNotificationRoute.parse(userInfo: [:], identifier: "member-sub-rejected-abc-def-123-2")?.route,
            .home
        )
        XCTAssertEqual(
            AppNotificationRoute.parse(userInfo: [:], identifier: "member-paid-2026-12-13_kid_1")?.route,
            .rewards
        )
        XCTAssertEqual(
            AppNotificationRoute.parse(userInfo: [:], identifier: "member-adhoc-new-bonus-1")?.route,
            .rewards
        )
        XCTAssertEqual(
            AppNotificationRoute.parse(userInfo: [:], identifier: "admin-member-join-kid1")?.route,
            .settings
        )
        XCTAssertEqual(
            AppNotificationRoute.parse(userInfo: [:], identifier: "member-chore-updated-c-123-500")?.route,
            .chores
        )
        XCTAssertEqual(
            AppNotificationRoute.parse(userInfo: [:], identifier: "overflow-deadbeef")?.route,
            .home
        )
        XCTAssertNil(AppNotificationRoute.parse(userInfo: [:], identifier: "unknown-third-party-id"))

        // Change detector populates exact routes, household instanceKey, and recipientUid for every category
        let household = Household(id: "OzOChoresHousehold", name: "Omera", currency: "USD", digits: 2, timeZone: "UTC", createdAt: Date(timeIntervalSince1970: 1_700_000_000), adminUid: "owner")
        let owner = Member(id: "owner", displayName: "Dad", role: "admin")
        let kid = Member(id: "kid1", displayName: "Omar", role: "member")
        let chore = Chore(id: "c-1", title: "Dishes", amountMinor: 500, active: true)
        let pendingSub = Submission(id: "s-1", uid: "kid1", choreId: "c-1", title: "Dishes", amountMinor: 500, status: .pending, completedAt: .now, week: "2026-12-20", revision: 0, fingerprint: "fp1")
        let bonus = AdHocReward(id: "b-1", uid: "kid1", reason: "Great help", amountMinor: 300, occurredAt: .now, week: "2026-12-20", createdByUid: "owner")

        let adminBefore = HouseholdSnapshot(uid: "owner", household: household, member: owner, isOwner: true, members: [owner], chores: [chore], submissions: [], payouts: [])
        let adminAfter = HouseholdSnapshot(uid: "owner", household: household, member: owner, isOwner: true, members: [owner, kid], chores: [chore], submissions: [pendingSub], payouts: [])
        let adminEvents = HouseholdChangeDetector.detect(previous: adminBefore, current: adminAfter)
        XCTAssertEqual(adminEvents.first(where: { $0.id == "admin-sub-new-s-1" })?.route, .submission(id: "s-1"))
        XCTAssertEqual(adminEvents.first(where: { $0.id == "admin-member-join-kid1" })?.route, .settings)
        XCTAssertEqual(adminEvents.first?.householdKey, household.instanceKey)
        XCTAssertEqual(adminEvents.first?.recipientUid, "owner")

        let kidBefore = HouseholdSnapshot(uid: "kid1", household: household, member: kid, isOwner: false, members: [owner, kid], chores: [], submissions: [], payouts: [])
        let kidAfter = HouseholdSnapshot(uid: "kid1", household: household, member: kid, isOwner: false, members: [owner, kid], chores: [chore], submissions: [], payouts: [], deductions: [], adHocRewards: [bonus])
        let kidEvents = HouseholdChangeDetector.detect(previous: kidBefore, current: kidAfter)
        XCTAssertEqual(kidEvents.first(where: { $0.id == "member-adhoc-new-b-1" })?.route, .rewardWeek(memberUID: "kid1", weekKey: "2026-12-20"))
        XCTAssertEqual(kidEvents.first(where: { $0.id == "member-chore-new-c-1" })?.route, .chore(id: "c-1"))
        XCTAssertEqual(kidEvents.first?.recipientUid, "kid1")

        // Inbox delivers unique tokens even for repeated identical routes and consumes once
        await MainActor.run {
            let inbox = NotificationRouteInbox()
            inbox.receive(route: .submission(id: "s-1"), householdKey: household.instanceKey, recipientUid: "owner")
            let first = inbox.consume()
            XCTAssertEqual(first?.route, .submission(id: "s-1"))
            XCTAssertEqual(first?.householdKey, household.instanceKey)
            XCTAssertEqual(first?.recipientUid, "owner")
            XCTAssertNil(inbox.consume())
            inbox.receive(route: .submission(id: "s-1"), householdKey: household.instanceKey, recipientUid: "owner")
            let second = inbox.consume()
            XCTAssertNotEqual(first?.token, second?.token)
        }
    }
}
