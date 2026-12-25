import Foundation

/// The raw value is the youngest age in the group.
enum AgeGroup: Int, CaseIterable, Codable, Comparable, Identifiable, Sendable {
    case little = 4
    case young = 7
    case preteen = 10
    case teen = 13

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .little: "4 to 6"
        case .young: "7 to 9"
        case .preteen: "10 to 12"
        case .teen: "13 and over"
        }
    }

    static func < (lhs: AgeGroup, rhs: AgeGroup) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// Ordered by how much a family needs its chores done, which decides what gets picked first.
enum HomeFeature: String, CaseIterable, Codable, Identifiable, Sendable {
    case dog, cat, smallPet, chickens, fish, bird, otherPet, plants
    case dishwasher, washingMachine, dryer, compost, car
    case schoolWork, music, sportsGear, bikes, crafts, boardGames, trampoline
    case playroom, garden, balcony, stairs, diningRoom, familyRoom, garage, homeGym, guestBathroom, guestRoom, formalLiving

    enum Group: String, CaseIterable, Identifiable {
        case spaces = "Spaces"
        case equipment = "Equipment"
        case livingThings = "Pets & plants"
        case activities = "Kids’ activities"

        var id: String { rawValue }
        var features: [HomeFeature] { HomeFeature.allCases.filter { $0.group == self } }
    }

    var id: String { rawValue }

    var group: Group {
        switch self {
        case .playroom, .garden, .balcony, .stairs, .diningRoom, .familyRoom, .garage, .homeGym,
             .guestBathroom, .guestRoom, .formalLiving: .spaces
        case .dishwasher, .washingMachine, .dryer, .compost, .car: .equipment
        case .dog, .cat, .smallPet, .chickens, .fish, .bird, .otherPet, .plants: .livingThings
        case .schoolWork, .music, .sportsGear, .bikes, .crafts, .boardGames, .trampoline: .activities
        }
    }

    var title: String {
        switch self {
        case .diningRoom: "Dining room"
        case .familyRoom: "Family room"
        case .formalLiving: "Formal living room"
        case .guestRoom: "Guest room"
        case .guestBathroom: "Guest bathroom"
        case .stairs: "Stairs"
        case .balcony: "Balcony or patio"
        case .garden: "Garden"
        case .dishwasher: "Dishwasher"
        case .washingMachine: "Washing machine"
        case .dryer: "Dryer"
        case .car: "Car"
        case .dog: "Dog"
        case .cat: "Cat"
        case .fish: "Fish"
        case .bird: "Bird"
        case .otherPet: "Other pet"
        case .plants: "Indoor plants"
        case .schoolWork: "School work"
        case .music: "Music practice"
        case .smallPet: "Rabbit or hamster"
        case .chickens: "Chickens"
        case .compost: "Compost bin"
        case .sportsGear: "Sports gear"
        case .bikes: "Bikes or scooters"
        case .crafts: "Arts & crafts"
        case .boardGames: "Board games or puzzles"
        case .trampoline: "Trampoline"
        case .playroom: "Playroom"
        case .garage: "Garage"
        case .homeGym: "Home gym"
        }
    }

    var symbol: String {
        switch self {
        case .diningRoom: "fork.knife"
        case .familyRoom: "sofa.fill"
        case .formalLiving: "chair.lounge.fill"
        case .guestRoom: "bed.double.fill"
        case .guestBathroom: "sink.fill"
        case .stairs: "stairs"
        case .balcony: "sun.max.fill"
        case .garden: "tree.fill"
        case .dishwasher: "dishwasher.fill"
        case .washingMachine: "washer.fill"
        case .dryer: "dryer.fill"
        case .car: "car.fill"
        case .dog: "dog.fill"
        case .cat: "cat.fill"
        case .fish: "fish.fill"
        case .bird: "bird.fill"
        case .otherPet: "pawprint.fill"
        case .plants: "leaf.fill"
        case .schoolWork: "book.fill"
        case .music: "music.note"
        case .smallPet: "hare.fill"
        case .chickens: "oval.portrait.fill"
        case .compost: "arrow.3.trianglepath"
        case .sportsGear: "soccerball"
        case .bikes: "bicycle"
        case .crafts: "paintpalette.fill"
        case .boardGames: "puzzlepiece.fill"
        case .trampoline: "figure.jumprope"
        case .playroom: "teddybear.fill"
        case .garage: "door.garage.closed"
        case .homeGym: "dumbbell.fill"
        }
    }

    /// Why a chore that needs this was suggested.
    var reason: String {
        switch self {
        case .plants, .fish, .stairs, .chickens, .sportsGear, .bikes, .boardGames: "You have \(title.lowercased())"
        case .otherPet: "You have a pet"
        case .schoolWork, .music, .crafts: "You picked \(title.lowercased())"
        default: "You have a \(title.lowercased())"
        }
    }
}

/// What an admin told the chore setup. Kept only on their device, because it includes children's ages.
struct ChoreSetupAnswers: Codable, Equatable, Sendable {
    var ages: Set<AgeGroup> = []
    var home: Set<HomeFeature> = []
    var weeklyBudgetMinor: Int?
    /// Asked instead of a budget for currencies the app has no standard rates for.
    var smallChoreMinor: Int?
}

