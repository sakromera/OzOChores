import Foundation

enum FeatureFlags {
    /// Toggle to expose currency-aware payout method setup and guided payment handoffs in the UI.
    static let payoutMethodsEnabled = false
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
            "Paste your InstaPay Share Link (recommended) or name@instapay address."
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
            "Pay in person and mark the week paid in OzOChores."
        }
    }

    var destinationFieldTitle: String {
        switch self {
        case .instapay: "InstaPay Share Link or IPA"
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
        case .instapay: "https://ipn.eg/S/… or name@instapay"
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
            let phone = try parsePhone(trimmedDest, fieldName: "Mobile wallet phone number")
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

    /// Validates an official InstaPay share URL (https://ipn.eg/S/<handle>/instapay/<token>).
    static func validatedInstaPayURL(from raw: String) -> (url: URL, ipa: String)? {
        guard let url = normalizeHTTPSURL(raw, allowedHosts: ["ipn.eg"]),
              url.query == nil, url.fragment == nil else {
            return nil
        }
        let segments = url.path.split(separator: "/").map(String.init)
        guard segments.count == 4,
              !segments.contains("."), !segments.contains(".."),
              ["S", "R"].contains(segments[0].uppercased()),
              segments[2].lowercased() == "instapay" else {
            return nil
        }
        let handle = (segments[1].removingPercentEncoding ?? segments[1]).lowercased()
        let token = segments[3]
        guard (1...64).contains(handle.count),
              handle.unicodeScalars.allSatisfy({ allowedHandleChars.contains($0) }),
              (1...64).contains(token.count),
              token.unicodeScalars.allSatisfy({ allowedTokenChars.contains($0) }) else {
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
            throw AppError.validation("Paste your InstaPay Share Link (https://ipn.eg/S/…) or InstaPay address (name@instapay).")
        }

        if let rawURLToken = extractFirstURLToken(from: input, bareHostPrefix: "ipn.eg/") {
            let normalizedCandidate = rawURLToken.lowercased().hasPrefix("http://") || rawURLToken.lowercased().hasPrefix("https://")
                ? rawURLToken
                : "https://\(rawURLToken)"
            guard let (url, canonicalIPA) = validatedInstaPayURL(from: normalizedCandidate) else {
                throw AppError.validation("InstaPay links must be official https://ipn.eg/S/<name>/instapay/<token> links copied from InstaPay.")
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
            throw AppError.validation("InstaPay links must start with https://ipn.eg/S/.")
        }

        let tokens = input.split(whereSeparator: \.isWhitespace)
        if tokens.count == 1, let ipa = extractAllInstaPayIPAs(from: input).first {
            return ParsedPayoutInput(method: .instapay, destination: ipa, label: nil)
        }

        throw AppError.validation("Paste your InstaPay Share Link (https://ipn.eg/S/…) or address (name@instapay).")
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

    /// Normalizes ASCII, Arabic-Indic (٠١٢٣٤٥٦٧٨٩), and other Unicode decimal digits to ASCII phone digits.
    private static func parsePhone(_ input: String, fieldName: String) throws -> String {
        let stripped = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stripped.isEmpty else {
            throw AppError.validation("\(fieldName) is required.")
        }
        var hasLeadingPlus = false
        var normalizedDigits = ""
        let separators: Set<Character> = [" ", "-", "(", ")", ".", "\u{00A0}", "\u{200E}", "\u{200F}"]

        for (idx, char) in stripped.enumerated() {
            if idx == 0 && char == "+" {
                hasLeadingPlus = true
                continue
            }
            if separators.contains(char) {
                continue
            }
            guard char.unicodeScalars.count == 1,
                  let scalar = char.unicodeScalars.first,
                  scalar.properties.numericType == .decimal,
                  let digit = char.wholeNumberValue,
                  (0...9).contains(digit) else {
                throw AppError.validation("Enter a valid \(fieldName.lowercased()).")
            }
            normalizedDigits.append(String(digit))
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
                secondaryTip: "Edit \(memberName)’s payout method to a \(household.currency)-compatible method, or convert and send manually before marking paid.",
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
                    guidance: "The saved \(providerName) destination could not be verified and was blocked for safety.",
                    secondaryTip: "Tap Edit above to update \(memberName)’s payout details.",
                    blockingWarning: "Invalid saved payout destination — edit before sending."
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
                    guidance: "Opens InstaPay with \(memberName) pre-selected and copies \(copyAmount) so you can paste the amount and confirm with your IPN PIN.",
                    secondaryTip: "After sending in InstaPay, return here and mark the week as paid.",
                    blockingWarning: nil
                )
            } else {
                if let ipa = validated.destination, !ipa.isEmpty {
                    baseCopyItems.insert(PayoutCopyItem(id: "handle", title: "InstaPay address", value: ipa), at: 0)
                }
                return PayoutLaunchPlan(
                    method: .instapay,
                    providerDisplayName: "InstaPay",
                    primaryActionTitle: nil,
                    launchURL: nil,
                    verifiedOrigin: nil,
                    usesMessagesCompose: false,
                    messageRecipient: nil,
                    messageBody: nil,
                    autoCopyAmountOnLaunch: false,
                    clipboardAmount: copyAmount,
                    copyItems: baseCopyItems,
                    guidance: "Copy \(memberName)’s InstaPay address and amount, then send in InstaPay.",
                    secondaryTip: "Tip: Paste their InstaPay Share Link (https://ipn.eg/S/…) in payout settings for one-tap launch.",
                    blockingWarning: nil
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
                secondaryTip: "After sending, return here and mark the week as paid.",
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
                secondaryTip: "After confirming in Venmo, return here and mark the week as paid.",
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
                secondaryTip: "After confirming in Cash App, return here and mark the week as paid.",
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
                secondaryTip: "After confirming in PayPal, return here and mark the week as paid.",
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
                secondaryTip: "Verify the destination domain (\(origin ?? "unknown")) before sending, then return here and mark the week as paid.",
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
                guidance: "Pay \(formattedMoney) to \(memberName) in person, then mark the week as paid.",
                secondaryTip: nil,
                blockingWarning: nil
            )
        }
    }
}
