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

    /// Links, prices and icons. Lighter in dark mode, so they stay readable on dark cards.
    var accent: Color {
        switch self {
        case .oceanMint: Color(light: 0x08758A, dark: 0x4CC9DE)
        case .sunnyFamily: Color(light: 0xB8400E, dark: 0xFF9A62)
        case .royalBerry: Color(light: 0x5B4FE8, dark: 0xA9A0FF)
        case .botanicalSage: Color(light: 0x1A7050, dark: 0x5CC79A)
        }
    }

    /// Filled buttons. The same in both modes, because their white text needs a dark color behind it.
    var fill: Color {
        switch self {
        case .oceanMint: Color(hex: 0x08758A)
        case .sunnyFamily: Color(hex: 0xB8400E)
        case .royalBerry: Color(hex: 0x5B4FE8)
        case .botanicalSage: Color(hex: 0x1A7050)
        }
    }

    var heroColors: [Color] {
        switch self {
        case .oceanMint: [Color(hex: 0x08758A), Color(hex: 0x175BC7)]
        case .sunnyFamily: [Color(hex: 0xF26430), Color(hex: 0xF79D2B)]
        case .royalBerry: [Color(hex: 0x5B4FE8), Color(hex: 0x8E44D6)]
        case .botanicalSage: [Color(hex: 0x1A7050), Color(hex: 0x257F5D)]
        }
    }

    var heroGradient: LinearGradient {
        LinearGradient(colors: heroColors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// Text on the gradient. White is too faint on orange.
    var onHero: Color { self == .sunnyFamily ? Color(hex: 0x3A1800) : .white }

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

    init(light: UInt32, dark: UInt32) {
        self.init(uiColor: UIColor { UIColor(Color(hex: $0.userInterfaceStyle == .dark ? dark : light)) })
    }
}

/// Badge and message colors. They're the same in every theme, so "Approved" never blends into a green one.
enum Tone {
    case waiting, good, bad, paid, neutral

    var color: Color {
        switch self {
        case .waiting: Color(light: 0x8A4B00, dark: 0xFFC27A)
        case .good: Color(light: 0x17663A, dark: 0x7FDDA5)
        case .bad: Color(light: 0xB3261E, dark: 0xFF9D94)
        case .paid: Color(light: 0x1D4E9E, dark: 0x9CC2FF)
        case .neutral: .secondary
        }
    }

    var background: Color {
        switch self {
        case .waiting: Color(light: 0xFFF0DB, dark: 0x3B2A14)
        case .good: Color(light: 0xE0F5E7, dark: 0x17331F)
        case .bad: Color(light: 0xFDE7E5, dark: 0x3F1D1B)
        case .paid: Color(light: 0xE3EDFC, dark: 0x1A2C49)
        case .neutral: .secondary.opacity(0.15)
        }
    }

    /// Color alone isn't enough to tell badges apart.
    var symbol: String? {
        switch self {
        case .waiting: "clock"
        case .good, .paid: "checkmark"
        case .bad: "arrow.uturn.backward"
        case .neutral: nil
        }
    }

    /// White text on it is readable, unlike on the system green.
    static let approveFill = Color(hex: 0x1B7F3B)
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
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.insideMainTabBar) private var insideMainTabBar
    @State private var width: CGFloat = 0

    /// iPad shows the tabs at the top of the screen since iPadOS 18.
    private var hasBottomTabBar: Bool {
        guard #available(iOS 18, *), UIDevice.current.userInterfaceIdiom == .pad else { return insideMainTabBar }
        return insideMainTabBar && sizeClass == .compact
    }

    func body(content: Content) -> some View {
        let surface = theme.canvas(for: colorScheme)
        // Keeps a price next to its chore on wide screens.
        let sideMargin = (width - 700) / 2
        content
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .background(surface.ignoresSafeArea())
            .toolbarBackground(surface, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .contentMargins(.bottom, hasBottomTabBar ? 20 : 16, for: .scrollContent)
            .contentMargins(.horizontal, sideMargin > 20 ? sideMargin : nil, for: .scrollContent)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .overlay(alignment: .bottom) {
                if hasBottomTabBar {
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

private struct HidesTabsModifier: ViewModifier {
    let hides: Bool
    @Environment(\.insideMainTabBar) private var insideMainTabBar

    func body(content: Content) -> some View {
        content
            .environment(\.insideMainTabBar, insideMainTabBar && !hides)
            // On iPad the tabs are at the top, out of the way.
            .toolbar(hides && UIDevice.current.userInterfaceIdiom == .phone ? .hidden : .automatic, for: .tabBar)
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

    /// For pages whose buttons at the bottom take the place of the tabs.
    func hidesTabs(_ hides: Bool) -> some View {
        modifier(HidesTabsModifier(hides: hides))
    }

    func keyboardDoneToolbar() -> some View {
        modifier(KeyboardDoneToolbarModifier())
    }
}

private struct FilledButtonModifier: ViewModifier {
    @EnvironmentObject private var themeManager: ThemeManager

    func body(content: Content) -> some View {
        content
            .buttonStyle(.borderedProminent)
            .tint(themeManager.theme.fill)
    }
}

extension View {
    /// The main button on a page.
    func filledButton() -> some View {
        modifier(FilledButtonModifier())
    }

    /// For cards that fill a whole list row, such as `HeroCard`.
    func bareListRow() -> some View {
        listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
    }

    /// A handful of chores doesn't need a search field above it.
    @ViewBuilder
    func choreSearch(_ text: Binding<String>, among count: Int) -> some View {
        if count > 8 || !text.wrappedValue.isEmpty {
            searchable(text: text, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Search chores")
        } else {
            self
        }
    }
}

/// The colored card at the top of a page: one amount, and a few short lines about it.
struct HeroCard: View {
    @EnvironmentObject private var themeManager: ThemeManager
    var title: String?
    let amount: String
    let details: [String]
    var showsStar = false

    var body: some View {
        HStack(spacing: 14) {
            if showsStar {
                Image(systemName: "star.fill")
                    .font(.title3)
                    .foregroundStyle(Color(hex: 0x7A4B00))
                    .frame(width: 48, height: 48)
                    .background(Color(hex: 0xFFD873), in: Circle())
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                if let title { Text(title).font(.subheadline.weight(.medium)) }
                Text(amount)
                    .font(.system(.title, design: .rounded, weight: .bold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                ForEach(details, id: \.self) { Text($0).font(.subheadline) }
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(themeManager.theme.onHero)
        .padding(18)
        .background(themeManager.theme.heroGradient, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

/// A row with an amount or a button on the right, or below when very large text needs the whole width.
struct SplitRow<Leading: View, Trailing: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ViewBuilder let leading: Leading
    @ViewBuilder let trailing: Trailing

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 8))
        layout {
            HStack(spacing: 12) { leading }
                .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .contentShape(Rectangle())
    }
}

struct StatusChip: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let title: String
    let tone: Tone
    var symbol: String?

    init(_ title: String, _ tone: Tone, symbol: String? = nil) {
        self.title = title
        self.tone = tone
        self.symbol = symbol ?? tone.symbol
    }

    var body: some View {
        HStack(spacing: 4) {
            if let symbol { Image(systemName: symbol).accessibilityHidden(true) }
            Text(title)
        }
        .font(.caption2.weight(.semibold))
        .fixedSize(horizontal: !dynamicTypeSize.isAccessibilitySize, vertical: true)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(tone.background, in: Capsule())
        .foregroundStyle(tone.color)
    }
}

/// What a chore pays, in gold so a child sees it first.
struct RewardPill: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.subheadline.weight(.bold))
            .monospacedDigit()
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color(hex: 0xFFD873), in: Capsule())
            .foregroundStyle(Color(hex: 0x4A2E00))
    }
}

struct IconTile: View {
    let symbol: String

    init(symbol: String) { self.symbol = symbol }

    init(chore: Chore) { self.init(choreID: chore.id, title: chore.title) }

    /// The icon of the chore's room. Chores people wrote themselves share one.
    init(choreID: String, title: String) {
        symbol = ChoreMarketplaceCatalog.category(id: choreID, title: title)?.symbol ?? "sparkles"
    }

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(.tint)
            .frame(width: 36, height: 36)
            .background(.tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// A person's initial on a color of their own, which is the same on everyone's phone.
struct Avatar: View {
    @EnvironmentObject private var store: ChoresStore
    let uid: String

    var body: some View {
        Text(store.name(for: uid).prefix(1).uppercased())
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 36, height: 36)
            .background(store.avatarColor(for: uid), in: Circle())
            .accessibilityHidden(true)
    }
}

struct ThemePickerView: View {
    @EnvironmentObject private var themeManager: ThemeManager
    let household: Household

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HeroCard(
                    amount: household.money(25 * NSDecimalNumber(decimal: household.scale).intValue),
                    details: ["earned this week"],
                    showsStar: true
                )

                VStack(alignment: .leading, spacing: 10) {
                    Text("Color")
                        .font(.headline)
                    ThemeGrid()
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

                Text("Your color is saved on this device only, so everyone in the family can pick their own.")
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
        .navigationTitle("Color")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct ThemeGrid: View {
    @EnvironmentObject private var themeManager: ThemeManager

    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
            ForEach(AppTheme.allCases) { option in
                themeCard(option)
            }
        }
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
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.body)
                            .foregroundStyle(option.onHero)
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
                    .strokeBorder(selected ? option.accent : Color.clear, lineWidth: 2)
            )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}
