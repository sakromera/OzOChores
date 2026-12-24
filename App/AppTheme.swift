import SwiftUI
import UIKit

enum AppTheme: String, CaseIterable, Identifiable, Sendable {
    case oceanMint
    case sunnyFamily
    case royalBerry
    case botanicalSage

    var id: String { rawValue }

    var name: String {
        switch self {
        case .oceanMint: "Ocean Mint"
        case .sunnyFamily: "Sunny Family"
        case .royalBerry: "Royal Berry"
        case .botanicalSage: "Botanical Sage"
        }
    }

    var tagline: String {
        switch self {
        case .oceanMint: "Fresh teal & ocean blue"
        case .sunnyFamily: "Warm coral & sunny amber"
        case .royalBerry: "Playful indigo & berry"
        case .botanicalSage: "Calm forest & sage"
        }
    }

    var alternateIconName: String? {
        switch self {
        case .oceanMint: nil
        case .sunnyFamily: "AppIconSunny"
        case .royalBerry: "AppIconRoyal"
        case .botanicalSage: "AppIconSage"
        }
    }

    var accent: Color {
        switch self {
        case .oceanMint: Color(hex: 0x0A8499)
        case .sunnyFamily: Color(hex: 0xE85A28)
        case .royalBerry: Color(hex: 0x5B4FE8)
        case .botanicalSage: Color(hex: 0x1E7F5C)
        }
    }

    var heroStart: Color {
        switch self {
        case .oceanMint: Color(hex: 0x0A8499)
        case .sunnyFamily: Color(hex: 0xF26430)
        case .royalBerry: Color(hex: 0x5B4FE8)
        case .botanicalSage: Color(hex: 0x1E7F5C)
        }
    }

    var heroEnd: Color {
        switch self {
        case .oceanMint: Color(hex: 0x175BC7)
        case .sunnyFamily: Color(hex: 0xF79D2B)
        case .royalBerry: Color(hex: 0x9B51E0)
        case .botanicalSage: Color(hex: 0x2E9B72)
        }
    }

    var positive: Color {
        switch self {
        case .oceanMint: Color(hex: 0x15AE76)
        case .sunnyFamily: Color(hex: 0x2EAD6B)
        case .royalBerry: Color(hex: 0x1FB87A)
        case .botanicalSage: Color(hex: 0x2E9B72)
        }
    }

    var rewardGold: Color {
        switch self {
        case .oceanMint: Color(hex: 0xF5A623)
        case .sunnyFamily: Color(hex: 0xF7B32B)
        case .royalBerry: Color(hex: 0xF5B731)
        case .botanicalSage: Color(hex: 0xD9822B)
        }
    }

    var secondaryAccent: Color {
        switch self {
        case .oceanMint: Color(hex: 0x175BC7)
        case .sunnyFamily: Color(hex: 0xF7B32B)
        case .royalBerry: Color(hex: 0xE04F8B)
        case .botanicalSage: Color(hex: 0xD9822B)
        }
    }

    var heroGradient: LinearGradient {
        LinearGradient(
            colors: [heroStart, heroEnd],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    var swatches: [Color] {
        [heroStart, heroEnd, positive, rewardGold]
    }

    func canvas(for scheme: ColorScheme) -> Color {
        switch (self, scheme) {
        case (.oceanMint, .light): Color(hex: 0xF2F8FA)
        case (.oceanMint, .dark): Color(hex: 0x0C141A)
        case (.sunnyFamily, .light): Color(hex: 0xFFF9F2)
        case (.sunnyFamily, .dark): Color(hex: 0x191310)
        case (.royalBerry, .light): Color(hex: 0xF6F5FF)
        case (.royalBerry, .dark): Color(hex: 0x12101F)
        case (.botanicalSage, .light): Color(hex: 0xF5F7F4)
        case (.botanicalSage, .dark): Color(hex: 0x0E1713)
        @unknown default: Color(uiColor: .systemGroupedBackground)
        }
    }
}

enum AppColorScheme: String, CaseIterable, Identifiable, Sendable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    var swiftUIScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

@MainActor
final class ThemeManager: ObservableObject {
    private static let themeKey = "ozochores.selectedTheme"
    private static let schemeKey = "ozochores.colorScheme"

    @Published var theme: AppTheme {
        didSet {
            UserDefaults.standard.set(theme.rawValue, forKey: Self.themeKey)
        }
    }

    @Published var colorSchemePreference: AppColorScheme {
        didSet {
            UserDefaults.standard.set(colorSchemePreference.rawValue, forKey: Self.schemeKey)
        }
    }

    init() {
        let savedTheme = UserDefaults.standard.string(forKey: Self.themeKey)
            .flatMap(AppTheme.init(rawValue:)) ?? .oceanMint
        let savedScheme = UserDefaults.standard.string(forKey: Self.schemeKey)
            .flatMap(AppColorScheme.init(rawValue:)) ?? .system
        self.theme = savedTheme
        self.colorSchemePreference = savedScheme
    }

    func applyMatchingAppIcon() {
        guard UIApplication.shared.supportsAlternateIcons else { return }
        let target = theme.alternateIconName
        guard UIApplication.shared.alternateIconName != target else { return }
        UIApplication.shared.setAlternateIconName(target) { _ in }
    }
}

extension Color {
    init(hex: UInt32, alpha: Double = 1.0) {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: alpha)
    }
}

private struct InsideMainTabBarKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var insideMainTabBar: Bool {
        get { self[InsideMainTabBarKey.self] }
        set { self[InsideMainTabBarKey.self] = newValue }
    }
}

