import Foundation
import UserNotifications

enum AppNotificationRoute: Hashable, Codable, Sendable {
    case submission(id: String)
    case incident(id: String)
    case rewardWeek(memberUID: String, weekKey: String)
    case chore(id: String)
    case settings
    case home
    case rewards
    case chores

    private enum Keys {
        static let routeType = "ozo.routeType"
        static let householdKey = "ozo.householdKey"
        static let recipientUid = "ozo.recipientUid"
        static let submissionId = "ozo.submissionId"
        static let incidentId = "ozo.incidentId"
        static let memberUid = "ozo.memberUid"
        static let weekKey = "ozo.weekKey"
        static let choreId = "ozo.choreId"
    }

    func userInfo(householdKey: String?, recipientUid: String? = nil) -> [String: String] {
        var info: [String: String] = [:]
        if let householdKey, !householdKey.isEmpty {
            info[Keys.householdKey] = householdKey
        }
        if let recipientUid, !recipientUid.isEmpty {
            info[Keys.recipientUid] = recipientUid
        }
        switch self {
        case .submission(let id):
            info[Keys.routeType] = "submission"
            info[Keys.submissionId] = id
        case .incident(let id):
            info[Keys.routeType] = "incident"
            info[Keys.incidentId] = id
        case .rewardWeek(let memberUID, let weekKey):
            info[Keys.routeType] = "rewardWeek"
            info[Keys.memberUid] = memberUID
            info[Keys.weekKey] = weekKey
        case .chore(let id):
            info[Keys.routeType] = "chore"
            info[Keys.choreId] = id
        case .settings:
            info[Keys.routeType] = "settings"
        case .home:
            info[Keys.routeType] = "home"
        case .rewards:
            info[Keys.routeType] = "rewards"
        case .chores:
            info[Keys.routeType] = "chores"
        }
        return info
    }

    static func parse(
        userInfo: [AnyHashable: Any],
        identifier: String
    ) -> (route: AppNotificationRoute, householdKey: String?, recipientUid: String?)? {
        let householdKey = userInfo[Keys.householdKey] as? String
        let recipientUid = userInfo[Keys.recipientUid] as? String
        if let type = userInfo[Keys.routeType] as? String {
            switch type {
            case "submission":
                if let id = userInfo[Keys.submissionId] as? String, !id.isEmpty {
                    return (.submission(id: id), householdKey, recipientUid)
                }
            case "incident":
                if let id = userInfo[Keys.incidentId] as? String, !id.isEmpty {
                    return (.incident(id: id), householdKey, recipientUid)
                }
            case "rewardWeek":
                if let uid = userInfo[Keys.memberUid] as? String, !uid.isEmpty,
                   let week = userInfo[Keys.weekKey] as? String, !week.isEmpty {
                    return (.rewardWeek(memberUID: uid, weekKey: week), householdKey, recipientUid)
                }
            case "chore":
                if let id = userInfo[Keys.choreId] as? String, !id.isEmpty {
                    return (.chore(id: id), householdKey, recipientUid)
                }
            case "settings":
                return (.settings, householdKey, recipientUid)
            case "home":
                return (.home, householdKey, recipientUid)
            case "rewards":
                return (.rewards, householdKey, recipientUid)
            case "chores":
                return (.chores, householdKey, recipientUid)
            default:
                break
            }
        }
        // Legacy notifications lack household verification; route to safe top-level tab rather than deep-linking into an unverified record.
        if let legacyTab = parseLegacySafeTab(identifier) {
            return (legacyTab, nil, nil)
        }
        return nil
    }

    private static func parseLegacySafeTab(_ id: String) -> AppNotificationRoute? {
        if id.hasPrefix("admin-sub-") || id.hasPrefix("member-sub-") || id.hasPrefix("overflow-") {
            return .home
        }
        if id.hasPrefix("admin-paid-") || id.hasPrefix("member-paid-")
            || id.hasPrefix("admin-deduction-") || id.hasPrefix("member-deduction-")
            || id.hasPrefix("admin-adhoc-") || id.hasPrefix("member-adhoc-") {
            return .rewards
        }
        if id.hasPrefix("member-chore-") {
            return .chores
        }
        if id.hasPrefix("admin-member-join-") {
            return .settings
        }
        return nil
    }
}

