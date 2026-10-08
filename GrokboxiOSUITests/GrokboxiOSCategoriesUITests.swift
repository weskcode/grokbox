import XCTest

/// The user's own categories and the Not sure band, on the phone. Runs against the demo
/// mailboxes with the rules-only reader, which produces Not sure mail on every machine.
final class GrokboxiOSCategoriesUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        launch(extra: [])
    }

    private func launch(extra: [String]) {
        app = XCUIApplication()
        app.launchArguments = ["--reset", "--demo", "--stub-model", "--run-all", "--section", "brief"]
            + extra + GrokboxiOSUITests.displayArguments
        app.launch()
    }

    private func wait(_ element: XCUIElement, _ seconds: TimeInterval = 90, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: seconds), "missing: \(element)", file: file, line: line)
    }

    private func snap(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func element(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }

    /// Swipes gently until the element is inside the window, then lets the list settle so a
    /// recycled row cannot disappear between this and the tap that follows.
    private func scrollTo(_ element: XCUIElement, maxSwipes: Int = 40) {
        var swipes = 0
        while !isOnScreen(element) && swipes < maxSwipes {
            app.swipeUp(velocity: .slow)
            swipes += 1
        }
        Thread.sleep(forTimeInterval: 0.6)
    }

    private func openSettings() {
        wait(app.tabBars.buttons["Settings"])
        app.tabBars.buttons["Settings"].tap()
        wait(app.navigationBars["Settings"], 20)
    }

    /// Whether any part of the element is inside the window. `isHittable` throws for a row made of
    /// several accessibility elements, which is what these rows are.
    private func isOnScreen(_ element: XCUIElement) -> Bool {
        guard element.exists else { return false }
        let frame = element.frame
        return frame.height > 0 && app.windows.firstMatch.frame.insetBy(dx: 0, dy: 90).contains(CGPoint(x: frame.midX, y: frame.midY))
    }

    /// The Brief fills in while the demo mailboxes are read, and is a lazy list: Not sure sits below Now.
    /// A row that appears can be re-ranked away a moment later, so only a row that is still on screen
    /// after a pause counts. Swipes are slow because a fast one coasts past the row.
    private func waitForNotSure() {
        let row = element("notSureRow")
        let deadline = Date().addingTimeInterval(240)
        var swipes = 0
        while Date() < deadline {
            if isOnScreen(row) {
                Thread.sleep(forTimeInterval: 1.5)
                if isOnScreen(row) { break }
                continue
            }
            app.swipeUp(velocity: .slow)
            swipes += 1
            if swipes % 12 == 0 {
                // Back a little, to look again at rows that appeared above while scrolling. Not all the
                // way up: at the largest text size the row is more than ten swipes down.
                for _ in 0..<2 { app.swipeDown(velocity: .slow) }
                Thread.sleep(forTimeInterval: 2)
            }
        }
        if !row.exists { snap("not-sure-row-missing-after-\(swipes)-swipes") }
        wait(row, 5)
    }

    // MARK: - Defining categories

    func testAStarterBecomesACategory() {
        openSettings()
        let add = app.buttons["Add Finance"]
        scrollTo(add)
        wait(add, 20)
        snap("settings-categories-empty-with-starters")
        add.tap()
        wait(element("categoryRow-finance"), 20)
        XCTAssertFalse(app.buttons["Add Finance"].exists, "an added starter is no longer offered")
    }

    func testANewCategoryIsValidatedThenSaved() {
        openSettings()
        let addCategory = element("addCategory")
        scrollTo(addCategory)
        wait(addCategory, 20)
        addCategory.tap()

        let name = app.textFields["categoryName"]
        wait(name, 10)
        name.tap()
        name.typeText("Receipts")
        wait(app.staticTexts["Problem: “Receipts” is one of Grokbox's own folders. Pick another name, like “Receipts and bills”."], 10)
        snap("new-category-reserved-name-error")

        name.clearAndType("School")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Problem:'")).firstMatch.exists)
        let covers = app.textFields["categoryCovers"]
        covers.tap()
        covers.typeText("Notes from my kids' school and teachers")
        snap("new-category-filled")
        app.buttons["confirmNewCategory"].tap()

        wait(element("categoryRow-school"), 20)
        XCTAssertTrue(element("categoryRow-school").label.contains("School"))
    }

    func testAnEmptyDescriptionIsRefusedAndNothingIsSaved() {
        openSettings()
        let addCategory = element("addCategory")
        scrollTo(addCategory)
        addCategory.tap()
        let name = app.textFields["categoryName"]
        wait(name, 10)
        name.tap()
        name.typeText("Pets")
        app.buttons["confirmNewCategory"].tap()
        wait(app.staticTexts["Problem: Say in one sentence what belongs here. The model reads it."], 10)
        XCTAssertTrue(name.exists, "still on the form")
    }

    // MARK: - The Not sure band

    func testANotSureRowAppearsWithItsReason() {
        waitForNotSure()
        let row = element("notSureRow")
        XCTAssertTrue(row.label.contains("Not sure"))
        XCTAssertTrue(row.label.contains("Grokbox isn't sure"), "VoiceOver reads the honest reason: \(row.label)")
        scrollTo(element("needsMe"))
        snap("brief-not-sure-section")
        // The header scrolls out of a lazy list, so look for it above the first row.
        let header = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Not sure ·'")).firstMatch
        var up = 0
        while !header.exists && up < 8 { app.swipeDown(velocity: .slow); up += 1 }
        XCTAssertTrue(header.exists, "the section says how many messages Grokbox could not decide")
    }

    func testNeedsMeMovesItToNowAndUndoPutsItBack() {
        waitForNotSure()
        let button = element("needsMe")
        scrollTo(button)
        // The answer button names its message, so it says which row went and came back. Counting the rows
        // on screen would not: a lazy list realizes a different number of them after the list changes.
        let name = button.label
        button.tap()

        wait(element("briefToast"), 10)
        XCTAssertTrue(element("briefToast").label.contains("moved to"), element("briefToast").label)
        XCTAssertTrue(element("briefToast").label.hasSuffix("Now.") || element("briefToast").label.hasSuffix("Then."))
        snap("brief-after-needs-me")
        let gone = Date().addingTimeInterval(10)
        while app.buttons[name].exists && Date() < gone { Thread.sleep(forTimeInterval: 0.5) }
        XCTAssertFalse(app.buttons[name].exists, "the message left Not sure")

        element("briefUndo").tap()
        let back = Date().addingTimeInterval(20)
        while !app.buttons[name].exists && Date() < back { Thread.sleep(forTimeInterval: 0.5) }
        XCTAssertTrue(app.buttons[name].exists, "Undo brings the row back: \(name)")
    }

    func testNotForMeKeepsTheMessageVisibleInWorthKnowing() {
        waitForNotSure()
        let sender = element("notSureRow").label
        let button = element("notForMe")
        scrollTo(button)
        button.tap()

        wait(element("briefToast"), 10)
        XCTAssertTrue(element("briefToast").label.hasSuffix("moved to Worth knowing."), element("briefToast").label)
        snap("brief-after-not-for-me")

        // Never hidden: Worth knowing now lists it.
        let disclosure = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Worth knowing'")).firstMatch
        scrollTo(disclosure)
        wait(disclosure, 10)
        disclosure.tap()
        // "Unread. from Noor Haddad. Dinner plans. …": the same sender and subject, now as an ordinary row.
        let words = sender.components(separatedBy: ". ")
        let from = words.first { $0.hasPrefix("from ") } ?? ""
        let subject = words.drop { !$0.hasPrefix("from ") }.dropFirst().first ?? ""
        XCTAssertFalse(from.isEmpty || subject.isEmpty, "could not read the sender and subject from: \(sender)")
        let moved = app.descendants(matching: .any).matching(identifier: "briefRow")
            .matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", from, subject)).firstMatch
        XCTAssertTrue(moved.waitForExistence(timeout: 10), "the message is still in the Brief, under Worth knowing (\(from), \(subject))")
    }

    // MARK: - Sorting senders

    func testSortAgainFilesSendersAndSendersShowsFiledAs() {
        openSettings()
        for starter in ["Add Finance", "Add Work", "Add Travel"] {
            let button = app.buttons[starter]
            scrollTo(button)
            if button.exists { button.tap() }
        }
        let sort = element("sortAgain")
        scrollTo(sort)
        sort.tap()
        wait(element("sortSummary"), 60)
        XCTAssertTrue(element("sortSummary").label.hasPrefix("Sorted "), element("sortSummary").label)
        snap("settings-sorted")

        app.tabBars.buttons["Senders"].tap()
        wait(app.navigationBars["Senders"], 20)
        let filed = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Filed as '")).firstMatch
        var swipes = 0
        while !filed.exists && swipes < 12 { app.swipeUp(); swipes += 1 }
        wait(filed, 30)
        XCTAssertTrue(filed.label.contains("%"), "the percent the model gave: \(filed.label)")
        XCTAssertTrue(app.staticTexts["Not sure which category"].exists)
        // What VoiceOver reads: the row is one element, so its label must carry the same facts.
        let rows = app.descendants(matching: .any).matching(identifier: "senderRow")
        let filedRow = rows.matching(NSPredicate(format: "label CONTAINS 'Filed as '")).firstMatch
        XCTAssertTrue(filedRow.exists, "a sender row says Filed as")
        XCTAssertTrue(filedRow.label.range(of: #"Filed as .+, \d+ percent\."#, options: .regularExpression) != nil, filedRow.label)
        XCTAssertTrue(rows.matching(NSPredicate(format: "label CONTAINS 'Not sure which category.'")).firstMatch.exists,
                      "a sender row says Not sure which category")
        snap("senders-filed-as")
    }

    func testSweepShowsTheNotSureNote() {
        app.tabBars.buttons["Sweep"].tap()
        wait(app.navigationBars["Sweep"], 20)
        wait(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Archive'")).firstMatch, 90)
        let note = element("sweepNotSureNote")
        scrollTo(note)
        wait(note, 20)
        XCTAssertTrue(note.label.contains("Not sure"))
        XCTAssertTrue(note.label.contains("stay in your inbox"))
        snap("sweep-not-sure-note")
    }
}

final class GrokboxiOSResortFailureUITests: XCTestCase {
    /// The reader reports itself unavailable, so sorting again has to say so and change nothing.
    func testSortAgainFailsCleanlyWhenTheModelDoesNotAnswer() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--reset", "--demo", "--stub-model-offline", "--section", "settings"] + GrokboxiOSUITests.displayArguments
        app.launch()

        func scrollTo(_ element: XCUIElement) {
            var swipes = 0
            while !(element.exists && element.isHittable) && swipes < 14 { app.swipeUp(); swipes += 1 }
        }

        let starter = app.buttons["Add Finance"]
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 60))
        scrollTo(starter)
        starter.tap()
        let sort = app.descendants(matching: .any).matching(identifier: "sortAgain").firstMatch
        scrollTo(sort)
        sort.tap()

        // The screen scrolls to the banner by itself, so the person who pressed the button sees it.
        let title = app.staticTexts["Couldn't sort senders again"]
        XCTAssertTrue(title.waitForExistence(timeout: 30))
        XCTAssertTrue(title.isHittable, "the banner is on screen, not above it")
        XCTAssertTrue(app.staticTexts["The model on this iPhone didn't answer. Nothing was changed."].exists
                      || app.staticTexts["The model on this iPad didn't answer. Nothing was changed."].exists)
        XCTAssertTrue(app.buttons["Try again"].exists)
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "settings-resort-failed"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

private extension XCUIElement {
    /// Replaces the text of a text field the way a person would: delete what is there, then type.
    func clearAndType(_ text: String) {
        tap()
        let current = (value as? String) ?? ""
        typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count))
        typeText(text)
    }
}