private struct ThemedListBackgroundModifier: ViewModifier {
    let theme: AppTheme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.insideMainTabBar) private var insideMainTabBar

    func body(content: Content) -> some View {
        let surface = theme.canvas(for: colorScheme)
        content
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .background(surface.ignoresSafeArea())
            .toolbarBackground(surface, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .contentMargins(.bottom, insideMainTabBar ? 20 : 16, for: .scrollContent)
            .overlay(alignment: .bottom) {
                if insideMainTabBar {
                    // Sits strictly between tab content and iOS's floating Liquid Glass tab bar so scrolled rows never bleed behind the pill.
                    GeometryReader { proxy in
                        VStack(spacing: 0) {
                            Spacer(minLength: 0)
                            if proxy.safeAreaInsets.bottom > 0 {
                                Divider()
                                surface
                                    .frame(height: proxy.safeAreaInsets.bottom)
                            }
                        }
                        .ignoresSafeArea(edges: .bottom)
                    }
                    .allowsHitTesting(false)
                }
            }
    }
}

private struct KeyboardDoneToolbarModifier: ViewModifier {
    func body(content: Content) -> some View {
        content.toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") {
                    UIApplication.shared.sendAction(
                        #selector(UIResponder.resignFirstResponder),
                        to: nil,
                        from: nil,
                        for: nil
                    )
                }
                .fontWeight(.semibold)
            }
        }
    }
}

/// Wraps chips onto subsequent lines instead of clipping mid-word at the trailing edge.
/// Constrained width measurement ensures oversized chips at Accessibility text sizes wrap cleanly within the container width.
struct WrappingChipLayout: Layout {
    var horizontalSpacing: CGFloat = 8
    var verticalSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let childProposal = ProposedViewSize(width: maxWidth.isFinite ? maxWidth : nil, height: nil)
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var usedWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(childProposal)
            let clampedWidth = min(size.width, maxWidth)
            if x > 0 && x + clampedWidth > maxWidth {
                x = 0
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            usedWidth = max(usedWidth, x + clampedWidth)
            rowHeight = max(rowHeight, size.height)
            x += clampedWidth + horizontalSpacing
        }
        return CGSize(width: proposal.width ?? usedWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let childProposal = ProposedViewSize(width: bounds.width, height: nil)
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(childProposal)
            let clampedWidth = min(size.width, bounds.width)
            if x > bounds.minX && x + clampedWidth > bounds.maxX {
                x = bounds.minX
                y += rowHeight + verticalSpacing
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: x, y: y),
                proposal: ProposedViewSize(width: clampedWidth, height: size.height)
            )
            rowHeight = max(rowHeight, size.height)
            x += clampedWidth + horizontalSpacing
        }
    }
}

extension View {
    /// Applies the themed background, opaque navigation bar chrome, interactive keyboard dismissal,
    /// and automatic shared bottom scroll clearance when inside the main TabView.
    func themedListBackground(_ theme: AppTheme) -> some View {
        modifier(ThemedListBackgroundModifier(theme: theme))
    }

    func keyboardDoneToolbar() -> some View {
        modifier(KeyboardDoneToolbarModifier())
    }
}

struct RewardHeroCard: View {
    let theme: AppTheme
    var memberName: String? = nil
    let weekLabel: String
    let earnedText: String
    let pendingText: String
    var adHocText: String? = nil
    var deductedText: String? = nil
    var paidText: String? = nil
    var carriedText: String? = nil
    /// The member owes money, so `earnedText` is a negative balance.
    var owes = false
    let approvedCount: Int
    let pendingCount: Int

