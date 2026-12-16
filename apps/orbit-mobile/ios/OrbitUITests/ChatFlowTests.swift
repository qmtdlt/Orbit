import XCTest

final class ChatFlowTests: XCTestCase {
    func testSpeechSettingsPersistOnRelaunch() throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("Speech settings persistence uses an empty simulator.")
        #else
        let app = XCUIApplication()
        app.launch()
        func openSpeechSettings() {
            app.tabBars.buttons["设置"].tap()
            app.buttons["语音朗读"].tap()
        }
        openSpeechSettings()
        try XCTSkipIf(app.buttons["微软语音"].isSelected, "Simulator already has speech preferences.")
        app.buttons["微软语音"].tap()
        let region = app.textFields["speech-region"]
        let key = app.secureTextFields["speech-key"]
        func empty(_ field: XCUIElement) -> Bool {
            let value = field.value as? String
            return value == nil || value == "" || value == field.placeholderValue
        }
        try XCTSkipUnless(empty(region) && empty(key),
                          "Simulator already has speech credentials.")
        let save = app.buttons["保存"]
        save.tap()
        XCTAssertTrue(app.staticTexts["请输入 Azure 资源的区域标识，例如 eastasia。"].exists)
        region.tap()
        region.typeText("eastasia")
        key.tap()
        key.typeText("fixture")
        save.tap()
        XCTAssertTrue(app.buttons["语音朗读"].waitForExistence(timeout: 3))
        app.terminate()
        app.launch()
        openSpeechSettings()
        XCTAssertEqual(region.value as? String, "eastasia")
        XCTAssertTrue(app.buttons["试听音色"].isEnabled)
        XCTAssertEqual(app.buttons["音色"].value as? String, "晓晓")
        region.tap()
        region.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 7))
        key.tap()
        key.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 7))
        app.buttons["系统语音"].tap()
        save.tap()
        #endif
    }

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
        let cards = app.staticTexts.matching(identifier: "device-name")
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
        XCTAssertTrue(app.buttons["添加项目"].exists)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.staticTexts["device-name"].firstMatch.press(forDuration: 1)
        app.buttons["断开这台电脑"].tap()
        app.buttons["断开连接"].tap()
    }

    private func checkTranscriptBottom(in app: XCUIApplication, lastMessage: XCUIElement) {
        let transcript = app.scrollViews["chat-transcript"]
        let latest = app.buttons["回到最新消息"]
        XCTAssertTrue(lastMessage.isHittable)
        let bottomY = lastMessage.frame.midY
        func isAtBottom() -> Bool {
            !latest.exists && lastMessage.exists && lastMessage.isHittable && abs(lastMessage.frame.midY - bottomY) <= 4
        }
        for _ in 0..<2 {
            transcript.swipeDown()
            XCTAssertTrue(latest.waitForExistence(timeout: 5))
            transcript.swipeUp(velocity: .fast)
            let reached = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in isAtBottom() }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [reached], timeout: 5), .completed)
            // A lazy row can still exist after it has jumped out of the viewport.
            let jumped = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in !isAtBottom() }, object: nil)
            jumped.isInverted = true
            XCTAssertEqual(XCTWaiter.wait(for: [jumped], timeout: 1.5), .completed)
        }
        transcript.swipeDown(velocity: .slow)
        XCTAssertTrue(latest.waitForExistence(timeout: 5))
        latest.tap()
        XCTAssertTrue(isAtBottom())
    }

    private func selectPhotos(_ count: Int, in app: XCUIApplication) {
        app.buttons["添加图片"].tap()
        app.buttons["从照片选择"].tap()
        let photos = app.images.matching(identifier: "PXGGridLayout-Info")
        XCTAssertTrue(photos.element(boundBy: count - 1).waitForExistence(timeout: 15))
        for i in 0..<count {
            let frame = photos.element(boundBy: i).frame
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: frame.midX, dy: frame.midY)).tap()
        }
        let confirm = app.buttons["Add"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        let frame = confirm.frame
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.midX, dy: frame.midY)).tap()
        XCTAssertTrue(app.buttons.matching(identifier: "移除图片").element(boundBy: count - 1).waitForExistence(timeout: 10))
    }

    // Set TEST_RUNNER_ORBIT_UI_INVITE to an invitation from the isolated
    // Core test host. That host auto-approves only its own test device.
    func testChatFlow() throws {
        guard let invite = ProcessInfo.processInfo.environment["ORBIT_UI_INVITE"] else { throw XCTSkip("Run the isolated Core UI fixture to exercise a paired conversation.") }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        pair(invite, in: app)
        let card = app.staticTexts["device-name"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 15))
        XCTAssertTrue(card.label.contains("macOS"))
        app.buttons["device-agent-Codex"].firstMatch.tap()
        XCTAssertTrue(app.buttons["project-row"].firstMatch.waitForExistence(timeout: 15))
        let project = app.buttons["project-row"].firstMatch
        let conversation = app.buttons["session-row"].firstMatch
        project.tap()
        XCTAssertTrue(conversation.waitForExistence(timeout: 10))
        project.tap()
        XCTAssertFalse(conversation.exists)
        project.tap()
        conversation.tap()
        XCTAssertTrue(app.staticTexts["历史消息"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.descendants(matching: .any)["compose"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["接着问"].exists)
        let generated = app.buttons["查看聊天图片"].firstMatch
        XCTAssertTrue(generated.waitForExistence(timeout: 10))
        generated.tap()
        XCTAssertTrue(app.buttons["完成"].waitForExistence(timeout: 5))
        app.buttons["完成"].tap()
        let gameLink = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "打开小游戏")).firstMatch
        XCTAssertTrue(gameLink.waitForExistence(timeout: 5))
        checkTranscriptBottom(in: app, lastMessage: gameLink)
        gameLink.tap()
        let startGame = app.webViews.buttons["Start game"]
        XCTAssertTrue(startGame.waitForExistence(timeout: 10))
        startGame.tap()
        XCTAssertTrue(app.webViews.buttons["Game running"].exists)
        app.buttons["完成"].tap()
        app.tabBars.buttons["设备管理"].tap()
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
        let addImage = app.buttons["添加图片"]
        let send = app.buttons["发送"]
        XCTAssertLessThanOrEqual(input.frame.maxY, addImage.frame.minY + 1)
        XCTAssertEqual(addImage.frame.midY, send.frame.midY, accuracy: 1)
        XCTAssertLessThan(addImage.frame.midX, settings.frame.midX)
        let speed = app.buttons["调整速度"]
        XCTAssertLessThan(settings.frame.midX, speed.frame.midX)
        XCTAssertLessThan(speed.frame.midX, send.frame.midX)
        let composer = XCTAttachment(screenshot: app.screenshot())
        composer.name = "Orbit Composer"
        composer.lifetime = .keepAlways
        add(composer)
        XCTAssertFalse(send.isEnabled)
        input.typeText("Stop this reply")
        send.tap()
        let firstReply = app.scrollViews.staticTexts["实时回复已开始"]
        XCTAssertTrue(firstReply.waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["正在回复…"].exists)
        let firstQuestion = app.scrollViews.staticTexts.matching(identifier: "Stop this reply")
        XCTAssertEqual(firstQuestion.count, 1)
        XCTAssertLessThan(firstQuestion.element.frame.midY, firstReply.frame.midY)
        let queueRows = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "queue-row-"))
        XCTAssertFalse(queueRows.firstMatch.exists)
        let stop = app.buttons["停止回复"]
        XCTAssertTrue(stop.waitForExistence(timeout: 10))
        stop.tap()
        XCTAssertTrue(app.staticTexts["已停止测试回复"].waitForExistence(timeout: 10))
        let progress = app.scrollViews.descendants(matching: .any).matching(identifier: "chat-progress").firstMatch
        XCTAssertTrue(progress.waitForExistence(timeout: 5))
        XCTAssertTrue(progress.label.hasPrefix("已停止"))
        XCTAssertEqual(firstQuestion.count, 1)
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        XCTAssertFalse(send.isEnabled)
        let chatTab = app.tabBars.buttons["对话"]
        XCTAssertTrue(chatTab.waitForExistence(timeout: 5))
        XCTAssertLessThan(send.frame.maxY, chatTab.frame.minY)
        selectPhotos(1, in: app)
        let draftImage = app.buttons["预览待发送图片"]
        let removeImage = app.buttons["移除图片"]
        XCTAssertTrue(draftImage.exists)
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        XCTAssertFalse(chatTab.isHittable)
        XCTAssertGreaterThan(draftImage.frame.minY, app.navigationBars.firstMatch.frame.maxY)
        let keyboardGap = keyboard.frame.minY - send.frame.maxY
        XCTAssertGreaterThanOrEqual(keyboardGap, -1)
        XCTAssertLessThan(keyboardGap, 24)
        XCTAssertTrue(send.isEnabled)
        XCTAssertLessThanOrEqual(draftImage.frame.maxY, input.frame.minY)
        XCTAssertEqual(draftImage.frame.maxX, removeImage.frame.maxX, accuracy: 1)
        XCTAssertEqual(draftImage.frame.minY, removeImage.frame.minY, accuracy: 1)
        // A retained accessibility element alone doesn't prove the transcript
        // stayed on screen as the keyboard and attachment tray took up space.
        let stoppedReply = app.scrollViews.staticTexts["已停止测试回复"]
        XCTAssertTrue(stoppedReply.isHittable)
        app.scrollViews["chat-transcript"].coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5)).tap()
        let hidden = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: keyboard)
        XCTAssertEqual(XCTWaiter.wait(for: [hidden], timeout: 5), .completed)
        XCTAssertTrue(stoppedReply.isHittable)
        XCTAssertFalse(app.buttons["回到最新消息"].exists)
        app.buttons["更多操作"].tap()
        app.buttons["重新显示消息"].tap()
        XCTAssertTrue(stoppedReply.waitForExistence(timeout: 5))
        XCTAssertTrue(stoppedReply.isHittable)
        XCTAssertTrue(draftImage.exists)
        input.tap()
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        XCTAssertTrue(stoppedReply.isHittable)
        let attached = XCTAttachment(screenshot: app.screenshot())
        attached.name = "Orbit Draft Attachment"
        attached.lifetime = .keepAlways
        add(attached)
        input.typeText("Hello Orbit")
        draftImage.tap()
        let closePreview = app.buttons["完成"]
        XCTAssertTrue(closePreview.waitForExistence(timeout: 5))
        closePreview.tap()
        XCTAssertTrue(draftImage.waitForExistence(timeout: 5))
        XCTAssertEqual(input.value as? String, "Hello Orbit")
        removeImage.tap()
        XCTAssertFalse(draftImage.exists)
        XCTAssertEqual(input.value as? String, "Hello Orbit")
        app.buttons["发送"].tap()
        XCTAssertTrue(app.scrollViews.staticTexts["Hello Orbit"].waitForExistence(timeout: 10))
        let summary = app.scrollViews.buttons["tool-activity-summary"]
        let runningStep = app.scrollViews.buttons["tool-activity-step-files"]
        let finishedStep = app.scrollViews.buttons["tool-activity-step-status"]
        XCTAssertTrue(runningStep.waitForExistence(timeout: 5))
        let statusDone = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", "已运行 git status --short --branch"), object: finishedStep)
        XCTAssertEqual(XCTWaiter.wait(for: [statusDone], timeout: 5), .completed)
        XCTAssertFalse(firstReply.exists)
        XCTAssertFalse(summary.exists)
        XCTAssertTrue(runningStep.label.hasPrefix("正在运行 git diff --name-only"))
        XCTAssertLessThan(finishedStep.frame.midY, runningStep.frame.midY)
        runningStep.tap()
        XCTAssertEqual(runningStep.value as? String, "已展开")
        let activities = XCTAttachment(screenshot: app.screenshot())
        activities.name = "Orbit Tool Activity"
        activities.lifetime = .keepAlways
        add(activities)
        runningStep.tap()
        XCTAssertEqual(runningStep.value as? String, "已折叠")
        XCTAssertFalse(app.buttons["立即插队"].exists)
        XCTAssertFalse(app.staticTexts["发送键将加入队列"].exists)
        input.tap()
        input.typeText("Immediate follow-up")
        XCTAssertTrue(runningStep.label.hasPrefix("正在运行 git diff"))
        XCTAssertTrue(app.staticTexts["补充当前任务"].exists)
        send.tap()
        XCTAssertTrue(app.staticTexts["已收到即时补充"].waitForExistence(timeout: 15))
        XCTAssertTrue(progress.waitForExistence(timeout: 5))
        XCTAssertTrue(progress.label.hasPrefix("正在思考"))
        XCTAssertTrue(runningStep.label.hasPrefix("已运行 git diff"))

        func queueDraft(_ text: String) -> XCUIElement {
            send.press(forDuration: 0.8)
            app.buttons["排队发送"].tap()
            if keyboard.exists {
                app.scrollViews["chat-transcript"].coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5)).tap()
            }
            let row = queueRows.containing(NSPredicate(format: "label == %@", text)).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 10))
            XCTAssertTrue(input.waitForExistence(timeout: 5))
            return row
        }
        input.tap()
        input.typeText("Next task")
        let nextTask = queueDraft("Next task")
        input.tap()
        input.typeText("Remove me")
        let discarded = queueDraft("Remove me")
        discarded.buttons["删除排队消息"].tap()
        let removed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: discarded)
        XCTAssertEqual(XCTWaiter.wait(for: [removed], timeout: 5), .completed)
        XCTAssertTrue(nextTask.exists)

        selectPhotos(2, in: app)
        input.tap()
        input.typeText("Use screenshot")
        let imageRow = queueDraft("Use screenshot")
        XCTAssertLessThan(nextTask.frame.midY, imageRow.frame.midY)
        XCTAssertLessThanOrEqual(imageRow.frame.maxY, input.frame.minY)
        let queued = XCTAttachment(screenshot: app.screenshot())
        queued.name = "Orbit Queue"
        queued.lifetime = .keepAlways
        add(queued)
        imageRow.buttons["编辑排队消息"].tap()
        let restored = app.buttons.matching(identifier: "预览待发送图片")
        XCTAssertTrue(restored.element(boundBy: 1).waitForExistence(timeout: 10))
        XCTAssertEqual(restored.count, 2)
        XCTAssertEqual(input.value as? String, "Use screenshot")
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        XCTAssertFalse(imageRow.exists)
        XCTAssertTrue(nextTask.exists)

        let edited = queueDraft("Use screenshot")
        edited.buttons["引导"].tap()
        XCTAssertTrue(app.staticTexts["来自实时通道的回复"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["队列任务已完成"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.staticTexts["Remove me"].exists)
        XCTAssertFalse(firstReply.exists)
        XCTAssertTrue(send.waitForExistence(timeout: 10))
        XCTAssertFalse(stop.exists)
        XCTAssertTrue(progress.waitForExistence(timeout: 5))
        XCTAssertTrue(progress.label.hasPrefix("已完成"))
        XCTAssertFalse(summary.exists)
        let thumbnail = app.buttons["查看聊天图片"].firstMatch
        XCTAssertTrue(thumbnail.waitForExistence(timeout: 10))
        let caption = app.scrollViews.staticTexts["Use screenshot"]
        if !caption.isHittable { app.scrollViews["chat-transcript"].swipeDown() }
        XCTAssertTrue(caption.waitForExistence(timeout: 10))
        XCTAssertLessThan(thumbnail.frame.maxY, caption.frame.minY)
        XCTAssertEqual(thumbnail.frame.maxX, caption.frame.maxX, accuracy: 16)
        let preview = XCTAttachment(screenshot: app.screenshot())
        preview.name = "Orbit Chat"
        preview.lifetime = .keepAlways
        add(preview)
        for _ in 0..<3 where !thumbnail.isHittable {
            app.scrollViews["chat-transcript"].swipeDown()
        }
        XCTAssertTrue(thumbnail.isHittable)
        thumbnail.tap()
        XCTAssertTrue(app.buttons["完成"].waitForExistence(timeout: 5))
        app.buttons["完成"].tap()
        app.buttons["更多操作"].tap()
        XCTAssertTrue(app.buttons["重新显示消息"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["交还电脑"].exists)
        app.buttons["重新显示消息"].tap()
        app.buttons["关闭对话"].tap()
        XCTAssertTrue(app.buttons["device-agent-Codex"].firstMatch.waitForExistence(timeout: 10))
        app.terminate()
        app.launch()
        app.tabBars.buttons["对话"].tap()
        XCTAssertFalse(app.buttons["关闭对话"].exists)
        app.tabBars.buttons["设备管理"].tap()
        let recent = app.buttons["recent-conversation"].firstMatch
        XCTAssertTrue(recent.waitForExistence(timeout: 15))
        recent.tap()
        XCTAssertTrue(app.staticTexts["来自实时通道的回复"].waitForExistence(timeout: 10))
        XCTAssertTrue(XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "count == 3"), object: app.buttons.matching(identifier: "查看聊天图片"))], timeout: 10) == .completed)
        // The navigation title can also contain the first question. Count only messages.
        let original = app.scrollViews.staticTexts.matching(identifier: "Hello Orbit")
        if original.count == 0 { app.scrollViews["chat-transcript"].swipeDown() }
        XCTAssertEqual(original.count, 1)
        app.terminate()
        app.launch()
        app.buttons["device-agent-Codex"].firstMatch.tap()
        returnToPairing(app)
    }

    private func openFixtureChat(_ invite: String) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        // A failed test may have left its device paired. Open this test's host.
        let agents = app.buttons.matching(identifier: "device-agent-Codex")
        let index = agents.count
        pair(invite, in: app)
        let agent = agents.element(boundBy: index)
        XCTAssertTrue(agent.waitForExistence(timeout: 10))
        agent.tap()
        let project = app.buttons["project-row"].firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 10))
        project.tap()
        let session = app.buttons["session-row"].firstMatch
        XCTAssertTrue(session.waitForExistence(timeout: 10))
        session.tap()
        XCTAssertTrue(app.descendants(matching: .any)["compose"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["接着问"].exists)
        return app
    }

    // These fixtures start an active turn only when a writer opens. Visiting
    // settings requests the live state without introducing an extra prompt.
    private func openLiveSettings(in app: XCUIApplication) {
        let settings = app.buttons["会话设置"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        settings.tap()
        let done = app.buttons["完成"]
        XCTAssertTrue(done.waitForExistence(timeout: 10))
        done.tap()
    }

    private func captureTranscript(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testShortTranscriptHidesLatestAfterKeyboardResize() throws {
        guard let invite = ProcessInfo.processInfo.environment["ORBIT_EDGE_INVITE"] else {
            throw XCTSkip("Run the isolated Core short transcript fixture.")
        }
        let app = openFixtureChat(invite)
        openLiveSettings(in: app)
        let transcript = app.scrollViews["chat-transcript"]
        let image = transcript.buttons["查看聊天图片"].firstMatch
        let reply = transcript.staticTexts["我来检查图片和执行记录。"]
        let tool = transcript.buttons["tool-activity-step-status"]
        let latest = app.buttons["回到最新消息"]
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(image.waitForExistence(timeout: 10))
        XCTAssertTrue(tool.waitForExistence(timeout: 10))

        func checkBottom(_ name: String, keyboardShown: Bool) {
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                keyboard.exists == keyboardShown && reply.isHittable && tool.isHittable
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 5), .completed)
            captureTranscript(app, name)
            if !keyboardShown {
                XCTAssertTrue(image.isHittable)
                XCTAssertLessThan(tool.frame.maxY - image.frame.minY, transcript.frame.height)
            }
            XCTAssertFalse(latest.exists)
            XCTAssertFalse(latest.waitForExistence(timeout: 1))
        }

        transcript.swipeUp(velocity: .fast)
        checkBottom("Short conversation at bottom without arrow", keyboardShown: false)
        app.descendants(matching: .any)["compose"].firstMatch.tap()
        checkBottom("Short conversation with keyboard without arrow", keyboardShown: true)
        transcript.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5)).tap()
        checkBottom("Short conversation after keyboard dismissal without arrow", keyboardShown: false)
        app.buttons["设备管理"].tap()
        returnToPairing(app)
    }

    func testFirstJumpToLatestFromLongUserBubble() throws {
        guard let invite = ProcessInfo.processInfo.environment["ORBIT_SCROLL_INVITE"] else {
            throw XCTSkip("Run the isolated Core scrolling fixture.")
        }
        let app = openFixtureChat(invite)
        let input = app.descendants(matching: .any)["compose"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        let keyboard = app.keyboards.firstMatch
        let transcript = app.scrollViews["chat-transcript"]
        let latest = app.buttons["回到最新消息"]
        let tail = transcript.staticTexts["这是最末尾的回复。"]
        let question = transcript.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "超长提问")).firstMatch
        XCTAssertTrue(tail.waitForExistence(timeout: 10))
        let status = transcript.descendants(matching: .any)["chat-progress"].firstMatch
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            !status.exists && tail.isHittable && !latest.exists
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 5), .completed)
        let bottomGap = transcript.frame.maxY - tail.frame.maxY
        func tailVisible() -> Bool {
            !latest.exists && tail.exists && tail.isHittable &&
            transcript.frame.contains(CGPoint(x: tail.frame.midX, y: tail.frame.midY))
        }
        func settled() -> Bool {
            tailVisible() && abs(transcript.frame.maxY - tail.frame.maxY - bottomGap) <= 4
        }
        // The first tap must work before any fling to the bottom or manual correction.
        for attempt in 0..<2 {
            for _ in 0..<3 { transcript.swipeDown(velocity: .slow) }
            XCTAssertTrue(latest.waitForExistence(timeout: 5))
            XCTAssertTrue(question.exists && question.frame.intersects(transcript.frame))
            XCTAssertFalse(tail.exists && tail.isHittable)
            XCTAssertFalse(keyboard.exists)
            latest.tap()
            let reached = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in settled() }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [reached], timeout: 2), .completed)
            if attempt == 1 {
                let rebound = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in !settled() }, object: nil)
                rebound.isInverted = true
                XCTAssertEqual(XCTWaiter.wait(for: [rebound], timeout: 1.5), .completed)
            }
            // Focus immediately on the first pass. Waiting for a settled keyboard
            // before checking the last reply misses a short blank viewport.
            input.tap()
            XCTAssertTrue(tailVisible())
            let lost = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in !tailVisible() }, object: nil)
            lost.isInverted = true
            XCTAssertEqual(XCTWaiter.wait(for: [lost], timeout: 1.5), .completed)
            XCTAssertTrue(keyboard.exists && settled())
            transcript.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5)).tap()
            let restored = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                !keyboard.exists && settled()
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 5), .completed)
        }
        transcript.swipeDown(velocity: .slow)
        XCTAssertTrue(latest.waitForExistence(timeout: 5))
        captureTranscript(app, "Long conversation reading history with arrow")
        transcript.swipeUp(velocity: .fast)
        let bottom = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in settled() }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [bottom], timeout: 5), .completed)
        captureTranscript(app, "Long conversation after manual return without arrow")
        XCTAssertFalse(latest.waitForExistence(timeout: 1))
        XCTAssertTrue(settled())
        app.buttons["设备管理"].tap()
        returnToPairing(app)
    }

    func testTranscriptStaysVisibleDuringUnattendedStreaming() throws {
        guard let invite = ProcessInfo.processInfo.environment["ORBIT_PASSIVE_INVITE"] else {
            throw XCTSkip("Run the isolated Core streaming fixture.")
        }
        let app = openFixtureChat(invite)
        let input = app.descendants(matching: .any)["compose"].firstMatch
        let transcript = app.scrollViews["chat-transcript"]
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        input.tap()
        input.typeText("Observe")
        transcript.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5)).tap()
        let hidden = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.keyboards.firstMatch)
        XCTAssertEqual(XCTWaiter.wait(for: [hidden], timeout: 5), .completed)
        let answers = transcript.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "持续输出"))
        let answer = answers.firstMatch
        let steps = transcript.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "tool-activity-step-"))
        let tool = steps.matching(NSPredicate(format: "label BEGINSWITH %@", "正在运行")).firstMatch
        app.buttons["发送"].tap()

        // No gestures until the history-only suffix replaces the live preview.
        XCTAssertTrue(answer.waitForExistence(timeout: 10))
        let viewport = transcript.frame
        func visible() -> Bool {
            // This fixture appends ten tools to the same reply. The bottom
            // follows the last tool until the result replaces the live rows.
            if let last = steps.allElementsBoundByIndex.last, last.exists {
                return last.isHittable && (0...180).contains(viewport.maxY - last.frame.maxY)
            }
            guard answer.exists, answer.isHittable else { return false }
            let frame = answer.frame
            let gap = viewport.maxY - frame.maxY
            return abs(frame.minX - viewport.minX - 21) < 3 && (0...180).contains(gap)
        }
        var previews = Set<String>()
        var sawTool = false
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            XCTAssertTrue(visible(), "The latest activity left the bottom of the transcript.")
            let label = answer.label
            if label.hasSuffix("历史已同步") { break }
            previews.insert(label)
            if tool.exists && tool.isHittable && tool.label.hasPrefix("正在运行") { sawTool = true }
        }
        XCTAssertTrue(sawTool)
        XCTAssertGreaterThanOrEqual(previews.count, 2)
        XCTAssertTrue(answer.label.hasSuffix("历史已同步"))
        XCTAssertEqual(answers.count, 1)
        let summary = transcript.buttons["tool-activity-summary"]
        XCTAssertTrue(summary.waitForExistence(timeout: 5))
        XCTAssertTrue(summary.label.contains("10 项操作"))
        XCTAssertEqual(steps.count, 0)
        XCTAssertFalse(app.buttons["回到最新消息"].exists)
        let lost = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in !visible() }, object: nil)
        lost.isInverted = true
        XCTAssertEqual(XCTWaiter.wait(for: [lost], timeout: 1.5), .completed)
        app.buttons["设备管理"].tap()
        returnToPairing(app)
    }

    func testDraftSurvivesSlowAcknowledgementAndRetry() throws {
        guard let invite = ProcessInfo.processInfo.environment["ORBIT_SEND_INVITE"] else {
            throw XCTSkip("Run the isolated Core delivery fixture.")
        }
        let app = openFixtureChat(invite)
        let input = app.descendants(matching: .any)["compose"].firstMatch
        let transcript = app.scrollViews["chat-transcript"]
        let send = app.buttons["发送"]
        let sending = app.buttons["正在发送"]
        let retry = app.buttons["重试同一条"]
        XCTAssertTrue(input.waitForExistence(timeout: 10))
        input.tap()
        input.typeText("First")

        func startNextDraft(_ value: String) {
            send.tap()
            XCTAssertTrue(sending.waitForExistence(timeout: 2))
            XCTAssertFalse(sending.isEnabled)
            XCTAssertTrue(input.isHittable && app.keyboards.firstMatch.exists)
            input.typeText(value)
            XCTAssertEqual(input.value as? String, value)
            XCTAssertTrue(sending.exists)
        }
        func checkConfirmed(_ original: String, draft: String) {
            let last = transcript.staticTexts["已收到 " + original]
            let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                send.exists && send.isEnabled && !retry.exists && last.exists && last.isHittable &&
                abs(last.frame.minX - transcript.frame.minX - 21) < 3 &&
                transcript.frame.maxY - last.frame.maxY < 180
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 15), .completed)
            XCTAssertEqual(input.value as? String, draft)
            XCTAssertTrue(input.isHittable)
            XCTAssertEqual(transcript.staticTexts.matching(identifier: original).count, 1)
        }

        startNextDraft("Second")
        checkConfirmed("First", draft: "Second")
        startNextDraft("Third")
        XCTAssertTrue(retry.waitForExistence(timeout: 10))
        XCTAssertEqual(input.value as? String, "Third")
        XCTAssertFalse(send.isEnabled)
        retry.tap()
        checkConfirmed("Second", draft: "Third")
        transcript.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["设备管理"].waitForExistence(timeout: 5))
        checkConfirmed("Second", draft: "Third")
        app.buttons["设备管理"].tap()
        returnToPairing(app)
    }

    func testLongReplyWithTwoQueuedMessagesAcrossKeyboardResizes() throws {
        guard let invite = ProcessInfo.processInfo.environment["ORBIT_KEYBOARD_INVITE"] else {
            throw XCTSkip("Run the isolated Core keyboard fixture.")
        }
        let app = openFixtureChat(invite)
        openLiveSettings(in: app)

        let input = app.descendants(matching: .any)["compose"].firstMatch
        let keyboard = app.keyboards.firstMatch
        let transcript = app.scrollViews["chat-transcript"]
        let tail = transcript.staticTexts["长消息最后一行"]
        let queue = app.scrollViews["chat-queue"]
        XCTAssertTrue(app.buttons["停止回复"].waitForExistence(timeout: 10))
        XCTAssertTrue(tail.waitForExistence(timeout: 5))
        // Commands are queued independently of the simulator's default send mode.
        for command in ["/status", "/plan"] {
            input.tap()
            input.typeText(command)
            app.buttons["发送"].tap()
            XCTAssertTrue(queue.staticTexts[command].waitForExistence(timeout: 10))
        }
        transcript.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5)).tap()
        let hidden = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: keyboard)
        XCTAssertEqual(XCTWaiter.wait(for: [hidden], timeout: 5), .completed)
        let rows = queue.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "queue-row-"))
        XCTAssertEqual(rows.count, 2)
        let twoRows = queue.frame.height

        func checkVisible(keyboardShown: Bool) {
            let settled = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                keyboard.exists == keyboardShown && !app.buttons["回到最新消息"].exists &&
                tail.exists && tail.isHittable &&
                transcript.frame.contains(CGPoint(x: tail.frame.midX, y: tail.frame.midY)) &&
                tail.frame.maxY <= queue.frame.minY + 1 &&
                (keyboardShown ? queue.frame.height < twoRows : abs(queue.frame.height - twoRows) < 1)
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [settled], timeout: 5), .completed)
            let lost = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                !tail.exists || !tail.isHittable || !transcript.frame.intersects(tail.frame)
            }, object: nil)
            lost.isInverted = true
            XCTAssertEqual(XCTWaiter.wait(for: [lost], timeout: 0.8), .completed)
        }

        checkVisible(keyboardShown: false)
        for _ in 0..<3 {
            input.tap()
            checkVisible(keyboardShown: true)
            transcript.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.5)).tap()
            checkVisible(keyboardShown: false)
            XCTAssertEqual(rows.count, 2)
        }
        app.buttons["设备管理"].tap()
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

        let cards = app.staticTexts.matching(identifier: "device-name")
        XCTAssertEqual(cards.count, 2)
        XCTAssertTrue(cards.element(boundBy: 0).label.contains("Windows"))
        XCTAssertTrue(cards.element(boundBy: 1).label.contains("Linux"))
        let recentProjects = app.buttons.matching(identifier: "recent-project")
        let recentChats = app.buttons.matching(identifier: "recent-conversation")
        XCTAssertTrue(recentProjects.firstMatch.waitForExistence(timeout: 15))
        XCTAssertTrue(recentChats.firstMatch.exists)
        let grid = XCTAttachment(screenshot: app.screenshot())
        grid.name = "Orbit Devices"
        grid.lifetime = .keepAlways
        add(grid)

        app.tabBars.buttons["对话"].tap()
        XCTAssertFalse(app.buttons["conversation-row"].exists)
        XCTAssertFalse(app.buttons["关闭对话"].exists)
        app.tabBars.buttons["设备管理"].tap()
        for host in ["Linux 开发机", "Studio PC"] {
            app.buttons.matching(identifier: "device-agent-Codex").matching(NSPredicate(format: "label CONTAINS %@", host)).firstMatch.tap()
            app.buttons["project-row"].firstMatch.tap()
            app.buttons["session-row"].firstMatch.tap()
            XCTAssertTrue(app.staticTexts[host + " 上的消息"].waitForExistence(timeout: 10))
            let chatTab = app.tabBars.buttons["对话"]
            XCTAssertTrue(chatTab.isSelected)
            app.scrollViews["chat-transcript"].swipeRight()
            XCTAssertTrue(chatTab.isSelected)
            let devicesTab = app.tabBars.buttons["设备管理"]
            devicesTab.tap()
            XCTAssertTrue(app.buttons["session-row"].firstMatch.waitForExistence(timeout: 5))
            XCTAssertTrue(devicesTab.isSelected)
            chatTab.tap()
            XCTAssertTrue(app.staticTexts[host + " 上的消息"].waitForExistence(timeout: 5))
            devicesTab.tap()
            XCTAssertTrue(app.buttons["project-row"].firstMatch.waitForExistence(timeout: 5))
            devicesTab.tap()
            XCTAssertTrue(cards.firstMatch.waitForExistence(timeout: 5))
        }

        app.terminate()
        app.launch()
        let latestHost = NSPredicate(format: "label CONTAINS %@", "Studio PC")
        XCTAssertTrue(recentChats.matching(latestHost).firstMatch.waitForExistence(timeout: 15))
        XCTAssertEqual(recentChats.count, 1)
        XCTAssertEqual(recentProjects.count, 1)
        XCTAssertTrue(recentProjects.firstMatch.label.contains("Studio PC"))
        let recents = XCTAttachment(screenshot: app.screenshot())
        recents.name = "最近项目和对话"
        recents.lifetime = .keepAlways
        add(recents)
        recentChats.firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Studio PC 上的消息"].waitForExistence(timeout: 10))
        app.tabBars.buttons["设备管理"].tap()
        XCTAssertTrue(recentProjects.firstMatch.label.contains("Studio PC"))
        recentProjects.firstMatch.tap()
        XCTAssertTrue(app.buttons["session-row"].firstMatch.waitForExistence(timeout: 10))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.tabBars.buttons["对话"].tap()
        XCTAssertTrue(app.staticTexts["Studio PC 上的消息"].waitForExistence(timeout: 10))
        app.tabBars.buttons["设备管理"].tap()
        app.buttons["device-agent-Codex"].firstMatch.tap()
        returnToPairing(app)
        XCTAssertTrue(cards.element(boundBy: 0).waitForExistence(timeout: 5))
        XCTAssertEqual(cards.count, 1)
        XCTAssertTrue(cards.element(boundBy: 0).label.contains("Linux"))
        XCTAssertTrue(recentChats.firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(recentChats.count, 1)
        XCTAssertEqual(recentProjects.count, 1)
        app.tabBars.buttons["对话"].tap()
        XCTAssertFalse(app.buttons["关闭对话"].exists)
        XCTAssertFalse(app.staticTexts["Studio PC 上的消息"].exists)
        app.tabBars.buttons["设备管理"].tap()
        recentChats.firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Linux 开发机 上的消息"].waitForExistence(timeout: 10))
        app.buttons["关闭对话"].tap()
        XCTAssertFalse(app.buttons["关闭对话"].exists)
        XCTAssertFalse(app.buttons["conversation-row"].exists)
        app.tabBars.buttons["设备管理"].tap()
        app.buttons["device-agent-Codex"].firstMatch.tap()
        returnToPairing(app)
    }
}
