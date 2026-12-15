import XCTest

/// 實際操作 App：三種介面語言各跑一次「收音 → 辨識 → 翻譯 → 逐字稿 → 設定 → 橫式」，並截圖供人工檢查。
/// 需要：模擬器、App 容器內已放好模型、測試音檔（由 scripts/test_simulator.sh 準備，透過環境變數傳入）。
/// - OBS_TEST_AUDIO_DIR：含 zh_cn.wav、zh_tw.wav、en.wav 的資料夾
/// - OBS_SCREENSHOT_DIR：截圖輸出資料夾（可省略，省略時只附在測試結果裡）
final class CaptionFlowUITests: XCTestCase {
    private struct Case {
        let uiLanguage: String
        /// 模擬手機的系統語言清單（決定「跟隨系統」與「譯文：自動」）
        let systemLanguage: String
        let direction: String
        let audio: String
        let settingsTitle: String
        let micStart: String
        let micPause: String
        let copyAll: String
        let copied: String
        /// 辨識出的原文或譯文裡應出現的詞（確認簡繁轉換有作用）
        let expectedText: [String]
        /// 這些字不該出現在字幕裡（另一種簡繁寫法）
        let forbiddenCharacters: String
    }

    private static let cases: [Case] = [
        Case(uiLanguage: "zh-Hans", systemLanguage: "zh-Hans-CN", direction: "zhToEn", audio: "zh_cn.wav", settingsTitle: "设置",
             micStart: "开始收音", micPause: "暂停收音", copyAll: "复制全部", copied: "已复制双语逐字稿",
             expectedText: ["讨论"], forbiddenCharacters: "們個這為說時與來設後還請討論產間"),
        Case(uiLanguage: "zh-Hant", systemLanguage: "zh-Hant-TW", direction: "auto", audio: "zh_tw.wav", settingsTitle: "設定",
             micStart: "開始收音", micPause: "暫停收音", copyAll: "複製全部", copied: "已複製雙語逐字稿",
             expectedText: ["請問"], forbiddenCharacters: "们个这为说时与来设后还请讨论产间"),
        Case(uiLanguage: "en", systemLanguage: "en-US", direction: "enToZh", audio: "en.wav", settingsTitle: "Settings",
             micStart: "Start listening", micPause: "Pause listening", copyAll: "Copy all", copied: "Copied the bilingual transcript",
             expectedText: ["devices"], forbiddenCharacters: "們個這為試會說時與來設備後還")
    ]

    private var screenshotDir: URL?
    private var audioDir: URL!

    override func setUpWithError() throws {
        continueAfterFailure = false
        let env = ProcessInfo.processInfo.environment
        let audio = try XCTUnwrap(env["OBS_TEST_AUDIO_DIR"], "請用 scripts/test_simulator.sh 執行（需要 OBS_TEST_AUDIO_DIR）")
        audioDir = URL(fileURLWithPath: audio)
        if let dir = env["OBS_SCREENSHOT_DIR"], !dir.isEmpty {
            screenshotDir = URL(fileURLWithPath: dir)
            try FileManager.default.createDirectory(at: screenshotDir!, withIntermediateDirectories: true)
        }
        XCUIDevice.shared.orientation = .portrait
    }

    override func tearDown() {
        XCUIDevice.shared.orientation = .portrait
        super.tearDown()
    }

    func testSimplifiedChineseFlow() throws { try runFlow(Self.cases[0]) }
    func testTraditionalChineseFlow() throws { try runFlow(Self.cases[1]) }
    func testEnglishFlow() throws { try runFlow(Self.cases[2]) }