    var body: some View {
        let totalCount = approvedCount + pendingCount
        let progress = totalCount > 0 ? Double(approvedCount) / Double(totalCount) : 0
        let percent = Int((progress * 100).rounded())
        let headerTitle = memberName.map { "\($0) · \(weekLabel)" } ?? "This week · \(weekLabel)"
        let subtitle: String = {
            var parts = [owes ? (memberName == nil ? "You owe this" : "Owes this")
                : deductedText != nil || adHocText != nil || carriedText != nil ? "Net earned" : "Earned"]
            parts.append("Pending \(pendingText)")
            if let adHocText { parts.append("Bonuses \(adHocText)") }
            if let deductedText { parts.append("Deductions -\(deductedText)") }
            if let carriedText { parts.append("Earlier weeks \(carriedText)") }
            return parts.joined(separator: " · ")
        }()

        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 14) {
                ZStack {
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [Color(hex: 0xFFE066), theme.rewardGold],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 52, height: 52)
                        .shadow(color: .black.opacity(0.18), radius: 6, y: 3)
                    Image(systemName: "star.fill")
                        .font(.title3.bold())
                        .foregroundStyle(.white)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(headerTitle)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.88))
                    Text(earnedText)
                        .font(.system(.title, design: .rounded, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Text(subtitle)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(0.9))
                        .lineLimit(3)
                    if let paidText {
                        Text("Already paid \(paidText)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                    }
                }
                Spacer(minLength: 0)
            }

            if totalCount > 0 {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("\(approvedCount) of \(totalCount) chore\(totalCount == 1 ? "" : "s") approved")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.92))
                        Spacer()
                        Text("\(percent)%")
                            .font(.caption.bold())
                            .monospacedDigit()
                            .foregroundStyle(.white)
                    }
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(.white.opacity(0.25))
                            Capsule()
                                .fill(
                                    LinearGradient(
                                        colors: [Color(hex: 0x7CF5B5), .white],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                )
                                .frame(width: max(8, geo.size.width * progress))
                        }
                    }
                    .frame(height: 8)
                }
            } else {
                Text("No chores submitted yet this week.")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.85))
            }
        }
        .padding(18)
        .background(theme.heroGradient, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .shadow(color: theme.heroStart.opacity(0.24), radius: 12, y: 6)
    }
}

struct ThemePickerView: View {
    @EnvironmentObject private var themeManager: ThemeManager
    let household: Household

    private let columns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                RewardHeroCard(
                    theme: themeManager.theme,
                    weekLabel: household.weekRangeLabel(for: household.week(containing: Date())),
                    earnedText: household.money(250 * Int(NSDecimalNumber(decimal: household.scale).intValue)),
                    pendingText: household.money(50 * Int(NSDecimalNumber(decimal: household.scale).intValue)),
                    approvedCount: 3,
                    pendingCount: 1
                )

                VStack(alignment: .leading, spacing: 10) {
                    Text("Color Theme")
                        .font(.headline)
                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(AppTheme.allCases) { option in
                            themeCard(option)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("Appearance")
                        .font(.headline)
                    Picker("Appearance", selection: $themeManager.colorSchemePreference) {
                        ForEach(AppColorScheme.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Text("Your theme is saved on this iPhone only, so each family member can pick their own favorite color.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)

                if UIApplication.shared.supportsAlternateIcons,
                   UIApplication.shared.alternateIconName != themeManager.theme.alternateIconName {
                    Button {
                        themeManager.applyMatchingAppIcon()
                    } label: {
                        Label("Match Home Screen icon to \(themeManager.theme.name)", systemImage: "app.badge")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(16)
        }
        .themedListBackground(themeManager.theme)
        .navigationTitle("Appearance & Theme")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func themeCard(_ option: AppTheme) -> some View {
        let selected = themeManager.theme == option
        return Button {
            withAnimation(.easeInOut(duration: 0.2)) {
                themeManager.theme = option
            }
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                ZStack(alignment: .topTrailing) {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(option.heroGradient)
                        .frame(height: 64)
                        .overlay(alignment: .bottomLeading) {
                            HStack(spacing: 5) {
                                ForEach(Array(option.swatches.enumerated()), id: \.offset) { _, color in
                                    Circle()
                                        .fill(color)
                                        .frame(width: 14, height: 14)
                                        .overlay(Circle().stroke(.white.opacity(0.9), lineWidth: 1.5))
                                }
                            }
                            .padding(8)
                        }
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.body)
                            .foregroundStyle(.white)
                            .shadow(radius: 2)
                            .padding(8)
                    }
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(option.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(option.tagline)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(10)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(selected ? option.accent : Color.clear, lineWidth: 2)
            )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}
