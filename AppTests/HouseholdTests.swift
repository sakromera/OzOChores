import Foundation
import ImageIO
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
        XCTAssertTrue(adminEvents.contains { $0.title.contains("Omar submitted Kitchen Cleanup") })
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
        XCTAssertTrue(ownerEvents.contains { $0.title == "Mom rejected Omar’s Laundry" && $0.body == "Note: Fold the towels" })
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
            XCTAssertGreaterThan(template.suggestedMinor(for: egp), 0)
            XCTAssertGreaterThan(template.suggestedMinor(for: usd), 0)
            XCTAssertGreaterThan(template.suggestedMinor(for: jpy), 0)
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

    func testPhotoExifTimestampExtractionAndThreeHourWindow() throws {
        let withExif = makeJPEG(color: .systemTeal, exifDate: "2026:12:22 13:20:00", exifOffset: "+02:00")
        let withoutExif = makeJPEG(color: .systemGray)

        let extracted = try XCTUnwrap(PhotoTimestampExtractor.extractCaptureDate(from: withExif, fallbackTimeZone: .gmt))
        let expected = try Date("2026-12-22T11:20:00Z", strategy: .iso8601)
        XCTAssertEqual(extracted.timeIntervalSince1970, expected.timeIntervalSince1970, accuracy: 1.0)
        XCTAssertNil(PhotoTimestampExtractor.extractCaptureDate(from: withoutExif, fallbackTimeZone: .gmt))

        let household = Household(name: "Omera", currency: "EGP", digits: 2, timeZone: "Africa/Cairo", createdAt: .distantPast)
        let now = try Date("2026-12-22T14:00:00Z", strategy: .iso8601)

        // 25 minutes apart on same day: valid
        let b1 = try Date("2026-12-22T11:00:00Z", strategy: .iso8601)
        let a1 = try Date("2026-12-22T11:25:00Z", strategy: .iso8601)
        let valid = try DomainValidation.validatePhotoTimestamps(before: b1, after: a1, household: household, now: now)
        XCTAssertEqual(valid.completedAt, a1)

        // 45 minutes crossing midnight: valid
        let bMidnight = try Date("2026-12-21T21:45:00Z", strategy: .iso8601) // 23:45 Cairo
        let aMidnight = try Date("2026-12-21T22:30:00Z", strategy: .iso8601) // 00:30 Cairo
        _ = try DomainValidation.validatePhotoTimestamps(before: bMidnight, after: aMidnight, household: household, now: now)

        // After before Before: rejected
        XCTAssertThrowsError(try DomainValidation.validatePhotoTimestamps(before: a1, after: b1, household: household, now: now))

        // More than 3 hours apart (3h 5m): rejected
        let tooLate = b1.addingTimeInterval(3 * 3600 + 300)
        XCTAssertThrowsError(try DomainValidation.validatePhotoTimestamps(before: b1, after: tooLate, household: household, now: now))
    }

    func testAllFourAppThemesHaveDistinctMetadataAndIconMappings() {
        XCTAssertEqual(AppTheme.allCases.count, 4)
        XCTAssertNil(AppTheme.oceanMint.alternateIconName)
        XCTAssertEqual(AppTheme.sunnyFamily.alternateIconName, "AppIconSunny")
        XCTAssertEqual(AppTheme.royalBerry.alternateIconName, "AppIconRoyal")
        XCTAssertEqual(AppTheme.botanicalSage.alternateIconName, "AppIconSage")
        for theme in AppTheme.allCases {
            XCTAssertEqual(theme.swatches.count, 4)
            XCTAssertFalse(theme.name.isEmpty)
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
}
