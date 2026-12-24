import XCTest

final class FamilyFlowTests: XCTestCase {
    @MainActor
    func testAdminCreatesHouseholdAndChore() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--local"]
        app.launch()

        let start = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Start a new family'")).firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: 15))
        start.tap()

        let name = app.textFields["Your name"]
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        enter("Test Admin", in: name, app: app)
        let family = app.textFields["Family name"]
        enter("Test Family", in: family, app: app)
        app.buttons["Create family"].tap()

        let add = app.buttons["Add Chore"]
        XCTAssertTrue(add.waitForExistence(timeout: 15))
        add.tap()
        let chore = app.textFields["Chore name"]
        XCTAssertTrue(chore.waitForExistence(timeout: 10))
        enter("Wash dishes", in: chore, app: app)
        let reward = app.textFields.matching(NSPredicate(format: "placeholderValue BEGINSWITH 'Reward'")).firstMatch
        enter("5", in: reward, app: app)
        app.buttons["Save"].tap()

        let choresTab = app.tabBars.buttons["Chores"]
        XCTAssertTrue(choresTab.waitForExistence(timeout: 15))
        choresTab.tap()
        XCTAssertTrue(app.staticTexts["Wash dishes"].waitForExistence(timeout: 15))

        app.tabBars.buttons["Rewards"].tap()
        XCTAssertTrue(app.staticTexts["No family members yet"].waitForExistence(timeout: 10))

        app.buttons["Settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 10))
        app.buttons["Done"].tap()
    }

    @MainActor
    func testAdminSetsUpChoresFromQuestions() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--local", "-AppleLocale", "en_US"]
        app.launch()

        let start = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Start a new family'")).firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: 15))
        start.tap()
        let name = app.textFields["Your name"]
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        enter("Test Admin", in: name, app: app)
        enter("Test Family", in: app.textFields["Family name"], app: app)
        app.buttons["Create family"].tap()

        let begin = app.buttons["Get my chore list"]
        XCTAssertTrue(begin.waitForExistence(timeout: 15))
        begin.tap()
        let ages = app.buttons["10 to 12"]
        XCTAssertTrue(ages.waitForExistence(timeout: 10))
        ages.tap()
        app.buttons["Next"].tap()
        let dog = app.buttons["Dog"]
        XCTAssertTrue(dog.waitForExistence(timeout: 10))
        dog.tap()
        app.buttons["Next"].tap()
        let budget = app.textFields["Budget (optional)"]
        XCTAssertTrue(budget.waitForExistence(timeout: 10))
        enter("10", in: budget, app: app)
        app.buttons["Done"].tap()
        app.buttons["See my chores"].tap()

        // Untick one chore and change what another pays.
        let addTen = app.buttons["Add 10 chores"]
        XCTAssertTrue(addTen.waitForExistence(timeout: 10))
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Make Your Bed'")).firstMatch.tap()
        XCTAssertTrue(app.buttons["Add 9 chores"].waitForExistence(timeout: 5))
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Reward for Walk the Dog'")).firstMatch.tap()
        let reward = app.textFields.matching(NSPredicate(format: "placeholderValue BEGINSWITH 'Reward'")).firstMatch
        XCTAssertTrue(reward.waitForExistence(timeout: 10))
        reward.tap()
        reward.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 6) + "3.75")
        app.buttons["Save"].tap()

        // Add one of their own, which can't reuse a suggested name.
        let addOwn = app.buttons["Add your own chore"]
        for _ in 0..<6 where !(addOwn.exists && addOwn.isHittable) { app.swipeUp(velocity: .slow) }
        addOwn.tap()
        let ownName = app.textFields["Chore name"]
        XCTAssertTrue(ownName.waitForExistence(timeout: 10))
        enter("Walk the dog", in: ownName, app: app)
        enter("4.25", in: app.textFields.matching(NSPredicate(format: "placeholderValue BEGINSWITH 'Reward'")).firstMatch, app: app)
        app.buttons["Save"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'already in your chores'")).firstMatch.waitForExistence(timeout: 5))
        enter(" at night", in: ownName, app: app)
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Once a day for'")).firstMatch.tap()
        app.buttons["Each member"].tap()
        app.buttons["Save"].tap()
        XCTAssertTrue(ownName.waitForNonExistence(timeout: 10))
        app.buttons["Add 10 chores"].tap()

        XCTAssertTrue(begin.waitForNonExistence(timeout: 10))
        app.tabBars.buttons["Chores"].tap()
        let walk = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Walk the Dog' AND label CONTAINS '3.75'")).firstMatch
        XCTAssertTrue(app.staticTexts["Active chores (10)"].waitForExistence(timeout: 10))
        for _ in 0..<4 where !walk.exists { app.swipeUp() }
        XCTAssertTrue(walk.exists)
        let own = app.buttons.matching(NSPredicate(
            format: "label CONTAINS 'Walk the dog at night' AND label CONTAINS '4.25' AND label CONTAINS 'Each'"
        )).firstMatch
        for _ in 0..<3 where !own.exists { app.swipeUp() }
        XCTAssertTrue(own.exists)

        // The Marketplace uses the budget from the setup, and canceling another one doesn't change it.
        let marketplace = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Chore Marketplace'")).firstMatch
        for _ in 0..<4 where !(marketplace.exists && marketplace.isHittable) { app.swipeDown() }
        marketplace.tap()
        let update = app.buttons["Update your home and budget"]
        XCTAssertTrue(update.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["For your home"].exists)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS '$2.50'")).firstMatch.exists)
        update.tap()
        XCTAssertTrue(ages.waitForExistence(timeout: 10))
        app.buttons["Next"].tap()
        XCTAssertTrue(app.buttons["Dishwasher"].waitForExistence(timeout: 10))
        app.buttons["Next"].tap()
        XCTAssertTrue(budget.waitForExistence(timeout: 10))
        enter("0", in: budget, app: app)
        // The Marketplace behind this has its own Done button.
        app.buttons.matching(identifier: "Done").allElementsBoundByIndex.first(where: \.isHittable)?.tap()
        app.buttons["See my chores"].tap()
        XCTAssertTrue(app.navigationBars["Your chores"].waitForExistence(timeout: 10))
        app.navigationBars["Your chores"].buttons["Cancel"].tap()
        XCTAssertTrue(app.navigationBars["Your chores"].waitForNonExistence(timeout: 10))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS '$2.50'")).firstMatch.exists)
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS '$25.00'")).firstMatch.exists)
    }

    @MainActor
    private func enter(_ text: String, in field: XCUIElement, app: XCUIApplication) {
        field.tap()
        if !app.keyboards.firstMatch.waitForExistence(timeout: 2) {
            field.tap()
        }
        field.typeText(text)
    }
}
