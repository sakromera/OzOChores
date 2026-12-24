import Foundation

enum FeatureFlags {
    /// Toggle to expose currency-aware payout method setup and guided payment handoffs in the UI.
    static let payoutMethodsEnabled = true
}

enum PayoutMethodKind: String, CaseIterable, Codable, Equatable, Hashable, Sendable, Identifiable {
    case instapay
    case telda
    case mobileWallet
    case appleCash
    case venmo
    case cashApp
    case payPal
    case customLink
    case cash

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .instapay: "InstaPay"
        case .telda: "Telda"
        case .mobileWallet: "Mobile Wallet"
        case .appleCash: "Apple Cash"
        case .venmo: "Venmo"
        case .cashApp: "Cash App"
        case .payPal: "PayPal"
        case .customLink: "Payment Link"
        case .cash: "Cash"
        }
    }

    var systemImage: String {
        switch self {
        case .instapay: "bolt.circle.fill"
        case .telda: "creditcard.circle.fill"
        case .mobileWallet: "wallet.pass.fill"
        case .appleCash: "message.circle.fill"
        case .venmo: "v.circle.fill"
        case .cashApp: "dollarsign.square.fill"
        case .payPal: "p.circle.fill"
        case .customLink: "link.circle.fill"
        case .cash: "banknote.fill"
        }
    }

    /// Supported ISO currency codes for single-currency rails; nil means multi-currency / any currency.
    var supportedCurrencies: Set<String>? {
        switch self {
        case .instapay, .telda, .mobileWallet:
            ["EGP"]
        case .appleCash, .venmo, .cashApp:
            ["USD"]
        case .payPal, .customLink, .cash:
            nil
        }
    }

    var currencyBadge: String? {
        switch self {
        case .instapay, .telda, .mobileWallet:
            "EGP only"
        case .appleCash, .venmo, .cashApp:
            "USD only"
        case .payPal, .customLink, .cash:
            nil
        }
    }

    func supportsCurrency(_ currencyCode: String) -> Bool {
        guard let supportedCurrencies else { return true }
        return supportedCurrencies.contains(currencyCode.uppercased())
    }

    var shortHint: String {
        switch self {
        case .instapay:
            "Their QR code or Share Link (quickest to pay), mobile number, name@instapay, or card number."
        case .telda:
            "Paste your Telda link, @username, or phone number."
        case .mobileWallet:
            "Vodafone Cash, Orange Cash, e& Cash, or WE Pay phone number."
        case .appleCash:
            "Phone number or Apple Account email for Messages (optional)."
        case .venmo:
            "Venmo @username or venmo.com profile link."
        case .cashApp:
            "Cash App $cashtag or cash.app link."
        case .payPal:
            "PayPal.Me username or paypal.me link."
        case .customLink:
            "Any https:// payment link (Revolut, Wise, bank pay link, etc.)."
        case .cash:
            "Pay in person and confirm it in OzOChores."
        }
    }

    var destinationFieldTitle: String {
        switch self {
        case .instapay: "InstaPay details"
        case .telda: "Telda link, @username, or phone"
        case .mobileWallet: "Wallet phone number"
        case .appleCash: "Phone number or Apple Account email"
        case .venmo: "Venmo @username"
        case .cashApp: "Cash App $cashtag"
        case .payPal: "PayPal.Me username"
        case .customLink: "Payment URL (https://…)"
        case .cash: ""
        }
    }

    var destinationPlaceholder: String {
        switch self {
        case .instapay: "Mobile, card, name@instapay, or Share Link"
        case .telda: "@username, 010…, or https://telda.me/…"
        case .mobileWallet: "010 1234 5678"
        case .appleCash: "+1 555 123 4567 or name@icloud.com"
        case .venmo: "@username"
        case .cashApp: "$cashtag"
        case .payPal: "username or paypal.me/username"
        case .customLink: "https://revolut.me/username"
        case .cash: ""
        }
    }

    var requiresDestination: Bool {
        self != .cash && self != .appleCash
    }

    /// Whether a contact's phone number (or email, for Apple Cash) can fill in the destination.
    var fillsFromContacts: Bool {
        switch self {
        case .instapay, .telda, .mobileWallet, .appleCash: true
        case .venmo, .cashApp, .payPal, .customLink, .cash: false
        }
    }

    var supportsCustomLabel: Bool {
        self == .mobileWallet || self == .customLink
    }

    var labelFieldTitle: String {
        switch self {
        case .mobileWallet: "Wallet provider (optional)"
        case .customLink: "Label (optional)"
        default: ""
        }
    }

    var labelPlaceholder: String {
        switch self {
        case .mobileWallet: "e.g. Vodafone Cash"
        case .customLink: "e.g. Revolut, Wise"
        default: ""
        }
    }

    var quickLabelChips: [String] {
        switch self {
        case .mobileWallet:
            ["Vodafone Cash", "Orange Cash", "e& Cash", "WE Pay"]
        case .customLink:
            ["Revolut", "Wise"]
        default:
            []
        }
    }

    /// Primary payout methods surfaced first for the household's currency.
    static func primaryMethods(for currencyCode: String) -> [PayoutMethodKind] {
        switch currencyCode.uppercased() {
        case "EGP":
            [.instapay, .telda, .mobileWallet, .cash]
        case "USD":
            [.appleCash, .venmo, .cashApp, .payPal, .cash, .customLink]
        default:
            [.payPal, .customLink, .cash]
        }
    }

    /// Remaining payout methods available under "Other methods".
    static func secondaryMethods(for currencyCode: String) -> [PayoutMethodKind] {
        let primary = Set(primaryMethods(for: currencyCode))
        return allCases.filter { !primary.contains($0) }
    }

    static func ordered(for currencyCode: String) -> [PayoutMethodKind] {
        primaryMethods(for: currencyCode) + secondaryMethods(for: currencyCode)
    }

    static func setupPromptSubtitle(for currencyCode: String) -> String {
        switch currencyCode.uppercased() {
        case "EGP":
            "Add InstaPay, Telda, Mobile Wallet, or another method"
        case "USD":
            "Add Apple Cash, Venmo, Cash App, PayPal, or another method"
        default:
            "Add PayPal, a payment link, or another method"
        }
    }

    /// Decodes defensively from a raw string so unknown future values resolve to nil rather than breaking cache decoding.
    static func decodeLenient(_ raw: String?) -> PayoutMethodKind? {
        guard let raw else { return nil }
        return PayoutMethodKind(rawValue: raw)
    }
}

