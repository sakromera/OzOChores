import SwiftUI

/// Lets parents change the family-wide rules stored on the household. Nothing changes until Save.
struct HouseRulesView: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    @Environment(\.dismiss) private var dismiss
    let household: Household
    @State private var original: HouseholdRules
    @State private var rules: HouseholdRules
    @State private var weekStartDay: Int
    @State private var quickFinishMinutes: Int
    private let originalQuickFinish: Int
    @State private var operation = OperationStatus()

    init(household: Household) {
        self.household = household
        _original = State(initialValue: household.rules)
        _rules = State(initialValue: household.rules)
        _weekStartDay = State(initialValue: household.rules.latestWeekStartDay)
        originalQuickFinish = household.rules.quickFinishMinutes ?? ShortTaskThresholdSettings.adminDefaultMinutes
        _quickFinishMinutes = State(initialValue: originalQuickFinish)
    }

    private var changes: [HouseholdRuleChange] {
        var result: [HouseholdRuleChange] = []
        if rules.maxPhotosPerSide != original.maxPhotosPerSide {
            result.append(.maxPhotosPerSide(rules.maxPhotosPerSide))
        }
        if rules.photoGapWarningHours != original.photoGapWarningHours {
            result.append(.photoGapWarningHours(rules.photoGapWarningHours))
        }
        if rules.lateSubmissionDays != original.lateSubmissionDays {
            result.append(.lateSubmissionDays(rules.lateSubmissionDays))
        }
        if rules.requireRejectionComment != original.requireRejectionComment {
            result.append(.requireRejectionComment(rules.requireRejectionComment))
        }
        if rules.largeRewardMultiplier != original.largeRewardMultiplier {
            result.append(.largeRewardMultiplier(rules.largeRewardMultiplier))
        }
        if weekStartDay != original.latestWeekStartDay {
            result.append(.weekStartDay(weekStartDay))
        }
        if quickFinishMinutes != originalQuickFinish {
            result.append(.quickFinishMinutes(quickFinishMinutes))
        }
        return result
    }

    var body: some View {
        let hasChanges = !changes.isEmpty

        Form {
            Section {
                Picker("Before and after photos", selection: $rules.maxPhotosPerSide) {
                    ForEach(Array(HouseholdRules.photosPerSideRange), id: \.self) { count in
                        Text(count == 1 ? "1 each" : "Up to \(count) each").tag(count)
                    }
                }
                Picker("Warn if photos are over", selection: $rules.photoGapWarningHours) {
                    Text("Never").tag(0)
                    ForEach([1, 2, 3, 4, 6, 12, 24], id: \.self) { hours in
                        Text("\(hours) hour\(hours == 1 ? "" : "s") apart").tag(hours)
                    }
                }
                Picker("Send chores within", selection: $rules.lateSubmissionDays) {
                    Text("No limit").tag(Int?.none)
                    Text("Same day").tag(Int?.some(0))
                    ForEach([1, 2, 3, 7, 14, 30], id: \.self) { days in
                        Text("\(days) day\(days == 1 ? "" : "s")").tag(Int?.some(days))
                    }
                }
            } header: {
                Text("Doing chores")
            } footer: {
                Text("The photo warning never stops a child from sending a chore. Chores from a paid week can’t be sent, even with no limit.")
            }

            Section {
                Toggle("Note needed to send back", isOn: $rules.requireRejectionComment)
                Picker("Flag chores finished in under", selection: $quickFinishMinutes) {
                    Text("Off").tag(0)
                    ForEach([2, 3, 5, 10, 15], id: \.self) { Text("\($0) min").tag($0) }
                }
                Picker("Double-check rewards over", selection: $rules.largeRewardMultiplier) {
                    Text("Never").tag(0)
                    ForEach([2, 3, 5, 10], id: \.self) { multiplier in
                        Text("\(multiplier)× usual").tag(multiplier)
                    }
                }
            } header: {
                Text("Reviewing")
            } footer: {
                Text("Flagged chores need a full look before they’re approved. You’re also asked to confirm a reward that’s this many times the usual one.")
            }

            Section {
                Picker("Weeks start on", selection: $weekStartDay) {
                    ForEach(1...7, id: \.self) { day in
                        Text(Household.weekdayName(day)).tag(day)
                    }
                }
            } header: {
                Text("Reward weeks")
            } footer: {
                Text(weekStartNote)
            }

            Section {
                OperationFeedback(status: operation)
            } footer: {
                Text("House rules apply to the whole family. Phones with an older version of the app don’t follow them until they’re updated.")
            }
        }
        .disabled(operation.busy)
        .themedListBackground(themeManager.theme)
        .navigationTitle("House rules")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(hasChanges || operation.busy)
        .interactiveDismissDisabled(hasChanges || operation.busy)
        .toolbar {
            if hasChanges {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(operation.busy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save).bold().disabled(operation.busy)
                }
            }
        }
    }

    /// Says when a new start day begins and how long the week before it is.
    private var weekStartNote: String {
        let now = Date()
        var preview = household
        if weekStartDay != original.latestWeekStartDay {
            preview.rules.scheduleWeekStart(weekStartDay, today: household.dayKey(for: now))
        }
        guard let change = preview.rules.weekStarts.last, change.from > household.dayKey(for: now),
              let start = preview.date(fromDayKey: change.from) else {
            return "A new start day begins with an upcoming week. Past and paid weeks never change."
        }
        let weekBefore = preview.weekRangeLabel(for: preview.week(containing: start.addingTimeInterval(-1)))
        return "Weeks start on \(Household.weekdayName(change.weekday)) from \(preview.dayLabel(for: start)). The week before that is \(weekBefore). Past and paid weeks never change."
    }

    private func save() {
        let edits = changes
        operation.run {
            try await store.updateHouseholdRules(edits)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            dismiss()
        }
    }
}
