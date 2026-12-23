import MessageUI
import SwiftUI
import UIKit

struct MemberPayoutSetupSheet: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    @Environment(\.dismiss) private var dismiss

    let household: Household
    let targetMember: Member
    let isEditingSelf: Bool

    @State private var selectedMethod: PayoutMethodKind
    @State private var destinationText: String
    @State private var labelText: String
    @State private var originalSnapshot: MemberPayoutSnapshot
    @State private var showOtherMethods: Bool
    @State private var pasteFeedback: String?
    @State private var pendingConflictAction: PendingPayoutConflictAction?
    @State private var operation = OperationStatus()

    private enum PendingPayoutConflictAction {
        case save
        case clear
    }

    init(household: Household, targetMember: Member, isEditingSelf: Bool) {
        self.household = household
        self.targetMember = targetMember
        self.isEditingSelf = isEditingSelf

        let primary = PayoutMethodKind.primaryMethods(for: household.currency)
        let initialMethod = targetMember.payoutMethod ?? primary.first ?? .cash
        _selectedMethod = State(initialValue: initialMethod)
        _destinationText = State(initialValue: targetMember.payoutDestination ?? "")
        _labelText = State(initialValue: targetMember.payoutLabel ?? "")
        _originalSnapshot = State(initialValue: targetMember.payoutSnapshot)
        _showOtherMethods = State(initialValue: !primary.contains(initialMethod))
    }

    private var primaryMethods: [PayoutMethodKind] {
        PayoutMethodKind.primaryMethods(for: household.currency)
    }

    private var secondaryMethods: [PayoutMethodKind] {
        PayoutMethodKind.secondaryMethods(for: household.currency)
    }

    private var parsedPreview: ParsedPayoutInput? {
        try? PayoutInputParser.parse(
            method: selectedMethod,
            rawDestination: destinationText,
            rawLabel: selectedMethod.supportsCustomLabel ? labelText : nil
        )
    }

    var body: some View {
        Form {
            Section {
                ForEach(primaryMethods) { method in
                    methodRow(method)
                }
            } header: {
                Text("Recommended for \(household.currency)")
            } footer: {
                Text(isEditingSelf
                    ? "Your payout method is synced privately with your household in iCloud so admins can send your weekly rewards."
                    : "Choose how you prefer to send weekly rewards to \(targetMember.displayName).")
            }

            if !secondaryMethods.isEmpty {
                Section {
                    DisclosureGroup("Other methods", isExpanded: $showOtherMethods) {
                        ForEach(secondaryMethods) { method in
                            methodRow(method)
                        }
                    }
                }
            }

            if !selectedMethod.supportsCurrency(household.currency) {
                Section {
                    Label {
                        let expected = selectedMethod.supportedCurrencies?.sorted().joined(separator: "/") ?? "another currency"
                        Text("\(selectedMethod.displayName) sends \(expected) only, while this household tracks rewards in \(household.currency). Guided amount handoffs will be disabled for mismatched currencies.")
                            .font(.caption)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
            }

            if selectedMethod != .cash {
                Section {
                    if selectedMethod == .instapay {
                        TextField(
                            selectedMethod.destinationPlaceholder,
                            text: $destinationText,
                            axis: .vertical
                        )
                        .lineLimit(1...4)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    } else {
                        TextField(selectedMethod.destinationPlaceholder, text: $destinationText)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(keyboardType(for: selectedMethod))
                    }

                    if selectedMethod == .instapay || selectedMethod == .telda || selectedMethod == .customLink {
                        Button {
                            if let pasted = UIPasteboard.general.string, !pasted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                destinationText = pasted
                                pasteFeedback = "Pasted from clipboard"
                            } else {
                                pasteFeedback = "Clipboard is empty"
                            }
                        } label: {
                            Label("Paste from clipboard", systemImage: "doc.on.clipboard")
                                .font(.subheadline)
                        }
                    }

                    if let pasteFeedback {
                        Text(pasteFeedback)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if selectedMethod.supportsCustomLabel {
                        TextField(selectedMethod.labelPlaceholder, text: $labelText)
                        if !selectedMethod.quickLabelChips.isEmpty {
                            WrappingChipLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                                ForEach(selectedMethod.quickLabelChips, id: \.self) { chip in
                                    Button(chip) {
                                        labelText = chip
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                    .tint(labelText == chip ? .accentColor : .secondary)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }

                    if let preview = parsedPreview,
                       selectedMethod != .appleCash || !(preview.destination?.isEmpty ?? true) {
                        let config = MemberPayoutConfig(
                            method: preview.method,
                            destination: preview.destination,
                            label: preview.label
                        )
                        Label {
                            Text(previewDescription(for: preview, config: config))
                                .font(.caption)
                        } icon: {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                        }
                    }
                } header: {
                    Text(selectedMethod.destinationFieldTitle)
                } footer: {
                    Text(selectedMethod.shortHint)
                }
            }

            if originalSnapshot.method != nil {
                Section {
                    Button("Clear saved payout method", role: .destructive) {
                        clearSavedMethod(expectedPrevious: originalSnapshot)
                    }
                    .disabled(operation.busy)
                }
            }

            if operation.busy || operation.error != nil {
                Section {
                    OperationFeedback(status: operation)
                }
            }
        }
        .themedListBackground(themeManager.theme)
        .keyboardDoneToolbar()
        .navigationTitle(isEditingSelf ? "My Payout Method" : "\(targetMember.displayName)’s Payout")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
                    .disabled(operation.busy)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { save(expectedPrevious: originalSnapshot) }
                    .bold()
                    .disabled(operation.busy)
            }
        }
        .alert(
            "Updated on another device",
            isPresented: Binding(
                get: { pendingConflictAction != nil },
                set: { if !$0 { pendingConflictAction = nil } }
            ),
            presenting: pendingConflictAction
        ) { conflictAction in
            Button("Load latest") {
                reloadFromLatestStoreRecord()
            }
            Button(conflictAction == .clear ? "Clear anyway" : "Overwrite with mine", role: .destructive) {
                switch conflictAction {
                case .save:
                    save(expectedPrevious: nil)
                case .clear:
                    clearSavedMethod(expectedPrevious: nil)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("\(targetMember.displayName)’s payout method changed on another device while you were editing. Load the latest details or overwrite them with your change.")
        }
    }

    @ViewBuilder
    private func methodRow(_ method: PayoutMethodKind) -> some View {
        Button {
            selectMethod(method)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: method.systemImage)
                    .font(.title3)
                    .foregroundStyle(selectedMethod == method ? Color.accentColor : .secondary)
                    .frame(width: 26)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(method.displayName)
                            .foregroundStyle(.primary)
                            .font(.body.weight(selectedMethod == method ? .semibold : .regular))
                        if let badge = method.currencyBadge, !method.supportsCurrency(household.currency) {
                            Text(badge)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.15), in: Capsule())
                                .foregroundStyle(.orange)
                        }
                    }
                    Text(method.shortHint)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 8)
                if selectedMethod == method {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.tint)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func selectMethod(_ method: PayoutMethodKind) {
        guard method != selectedMethod else { return }
        selectedMethod = method
        pasteFeedback = nil
        operation.error = nil
        if method == originalSnapshot.method {
            destinationText = originalSnapshot.destination ?? ""
            labelText = originalSnapshot.label ?? ""
        } else {
            destinationText = ""
            labelText = ""
        }
    }

    private func keyboardType(for method: PayoutMethodKind) -> UIKeyboardType {
        switch method {
        case .mobileWallet: .phonePad
        case .customLink: .URL
        default: .default
        }
    }

    private func previewDescription(for preview: ParsedPayoutInput, config: MemberPayoutConfig) -> String {
        switch preview.method {
        case .instapay:
            if let dest = preview.destination,
               let (_, ipa) = PayoutInputParser.validatedInstaPayURL(from: dest) {
                return "Verified InstaPay Share Link · \(ipa)"
            }
            return "InstaPay address · \(preview.destination ?? "")"
        case .telda:
            if let dest = preview.destination,
               let (_, handleLabel) = PayoutInputParser.validatedTeldaURL(from: dest) {
                return "Verified Telda link\(handleLabel.map { " · \($0)" } ?? "")"
            }
            return "Telda · \(preview.destination ?? "")"
        default:
            return "Saved as \(config.summaryText)"
        }
    }

    private func save(expectedPrevious: MemberPayoutSnapshot?) {
        operation.run {
            // Validate raw input locally first so errors surface immediately, then pass raw input
            // to the backend so preview and persisted parsing use the exact same canonical path.
            _ = try PayoutInputParser.parse(
                method: selectedMethod,
                rawDestination: destinationText,
                rawLabel: selectedMethod.supportsCustomLabel ? labelText : nil
            )
            do {
                try await store.updateMemberPayout(
                    memberId: targetMember.id,
                    method: selectedMethod,
                    destination: destinationText,
                    label: selectedMethod.supportsCustomLabel ? labelText : nil,
                    expectedPrevious: expectedPrevious
                )
                dismiss()
            } catch let error as AppError where error.isPayoutConflict {
                await store.refresh()
                pendingConflictAction = .save
            }
        }
    }

    private func clearSavedMethod(expectedPrevious: MemberPayoutSnapshot?) {
        operation.run {
            do {
                try await store.updateMemberPayout(
                    memberId: targetMember.id,
                    method: nil,
                    destination: nil,
                    label: nil,
                    expectedPrevious: expectedPrevious
                )
                dismiss()
            } catch let error as AppError where error.isPayoutConflict {
                await store.refresh()
                pendingConflictAction = .clear
            }
        }
    }

    private func reloadFromLatestStoreRecord() {
        let latest = store.memberRecord(for: targetMember.id) ?? targetMember
        originalSnapshot = latest.payoutSnapshot
        let primary = PayoutMethodKind.primaryMethods(for: household.currency)
        let latestMethod = latest.payoutMethod ?? primary.first ?? .cash
        selectedMethod = latestMethod
        destinationText = latest.payoutDestination ?? ""
        labelText = latest.payoutLabel ?? ""
        showOtherMethods = !primary.contains(latestMethod)
        operation.error = nil
    }
}

/// Admin-only guided payout handoff sheet. Launches the selected payment app / Messages without auto-locking the week.
struct PayoutHandoffSheet: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    let household: Household
    let initialWeek: RewardWeek
    let memberID: String

    @State private var selectedRecordMethod: PayoutMethodKind?
    @State private var hasManualRecordMethodSelection = false
    @State private var acknowledgedAmountMinor: Int
    @State private var launchedTransfer: LaunchedTransferSnapshot?
    @State private var copiedNotice: String?
    @State private var showingSetupSheet = false
    @State private var showingMessageCompose = false
    @State private var showingMessagesUnavailable = false
    @State private var confirmingMarkPaid = false
    @State private var confirmingLock = false
    @State private var operation = OperationStatus()

    private struct LaunchedTransferSnapshot: Equatable {
        let amountMinor: Int
        let method: PayoutMethodKind
        let destination: String?
    }

    init(household: Household, week: RewardWeek, member: Member?) {
        self.household = household
        self.initialWeek = week
        self.memberID = week.uid
        _acknowledgedAmountMinor = State(initialValue: week.approvedMinor)
        if let method = member?.payoutMethod, method.supportsCurrency(household.currency) {
            _selectedRecordMethod = State(initialValue: method)
        } else {
            _selectedRecordMethod = State(initialValue: nil)
        }
    }

    private var isCurrentUserAdmin: Bool {
        if store.isOwner { return true }
        guard let uid = store.uid else { return false }
        return store.memberRecord(for: uid)?.isAdmin == true
    }

    /// Reads the live week directly from the store without falling back to stale initial state.
    private var liveWeek: RewardWeek? {
        store.weeks.first { $0.uid == memberID && $0.week == initialWeek.week }
    }

    private var currentMember: Member? {
        store.memberRecord(for: memberID)
    }

    private var memberName: String {
        currentMember?.displayName ?? store.name(for: memberID)
    }

    private var activeConfig: MemberPayoutConfig {
        currentMember?.payoutConfig ?? MemberPayoutConfig(method: .cash, destination: nil, label: nil)
    }

    private var eligibilityError: String? {
        guard isCurrentUserAdmin else {
            return "Admin access is required to send rewards or mark weeks paid."
        }
        guard let week = liveWeek else {
            return "This reward week is no longer available. Close and refresh Rewards."
        }
        if week.paidAt != nil { return nil }
        if week.pendingCount > 0 {
            return "Resolve \(week.pendingCount) pending chore submission\(week.pendingCount == 1 ? "" : "s") before sending payment."
        }
        if week.hasBalanceMismatch {
            return "Locked balance differs from current submissions. Cancel the lock in Rewards and re-check before paying."
        }
        if week.approvedMinor <= 0 {
            return "There is no remaining balance to pay for this week."
        }
        return nil
    }

    var body: some View {
        let week = liveWeek
        let config = activeConfig
        let displayAmountMinor = week?.approvedMinor ?? acknowledgedAmountMinor
        let plan = PayoutActionBuilder.launchPlan(
            config: config,
            amountMinor: displayAmountMinor,
            household: household,
            weekKey: initialWeek.week,
            memberName: memberName
        )
        let amountDrifted = week.map { $0.approvedMinor != acknowledgedAmountMinor } ?? false
        let destinationDrifted = launchedTransfer.map {
            $0.method != config.method || $0.destination != config.destination
        } ?? false
        let canExecuteActions = eligibilityError == nil && week?.paidAt == nil

        Form {
            Section("Payment summary") {
                LabeledContent("Member", value: memberName)
                LabeledContent("Week", value: household.weekRangeLabel(for: initialWeek.week))
                LabeledContent("Amount") {
                    Text(household.money(displayAmountMinor))
                        .font(.headline.bold())
                        .monospacedDigit()
                }
                LabeledContent("Status") {
                    if let week {
                        if week.paidAt != nil {
                            Text("Paid").foregroundStyle(.green).bold()
                        } else if week.payoutId != nil {
                            Text("Locked").foregroundStyle(.blue).bold()
                        } else {
                            Text("Ready to pay").foregroundStyle(Color.accentColor).bold()
                        }
                    } else {
                        Text("Unavailable").foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(config.effectiveDisplayName)
                                .font(.subheadline.weight(.semibold))
                            if let detail = config.recipientDetail, !detail.isEmpty {
                                Text(detail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    } icon: {
                        Image(systemName: config.method.systemImage)
                            .foregroundStyle(.tint)
                    }
                    Spacer()
                    if isCurrentUserAdmin && currentMember != nil {
                        Button("Edit") {
                            showingSetupSheet = true
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
            }

            if let eligibilityError {
                Section {
                    Label(eligibilityError, systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.orange)
                }
            } else if let week, week.paidAt != nil {
                Section {
                    Label(
                        "This week has already been marked paid\(week.paidMethod.map { " via \($0.displayName)" } ?? "").",
                        systemImage: "checkmark.seal.fill"
                    )
                    .foregroundStyle(.green)
                }
            } else if let week {
                if amountDrifted {
                    Section {
                        Label {
                            if let launched = launchedTransfer {
                                Text("Weekly balance changed from \(household.money(launched.amountMinor)) (when you launched \(launched.method.displayName)) to \(household.money(week.approvedMinor)). Verify the difference before marking paid.")
                                    .font(.subheadline)
                            } else {
                                Text("Weekly balance changed from \(household.money(acknowledgedAmountMinor)) to \(household.money(week.approvedMinor)) while this sheet was open.")
                                    .font(.subheadline)
                            }
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                        }
                        Button("Use updated balance (\(household.money(week.approvedMinor)))") {
                            acknowledgedAmountMinor = week.approvedMinor
                            launchedTransfer = nil
                        }
                        .buttonStyle(.bordered)
                    } header: {
                        Text("Balance changed")
                    }
                }

                if destinationDrifted {
                    Section {
                        Label(
                            "\(memberName)’s saved payout details changed on another device after you started this transfer.",
                            systemImage: "info.circle.fill"
                        )
                        .font(.caption)
                        .foregroundStyle(.orange)
                    }
                }

                Section {
                    if let blockingWarning = plan.blockingWarning {
                        Label(blockingWarning, systemImage: "exclamationmark.octagon.fill")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.orange)
                    }

                    Text(plan.guidance)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    if plan.blockingWarning == nil,
                       let primaryTitle = plan.primaryActionTitle,
                       plan.usesMessagesCompose || plan.launchURL != nil {
                        Button {
                            triggerPrimaryAction(plan: plan, week: week, config: config)
                        } label: {
                            HStack {
                                Image(systemName: config.method.systemImage)
                                Text(primaryTitle)
                                    .fontWeight(.semibold)
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .disabled(!canExecuteActions || amountDrifted)
                        .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))

                        if let origin = plan.verifiedOrigin, config.method == .customLink {
                            Label("Destination domain: \(origin)", systemImage: "lock.shield")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    ForEach(plan.copyItems) { item in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(item.value)
                                    .font(.body.monospaced())
                                    .textSelection(.enabled)
                            }
                            Spacer(minLength: 8)
                            Button("Copy") {
                                copyToClipboard(item.value, label: item.title, week: week, config: config)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(!canExecuteActions || amountDrifted)
                        }
                    }

                    if let copiedNotice {
                        Label(copiedNotice, systemImage: "checkmark.circle.fill")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.green)
                    }

                    if let tip = plan.secondaryTip {
                        Text(tip)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Step 1 · Send via \(plan.providerDisplayName)")
                }

                Section {
                    Picker("Paid via", selection: Binding(
                        get: { selectedRecordMethod },
                        set: { newValue in
                            selectedRecordMethod = newValue
                            hasManualRecordMethodSelection = true
                        }
                    )) {
                        Text("Not specified").tag(PayoutMethodKind?.none)
                        ForEach(PayoutMethodKind.ordered(for: household.currency)) { method in
                            Label(method.displayName, systemImage: method.systemImage)
                                .tag(Optional(method))
                        }
                    }

                    Button {
                        confirmingMarkPaid = true
                    } label: {
                        Text("Mark week as paid")
                            .fontWeight(.semibold)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                    .disabled(operation.busy || !canExecuteActions || amountDrifted)

                    if week.payoutId == nil {
                        Button {
                            confirmingLock = true
                        } label: {
                            Text("Lock balance first")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .disabled(operation.busy || !canExecuteActions || amountDrifted)
                    }

                    OperationFeedback(status: operation)
                } header: {
                    Text("Step 2 · Confirm in OzOChores")
                } footer: {
                    Text("Opening a payment app does not lock this week automatically. Only mark as paid after you’ve sent the money.")
                }
            }
        }
        .themedListBackground(themeManager.theme)
        .navigationTitle("Send Reward")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Close") { dismiss() }
                    .disabled(operation.busy)
            }
        }
        .onChange(of: currentMember?.payoutMethod) { _, newMethod in
            // Never reset the recorded payment method after the admin already launched a transfer or picked a method manually.
            guard launchedTransfer == nil && !hasManualRecordMethodSelection else { return }
            if let newMethod, newMethod.supportsCurrency(household.currency) {
                selectedRecordMethod = newMethod
            } else {
                selectedRecordMethod = nil
            }
        }
        .sheet(isPresented: $showingSetupSheet) {
            if let person = currentMember {
                NavigationStack {
                    MemberPayoutSetupSheet(
                        household: household,
                        targetMember: person,
                        isEditingSelf: false
                    )
                }
                .environmentObject(store)
            }
        }
        .sheet(isPresented: $showingMessageCompose) {
            MessageComposeSheet(
                recipient: plan.messageRecipient,
                body: plan.messageBody ?? ""
            ) {
                showingMessageCompose = false
            }
        }
        .alert("Messages unavailable", isPresented: $showingMessagesUnavailable) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("This device can’t open the Messages compose sheet right now. The amount \(plan.clipboardAmount) has been copied — open Messages or Wallet → Apple Cash to send, then mark this week as paid.")
        }
        .alert("Mark week as paid", isPresented: $confirmingMarkPaid) {
            Button("Mark as paid") {
                guard let week = liveWeek,
                      eligibilityError == nil,
                      week.approvedMinor == acknowledgedAmountMinor else {
                    return
                }
                operation.run {
                    if let payoutId = week.payoutId {
                        try await store.pay(
                            uid: week.uid,
                            week: week.week,
                            expectedMinor: acknowledgedAmountMinor,
                            payoutId: payoutId,
                            paymentMethod: selectedRecordMethod
                        )
                    } else {
                        try await store.oneStepPay(
                            uid: week.uid,
                            week: week.week,
                            expectedMinor: acknowledgedAmountMinor,
                            paymentMethod: selectedRecordMethod
                        )
                    }
                    dismiss()
                }
            }
            Button("Go back", role: .cancel) {}
        } message: {
            let methodText = selectedRecordMethod.map { " via \($0.displayName)" } ?? ""
            Text("Confirm you sent \(household.money(acknowledgedAmountMinor)) to \(memberName)\(methodText). This locks and marks the week as paid permanently.")
        }
        .alert("Lock week for payment", isPresented: $confirmingLock) {
            Button("Lock balance") {
                guard let week = liveWeek,
                      eligibilityError == nil,
                      week.approvedMinor == acknowledgedAmountMinor else {
                    return
                }
                operation.run {
                    try await store.preparePayout(
                        uid: week.uid,
                        week: week.week,
                        expectedMinor: acknowledgedAmountMinor
                    )
                }
            }
            Button("Go back", role: .cancel) {}
        } message: {
            Text("Lock \(memberName)’s week at \(household.money(acknowledgedAmountMinor)) so nothing changes while you send the payment.")
        }
    }

    private func triggerPrimaryAction(plan: PayoutLaunchPlan, week: RewardWeek, config: MemberPayoutConfig) {
        guard eligibilityError == nil,
              plan.blockingWarning == nil,
              week.approvedMinor == acknowledgedAmountMinor else {
            return
        }
        launchedTransfer = LaunchedTransferSnapshot(
            amountMinor: week.approvedMinor,
            method: config.method,
            destination: config.destination
        )
        if !hasManualRecordMethodSelection && config.method.supportsCurrency(household.currency) {
            selectedRecordMethod = config.method
        }
        if plan.autoCopyAmountOnLaunch {
            copyRawToClipboard(plan.clipboardAmount, label: "amount \(plan.clipboardAmount)")
        }
        if plan.usesMessagesCompose {
            if MFMessageComposeViewController.canSendText() {
                showingMessageCompose = true
            } else {
                showingMessagesUnavailable = true
            }
        } else if let url = plan.launchURL,
                  PayoutInputParser.normalizeHTTPSURL(url.absoluteString, allowExplicitCustomPort: config.method == .customLink) != nil {
            openURL(url)
        }
    }

    private func copyToClipboard(_ value: String, label: String, week: RewardWeek, config: MemberPayoutConfig) {
        guard eligibilityError == nil, week.approvedMinor == acknowledgedAmountMinor else { return }
        launchedTransfer = LaunchedTransferSnapshot(
            amountMinor: week.approvedMinor,
            method: config.method,
            destination: config.destination
        )
        if !hasManualRecordMethodSelection && config.method.supportsCurrency(household.currency) {
            selectedRecordMethod = config.method
        }
        copyRawToClipboard(value, label: label)
    }

    private func copyRawToClipboard(_ value: String, label: String) {
        UIPasteboard.general.string = value
        let notice = "Copied \(label) to clipboard"
        copiedNotice = notice
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.5))
            if copiedNotice == notice {
                copiedNotice = nil
            }
        }
    }
}

/// Compact admin confirmation sheet for marking a week paid directly while choosing the exact method used (or leaving unspecified).
struct ConfirmMarkPaidSheet: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    @Environment(\.dismiss) private var dismiss

    let household: Household
    let initialWeek: RewardWeek
    let isLockedPayout: Bool
    private let originalPayoutId: String?

    @State private var selectedMethod: PayoutMethodKind?
    @State private var acknowledgedAmountMinor: Int
    @State private var operation = OperationStatus()

    init(household: Household, week: RewardWeek, member: Member?, isLockedPayout: Bool) {
        self.household = household
        self.initialWeek = week
        self.isLockedPayout = isLockedPayout
        self.originalPayoutId = week.payoutId
        _acknowledgedAmountMinor = State(initialValue: week.approvedMinor)
        if FeatureFlags.payoutMethodsEnabled,
           let saved = member?.payoutMethod,
           saved.supportsCurrency(household.currency) {
            _selectedMethod = State(initialValue: saved)
        } else {
            _selectedMethod = State(initialValue: nil)
        }
    }

    private var liveWeek: RewardWeek? {
        store.weeks.first { $0.uid == initialWeek.uid && $0.week == initialWeek.week }
    }

    private var isCurrentUserAdmin: Bool {
        if store.isOwner { return true }
        guard let uid = store.uid else { return false }
        return store.memberRecord(for: uid)?.isAdmin == true
    }

    var body: some View {
        let week = liveWeek
        let name = store.name(for: initialWeek.uid)
        let amountDrifted = week.map { $0.approvedMinor != acknowledgedAmountMinor } ?? false
        let lockStateChanged = week.map { $0.payoutId != originalPayoutId } ?? false
        let eligible = isCurrentUserAdmin
            && week != nil
            && week?.paidAt == nil
            && !lockStateChanged
            && week?.pendingCount == 0
            && week?.hasBalanceMismatch == false
            && (week?.approvedMinor ?? 0) > 0

        Form {
            Section("Payment details") {
                LabeledContent("Member", value: name)
                LabeledContent("Week", value: household.weekRangeLabel(for: initialWeek.week))
                LabeledContent("Amount") {
                    Text(household.money(week?.approvedMinor ?? acknowledgedAmountMinor))
                        .font(.headline.bold())
                        .monospacedDigit()
                }
                if FeatureFlags.payoutMethodsEnabled {
                    Picker("Paid via", selection: $selectedMethod) {
                        Text("Not specified").tag(PayoutMethodKind?.none)
                        ForEach(PayoutMethodKind.ordered(for: household.currency)) { method in
                            Label(method.displayName, systemImage: method.systemImage)
                                .tag(Optional(method))
                        }
                    }
                }
            }

            if !isCurrentUserAdmin {
                Section {
                    Label("Admin access is required to mark weeks paid.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            } else if week?.paidAt != nil {
                Section {
                    Label("This week has already been marked paid.", systemImage: "checkmark.seal.fill")
                        .foregroundStyle(.green)
                }
            } else if lockStateChanged {
                Section {
                    Label(
                        "Payment lock status changed on another device. Close this sheet and review the latest week status before confirming.",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .foregroundStyle(.orange)
                }
            } else if amountDrifted, let week {
                Section {
                    Label(
                        "Balance changed from \(household.money(acknowledgedAmountMinor)) to \(household.money(week.approvedMinor)).",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .foregroundStyle(.orange)
                    Button("Confirm updated amount (\(household.money(week.approvedMinor)))") {
                        acknowledgedAmountMinor = week.approvedMinor
                    }
                    .buttonStyle(.bordered)
                }
            }

            Section {
                Button {
                    guard let week, eligible, !amountDrifted, !lockStateChanged else { return }
                    operation.run {
                        if let payoutId = originalPayoutId {
                            try await store.pay(
                                uid: week.uid,
                                week: week.week,
                                expectedMinor: acknowledgedAmountMinor,
                                payoutId: payoutId,
                                paymentMethod: selectedMethod
                            )
                        } else {
                            try await store.oneStepPay(
                                uid: week.uid,
                                week: week.week,
                                expectedMinor: acknowledgedAmountMinor,
                                paymentMethod: selectedMethod
                            )
                        }
                        dismiss()
                    }
                } label: {
                    Text("Mark week as paid")
                        .fontWeight(.semibold)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(.green)
                .disabled(operation.busy || !eligible || amountDrifted)

                OperationFeedback(status: operation)
            } footer: {
                Text(isLockedPayout
                    ? "Confirm you’ve already paid \(household.money(acknowledgedAmountMinor)) to \(name). Their week will stay locked."
                    : "Confirm you paid \(household.money(acknowledgedAmountMinor)) to \(name) outside the app. This locks and marks the week as paid permanently.")
            }
        }
        .themedListBackground(themeManager.theme)
        .navigationTitle("Mark as Paid")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
                    .disabled(operation.busy)
            }
        }
    }
}

struct MessageComposeSheet: UIViewControllerRepresentable {
    let recipient: String?
    let body: String
    let onFinish: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onFinish: onFinish)
    }

    func makeUIViewController(context: Context) -> MFMessageComposeViewController {
        let controller = MFMessageComposeViewController()
        controller.messageComposeDelegate = context.coordinator
        if let recipient, !recipient.isEmpty {
            controller.recipients = [recipient]
        }
        controller.body = body
        return controller
    }

    func updateUIViewController(_ uiViewController: MFMessageComposeViewController, context: Context) {}

    final class Coordinator: NSObject, MFMessageComposeViewControllerDelegate {
        let onFinish: () -> Void

        init(onFinish: @escaping () -> Void) {
            self.onFinish = onFinish
        }

        func messageComposeViewController(
            _ controller: MFMessageComposeViewController,
            didFinishWith result: MessageComposeResult
        ) {
            onFinish()
        }
    }
}