/// Captures a member's saved payout triple for optimistic concurrency checks when editing.
struct MemberPayoutSnapshot: Equatable, Sendable {
    let method: PayoutMethodKind?
    let destination: String?
    let label: String?
}

struct MemberPayoutConfig: Equatable, Sendable {
    let method: PayoutMethodKind
    let destination: String?
    let label: String?

    var effectiveDisplayName: String {
        if let label, !label.isEmpty, method == .mobileWallet || method == .customLink {
            return label
        }
        return method.displayName
    }

    /// Human-readable recipient detail (e.g. "alice@instapay", "@omar", "$alex", "01012345678").
    var recipientDetail: String? {
        switch method {
        case .cash:
            return nil
        case .instapay:
            if let label, !label.isEmpty { return label }
            if let card = PayoutInputParser.cardNumber(from: destination) { return "Card ending in \(card.suffix(4))" }
            if let destination, !destination.isEmpty {
                return PayoutInputParser.validatedInstaPayURL(from: destination) != nil ? "Share Link saved" : destination
            }
            return nil
        case .telda:
            if let label, !label.isEmpty { return label }
            if let destination, !destination.isEmpty {
                return PayoutInputParser.validatedTeldaURL(from: destination) != nil ? "Telda link saved" : destination
            }
            return nil
        case .mobileWallet:
            return destination
        case .appleCash:
            return destination ?? "Messages or Tap to Cash"
        case .venmo:
            return destination.map { "@\($0)" }
        case .cashApp:
            return destination.map { "$\($0)" }
        case .payPal:
            return destination.map { "paypal.me/\($0)" }
        case .customLink:
            if let destination, let url = PayoutInputParser.validatedCustomHTTPSURL(from: destination), let host = url.host {
                let path = url.path == "/" ? "" : url.path
                return "\(host)\(path)"
            }
            return "Invalid link"
        }
    }

    var summaryText: String {
        if let detail = recipientDetail, !detail.isEmpty {
            return "\(effectiveDisplayName) · \(detail)"
        }
        return effectiveDisplayName
    }

    var canUseGuidedHandoff: Bool {
        method != .cash
    }
}

extension Member {
    var payoutConfig: MemberPayoutConfig? {
        guard let payoutMethod else { return nil }
        return MemberPayoutConfig(
            method: payoutMethod,
            destination: payoutDestination,
            label: payoutLabel
        )
    }

    var payoutSnapshot: MemberPayoutSnapshot {
        MemberPayoutSnapshot(
            method: payoutMethod,
            destination: payoutDestination,
            label: payoutLabel
        )
    }
}

struct ParsedPayoutInput: Equatable, Sendable {
    let method: PayoutMethodKind
    let destination: String?
    let label: String?
}

enum PayoutInputParser {
    private static let allowedHandleChars = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
    private static let allowedTokenChars = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
    private static let allowedSignatureChars = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789+/=%-_")
    private static let allowedVenmoChars = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
    private static let reservedProfilePaths: Set<String> = [
        "about", "legal", "help", "support", "login", "signin", "signup", "settings",
        "business", "contact", "privacy", "terms", "download", "app", "pay", "charge",
        "home", "send", "request", "account", "profile", "myaccount", "security", "faq",
    ]

    static func parse(
        method: PayoutMethodKind,
        rawDestination: String?,
        rawLabel: String? = nil
    ) throws -> ParsedPayoutInput {
        let trimmedDest = rawDestination?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let trimmedLabel: String? = method.supportsCustomLabel
            ? try DomainValidation.optionalText(rawLabel, label: "Label", max: 40)
            : nil

        switch method {
        case .cash:
            return ParsedPayoutInput(method: .cash, destination: nil, label: nil)

        case .instapay:
            return try parseInstaPay(trimmedDest)

        case .telda:
            return try parseTelda(trimmedDest)

        case .mobileWallet:
            let phone = try egyptianMobile(from: trimmedDest)
                ?? parsePhone(trimmedDest, fieldName: "Mobile wallet phone number")
            return ParsedPayoutInput(method: .mobileWallet, destination: phone, label: trimmedLabel)

        case .appleCash:
            if trimmedDest.isEmpty {
                return ParsedPayoutInput(method: .appleCash, destination: nil, label: nil)
            }
            let contact = try parseAppleCashContact(trimmedDest)
            return ParsedPayoutInput(method: .appleCash, destination: contact, label: nil)

        case .venmo:
            let handle = try parseVenmo(trimmedDest)
            return ParsedPayoutInput(method: .venmo, destination: handle, label: nil)

        case .cashApp:
            let tag = try parseCashApp(trimmedDest)
            return ParsedPayoutInput(method: .cashApp, destination: tag, label: nil)

        case .payPal:
            let handle = try parsePayPal(trimmedDest)
            return ParsedPayoutInput(method: .payPal, destination: handle, label: nil)

        case .customLink:
            let urlString = try parseCustomHTTPSLink(trimmedDest)
            return ParsedPayoutInput(method: .customLink, destination: urlString, label: trimmedLabel)
        }
    }

    // MARK: - Shared URL Validators (used at both save time and launch time)

