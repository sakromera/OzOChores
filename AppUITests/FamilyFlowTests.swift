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
    private func enter(_ text: String, in field: XCUIElement, app: XCUIApplication) {
        field.tap()
        if !app.keyboards.firstMatch.waitForExistence(timeout: 2) {
            field.tap()
        }
        field.typeText(text)
    }
}
