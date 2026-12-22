import XCTest

/// Simülatörde sahte robotla (FakeSource) P2 akışı: bağlan -> onayla -> canlı telemetri.
/// Simülatörde Bluetooth yok; gerçek BLE telefonda test edilir (ROADMAP P2 kabulü).
/// Değerler satırların erişilebilirlik `value`sundan okunur (dilden bağımsız; bkz. View.probe).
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

    private func el(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    private func value(_ e: XCUIElement) -> String { (e.value as? String) ?? "" }

    /// `value` koşulu sağlanana kadar bekle.
    private func waitValue(_ e: XCUIElement, timeout: TimeInterval, _ desc: String,
                           _ ok: (String) -> Bool) {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if e.exists && ok(value(e)) { return }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        XCTFail("\(desc) — son değer: '\(value(e))', var mı: \(e.exists)")
    }

    private func screenshot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    /// Kullanıcı onayı olmadan panel açılmaz; onaydan sonra eğim canlı değişir ve ~1 Hz.
    func testConfirmThenLiveTelemetry() {
        let app = launch("staticBalance")
        let confirm = el(app, "confirmConnection")
        XCTAssertTrue(confirm.waitForExistence(timeout: 15), "onay butonu görünmedi")
        XCTAssertFalse(el(app, "tiltValue").exists, "onaydan önce panel açılmamalı")

        let end = Date().addingTimeInterval(8)
        while !confirm.isEnabled && Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
        XCTAssertTrue(confirm.isEnabled, "ilk paket gelince onay butonu etkinleşmeliydi")
        screenshot("1-connect")
        confirm.tap()

        let tilt = el(app, "tiltValue")
        XCTAssertTrue(tilt.waitForExistence(timeout: 5), "panel açılmadı")
        var values = Set<String>()
        for _ in 0..<6 {
            values.insert(value(tilt))
            RunLoop.current.run(until: Date().addingTimeInterval(1))
        }
        XCTAssertGreaterThan(values.count, 1, "eğim canlı güncellenmiyor: \(values)")
        XCTAssertTrue(values.allSatisfy { Double($0) != nil }, "eğim sayı değil: \(values)")

        waitValue(el(app, "linkStatus"), timeout: 3, "link durumu 'ok' olmalı") { $0 == "ok" }
        waitValue(el(app, "rateValue"), timeout: 4, "hız ~1 Hz olmalı") {
            guard let hz = Double($0) else { return false }
            return abs(hz - 1.0) <= 0.15
        }
        screenshot("2-telemetry")
    }

    /// Şarj olayı panelde görünür (yerleşme -> dock 5 V -> CHG).
    func testChargingAppearsInDockScenario() {
        let app = launch("dockAndCharge", autoConfirm: true)
        let charging = el(app, "chargingValue")
        XCTAssertTrue(charging.waitForExistence(timeout: 15), "şarj satırı görünmedi")
        XCTAssertEqual(value(charging), "not_charging", "başta şarj olmamalı")
        waitValue(charging, timeout: 15, "yaklaşık 10. saniyede şarj başlamalı") { $0 == "charging" }
        screenshot("3-charging")
    }

    /// 3 s susma: link durumu "interrupted" olur, sonra tekrar "ok".
    func testSilenceShowsInterruption() {
        let app = launch("silence3s", autoConfirm: true)
        let status = el(app, "linkStatus")
        XCTAssertTrue(status.waitForExistence(timeout: 15), "link satırı görünmedi")
        waitValue(status, timeout: 12, "susmada 'interrupted' olmalı") { $0 == "interrupted" }
        screenshot("4-interrupted")
        waitValue(status, timeout: 6, "susma bitince 'ok' olmalı") { $0 == "ok" }
    }

    /// Kamera takibi ekranı açılır; simülatörde kamera yok uyarısı ve kurulum listesi görünür.
    func testTrackingScreenOpensOnSimulator() {
        let app = launch("staticBalance", autoConfirm: true)
        let open = el(app, "openTracking")
        XCTAssertTrue(open.waitForExistence(timeout: 15), "kamera takibi bağlantısı görünmedi")
        open.tap()
        let status = el(app, "cameraStatus")
        XCTAssertTrue(status.waitForExistence(timeout: 5), "kamera durumu görünmedi")
        XCTAssertTrue(status.label.contains("simulator"), "beklenen: kamera yok (simülatör) — \(status.label)")
        XCTAssertTrue(el(app, "motionState").exists, "hareket durumu rozeti yok")
        XCTAssertEqual(value(el(app, "motionState")), "unknown")
        screenshot("5-tracking-simulator")
    }
}