    /// Validates and normalizes an HTTPS URL. Strips default port 443; rejects userinfo and disallowed hosts/ports.
    static func normalizeHTTPSURL(
        _ raw: String,
        allowedHosts: Set<String>? = nil,
        allowExplicitCustomPort: Bool = false
    ) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace) else { return nil }
        guard var comps = URLComponents(string: trimmed),
              comps.scheme?.lowercased() == "https",
              comps.user == nil, comps.password == nil,
              let rawHost = comps.host, !rawHost.isEmpty else {
            return nil
        }
        let host = rawHost.lowercased()
        if let allowedHosts {
            guard allowedHosts.contains(host) else { return nil }
        } else {
            guard host.contains("."), !host.hasPrefix("."), !host.hasSuffix(".") else { return nil }
        }
        if let port = comps.port {
            if port == 443 {
                comps.port = nil
            } else if !allowExplicitCustomPort || !(1...65535).contains(port) {
                return nil
            }
        }
        comps.scheme = "https"
        comps.host = host
        return comps.url
    }

    /// Validates an official InstaPay link: a Share Link (https://ipn.eg/S/<handle>/instapay/<token>) or the signed one
    /// inside an InstaPay QR code (https://ipn.eg/C/Q/<handle>/instapay?ISIGN=<signature>).
    static func validatedInstaPayURL(from raw: String) -> (url: URL, ipa: String)? {
        guard let url = normalizeHTTPSURL(raw, allowedHosts: ["ipn.eg"]),
              url.fragment == nil, !url.path.contains("//") else {
            return nil
        }
        let segments = url.path.split(separator: "/").map(String.init)
        guard segments.count == 4, !segments.contains("."), !segments.contains("..") else {
            return nil
        }
        let rawHandle: String
        if ["S", "R"].contains(segments[0].uppercased()), segments[2].lowercased() == "instapay" {
            guard url.query == nil,
                  (1...64).contains(segments[3].count),
                  segments[3].unicodeScalars.allSatisfy({ allowedTokenChars.contains($0) }) else {
                return nil
            }
            rawHandle = segments[1]
        } else if segments[0].uppercased() == "C", segments[1].uppercased() == "Q", segments[3].lowercased() == "instapay" {
            // InstaPay checks the signature, so it has to be opened exactly as scanned, without Foundation repairing it.
            guard let query = url.query(percentEncoded: true), query.hasPrefix("ISIGN="),
                  raw.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?\(query)"),
                  (7...300).contains(query.count),
                  query.unicodeScalars.dropFirst(6).allSatisfy({ allowedSignatureChars.contains($0) }) else {
                return nil
            }
            rawHandle = segments[2]
        } else {
            return nil
        }
        // `path` is already decoded. Decoding again could show a different name than the link opens.
        let handle = rawHandle.lowercased()
        guard (1...64).contains(handle.count),
              handle.unicodeScalars.allSatisfy({ allowedHandleChars.contains($0) }) else {
            return nil
        }
        return (url, "\(handle)@instapay")
    }

    /// Validates an official Telda Universal Link (https://telda.me/<handle> or https://links.telda.app/<slug>).
    static func validatedTeldaURL(from raw: String) -> (url: URL, handleLabel: String?)? {
        guard let url = normalizeHTTPSURL(raw, allowedHosts: ["telda.me", "links.telda.app"]),
              let host = url.host?.lowercased(),
              url.fragment == nil else {
            return nil
        }
        let segments = url.path.split(separator: "/").map(String.init)
        guard !segments.isEmpty, !segments.contains("."), !segments.contains("..") else {
            return nil
        }
        if host == "telda.me" {
            guard segments.count == 1, url.query == nil else { return nil }
            let rawSeg = segments[0]
            let bare = rawSeg.hasPrefix("@") ? String(rawSeg.dropFirst()) : rawSeg
            guard (2...40).contains(bare.count),
                  !reservedProfilePaths.contains(bare.lowercased()),
                  bare.unicodeScalars.allSatisfy({ allowedHandleChars.contains($0) }) else {
                return nil
            }
            return (url, "@\(bare)")
        } else {
            guard (1...2).contains(segments.count),
                  !reservedProfilePaths.contains(segments[0].lowercased()),
                  segments.allSatisfy({ seg in (1...80).contains(seg.count) && seg.unicodeScalars.allSatisfy({ allowedHandleChars.contains($0) }) }) else {
                return nil
            }
            return (url, nil)
        }
    }

    static func validatedCustomHTTPSURL(from raw: String) -> URL? {
        guard raw.count <= 300 else { return nil }
        return normalizeHTTPSURL(raw, allowedHosts: nil, allowExplicitCustomPort: true)
    }

    // MARK: - Provider-Specific Parsers

    private static func parseInstaPay(_ input: String) throws -> ParsedPayoutInput {
        guard !input.isEmpty, input.count <= 500 else {
            throw AppError.validation("Enter an InstaPay mobile number, 16-digit card number, address (name@instapay), or Share Link (https://ipn.eg/S/…).")
        }

        if let number = numberDigits(in: input) {
            guard let destination = egyptianMobile(from: input) ?? cardNumber(from: input) else {
                throw AppError.validation(number.digits.count > 14
                    ? "Check the card number. It should be the 16 digits on the front of the card."
                    : "Enter an Egyptian mobile number, like 010 1234 5678, or a 16-digit card number.")
            }
            return ParsedPayoutInput(method: .instapay, destination: destination, label: nil)
        }

        if let rawURLToken = extractFirstURLToken(from: input, bareHostPrefix: "ipn.eg/") {
            let normalizedCandidate = rawURLToken.lowercased().hasPrefix("http://") || rawURLToken.lowercased().hasPrefix("https://")
                ? rawURLToken
                : "https://\(rawURLToken)"
            guard let (url, canonicalIPA) = validatedInstaPayURL(from: normalizedCandidate) else {
                throw AppError.validation("This isn’t an InstaPay link to a person. Use the link InstaPay shares, or the one in its QR code.")
            }
            // Reject pasted text if an explicit @instapay address conflicts with the link's own recipient handle.
            let textIPAs = extractAllInstaPayIPAs(from: input)
            if textIPAs.contains(where: { $0 != canonicalIPA }) {
                throw AppError.validation("The InstaPay address in the pasted text does not match the payment link.")
            }
            return ParsedPayoutInput(
                method: .instapay,
                destination: url.absoluteString,
                label: canonicalIPA
            )
        }

        if input.lowercased().contains("://") || input.lowercased().hasPrefix("http") {
            throw AppError.validation("InstaPay links must start with https://ipn.eg/.")
        }

        let tokens = input.split(whereSeparator: \.isWhitespace)
        if tokens.count == 1, let ipa = extractAllInstaPayIPAs(from: input).first {
            return ParsedPayoutInput(method: .instapay, destination: ipa, label: nil)
        }

        throw AppError.validation("Enter an InstaPay mobile number, 16-digit card number, address (name@instapay), or Share Link (https://ipn.eg/S/…).")
    }

    /// The 16 digits of a card number typed with or without spaces, or nil if it has a typo (cards carry a check digit).
    static func cardNumber(from raw: String?) -> String? {
        guard let raw, let (digits, hasPlus) = numberDigits(in: raw),
              !hasPlus, digits.count == 16, digits.first != "0" else { return nil }
        let checksum = digits.reversed().enumerated().reduce(0) { sum, item in
            let digit = item.element.wholeNumberValue ?? 0
            guard item.offset % 2 == 1 else { return sum + digit }
            return sum + (digit > 4 ? digit * 2 - 9 : digit * 2)
        }
        return checksum % 10 == 0 ? digits : nil
    }

    /// An Egyptian mobile number in the 11-digit form used there (01012345678), however it's saved in Contacts:
    /// +20 10…, 0020 10…, +20 010…, or already local.
    static func egyptianMobile(from raw: String?) -> String? {
        guard let raw, var digits = numberDigits(in: raw)?.digits else { return nil }
        if let countryCode = ["0020", "20"].first(where: digits.hasPrefix) {
            digits.removeFirst(countryCode.count)
            if !digits.hasPrefix("0") { digits = "0" + digits }
        }
        guard digits.count == 11, ["010", "011", "012", "015"].contains(String(digits.prefix(3))) else { return nil }
        return digits
    }

    /// ASCII digits from a typed, pasted, or saved number in any numerals (including Arabic-Indic ٠١٢٣٤٥٦٧٨٩), ignoring
    /// spaces, dashes, brackets, and the invisible marks Contacts adds. Nil if it holds anything else.
    private static func numberDigits(in text: String) -> (digits: String, hasPlus: Bool)? {
        var digits = "", hasPlus = false
        for scalar in text.unicodeScalars {
            let traits = scalar.properties
            if traits.isWhitespace || traits.isDash || traits.generalCategory == .format || "().".unicodeScalars.contains(scalar) {
                continue
            }
            if scalar == "+", digits.isEmpty, !hasPlus {
                hasPlus = true
                continue
            }
            guard traits.numericType == .decimal, let digit = traits.numericValue, (0...9).contains(digit) else { return nil }
            digits.append(String(Int(digit)))
        }
        return digits.isEmpty ? nil : (digits, hasPlus)
    }

    private static func extractAllInstaPayIPAs(from text: String) -> [String] {
        var found: [String] = []
        let singleToken = !text.contains(where: \.isWhitespace)
        for rawToken in text.split(whereSeparator: \.isWhitespace) {
            let token = singleToken
                ? String(rawToken)
                : String(rawToken).trimmingCharacters(in: CharacterSet(charactersIn: ",;()[]<>\"'"))
            let lower = token.lowercased()
            guard lower.hasSuffix("@instapay") else { continue }
            let local = String(lower.dropLast("@instapay".count))
            guard (1...64).contains(local.count),
                  local.unicodeScalars.allSatisfy({ allowedHandleChars.contains($0) }) else {
                continue
            }
            found.append("\(local)@instapay")
        }
        return found
    }

    private static func parseTelda(_ input: String) throws -> ParsedPayoutInput {
        guard !input.isEmpty, input.count <= 300 else {
            throw AppError.validation("Enter a Telda share link (telda.me / links.telda.app), @username, or phone number.")
        }

        if let rawURLToken = extractFirstURLToken(from: input, bareHostPrefix: "telda.me/")
            ?? extractFirstURLToken(from: input, bareHostPrefix: "links.telda.app/") {
            let normalizedCandidate = rawURLToken.lowercased().hasPrefix("http://") || rawURLToken.lowercased().hasPrefix("https://")
                ? rawURLToken
                : "https://\(rawURLToken)"
            guard let (url, handleLabel) = validatedTeldaURL(from: normalizedCandidate) else {
                throw AppError.validation("Telda links must be valid https://telda.me/… or https://links.telda.app/… profile links.")
            }
            return ParsedPayoutInput(method: .telda, destination: url.absoluteString, label: handleLabel)
        }

        if input.lowercased().contains("://") {
            throw AppError.validation("Telda links must use https://telda.me/ or https://links.telda.app/.")
        }

        if let phone = try? parsePhone(input, fieldName: "Telda phone number") {
            return ParsedPayoutInput(method: .telda, destination: phone, label: nil)
        }

        let bare = input.hasPrefix("@") ? String(input.dropFirst()) : input
        guard (2...40).contains(bare.count),
              !reservedProfilePaths.contains(bare.lowercased()),
              bare.unicodeScalars.allSatisfy({ allowedHandleChars.contains($0) }) else {
            throw AppError.validation("Enter a valid Telda @username, phone number, or Telda share link.")
        }
        return ParsedPayoutInput(method: .telda, destination: "@\(bare)", label: nil)
    }

    private static func parsePhone(_ input: String, fieldName: String) throws -> String {
        let stripped = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stripped.isEmpty else {
            throw AppError.validation("\(fieldName) is required.")
        }
        guard let (normalizedDigits, hasLeadingPlus) = numberDigits(in: stripped) else {
            throw AppError.validation("Enter a valid \(fieldName.lowercased()).")
        }

        guard (8...16).contains(normalizedDigits.count) else {
            throw AppError.validation("Enter a valid \(fieldName.lowercased()) (8 to 16 digits).")
        }
        return hasLeadingPlus ? "+\(normalizedDigits)" : normalizedDigits
    }

    private static func parseAppleCashContact(_ input: String) throws -> String {
        guard input.count <= 120 else {
            throw AppError.validation("Enter a valid phone number or Apple Account email.")
        }
        if input.contains("@") {
            let parts = input.split(separator: "@", omittingEmptySubsequences: false)
            guard parts.count == 2,
                  !parts[0].isEmpty,
                  parts[1].contains("."),
                  !parts[1].hasPrefix("."),
                  !parts[1].hasSuffix("."),
                  !input.contains(where: \.isWhitespace) else {
                throw AppError.validation("Enter a valid phone number or Apple Account email.")
            }
            return input.lowercased()
        }
        return try parsePhone(input, fieldName: "Phone number")
    }

    private static func parseVenmo(_ input: String) throws -> String {
        guard !input.isEmpty else {
            throw AppError.validation("Enter a Venmo @username or profile link.")
        }
        var candidate = input
        if let rawURL = extractFirstURLToken(from: input, bareHostPrefix: "venmo.com/") {
            let normalized = rawURL.lowercased().hasPrefix("http") ? rawURL : "https://\(rawURL)"
            guard let url = normalizeHTTPSURL(normalized, allowedHosts: ["venmo.com", "www.venmo.com"]) else {
                throw AppError.validation("Enter a valid Venmo @username or https://venmo.com/ profile link.")
            }
            let segments = url.path.split(separator: "/").map(String.init)
            if segments.count == 2, segments[0].lowercased() == "u" {
                candidate = segments[1]
            } else if segments.count == 1 {
                candidate = segments[0]
            } else {
                throw AppError.validation("Enter a valid Venmo @username or profile link.")
            }
        } else if input.lowercased().contains("://") {
            throw AppError.validation("Enter a valid Venmo @username or https://venmo.com/ profile link.")
        }
        if candidate.hasPrefix("@") {
            candidate = String(candidate.dropFirst())
        }
        guard (1...40).contains(candidate.count),
              !reservedProfilePaths.contains(candidate.lowercased()),
              candidate.unicodeScalars.allSatisfy({ allowedVenmoChars.contains($0) }) else {
            throw AppError.validation("Enter a valid Venmo @username (letters, numbers, hyphens, or underscores).")
        }
        return candidate
    }

    private static func parseCashApp(_ input: String) throws -> String {
        guard !input.isEmpty else {
            throw AppError.validation("Enter a Cash App $cashtag or cash.app link.")
        }
        var candidate = input
        if let rawURL = extractFirstURLToken(from: input, bareHostPrefix: "cash.app/") {
            let normalized = rawURL.lowercased().hasPrefix("http") ? rawURL : "https://\(rawURL)"
            guard let url = normalizeHTTPSURL(normalized, allowedHosts: ["cash.app", "www.cash.app"]) else {
                throw AppError.validation("Enter a valid Cash App $cashtag or https://cash.app/$… link.")
            }
            let segments = url.path.split(separator: "/").map(String.init)
            guard segments.count == 1, segments[0].hasPrefix("$") else {
                throw AppError.validation("Cash App links must be in the format https://cash.app/$cashtag.")
            }
            candidate = segments[0]
        } else if input.lowercased().contains("://") {
            throw AppError.validation("Enter a valid Cash App $cashtag or https://cash.app/$… link.")
        }
        if candidate.hasPrefix("$") {
            candidate = String(candidate.dropFirst())
        }
        guard (1...30).contains(candidate.count),
              !reservedProfilePaths.contains(candidate.lowercased()),
              candidate.unicodeScalars.allSatisfy({ allowedVenmoChars.contains($0) }) else {
            throw AppError.validation("Enter a valid Cash App $cashtag (letters, numbers, hyphens, or underscores).")
        }
        return candidate
    }

    private static func parsePayPal(_ input: String) throws -> String {
        guard !input.isEmpty else {
            throw AppError.validation("Enter a PayPal.Me username or link.")
        }
        var candidate = input
        if let rawURL = extractFirstURLToken(from: input, bareHostPrefix: "paypal.me/")
            ?? extractFirstURLToken(from: input, bareHostPrefix: "paypal.com/paypalme/") {
            let normalized = rawURL.lowercased().hasPrefix("http") ? rawURL : "https://\(rawURL)"
            guard let url = normalizeHTTPSURL(
                normalized,
                allowedHosts: ["paypal.me", "www.paypal.me", "paypal.com", "www.paypal.com"]
            ), let host = url.host?.lowercased() else {
                throw AppError.validation("Enter a valid PayPal.Me username or https://paypal.me/ link.")
            }
            let segments = url.path.split(separator: "/").map(String.init)
            if (host == "paypal.me" || host == "www.paypal.me"), segments.count == 1 {
                candidate = segments[0]
            } else if (host == "paypal.com" || host == "www.paypal.com"),
                      segments.count == 2,
                      segments[0].lowercased() == "paypalme" {
                candidate = segments[1]
            } else {
                throw AppError.validation("Enter a valid PayPal.Me profile link (https://paypal.me/username).")
            }
        } else if input.lowercased().contains("://") {
            throw AppError.validation("Enter a valid PayPal.Me username or https://paypal.me/ link.")
        }
        if candidate.hasPrefix("@") {
            candidate = String(candidate.dropFirst())
        }
        guard (1...40).contains(candidate.count),
              !reservedProfilePaths.contains(candidate.lowercased()),
              candidate.unicodeScalars.allSatisfy({ allowedHandleChars.contains($0) }) else {
            throw AppError.validation("Enter a valid PayPal.Me username.")
        }
        return candidate
    }

    private static func parseCustomHTTPSLink(_ input: String) throws -> String {
        guard let url = validatedCustomHTTPSURL(from: input) else {
            throw AppError.validation("Payment links must be a valid https:// URL without embedded credentials.")
        }
        return url.absoluteString
    }

    private static func extractFirstURLToken(from text: String, bareHostPrefix: String) -> String? {
        let singleToken = !text.contains(where: \.isWhitespace)
        for rawToken in text.split(whereSeparator: \.isWhitespace) {
            // Preserve exact path characters (including trailing '.') when the input is a single URL token.
            let cleaned = singleToken
                ? String(rawToken)
                : String(rawToken).trimmingCharacters(in: CharacterSet(charactersIn: ",;()[]<>\"'"))
            let lower = cleaned.lowercased()
            if lower.hasPrefix("https://") || lower.hasPrefix("http://") || lower.hasPrefix(bareHostPrefix) {
                return cleaned
            }
        }
        return nil
    }
}