    private func runFlow(_ c: Case) throws {
        let app = XCUIApplication()
        app.launchArguments = [
            "-AppleLanguages", "(\(c.systemLanguage))",
            "-uiLanguage", c.uiLanguage,
            "-chineseScript", "auto",
            "-translationDirection", c.direction,
            "-englishRecognition", "accuracy",
            "-captionSize", "medium",
            "-testAudioFile", audioDir.appendingPathComponent(c.audio).path
        ]
        app.launch()
        let tag = c.uiLanguage

        // 1. 語音模型載好，麥克風可以按
        let mic = app.buttons["micButton"]
        XCTAssertTrue(mic.waitForExistence(timeout: 20))
        XCTAssertTrue(waitUntil(timeout: 60) { mic.isEnabled }, "語音模型沒有載好")
        XCTAssertEqual(mic.label, c.micStart)
        // 翻譯模型也載好（載入中的橫幅消失）再截圖首頁
        XCTAssertTrue(waitUntil(timeout: 120) { !app.activityIndicators.firstMatch.exists }, "翻譯模型沒有載好")
        snapshot("\(tag)-1-ready")

        // 2. 開始收音：音檔以真實速度播完，字幕與譯文出現
        mic.tap()
        XCTAssertTrue(waitUntil(timeout: 5) { mic.label == c.micPause })
        let rows = app.descendants(matching: .any).matching(identifier: "captionRow")
        XCTAssertTrue(waitUntil(timeout: 60) { rows.count >= 1 }, "沒有出現字幕")
        snapshot("\(tag)-2-listening")
        // 等音檔播完、最後一句翻完（草稿消失，且字幕不再變化）
        XCTAssertTrue(waitForStableCaptions(app, rows: rows, timeout: 150), "字幕或翻譯沒有完成")
        snapshot("\(tag)-3-captions")

        let captionText = (0..<rows.count).map { rows.element(boundBy: $0).label }.joined(separator: "\n")
        for word in c.expectedText {
            XCTAssertTrue(captionText.contains(word), "字幕裡找不到「\(word)」：\n\(captionText)")
        }
        let wrongScript = captionText.filter { c.forbiddenCharacters.contains($0) }
        XCTAssertTrue(wrongScript.isEmpty, "字幕混入另一種簡繁寫法：\(wrongScript)\n\(captionText)")

        // 3. 暫停
        mic.tap()
        XCTAssertTrue(waitUntil(timeout: 10) { mic.label == c.micStart })

        // 4. 字級切換
        let sizeButton = app.buttons["captionSizeButton"]
        sizeButton.tap()
        snapshot("\(tag)-4-large-text")
        sizeButton.tap()
        sizeButton.tap()

        // 5. 逐字稿：複製
        let transcript = app.buttons["transcriptMenu"]
        XCTAssertTrue(transcript.isEnabled)
        transcript.tap()
        let copyAll = app.buttons[c.copyAll]
        XCTAssertTrue(waitUntil(timeout: 5) { copyAll.exists && copyAll.isHittable }, "逐字稿選單沒有打開")
        snapshot("\(tag)-5-transcript-menu")
        copyAll.tap()
        // 提示只顯示約 2 秒，而 waitForExistence 第一次檢查就要等 1 秒，所以自己立刻開始輪詢
        let toast = app.staticTexts.matching(NSPredicate(format: "identifier == %@ AND label == %@", "toast", c.copied)).firstMatch
        XCTAssertTrue(waitUntil(timeout: 3) { toast.exists }, "沒有出現「\(c.copied)」提示")

        // 6. 設定頁與語言頁
        app.buttons["settingsButton"].tap()
        XCTAssertTrue(app.navigationBars[c.settingsTitle].waitForExistence(timeout: 5), "設定頁標題不是 \(c.settingsTitle)")
        snapshot("\(tag)-6-settings")
        app.swipeUp()
        snapshot("\(tag)-7-settings-models")
        app.swipeDown()
        app.buttons["appLanguageRow"].tap()
        XCTAssertTrue(app.buttons["language-system"].waitForExistence(timeout: 5))
        snapshot("\(tag)-8-language")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["settingsDone"].tap()

        // 7. 橫式：等設定頁完全關掉再轉，確認真的換成橫式版面（麥克風移到右側欄）才截圖
        XCTAssertTrue(waitUntil(timeout: 5) { !app.navigationBars[c.settingsTitle].exists }, "設定頁沒有關掉")
        XCUIDevice.shared.orientation = .landscapeLeft
        let window = app.windows.firstMatch
        XCTAssertTrue(waitUntil(timeout: 5) {
            let frame = window.frame
            return frame.width > frame.height && mic.frame.midX > frame.width * 0.8
        }, "畫面沒有換成橫式版面")
        sleep(1)
        snapshot("\(tag)-9-landscape")
        XCUIDevice.shared.orientation = .portrait
        sleep(1)
    }

    // MARK: - 工具

    private func waitUntil(timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        return condition()
    }

    /// 草稿列消失、字幕內容連續 6 秒沒變，且沒有「翻譯中」的句子
    private func waitForStableCaptions(_ app: XCUIApplication, rows: XCUIElementQuery, timeout: TimeInterval) -> Bool {
        let draft = app.descendants(matching: .any).matching(identifier: "draftRow")
        var last = ""
        var stableSince = Date()
        return waitUntil(timeout: timeout) {
            let now = (0..<rows.count).map { rows.element(boundBy: $0).label }.joined(separator: "\n")
            if now != last {
                last = now
                stableSince = Date()
            }
            let translating = ["翻译中", "翻譯中", "Translating"].contains { now.contains($0) }
            return draft.count == 0 && !translating && !now.isEmpty && Date().timeIntervalSince(stableSince) > 6
        }
    }

    /// 截整個螢幕：app.screenshot() 在橫式時會把直式的畫面硬塞進橫式畫布，只剩左上角
    private func snapshot(_ name: String) {
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = screenshotDir {
            // 橫式截圖帶著旋轉資訊，pngRepresentation 不會套用；重畫一次轉正再存
            let image = shot.image
            let format = UIGraphicsImageRendererFormat()
            format.scale = image.scale
            let upright = UIGraphicsImageRenderer(size: image.size, format: format).image { _ in image.draw(at: .zero) }
            try? upright.pngData()?.write(to: dir.appendingPathComponent("\(name).png"))
        }
    }
}
