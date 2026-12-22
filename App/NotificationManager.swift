import Foundation
import UserNotifications

struct HouseholdChangeEvent: Equatable, Sendable {
    let id: String
    let title: String
    let body: String
}

/// Pure diff engine that computes human-friendly notifications when household data changes from another device.
enum HouseholdChangeDetector {
    static func detect(previous: HouseholdSnapshot, current: HouseholdSnapshot) -> [HouseholdChangeEvent] {
        guard previous.uid == current.uid, previous.household.id == current.household.id else {
            return []
        }

        let household = current.household
        let me = current.uid
        let nameByID = Dictionary(uniqueKeysWithValues: current.members.map { ($0.id, $0.displayName) })
        let memberName: (String) -> String = { uid in nameByID[uid] ?? "A family member" }
        var events: [HouseholdChangeEvent] = []

        let prevSubs = Dictionary(uniqueKeysWithValues: previous.submissions.map { ($0.id, $0) })
        let prevMembers = Dictionary(uniqueKeysWithValues: previous.members.map { ($0.id, $0) })
        let prevChores = Dictionary(uniqueKeysWithValues: previous.chores.map { ($0.id, $0) })
        let prevPayouts = Dictionary(uniqueKeysWithValues: previous.payouts.map { ($0.id, $0) })
        let prevDeductions = Dictionary(uniqueKeysWithValues: previous.deductions.map { ($0.id, $0) })
        let currentDeductions = Dictionary(uniqueKeysWithValues: current.deductions.map { ($0.id, $0) })

        if current.member.isAdmin {
            // Admin notifications: new/updated member submissions, new members joining,
            // and actions taken by another admin (approvals, rejections, deductions, payouts).
            for sub in current.submissions where sub.uid != me && sub.uid != household.adminUid {
                let old = prevSubs[sub.id]
                if sub.status == .pending {
                    if let old {
                        if old.status == .pending && sub.revision > old.revision {
                            events.append(HouseholdChangeEvent(
                                id: "admin-sub-edit-\(sub.id)-\(sub.revision)",
                                title: "\(memberName(sub.uid)) updated \(sub.title)",
                                body: "Completion time was updated and is awaiting review."
                            ))
                        }
                    } else {
                        events.append(HouseholdChangeEvent(
                            id: "admin-sub-new-\(sub.id)",
                            title: "\(memberName(sub.uid)) submitted \(sub.title)",
                            body: "Reward: \(household.money(sub.amountMinor)). Tap to review Before & After photos."
                        ))
                    }
                } else if sub.status == .approved && old?.status != .approved && sub.reviewedByUid != me {
                    let actor = sub.reviewedByUid.flatMap { nameByID[$0] }
                    let title = actor.map { "\($0) approved \(memberName(sub.uid))’s \(sub.title)" }
                        ?? "\(memberName(sub.uid))’s \(sub.title) was approved"
                    events.append(HouseholdChangeEvent(
                        id: "admin-sub-approved-\(sub.id)-\(sub.revision)",
                        title: title,
                        body: "Reward: \(household.money(sub.amountMinor))."
                    ))
                } else if sub.status == .rejected && old?.status != .rejected && sub.reviewedByUid != me {
                    let actor = sub.reviewedByUid.flatMap { nameByID[$0] }
                    let title = actor.map { "\($0) rejected \(memberName(sub.uid))’s \(sub.title)" }
                        ?? "\(memberName(sub.uid))’s \(sub.title) was rejected"
                    let detail = (sub.rejectionReason?.isEmpty == false)
                        ? "Note: \(sub.rejectionReason!)"
                        : "Marked for another look."
                    events.append(HouseholdChangeEvent(
                        id: "admin-sub-rejected-\(sub.id)-\(sub.revision)",
                        title: title,
                        body: detail
                    ))
                }
            }

            for deduction in current.deductions where deduction.createdByUid != me && prevDeductions[deduction.id] == nil {
                let actor = !deduction.createdByUid.isEmpty ? nameByID[deduction.createdByUid] : nil
                let title = actor.map { "\($0) recorded a deduction for \(memberName(deduction.uid))" }
                    ?? "Deduction recorded for \(memberName(deduction.uid))"
                events.append(HouseholdChangeEvent(
                    id: "admin-deduction-new-\(deduction.id)",
                    title: title,
                    body: "-\(household.money(deduction.amountMinor)) · \(deduction.reason)"
                ))
            }

            for oldDeduction in previous.deductions where currentDeductions[oldDeduction.id] == nil {
                events.append(HouseholdChangeEvent(
                    id: "admin-deduction-removed-\(oldDeduction.id)",
                    title: "Deduction removed for \(memberName(oldDeduction.uid))",
                    body: "+\(household.money(oldDeduction.amountMinor)) · \(oldDeduction.reason) was removed."
                ))
            }

            for payout in current.payouts where payout.state == "paid" && prevPayouts[payout.id]?.state != "paid" && payout.paidByUid != me {
                let actor = payout.paidByUid.flatMap { nameByID[$0] }
                let amount = payout.paidMinor ?? payout.lockedMinor ?? 0
                let title = actor.map { "\($0) marked \(memberName(payout.uid))’s week paid" }
                    ?? "\(memberName(payout.uid))’s week was marked paid"
                events.append(HouseholdChangeEvent(
                    id: "admin-paid-\(payout.id)",
                    title: title,
                    body: "\(household.money(amount)) · \(household.weekRangeLabel(for: payout.week))."
                ))
            }

            for person in current.members where person.id != me && person.active {
                let wasActive = prevMembers[person.id]?.active == true
                if !wasActive {
                    events.append(HouseholdChangeEvent(
                        id: "admin-member-join-\(person.id)",
                        title: "\(person.displayName) joined \(household.name)",
                        body: "They can now choose chores and submit proof photos."
                    ))
                }
            }
        } else {
            // Member notifications: own submission decisions, paid weeks, and chore catalog updates.
            for sub in current.submissions where sub.uid == me {
                let old = prevSubs[sub.id]
                if sub.status == .approved && old?.status != .approved {
                    events.append(HouseholdChangeEvent(
                        id: "member-sub-approved-\(sub.id)-\(sub.revision)",
                        title: "Chore approved! +\(household.money(sub.amountMinor))",
                        body: "\(sub.title) was approved toward your weekly reward."
                    ))
                } else if sub.status == .rejected && old?.status != .rejected {
                    let detail: String
                    if let reason = sub.rejectionReason, !reason.isEmpty {
                        detail = "Note: \(reason)"
                    } else {
                        detail = "Tap Activity to view details or submit again."
                    }
                    events.append(HouseholdChangeEvent(
                        id: "member-sub-rejected-\(sub.id)-\(sub.revision)",
                        title: "\(sub.title) needs another look",
                        body: detail
                    ))
                }
            }

            for payout in current.payouts where payout.uid == me && payout.state == "paid" {
                if prevPayouts[payout.id]?.state != "paid" {
                    let amount = payout.paidMinor ?? payout.lockedMinor ?? 0
                    events.append(HouseholdChangeEvent(
                        id: "member-paid-\(payout.id)",
                        title: "Reward paid: \(household.money(amount))",
                        body: "\(household.weekRangeLabel(for: payout.week)) was marked paid."
                    ))
                }
            }

            for deduction in current.deductions where deduction.uid == me {
                if prevDeductions[deduction.id] == nil {
                    events.append(HouseholdChangeEvent(
                        id: "member-deduction-new-\(deduction.id)",
                        title: "Reward deduction: -\(household.money(deduction.amountMinor))",
                        body: "\(deduction.reason) · \(household.weekRangeLabel(for: deduction.week))"
                    ))
                }
            }

            for oldDeduction in previous.deductions where oldDeduction.uid == me {
                if currentDeductions[oldDeduction.id] == nil {
                    events.append(HouseholdChangeEvent(
                        id: "member-deduction-removed-\(oldDeduction.id)",
                        title: "Deduction removed: +\(household.money(oldDeduction.amountMinor))",
                        body: "\(oldDeduction.reason) was removed from \(household.weekRangeLabel(for: oldDeduction.week))."
                    ))
                }
            }

            for chore in current.chores where chore.active {
                if let old = prevChores[chore.id] {
                    if !old.active {
                        events.append(HouseholdChangeEvent(
                            id: "member-chore-restored-\(chore.id)",
                            title: "Chore available: \(chore.title)",
                            body: "Reward: \(household.money(chore.amountMinor))."
                        ))
                    } else if old.amountMinor != chore.amountMinor {
                        events.append(HouseholdChangeEvent(
                            id: "member-chore-updated-\(chore.id)-\(chore.amountMinor)",
                            title: "Chore updated: \(chore.title)",
                            body: "Reward: \(household.money(chore.amountMinor))."
                        ))
                    }
                } else {
                    events.append(HouseholdChangeEvent(
                        id: "member-chore-new-\(chore.id)",
                        title: "New chore available",
                        body: "\(chore.title) · \(household.money(chore.amountMinor))"
                    ))
                }
            }
        }

        return events
    }
}

