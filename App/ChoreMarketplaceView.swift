import SwiftUI

enum ChoreCategory: String, CaseIterable, Identifiable, Sendable {
    case kitchen = "Kitchen"
    case living = "Living & Salon"
    case bedroom = "Bedrooms"
    case bathrooms = "Bathrooms"
    case home = "Entry & Home"
    case laundry = "Laundry"
    case petsAndYard = "Pets & Yard"
    case study = "Study & Habits"

    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .kitchen: "fork.knife"
        case .living: "sofa.fill"
        case .bedroom: "bed.double.fill"
        case .bathrooms: "drop.fill"
        case .home: "door.left.hand.open"
        case .laundry: "washer.fill"
        case .petsAndYard: "pawprint.fill"
        case .study: "book.fill"
        }
    }

    var tint: Color {
        switch self {
        case .kitchen: .orange
        case .living: .blue
        case .bedroom: .indigo
        case .bathrooms: .mint
        case .home: .teal
        case .laundry: .cyan
        case .petsAndYard: .green
        case .study: .purple
        }
    }
}

struct ChoreTemplate: Identifiable, Equatable, Sendable {
    enum EffortTier: Int, Sendable {
        case small = 1
        case medium = 2
        case large = 3
    }

    let id: String
    let title: String
    let category: ChoreCategory
    let instructions: String
    let effort: EffortTier
    let dailyLimit: Int?
    let dailyLimitScope: DailyLimitScope

    init(
        id: String,
        title: String,
        category: ChoreCategory,
        instructions: String,
        effort: EffortTier,
        dailyLimit: Int?,
        dailyLimitScope: DailyLimitScope = .household
    ) {
        self.id = id
        self.title = title
        self.category = category
        self.instructions = instructions
        self.effort = effort
        self.dailyLimit = dailyLimit
        self.dailyLimitScope = dailyLimitScope
    }

    /// Computes a sensible suggested reward in minor units adapted to the household's currency.
    func suggestedMinor(for household: Household) -> Int {
        let baseMajor: Int
        switch household.currency.uppercased() {
        case "EGP", "INR", "TRY", "MXN", "ZAR", "PHP", "THB":
            baseMajor = switch effort {
            case .small: 20
            case .medium: 50
            case .large: 100
            }
        case "JPY", "KRW":
            baseMajor = switch effort {
            case .small: 200
            case .medium: 500
            case .large: 1000
            }
        case "SAR", "AED", "QAR":
            baseMajor = switch effort {
            case .small: 5
            case .medium: 15
            case .large: 25
            }
        default:
            baseMajor = switch effort {
            case .small: 2
            case .medium: 5
            case .large: 10
            }
        }
        let multiplier = (0..<household.digits).reduce(1) { acc, _ in acc * 10 }
        return min(baseMajor * multiplier, DomainValidation.maxChoreMinor)
    }
}

