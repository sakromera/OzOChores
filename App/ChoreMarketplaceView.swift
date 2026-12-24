import SwiftUI

enum ChoreCategory: String, CaseIterable, Identifiable, Sendable {
    case kitchen = "Kitchen"
    case living = "Living & Dining"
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
    let minimumAge: AgeGroup
    /// Only suggested when someone in the family is this young.
    let maximumAge: AgeGroup?
    /// Suggested when the home has any of these. Empty suits every home.
    let needs: [HomeFeature]
    /// Not suggested when the home has this, because it does the same job.
    let replacedBy: HomeFeature?

    init(
        id: String,
        title: String,
        category: ChoreCategory,
        instructions: String,
        effort: EffortTier,
        dailyLimit: Int?,
        dailyLimitScope: DailyLimitScope = .household,
        minimumAge: AgeGroup = .little,
        maximumAge: AgeGroup? = nil,
        needs: [HomeFeature] = [],
        replacedBy: HomeFeature? = nil
    ) {
        self.id = id
        self.title = title
        self.category = category
        self.instructions = instructions
        self.effort = effort
        self.dailyLimit = dailyLimit
        self.dailyLimitScope = dailyLimitScope
        self.minimumAge = minimumAge
        self.maximumAge = maximumAge
        self.needs = needs
        self.replacedBy = replacedBy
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
            dailyLimit: 1,
            minimumAge: .preteen,
            needs: [.dishwasher]
        ),
        ChoreTemplate(
            id: "kitchen-load-dishwasher",
            title: "Load Dishwasher",
            category: .kitchen,
            instructions: "Rinse all plates, cups, and utensils in the sink and load them neatly.",
            effort: .small,
            dailyLimit: 2,
            minimumAge: .young,
            needs: [.dishwasher]
        ),
        ChoreTemplate(
            id: "kitchen-unload-dishwasher",
            title: "Unload Dishwasher",
            category: .kitchen,
            instructions: "Put away all clean dishes, glasses, and cutlery in their proper cabinets.",
            effort: .small,
            dailyLimit: 2,
            minimumAge: .young,
            needs: [.dishwasher]
        ),
        ChoreTemplate(
            id: "kitchen-hand-wash-dishes",
            title: "Wash Dishes by Hand",
            category: .kitchen,
            instructions: "Wash, rinse, and rack all plates, cups, and pots, then wipe the sink clean.",
            effort: .medium,
            dailyLimit: 2,
            minimumAge: .preteen,
            replacedBy: .dishwasher
        ),
        ChoreTemplate(
            id: "kitchen-dry-dishes",
            title: "Dry & Put Away Dishes",
            category: .kitchen,
            instructions: "Dry clean dishes, glasses, and cutlery, and put them in their proper cabinets.",
            effort: .small,
            dailyLimit: 2,
            minimumAge: .young,
            replacedBy: .dishwasher
        ),
        ChoreTemplate(
            id: "kitchen-take-out-trash",
            title: "Take Out Trash & Recycling",
            category: .kitchen,
            instructions: "Tie up full bags, take them to the outdoor bins, and put in a fresh liner.",
            effort: .small,
            dailyLimit: 1,
            minimumAge: .young
        ),
        ChoreTemplate(
            id: "kitchen-sweep-mop",
            title: "Sweep & Mop Kitchen Floor",
            category: .kitchen,
            instructions: "Sweep under the table and cabinets, then mop until the floor is clean.",
            effort: .large,
            dailyLimit: 1,
            minimumAge: .preteen
        ),
        ChoreTemplate(
            id: "kitchen-wipe-table",
            title: "Set & Wipe Kitchen Table",
            category: .kitchen,
            instructions: "Clear plates and crumbs from the kitchen table, wipe it spotless, and push all chairs in neatly.",
            effort: .small,
            dailyLimit: 3
        ),
        ChoreTemplate(
            id: "kitchen-counters-stove",
            title: "Wipe Kitchen Counters & Stovetop",
            category: .kitchen,
            instructions: "Clear clutter off the counters, wipe down the stovetop and backsplash, and rinse the sink clean.",
            effort: .medium,
            dailyLimit: 1,
            minimumAge: .preteen
        ),
        ChoreTemplate(
            id: "kitchen-organize-pantry",
            title: "Organize Pantry & Snack Shelf",
            category: .kitchen,
            instructions: "Line up snacks, jars, and boxes neatly, toss empty packaging, and wipe down the shelves.",
            effort: .medium,
            dailyLimit: 1,
            minimumAge: .young
        ),
        ChoreTemplate(
            id: "kitchen-clean-microwave",
            title: "Clean Microwave & Small Appliances",
            category: .kitchen,
            instructions: "Wipe inside the microwave and turntable, plus wipe down the toaster and coffee station.",
            effort: .small,
            dailyLimit: 1,
            minimumAge: .preteen
        ),
        ChoreTemplate(
            id: "kitchen-tidy-fridge",
            title: "Tidy & Wipe Fridge Shelves",
            category: .kitchen,
            instructions: "Discard expired items, wipe sticky shelves and door bins, and line up bottles and containers neatly.",
            effort: .large,
            dailyLimit: 1,
            minimumAge: .preteen
        ),
        ChoreTemplate(
            id: "kitchen-compost-scraps",
            title: "Take Food Scraps to Compost",
            category: .kitchen,
            instructions: "Empty the kitchen scraps tub into the compost bin, close the lid, rinse the tub, and wash your hands.",
            effort: .small,
            dailyLimit: 1,
            minimumAge: .young,
            needs: [.compost]
        ),
        // Living & Dining
        ChoreTemplate(
            id: "living-sofa-tidy",
            title: "Tidy Living Room Sofa & Cushions",
            category: .living,
            instructions: "Straighten sofa cushions, fold throw blankets neatly, and clear away toys, cups, and wrappers.",
            effort: .small,
            dailyLimit: 2
        ),
        ChoreTemplate(
            id: "living-put-toys-away",
            title: "Put Toys Away",
            category: .living,
            instructions: "Put every toy, game, and puzzle back in its box or shelf so the floor is clear.",
            effort: .small,
            dailyLimit: 1,
            dailyLimitScope: .perMember,
            maximumAge: .young
        ),
        ChoreTemplate(
            id: "living-tidy-playroom",
            title: "Tidy Playroom",
            category: .living,
            instructions: "Sort toys into their boxes, put books and games on the shelves, and clear the floor.",
            effort: .medium,
            dailyLimit: 1,
            needs: [.playroom]
        ),
        ChoreTemplate(
            id: "living-board-games",
            title: "Sort Board Games & Puzzles",
            category: .living,
            instructions: "Check every box has its pieces, put the lids on, and stack the games neatly on the shelf.",
            effort: .small,
            dailyLimit: 1,
            minimumAge: .young,
            needs: [.boardGames]
        ),
        ChoreTemplate(
            id: "living-bookshelves",
            title: "Dust & Straighten Bookshelves",
            category: .living,
            instructions: "Dust the shelves you can reach from the floor and stand the books up in neat rows.",
            effort: .small,
            dailyLimit: 1,
            minimumAge: .young
        ),
        ChoreTemplate(
            id: "living-coffee-table",
            title: "Clear & Wipe Coffee Table",
            category: .living,
            instructions: "Return mugs and plates to the kitchen, wipe down the coffee table, and align remotes and coasters neatly.",
            effort: .small,
            dailyLimit: 2,
            minimumAge: .young
        ),
        ChoreTemplate(
            id: "home-vacuum-living",
            title: "Vacuum Living Room & Rug",
            category: .living,
            instructions: "Straighten cushions, move light items aside, and vacuum the living room floor and rug thoroughly.",
            effort: .medium,
            dailyLimit: 1,
            minimumAge: .preteen
        ),
        ChoreTemplate(
            id: "home-dust-surfaces",
            title: "Dust Living Room TV & Surfaces",
            category: .living,
            instructions: "Dust shelves, TV console, side tables, and windowsills with a microfiber cloth.",
            effort: .medium,
            dailyLimit: 1,
            minimumAge: .young
        ),
        ChoreTemplate(
            id: "living-family-room-tidy",
            title: "Tidy Family Room",
            category: .living,
            instructions: "Put away games, books, and cups, straighten seating and cushions, and tidy the family room.",
            effort: .medium,
            dailyLimit: 1,
            minimumAge: .young,
            needs: [.familyRoom]
        ),
        ChoreTemplate(
            id: "living-family-room-vacuum",
            title: "Vacuum Family Room",
            category: .living,
            instructions: "Clear items off the floor and vacuum carpets, rugs, and corners in the family room.",
            effort: .medium,
            dailyLimit: 1,
            minimumAge: .preteen,
            needs: [.familyRoom]
        ),
        ChoreTemplate(
            id: "living-formal-room-tidy",
            title: "Dust & Tidy Formal Living Room",
            category: .living,
            instructions: "Fluff cushions, dust coffee and side tables, and straighten decor so the room is guest-ready.",
            effort: .medium,
            dailyLimit: 1,
            minimumAge: .preteen,
            needs: [.formalLiving]
        ),
        ChoreTemplate(
            id: "living-formal-room-vacuum",
            title: "Vacuum Formal Living Room",
            category: .living,
            instructions: "Vacuum carpets, rugs, and floor edges in the formal living area thoroughly.",
            effort: .large,
            dailyLimit: 1,
            minimumAge: .preteen,
            needs: [.formalLiving]
        ),
        ChoreTemplate(
            id: "living-formal-dining",
            title: "Dust & Polish Dining Table",
            category: .living,
            instructions: "Dust the dining table, sideboard, and chair backs, and align every chair evenly.",
            effort: .medium,
            dailyLimit: 1,
            minimumAge: .young,
            needs: [.diningRoom]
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
            dailyLimitScope: .perMember,
            minimumAge: .young
        ),
        ChoreTemplate(
            id: "bedroom-vacuum",
            title: "Vacuum Your Bedroom",
            category: .bedroom,
            instructions: "Clear the floor first and vacuum your entire bedroom including corners and under the bed.",
            effort: .medium,
            dailyLimit: 1,
            dailyLimitScope: .perMember,
            minimumAge: .preteen
        ),
        ChoreTemplate(
            id: "bedroom-change-sheets",
            title: "Change Bed Sheets",
            category: .bedroom,
            instructions: "Strip old pillowcases and sheets, put them in the hamper, and put on fresh sheets.",
            effort: .large,
            dailyLimit: 1,
            dailyLimitScope: .perMember,
            minimumAge: .preteen
        ),
        ChoreTemplate(
            id: "bedroom-organize-desk",
            title: "Organize Study Desk",
            category: .bedroom,
            instructions: "Stack books neatly, return pens to holders, throw away scrap paper, and wipe surface.",
            effort: .small,
            dailyLimit: 1,
            dailyLimitScope: .perMember,
            minimumAge: .young
        ),
        ChoreTemplate(
            id: "bedroom-organize-closet",
            title: "Organize Your Closet & Drawers",
            category: .bedroom,
            instructions: "Fold clothes neatly in drawers, hang up shirts and jackets, and clear the closet floor.",
            effort: .medium,
            dailyLimit: 1,
            dailyLimitScope: .perMember,
            minimumAge: .young
        ),
        ChoreTemplate(
            id: "bedroom-dust-furniture",
            title: "Dust Bedroom Furniture & Nightstands",
            category: .bedroom,
            instructions: "Clear dresser tops and nightstands, dust surfaces and lamps, and arrange items neatly.",
            effort: .small,
            dailyLimit: 1,
            dailyLimitScope: .perMember,
            minimumAge: .young
        ),
        ChoreTemplate(
            id: "bedroom-guest-refresh",
            title: "Tidy & Dust Guest Bedroom",
            category: .bedroom,
            instructions: "Dust nightstands and headboard, smooth the bedspread, and keep the guest room fresh for visitors.",
            effort: .medium,
            dailyLimit: 1,
            minimumAge: .young,
            needs: [.guestRoom]
        ),
        ChoreTemplate(
            id: "bedroom-primary-tidy",
            title: "Tidy Primary Bedroom Surfaces",
            category: .bedroom,
            instructions: "Straighten pillows and throw blanket, clear cups, and dust nightstands.",
            effort: .small,
            dailyLimit: 1,
            minimumAge: .preteen
        ),
        // Bathrooms
        ChoreTemplate(
            id: "bathroom-tidy-counter",
            title: "Tidy Bathroom Counter & Towels",
            category: .bathrooms,
            instructions: "Put away toiletries, wipe the vanity counter dry, and hang bath and hand towels neatly.",
            effort: .small,
            dailyLimit: 1,
            dailyLimitScope: .perMember,
            minimumAge: .young
        ),
        ChoreTemplate(
            id: "home-clean-bathroom-sink",
            title: "Clean Bathroom Sink & Mirror",
            category: .bathrooms,
            instructions: "Wipe the mirror streak-free, scrub the sink and faucet, and fold hand towels.",
            effort: .medium,
            dailyLimit: 1,
            dailyLimitScope: .perMember,
            minimumAge: .preteen
        ),
        ChoreTemplate(
            id: "bathroom-clean-toilet",
            title: "Clean Bathroom Toilet",
            category: .bathrooms,
            instructions: "Scrub inside the bowl with cleaner, wipe the seat and exterior, and restock toilet paper if low.",
            effort: .medium,
            dailyLimit: 1,
            dailyLimitScope: .perMember,
            minimumAge: .teen
        ),
        ChoreTemplate(
            id: "bathroom-floor-trash",
            title: "Sweep, Mop & Empty Bathroom",
            category: .bathrooms,
            instructions: "Shake out bath mats, sweep and mop the bathroom floor, and empty the bathroom trash bin.",
            effort: .medium,
            dailyLimit: 1,
            dailyLimitScope: .perMember,
            minimumAge: .preteen
        ),
        ChoreTemplate(
            id: "bathroom-guest-refresh",
            title: "Refresh Guest Bathroom",
            category: .bathrooms,
            instructions: "Wipe the sink and mirror, restock soap, tissues, and a clean hand towel, and empty the trash bin.",
            effort: .medium,
            dailyLimit: 1,
            minimumAge: .preteen,
            needs: [.guestBathroom]
        ),
        ChoreTemplate(
            id: "bathroom-shower-tub",
            title: "Clean Shower or Bathtub",
            category: .bathrooms,
            instructions: "Rinse walls and tub, scrub soap residue off tiles and fixtures, and organize shampoo bottles neatly.",
            effort: .large,
            dailyLimit: 1,
            minimumAge: .teen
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
            dailyLimit: 1,
            minimumAge: .preteen
        ),
        ChoreTemplate(
            id: "home-clean-shoe-rack",
            title: "Wipe & Deep-Clean Shoe Rack",
            category: .home,
            instructions: "Remove shoes, wipe dust and dirt off every shoe rack shelf, and put all shoes back neatly paired.",
            effort: .medium,
            dailyLimit: 1,
            minimumAge: .young
        ),
        ChoreTemplate(
            id: "home-stairs-sweep",
            title: "Sweep Stairs & Wipe Handrail",
            category: .home,
            instructions: "Clear items off the staircase, sweep every step from top to bottom, and wipe down the handrail.",
            effort: .medium,
            dailyLimit: 1,
            minimumAge: .preteen,
            needs: [.stairs]
        ),
        ChoreTemplate(
            id: "home-glass-handles",
            title: "Wipe Glass Doors, Mirrors & Handles",
            category: .home,
            instructions: "Clean fingerprints off entry mirrors, glass doors, light switches, and frequently touched handles.",
            effort: .small,
            dailyLimit: 1,
            minimumAge: .young
        ),
        ChoreTemplate(
            id: "home-empty-all-trash",
            title: "Empty All Bedroom & Bathroom Trash",
            category: .home,
            instructions: "Collect trash from every bedroom and bathroom bin, put in fresh liners, and take bags out.",
            effort: .medium,
            dailyLimit: 1,
            minimumAge: .young
        ),
        ChoreTemplate(
            id: "home-water-plants",
            title: "Water Indoor Plants",
            category: .home,
            instructions: "Check soil moisture and water all indoor plants without overflowing saucers.",
            effort: .small,
            dailyLimit: 1,
            needs: [.plants]
        ),
        ChoreTemplate(
            id: "home-wash-car",
            title: "Wash Family Car",
            category: .home,
            instructions: "Rinse exterior, wash with car soap and sponge, rinse clean, and dry with microfiber towel.",
            effort: .large,
            dailyLimit: 1,
            minimumAge: .preteen,
            needs: [.car]
        ),
        ChoreTemplate(
            id: "home-park-bikes",
            title: "Park & Wipe Bikes",
            category: .home,
            instructions: "Park bikes and scooters in their place, wipe off mud with a damp cloth, and hang up the helmets.",
            effort: .small,
            dailyLimit: 1,
            minimumAge: .young,
            needs: [.bikes]
        ),
        ChoreTemplate(
            id: "home-sports-gear",
            title: "Sort Sports Gear",
            category: .home,
            instructions: "Empty sports bags, put dirty kit in the laundry, and put balls, shoes, and gear back in their place.",
            effort: .small,
            dailyLimit: 1,
            minimumAge: .young,
            needs: [.sportsGear]
        ),
        ChoreTemplate(
            id: "home-sort-recycling",
            title: "Sort Recycling",
            category: .home,
            instructions: "Put paper, plastic, and cans in the right bins and flatten boxes. Leave broken glass for an adult.",
            effort: .small,
            dailyLimit: 1,
            minimumAge: .young
        ),
        ChoreTemplate(
            id: "home-wipe-gym",
            title: "Wipe Down Home Gym",
            category: .home,
            instructions: "With every machine switched off, wipe mats and handles and roll up the mats. Leave heavy weights for an adult.",
            effort: .small,
            dailyLimit: 1,
            minimumAge: .preteen,
            needs: [.homeGym]
        ),
        ChoreTemplate(
            id: "home-tidy-garage",
            title: "Tidy & Sweep Garage",
            category: .home,
            instructions: "Stack boxes, clear a path, and sweep the floor. Leave tools, paint, and chemicals for an adult.",
            effort: .large,
            dailyLimit: 1,
            minimumAge: .teen,
            needs: [.garage]
        ),
        // Laundry
        ChoreTemplate(
            id: "laundry-collect-hampers",
            title: "Collect Dirty Laundry From All Rooms",
            category: .laundry,
            instructions: "Gather dirty clothes and towels from bedroom hampers and bathrooms and bring them to laundry.",
            effort: .small,
            dailyLimit: 1,
            minimumAge: .young
        ),
        ChoreTemplate(
            id: "laundry-fold-put-away",
            title: "Fold & Put Away Laundry",
            category: .laundry,
            instructions: "Fold clean clothes neatly and place them into the right drawers and closet.",
            effort: .medium,
            dailyLimit: nil,
            minimumAge: .preteen
        ),
        ChoreTemplate(
            id: "laundry-deliver-rooms",
            title: "Deliver Clean Laundry to Bedrooms",
            category: .laundry,
            instructions: "Place each family member’s folded clothes and fresh bathroom towels neatly in their room.",
            effort: .small,
            dailyLimit: 1,
            minimumAge: .young
        ),
        ChoreTemplate(
            id: "laundry-start-wash",
            title: "Sort & Start Laundry",
            category: .laundry,
            instructions: "Separate lights and darks, load the washer, add detergent, and start the cycle.",
            effort: .small,
            dailyLimit: 2,
            minimumAge: .preteen,
            needs: [.washingMachine]
        ),
        ChoreTemplate(
            id: "laundry-hang-dry",
            title: "Hang Laundry to Dry",
            category: .laundry,
            instructions: "Shake out wet clothes, hang them with space between each piece, and put the basket away.",
            effort: .small,
            dailyLimit: 2,
            minimumAge: .young,
            replacedBy: .dryer
        ),
        ChoreTemplate(
            id: "laundry-match-socks",
            title: "Match Socks & Hang Shirts",
            category: .laundry,
            instructions: "Pair up all clean socks and hang shirts neatly on hangers.",
            effort: .small,
            dailyLimit: nil,
            minimumAge: .young
        ),
        // Pets & Yard
        ChoreTemplate(
            id: "pets-feed-water",
            title: "Feed Pet & Refresh Water",
            category: .petsAndYard,
            instructions: "Rinse the water bowl, refill with fresh water, and serve the right food portion.",
            effort: .small,
            dailyLimit: 2,
            needs: [.dog, .cat, .otherPet]
        ),
        ChoreTemplate(
            id: "pets-walk-dog",
            title: "Walk the Dog",
            category: .petsAndYard,
            instructions: "Take the dog for at least a 20-minute walk and clean up afterward.",
            effort: .medium,
            dailyLimit: 2,
            minimumAge: .preteen,
            needs: [.dog]
        ),
        ChoreTemplate(
            id: "pets-clean-area",
            title: "Clean Pet Area / Litter Box",
            category: .petsAndYard,
            instructions: "Scoop or clean the pet area, dispose of waste, and sweep around it.",
            effort: .medium,
            dailyLimit: 1,
            minimumAge: .preteen,
            needs: [.cat, .otherPet, .dog]
        ),
        ChoreTemplate(
            id: "pets-feed-small",
            title: "Feed Rabbit or Hamster",
            category: .petsAndYard,
            instructions: "Clear out old food, fill the food bowl and water bottle, and wash your hands with soap.",
            effort: .small,
            dailyLimit: 2,
            minimumAge: .young,
            needs: [.smallPet]
        ),
        ChoreTemplate(
            id: "pets-small-cage",
            title: "Clean Rabbit or Hamster Cage",
            category: .petsAndYard,
            instructions: "Move your pet somewhere safe, change the bedding, wipe the cage, refill the water, and wash your hands.",
            effort: .medium,
            dailyLimit: 1,
            minimumAge: .preteen,
            needs: [.smallPet]
        ),
        ChoreTemplate(
            id: "pets-feed-chickens",
            title: "Feed Chickens & Collect Eggs",
            category: .petsAndYard,
            instructions: "Fill the feeder and water, collect the eggs gently, close the gate, and wash your hands.",
            effort: .small,
            dailyLimit: 2,
            minimumAge: .young,
            needs: [.chickens]
        ),
        ChoreTemplate(
            id: "pets-fish-tank",
            title: "Feed Fish & Wipe Tank Glass",
            category: .petsAndYard,
            instructions: "Feed the fish the right pinch of food and wipe the outside of the tank until the glass is clear.",
            effort: .small,
            dailyLimit: 1,
            minimumAge: .young,
            needs: [.fish]
        ),
        ChoreTemplate(
            id: "pets-bird-cage",
            title: "Clean Bird Cage",
            category: .petsAndYard,
            instructions: "Change the cage liner, rinse and refill the water and food cups, sweep up around the cage, and wash your hands.",
            effort: .medium,
            dailyLimit: 1,
            minimumAge: .preteen,
            needs: [.bird]
        ),
        ChoreTemplate(
            id: "yard-sweep-patio",
            title: "Sweep Balcony / Patio",
            category: .petsAndYard,
            instructions: "Sweep away leaves and dust and tidy outdoor chairs.",
            effort: .medium,
            dailyLimit: 1,
            minimumAge: .young,
            needs: [.balcony]
        ),
        ChoreTemplate(
            id: "yard-water-garden",
            title: "Water Garden Plants",
            category: .petsAndYard,
            instructions: "Water outdoor beds and potted plants evenly in the morning or evening.",
            effort: .medium,
            dailyLimit: 1,
            minimumAge: .young,
            needs: [.garden]
        ),
        ChoreTemplate(
            id: "yard-rake-leaves",
            title: "Rake Leaves & Tidy Garden",
            category: .petsAndYard,
            instructions: "Rake leaves into a pile, bag them, and put garden toys and tools back in place.",
            effort: .medium,
            dailyLimit: 1,
            minimumAge: .young,
            needs: [.garden]
        ),
        ChoreTemplate(
            id: "yard-trampoline",
            title: "Sweep & Clear Trampoline",
            category: .petsAndYard,
            instructions: "With nobody on it, brush leaves off the trampoline and pick up shoes and toys around it.",
            effort: .small,
            dailyLimit: 1,
            minimumAge: .young,
            needs: [.trampoline]
        ),
        ChoreTemplate(
            id: "yard-mow-lawn",
            title: "Mow the Lawn",
            category: .petsAndYard,
            instructions: "Clear the grass of toys and sticks, mow in even rows, and empty the clippings. An adult should be nearby.",
            effort: .large,
            dailyLimit: 1,
            minimumAge: .teen,
            needs: [.garden]
        ),
        // Study & Habits
        ChoreTemplate(
            id: "study-homework",
            title: "Finish Homework Before Dinner",
            category: .study,
            instructions: "Complete all assigned homework neatly and pack finished notebooks in your bag.",
            effort: .medium,
            dailyLimit: 1,
            dailyLimitScope: .perMember,
            minimumAge: .young,
            needs: [.schoolWork]
        ),
        ChoreTemplate(
            id: "study-reading",
            title: "20 Minutes of Reading",
            category: .study,
            instructions: "Read a book for 20 focused minutes without screens.",
            effort: .small,
            dailyLimit: 1,
            dailyLimitScope: .perMember,
            minimumAge: .young,
            needs: [.schoolWork]
        ),
        ChoreTemplate(
            id: "study-practice-music",
            title: "Practice Music / Instrument",
            category: .study,
            instructions: "Complete a full 20-minute practice session of your assigned pieces.",
            effort: .medium,
            dailyLimit: 1,
            dailyLimitScope: .perMember,
            minimumAge: .young,
            needs: [.music]
        ),
        ChoreTemplate(
            id: "study-craft-table",
            title: "Clean Up Craft Table",
            category: .study,
            instructions: "Put lids on paints and glue, throw away scraps, put supplies back, and wipe the table.",
            effort: .small,
            dailyLimit: 1,
            minimumAge: .young,
            needs: [.crafts]
        ),
        ChoreTemplate(
            id: "study-pack-school-bag",
            title: "Pack School Bag & Uniform",
            category: .study,
            instructions: "Pack books, water bottle, and lay out tomorrow’s clothes before bedtime.",
            effort: .small,
            dailyLimit: 1,
            dailyLimitScope: .perMember,
            minimumAge: .young,
            needs: [.schoolWork]
        ),
        // After the main study chores, because a feature's first chores are suggested first.
        ChoreTemplate(
            id: "kitchen-lunch-boxes",
            title: "Wash Lunch Boxes & Water Bottles",
            category: .kitchen,
            instructions: "Empty lunch boxes and water bottles, wash them with warm soapy water, and leave them open to dry.",
            effort: .small,
            dailyLimit: 1,
            minimumAge: .young,
            needs: [.schoolWork]
        ),
        ChoreTemplate(
            id: "living-dust-instruments",
            title: "Dust Piano & Instruments",
            category: .living,
            instructions: "Wipe the outside of the piano and instruments with a soft dry cloth and put sheet music away.",
            effort: .small,
            dailyLimit: 1,
            minimumAge: .young,
            needs: [.music]
        ),
    ]
}

