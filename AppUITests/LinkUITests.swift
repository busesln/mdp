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
        app.launchArguments = ["-fakeScenario", scenario, "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                               "-uiTesting", "YES"]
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
        waitValue(charging, timeout: 15, "yaklaşık 10. saniyede şarj başlamalı") { $0 == "charging" }
        screenshot("3-charging")
    }

    /// 3 s susma: 2 s'yi aşan kesinti sayılır (kalıcı sayaç), sonra bağlantı tekrar "ok".
    func testSilenceShowsInterruption() {
        let app = launch("silence3s", autoConfirm: true)
        let count = el(app, "interruptionCount")
        XCTAssertTrue(count.waitForExistence(timeout: 15), "kesinti sayacı görünmedi")
        waitValue(count, timeout: 20, "3 s susma 1 kesinti olarak sayılmalı") { $0 == "1" }
        screenshot("4-interrupted")
        waitValue(el(app, "linkStatus"), timeout: 6, "susma bitince 'ok' olmalı") { $0 == "ok" }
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

    /// P4 akışı: görev seç -> Start (zamanlayıcı) -> End -> gerekçeli sonuç.
    /// Simülatörde kamera yok -> robot görülmez -> FAIL ("vision_coverage") beklenir.
    func testTaskFlowStartEndShowsReasonedResult() {
        let app = launch("staticBalance", autoConfirm: true)
        let open = el(app, "openTasks")
        XCTAssertTrue(open.waitForExistence(timeout: 15), "Testler bağlantısı görünmedi")
        open.tap()
        let start = el(app, "startTest")
        XCTAssertTrue(start.waitForExistence(timeout: 5), "Start Test butonu yok")
        start.tap()

        let elapsed = el(app, "elapsed")
        XCTAssertTrue(elapsed.waitForExistence(timeout: 5), "zamanlayıcı görünmedi")
        RunLoop.current.run(until: Date().addingTimeInterval(3))
        let t = Double(value(elapsed)) ?? 0
        XCTAssertGreaterThan(t, 2.0, "zamanlayıcı ilerlemiyor: \(t)")
        XCTAssertLessThan(t, 6.0, "zamanlayıcı fazla hızlı: \(t)")
        screenshot("6-running")

        el(app, "endTest").tap()
        let verdict = el(app, "resultVerdict")
        XCTAssertTrue(verdict.waitForExistence(timeout: 5), "sonuç ekranı görünmedi")
        XCTAssertEqual(value(verdict), "fail")
        let cov = el(app, "crit_vision_coverage")
        XCTAssertTrue(cov.exists, "gerekçe (kamera kapsamı) gösterilmedi")
        XCTAssertEqual(value(cov), "fail")
        screenshot("7-result")

        el(app, "newTest").tap()
        XCTAssertTrue(el(app, "startTest").waitForExistence(timeout: 5), "yeni test için kurulum ekranına dönmedi")
    }

    /// P5: koşu mühürlenir (QR), geçmişte görünür ve "Doğrula" tüm kayıtları sağlam bulur.
    func testRecordIsSealedAndVerifies() {
        let app = launch("staticBalance", autoConfirm: true)
        el(app, "openTasks").tap()
        let start = el(app, "startTest")
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        start.tap()
        XCTAssertTrue(el(app, "endTest").waitForExistence(timeout: 5))
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        el(app, "endTest").tap()

        let verdict = el(app, "resultVerdict")
        XCTAssertTrue(verdict.waitForExistence(timeout: 15), "mühürlenmiş sonuç görünmedi")
        let qr = el(app, "recordQR")
        for _ in 0..<4 where !qr.exists { app.swipeUp() }
        XCTAssertTrue(qr.exists, "QR yok")
        XCTAssertTrue(value(qr).hasPrefix("MDP1|"), "QR içeriği: \(value(qr))")
        XCTAssertTrue(value(qr).contains("|staticBalance|FAIL|"), "QR içeriği: \(value(qr))")
        screenshot("8-sealed")

        // Telemetri paneline dön -> Geçmiş -> Doğrula
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let history = el(app, "openHistory")
        XCTAssertTrue(history.waitForExistence(timeout: 5))
        history.tap()
        el(app, "openVerify").tap()
        let status = el(app, "verifyStatus")
        XCTAssertTrue(status.waitForExistence(timeout: 20), "doğrulama sonucu görünmedi")
        XCTAssertEqual(value(status), "ok", "kayıtlar sağlam olmalı")
        screenshot("9-verified")
    }
}