struct PendingNotificationNavigation: Equatable, Sendable {
    let token: UUID
    let householdKey: String?
    let recipientUid: String?
    let route: AppNotificationRoute
}

@MainActor
final class NotificationRouteInbox: ObservableObject {
    static let shared = NotificationRouteInbox()
    @Published private(set) var pending: PendingNotificationNavigation?

    func receive(route: AppNotificationRoute, householdKey: String? = nil, recipientUid: String? = nil) {
        pending = PendingNotificationNavigation(
            token: UUID(),
            householdKey: householdKey,
            recipientUid: recipientUid,
            route: route
        )
    }

    func consume() -> PendingNotificationNavigation? {
        defer { pending = nil }
        return pending
    }
}

struct HouseholdChangeEvent: Equatable, Sendable {
    let id: String
    let title: String
    let body: String
    let route: AppNotificationRoute
    let householdKey: String?
    let recipientUid: String?

    init(
        id: String,
        title: String,
        body: String,
        route: AppNotificationRoute = .home,
        householdKey: String? = nil,
        recipientUid: String? = nil
    ) {
        self.id = id
        self.title = title
        self.body = body
        self.route = route
        self.householdKey = householdKey
        self.recipientUid = recipientUid
    }
}

/// Pure diff engine that computes human-friendly notifications when household data changes from another device.
enum HouseholdChangeDetector {
    static func detect(previous: HouseholdSnapshot, current: HouseholdSnapshot) -> [HouseholdChangeEvent] {
        guard previous.uid == current.uid, previous.household.instanceKey == current.household.instanceKey else {
            return []
        }

        let household = current.household
        let householdKey = household.instanceKey
        let me = current.uid
        let nameByID = Dictionary(uniqueKeysWithValues: current.members.map { ($0.id, $0.displayName) })
        let memberName: (String) -> String = { uid in nameByID[uid] ?? "A family member" }
        var events: [HouseholdChangeEvent] = []

        func appendEvent(id: String, title: String, body: String, route: AppNotificationRoute) {
            events.append(HouseholdChangeEvent(
                id: id,
                title: title,
                body: body,
                route: route,
                householdKey: householdKey,
                recipientUid: me
            ))
        }

        let prevSubs = Dictionary(uniqueKeysWithValues: previous.submissions.map { ($0.id, $0) })
        let prevMembers = Dictionary(uniqueKeysWithValues: previous.members.map { ($0.id, $0) })
        let prevChores = Dictionary(uniqueKeysWithValues: previous.chores.map { ($0.id, $0) })
        let prevPayouts = Dictionary(uniqueKeysWithValues: previous.payouts.map { ($0.id, $0) })
        let prevDeductions = Dictionary(uniqueKeysWithValues: previous.deductions.map { ($0.id, $0) })
        let currentDeductions = Dictionary(uniqueKeysWithValues: current.deductions.map { ($0.id, $0) })
        let prevAdHoc = Dictionary(uniqueKeysWithValues: previous.adHocRewards.map { ($0.id, $0) })

        let prevIncidents = Dictionary(uniqueKeysWithValues: previous.incidents.map { ($0.id, $0) })
        for incident in current.incidents where prevIncidents[incident.id]?.status != incident.status {
            guard (incident.reviewedByUid ?? incident.createdByUid) != me else { continue }
            // Undone before this device ever saw it, so nothing moved in the end.
            if incident.status == .approved,
               current.adHocRewards.contains(where: { $0.incidentId == incident.id && $0.isReversed }) { continue }
            guard let text = incidentText(incident, me: me, isAdmin: current.member.isAdmin, household: household, name: memberName) else { continue }
            appendEvent(
                id: "incident-\(incident.id)-\(incident.status.rawValue)",
                title: text.title,
                body: text.body,
                route: .incident(id: incident.id)
            )
        }

        if current.member.isAdmin {
            // Admin notifications: new/updated member submissions, new members joining,
            // and actions taken by another admin (approvals, rejections, deductions, payouts).
            for sub in current.submissions where sub.uid != me && sub.uid != household.adminUid {
                let old = prevSubs[sub.id]
                if sub.status == .pending {
                    if let old {
                        if old.status == .pending && sub.revision > old.revision {
                            appendEvent(
                                id: "admin-sub-edit-\(sub.id)-\(sub.revision)",
                                title: "\(memberName(sub.uid)) updated \(sub.title)",
                                body: "Completion time was updated and is awaiting review.",
                                route: .submission(id: sub.id)
                            )
                        }
                    } else {
                        appendEvent(
                            id: "admin-sub-new-\(sub.id)",
                            title: "\(memberName(sub.uid)) submitted \(sub.title)",
                            body: "Reward: \(household.money(sub.amountMinor)). Tap to review Before & After photos.",
                            route: .submission(id: sub.id)
                        )
                    }
                } else if sub.status == .approved && old?.status != .approved && sub.reviewedByUid != me {
                    let actor = sub.reviewedByUid.flatMap { nameByID[$0] }
                    let title = actor.map { "\($0) approved \(memberName(sub.uid))’s \(sub.title)" }
                        ?? "\(memberName(sub.uid))’s \(sub.title) was approved"
                    let detail = sub.displayComment.map { "Reward: \(household.money(sub.amountMinor)) · Note: \($0)" }
                        ?? "Reward: \(household.money(sub.amountMinor))."
                    appendEvent(
                        id: "admin-sub-approved-\(sub.id)-\(sub.revision)",
                        title: title,
                        body: detail,
                        route: .submission(id: sub.id)
                    )
                } else if sub.status == .approved && old?.status == .approved && old?.amountMinor != sub.amountMinor && sub.reviewedByUid != me {
                    let actor = sub.reviewedByUid.flatMap { nameByID[$0] }
                    let oldAmt = household.money(old?.amountMinor ?? sub.usualAmountMinor)
                    let newAmt = household.money(sub.amountMinor)
                    let title = actor.map { "\($0) updated reward for \(memberName(sub.uid))’s \(sub.title)" }
                        ?? "Reward updated for \(memberName(sub.uid))’s \(sub.title)"
                    appendEvent(
                        id: "admin-sub-amount-\(sub.id)-\(sub.revision)",
                        title: title,
                        body: "\(oldAmt) → \(newAmt).",
                        route: .submission(id: sub.id)
                    )
                } else if sub.status == .rejected && old?.status != .rejected && sub.reviewedByUid != me {
                    let actor = sub.reviewedByUid.flatMap { nameByID[$0] }
                    let title = actor.map { "\($0) rejected \(memberName(sub.uid))’s \(sub.title)" }
                        ?? "\(memberName(sub.uid))’s \(sub.title) was rejected"
                    let detail = sub.displayComment.map { "Note: \($0)" } ?? "Marked for another look."
                    appendEvent(
                        id: "admin-sub-rejected-\(sub.id)-\(sub.revision)",
                        title: title,
                        body: detail,
                        route: .submission(id: sub.id)
                    )
                }
            }

            for deduction in current.deductions where deduction.createdByUid != me && prevDeductions[deduction.id] == nil {
                let actor = !deduction.createdByUid.isEmpty ? nameByID[deduction.createdByUid] : nil
                let amount = household.money(deduction.amountMinor)
                let title: String
                if deduction.isPayment {
                    title = actor.map { "\($0) paid \(memberName(deduction.uid)) \(amount)" }
                        ?? "\(memberName(deduction.uid)) was paid \(amount)"
                } else {
                    title = actor.map { "\($0) recorded a deduction for \(memberName(deduction.uid))" }
                        ?? "Deduction recorded for \(memberName(deduction.uid))"
                }
                appendEvent(
                    id: "admin-deduction-new-\(deduction.id)",
                    title: title,
                    body: deduction.isPayment
                        ? "\(deduction.reason) · \(household.weekRangeLabel(for: deduction.week)) stays open."
                        : "-\(amount) · \(deduction.reason)",
                    route: .rewardWeek(memberUID: deduction.uid, weekKey: deduction.week)
                )
            }

            for oldDeduction in previous.deductions where currentDeductions[oldDeduction.id] == nil {
                appendEvent(
                    id: "admin-deduction-removed-\(oldDeduction.id)",
                    title: "\(oldDeduction.isPayment ? "Payment undone" : "Deduction removed") for \(memberName(oldDeduction.uid))",
                    body: oldDeduction.isPayment
                        ? "\(household.money(oldDeduction.amountMinor)) no longer counts as paid for \(household.weekRangeLabel(for: oldDeduction.week))."
                        : "+\(household.money(oldDeduction.amountMinor)) · \(oldDeduction.reason) was removed.",
                    route: .rewardWeek(memberUID: oldDeduction.uid, weekKey: oldDeduction.week)
                )
            }

            for reward in current.adHocRewards {
                let old = prevAdHoc[reward.id]
                // The incident itself is announced instead, and undoing it is announced once rather than for each side.
                if reward.incidentId != nil && (!reward.isReversed || old == nil || reward.amountMinor > 0) { continue }
                if old == nil && reward.isReversed {
                    if reward.reversedByUid != me && reward.createdByUid != me {
                        let detail = (reward.reversalReason?.isEmpty == false)
                            ? "\(reward.reason) (\(household.signedMoney(reward.amountMinor))) · Reversed: \(reward.reversalReason!)"
                            : "\(reward.reason) (\(household.signedMoney(reward.amountMinor))) was reversed."
                        appendEvent(
                            id: "admin-adhoc-reversed-\(reward.id)",
                            title: "Ad-hoc reward reversed for \(memberName(reward.uid))",
                            body: detail,
                            route: reward.incidentId.map { .incident(id: $0) } ?? .rewardWeek(memberUID: reward.uid, weekKey: reward.week)
                        )
                    }
                } else if old == nil && reward.createdByUid != me {
                    let actor = !reward.createdByUid.isEmpty ? nameByID[reward.createdByUid] : nil
                    let title: String
                    if reward.amountMinor >= 0 {
                        title = actor.map { "\($0) gave \(memberName(reward.uid)) a bonus" }
                            ?? "Bonus reward for \(memberName(reward.uid))"
                    } else {
                        title = actor.map { "\($0) recorded a deduction for \(memberName(reward.uid))" }
                            ?? "Deduction recorded for \(memberName(reward.uid))"
                    }
                    appendEvent(
                        id: "admin-adhoc-new-\(reward.id)",
                        title: title,
                        body: "\(household.signedMoney(reward.amountMinor)) · \(reward.reason)",
                        route: .rewardWeek(memberUID: reward.uid, weekKey: reward.week)
                    )
                } else if reward.isReversed && old?.isReversed != true && reward.reversedByUid != me {
                    let actor = reward.reversedByUid.flatMap { nameByID[$0] }
                    let title = actor.map { "\($0) reversed an ad-hoc reward for \(memberName(reward.uid))" }
                        ?? "Ad-hoc reward reversed for \(memberName(reward.uid))"
                    let detail = (reward.reversalReason?.isEmpty == false)
                        ? "\(household.signedMoney(-reward.amountMinor)) · \(reward.reversalReason!)"
                        : "\(household.signedMoney(-reward.amountMinor)) · \(reward.reason)"
                    appendEvent(
                        id: "admin-adhoc-reversed-\(reward.id)",
                        title: title,
                        body: detail,
                        route: reward.incidentId.map { .incident(id: $0) } ?? .rewardWeek(memberUID: reward.uid, weekKey: reward.week)
                    )
                }
            }

            for payout in current.payouts where payout.state == "paid" && prevPayouts[payout.id]?.state != "paid" && payout.paidByUid != me {
                let actor = payout.paidByUid.flatMap { nameByID[$0] }
                let amount = payout.paidMinor ?? payout.lockedMinor ?? 0
                let title = actor.map { "\($0) marked \(memberName(payout.uid))’s week paid" }
                    ?? "\(memberName(payout.uid))’s week was marked paid"
                let methodSuffix = payout.paymentMethod.map { " via \($0.displayName)" } ?? ""
                // Nothing is left to send when a week was fully paid before it closed.
                let detail = amount > 0 ? "\(household.money(amount))\(methodSuffix)" : "Everything was paid during the week"
                appendEvent(
                    id: "admin-paid-\(payout.id)",
                    title: title,
                    body: "\(detail) · \(household.weekRangeLabel(for: payout.week)).",
                    route: .rewardWeek(memberUID: payout.uid, weekKey: payout.week)
                )
            }

            for person in current.members where person.id != me && person.active {
                let wasActive = prevMembers[person.id]?.active == true
                if !wasActive {
                    appendEvent(
                        id: "admin-member-join-\(person.id)",
                        title: "\(person.displayName) joined \(household.name)",
                        body: "They can now choose chores and submit proof photos.",
                        route: .settings
                    )
                }
            }
        } else {
            // Member notifications: own submission decisions, paid weeks, and chore catalog updates.
            for sub in current.submissions where sub.uid == me {
                let old = prevSubs[sub.id]
                if sub.status == .approved && old?.status != .approved {
                    let body = sub.displayComment.map { "\(sub.title) was approved · Note: \($0)" }
                        ?? "\(sub.title) was approved toward your weekly reward."
                    appendEvent(
                        id: "member-sub-approved-\(sub.id)-\(sub.revision)",
                        title: "Chore approved! +\(household.money(sub.amountMinor))",
                        body: body,
                        route: .submission(id: sub.id)
                    )
                } else if sub.status == .approved && old?.status == .approved && old?.amountMinor != sub.amountMinor {
                    let oldAmt = household.money(old?.amountMinor ?? sub.usualAmountMinor)
                    let newAmt = household.money(sub.amountMinor)
                    let body = sub.displayComment.map { "\(sub.title): \(oldAmt) → \(newAmt) · Note: \($0)" }
                        ?? "\(sub.title) reward changed from \(oldAmt) to \(newAmt)."
                    appendEvent(
                        id: "member-sub-amount-\(sub.id)-\(sub.revision)",
                        title: "Reward updated: \(newAmt)",
                        body: body,
                        route: .submission(id: sub.id)
                    )
                } else if sub.status == .rejected && old?.status != .rejected {
                    let detail: String
                    if let comment = sub.displayComment {
                        detail = "Note: \(comment)"
                    } else {
                        detail = "Tap Activity to view details or submit again."
                    }
                    appendEvent(
                        id: "member-sub-rejected-\(sub.id)-\(sub.revision)",
                        title: "\(sub.title) needs another look",
                        body: detail,
                        route: .submission(id: sub.id)
                    )
                }
            }

            for payout in current.payouts where payout.uid == me && payout.state == "paid" {
                if prevPayouts[payout.id]?.state != "paid" {
                    let amount = payout.paidMinor ?? payout.lockedMinor ?? 0
                    let methodSuffix = payout.paymentMethod.map { " via \($0.displayName)" } ?? ""
                    let range = household.weekRangeLabel(for: payout.week)
                    appendEvent(
                        id: "member-paid-\(payout.id)",
                        title: amount > 0 ? "Reward paid: \(household.money(amount))" : "Week closed: \(range)",
                        body: amount > 0 ? "\(range) was marked paid\(methodSuffix)." : "You were already paid everything for this week.",
                        route: .rewardWeek(memberUID: me, weekKey: payout.week)
                    )
                }
            }

            for deduction in current.deductions where deduction.uid == me {
                if prevDeductions[deduction.id] == nil {
                    let amount = household.money(deduction.amountMinor)
                    let range = household.weekRangeLabel(for: deduction.week)
                    appendEvent(
                        id: "member-deduction-new-\(deduction.id)",
                        title: deduction.isPayment ? "Reward paid: \(amount)" : "Reward deduction: -\(amount)",
                        body: deduction.isPayment
                            ? "\(deduction.reason). \(range) is still open, so keep earning."
                            : "\(deduction.reason) · \(range)",
                        route: .rewardWeek(memberUID: me, weekKey: deduction.week)
                    )
                }
            }

            for oldDeduction in previous.deductions where oldDeduction.uid == me {
                if currentDeductions[oldDeduction.id] == nil {
                    let amount = household.money(oldDeduction.amountMinor)
                    let range = household.weekRangeLabel(for: oldDeduction.week)
                    appendEvent(
                        id: "member-deduction-removed-\(oldDeduction.id)",
                        title: oldDeduction.isPayment ? "Payment undone: \(amount)" : "Deduction removed: +\(amount)",
                        body: oldDeduction.isPayment
                            ? "It no longer counts as paid for \(range)."
                            : "\(oldDeduction.reason) was removed from \(range).",
                        route: .rewardWeek(memberUID: me, weekKey: oldDeduction.week)
                    )
                }
            }

            for reward in current.adHocRewards where reward.uid == me {
                let old = prevAdHoc[reward.id]
                if reward.incidentId != nil && !reward.isReversed { continue }
                if old == nil && reward.isReversed {
                    let detail = (reward.reversalReason?.isEmpty == false)
                        ? "\(reward.reason) (\(household.signedMoney(reward.amountMinor))) was reversed: \(reward.reversalReason!)"
                        : "\(reward.reason) (\(household.signedMoney(reward.amountMinor))) was granted and reversed."
                    appendEvent(
                        id: "member-adhoc-reversed-\(reward.id)",
                        title: "Ad-hoc reward reversed",
                        body: detail,
                        route: reward.incidentId.map { .incident(id: $0) } ?? .rewardWeek(memberUID: me, weekKey: reward.week)
                    )
                } else if old == nil {
                    let actor = !reward.createdByUid.isEmpty ? nameByID[reward.createdByUid] : nil
                    let prefix = reward.amountMinor >= 0 ? "Bonus reward" : "Reward deduction"
                    let fromText = actor.map { "From \($0): " } ?? ""
                    appendEvent(
                        id: "member-adhoc-new-\(reward.id)",
                        title: "\(prefix): \(household.signedMoney(reward.amountMinor))",
                        body: "\(fromText)\(reward.reason) · \(household.weekRangeLabel(for: reward.week))",
                        route: .rewardWeek(memberUID: me, weekKey: reward.week)
                    )
                } else if reward.isReversed && old?.isReversed != true {
                    let detail = (reward.reversalReason?.isEmpty == false)
                        ? "\(reward.reversalReason!) · \(household.weekRangeLabel(for: reward.week))"
                        : "\(reward.reason) · \(household.weekRangeLabel(for: reward.week))"
                    appendEvent(
                        id: "member-adhoc-reversed-\(reward.id)",
                        title: "Reward reversed: \(household.signedMoney(-reward.amountMinor))",
                        body: detail,
                        route: reward.incidentId.map { .incident(id: $0) } ?? .rewardWeek(memberUID: me, weekKey: reward.week)
                    )
                }
            }

            let newChores = current.chores.filter { $0.active && prevChores[$0.id] == nil }
            if newChores.count > 1 {
                let ids = newChores.map(\.id).sorted().joined(separator: "|")
                let names = newChores.prefix(2).map(\.title).joined(separator: ", ")
                let more = newChores.count - 2
                appendEvent(
                    id: "member-chores-new-\(DomainValidation.sha256Hex(Data(ids.utf8)).prefix(16))",
                    title: "\(newChores.count) new chores available",
                    body: more > 0 ? "\(names), and \(more) more" : names,
                    route: .chores
                )
            }
            for chore in current.chores where chore.active {
                if let old = prevChores[chore.id] {
                    if !old.active {
                        appendEvent(
                            id: "member-chore-restored-\(chore.id)",
                            title: "Chore available: \(chore.title)",
                            body: "Reward: \(household.money(chore.amountMinor)).",
                            route: .chore(id: chore.id)
                        )
                    } else if old.amountMinor != chore.amountMinor {
                        appendEvent(
                            id: "member-chore-updated-\(chore.id)-\(chore.amountMinor)",
                            title: "Chore updated: \(chore.title)",
                            body: "Reward: \(household.money(chore.amountMinor)).",
                            route: .chore(id: chore.id)
                        )
                    }
                } else if newChores.count == 1 {
                    appendEvent(
                        id: "member-chore-new-\(chore.id)",
                        title: "New chore available",
                        body: "\(chore.title) · \(household.money(chore.amountMinor))",
                        route: .chore(id: chore.id)
                    )
                }
            }
        }

        return events
    }