/// What small, medium, and large chores pay, in minor units.
struct ChoreRates: Equatable, Sendable {
    let small: Int
    let medium: Int
    let large: Int

    subscript(effort: ChoreTemplate.EffortTier) -> Int {
        switch effort {
        case .small: small
        case .medium: medium
        case .large: large
        }
    }

    /// Currencies where the fallback of 2, 5, and 10 is a sensible reward.
    private static let fallbackSuits: Set<String> = ["USD", "EUR", "GBP", "CAD", "AUD", "NZD", "CHF", "SGD"]

    private static func listed(_ currency: String) -> (Int, Int, Int)? {
        switch currency.uppercased() {
        case "EGP", "INR", "TRY", "MXN", "ZAR", "PHP", "THB": (20, 50, 100)
        case "JPY", "KRW": (200, 500, 1000)
        case "SAR", "AED", "QAR": (5, 15, 25)
        default: nil
        }
    }

    static func hasStandardRates(for currency: String) -> Bool {
        listed(currency) != nil || fallbackSuits.contains(currency.uppercased())
    }

    init(small: Int, medium: Int, large: Int) {
        self.small = small
        self.medium = medium
        self.large = large
    }

    /// Rates from the setup answers, or the standard ones for the household's currency.
    init(household: Household, answers: ChoreSetupAnswers? = nil) {
        if let budget = answers?.weeklyBudgetMinor {
            // A week's budget covers about ten small chores' worth of work, such as five small and two medium.
            self.init(smallMinor: Double(budget) / 10)
        } else if let small = answers?.smallChoreMinor {
            let derived = ChoreRates(smallMinor: Double(small))
            self.init(small: small, medium: derived.medium, large: derived.large)
        } else {
            let unit = (0..<household.digits).reduce(1) { result, _ in result * 10 }
            let (small, medium, large) = Self.listed(household.currency) ?? (2, 5, 10)
            self.init(small: small * unit, medium: medium * unit, large: large * unit)
        }
    }

    private init(smallMinor: Double) {
        self.init(small: Self.tidy(smallMinor), medium: Self.tidy(smallMinor * 2.5), large: Self.tidy(smallMinor * 5))
    }

    /// Rounds to an amount people would pick themselves, such as 1.50 rather than 1.25.
    private static func tidy(_ minor: Double) -> Int {
        guard minor > 1 else { return 1 }
        let step = max(5 * pow(10, floor(log10(minor)) - 1), 1)
        return min(Int((minor / step).rounded() * step), DomainValidation.maxChoreMinor)
    }
}

extension ChoreTemplate {
    /// The ID the setup saves this chore with. Every admin of a household gets the same one, so none is added twice, but
    /// other households get another, because unsent photos are kept on the device by chore ID.
    func choreID(in household: Household) -> String {
        let key = "\(household.adminUid)|\(Int(household.createdAt.timeIntervalSince1970.rounded()))"
        return "\(id)-\(DomainValidation.sha256Hex(Data(key.utf8)).prefix(12))"
    }

    func chore(in household: Household, paying minor: Int) -> Chore {
        Chore(
            id: choreID(in: household),
            title: title,
            amountMinor: minor,
            active: true,
            details: instructions,
            dailyLimit: dailyLimit,
            dailyLimitScope: dailyLimitScope
        )
    }
}

struct ChoreSuggestion: Identifiable, Equatable {
    enum Status: Equatable {
        case new
        case added
        case archived(Chore)
    }

    let template: ChoreTemplate
    let reason: String
    let status: Status
    /// One of the short list worth starting with, rather than one of the extra ideas.
    let isPick: Bool

    var id: String { template.id }
}

enum ChoreSuggester {
    static let pickCount = 10
    private static let picksPerCategory = 3
    private static let picksPerFeature = 2
    private static let picksForYoungest = 2

    /// Chores that suit every home, best first. The rest follow in catalog order.
    private static let everyday = [
        "bedroom-make-bed", "kitchen-hand-wash-dishes", "kitchen-take-out-trash", "bedroom-tidy-room",
        "living-put-toys-away", "kitchen-dry-dishes", "laundry-fold-put-away", "living-sofa-tidy",
        "kitchen-wipe-table", "bathroom-tidy-counter", "home-vacuum-living", "home-organize-entryway",
        "laundry-hang-dry", "home-clean-bathroom-sink", "kitchen-sweep-mop",
    ]

    /// Chores that cover the same work, so only one of each group is picked.
    private static let overlaps: [Set<String>] = [
        ["kitchen-dinner-cleanup", "kitchen-load-dishwasher"],
        ["kitchen-dinner-cleanup", "kitchen-counters-stove"],
        ["kitchen-dinner-cleanup", "kitchen-wipe-table"],
        ["bedroom-tidy-room", "bedroom-organize-desk"],
        ["living-put-toys-away", "living-sofa-tidy"],
        ["living-put-toys-away", "living-tidy-playroom", "living-board-games"],
        ["living-sofa-tidy", "home-vacuum-living"],
        ["bathroom-tidy-counter", "home-clean-bathroom-sink"],
        ["home-organize-entryway", "home-clean-shoe-rack"],
        ["kitchen-take-out-trash", "home-empty-all-trash", "bathroom-floor-trash"],
        ["kitchen-take-out-trash", "home-sort-recycling"],
    ]

