import CloudKit
import XCTest
@testable import OzOChores

final class ChoreSetupTests: XCTestCase {
    private let home1 = Household(name: "One", currency: "USD", digits: 2, timeZone: "UTC", createdAt: Date(timeIntervalSince1970: 1_000), adminUid: "admin")

    private func household(_ currency: String) throws -> Household {
        Household(
            name: "Family",
            currency: currency,
            digits: try Household.currencyDigits(for: currency),
            timeZone: "UTC",
            createdAt: .distantPast,
            adminUid: "admin"
        )
    }

    private func picks(_ answers: ChoreSetupAnswers, existing: [Chore] = []) -> [ChoreTemplate] {
        ChoreSuggester.suggestions(for: answers, in: home1, existing: existing).filter(\.isPick).map(\.template)
    }

    // MARK: - Suggestions

    func testSuggestionsFollowTheHomeAndTheAges() {
        let withoutDishwasher = Set(ChoreSuggester.suggestions(
            for: ChoreSetupAnswers(ages: [.preteen], home: [.dog]), in: home1, existing: []
        ).map(\.id))
        XCTAssertTrue(withoutDishwasher.isSuperset(of: ["kitchen-hand-wash-dishes", "pets-walk-dog", "laundry-hang-dry"]))
        XCTAssertTrue(withoutDishwasher.isDisjoint(with: ["kitchen-load-dishwasher", "pets-fish-tank", "yard-mow-lawn", "bathroom-shower-tub", "living-put-toys-away"]))

        let suggestions = ChoreSuggester.suggestions(
            for: ChoreSetupAnswers(ages: [.teen], home: [.dishwasher, .dryer, .garden, .otherPet]), in: home1, existing: []
        )
        let ids = Set(suggestions.map(\.id))
        XCTAssertTrue(ids.isSuperset(of: ["kitchen-load-dishwasher", "yard-mow-lawn", "bathroom-shower-tub"]))
        XCTAssertTrue(ids.isDisjoint(with: ["kitchen-hand-wash-dishes", "kitchen-dry-dishes", "laundry-hang-dry"]))
        XCTAssertEqual(suggestions.first { $0.id == "yard-mow-lawn" }?.isPick, false)
        XCTAssertEqual(suggestions.first { $0.id == "pets-feed-water" }?.reason, "You have a pet")
    }

    func testPicksStayBalancedForEveryAgeAndHome() {
        let homes: [Set<HomeFeature>] = [[], [.dishwasher], Set(HomeFeature.allCases), [.dog, .cat, .fish, .bird, .garden, .balcony], [.dog, .fish, .dishwasher], [.playroom, .boardGames]]
        let ages: [Set<AgeGroup>] = [[], [.little], [.young], [.teen], [.little, .teen], Set(AgeGroup.allCases)]
        for home in homes {
            for age in ages {
                let picks = picks(ChoreSetupAnswers(ages: age, home: home))
                let ids = Set(picks.map(\.id))
                let label = "\(age) \(home)"
                XCTAssertEqual(ids.count, picks.count, label)
                XCTAssertLessThanOrEqual(picks.count, ChoreSuggester.pickCount, label)
                XCTAssertGreaterThanOrEqual(picks.count, 4, label)
                XCTAssertGreaterThanOrEqual(picks.filter { $0.minimumAge <= age.min() ?? .young }.count, 2, label)
                XCTAssertTrue(Dictionary(grouping: picks, by: \.category).values.allSatisfy { $0.count <= 3 }, label)
                XCTAssertFalse(ids.isSuperset(of: ["kitchen-dinner-cleanup", "kitchen-load-dishwasher"]), label)
                XCTAssertFalse(ids.isSuperset(of: ["kitchen-dinner-cleanup", "kitchen-wipe-table"]), label)
                XCTAssertFalse(ids.isSuperset(of: ["living-sofa-tidy", "home-vacuum-living"]), label)
                XCTAssertFalse(ids.isSuperset(of: ["living-put-toys-away", "living-board-games"]), label)
                XCTAssertFalse(ids.contains("yard-mow-lawn"), label)
            }
        }
    }