    private static func incidentText(
        _ incident: Incident,
        me: String,
        isAdmin: Bool,
        household: Household,
        name: (String) -> String
    ) -> (title: String, body: String)? {
        let accused = name(incident.accusedUid)
        let amount = household.money(incident.amountMinor)
        let category = incident.category == .bonus ? incident.summary : incident.category.title
        let note = incident.adminComment.map { " · Note: \($0)" } ?? ""
        guard isAdmin || incident.involves(me) else { return nil }
        let isAccused = incident.accusedUid == me
        guard let affected = incident.affectedUid.map(name) else {
            return (isAdmin ? "\(amount) deducted from \(accused)" : "Reward deduction: -\(amount)", incident.summary)
        }
        switch incident.status {
        case .pending:
            if isAdmin { return ("\(affected) reported \(accused)", "\(category) · about \(amount). Tap to review.") }
            return isAccused ? ("\(affected) reported you", "\(category) · about \(amount). An admin will decide.") : nil
        case .approved:
            if isAdmin { return ("\(amount) moved from \(accused) to \(affected)", "\(category)\(note)") }
            return isAccused
                ? ("\(amount) went to \(affected)", "\(category)\(note)")
                : ("You got \(amount) from \(accused)", "\(category)\(note)")
        case .rejected:
            if isAdmin { return ("\(affected)’s report about \(accused) was rejected", "\(category)\(note)") }
            return isAccused
                ? ("\(affected)’s report about you was rejected", "No money was moved. \(category)\(note)")
                : ("Your report about \(accused) was rejected", "No money was moved. \(category)\(note)")
        }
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
            content.userInfo = event.route.userInfo(householdKey: event.householdKey, recipientUid: event.recipientUid)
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
            content.userInfo = summary.route.userInfo(householdKey: summary.householdKey, recipientUid: summary.recipientUid)
            let request = UNNotificationRequest(identifier: summary.id, content: content, trigger: nil)
            try? await center.add(request)
        }
    }

    nonisolated static func overflowSummary(for remaining: [HouseholdChangeEvent]) -> HouseholdChangeEvent {
        let preview = remaining.prefix(2).map(\.title).joined(separator: " · ")
        let idSuffix = remaining.map(\.id).joined(separator: "|")
        let digest = String(DomainValidation.sha256Hex(Data(idSuffix.utf8)).prefix(16))
        let summaryRoute: AppNotificationRoute = {
            let allRewards = !remaining.isEmpty && remaining.allSatisfy {
                switch $0.route {
                case .rewardWeek, .rewards: true
                default: false
                }
            }
            if allRewards { return .rewards }
            let allChores = !remaining.isEmpty && remaining.allSatisfy {
                switch $0.route {
                case .chore, .chores: true
                default: false
                }
            }
            if allChores { return .chores }
            return .home
        }()
        return HouseholdChangeEvent(
            id: "overflow-\(digest)",
            title: "\(remaining.count) more updates in OzOChores",
            body: preview.isEmpty ? "Open OzOChores to see the latest family activity." : preview,
            route: summaryRoute,
            householdKey: remaining.first?.householdKey,
            recipientUid: remaining.first?.recipientUid
        )
    }

    func updateBadge(pendingReviewCount: Int, isAdmin: Bool) async {
        let status = await center.notificationSettings().authorizationStatus
        guard status == .authorized || status == .provisional || status == .ephemeral else { return }
        let count = isAdmin ? max(0, pendingReviewCount) : 0
        try? await center.setBadgeCount(count)
    }
}
