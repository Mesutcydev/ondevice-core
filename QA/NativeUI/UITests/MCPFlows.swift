import XCTest

final class MCPFlows: XCTestCase {
    @MainActor
    private func launch(_ screen: String, extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-screen", screen, "-dark", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"] + extra
        app.launch()
        return app
    }

    @MainActor
    func testSettingsDefaultOffToggleAndAddServer() {
        let app = launch("mcp-settings")
        let toggle = app.switches["mcp.tools.enabled"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        XCTAssertEqual(toggle.value as? String, "0")
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
        XCTAssertEqual(toggle.value as? String, "1")

        let add = app.buttons["mcp.servers.add"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.tap()

        let name = app.textFields["mcp.editor.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Docs")

        let url = app.textFields["mcp.editor.url"]
        url.tap()
        url.typeText("https://mcp.example.com/mcp")

        app.buttons["mcp.editor.save"].tap()
        XCTAssertTrue(app.staticTexts["Docs"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testPairLocalHubViaDeepLinkPayload() {
        let app = launch("mcp-settings")
        let add = app.buttons["mcp.servers.pair"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        add.tap()

        let pairingInput = app.textFields["mcp.editor.pairingInput"]
        XCTAssertTrue(pairingInput.waitForExistence(timeout: 5))
        pairingInput.tap()
        pairingInput.typeText("vzrmcp://pair?url=http%3A%2F%2F127.0.0.1%3A7740%2Fmcp&token=vz-ui-test-001&name=MyMac")

        app.buttons["mcp.editor.pairingParse"].tap()
        app.buttons["mcp.editor.save"].tap()
        XCTAssertTrue(app.staticTexts["MyMac"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testPairRequiresBearerTokenAndAutoParsesOnSave() {
        let app = launch("mcp-settings")
        let add = app.buttons["mcp.servers.pair"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        add.tap()

        let name = app.textFields["mcp.editor.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("LocalHub")

        let url = app.textFields["mcp.editor.url"]
        url.tap()
        url.typeText("http://127.0.0.1:7740/mcp")

        app.buttons["mcp.editor.save"].tap()
        XCTAssertTrue(app.navigationBars["Add MCP server"].exists)

        let errorText = app.staticTexts["Enter a Bearer token or scan the pairing QR code from your hub before saving."]
        if !errorText.exists {
            app.collectionViews.firstMatch.swipeUp()
        }
        XCTAssertTrue(errorText.waitForExistence(timeout: 5))

        let pairingInput = app.textFields["mcp.editor.pairingInput"]
        if !pairingInput.isHittable {
            app.collectionViews.firstMatch.swipeDown()
        }
        XCTAssertTrue(pairingInput.waitForExistence(timeout: 5))
        pairingInput.tap()
        pairingInput.typeText("vzrmcp://pair?url=http%3A%2F%2F127.0.0.1%3A7740%2Fmcp&token=vz-ui-test-002&name=AutoParsedHub")

        app.buttons["mcp.editor.save"].tap()
        XCTAssertTrue(app.staticTexts["AutoParsedHub"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testChatApprovalElicitationAndSamplingSheets() {
        let app = launch("mcp-chat", extra: ["-mcp-enabled"])
        XCTAssertTrue(app.buttons["qa.mcp.previewApproval"].waitForExistence(timeout: 10))

        app.buttons["qa.mcp.previewApproval"].tap()
        XCTAssertTrue(app.buttons["mcp.approval.allowOnce"].waitForExistence(timeout: 5))
        app.buttons["mcp.approval.decline"].tap()

        app.buttons["qa.mcp.previewElicitation"].tap()
        XCTAssertTrue(app.textFields["mcp.elicitation.field.label"].waitForExistence(timeout: 5))
        app.buttons["mcp.elicitation.decline"].tap()

        app.buttons["qa.mcp.previewSampling"].tap()
        XCTAssertTrue(app.buttons["mcp.sampling.approve"].waitForExistence(timeout: 5))
        app.buttons["mcp.sampling.decline"].tap()
    }

    @MainActor
    func testLinuxVMZoomSheetAndControlConfirmation() {
        let app = launch("mcp-chat", extra: ["-mcp-enabled"])
        let openZoom = app.buttons["qa.mcp.previewLinuxVMZoom"]
        XCTAssertTrue(openZoom.waitForExistence(timeout: 10))
        openZoom.tap()

        let controlButton = app.buttons["mcp.vm.control.button"]
        XCTAssertTrue(controlButton.waitForExistence(timeout: 5))
        controlButton.tap()

        XCTAssertTrue(app.buttons["Take control for 2 minutes"].waitForExistence(timeout: 5))
        let cancelButton = app.buttons["Cancel"]
        if cancelButton.exists {
            cancelButton.tap()
        } else {
            // iOS 27 renders confirmationDialog as a popover without a separate Cancel row; dismiss via scrim tap.
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        }

        let closeButton = app.buttons["mcp.vm.zoom.close"]
        XCTAssertTrue(closeButton.waitForExistence(timeout: 5))
        closeButton.tap()
    }
}
