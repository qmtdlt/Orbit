import XCTest

final class ChatFlowTests: XCTestCase {
    func testInvalidInvite() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        app.buttons["add-device"].tap()
        let field = app.textFields["invite"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("http://example.invalid")
        app.buttons["申请配对"].tap()
        XCTAssertTrue(app.staticTexts["请使用电脑生成的完整 HTTPS 配对链接。"].waitForExistence(timeout: 5))
    }

    private func pair(_ invite: String, in app: XCUIApplication) {
        let cards = app.buttons.matching(identifier: "device-card")
        let expected = cards.count + 1
        let add = app.buttons["add-device"]
        add.tap()
        let field = app.textFields["invite"]
        field.tap()
        field.typeText(invite)
        app.buttons["申请配对"].tap()
        let completed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            cards.count == expected && add.isHittable
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [completed], timeout: 15), .completed)
    }

    private func returnToPairing(_ app: XCUIApplication) {
        app.buttons["连接设置"].tap()
        app.buttons["断开这台电脑"].tap()
        app.buttons["断开连接"].tap()
    }

    // Set TEST_RUNNER_ORBIT_UI_INVITE to an invitation from the isolated
    // Core test host. That host auto-approves only its own test device.
    func testChatFlow() throws {
        guard let invite = ProcessInfo.processInfo.environment["ORBIT_UI_INVITE"] else { throw XCTSkip("Run the isolated Core UI fixture to exercise a paired conversation.") }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        pair(invite, in: app)
        let card = app.buttons["device-card"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 15))
        XCTAssertTrue(card.label.contains("macOS"))
        card.tap()
        XCTAssertTrue(app.buttons["project-row"].firstMatch.waitForExistence(timeout: 15))
        app.buttons["project-row"].firstMatch.tap()
        app.buttons["session-row"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["历史消息"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["接着问"].exists)
        let gameLink = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "打开小游戏")).firstMatch
        XCTAssertTrue(gameLink.waitForExistence(timeout: 5))
        gameLink.tap()
        let startGame = app.webViews.buttons["Start game"]
        XCTAssertTrue(startGame.waitForExistence(timeout: 10))
        startGame.tap()
        XCTAssertTrue(app.webViews.buttons["Game running"].exists)
        app.buttons["完成"].tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["新增会话"].tap()
        let settings = app.buttons["会话设置"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        for (label, value) in [("模型", "Orbit Pro"), ("思考程度", "高")] {
            app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch.tap()
            app.buttons[value].tap()
        }
        app.buttons.containing(NSPredicate(format: "label BEGINSWITH %@", "速度")).firstMatch.tap()
        app.buttons["快速"].tap()
        app.buttons["完成"].tap()
        let input = app.descendants(matching: .any)["compose"].firstMatch
        input.tap()
        input.typeText("Hello Orbit")
        app.buttons["发送"].tap()
        XCTAssertTrue(app.staticTexts["正在思考"].waitForExistence(timeout: 10))
        input.tap()
        input.typeText("Next task")
        app.buttons["排队发送"].tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "待发送")).firstMatch.waitForExistence(timeout: 5))
        app.buttons["添加图片"].tap()
        app.buttons["从照片选择"].tap()
        let photo = app.images.matching(identifier: "PXGGridLayout-Info").firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 15))
        // The remote Photos picker exposes the thumbnail's frame but on iOS 26
        // can return no accessibility hit point for the image itself.
        let frame = photo.frame
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.midX, dy: frame.midY)).tap()
        XCTAssertTrue(app.buttons["移除图片"].waitForExistence(timeout: 10))
        input.tap()
        input.typeText("Use screenshot")
        app.buttons["立即插队"].tap()
        XCTAssertTrue(app.staticTexts["来自实时通道的回复"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["队列任务已完成"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["查看聊天图片"].firstMatch.waitForExistence(timeout: 10))
        let preview = XCTAttachment(screenshot: app.screenshot())
        preview.name = "Orbit Chat"
        preview.lifetime = .keepAlways
        add(preview)
        app.buttons["更多操作"].tap()
        XCTAssertTrue(app.buttons["交还电脑"].waitForExistence(timeout: 10))
        let release = app.buttons["交还电脑"]
        XCTAssertTrue(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: release)], timeout: 10) == .completed)
        release.tap()
        XCTAssertTrue(app.buttons["接着问"].waitForExistence(timeout: 10))
        app.terminate()
        app.launch()
        app.tabBars.buttons["对话"].tap()
        app.buttons["conversation-row"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["来自实时通道的回复"].waitForExistence(timeout: 10))
        XCTAssertTrue(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "count == 2"), object: app.buttons.matching(identifier: "查看聊天图片"))], timeout: 10) == .completed)
        // The navigation title can also contain the first question. Count only messages.
        XCTAssertEqual(app.scrollViews.staticTexts.matching(identifier: "Hello Orbit").count, 1)
        app.terminate()
        app.launch()
        app.buttons["device-card"].firstMatch.tap()
        returnToPairing(app)
    }

    func testMultipleDevices() throws {
        let env = ProcessInfo.processInfo.environment
        guard let win = env["ORBIT_WIN_INVITE"], let linux = env["ORBIT_LINUX_INVITE"] else {
            throw XCTSkip("Run the isolated multi-host fixture.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        pair(win, in: app)
        pair(linux, in: app)
        app.terminate()
        app.launch()

        let cards = app.buttons.matching(identifier: "device-card")
        XCTAssertEqual(cards.count, 2)
        XCTAssertTrue(cards.element(boundBy: 0).label.contains("Windows"))
        XCTAssertTrue(cards.element(boundBy: 1).label.contains("Linux"))
        let grid = XCTAttachment(screenshot: app.screenshot())
        grid.name = "Orbit Devices"
        grid.lifetime = .keepAlways
        add(grid)

        app.tabBars.buttons["对话"].tap()
        let rows = app.buttons.matching(identifier: "conversation-row")
        XCTAssertTrue(rows.element(boundBy: 1).waitForExistence(timeout: 15))
        for host in ["Studio PC", "Linux 开发机"] {
            rows.matching(NSPredicate(format: "label CONTAINS %@", host)).firstMatch.tap()
            XCTAssertTrue(app.staticTexts[host + " 上的消息"].waitForExistence(timeout: 10))
            app.navigationBars.buttons.element(boundBy: 0).tap()
        }

        app.tabBars.buttons["设备管理"].tap()
        cards.element(boundBy: 0).tap()
        returnToPairing(app)
        XCTAssertTrue(cards.element(boundBy: 0).waitForExistence(timeout: 5))
        XCTAssertEqual(cards.count, 1)
        XCTAssertTrue(cards.element(boundBy: 0).label.contains("Linux"))
        app.tabBars.buttons["对话"].tap()
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(rows.count, 1)
        app.tabBars.buttons["设备管理"].tap()
        cards.firstMatch.tap()
        returnToPairing(app)
    }
}
