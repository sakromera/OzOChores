import AVFoundation
import ContactsUI
import MessageUI
import StoreKit
import SwiftUI
import UniformTypeIdentifiers
import VisionKit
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
    @State private var contactPicker = ContactPicker()
    @State private var qrScanner = QRScanner()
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
                    ? "Only your family can see this, so a parent can send you what you earn."
                    : "Choose how you want to pay \(targetMember.displayName).")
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
                        Text("\(selectedMethod.displayName) only sends \(expected), and your family uses \(household.currency). OzOChores can’t fill in the amount for you.")
                            .font(.caption)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(Tone.waiting.color)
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

                    if selectedMethod == .instapay, DataScannerViewController.isSupported {
                        Button {
                            Task {
                                if await AVCaptureDevice.requestAccess(for: .video) {
                                    qrScanner.scan(title: "Scan InstaPay QR", onScan: fillFromScan)
                                } else {
                                    pasteFeedback = "Allow camera access in Settings to scan a QR code."
                                }
                            }
                        } label: {
                            Label("Scan InstaPay QR", systemImage: "qrcode.viewfinder")
                                .font(.subheadline)
                        }
                    }

                    if selectedMethod.fillsFromContacts {
                        Button {
                            contactPicker.pick(allowingEmail: selectedMethod == .appleCash, onPick: fillFromContact)
                        } label: {
                            Label("Choose from Contacts", systemImage: "person.crop.circle")
                                .font(.subheadline)
                        }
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
                            .foregroundStyle(parsedPreview == nil ? Tone.waiting.color : .secondary)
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
                                .foregroundStyle(Tone.good.color)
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
                    Button(isEditingSelf ? "Remove how I get paid" : "Remove how \(targetMember.displayName) gets paid", role: .destructive) {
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
        .navigationTitle(isEditingSelf ? "How I get paid" : "How \(targetMember.displayName) gets paid")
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
        .onChange(of: store.memberRecord(for: targetMember.id)?.payoutDestination) { _, _ in
            // Card numbers aren't in the offline copy, so the same card can arrive just after this form opens.
            guard originalSnapshot.method == .instapay, originalSnapshot.destination == nil,
                  let latest = store.memberRecord(for: targetMember.id),
                  latest.payoutConfig?.recipientDetail == originalSnapshot.label else { return }
            originalSnapshot = latest.payoutSnapshot
            if selectedMethod == .instapay, destinationText.isEmpty { destinationText = latest.payoutDestination ?? "" }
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
            Button(conflictAction == .clear ? "Remove anyway" : "Replace with mine", role: .destructive) {
                switch conflictAction {
                case .save:
                    save(expectedPrevious: nil)
                case .clear:
                    clearSavedMethod(expectedPrevious: nil)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Someone changed how \(targetMember.displayName) gets paid while you were editing. Load their change, or replace it with yours.")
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
                                .background(Tone.waiting.background, in: Capsule())
                                .foregroundStyle(Tone.waiting.color)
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

    private func fillFromScan(_ text: String?) {
        guard let text else {
            pasteFeedback = "The camera isn’t available right now. Paste the link they share from InstaPay instead."
            return
        }
        // Read the same way Save does, so anything that scans can also be saved.
        guard let link = (try? PayoutInputParser.parse(method: .instapay, rawDestination: text))?.destination,
              PayoutInputParser.validatedInstaPayURL(from: link) != nil else {
            pasteFeedback = "That isn’t someone’s InstaPay QR code. Try the one in their InstaPay app."
            return
        }
        destinationText = link
        pasteFeedback = "Scanned. Check the name below, then save."
    }

    private func fillFromContact(_ value: String, contactName: String?) {
        do {
            let parsed = try PayoutInputParser.parse(method: selectedMethod, rawDestination: value)
            destinationText = parsed.destination ?? value
            pasteFeedback = "Filled in from \(contactName ?? "Contacts")"
        } catch {
            destinationText = value
            pasteFeedback = error.localizedDescription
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
                return "Verified InstaPay link · \(ipa)"
            }
            if PayoutInputParser.cardNumber(from: preview.destination) != nil
                || PayoutInputParser.egyptianMobile(from: preview.destination) != nil {
                return "InstaPay · \(config.recipientDetail ?? "")"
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

/// Where a parent pays: it opens the payment app or Messages, then records the payment. Nothing is locked on its own.
struct PayoutHandoffSheet: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    let household: Household
    let initialWeek: RewardWeek
    let memberID: String

    @State private var selectedRecordMethod: PayoutMethodKind?
    @State private var hasManualRecordMethodSelection = false
    @State private var acknowledgedAmountMinor: Int
    /// Fixed when the sheet opens, so a payment made just before the week ended is still recorded as what it was.
    @State private var isEarlyPayment: Bool
    @State private var earlyAmountText: String
    @FocusState private var amountFocused: Bool
    @State private var paymentID = UUID().uuidString
    @State private var isFinished = false
    @State private var launchedTransfer: LaunchedTransferSnapshot?
    @State private var copiedNotice: String?
    @State private var showingSetupSheet = false
    @State private var showingMessageCompose = false
    @State private var showingMessagesUnavailable = false
    @State private var showingAppCard = false
    @State private var confirmingMarkPaid = false
    /// Frozen when the confirmation opens. If the week changes while it's open, saving is refused and the admin checks again.
    @State private var paymentToConfirm: EarlyPayment?
    @State private var confirmingLock = false
    @State private var confirmingCancelLock = false
    /// The lock a confirmation was opened for. Another parent can replace it with their own while it's open.
    @State private var confirmedPayoutID: String?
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
        _isEarlyPayment = State(initialValue: week.week >= household.week(containing: Date()))
        _earlyAmountText = State(initialValue: (Decimal(week.approvedMinor) / household.scale)
            .formatted(.number.grouping(.never)))
        if FeatureFlags.payoutMethodsEnabled,
           let method = member?.payoutMethod, method.supportsCurrency(household.currency) {
            _selectedRecordMethod = State(initialValue: method)
        } else {
            _selectedRecordMethod = State(initialValue: nil)
        }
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
        (FeatureFlags.payoutMethodsEnabled ? currentMember?.payoutConfig : nil)
            ?? MemberPayoutConfig(method: .cash, destination: nil, label: nil)
    }

    private var eligibilityError: String? {
        guard store.isParent else { return "Only parents can pay." }
        guard let week = liveWeek else { return "This week is no longer available. Close this and try again." }
        if week.paidAt != nil { return nil }
        if isEarlyPayment {
            if week.payoutId != nil {
                return "This week is locked now. Close this, then finish paying it in Pay."
            }
            return week.approvedMinor > 0 || launchedTransfer != nil ? nil : "Nothing is left to pay for this week right now."
        }
        if week.pendingCount > 0 {
            return "Review \(week.pendingCount) chore\(week.pendingCount == 1 ? "" : "s") before you pay."
        }
        if week.hasBalanceMismatch {
            return "The week changed after it was locked. Cancel the lock and check the amount before you pay."
        }
        if week.approvedMinor <= 0 {
            return "Nothing is left to pay for this week."
        }
        return nil
    }

    /// The amount to send and record, or nil while it can't be paid.
    private var payableMinor: Int? {
        guard eligibilityError == nil, let week = liveWeek, week.paidAt == nil else { return nil }
        guard isEarlyPayment else {
            return week.approvedMinor == acknowledgedAmountMinor ? acknowledgedAmountMinor : nil
        }
        // Once a transfer has started, its amount can still be recorded if a deduction or another payment lowered the balance.
        guard let typed = try? household.minorUnits(earlyAmountText),
              typed <= week.approvedMinor || typed == launchedTransfer?.amountMinor else { return nil }
        return typed
    }

    /// This form's payment, if it turns up in the week while the form is still open. That only happens when the reply to
    /// saving it was lost. Another payment then needs a new form, or it would be mistaken for this one.
    private var savedEarlier: RewardDeduction? {
        isFinished || operation.busy ? nil : store.deductions.first { $0.id == paymentID }
    }

    var body: some View {
        let week = liveWeek
        let config = activeConfig
        let payable = payableMinor
        let displayAmountMinor = payable ?? week?.approvedMinor ?? acknowledgedAmountMinor
        let overBalance = max(0, (payable ?? 0) - (week?.approvedMinor ?? 0))
        let canSend = payable != nil && overBalance == 0
        let plan = PayoutActionBuilder.launchPlan(
            config: config,
            amountMinor: displayAmountMinor,
            household: household,
            weekKey: initialWeek.week,
            memberName: memberName
        )
        let amountDrifted = !isEarlyPayment && (week.map { $0.approvedMinor != acknowledgedAmountMinor } ?? false)
        let destinationDrifted = launchedTransfer.map {
            $0.method != config.method || $0.destination != config.destination
        } ?? false

        Form {
            Section {
                SplitRow {
                    Avatar(uid: memberID)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(memberName).font(.body.weight(.semibold))
                        Text(weekCaption(week)).font(.caption).foregroundStyle(.secondary)
                    }
                } trailing: {
                    if !isEarlyPayment {
                        Text(household.money(displayAmountMinor)).font(.title3.bold()).monospacedDigit().fixedSize()
                    }
                }
                if isEarlyPayment {
                    LabeledContent("Pay now (\(household.currency))") {
                        TextField("Amount", text: $earlyAmountText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .font(.headline.bold())
                            .monospacedDigit()
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
                            .frame(maxWidth: 140)
                            .focused($amountFocused)
                            .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) { note in
                                // Typing replaces the suggested amount instead of adding digits to it. UIKit places the
                                // cursor after this notification, so the selection waits for the next run loop.
                                Task { @MainActor in
                                    guard amountFocused, let field = note.object as? UITextField else { return }
                                    field.selectedTextRange = field.textRange(from: field.beginningOfDocument, to: field.endOfDocument)
                                }
                            }
                    }
                    // The field itself is only as big as its text.
                    .contentShape(Rectangle())
                    .onTapGesture { amountFocused = true }
                    if eligibilityError == nil, payable == nil, let week, week.paidAt == nil {
                        Text("Enter an amount up to \(household.money(week.approvedMinor)).")
                            .font(.caption)
                            .foregroundStyle(Tone.bad.color)
                    }
                }
            }

            if let eligibilityError {
                Section {
                    Label(eligibilityError, systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline)
                        .foregroundStyle(Tone.waiting.color)
                    if store.isParent { cancelLockButton(week) }
                }
            } else if let week, week.paidAt != nil {
                Section {
                    Label(
                        "This week has already been marked paid\(week.paidMethod.map { " via \($0.displayName)" } ?? "").",
                        systemImage: "checkmark.seal.fill"
                    )
                    .foregroundStyle(Tone.good.color)
                }
            } else if let week {
                if amountDrifted {
                    Section {
                        Label {
                            if let launched = launchedTransfer {
                                Text("The amount went from \(household.money(launched.amountMinor)) to \(household.money(week.approvedMinor)) after you started paying with \(launched.method.displayName). Check the difference before you mark it as paid.")
                                    .font(.subheadline)
                            } else {
                                Text("The amount went from \(household.money(acknowledgedAmountMinor)) to \(household.money(week.approvedMinor)) while this page was open.")
                                    .font(.subheadline)
                            }
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(Tone.waiting.color)
                        }
                        Button("Use the new amount (\(household.money(week.approvedMinor)))") {
                            acknowledgedAmountMinor = week.approvedMinor
                            launchedTransfer = nil
                        }
                        .buttonStyle(.bordered)
                    } header: {
                        Text("The amount changed")
                    }
                }

                if destinationDrifted {
                    Section {
                        Label(
                            "Someone changed how \(memberName) gets paid after you started this payment.",
                            systemImage: "info.circle.fill"
                        )
                        .font(.caption)
                        .foregroundStyle(Tone.waiting.color)
                    }
                }

                Section {
                    HStack {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(config.effectiveDisplayName).font(.subheadline.weight(.semibold))
                                if let detail = config.recipientDetail, !detail.isEmpty {
                                    Text(detail).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        } icon: {
                            Image(systemName: config.method.systemImage).foregroundStyle(.tint)
                        }
                        Spacer(minLength: 8)
                        if FeatureFlags.payoutMethodsEnabled && currentMember != nil {
                            Button("Edit") { showingSetupSheet = true }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .accessibilityLabel("Edit how \(memberName) gets paid")
                        }
                    }

                    if let blockingWarning = plan.blockingWarning {
                        Label(blockingWarning, systemImage: "exclamationmark.octagon.fill")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(Tone.waiting.color)
                    }

                    Text(plan.guidance)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    if plan.blockingWarning == nil,
                       let primaryTitle = plan.primaryActionTitle,
                       plan.usesMessagesCompose || plan.launchURL != nil || plan.appStoreID != nil {
                        Button {
                            triggerPrimaryAction(plan: plan, config: config)
                        } label: {
                            HStack {
                                Image(systemName: config.method.systemImage)
                                Text(primaryTitle)
                                    .fontWeight(.semibold)
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .filledButton()
                        .controlSize(.large)
                        .disabled(!canSend)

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
                                let value = Text(item.displayValue ?? item.value).font(.body.monospaced())
                                // A card number is copied with its button, which keeps it off other devices.
                                if item.displayValue == nil { value.textSelection(.enabled) } else { value }
                            }
                            Spacer(minLength: 8)
                            Button("Copy") {
                                copyToClipboard(item.value, label: item.title, config: config)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(!canSend)
                        }
                    }

                    if let copiedNotice {
                        Label(copiedNotice, systemImage: "checkmark.circle.fill")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Tone.good.color)
                    }

                    if let tip = plan.secondaryTip {
                        Text(tip)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text(config.method == .cash ? "Step 1 · Hand over the money" : "Step 1 · Send it with \(plan.providerDisplayName)")
                }

                Section {
                    if FeatureFlags.payoutMethodsEnabled {
                        Picker("Paid with", selection: Binding(
                            get: { selectedRecordMethod },
                            set: { newValue in
                                selectedRecordMethod = newValue
                                hasManualRecordMethodSelection = true
                            }
                        )) {
                            Text("Not specified").tag(PayoutMethodKind?.none)
                            ForEach(PayoutMethodKind.ordered(for: household.currency)) { method in
                                Text(method.displayName).tag(Optional(method))
                            }
                        }
                    }

                    if overBalance > 0 {
                        Text("The week changed after you started, so this is now \(household.money(overBalance)) more than what’s left. Record it only if you already sent it. Otherwise, lower the amount.")
                            .font(.subheadline)
                            .foregroundStyle(Tone.waiting.color)
                    }

                    Button {
                        if isEarlyPayment, let payable {
                            paymentToConfirm = EarlyPayment(
                                id: paymentID,
                                uid: week.uid,
                                week: week.week,
                                amountMinor: payable,
                                alreadyPaidMinor: week.earlyPaidMinor,
                                leftMinor: week.approvedMinor,
                                method: selectedRecordMethod
                            )
                        } else {
                            confirmedPayoutID = week.payoutId
                            confirmingMarkPaid = true
                        }
                    } label: {
                        Text(isEarlyPayment ? "Record payment" : "Mark week as paid")
                            .fontWeight(.semibold)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Tone.approveFill)
                    .disabled(operation.busy || payable == nil)

                    if !isEarlyPayment && week.payoutId == nil {
                        Button("Lock the week first") { confirmingLock = true }
                            .disabled(operation.busy || payable == nil)
                    }
                    cancelLockButton(week)

                    OperationFeedback(status: operation)
                } header: {
                    Text("Step 2 · Record it here")
                } footer: {
                    Text(isEarlyPayment
                        ? "Only record money you’ve already sent. The week stays open, and only what’s left is due at the end. To undo a payment, swipe left on it in the week’s activity."
                        : "Only mark it as paid after you’ve sent the money. Lock the week if you want nothing to change while you pay.")
                }
            }
        }
        .themedListBackground(themeManager.theme)
        .keyboardDoneToolbar()
        .navigationTitle("Pay \(memberName)")
        .navigationBarTitleDisplayMode(.inline)
        .interactiveDismissDisabled(operation.busy)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Close") { dismiss() }
                    .disabled(operation.busy)
            }
        }
        .onChange(of: currentMember?.payoutMethod) { _, newMethod in
            // Never reset the recorded payment method after the admin already launched a transfer or picked a method manually.
            guard FeatureFlags.payoutMethodsEnabled, launchedTransfer == nil, !hasManualRecordMethodSelection else { return }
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
        .appStoreOverlay(isPresented: $showingAppCard) {
            SKOverlay.AppConfiguration(appIdentifier: plan.appStoreID ?? "", position: .bottom)
        }
        .onChange(of: scenePhase) { _, phase in
            // The payment app is open now, so the card shouldn't cover Step 2 on the way back.
            if phase == .background { showingAppCard = false }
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
            Text("This device can’t open the Messages compose sheet right now. The amount \(plan.clipboardAmount) has been copied — open Messages or Wallet → Apple Cash to send, then come back here to confirm it.")
        }
        .alert(
            "Record payment",
            isPresented: Binding(get: { paymentToConfirm != nil }, set: { if !$0 { paymentToConfirm = nil } }),
            presenting: paymentToConfirm
        ) { payment in
            Button("Record payment") { record(payment) }
            Button("Go back", role: .cancel) {}
        } message: { payment in
            let method = payment.method.map { " via \($0.displayName)" } ?? ""
            let paid = payment.alreadyPaidMinor > 0 ? ", on top of the \(household.money(payment.alreadyPaidMinor)) already paid" : ""
            let left = payment.leftMinor - payment.amountMinor
            let outcome = left < 0
                ? "That’s \(household.money(-left)) more than what’s left now. The week stays open."
                : "The week stays open\(left > 0 ? ", with \(household.money(left)) left to pay so far" : "")."
            Text("Confirm you sent \(household.money(payment.amountMinor)) to \(memberName)\(method)\(paid). \(outcome)")
        }
        .alert("Mark week as paid", isPresented: $confirmingMarkPaid) {
            Button("Mark as paid") {
                guard let week = liveWeek, payableMinor != nil else { return }
                operation.run {
                    if let payoutId = confirmedPayoutID {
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
        .alert(
            "Payment already saved",
            isPresented: Binding(get: { savedEarlier != nil }, set: { _ in }),
            presenting: savedEarlier
        ) { _ in
            Button("OK") {
                isFinished = true
                dismiss()
            }
        } message: { saved in
            Text("Your earlier payment of \(household.money(saved.amountMinor)) to \(memberName) was saved. Nothing else was recorded. To record another payment, start again from Pay.")
        }
        .alert(
            "Payment error",
            isPresented: Binding(get: { operation.error != nil }, set: { if !$0 { operation.error = nil } })
        ) {
            Button("OK", role: .cancel) { operation.error = nil }
        } message: {
            Text(operation.error ?? "")
        }
        .alert("Cancel the lock?", isPresented: $confirmingCancelLock) {
            Button("Cancel lock", role: .destructive) {
                guard let payoutId = confirmedPayoutID else { return }
                operation.run { try await store.cancelPayout(uid: memberID, week: initialWeek.week, payoutId: payoutId) }
            }
            Button("Go back", role: .cancel) {}
        } message: {
            Text("Only do this if you haven’t paid. The week opens again for chores and changes.")
        }
        .alert("Lock the week?", isPresented: $confirmingLock) {
            Button("Lock week") {
                guard let week = liveWeek, payableMinor != nil else { return }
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

    private func weekCaption(_ week: RewardWeek?) -> String {
        let range = household.weekRangeLabel(for: initialWeek.week)
        guard let week else { return range }
        let paid = week.earlyPaidMinor > 0 ? "\(household.money(week.earlyPaidMinor)) already paid" : nil
        let state = week.paidAt != nil ? "Paid"
            : week.payoutId != nil ? "Locked"
            : isEarlyPayment ? "\(household.money(week.approvedMinor)) left so far" : nil
        return [range, state, paid].compactMap { $0 }.joined(separator: " · ")
    }

    @ViewBuilder
    private func cancelLockButton(_ week: RewardWeek?) -> some View {
        if let week, week.payoutId != nil, week.paidAt == nil {
            Button("Cancel lock", role: .destructive) {
                confirmedPayoutID = week.payoutId
                confirmingCancelLock = true
            }
                .disabled(operation.busy)
        }
    }

    private func triggerPrimaryAction(plan: PayoutLaunchPlan, config: MemberPayoutConfig) {
        guard plan.blockingWarning == nil, let payable = payableMinor else { return }
        markTransferStarted(amountMinor: payable, config: config)
        useMethodForRecord(config.method)
        if let recipient = plan.recipientToCopyOnLaunch {
            copyRawToClipboard(recipient, label: plan.copyItems.first { $0.value == recipient }?.title ?? "recipient")
        } else if plan.autoCopyAmountOnLaunch {
            copyRawToClipboard(plan.clipboardAmount, label: "amount \(plan.clipboardAmount)")
        }
        if plan.appStoreID != nil {
            showingAppCard = true
        } else if plan.usesMessagesCompose {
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

    private func copyToClipboard(_ value: String, label: String, config: MemberPayoutConfig) {
        guard let payable = payableMinor else { return }
        markTransferStarted(amountMinor: payable, config: config)
        useMethodForRecord(config.method)
        copyRawToClipboard(value, label: label)
    }

    private func record(_ payment: EarlyPayment) {
        markTransferStarted(amountMinor: payment.amountMinor, config: activeConfig)
        operation.run {
            do {
                try await store.recordEarlyPayment(payment)
            } catch {
                // The payment may have been saved even though the reply was lost, so look before asking to try again.
                await store.refresh()
                guard let saved = store.deductions.first(where: { $0.id == payment.id }) else { throw error }
                // An earlier attempt was saved with another amount, which the "already saved" alert explains.
                guard saved.amountMinor == payment.amountMinor else { return }
            }
            isFinished = true
            dismiss()
        }
    }

    private func markTransferStarted(amountMinor: Int, config: MemberPayoutConfig) {
        launchedTransfer = LaunchedTransferSnapshot(
            amountMinor: amountMinor,
            method: config.method,
            destination: config.destination
        )
    }

    private func useMethodForRecord(_ method: PayoutMethodKind) {
        guard !hasManualRecordMethodSelection, method.supportsCurrency(household.currency) else { return }
        selectedRecordMethod = method
    }

    private func copyRawToClipboard(_ value: String, label: String) {
        if PayoutInputParser.cardNumber(from: value) != nil {
            // Card numbers stay off the admin's other devices and don't linger once they've been pasted.
            UIPasteboard.general.setItems(
                [[UTType.utf8PlainText.identifier: value]],
                options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(300)]
            )
        } else {
            UIPasteboard.general.string = value
        }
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

@MainActor
func topViewController() -> UIViewController? {
    var top = UIApplication.shared.connectedScenes
        .compactMap { ($0 as? UIWindowScene)?.keyWindow?.rootViewController }.first
    while let presented = top?.presentedViewController { top = presented }
    return top
}

/// Apple's live code scanner, which reads a QR code from the camera without taking a photo.
@MainActor
final class QRScanner: NSObject, DataScannerViewControllerDelegate {
    private var onScan: ((String?) -> Void)?
    private weak var screen: UIViewController?

    /// Calls back with the code's text, or nil if the camera can't scan. Canceling doesn't call back.
    func scan(title: String, onScan: @escaping (String?) -> Void) {
        guard DataScannerViewController.isAvailable, let top = topViewController() else { return onScan(nil) }
        self.onScan = onScan
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])])
        scanner.delegate = self
        scanner.title = title
        scanner.navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .cancel,
            primaryAction: UIAction { [weak self, weak scanner] _ in
                self?.onScan = nil
                scanner?.dismiss(animated: true)
            }
        )
        let screen = UINavigationController(rootViewController: scanner)
        // Unlike .fullScreen, this doesn't make the SwiftUI view behind it disappear.
        screen.modalPresentationStyle = .overFullScreen
        self.screen = screen
        top.present(screen, animated: true) {
            do { try scanner.startScanning() } catch { self.finish(scanner, with: nil) }
        }
    }

    /// Closes the scanner when the screen that opened it goes away.
    func cancel() {
        guard onScan != nil else { return }
        onScan = nil
        screen?.dismiss(animated: true)
    }

    func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
        for case .barcode(let code) in addedItems {
            guard let text = code.payloadStringValue else { continue }
            return finish(dataScanner, with: text)
        }
    }

    func dataScanner(
        _ dataScanner: DataScannerViewController,
        becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable
    ) {
        finish(dataScanner, with: nil)
    }

    private func finish(_ scanner: DataScannerViewController, with text: String?) {
        guard let onScan else { return }
        self.onScan = nil
        scanner.stopScanning()
        scanner.dismiss(animated: true)
        onScan(text)
    }
}

/// Apple's contact picker. It runs outside the app, so there's no permission prompt and the app only receives what was picked.
/// It's presented from UIKit because it closes the sheet underneath it when it's used as SwiftUI sheet content.
@MainActor
private final class ContactPicker: NSObject, @preconcurrency CNContactPickerDelegate {
    private var onPick: ((_ value: String, _ contactName: String?) -> Void)?

    func pick(allowingEmail: Bool, onPick: @escaping (_ value: String, _ contactName: String?) -> Void) {
        guard let top = topViewController() else { return }
        self.onPick = onPick

        let picker = CNContactPickerViewController()
        picker.delegate = self
        picker.displayedPropertyKeys = [CNContactPhoneNumbersKey] + (allowingEmail ? [CNContactEmailAddressesKey] : [])
        picker.predicateForEnablingContact = NSPredicate(format: allowingEmail
            ? "phoneNumbers.@count > 0 OR emailAddresses.@count > 0"
            : "phoneNumbers.@count > 0")
        // One usable value is picked in a single tap. With more, the contact's card opens to choose one.
        picker.predicateForSelectionOfContact = NSPredicate(format: allowingEmail
            ? "(phoneNumbers.@count == 1 AND emailAddresses.@count == 0) OR (phoneNumbers.@count == 0 AND emailAddresses.@count == 1)"
            : "phoneNumbers.@count == 1")
        top.present(picker, animated: true)
    }

    func contactPicker(_ picker: CNContactPickerViewController, didSelect contact: CNContact) {
        let phone = contact.isKeyAvailable(CNContactPhoneNumbersKey) ? contact.phoneNumbers.first?.value.stringValue : nil
        let email = contact.isKeyAvailable(CNContactEmailAddressesKey) ? contact.emailAddresses.first?.value as String? : nil
        finish(phone ?? email, from: contact)
    }

    func contactPicker(_ picker: CNContactPickerViewController, didSelect contactProperty: CNContactProperty) {
        finish((contactProperty.value as? CNPhoneNumber)?.stringValue ?? contactProperty.value as? String, from: contactProperty.contact)
    }

    func contactPickerDidCancel(_ picker: CNContactPickerViewController) {
        onPick = nil
    }

    private func finish(_ value: String?, from contact: CNContact) {
        // The callback holds on to the form, which holds on to this picker.
        let onPick = onPick
        self.onPick = nil
        guard let value else { return }
        let hasName = contact.areKeysAvailable([CNContactFormatter.descriptorForRequiredKeys(for: .fullName)])
        onPick?(value, hasName ? CNContactFormatter.string(from: contact, style: .fullName) : nil)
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