@MainActor
final class HouseholdNotificationManager: ObservableObject {
    enum PushStatus: Equatable {
        case pending
        case active
        case failed(String)

        var label: String {
            switch self {
            case .pending: "Connecting…"
            case .active: "Active"
            case .failed: "Unavailable"
            }
        }
    }

    static let shared = HouseholdNotificationManager()
    @Published private(set) var pushStatus: PushStatus = .pending
    private let center = UNUserNotificationCenter.current()
    private var requestedThisLaunch = false

    func markPushRegistered() {
        pushStatus = .active
    }

    func markPushFailed(_ message: String) {
        pushStatus = .failed(message)
    }

    func requestAuthorizationIfNeeded() async -> UNAuthorizationStatus {
        let settings = await center.notificationSettings()
        if settings.authorizationStatus == .notDetermined && !requestedThisLaunch {
            requestedThisLaunch = true
            _ = try? await center.requestAuthorization(options: [.alert, .badge, .sound])
            return await center.notificationSettings().authorizationStatus
        }
        return settings.authorizationStatus
    }

    func requestAuthorizationExplicitly() async -> UNAuthorizationStatus {
        _ = try? await center.requestAuthorization(options: [.alert, .badge, .sound])
        return await center.notificationSettings().authorizationStatus
    }