    func testPetsAreNotCrowdedOutInABusyHome() {
        let home: Set<HomeFeature> = [.dishwasher, .washingMachine, .garden, .car, .dog, .stairs, .schoolWork, .diningRoom, .familyRoom]
        let ids = Set(picks(ChoreSetupAnswers(ages: [.young, .preteen, .teen], home: home)).map(\.id))
        XCTAssertTrue(ids.contains("pets-feed-water"))
        XCTAssertTrue(ids.contains("bedroom-make-bed"))
    }

    func testSmallerChoresDoNotReplaceTheMainOnes() {
        let busy: Set<HomeFeature> = [.dog, .dishwasher, .washingMachine, .schoolWork, .music, .garden, .stairs]
        let ids = Set(picks(ChoreSetupAnswers(ages: [.young, .preteen], home: busy)).map(\.id))
        XCTAssertTrue(ids.isSuperset(of: ["study-homework", "study-practice-music"]))
        let play = Set(picks(ChoreSetupAnswers(ages: [.young], home: [.playroom, .boardGames])).map(\.id))
        XCTAssertTrue(play.contains("living-tidy-playroom"))
        let games = Set(picks(ChoreSetupAnswers(ages: [.young], home: [.boardGames])).map(\.id))
        XCTAssertTrue(games.contains("living-put-toys-away"))
    }

    func testIdeasAPickAlreadyCoversComeLast() throws {
        let ids = ChoreSuggester.suggestions(for: ChoreSetupAnswers(ages: [.preteen], home: [.dishwasher]), in: home1, existing: []).map(\.id)
        XCTAssertLessThan(try XCTUnwrap(ids.firstIndex(of: "kitchen-dinner-cleanup")), ChoreSuggester.pickCount)
        XCTAssertGreaterThan(
            try XCTUnwrap(ids.firstIndex(of: "kitchen-load-dishwasher")),
            try XCTUnwrap(ids.firstIndex(of: "home-dust-surfaces"))
        )
    }

    func testChoreIDsAreSharedByAdminsButNotByHouseholds() throws {
        let bed = try XCTUnwrap(ChoreMarketplaceCatalog.all.first { $0.id == "bedroom-make-bed" })
        let recreated = Household(
            name: "One", currency: "USD", digits: 2, timeZone: "UTC", createdAt: Date(timeIntervalSince1970: 2_000), adminUid: "admin"
        )
        let neighbours = Household(name: "One", currency: "USD", digits: 2, timeZone: "UTC", createdAt: home1.createdAt, adminUid: "other")
        XCTAssertEqual(Set([home1, recreated, neighbours].map(bed.choreID)).count, 3)
        XCTAssertEqual(bed.choreID(in: home1), bed.choreID(in: home1))
        XCTAssertEqual(Set(ChoreMarketplaceCatalog.all.map { $0.choreID(in: home1) }).count, ChoreMarketplaceCatalog.all.count)
    }

    private func savedID(_ id: String) -> String {
        ChoreMarketplaceCatalog.all.first { $0.id == id }!.choreID(in: home1)
    }

    func testEveryAnswerSuggestsAChoreAndHasAnIcon() {
        for feature in HomeFeature.allCases {
            XCTAssertNotNil(UIImage(systemName: feature.symbol), feature.rawValue)
            // A dryer only replaces a chore.
            guard feature != .dryer else { continue }
            let suggestions = ChoreSuggester.suggestions(
                for: ChoreSetupAnswers(ages: [.teen], home: [feature]), in: home1, existing: []
            )
            XCTAssertTrue(suggestions.contains { $0.reason == feature.reason }, feature.rawValue)
        }
    }