struct PayoutCopyItem: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let value: String
    /// Shown instead of `value`, e.g. a card number in groups of four.
    var displayValue: String? = nil
}

struct PayoutLaunchPlan: Equatable, Sendable {
    let method: PayoutMethodKind
    let providerDisplayName: String
    let primaryActionTitle: String?
    let launchURL: URL?
    let verifiedOrigin: String?
    let usesMessagesCompose: Bool
    let messageRecipient: String?
    let messageBody: String?
    let autoCopyAmountOnLaunch: Bool
    let clipboardAmount: String
    let copyItems: [PayoutCopyItem]
    let guidance: String
    let secondaryTip: String?
    let blockingWarning: String?
    /// Copied instead of the amount when the payment app can't preselect the person.
    var recipientToCopyOnLaunch: String? = nil
    /// Shows Apple's card for this app instead of opening a link. The card's Open button starts the app without one.
    var appStoreID: String? = nil
}

enum PayoutActionBuilder {
    /// Formats minor units as an exact ASCII decimal string (e.g. 1250 with 2 digits -> "12.50") using integer math.
    static func exactDecimalAmount(minor: Int, digits: Int) -> String {
        let clamped = max(0, minor)
        guard digits > 0 else { return "\(clamped)" }
        let factor = (0..<digits).reduce(1) { acc, _ in acc * 10 }
        let whole = clamped / factor
        let frac = clamped % factor
        let fracPadded = String(format: "%0*d", digits, frac)
        return "\(whole).\(fracPadded)"
    }

