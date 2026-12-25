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

        let add = app.buttons["Add"]
        XCTAssertTrue(add.waitForExistence(timeout: 15))
        add.tap()
        app.buttons["Add a chore"].tap()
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

        app.tabBars.buttons["Pay"].tap()
        XCTAssertTrue(app.staticTexts["Nobody to pay yet"].waitForExistence(timeout: 10))

        app.tabBars.buttons["Home"].tap()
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
        app.buttons["Each child"].tap()
        app.buttons["Save"].tap()
        XCTAssertTrue(ownName.waitForNonExistence(timeout: 10))
        app.buttons["Add 10 chores"].tap()

        XCTAssertTrue(begin.waitForNonExistence(timeout: 10))
        app.tabBars.buttons["Chores"].tap()
        let walk = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Walk the Dog' AND label CONTAINS '3.75'")).firstMatch
        XCTAssertTrue(app.staticTexts["Kitchen"].waitForExistence(timeout: 10))
        for _ in 0..<4 where !walk.exists { app.swipeUp() }
        XCTAssertTrue(walk.exists)
        let own = app.buttons.matching(NSPredicate(
            format: "label CONTAINS 'Walk the dog at night' AND label CONTAINS '4.25' AND label CONTAINS 'each child'"
        )).firstMatch
        for _ in 0..<3 where !own.exists { app.swipeUp() }
        XCTAssertTrue(own.exists)

        // Chore ideas use the budget from the setup, and canceling another one doesn't change it.
        let addChores = app.buttons["Add chores"]
        let ideas = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Pick from'")).firstMatch
        let suggestedReward = app.buttons.matching(NSPredicate(format: "label CONTAINS '$2.50'")).firstMatch
        addChores.tap()
        ideas.tap()
        XCTAssertTrue(app.staticTexts["For your home"].waitForExistence(timeout: 10))
        XCTAssertTrue(suggestedReward.exists)
        app.navigationBars["Chore ideas"].buttons["Done"].tap()
        XCTAssertTrue(app.navigationBars["Chore ideas"].waitForNonExistence(timeout: 10))

        addChores.tap()
        app.buttons["Update home & budget"].tap()
        XCTAssertTrue(ages.waitForExistence(timeout: 10))
        app.buttons["Next"].tap()
        XCTAssertTrue(app.buttons["Dishwasher"].waitForExistence(timeout: 10))
        app.buttons["Next"].tap()
        XCTAssertTrue(budget.waitForExistence(timeout: 10))
        enter("0", in: budget, app: app)
        app.buttons["Done"].tap()
        app.buttons["See my chores"].tap()
        XCTAssertTrue(app.navigationBars["Your chores"].waitForExistence(timeout: 10))
        app.navigationBars["Your chores"].buttons["Cancel"].tap()
        XCTAssertTrue(app.navigationBars["Your chores"].waitForNonExistence(timeout: 10))

        // One tap adds an idea, which then counts as added.
        addChores.tap()
        ideas.tap()
        XCTAssertTrue(suggestedReward.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label CONTAINS '$25.00'")).firstMatch.exists)
        // "Add chores" is the button on the page behind.
        let addIdea = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Add ' AND label != 'Add chores'")).firstMatch
        let title = addIdea.label.replacingOccurrences(of: "Add ", with: "")
        addIdea.tap()
        XCTAssertTrue(app.buttons["Add \(title)"].waitForNonExistence(timeout: 10))
        app.navigationBars["Chore ideas"].buttons["Done"].tap()
        let added = app.staticTexts[title]
        for _ in 0..<4 where !added.exists { app.swipeDown() }
        for _ in 0..<6 where !added.exists { app.swipeUp() }
        XCTAssertTrue(added.exists)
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