struct ChoreMarketplaceView: View {
    @EnvironmentObject private var store: ChoresStore
    @EnvironmentObject private var themeManager: ThemeManager
    @Environment(\.dismiss) private var dismiss
    let household: Household
    var onViewAll: (() -> Void)? = nil
    /// When set, tapping a template hands it back with its reward and closes, instead of opening the add form.
    var onSelect: ((ChoreTemplate, Int) -> Void)? = nil

    @State private var selectedCategory: ChoreCategory? = nil
    @State private var searchText = ""
    @State private var customizingTemplate: ChoreTemplate?
    @State private var creatingCustom = false
    @State private var settingUp = false

    private var rates: ChoreRates {
        ChoreRates(household: household, answers: store.choreSetup)
    }

    private var forYourHome: [ChoreTemplate] {
        guard let answers = store.choreSetup else { return [] }
        return ChoreSuggester.suggestions(for: answers, in: household, existing: store.chores + store.archivedChores)
            .filter { $0.status == .new }
            .prefix(6)
            .map(\.template)
    }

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
                    WrappingChipLayout(horizontalSpacing: 8, verticalSpacing: 8) {
                        SelectionChip(title: "All", symbol: "square.grid.2x2", selected: selectedCategory == nil) {
                            selectedCategory = nil
                        }
                        ForEach(ChoreCategory.allCases) { category in
                            SelectionChip(
                                title: category.rawValue,
                                symbol: category.symbol,
                                selected: selectedCategory == category,
                                tint: category.tint
                            ) {
                                selectedCategory = category
                            }
                        }
                    }
                    .padding(.vertical, 2)
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                    .listRowBackground(Color.clear)
                }

                if !store.chores.isEmpty && onSelect == nil {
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

                if selectedCategory == nil && searchText.isEmpty {
                    if onSelect == nil {
                        Section {
                            Button {
                                settingUp = true
                            } label: {
                                Label(
                                    store.choreSetup == nil ? "Get chores picked for your home" : "Update your home and budget",
                                    systemImage: "wand.and.stars"
                                )
                            }
                        } footer: {
                            if store.choreSetup == nil {
                                Text("Answer three quick questions to get a list with rewards.")
                            }
                        }
                    }
                    let suggested = forYourHome
                    if !suggested.isEmpty {
                        Section("For your home") {
                            ForEach(suggested) { templateRow($0) }
                        }
                    }
                }

                if filteredTemplates.isEmpty {
                    Section {
                        ContentUnavailableView(
                            "No matching chores",
                            systemImage: "magnifyingglass",
                            description: Text(onSelect == nil
                                ? "Try another search term or create a custom chore."
                                : "Try another search term, or cancel and enter the chore yourself.")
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
            .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search common chores")
            .navigationTitle("Chore Marketplace")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(onSelect == nil ? "Done" : "Cancel") { dismiss() }
                }
                if onSelect == nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Custom", systemImage: "plus") {
                            creatingCustom = true
                        }
                    }
                }
            }
            .sheet(item: $customizingTemplate) { template in
                NavigationStack {
                    ChoreEditor(household: household, chore: nil, template: template, templateMinor: rates[template.effort])
                }
            }
            .sheet(isPresented: $settingUp) {
                ChoreSetupView(household: household, answers: store.choreSetup)
            }
            .sheet(isPresented: $creatingCustom) {
                NavigationStack {
                    ChoreEditor(household: household, chore: nil, offersMarketplace: false)
                }
            }
        }
    }

    private func templateRow(_ template: ChoreTemplate) -> some View {
        let suggested = rates[template.effort]
        let alreadyAdded = existingTitles.contains(template.title.lowercased())

        return Button {
            if let onSelect {
                onSelect(template, suggested)
                dismiss()
            } else {
                customizingTemplate = template
            }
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
                            Text(onSelect == nil ? "Tap to customize & add" : "Tap to use")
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

struct SelectionChip: View {
    let title: String
    let symbol: String
    let selected: Bool
    var tint: Color = .accentColor
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.caption.weight(.semibold))
                Text(title)
                    .font(.caption.weight(.semibold))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(selected ? tint : Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
            .foregroundStyle(selected ? .white : .primary)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
