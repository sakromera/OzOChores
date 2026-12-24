import SwiftUI

/// Asks an admin about their family and home, then suggests chores with rewards to review and add together.
struct ChoreSetupView: View {
    private enum Step: Hashable {
        case home, budget, review
    }

    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let household: Household

    @State private var path: [Step] = []
    @State private var answers: ChoreSetupAnswers
    @State private var budgetText: String
    @State private var smallText: String
    /// The answers `selected` was made for, so going back and forth keeps what the admin ticked.
    @State private var reviewed: ChoreSetupAnswers?
    @State private var selected: Set<String> = []
    @State private var customRates: [String: Int] = [:]
    @State private var editing: ChoreSuggestion?
    @State private var operation = OperationStatus()
    @FocusState private var typingAmount: Bool

    init(household: Household, answers: ChoreSetupAnswers?) {
        self.household = household
        let answers = answers ?? ChoreSetupAnswers()
        _answers = State(initialValue: answers)
        _budgetText = State(initialValue: answers.weeklyBudgetMinor.map { household.amountText($0) } ?? "")
        _smallText = State(initialValue: answers.smallChoreMinor.map { household.amountText($0) } ?? "")
    }

    var body: some View {
        NavigationStack(path: $path) {
            agesStep
                .toolbar { cancelButton }
                .navigationDestination(for: Step.self) { step in
                    Group {
                        switch step {
                        case .home: homeStep
                        case .budget: budgetStep
                        case .review: reviewStep
                        }
                    }
                    .toolbar { cancelButton }
                }
        }
        .interactiveDismissDisabled(!path.isEmpty)
        .onChange(of: household) { old, new in
            // These answers were about the other household.
            if !old.isSameHousehold(as: new) { dismiss() }
        }
        .sheet(item: $editing) { suggestion in
            ChoreRateEditor(household: household, template: suggestion.template, minor: rate(for: suggestion.template)) {
                customRates[suggestion.id] = $0
                selected.insert(suggestion.id)
            }
        }
    }