    func testRiskyChoresAreNeverTicked() {
        let picks = picks(ChoreSetupAnswers(ages: [.teen], home: [.garden, .garage, .homeGym, .music]))
        XCTAssertTrue(Set(picks.map(\.id)).isDisjoint(with: ["yard-mow-lawn", "home-tidy-garage", "home-wipe-gym", "living-dust-instruments"]))
    }

    func testRunningSetupAgainFindsRenamedHandAddedAndArchivedChores() {
        let answers = ChoreSetupAnswers(ages: [.preteen], home: [.dog])
        let existing = [
            Chore(id: savedID("pets-walk-dog"), title: "Walk Rex", amountMinor: 500, active: true),
            Chore(id: UUID().uuidString, title: " make your bed ", amountMinor: 200, active: true),
            Chore(id: savedID("kitchen-take-out-trash"), title: "Bins", amountMinor: 200, active: false),
        ]
        let before = picks(answers)
        let suggestions = ChoreSuggester.suggestions(for: answers, in: home1, existing: existing)
        func status(_ id: String) -> ChoreSuggestion.Status? { suggestions.first { $0.id == id }?.status }
        XCTAssertEqual(status("pets-walk-dog"), .added)
        XCTAssertEqual(status("bedroom-make-bed"), .added)
        XCTAssertEqual(status("kitchen-take-out-trash"), .archived(existing[2]))
        XCTAssertEqual(suggestions.filter(\.isPick).map(\.template), before)

        // They also stay in their room, while chores people wrote themselves have none
        XCTAssertEqual(existing.map { ChoreMarketplaceCatalog.category(id: $0.id, title: $0.title) }, [.petsAndYard, .bedroom, .kitchen])
        XCTAssertNil(ChoreMarketplaceCatalog.category(id: UUID().uuidString, title: "Walk Rex"))
    }

    // MARK: - Rates

    func testBudgetSetsTidyRatesInEveryCurrency() throws {
        func rates(_ currency: String, budget: String) throws -> [String] {
            let household = try household(currency)
            let minor = try household.minorUnits(budget, locale: Locale(identifier: "en_US"))
            let rates = ChoreRates(household: household, answers: ChoreSetupAnswers(weeklyBudgetMinor: minor))
            return [rates.small, rates.medium, rates.large].map { "\(Decimal($0) / household.scale)" }
        }
        XCTAssertEqual(try rates("USD", budget: "10"), ["1", "2.5", "5"])
        XCTAssertEqual(try rates("USD", budget: "15"), ["1.5", "4", "7.5"])
        XCTAssertEqual(try rates("EGP", budget: "200"), ["20", "50", "100"])
        XCTAssertEqual(try rates("KWD", budget: "2"), ["0.2", "0.5", "1"])
        XCTAssertEqual(try rates("JPY", budget: "2000"), ["200", "500", "1000"])
        XCTAssertEqual(try rates("IDR", budget: "100000"), ["10000", "25000", "50000"])
        XCTAssertEqual(try rates("JPY", budget: "1"), ["1", "1", "1"])
        XCTAssertEqual(try rates("USD", budget: "1000000"), ["100000", "250000", "500000"])
    }

    func testRatesWithoutABudgetUseTheCurrencyOrTheSmallChore() throws {
        XCTAssertEqual(ChoreRates(household: try household("EGP")), ChoreRates(small: 2_000, medium: 5_000, large: 10_000))
        XCTAssertEqual(ChoreRates(household: try household("USD"), answers: ChoreSetupAnswers()), ChoreRates(small: 200, medium: 500, large: 1_000))
        XCTAssertTrue(ChoreRates.hasStandardRates(for: "EGP"))
        XCTAssertFalse(ChoreRates.hasStandardRates(for: "KWD"))
        XCTAssertEqual(
            ChoreRates(household: try household("KWD"), answers: ChoreSetupAnswers(smallChoreMinor: 120)),
            ChoreRates(small: 120, medium: 300, large: 600)
        )
    }

    // MARK: - Saving