enum ChoreMarketplaceCatalog {
    static let all: [ChoreTemplate] = [
        // Kitchen
        ChoreTemplate(
            id: "kitchen-dinner-cleanup",
            title: "Kitchen Dinner Cleanup",
            category: .kitchen,
            instructions: "Clear the table, rinse dishes, load the dishwasher, and wipe down counters.",
            effort: .medium,
            dailyLimit: 1
        ),
        ChoreTemplate(
            id: "kitchen-load-dishwasher",
            title: "Load Dishwasher",
            category: .kitchen,
            instructions: "Rinse all plates, cups, and utensils in the sink and load them neatly.",
            effort: .small,
            dailyLimit: 2
        ),
        ChoreTemplate(
            id: "kitchen-unload-dishwasher",
            title: "Unload Dishwasher",
            category: .kitchen,
            instructions: "Put away all clean dishes, glasses, and cutlery in their proper cabinets.",
            effort: .small,
            dailyLimit: 2
        ),
        ChoreTemplate(
            id: "kitchen-take-out-trash",
            title: "Take Out Trash & Recycling",
            category: .kitchen,
            instructions: "Tie up full bags, take them to the outdoor bins, and put in a fresh liner.",
            effort: .small,
            dailyLimit: 1
        ),
        ChoreTemplate(
            id: "kitchen-sweep-mop",
            title: "Sweep & Mop Kitchen Floor",
            category: .kitchen,
            instructions: "Sweep under the table and cabinets, then mop until the floor is clean.",
            effort: .large,
            dailyLimit: 1
        ),
        ChoreTemplate(
            id: "kitchen-wipe-table",
            title: "Set & Wipe Family Dining Table",
            category: .kitchen,
            instructions: "Clear plates and crumbs from the kitchen dining table, wipe it spotless, and push all chairs in neatly.",
            effort: .small,
            dailyLimit: 3
        ),
        ChoreTemplate(
            id: "kitchen-counters-stove",
            title: "Wipe Kitchen Counters & Stovetop",
            category: .kitchen,
            instructions: "Clear clutter off the counters, wipe down the stovetop and backsplash, and rinse the sink clean.",
            effort: .medium,
            dailyLimit: 1
        ),
        ChoreTemplate(
            id: "kitchen-organize-pantry",
            title: "Organize Pantry & Snack Shelf",
            category: .kitchen,
            instructions: "Line up snacks, jars, and boxes neatly, toss empty packaging, and wipe down the shelves.",
            effort: .medium,
            dailyLimit: 1
        ),
        ChoreTemplate(
            id: "kitchen-clean-microwave",
            title: "Clean Microwave & Small Appliances",
            category: .kitchen,
            instructions: "Wipe inside the microwave and turntable, plus wipe down the toaster and coffee station.",
            effort: .small,
            dailyLimit: 1
        ),
        ChoreTemplate(
            id: "kitchen-tidy-fridge",
            title: "Tidy & Wipe Fridge Shelves",
            category: .kitchen,
            instructions: "Discard expired items, wipe sticky shelves and door bins, and line up bottles and containers neatly.",
            effort: .large,
            dailyLimit: 1
        ),
        // Living & Salon
        ChoreTemplate(
            id: "living-u-sofa-tidy",
            title: "Tidy U-Shaped Sofa & Cushions",
            category: .living,
            instructions: "Straighten all U-shaped sofa cushions, fold throw blankets, and clear toys, cups, and wrappers.",
            effort: .small,
            dailyLimit: 2
        ),
        ChoreTemplate(
            id: "living-breakfast-coffee-table",
            title: "Clear & Wipe Breakfast Coffee Table",
            category: .living,
            instructions: "Return mugs and plates to the kitchen, wipe down the coffee table, and align remotes and coasters neatly.",
            effort: .small,
            dailyLimit: 2
        ),
        ChoreTemplate(
            id: "home-vacuum-living",
            title: "Vacuum Main Living Room & Rug",
            category: .living,
            instructions: "Straighten cushions, move light items, and vacuum around the U-shaped sofa, rug, and coffee table.",
            effort: .medium,
            dailyLimit: 1
        ),
        ChoreTemplate(
            id: "home-dust-surfaces",
            title: "Dust Living Room TV & Surfaces",
            category: .living,
            instructions: "Dust shelves, TV console, side tables, and windowsills with a microfiber cloth.",
            effort: .medium,
            dailyLimit: 1
        ),
        ChoreTemplate(
            id: "living-upstairs-tidy",
            title: "Tidy Upstairs Living Area",
            category: .living,
            instructions: "Put away games, books, and cups, straighten sofa cushions, and tidy the upstairs family area.",
            effort: .medium,
            dailyLimit: 1
        ),
        ChoreTemplate(
            id: "living-upstairs-vacuum",
            title: "Vacuum Upstairs Living Area",
            category: .living,
            instructions: "Clear items off the floor and vacuum rugs, corners, and seating area upstairs.",
            effort: .medium,
            dailyLimit: 1
        ),
        ChoreTemplate(
            id: "living-salon-1-tidy",
            title: "Dust & Tidy Formal Salon 1",
            category: .living,
            instructions: "Fluff formal cushions, dust coffee and side tables, and leave Formal Salon 1 guest-ready.",
            effort: .medium,
            dailyLimit: 1
        ),
        ChoreTemplate(
            id: "living-salon-2-tidy",
            title: "Dust & Tidy Formal Salon 2",
            category: .living,
            instructions: "Straighten cushions, wipe tables and decor, and keep Formal Salon 2 spotless for guests.",
            effort: .medium,
            dailyLimit: 1
        ),
        ChoreTemplate(
            id: "living-salons-vacuum",
            title: "Vacuum Both Formal Salons",
            category: .living,
            instructions: "Vacuum carpets, rugs, and floor edges across both formal living areas thoroughly.",
            effort: .large,
            dailyLimit: 1
        ),
        ChoreTemplate(
            id: "living-formal-dining",
            title: "Dust & Polish Formal Dining Table",
            category: .living,
            instructions: "Dust the formal dining table, sideboard, and chair backs, and align every chair evenly.",
            effort: .medium,
            dailyLimit: 1
        ),
        // Bedrooms
        ChoreTemplate(
            id: "bedroom-make-bed",
            title: "Make Your Bed",
            category: .bedroom,
            instructions: "Straighten sheets and duvet, fluff pillows, and clear clutter off the bed.",
            effort: .small,
            dailyLimit: 1,
            dailyLimitScope: .perMember
        ),
        ChoreTemplate(
            id: "bedroom-tidy-room",
            title: "Tidy Your Bedroom",
            category: .bedroom,
            instructions: "Pick up clothes and toys off the floor, organize desk, and put items away.",
            effort: .medium,
            dailyLimit: 1,
            dailyLimitScope: .perMember
        ),
        ChoreTemplate(
            id: "bedroom-vacuum",
            title: "Vacuum Your Bedroom",
            category: .bedroom,
            instructions: "Clear the floor first and vacuum your entire bedroom including corners and under the bed.",
            effort: .medium,
            dailyLimit: 1,
            dailyLimitScope: .perMember
        ),
        ChoreTemplate(
            id: "bedroom-change-sheets",
            title: "Change Bed Sheets",
            category: .bedroom,
            instructions: "Strip old pillowcases and sheets, put them in the hamper, and put on fresh sheets.",
            effort: .large,
            dailyLimit: 1,
            dailyLimitScope: .perMember
        ),
        ChoreTemplate(
            id: "bedroom-organize-desk",
            title: "Organize Study Desk",
            category: .bedroom,
            instructions: "Stack books neatly, return pens to holders, throw away scrap paper, and wipe surface.",
            effort: .small,
            dailyLimit: 1,
            dailyLimitScope: .perMember
        ),
        ChoreTemplate(
            id: "bedroom-organize-closet",
            title: "Organize Your Closet & Drawers",
            category: .bedroom,
            instructions: "Fold clothes neatly in drawers, hang up shirts and jackets, and clear the closet floor.",
            effort: .medium,
            dailyLimit: 1,
            dailyLimitScope: .perMember
        ),
        ChoreTemplate(
            id: "bedroom-dust-furniture",
            title: "Dust Bedroom Furniture & Nightstands",
            category: .bedroom,
            instructions: "Clear dresser tops and nightstands, dust surfaces and lamps, and arrange items neatly.",
            effort: .small,
            dailyLimit: 1,
            dailyLimitScope: .perMember
        ),
        ChoreTemplate(
            id: "bedroom-guest-refresh",
            title: "Tidy & Dust Guest Bedroom",
            category: .bedroom,
            instructions: "Dust nightstands and headboard, smooth the guest bedspread, and keep the room fresh for visitors.",
            effort: .medium,
            dailyLimit: 1
        ),
        ChoreTemplate(
            id: "bedroom-master-help",
            title: "Tidy Master Bedroom Surfaces",
            category: .bedroom,
            instructions: "Straighten the master bed pillows and throw, clear cups, and dust nightstands.",
            effort: .small,
            dailyLimit: 1
        ),
        // Bathrooms
        ChoreTemplate(
            id: "bathroom-tidy-counter",
            title: "Tidy Your Bathroom Counter & Towels",
            category: .bathrooms,
            instructions: "Put away toiletries, wipe the sink counter dry, and hang bath and hand towels neatly.",
            effort: .small,
            dailyLimit: 1,
            dailyLimitScope: .perMember
        ),
        ChoreTemplate(
            id: "home-clean-bathroom-sink",
            title: "Clean Your Bathroom Sink & Mirror",
            category: .bathrooms,
            instructions: "Wipe the mirror streak-free, scrub the sink and faucet, and fold hand towels.",
            effort: .medium,
            dailyLimit: 1,
            dailyLimitScope: .perMember
        ),
        ChoreTemplate(
            id: "bathroom-clean-toilet",
            title: "Clean Your Bathroom Toilet",
            category: .bathrooms,
            instructions: "Scrub inside the bowl with cleaner, wipe the seat and exterior, and restock toilet paper if low.",
            effort: .medium,
            dailyLimit: 1,
            dailyLimitScope: .perMember
        ),
        ChoreTemplate(
            id: "bathroom-floor-trash",
            title: "Sweep, Mop & Empty Your Bathroom",
            category: .bathrooms,
            instructions: "Shake out bath mats, sweep and mop your bathroom floor, and empty the bathroom trash bin.",
            effort: .medium,
            dailyLimit: 1,
            dailyLimitScope: .perMember
        ),
        ChoreTemplate(
            id: "bathroom-guest-refresh",
            title: "Refresh Guest Bathroom",
            category: .bathrooms,
            instructions: "Wipe the sink and mirror, restock soap, tissues, and a clean hand towel, and empty the trash bin.",
            effort: .medium,
            dailyLimit: 1
        ),
        ChoreTemplate(
            id: "bathroom-master-counters",
            title: "Wipe & Tidy Master Bathroom",
            category: .bathrooms,
            instructions: "Wipe mirrors and sinks streak-free, straighten towels, and empty the bathroom trash bin.",
            effort: .medium,
            dailyLimit: 1
        ),
        // Entry & Home
        ChoreTemplate(
            id: "home-organize-entryway",
            title: "Organize Entry Hallway & Shoe Rack",
            category: .home,
            instructions: "Pair up every shoe neatly on the shoe rack, hang jackets and bags, and clear the hallway floor.",
            effort: .small,
            dailyLimit: 1
        ),
        ChoreTemplate(
            id: "home-sweep-entryway",
            title: "Sweep & Mop Entry Hallway",
            category: .home,
            instructions: "Move stray items aside, sweep and mop the entry hallway floor, and shake out the doormat.",
            effort: .medium,
            dailyLimit: 1
        ),
        ChoreTemplate(
            id: "home-clean-shoe-rack",
            title: "Wipe & Deep-Clean Shoe Rack",
            category: .home,
            instructions: "Remove shoes, wipe dust and dirt off every shoe rack shelf, and put all shoes back neatly paired.",
            effort: .medium,
            dailyLimit: 1
        ),
        ChoreTemplate(
            id: "home-stairs-sweep",
            title: "Sweep Stairs & Wipe Handrail",
            category: .home,
            instructions: "Clear items off the staircase, sweep every step from top to bottom, and wipe down the handrail.",
            effort: .medium,
            dailyLimit: 1
        ),
        ChoreTemplate(
            id: "home-glass-handles",
            title: "Wipe Glass Doors, Mirrors & Handles",
            category: .home,
            instructions: "Clean fingerprints off entry mirrors, glass doors, light switches, and frequently touched handles.",
            effort: .small,
            dailyLimit: 1
        ),
        ChoreTemplate(
            id: "home-empty-all-trash",
            title: "Empty All Bedroom & Bathroom Trash",
            category: .home,
            instructions: "Collect trash from every bedroom and bathroom bin, put in fresh liners, and take bags out.",
            effort: .medium,
            dailyLimit: 1
        ),
        ChoreTemplate(
            id: "home-water-plants",
            title: "Water Indoor Plants",
            category: .home,
            instructions: "Check soil moisture and water all indoor plants without overflowing saucers.",
            effort: .small,
            dailyLimit: 1
        ),
        ChoreTemplate(
            id: "home-wash-car",
            title: "Wash Family Car",
            category: .home,
            instructions: "Rinse exterior, wash with car soap and sponge, rinse clean, and dry with microfiber towel.",
            effort: .large,
            dailyLimit: 1
        ),
        // Laundry
        ChoreTemplate(
            id: "laundry-collect-hampers",
            title: "Collect Dirty Laundry From All Rooms",
            category: .laundry,
            instructions: "Gather dirty clothes and towels from bedroom hampers and bathrooms and bring them to laundry.",
            effort: .small,
            dailyLimit: 1
        ),
        ChoreTemplate(
            id: "laundry-fold-put-away",
            title: "Fold & Put Away Laundry",
            category: .laundry,
            instructions: "Fold clean clothes neatly and place them into the right drawers and closet.",
            effort: .medium,
            dailyLimit: nil
        ),
        ChoreTemplate(
            id: "laundry-deliver-rooms",
            title: "Deliver Clean Laundry to Bedrooms",
            category: .laundry,
            instructions: "Place each family member’s folded clothes and fresh bathroom towels neatly in their room.",
            effort: .small,
            dailyLimit: 1
        ),
        ChoreTemplate(
            id: "laundry-start-wash",
            title: "Sort & Start Laundry",
            category: .laundry,
            instructions: "Separate lights and darks, load the washer, add detergent, and start the cycle.",
            effort: .small,
            dailyLimit: 2
        ),
        ChoreTemplate(
            id: "laundry-match-socks",
            title: "Match Socks & Hang Shirts",
            category: .laundry,
            instructions: "Pair up all clean socks and hang shirts neatly on hangers.",
            effort: .small,
            dailyLimit: nil
        ),
        // Pets & Yard
        ChoreTemplate(
            id: "pets-feed-water",
            title: "Feed Pet & Refresh Water",
            category: .petsAndYard,
            instructions: "Rinse the water bowl, refill with fresh water, and serve the right food portion.",
            effort: .small,
            dailyLimit: 2
        ),
        ChoreTemplate(
            id: "pets-walk-dog",
            title: "Walk the Dog",
            category: .petsAndYard,
            instructions: "Take the dog for at least a 20-minute walk and clean up afterward.",
            effort: .medium,
            dailyLimit: 2
        ),
        ChoreTemplate(
            id: "pets-clean-area",
            title: "Clean Pet Area / Litter Box",
            category: .petsAndYard,
            instructions: "Scoop or clean the pet area, dispose of waste, and sweep around it.",
            effort: .medium,
            dailyLimit: 1
        ),
        ChoreTemplate(
            id: "yard-sweep-patio",
            title: "Sweep Balcony / Patio",
            category: .petsAndYard,
            instructions: "Sweep away leaves and dust and tidy outdoor chairs.",
            effort: .medium,
            dailyLimit: 1
        ),
        ChoreTemplate(
            id: "yard-water-garden",
            title: "Water Garden Plants",
            category: .petsAndYard,
            instructions: "Water outdoor beds and potted plants evenly in the morning or evening.",
            effort: .medium,
            dailyLimit: 1
        ),
        // Study & Habits
        ChoreTemplate(
            id: "study-homework",
            title: "Finish Homework Before Dinner",
            category: .study,
            instructions: "Complete all assigned homework neatly and pack finished notebooks in your bag.",
            effort: .medium,
            dailyLimit: 1,
            dailyLimitScope: .perMember
        ),
        ChoreTemplate(
            id: "study-reading",
            title: "20 Minutes of Reading",
            category: .study,
            instructions: "Read a book for 20 focused minutes without screens.",
            effort: .small,
            dailyLimit: 1,
            dailyLimitScope: .perMember
        ),
        ChoreTemplate(
            id: "study-practice-music",
            title: "Practice Music / Instrument",
            category: .study,
            instructions: "Complete a full 20-minute practice session of your assigned pieces.",
            effort: .medium,
            dailyLimit: 1,
            dailyLimitScope: .perMember
        ),
        ChoreTemplate(
            id: "study-pack-school-bag",
            title: "Pack School Bag & Uniform",
            category: .study,
            instructions: "Pack books, water bottle, and lay out tomorrow’s clothes before bedtime.",
            effort: .small,
            dailyLimit: 1,
            dailyLimitScope: .perMember
        ),
    ]
}