    private var cancelButton: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button("Cancel") { dismiss() }
                .disabled(operation.busy)
        }
    }

    private func bottomButton(_ title: String, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.headline)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .disabled(!enabled)
        .frame(maxWidth: 520)
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .background(.bar)
    }

    // MARK: - Questions

    private var agesStep: some View {
        List {
            Section {
                ForEach(AgeGroup.allCases) { age in
                    let isOn = answers.ages.contains(age)
                    Button {
                        answers.ages.formSymmetricDifference([age])
                    } label: {
                        HStack {
                            Text(age.title).foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                                .accessibilityHidden(true)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isOn ? .isSelected : [])
                }
            } header: {
                Text("How old are the kids doing chores?")
            } footer: {
                Text("Pick every age that fits, so chores that are too hard stay off the list. Your answers stay on this device.")
            }
        }
        .themedListBackground(themeManager.theme)
        .navigationTitle("Who does chores?")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            bottomButton("Next") { path.append(.home) }
        }
    }

    private var homeStep: some View {
        List {
            ForEach(HomeFeature.Group.allCases) { group in
                Section(group.rawValue) {
                    WrappingChipLayout {
                        ForEach(group.features) { feature in
                            SelectionChip(
                                title: feature.title,
                                symbol: feature.symbol,
                                selected: answers.home.contains(feature)
                            ) {
                                answers.home.formSymmetricDifference([feature])
                            }
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                    .listRowBackground(Color.clear)
                }
            }
        }
        .themedListBackground(themeManager.theme)
        .navigationTitle("What’s in your home?")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            bottomButton("Next") { path.append(.budget) }
        }
    }

    private var budgetStep: some View {
        let result = Result { try answersWithAmounts() }
        let current = try? result.get()
        let hasRates = ChoreRates.hasStandardRates(for: household.currency)
            || current?.weeklyBudgetMinor != nil || current?.smallChoreMinor != nil
        return Form {
            Section {
                amountField("Budget (optional)", text: $budgetText)
            } header: {
                Text("Weekly budget per child")
            } footer: {
                Text("Roughly what one child could earn in a week. It sets what chores pay and isn’t a limit.")
            }
            if asksSmallChore {
                Section {
                    amountField("Reward", text: $smallText)
                } header: {
                    Text("Or: what should one small chore pay?")
                } footer: {
                    Text("OzOChores has no usual rewards for \(household.currency), so fill in one of these two.")
                }
            }
            if case .failure(let error) = result {
                Section {
                    Label(error.localizedDescription, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            } else if let current, hasRates {
                let rates = ChoreRates(household: household, answers: current)
                Section {
                    LabeledContent("Small, like making a bed", value: household.money(rates.small))
                    LabeledContent("Medium, like dusting", value: household.money(rates.medium))
                    LabeledContent("Large, like mopping", value: household.money(rates.large))
                } header: {
                    Text("What chores will pay")
                } footer: {
                    Text(current.weeklyBudgetMinor != nil
                        ? "The budget covers about 5 small and 2 medium chores a week. You can change any chore’s reward next."
                        : "You can change any chore’s reward next.")
                }
            }
        }
        .themedListBackground(themeManager.theme)
        .keyboardDoneToolbar()
        .navigationTitle("What will chores pay?")
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            // The keyboard's own Done button would cover it.
            if !typingAmount {
                bottomButton("See my chores", enabled: current != nil && hasRates) {
                    if let current { showReview(current) }
                }
            }
        }
    }

    private func amountField(_ prompt: String, text: Binding<String>) -> some View {
        HStack {
            Text(household.currency)
                .foregroundStyle(.secondary)
                .font(.subheadline.weight(.medium))
            TextField(prompt, text: text)
                .keyboardType(.decimalPad)
                .focused($typingAmount)
        }
    }

    private var asksSmallChore: Bool {
        !ChoreRates.hasStandardRates(for: household.currency) && isBlank(budgetText)
    }

    private func isBlank(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func answersWithAmounts() throws -> ChoreSetupAnswers {
        var current = answers
        current.weeklyBudgetMinor = isBlank(budgetText) ? nil : try household.minorUnits(budgetText)
        current.smallChoreMinor = asksSmallChore && !isBlank(smallText) ? try household.minorUnits(smallText) : nil
        return current
    }

    private func showReview(_ current: ChoreSetupAnswers) {
        answers = current
        if reviewed?.ages != current.ages || reviewed?.home != current.home {
            selected = Set(suggestions.filter { $0.isPick && $0.status == .new }.map(\.id))
        }
        reviewed = current
        operation.error = nil
        path.append(.review)
    }

    // MARK: - Review

    private var suggestions: [ChoreSuggestion] {
        ChoreSuggester.suggestions(for: answers, in: household, existing: store.chores + store.archivedChores)
    }

    private func rate(for template: ChoreTemplate) -> Int {
        customRates[template.id] ?? ChoreRates(household: household, answers: answers)[template.effort]
    }

    private var reviewStep: some View {
        let suggestions = suggestions
        let picks = suggestions.filter { $0.isPick && $0.status == .new }
        let ideas = suggestions.filter { !$0.isPick && $0.status == .new }
        let added = suggestions.filter { $0.status == .added }
        let toAdd = (picks + ideas).filter { selected.contains($0.id) }
        return List {
            Section {
                if picks.isEmpty {
                    Text("Your list already has our top picks. There may be more ideas below.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                ForEach(picks) { row($0) }
            } header: {
                Text("Suggested for your home")
            } footer: {
                if !picks.isEmpty {
                    Text("Untick anything you don’t want, and tap a reward to change it. Ages are a guide: any child can submit any chore.")
                }
            }
            if !ideas.isEmpty {
                Section {
                    DisclosureGroup("More ideas (\(ideas.count))") {
                        ForEach(ideas) { row($0) }
                    }
                }
            }
            let archived = suggestions.compactMap { suggestion -> Chore? in
                if case .archived(let chore) = suggestion.status { return chore }
                return nil
            }
            if !archived.isEmpty {
                Section("Archived earlier") {
                    ForEach(archived) { chore in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(chore.title)
                                Text(household.money(chore.amountMinor))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Restore") {
                                operation.run { try await store.restoreChore(choreId: chore.id) }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(operation.busy)
                        }
                    }
                }
            }
            if !added.isEmpty {
                Section {
                    DisclosureGroup("Already in your list (\(added.count))") {
                        ForEach(added) { Text($0.template.title).foregroundStyle(.secondary) }
                    }
                }
            }
        }
        .themedListBackground(themeManager.theme)
        .navigationTitle("Your chores")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(operation.busy)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 0) {
                if operation.busy || operation.error != nil {
                    OperationFeedback(status: operation)
                        .font(.footnote)
                        .padding(.horizontal, 20)
                        .padding(.top, 10)
                        .frame(maxWidth: .infinity)
                        .background(.bar)
                }
                bottomButton(
                    toAdd.isEmpty ? "Save without adding chores" : "Add \(toAdd.count) chore\(toAdd.count == 1 ? "" : "s")",
                    enabled: !operation.busy
                ) {
                    finish(adding: toAdd.map(\.template))
                }
            }
        }
    }

    /// The answers also set the Marketplace's suggestions and rewards, so they're worth saving on their own.
    private func finish(adding templates: [ChoreTemplate]) {
        let chores = templates.map { template in
            Chore(
                id: template.choreID(in: household),
                title: template.title,
                amountMinor: rate(for: template),
                active: true,
                details: template.instructions,
                dailyLimit: template.dailyLimit,
                dailyLimitScope: template.dailyLimitScope
            )
        }
        operation.run {
            if !chores.isEmpty {
                try await store.addChores(chores, to: household)
            }
            store.saveChoreSetup(answers, household: household)
            dismiss()
        }
    }

    private func row(_ suggestion: ChoreSuggestion) -> some View {
        let template = suggestion.template
        let isOn = selected.contains(suggestion.id)
        let notes = [
            template.minimumAge > .little ? "Ages \(template.minimumAge.rawValue)+" : nil,
            template.dailyLimit.map { "Max \($0)/day · \(template.dailyLimitScope.shortLabel)" },
        ].compactMap { $0 }
        // Side by side, very large text would leave the name a letter or two per line.
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            Button {
                selected.formSymmetricDifference([suggestion.id])
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(template.title)
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)
                        Text(suggestion.reason)
                            .font(.caption)
                            .foregroundStyle(.tint)
                        if !notes.isEmpty {
                            Text(notes.joined(separator: " · "))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(isOn ? .isSelected : [])
            Button(household.money(rate(for: template))) { editing = suggestion }
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .buttonStyle(.bordered)
                .controlSize(.small)
                .fixedSize()
                .accessibilityLabel("Reward for \(template.title), \(household.money(rate(for: template)))")
                .accessibilityHint("Changes the reward")
        }
        .disabled(operation.busy)
    }
}

private struct ChoreRateEditor: View {
    @EnvironmentObject private var themeManager: ThemeManager
    @Environment(\.dismiss) private var dismiss
    let household: Household
    let template: ChoreTemplate
    let onSave: (Int) -> Void
    @State private var amount: String
    @State private var problem: String?
    @FocusState private var focused: Bool

    init(household: Household, template: ChoreTemplate, minor: Int, onSave: @escaping (Int) -> Void) {
        self.household = household
        self.template = template
        self.onSave = onSave
        _amount = State(initialValue: household.amountText(minor))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Text(household.currency)
                            .foregroundStyle(.secondary)
                            .font(.subheadline.weight(.medium))
                        TextField("Reward (\(household.currency))", text: $amount)
                            .keyboardType(.decimalPad)
                            .focused($focused)
                    }
                    if let problem {
                        Text(problem).font(.footnote).foregroundStyle(.red)
                    }
                } header: {
                    Text(template.title)
                } footer: {
                    Text(template.instructions)
                }
            }
            .themedListBackground(themeManager.theme)
            .navigationTitle("Change reward")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { focused = true }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        do {
                            onSave(try household.minorUnits(amount))
                            dismiss()
                        } catch {
                            problem = error.localizedDescription
                        }
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