    func testAddingChoresTogetherNeverChangesExistingOnes() async throws {
        let backend = LocalBackend(uid: "admin")
        _ = try await backend.createHousehold(displayName: "Admin", name: "Omera", currency: "USD", timeZone: "UTC")
        backend.addMember(uid: "kid", displayName: "Kid")
        let bed = Chore(id: "bedroom-make-bed", title: "Make Your Bed", amountMinor: 100, active: true, dailyLimit: 1)
        let trash = Chore(id: "kitchen-take-out-trash", title: "Take Out Trash", amountMinor: 100, active: true, dailyLimit: 1)
        let dog = Chore(id: "pets-walk-dog", title: "Walk the Dog", amountMinor: 250, active: true, dailyLimit: 2)
        let added = try await backend.addChores([bed, trash])
        XCTAssertEqual(added.chores.sorted { $0.id < $1.id }, [bed, trash])

        _ = try await backend.saveChore(
            choreId: bed.id, isNew: false, title: "Make the big bed", amountMinor: 300,
            details: nil, dailyLimit: 1, dailyLimitScope: .perMember
        )
        _ = try await backend.archiveChore(choreId: trash.id)
        let again = try await backend.addChores([bed, trash, dog])
        XCTAssertEqual(again.chores.count, 3)
        XCTAssertEqual(again.chores.first { $0.id == bed.id }?.title, "Make the big bed")
        XCTAssertEqual(again.chores.first { $0.id == bed.id }?.amountMinor, 300)
        XCTAssertEqual(again.chores.first { $0.id == trash.id }?.active, false)

        let fine = Chore(id: "home-water-plants", title: "Water Plants", amountMinor: 100, active: true)
        let free = Chore(id: "home-wash-car", title: "Wash Car", amountMinor: 0, active: true)
        await assertThrows { _ = try await backend.addChores([fine, free]) }
        let afterFailure = try await backend.refresh()
        XCTAssertEqual(afterFailure.chores.count, 3)

        backend.switchUser(uid: "kid")
        await assertThrows { _ = try await backend.addChores([fine]) }
    }

    @MainActor
    func testStoreSkipsChoresAnotherAdminJustAddedAndRefusesAnotherHousehold() async throws {
        let backend = LocalBackend(uid: "admin")
        let store = ChoresStore(backend: backend)
        await store.reloadSession()
        try await store.createHousehold(displayName: "Admin", name: "Omera", currency: "USD", timeZone: "UTC")
        guard case .ready(let household, _) = store.session else { return XCTFail("No household") }

        // Added straight to the backend, as from another phone that hasn't synced here yet.
        _ = try await backend.saveChore(
            choreId: UUID().uuidString, isNew: true, title: "Make Your Bed", amountMinor: 900,
            details: nil, dailyLimit: 1, dailyLimitScope: .perMember
        )
        let bed = Chore(id: "bedroom-make-bed", title: "Make Your Bed", amountMinor: 100, active: true)
        let dog = Chore(id: "pets-walk-dog", title: "Walk the Dog", amountMinor: 250, active: true)
        try await store.addChores([bed, dog], to: household)
        XCTAssertEqual(store.chores.map(\.amountMinor), [900, 250])

        let other = Household(name: "Other", currency: "USD", digits: 2, timeZone: "UTC", createdAt: .distantPast, adminUid: "x")
        let plants = Chore(id: "home-water-plants", title: "Water Plants", amountMinor: 100, active: true)
        await assertThrows { try await store.addChores([plants], to: other) }
        store.saveChoreSetup(ChoreSetupAnswers(ages: [.teen]), household: other)
        XCTAssertNil(store.choreSetup)

        // Without an up-to-date list it can't tell what's already there, so nothing is added.
        backend.refreshInterceptor = { throw AppError.message("Offline") }
        await assertThrows { try await store.addChores([plants], to: household) }
        XCTAssertEqual(store.chores.count, 2)
        backend.refreshInterceptor = nil

        // A chore the admin wrote is never dropped quietly because of its name, and sending it twice is fine.
        let ownDog = Chore(id: "own-1", title: "walk the dog", amountMinor: 700, active: true)
        await assertThrows { try await store.addChores([plants, ownDog], own: [ownDog.id], to: household) }
        XCTAssertEqual(store.chores.count, 2)
        let own = Chore(id: "own-2", title: "Walk at night", amountMinor: 700, active: true)
        try await store.addChores([plants, own], own: [own.id], to: household)
        try await store.addChores([plants, own], own: [own.id], to: household)
        XCTAssertEqual(store.chores.count, 4)
    }