    func authorizationStatus() async -> UNAuthorizationStatus {
        await center.notificationSettings().authorizationStatus
    }

    func post(events: [HouseholdChangeEvent]) async {
        guard !events.isEmpty else { return }
        let status = await center.notificationSettings().authorizationStatus
        guard status == .authorized || status == .provisional || status == .ephemeral else { return }

        // Post up to 4 individual alerts plus a summary alert when more arrive at once so none are silently dropped.
        let individual = events.count > 5 ? Array(events.prefix(4)) : events
        for event in individual {
            let content = UNMutableNotificationContent()
            content.title = event.title
            content.body = event.body
            content.sound = .default
            let request = UNNotificationRequest(identifier: event.id, content: content, trigger: nil)
            try? await center.add(request)
        }
        if events.count > 5 {
            let remaining = Array(events.dropFirst(4))
            let summary = Self.overflowSummary(for: remaining)
            let content = UNMutableNotificationContent()
            content.title = summary.title
            content.body = summary.body
            content.sound = .default
            let request = UNNotificationRequest(identifier: summary.id, content: content, trigger: nil)
            try? await center.add(request)
        }
    }

    nonisolated static func overflowSummary(for remaining: [HouseholdChangeEvent]) -> HouseholdChangeEvent {
        let preview = remaining.prefix(2).map(\.title).joined(separator: " · ")
        let idSuffix = remaining.map(\.id).joined(separator: "|")
        let digest = String(DomainValidation.sha256Hex(Data(idSuffix.utf8)).prefix(16))
        return HouseholdChangeEvent(
            id: "overflow-\(digest)",
            title: "\(remaining.count) more updates in OzOChores",
            body: preview.isEmpty ? "Open OzOChores to see the latest family activity." : preview
        )
    }

    func updateBadge(pendingReviewCount: Int, isAdmin: Bool) async {
        let status = await center.notificationSettings().authorizationStatus
        guard status == .authorized || status == .provisional || status == .ephemeral else { return }
        let count = isAdmin ? max(0, pendingReviewCount) : 0
        try? await center.setBadgeCount(count)
    }
}