    /// Left for a parent to choose: a child could get hurt, music practice might not mean there's an instrument, and
    /// sorting games would keep out the bigger tidying chores that include it.
    private static let neverPicked: Set<String> = [
        "yard-mow-lawn", "home-tidy-garage", "home-wipe-gym", "living-dust-instruments", "living-board-games",
    ]

    /// Everything that suits the home: picks, then other ideas, then ideas a pick already covers. Picks don't depend on
    /// `existing`, so running the setup again with the same answers has nothing more to add.
    static func suggestions(for answers: ChoreSetupAnswers, in household: Household, existing: [Chore]) -> [ChoreSuggestion] {
        let suitable = ranked(for: answers)
        let picks = Set(picks(from: suitable, answers: answers).map(\.id))
        let ideas = suitable.filter { !picks.contains($0.id) }
        let ordered = suitable.filter { picks.contains($0.id) }
            + ideas.filter { !isCovered($0, by: picks) }
            + ideas.filter { isCovered($0, by: picks) }
        return ordered.map { template in
            ChoreSuggestion(
                template: template,
                reason: reason(for: template, home: answers.home),
                status: status(of: template, in: household, existing: existing),
                isPick: picks.contains(template.id)
            )
        }
    }

    /// Alternates chores for what this home has with everyday ones, so neither crowds out the other.
    private static func ranked(for answers: ChoreSetupAnswers) -> [ChoreTemplate] {
        let youngest = answers.ages.min() ?? .young
        let oldest = answers.ages.max() ?? .young
        let suitable = ChoreMarketplaceCatalog.all.filter { template in
            template.minimumAge <= oldest
                && template.maximumAge.map { youngest <= $0 } ?? true
                && (template.needs.isEmpty || !answers.home.isDisjoint(with: template.needs))
                && template.replacedBy.map { !answers.home.contains($0) } ?? true
        }

        let general = suitable.filter(\.needs.isEmpty)
        let everydayFirst = everyday.compactMap { id in general.first { $0.id == id } }
            + general.filter { !everyday.contains($0.id) }

        // One chore for each thing in the home before a second one for any of them.
        let byFeature = Dictionary(grouping: suitable.filter { !$0.needs.isEmpty }) { feature(for: $0, home: answers.home) }
        let perFeature = HomeFeature.allCases.compactMap { byFeature[$0] }
        let specific = (0..<(perFeature.map(\.count).max() ?? 0)).flatMap { round in
            perFeature.compactMap { round < $0.count ? $0[round] : nil }
        }

        return (0..<max(specific.count, everydayFirst.count)).flatMap { index in
            [specific, everydayFirst].compactMap { index < $0.count ? $0[index] : nil }
        }
    }

    private static func picks(from ranked: [ChoreTemplate], answers: ChoreSetupAnswers) -> [ChoreTemplate] {
        var picks: [ChoreTemplate] = []
        func consider(_ template: ChoreTemplate) {
            let feature = feature(for: template, home: answers.home)
            guard picks.count < pickCount,
                  !neverPicked.contains(template.id),
                  !picks.contains(where: { $0.id == template.id }),
                  picks.count(where: { $0.category == template.category }) < picksPerCategory,
                  feature == nil || picks.count(where: { self.feature(for: $0, home: answers.home) == feature }) < picksPerFeature,
                  !isCovered(template, by: Set(picks.map(\.id))) else { return }
            picks.append(template)
        }
        let youngest = answers.ages.min() ?? .young
        for template in ranked where template.minimumAge <= youngest && picks.count < picksForYoungest {
            consider(template)
        }
        ranked.forEach(consider)
        return picks
    }

    private static func isCovered(_ template: ChoreTemplate, by picks: Set<String>) -> Bool {
        overlaps.contains { $0.contains(template.id) && !$0.isDisjoint(with: picks) }
    }

    private static func feature(for template: ChoreTemplate, home: Set<HomeFeature>) -> HomeFeature? {
        template.needs.first(where: home.contains)
    }

    private static func reason(for template: ChoreTemplate, home: Set<HomeFeature>) -> String {
        if let feature = feature(for: template, home: home) { return feature.reason }
        if let replacedBy = template.replacedBy { return "No \(replacedBy.title.lowercased())" }
        return "Everyday chore"
    }

    /// Matches the ID the setup saves with first, so renamed chores are found, then the name for chores added by hand.
    private static func status(of template: ChoreTemplate, in household: Household, existing: [Chore]) -> ChoreSuggestion.Status {
        let id = template.choreID(in: household)
        let matches = existing.filter { $0.id == id || $0.title.isSameChoreName(as: template.title) }
        if matches.contains(where: \.active) { return .added }
        return matches.first.map { .archived($0) } ?? .new
    }
}

extension String {
    func isSameChoreName(as other: String) -> Bool {
        trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(other) == .orderedSame
    }
}