    /// Formats minor units cleanly for pasting into payment apps (strips trailing ".00" for whole amounts like "150").
    static func clipboardAmount(minor: Int, digits: Int) -> String {
        let clamped = max(0, minor)
        guard digits > 0 else { return "\(clamped)" }
        let factor = (0..<digits).reduce(1) { acc, _ in acc * 10 }
        let whole = clamped / factor
        let frac = clamped % factor
        if frac == 0 {
            return "\(whole)"
        }
        let fracPadded = String(format: "%0*d", digits, frac)
        return "\(whole).\(fracPadded)"
    }

    static func launchPlan(
        config: MemberPayoutConfig,
        amountMinor: Int,
        household: Household,
        weekKey: String,
        memberName: String
    ) -> PayoutLaunchPlan {
        let exactDecimal = exactDecimalAmount(minor: amountMinor, digits: household.digits)
        let copyAmount = clipboardAmount(minor: amountMinor, digits: household.digits)
        let formattedMoney = household.money(amountMinor)
        let weekLabel = household.weekRangeLabel(for: weekKey)
        let note = "OzO Chores · \(weekLabel)"
        let providerName = config.effectiveDisplayName

        // Fail closed if the member's synced payout method does not support this household's currency.
        if !config.method.supportsCurrency(household.currency) {
            let expectedCurrency = config.method.supportedCurrencies?.sorted().joined(separator: "/") ?? "another currency"
            return PayoutLaunchPlan(
                method: config.method,
                providerDisplayName: providerName,
                primaryActionTitle: nil,
                launchURL: nil,
                verifiedOrigin: nil,
                usesMessagesCompose: false,
                messageRecipient: nil,
                messageBody: nil,
                autoCopyAmountOnLaunch: false,
                clipboardAmount: copyAmount,
                copyItems: [],
                guidance: "\(config.method.displayName) sends \(expectedCurrency) only, while this household tracks rewards in \(household.currency).",
                secondaryTip: "Edit \(memberName)’s payout method to a \(household.currency)-compatible method, or convert and send manually before confirming.",
                blockingWarning: "Currency mismatch: \(config.method.displayName) only supports \(expectedCurrency), not \(household.currency)."
            )
        }

        // Always revalidate synced CloudKit destinations before copying or launching external URLs.
        let validated: ParsedPayoutInput
        if config.method == .cash {
            validated = ParsedPayoutInput(method: .cash, destination: nil, label: nil)
        } else {
            guard let parsed = try? PayoutInputParser.parse(
                method: config.method,
                rawDestination: config.destination,
                rawLabel: config.method.supportsCustomLabel ? config.label : nil
            ) else {
                // Card numbers aren't in the offline copy, so they're missing until the first sync after launch.
                let isWaitingForCard = config.method == .instapay && config.destination == nil
                return PayoutLaunchPlan(
                    method: config.method,
                    providerDisplayName: providerName,
                    primaryActionTitle: nil,
                    launchURL: nil,
                    verifiedOrigin: nil,
                    usesMessagesCompose: false,
                    messageRecipient: nil,
                    messageBody: nil,
                    autoCopyAmountOnLaunch: false,
                    clipboardAmount: copyAmount,
                    copyItems: [],
                    guidance: isWaitingForCard
                        ? "Card numbers aren’t kept on this device while it’s offline. \(memberName)’s appears here once the app syncs."
                        : "The saved \(providerName) destination could not be verified and was blocked for safety.",
                    secondaryTip: isWaitingForCard
                        ? "If it doesn’t appear, tap Edit above to enter it again."
                        : "Tap Edit above to update \(memberName)’s payout details.",
                    blockingWarning: isWaitingForCard
                        ? "Waiting to sync the card number."
                        : "Invalid saved payout destination — edit before sending."
                )
            }
            validated = parsed
        }

        var baseCopyItems: [PayoutCopyItem] = [
            PayoutCopyItem(id: "amount", title: "Amount (\(household.currency))", value: copyAmount)
        ]

        switch validated.method {
        case .instapay:
            if let dest = validated.destination,
               let (url, canonicalIPA) = PayoutInputParser.validatedInstaPayURL(from: dest) {
                baseCopyItems.append(PayoutCopyItem(id: "handle", title: "InstaPay address", value: canonicalIPA))
                return PayoutLaunchPlan(
                    method: .instapay,
                    providerDisplayName: "InstaPay",
                    primaryActionTitle: "Copy Amount & Open InstaPay",
                    launchURL: url,
                    verifiedOrigin: url.host,
                    usesMessagesCompose: false,
                    messageRecipient: nil,
                    messageBody: nil,
                    autoCopyAmountOnLaunch: true,
                    clipboardAmount: copyAmount,
                    copyItems: baseCopyItems,
                    guidance: "Opens InstaPay on \(memberName) and copies \(copyAmount). InstaPay doesn’t let other apps fill in the amount, so paste or type it there, then confirm with your IPN PIN.",
                    secondaryTip: "After sending in InstaPay, come back here to confirm it.",
                    blockingWarning: nil
                )
            } else {
                let recipient = validated.destination ?? ""
                let card = PayoutInputParser.cardNumber(from: recipient)
                let isMobile = PayoutInputParser.egyptianMobile(from: recipient) != nil
                let title = card != nil ? "Card number" : isMobile ? "Mobile number" : "InstaPay address"
                let target = card != nil ? "a card" : isMobile ? "a mobile number" : "an InstaPay address"
                baseCopyItems.insert(PayoutCopyItem(
                    id: "handle",
                    title: title,
                    value: recipient,
                    displayValue: card.map { digits in
                        stride(from: 0, to: digits.count, by: 4).map { String(digits.dropFirst($0).prefix(4)) }.joined(separator: " ")
                    }
                ), at: 0)
                return PayoutLaunchPlan(
                    method: .instapay,
                    providerDisplayName: "InstaPay",
                    primaryActionTitle: "Copy \(card != nil || isMobile ? "Number" : "Address") for InstaPay",
                    // InstaPay answers "Invalid Link" to every link that doesn't name a person, even its own ipn://.
                    launchURL: nil,
                    verifiedOrigin: nil,
                    usesMessagesCompose: false,
                    messageRecipient: nil,
                    messageBody: nil,
                    autoCopyAmountOnLaunch: false,
                    clipboardAmount: copyAmount,
                    copyItems: baseCopyItems,
                    guidance: "Copies \(memberName)’s \(card != nil ? "card number" : isMobile ? "mobile number" : title) and shows InstaPay at the bottom of the screen. Tap Open there, or open InstaPay yourself. Choose to send to \(target), paste it, then enter \(copyAmount).",
                    secondaryTip: isMobile
                        ? "The number must be registered with InstaPay. To open it straight on \(memberName), tap Edit above and scan their InstaPay QR."
                        : "Check the name InstaPay shows before you confirm. If \(memberName) has InstaPay, tap Edit above and scan their QR to open it straight on them.",
                    blockingWarning: nil,
                    recipientToCopyOnLaunch: recipient,
                    appStoreID: "1592108795"
                )
            }

        case .telda:
            let destination = validated.destination ?? ""
            if let (url, handleLabel) = PayoutInputParser.validatedTeldaURL(from: destination) {
                if let handleLabel, !handleLabel.isEmpty {
                    baseCopyItems.append(PayoutCopyItem(id: "handle", title: "Telda handle", value: handleLabel))
                }
                return PayoutLaunchPlan(
                    method: .telda,
                    providerDisplayName: "Telda",
                    primaryActionTitle: "Copy Amount & Open Telda",
                    launchURL: url,
                    verifiedOrigin: url.host,
                    usesMessagesCompose: false,
                    messageRecipient: nil,
                    messageBody: nil,
                    autoCopyAmountOnLaunch: true,
                    clipboardAmount: copyAmount,
                    copyItems: baseCopyItems,
                    guidance: "Copies \(copyAmount) and opens Telda via \(memberName)’s link so you can paste the amount and send for free.",
                    secondaryTip: "Telda-to-Telda transfers are free; if you don't use Telda, you can also pay a linked Telda card via InstaPay.",
                    blockingWarning: nil
                )
            } else {
                let title = destination.hasPrefix("@") ? "Telda handle" : "Telda phone"
                if !destination.isEmpty {
                    baseCopyItems.insert(PayoutCopyItem(id: "handle", title: title, value: destination), at: 0)
                }
                return PayoutLaunchPlan(
                    method: .telda,
                    providerDisplayName: "Telda",
                    primaryActionTitle: "Copy Amount & Open Telda",
                    launchURL: URL(string: "https://telda.me/"),
                    verifiedOrigin: "telda.me",
                    usesMessagesCompose: false,
                    messageRecipient: nil,
                    messageBody: nil,
                    autoCopyAmountOnLaunch: true,
                    clipboardAmount: copyAmount,
                    copyItems: baseCopyItems,
                    guidance: "Copies \(copyAmount) and opens Telda. Send to \(destination.isEmpty ? memberName : destination) inside Telda.",
                    secondaryTip: "Telda-to-Telda transfers are free; if you don't use Telda, you can also pay a linked Telda card via InstaPay.",
                    blockingWarning: nil
                )
            }

        case .mobileWallet:
            let walletName = validated.label ?? PayoutMethodKind.mobileWallet.displayName
            if let phone = validated.destination, !phone.isEmpty {
                baseCopyItems.insert(PayoutCopyItem(id: "handle", title: "\(walletName) number", value: phone), at: 0)
            }
            return PayoutLaunchPlan(
                method: .mobileWallet,
                providerDisplayName: walletName,
                primaryActionTitle: nil,
                launchURL: nil,
                verifiedOrigin: nil,
                usesMessagesCompose: false,
                messageRecipient: nil,
                messageBody: nil,
                autoCopyAmountOnLaunch: false,
                clipboardAmount: copyAmount,
                copyItems: baseCopyItems,
                guidance: "Copy the wallet number and amount, then transfer via your mobile wallet app or InstaPay.",
                secondaryTip: "After sending, come back here to confirm it.",
                blockingWarning: nil
            )

        case .appleCash:
            if let contact = validated.destination, !contact.isEmpty {
                baseCopyItems.append(PayoutCopyItem(id: "handle", title: "Apple Cash contact", value: contact))
            }
            let messageBody = "OzO Chores reward for \(weekLabel): \(formattedMoney)"
            return PayoutLaunchPlan(
                method: .appleCash,
                providerDisplayName: "Apple Cash",
                primaryActionTitle: "Open Messages for Apple Cash",
                launchURL: nil,
                verifiedOrigin: nil,
                usesMessagesCompose: true,
                messageRecipient: validated.destination,
                messageBody: messageBody,
                autoCopyAmountOnLaunch: true,
                clipboardAmount: copyAmount,
                copyItems: baseCopyItems,
                guidance: "Copies \(copyAmount) and opens Messages addressed to \(memberName). Tap the + button in Messages, choose Apple Cash, paste the amount, and send.",
                secondaryTip: "Paying in person? You can also open Wallet → Apple Cash → Tap to Cash and hold your iPhones together.",
                blockingWarning: nil
            )

        case .venmo:
            let handle = validated.destination ?? ""
            var comps = URLComponents()
            comps.scheme = "https"
            comps.host = "venmo.com"
            comps.path = "/\(handle)"
            comps.queryItems = [
                URLQueryItem(name: "txn", value: "pay"),
                URLQueryItem(name: "amount", value: exactDecimal),
                URLQueryItem(name: "note", value: note),
            ]
            if !handle.isEmpty {
                baseCopyItems.insert(PayoutCopyItem(id: "handle", title: "Venmo", value: "@\(handle)"), at: 0)
            }
            return PayoutLaunchPlan(
                method: .venmo,
                providerDisplayName: "Venmo",
                primaryActionTitle: "Open Venmo (\(formattedMoney))",
                launchURL: handle.isEmpty ? nil : comps.url,
                verifiedOrigin: "venmo.com",
                usesMessagesCompose: false,
                messageRecipient: nil,
                messageBody: nil,
                autoCopyAmountOnLaunch: false,
                clipboardAmount: copyAmount,
                copyItems: baseCopyItems,
                guidance: "Opens Venmo pre-filled with @\(handle), \(formattedMoney), and the week note.",
                secondaryTip: "After confirming in Venmo, come back here to confirm it.",
                blockingWarning: nil
            )

        case .cashApp:
            let tag = validated.destination ?? ""
            var comps = URLComponents()
            comps.scheme = "https"
            comps.host = "cash.app"
            comps.path = "/$\(tag)/\(exactDecimal)"
            if !tag.isEmpty {
                baseCopyItems.insert(PayoutCopyItem(id: "handle", title: "Cash App", value: "$\(tag)"), at: 0)
            }
            return PayoutLaunchPlan(
                method: .cashApp,
                providerDisplayName: "Cash App",
                primaryActionTitle: "Open Cash App (\(formattedMoney))",
                launchURL: tag.isEmpty ? nil : comps.url,
                verifiedOrigin: "cash.app",
                usesMessagesCompose: false,
                messageRecipient: nil,
                messageBody: nil,
                autoCopyAmountOnLaunch: false,
                clipboardAmount: copyAmount,
                copyItems: baseCopyItems,
                guidance: "Opens Cash App pre-filled with $\(tag) and \(formattedMoney).",
                secondaryTip: "After confirming in Cash App, come back here to confirm it.",
                blockingWarning: nil
            )

        case .payPal:
            let handle = validated.destination ?? ""
            var comps = URLComponents()
            comps.scheme = "https"
            comps.host = "paypal.me"
            comps.path = "/\(handle)/\(exactDecimal)\(household.currency.uppercased())"
            if !handle.isEmpty {
                baseCopyItems.insert(PayoutCopyItem(id: "handle", title: "PayPal.Me", value: "paypal.me/\(handle)"), at: 0)
            }
            return PayoutLaunchPlan(
                method: .payPal,
                providerDisplayName: "PayPal",
                primaryActionTitle: "Open PayPal (\(formattedMoney))",
                launchURL: handle.isEmpty ? nil : comps.url,
                verifiedOrigin: "paypal.me",
                usesMessagesCompose: false,
                messageRecipient: nil,
                messageBody: nil,
                autoCopyAmountOnLaunch: false,
                clipboardAmount: copyAmount,
                copyItems: baseCopyItems,
                guidance: "Opens PayPal.Me pre-filled with \(handle) and \(formattedMoney).",
                secondaryTip: "After confirming in PayPal, come back here to confirm it.",
                blockingWarning: nil
            )

        case .customLink:
            let name = validated.label ?? PayoutMethodKind.customLink.displayName
            let url = validated.destination.flatMap(PayoutInputParser.validatedCustomHTTPSURL(from:))
            let origin = url?.host
            if let dest = url?.absoluteString {
                baseCopyItems.append(PayoutCopyItem(id: "handle", title: "\(name) link", value: dest))
            }
            return PayoutLaunchPlan(
                method: .customLink,
                providerDisplayName: name,
                primaryActionTitle: url != nil ? "Copy Amount & Open \(origin ?? name)" : nil,
                launchURL: url,
                verifiedOrigin: origin,
                usesMessagesCompose: false,
                messageRecipient: nil,
                messageBody: nil,
                autoCopyAmountOnLaunch: true,
                clipboardAmount: copyAmount,
                copyItems: baseCopyItems,
                guidance: "Copies \(copyAmount) and opens \(origin ?? memberName + "’s link") over HTTPS.",
                secondaryTip: "Verify the destination domain (\(origin ?? "unknown")) before sending, then come back here to confirm it.",
                blockingWarning: nil
            )

        case .cash:
            return PayoutLaunchPlan(
                method: .cash,
                providerDisplayName: "Cash",
                primaryActionTitle: nil,
                launchURL: nil,
                verifiedOrigin: nil,
                usesMessagesCompose: false,
                messageRecipient: nil,
                messageBody: nil,
                autoCopyAmountOnLaunch: false,
                clipboardAmount: copyAmount,
                copyItems: baseCopyItems,
                guidance: "Pay \(formattedMoney) to \(memberName) in person, then confirm it below.",
                secondaryTip: nil,
                blockingWarning: nil
            )
        }
    }
}
