import XCTest

/// Simülatörde sahte robotla (FakeSource) P2 akışı: bağlan -> onayla -> canlı telemetri.
/// Simülatörde Bluetooth yok; gerçek BLE telefonda test edilir (ROADMAP P2 kabulü).
final class LinkUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    private func launch(_ scenario: String, autoConfirm: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-fakeScenario", scenario, "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        if autoConfirm { app.launchArguments += ["-autoConfirm", "YES"] }
        app.launch()
        return app
    }

    private func screenshot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    /// Kullanıcı onayı olmadan panel açılmaz; onaydan sonra eğim canlı değişir ve link "OK".
    func testConfirmThenLiveTelemetry() {
        let app = launch("staticBalance")
        let confirm = app.buttons["confirmConnection"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 10), "onay butonu görünmedi")
        XCTAssertFalse(app.staticTexts["tiltValue"].exists, "onaydan önce panel açılmamalı")
        // ilk paket gelince buton etkinleşir
        let enabled = NSPredicate(format: "isEnabled == true")
        expectation(for: enabled, evaluatedWith: confirm)
        waitForExpectations(timeout: 5)
        screenshot("1-connect")
        confirm.tap()

        let tilt = app.staticTexts["tiltValue"]
        XCTAssertTrue(tilt.waitForExistence(timeout: 5))
        var labels = Set<String>()
        for _ in 0..<5 {
            labels.insert(tilt.label)
            sleep(1)
        }
        XCTAssertGreaterThan(labels.count, 1, "eğim değeri canlı güncellenmiyor: \(labels)")
        XCTAssertTrue(labels.allSatisfy { $0.hasSuffix("°") })

        let status = app.otherElements["linkStatus"].exists ? app.otherElements["linkStatus"] : app.staticTexts["linkStatus"]
        XCTAssertTrue(status.exists)
        let rate = app.staticTexts["rateValue"]
        XCTAssertTrue(rate.exists)
        XCTAssertTrue(rate.label.hasSuffix("Hz"), "hız: \(rate.label)")
        let hz = Double(rate.label.replacingOccurrences(of: " Hz", with: "")) ?? 0
        XCTAssertEqual(hz, 1.0, accuracy: 0.15, "1 Hz bekleniyordu")
        screenshot("2-telemetry")
    }

    /// Şarj olayı panelde görünür (yerleşme -> dock 5 V -> CHG).
    func testChargingAppearsInDockScenario() {
        let app = launch("dockAndCharge", autoConfirm: true)
        let charging = app.descendants(matching: .any)["chargingValue"]
        XCTAssertTrue(charging.waitForExistence(timeout: 10))
        XCTAssertTrue(charging.label.contains("Not charging"), "başta şarj olmamalı: \(charging.label)")
        let isCharging = NSPredicate(format: "label BEGINSWITH %@", "Charging")
        expectation(for: isCharging, evaluatedWith: charging)
        waitForExpectations(timeout: 15)
        screenshot("3-charging")
    }

    /// 3 s susma: link durumu "Interrupted" olur, sonra tekrar "OK".
    func testSilenceShowsInterruption() {
        let app = launch("silence3s", autoConfirm: true)
        let status = app.descendants(matching: .any)["linkStatus"]
        XCTAssertTrue(status.waitForExistence(timeout: 10))
        let interrupted = NSPredicate(format: "label CONTAINS %@", "Interrupted")
        expectation(for: interrupted, evaluatedWith: status)
        waitForExpectations(timeout: 12)
        screenshot("4-interrupted")
        let ok = NSPredicate(format: "label CONTAINS %@", "OK")
        expectation(for: ok, evaluatedWith: status)
        waitForExpectations(timeout: 6)
    }
}