    func testFailedBatchReportsWhatStoppedIt() {
        let conflict = CKError(.serverRecordChanged)
        let collateral = CKError(.batchRequestFailed)
        XCTAssertEqual((CloudKitBackend.cause(of: [collateral, conflict, collateral]) as? CKError)?.code, .serverRecordChanged)
        XCTAssertEqual((CloudKitBackend.cause(of: [collateral]) as? CKError)?.code, .batchRequestFailed)
        XCTAssertNil(CloudKitBackend.cause(of: []))
    }

    private func assertThrows(_ work: () async throws -> Void, line: UInt = #line) async {
        do {
            try await work()
            XCTFail("Expected an error", line: line)
        } catch {}
    }

    func testEveryTemplateCanBeSaved() throws {
        for template in ChoreMarketplaceCatalog.all {
            XCTAssertNoThrow(try DomainValidation.chore(Chore(
                id: template.id, title: template.title, amountMinor: 1, active: true,
                details: template.instructions, dailyLimit: template.dailyLimit
            )), template.id)
        }
    }

    func testAnswersAreKeptPerHouseholdAndRemoved() throws {
        let uid = "test-\(UUID().uuidString)"
        let store = ChoreSetupStore.shared
        defer { store.remove(uid: uid) }
        let answers = ChoreSetupAnswers(ages: [.little, .teen], home: [.dog, .garden], weeklyBudgetMinor: 1_000)
        store.save(answers, uid: uid, household: try household("USD"))
        XCTAssertEqual(store.load(uid: uid, household: try household("USD")), answers)
        let rounded = Household(
            name: "Family", currency: "USD", digits: 2, timeZone: "UTC",
            createdAt: .distantPast.addingTimeInterval(0.0004), adminUid: "admin"
        )
        XCTAssertEqual(store.load(uid: uid, household: rounded), answers)
        let recreated = Household(name: "Family", currency: "USD", digits: 2, timeZone: "UTC", createdAt: .now, adminUid: "admin")
        XCTAssertNil(store.load(uid: uid, household: recreated))
        XCTAssertNil(store.load(uid: uid, household: try household("USD")), "Answers for a household they left are deleted")
    }

    // MARK: - Alerts

    func testSeveralNewChoresSendOneAlert() throws {
        let household = try household("USD")
        let kid = Member(id: "kid", displayName: "Omar", role: "member")
        func snapshot(_ chores: [Chore]) -> HouseholdSnapshot {
            HouseholdSnapshot(
                uid: "kid", household: household, member: kid, isOwner: false,
                members: [kid], chores: chores, submissions: [], payouts: []
            )
        }
        let old = Chore(id: "old", title: "Old", amountMinor: 100, active: true)
        let raised = Chore(id: "old", title: "Old", amountMinor: 200, active: true)
        let new = ["Bed", "Dog", "Trash"].map { Chore(id: $0, title: $0, amountMinor: 100, active: true) }
        let events = HouseholdChangeDetector.detect(previous: snapshot([old]), current: snapshot([raised] + new))
        XCTAssertEqual(Set(events.map(\.title)), ["3 new chores available", "Chore updated: Old"])
        let combined = try XCTUnwrap(events.first { $0.title.hasPrefix("3 new") })
        XCTAssertEqual(combined.body, "Bed, Dog, and 1 more")
        XCTAssertEqual(combined.route, .chores)
    }
}