struct ChoreMarketplaceView: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    @Environment(\.dismiss) private var dismiss
    let household: Household
    var onViewAll: (() -> Void)? = nil

    @State private var selectedCategory: ChoreCategory? = nil
    @State private var searchText = ""
    @State private var customizingTemplate: ChoreTemplate?
    @State private var creatingCustom = false

    private var existingTitles: Set<String> {
        Set(store.chores.map { $0.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
    }

    private var filteredTemplates: [ChoreTemplate] {
        ChoreMarketplaceCatalog.all.filter { template in
            let matchesCategory = selectedCategory == nil || template.category == selectedCategory
            let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            let matchesSearch = query.isEmpty
                || template.title.localizedCaseInsensitiveContains(query)
                || template.instructions.localizedCaseInsensitiveContains(query)
                || template.category.rawValue.localizedCaseInsensitiveContains(query)
            return matchesCategory && matchesSearch
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            categoryChip(title: "All", symbol: "square.grid.2x2", selected: selectedCategory == nil, tint: .accentColor) {
                                selectedCategory = nil
                            }
                            ForEach(ChoreCategory.allCases) { category in
                                categoryChip(
                                    title: category.rawValue,
                                    symbol: category.symbol,
                                    selected: selectedCategory == category,
                                    tint: category.tint
                                ) {
                                    selectedCategory = category
                                }
                            }
                        }
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                    }
                    .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                    .listRowBackground(Color.clear)
                }

                if !store.chores.isEmpty {
                    Section {
                        HStack(spacing: 10) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                            Text("\(store.chores.count) chore\(store.chores.count == 1 ? "" : "s") in \(household.name)’s list")
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            Button("View all") {
                                dismiss()
                                onViewAll?()
                            }
                                .font(.subheadline.weight(.semibold))
                                .buttonStyle(.borderless)
                        }
                    }
                }

                if filteredTemplates.isEmpty {
                    Section {
                        ContentUnavailableView(
                            "No matching chores",
                            systemImage: "magnifyingglass",
                            description: Text("Try another search term or create a custom chore.")
                        )
                        .listRowBackground(Color.clear)
                    }
                } else {
                    let grouped = Dictionary(grouping: filteredTemplates, by: \.category)
                    let categories = ChoreCategory.allCases.filter { grouped[$0] != nil }
                    ForEach(categories) { category in
                        Section(category.rawValue) {
                            ForEach(grouped[category] ?? []) { template in
                                templateRow(template)
                            }
                        }
                    }
                }
            }
            .themedListBackground(themeManager.theme)
            .searchable(text: $searchText, prompt: "Search common chores")
            .navigationTitle("Chore Marketplace")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Custom", systemImage: "plus") {
                        creatingCustom = true
                    }
                }
            }
            .sheet(item: $customizingTemplate) { template in
                NavigationStack {
                    ChoreEditor(household: household, chore: nil, template: template)
                }
            }
            .sheet(isPresented: $creatingCustom) {
                NavigationStack {
                    ChoreEditor(household: household, chore: nil)
                }
            }
        }
    }

    private func categoryChip(
        title: String,
        symbol: String,
        selected: Bool,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.caption.weight(.semibold))
                Text(title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(selected ? tint : Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
            .foregroundStyle(selected ? .white : .primary)
        }
        .buttonStyle(.plain)
    }

    private func templateRow(_ template: ChoreTemplate) -> some View {
        let suggested = template.suggestedMinor(for: household)
        let alreadyAdded = existingTitles.contains(template.title.lowercased())

        return Button {
            customizingTemplate = template
        } label: {
            HStack(alignment: .top, spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(template.category.tint.opacity(0.14))
                        .frame(width: 36, height: 36)
                    Image(systemName: template.category.symbol)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(template.category.tint)
                }
                .padding(.top, 2)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(template.title)
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)
                        Spacer(minLength: 4)
                        Text(household.money(suggested))
                            .font(.subheadline.weight(.semibold))
                            .monospacedDigit()
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .foregroundStyle(.tint)
                    }
                    Text(template.instructions)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    HStack(spacing: 8) {
                        if let limit = template.dailyLimit {
                            HStack(spacing: 3) {
                                Image(systemName: "repeat")
                                Text("Max \(limit)/day · \(template.dailyLimitScope.shortLabel)").lineLimit(1)
                            }
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        }
                        if alreadyAdded {
                            Text("In your chores")
                                .font(.caption2.weight(.semibold))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.green.opacity(0.15), in: Capsule())
                                .foregroundStyle(.green)
                        } else {
                            Text("Tap to customize & add")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(.tint)
                        }
                    }
                }
            }
            .padding(.vertical, 2)
        }
        .buttonStyle(.plain)
    }
}
