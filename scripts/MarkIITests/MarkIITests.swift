import XCTest
import UIKit

/// Run through check_mark_ii_simulator.py, which supplies a disposable device,
/// a seven-frame archive and an empty, freshly loaded roll.
final class MarkIITests: XCTestCase {
    private let app = XCUIApplication(bundleIdentifier: "com.xuyue.HalfCam")

    #if DATA_UI
    // Preserve XCTest's completed result even when the idb stream omits callbacks.
    private var recordedIssues: [String] = []
    override func record(_ issue: XCTIssue) {
        if recordedIssues.isEmpty {
            let snapshot = URL.documentsDirectory.appendingPathComponent("failure.png")
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: snapshot)
        }
        recordedIssues.append(issue.description)
        super.record(issue)
    }

    override func perform(_ run: XCTestRun) {
        super.perform(run)
        let report: [String: Any] = [
            "test": name, "passed": run.hasSucceeded, "executions": run.executionCount,
            "skipped": run.skipCount, "failures": run.totalFailureCount,
            "duration": run.totalDuration, "issues": recordedIssues
        ]
        let url = URL.documentsDirectory.appendingPathComponent(UUID().uuidString + ".xctest.json")
        try! JSONSerialization.data(withJSONObject: report).write(to: url, options: .atomic)
    }
    #endif

    override func setUp() {
        continueAfterFailure = false
        app.activate()
    }

    private func button(_ key: String) -> XCUIElement { app.buttons[key].firstMatch }

    private func assertCovered(_ key: String, line: UInt = #line) {
        let underlying = button(key)
        XCTAssertFalse(underlying.exists && underlying.isEnabled, "\(key) active under a modal", line: line)
    }

    private func tap(_ key: String, timeout: Double = 5) {
        let control = button(key)
        XCTAssertTrue(control.waitForExistence(timeout: timeout), key)
        control.tap()
    }

    private func waitFor(_ element: XCUIElement, _ property: String, _ value: String, timeout: TimeInterval = 6,
                         file: StaticString = #filePath, line: UInt = #line) {
        let predicate = NSPredicate(format: "%K == %@", property, value)
        let expected = XCTNSPredicateExpectation(predicate: predicate, object: element)
        guard XCTWaiter.wait(for: [expected], timeout: timeout) != .completed else { return }
        let actual = element.exists ? "\(element.label) / \(String(describing: element.value))" : "absent"
        XCTFail("Line \(line): expected \(property) = \(value), found \(actual)", file: file, line: line)
    }

    private func shutter(_ status: String, timeout: TimeInterval = 6, line: UInt = #line) {
        waitFor(button("camera.shutter"), "value", status, timeout: timeout, line: line)
    }

    /// Small clockwise arcs exercise the physical gesture recognizers, including
    /// re-gripping the dial. A tap must never advance or rewind the film.
    private func rotate(_ key: String, winding: Bool, windStatus: String = "请过片") {
        let control = button(key)
        XCTAssertTrue(control.waitForExistence(timeout: 4))
        let radius = winding ? 0.428 : 0.406
        func point(_ angle: Double) -> XCUICoordinate {
            control.coordinate(withNormalizedOffset: CGVector(dx: 0.5 + radius * cos(angle),
                                                             dy: 0.5 + radius * sin(angle)))
        }
        control.tap()
        if winding { shutter(windStatus) }
        for i in 0..<6 {
            if winding {
                if (button("camera.shutter").value as? String)?.contains("可拍") == true { break }
            } else if (button("camera.shutter").value as? String)?.contains("倒片") != true { break }
            let angle = (Double(i) - 1) * .pi / 2
            point(angle).press(forDuration: 0.054, thenDragTo: point(angle + (winding ? 2.05 : 1.77)),
                               withVelocity: winding ? 650 : 300, thenHoldForDuration: 0)
        }
    }

    #if DATA_UI
    // The DATA runner only calls this after the last locale, on its own seeded device.
    func testRefinishBody() throws {
        tap("camera.settings")
        tap("settings.bodyHistory")
        XCTAssertTrue(button("body.compare").waitForExistence(timeout: 4))
        // Use the comparison button as the anchor for the adjacent 2.3:1 preview.
        let compare = button("body.compare")
        let origin = compare.coordinate(withNormalizedOffset: .zero)
        let width = compare.frame.width
        func cloth(_ x: CGFloat) -> XCUICoordinate {
            origin.withOffset(CGVector(dx: width * x, dy: -6 - width / 4.6))
        }
        func save(_ name: String) throws {
            Thread.sleep(forTimeInterval: 0.45)
            let path = URL.documentsDirectory.appendingPathComponent("layout-" + name + ".png")
            try XCUIScreen.main.screenshot().pngRepresentation.write(to: path)
        }
        try save("before-cloth")
        let initialY = compare.frame.midY
        cloth(0.10).press(forDuration: 0.075, thenDragTo: cloth(0.42).withOffset(CGVector(dx: 0, dy: -24)),
                          withVelocity: 300, thenHoldForDuration: 0)
        try save("after-cloth")
        XCTAssertEqual(compare.frame.midY, initialY, accuracy: 1)
        tap("body.enlarge")
        XCTAssertTrue(button("body.close").waitForExistence(timeout: 4))
        try save("enlarged-cloth")
        let enlargedY = compare.frame.midY
        cloth(0.58).press(forDuration: 0.075, thenDragTo: cloth(0.92), withVelocity: 300, thenHoldForDuration: 0)
        try save("enlarged-wheel")
        XCTAssertEqual(compare.frame.midY, enlargedY, accuracy: 1)
        tap("body.clean")
        XCTAssertFalse(button("clean.confirm").isEnabled)
        let cleanCheck = app.descendants(matching: .any)["clean.acknowledge"].firstMatch
        cleanCheck.tap()
        XCTAssertTrue(button("clean.confirm").isEnabled)
        tap("clean.cancel")
        tap("body.clean")
        XCTAssertFalse(button("clean.confirm").isEnabled)
        cleanCheck.tap()
        tap("clean.confirm")
        XCTAssertTrue(app.staticTexts["body.clean.done"].waitForExistence(timeout: 4))
        XCTAssertFalse(button("body.clean").exists)
        tap("body.close")
        XCTAssertTrue(button("body.enlarge").waitForExistence(timeout: 4))
        XCTAssertFalse(button("body.clean").exists)
        XCTAssertTrue(button("body.compare").exists)
        tap("settings.refinish")
        let acknowledgement = app.descendants(matching: .any)["refinish.acknowledge"].firstMatch
        XCTAssertTrue(acknowledgement.waitForExistence(timeout: 4))
        acknowledgement.tap()
        tap("refinish.confirm")
        XCTAssertFalse(button("settings.refinish").exists)
        XCTAssertFalse(button("body.compare").exists)
        tap("header.close")
        XCTAssertTrue(button("settings.bodyHistory").waitForExistence(timeout: 4))
    }

    func testReopenedBody() {
        tap("camera.settings")
        tap("settings.bodyHistory")
        for count in ["8705", "138"] {
            let row = app.descendants(matching: .any).matching(
                NSPredicate(format: "label CONTAINS %@ OR value == %@", count, count)).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        }
        XCTAssertFalse(button("body.compare").exists)
        XCTAssertFalse(button("settings.refinish").exists)
    }

    func testStereoEntryLights() throws {
        tap("camera.album")
        tap("album.page.1")
        tap("album.frame.1")
        func sample(_ phase: String) throws {
            let entry = button("viewer.stereo")
            XCTAssertTrue(entry.waitForExistence(timeout: 6))
            let frame = entry.frame
            let start = ProcessInfo.processInfo.systemUptime
            var n = 0
            repeat {
                let shot = XCUIScreen.main.screenshot().image
                let scale = CGFloat(try XCTUnwrap(shot.cgImage).width) / shot.size.width
                let area = CGRect(x: frame.minX, y: frame.midY - 15, width: 100, height: 30)
                let bounds = area.applying(CGAffineTransform(scaleX: scale, y: scale)).integral
                let crop = try XCTUnwrap(shot.cgImage?.cropping(to: bounds))
                let t = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
                let name = "layout-lights-\(phase)-\(t).png"
                let path = URL.documentsDirectory.appendingPathComponent(name)
                try UIImage(cgImage: crop).pngData()?.write(to: path)
                n += 1
                Thread.sleep(forTimeInterval: 0.045)
            } while ProcessInfo.processInfo.systemUptime - start < 3.4 && n < 55
        }
        try sample("entry")
        tap("viewer.stereo")
        tap("对页")
        try sample("return")
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 0.7)
        app.activate()
        try sample("resume")
    }

    private func expressShot(_ name: String) throws {
        let path = URL.documentsDirectory.appendingPathComponent("layout-express-" + name + ".png")
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: path)
    }

    func testExpressOrder() throws {
        tap("camera.lab")
        tap("lab.send")
        let alert = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
        if alert.waitForExistence(timeout: 4) {
            let deny = alert.buttons.matching(NSPredicate(format: "label IN %@",
                ["不允许", "Don’t Allow", "Don't Allow"])).firstMatch
            XCTAssertTrue(deny.exists)
            deny.tap()
        }
        try expressShot("entry")
        func pullStub(_ distance: CGFloat) {
            let hint = app.staticTexts["向下撕开店存联"]
            XCTAssertTrue(hint.waitForExistence(timeout: 5))
            let corner = hint.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                .withOffset(CGVector(dx: app.frame.width * 0.31, dy: -135))
            corner.press(forDuration: 0.15, thenDragTo: corner.withOffset(CGVector(dx: 0, dy: distance)),
                         withVelocity: .slow, thenHoldForDuration: 0.1)
        }
        tap("lab.rush")
        pullStub(55)
        XCTAssertTrue(button("confirm.cancel").isHittable)
        tap("confirm.cancel")
        try releaseTestBlocker()
        tap("lab.rush")
        XCTAssertTrue(app.staticTexts["加急券 1 → 0"].waitForExistence(timeout: 4))
        try expressShot("order")
        pullStub(154)
        XCTAssertTrue(button("lab.collect").waitForExistence(timeout: 4))
        XCTAssertTrue(app.staticTexts["已加急 · 余 0 张"].waitForExistence(timeout: 4))
        try expressShot("stamp")
        tap("lab.later")
        XCTAssertTrue(app.staticTexts["已加急"].waitForExistence(timeout: 4))
        XCTAssertTrue(button("lab.collect").isHittable)
        XCTAssertFalse(button("lab.rush").exists)
    }

    func testExpressPickup() throws {
        tap("camera.lab")
        XCTAssertTrue(app.staticTexts["已加急"].waitForExistence(timeout: 5))
        try expressShot("restored")
        tap("lab.collect")
        // The viewer can enter the hierarchy before the darkroom transition completes.
        let pickup = button("viewer.pickup")
        XCTAssertTrue(pickup.waitForExistence(timeout: 40))
        let available = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: pickup)
        XCTAssertEqual(XCTWaiter.wait(for: [available], timeout: 8), .completed)
        Thread.sleep(forTimeInterval: 0.75)
        let first = pickup.frame
        let counter = app.staticTexts["viewer.count"].firstMatch
        func drag(_ dx: CGFloat) {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: dx < 0 ? 0.76 : 0.24, dy: 0.42))
            start.press(forDuration: 0.08, thenDragTo: start.withOffset(CGVector(dx: dx, dy: 0)),
                        withVelocity: 390, thenHoldForDuration: 0.16)
        }
        try expressShot("first")
        drag(-195)
        waitFor(counter, "label", "02 / 04")
        XCTAssertFalse(pickup.exists)
        drag(195)
        waitFor(counter, "label", "01 / 04")
        Thread.sleep(forTimeInterval: 0.35)
        XCTAssertEqual(first.midY, pickup.frame.midY, accuracy: 1)
        XCTAssertEqual(first.midX, pickup.frame.midX, accuracy: 1)
        try expressShot("return")
        pickup.tap()
        XCTAssertTrue(button("pickup.photos").waitForExistence(timeout: 8))
        Thread.sleep(forTimeInterval: 0.5)
        try expressShot("bag")
    }

    func testPickupFlow() throws {
        let language = try String(contentsOf: URL.documentsDirectory.appendingPathComponent("layout-language.txt"), encoding: .utf8)
        app.launchArguments = ["-halfcam.language", language, "-AppleLanguages", "(\(language))"]
        app.launch()
        func shot(_ name: String) throws {
            Thread.sleep(forTimeInterval: 0.6)
            try XCUIScreen.main.screenshot().pngRepresentation.write(
                to: URL.documentsDirectory.appendingPathComponent("layout-\(name).png"))
        }
        tap("camera.album", timeout: 12)
        tap("album.page.1")
        try shot("viewer")
        tap("viewer.pickup")
        XCTAssertTrue(button("pickup.photos").waitForExistence(timeout: 8))
        XCTAssertTrue(button("pickup.photos").isSelected)
        try shot("pickup")
        tap("pickup.photos")
        XCTAssertFalse(button("pickup.photos").isSelected)
        try shot("envelope")
        tap("pickup.choose")
        XCTAssertTrue(button("pickup.frame.1").waitForExistence(timeout: 6))
        for id in [1,4,7] { XCTAssertTrue(button("pickup.frame.\(id)").isSelected) }
        XCTAssertFalse(button("pickup.frame.3").isEnabled)
        try shot("picker")
        tap("pickup.frame.1")
        tap("pickup.frame.4")
        tap("pickup.apply")
        try shot("one")
        tap("pickup.choose")
        tap("pickup.frame.2")
        tap("pickup.apply")
        try shot("two")
        XCTAssertLessThan(button("pickup.save").frame.midX, button("pickup.share").frame.midX)
        tap("pickup.save")
        XCTAssertTrue(button("pickup.saved").waitForExistence(timeout: 20))
        XCTAssertLessThan(button("pickup.saved").frame.midX, button("pickup.share").frame.midX)
        Thread.sleep(forTimeInterval: 1.6)
        tap("header.close")
        // The viewer stays mounted while the envelope and sheet close.
        XCTAssertTrue(button("pickup.photos").waitForNonExistence(timeout: 5))
        let entry = button("viewer.pickup")
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: entry)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 6), .completed)
        entry.tap()
        XCTAssertTrue(button("pickup.photos").waitForExistence(timeout: 8))
        tap("pickup.choose")
        waitFor(button("pickup.frame.7"), "value", "1")
        waitFor(button("pickup.frame.2"), "value", "2")
        tap("pickup.reset")
        tap("pickup.apply")
        tap("pickup.choose")
        for id in [1,4,7] { XCTAssertTrue(button("pickup.frame.\(id)").isSelected) }
        tap("pickup.apply")
        tap("pickup.contact")
        let hint = app.staticTexts["contact.hint"].firstMatch
        XCTAssertTrue(hint.waitForExistence(timeout: 6))
        if language == "en", app.frame.width <= 375 {
            XCTAssertGreaterThan(hint.frame.height, 21, "The English tip needs a second line on compact phones")
        }
        try shot("contact-from-pickup")
        tap("contact.back")
        if language == "zh-Hans" {
            tap("pickup.share")
        } else {
            tap("pickup.options")
            tap("pickup.png")
        }
        Thread.sleep(forTimeInterval: 1.2)
        try releaseTestBlocker()
    }

    // Portra's thumbnails arrive independently. Ignore sprocket holes and borders,
    // which already have contrast while a cell still shows its gray placeholder.
    private static func sampleHasPhoto(_ screen: CGImage, rect: CGRect) -> Bool {
        let center = rect.insetBy(dx: rect.width * 0.24, dy: rect.height * 0.24)
        guard let crop = screen.cropping(to: center.integral),
              let context = CGContext(data: nil, width: 12, height: 12, bitsPerComponent: 8,
                                      bytesPerRow: 12, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let data = context.data else { return false }
        context.draw(crop, in: CGRect(x: 0, y: 0, width: 12, height: 12))
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        var low = 255, high = 0
        for row in 0..<12 {
            for col in 0..<12 {
                let value = Int(pixels[row * context.bytesPerRow + col])
                low = min(low, value)
                high = max(high, value)
            }
        }
        return high - low >= 12
    }

    private func captureLoadedStrip() throws {
        let samples = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'load.sample.'"))
        let deadline = ProcessInfo.processInfo.systemUptime + 30
        repeat {
            Thread.sleep(forTimeInterval: 0.4)
            let bounds = app.frame
            let visible = samples.allElementsBoundByIndex.map(\.frame).filter {
                !$0.isEmpty && bounds.contains(CGPoint(x: $0.midX, y: $0.midY))
            }
            guard !visible.isEmpty else { continue }
            let shot = XCUIScreen.main.screenshot()
            let image = try XCTUnwrap(shot.image.cgImage)
            let scale = CGFloat(image.width) / shot.image.size.width
            let transform = CGAffineTransform(scaleX: scale, y: scale)
            if visible.allSatisfy({ Self.sampleHasPhoto(image, rect: $0.applying(transform)) }) {
                try shot.pngRepresentation.write(to: URL.documentsDirectory.appendingPathComponent("layout-load.png"))
                return
            }
        } while ProcessInfo.processInfo.systemUptime < deadline
        throw NSError(domain: "MarkIITests", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "Timed out waiting for visible film samples to render"
        ])
    }

    func testLayoutTour() throws {
        let language = try String(contentsOf: URL.documentsDirectory.appendingPathComponent("layout-language.txt"),
                                  encoding: .utf8)
        let plates = ["zh-Hans": "铭牌", "zh-Hant": "銘牌", "en": "Nameplate",
                      "ja": "銘板", "ko": "명판"]
        // DATA already launched the app with the requested locale. Only restart
        // if idb reactivated a previous process with a different language.
        let albums = ["zh-Hans": "相册", "zh-Hant": "相簿", "en": "Album", "ja": "アルバム", "ko": "앨범"]
        let expectedAlbum = try XCTUnwrap(albums[language])
        let album = button("camera.album")
        if !album.waitForExistence(timeout: 8) || album.label != expectedAlbum {
            app.launchArguments = ["-halfcam.language", language, "-AppleLanguages", "(\(language))"]
            app.launch()
        }
        waitFor(album, "label", expectedAlbum, timeout: 10)
        for face in ["Georgia", "Georgia-Italic", "Georgia-BoldItalic", "Georgia-Bold", "Noteworthy-Bold",
                     "HelveticaNeue-CondensedBlack", "HelveticaNeue-Bold", "Baskerville", "Baskerville-Italic",
                     "SnellRoundhand-Bold", "Menlo-Bold"] {
            XCTAssertNotNil(UIFont(name: face, size: 18), face)
        }
        func capture(_ name: String) throws {
            Thread.sleep(forTimeInterval: 0.4)
            let url = URL.documentsDirectory.appendingPathComponent("layout-" + name + ".png")
            try XCUIScreen.main.screenshot().pngRepresentation.write(to: url)
        }
        func close() {
            let latch = app.buttons.matching(NSPredicate(format: "label IN %@", ["合上", "Close", "閉じる", "닫기", "返回", "Back", "戻る", "뒤로"])).firstMatch
            XCTAssertTrue(latch.waitForExistence(timeout: 4))
            latch.tap()
        }
        XCTAssertTrue(button("camera.settings").waitForExistence(timeout: 8))
        try capture("camera")
        tap("camera.lab")
        try capture("lab")
        close()
        tap("camera.settings")
        try capture("settings")
        tap("settings.bodyHistory")
        XCTAssertTrue(button("body.compare").waitForExistence(timeout: 5))
        try capture("current")
        tap("body.compare")
        XCTAssertFalse(button("settings.refinish").isEnabled)
        XCTAssertFalse(button("body.clean").exists)
        try capture("factory")
        tap("body.compare")
        let plate = try XCTUnwrap(plates[language])
        app.buttons.matching(NSPredicate(format: "label == %@", plate)).firstMatch.tap()
        try capture("plate")
        tap("settings.refinish")
        XCTAssertFalse(button("refinish.confirm").isEnabled)
        assertCovered("body.enlarge")
        try capture("service")
        let acknowledgement = app.descendants(matching: .any)["refinish.acknowledge"].firstMatch
        XCTAssertTrue(acknowledgement.waitForExistence(timeout: 4))
        acknowledgement.tap()
        XCTAssertTrue(button("refinish.confirm").isEnabled)
        tap("refinish.cancel")
        XCTAssertTrue(button("body.compare").exists)
        close()
        XCTAssertTrue(button("settings.bodyHistory").waitForExistence(timeout: 4))
        XCTAssertFalse(button("body.compare").exists)
        if app.frame.width >= 660 {
            XCUIDevice.shared.orientation = .landscapeLeft
            Thread.sleep(forTimeInterval: 0.8)
            try capture("settings-wide")
            XCUIDevice.shared.orientation = .portrait
        }
        tap("settings.section.shooting")
        XCTAssertTrue(app.switches["settings.strict"].waitForExistence(timeout: 4))
        try capture("shooting")
        close()
        tap("settings.section.sound")
        XCTAssertTrue(app.switches["settings.sound"].waitForExistence(timeout: 4))
        try capture("sound")
        close()
        tap("settings.section.output")
        XCTAssertTrue(button("settings.export").waitForExistence(timeout: 4))
        close()
        tap("settings.membership")
        if button("membership.return").waitForExistence(timeout: 1) {
            // A lifetime body has no upgrade plans. Verify its full-body store preview.
            XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'LIFETIME'")).firstMatch.exists)
            try capture("membership")
            tap("membership.preview")
            XCTAssertTrue(button("membership.endPreview").waitForExistence(timeout: 4))
            try capture("preview")
            tap("membership.endPreview")
            tap("membership.return")
        } else {
            XCTAssertTrue(button("membership.benefits").waitForExistence(timeout: 4))
            try capture("membership")
            tap("membership.benefits")
            try capture("plans")
            close()
        }
        close()
        tap("camera.album")
        try capture("album")
        if app.frame.width >= 660 {
            XCUIDevice.shared.orientation = .landscapeLeft
            Thread.sleep(forTimeInterval: 0.8)
            try capture("album-wide")
            XCUIDevice.shared.orientation = .portrait
        }
        tap("album.page.1")
        try capture("viewer")
        if button("viewer.pickup").exists {
            tap("viewer.pickup")
            XCTAssertTrue(button("pickup.photos").waitForExistence(timeout: 8))
            XCTAssertTrue(button("pickup.photos").isSelected)
            try capture("pickup")
            tap("pickup.photos")
            // The envelope seals before the selection changes. Capture the settled state.
            let sealed = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "exists == true AND selected == false AND enabled == true"),
                object: button("pickup.photos"))
            XCTAssertEqual(XCTWaiter.wait(for: [sealed], timeout: 5), .completed)
            XCTAssertFalse(button("pickup.photos").isSelected)
            try capture("envelope")
            close()
        }
        tap("viewer.fullscreen")
        let exitFullScreen = button("viewer.exitFullScreen")
        XCTAssertTrue(exitFullScreen.waitForExistence(timeout: 4))
        // On the 466 × 678 pt Duo cover, the rightmost 84 pt contain the lens.
        if app.frame.size == CGSize(width: 466, height: 678) {
            XCTAssertLessThanOrEqual(exitFullScreen.frame.maxX, app.frame.maxX - 84)
        }
        XCTAssertFalse(button("viewer.export").exists)
        try capture("fullscreen")
        tap("album.frame.1")
        XCTAssertTrue(button("viewer.export").waitForExistence(timeout: 4))
        tap("album.frame.1")
        tap("viewer.stereo")
        try capture("stereo")
        if button("stereo.frames").exists {
            tap("stereo.frames")
            try capture("frames")
        }
        let spread = app.buttons.matching(NSPredicate(format: "label IN %@", ["对页", "對頁", "Spread", "2コマ組", "두 컷"])).firstMatch
        XCTAssertTrue(spread.waitForExistence(timeout: 4))
        spread.tap()
        tap("viewer.export")
        try capture("export")
        tap("export.dismiss")
        XCTAssertFalse(button("export.dismiss").exists)
        let back = button("viewer.back")
        XCTAssertTrue(back.waitForExistence(timeout: 4) && back.isEnabled && back.isHittable, app.debugDescription)
        back.tap()
        XCTAssertTrue(button("album.page.1").waitForExistence(timeout: 4), app.debugDescription)
        try capture("album-return")
        tap("album.close")
        let latch = button("camera.latch")
        XCTAssertTrue(latch.waitForExistence(timeout: 4))
        XCTAssertTrue(latch.isEnabled && latch.isHittable, latch.debugDescription)
        XCTAssertFalse(button("album.page.1").exists)
        try capture("camera-return")
        latch.tap()
        XCTAssertTrue(button("load.insert").waitForExistence(timeout: 4))
        try captureLoadedStrip()
        if button("load.adjustments").exists {
            if !button("load.adjustments").isHittable { app.swipeUp() }
            tap("load.adjustments")
            XCTAssertFalse(button("load.insert").exists && button("load.insert").isEnabled)
        } else {
            XCTAssertTrue(app.switches["load.dateStamp"].waitForExistence(timeout: 4))
        }
        try capture("adjustments")
    }
    #endif

    func testBlockedCapture() {
        shutter("在设置中允许使用相机")
        tap("camera.shutter")
        tap("camera.shutter")
        shutter("在设置中允许使用相机")
    }

    private func toggleAlbumExperiment(_ key: String, enable: Bool) {
        tap("album.settings")
        let entry = button("settings.section.experiments")
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        if !entry.isHittable || entry.frame.maxY > app.frame.maxY - 44 { app.swipeUp() }
        tap("settings.section.experiments")
        let toggle = app.switches["settings." + key].firstMatch
        waitFor(toggle, "value", enable ? "0" : "1")
        toggle.tap()
        waitFor(toggle, "value", enable ? "1" : "0")
        tap("header.close")
        tap("header.close")
        XCTAssertTrue(button("album.settings").waitForExistence(timeout: 5))
    }

    func testAlbumExperiments() {
        tap("camera.album")
        XCTAssertTrue(button("album.overview").waitForExistence(timeout: 5))
        XCTAssertFalse(button("照片").exists)
        XCTAssertFalse(button("精选").exists)
        tap("album.page.1")
        XCTAssertTrue(button("viewer.back").waitForExistence(timeout: 5))
        XCTAssertFalse(button("viewer.favorite").exists)
        tap("viewer.back")
        toggleAlbumExperiment("albumFavorites", enable: true)
        XCTAssertFalse(button("照片").exists)
        tap("精选")
        XCTAssertTrue(app.staticTexts["轻点爱心，将照片加入精选"].waitForExistence(timeout: 4))
        toggleAlbumExperiment("albumFavorites", enable: false)
        XCTAssertFalse(button("精选").exists)
        XCTAssertTrue(button("album.overview").waitForExistence(timeout: 5))
        toggleAlbumExperiment("albumPhotos", enable: true)
        XCTAssertFalse(button("精选").exists)
        tap("照片")
        tap("album.photo.1")
        XCTAssertFalse(button("viewer.favorite").exists)
        tap("viewer.back")
        toggleAlbumExperiment("albumFavorites", enable: true)
        tap("胶卷")
        tap("album.close")
    }

    func testAlbumPagingAfterGuide() throws {
        func capture(_ name: String) throws {
            try XCUIScreen.main.screenshot().pngRepresentation.write(to:
                URL.documentsDirectory.appendingPathComponent("layout-" + name + ".png"))
        }
        func drag(_ dx: CGFloat) {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: dx < 0 ? 0.76 : 0.24, dy: 0.46))
            start.press(forDuration: 0.08, thenDragTo: start.withOffset(CGVector(dx: dx, dy: 0)),
                        withVelocity: 390, thenHoldForDuration: 0.16)
        }
        let counter = app.staticTexts["viewer.count"].firstMatch
        try capture("counter")
        tap("camera.album")
        XCTAssertTrue(button("album.overview").waitForExistence(timeout: 5))
        try capture("roll-divider")
        tap("album.overview")
        XCTAssertTrue(button("album.proof.2").waitForExistence(timeout: 5))
        try capture("practice-grid")
        tap("album.proof.2")
        waitFor(counter, "label", "02 / 02")
        drag(190)
        waitFor(counter, "label", "01 / 02")
        tap("viewer.zoom")
        tap("viewer.back")
        XCTAssertTrue(app.staticTexts["album.coach.tools"].firstMatch.waitForExistence(timeout: 5))
        try capture("roll-tools")
        tap("album.page.2")
        waitFor(counter, "label", "02 / 04")
        XCTAssertTrue(app.staticTexts["album.coach.browse"].firstMatch.waitForExistence(timeout: 5))
        try capture("roll-browse")
        drag(-36)
        waitFor(counter, "label", "02 / 04")
        drag(-195)
        waitFor(counter, "label", "03 / 04")
        drag(195)
        waitFor(counter, "label", "02 / 04")
        tap("viewer.fullscreen")
        drag(-195)
        tap("viewer.exitFullScreen")
        waitFor(counter, "label", "03 / 04")
        let flick = app.coordinate(withNormalizedOffset: CGVector(dx: 0.18, dy: 0.46))
        for _ in 0..<2 {
            flick.press(forDuration: 0.03, thenDragTo: flick.withOffset(CGVector(dx: 175, dy: 0)),
                        withVelocity: 1450, thenHoldForDuration: 0)
        }
        waitFor(counter, "label", "01 / 04")
        tap("viewer.back")
        let menu = app.buttons.matching(identifier: "album.rollMenu").element(boundBy: 1)
        XCTAssertTrue(menu.waitForExistence(timeout: 4))
        menu.tap()
        XCTAssertTrue(button("album.contact").waitForExistence(timeout: 5))
        tap("album.contact")
        XCTAssertTrue(button("contact.frame.2").waitForExistence(timeout: 12))
        tap("contact.back")
        XCTAssertTrue(menu.waitForExistence(timeout: 6))
        menu.tap()
        tap("album.exportRoll")
        tap("export.save")
        XCTAssertTrue(app.staticTexts["4 张 · 保留片边"].waitForExistence(timeout: 25))
        tap("export.dismiss")
        let saved = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label CONTAINS %@", "album.openRoll", "已导出"))
        XCTAssertTrue(saved.firstMatch.waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 0.55)
        try capture("export-seal")
        tap("照片")
        let tile = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "album.photo.")).firstMatch
        XCTAssertTrue(tile.waitForExistence(timeout: 5))
        tile.tap()
        waitFor(counter, "label", "01 / 09")
        tap("viewer.favorite")
        drag(-195)
        waitFor(counter, "label", "02 / 09")
        drag(-195)
        waitFor(counter, "label", "03 / 09, 已导出")
        tap("viewer.favorite")
        tap("viewer.back")
        tap("精选")
        XCTAssertTrue(tile.waitForExistence(timeout: 5))
        tile.tap()
        waitFor(counter, "label", "01 / 02")
        drag(-195)
        waitFor(counter, "label", "02 / 02, 已导出")
        tap("viewer.back")
        toggleAlbumExperiment("albumFavorites", enable: false)
        XCTAssertFalse(button("精选").exists)
        XCTAssertTrue(button("album.overview").waitForExistence(timeout: 5))
        toggleAlbumExperiment("albumFavorites", enable: true)
        tap("精选")
        XCTAssertTrue(tile.waitForExistence(timeout: 5))
        tile.tap()
        waitFor(counter, "label", "01 / 02")
        tap("viewer.back")
        tap("album.close")
    }

    func testReleaseNotesSwipe() throws {
        tap("camera.settings")
        XCTAssertTrue(button("settings.bodyHistory").waitForExistence(timeout: 4))
        XCTAssertFalse(app.switches["settings.strict"].exists)
        #if DATA_UI
        try guidePhoto("settings")
        #endif
        tap("settings.bodyHistory")
        XCTAssertTrue(button("body.enlarge").waitForExistence(timeout: 4))
        tap("header.close")
        tap("settings.section.shooting")
        XCTAssertTrue(app.switches["settings.strict"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.switches["settings.location"].exists)
        tap("header.close")
        tap("settings.backups")
        XCTAssertTrue(app.switches["backup.setup"].waitForExistence(timeout: 4))
        let scope = app.descendants(matching: .any)["备份范围"].firstMatch
        if !scope.isHittable { app.swipeUp() }
        XCTAssertTrue(scope.waitForExistence(timeout: 4))
        scope.tap()
        XCTAssertTrue(app.staticTexts["机身记录"].waitForExistence(timeout: 4))
        tap("header.close")
        XCTAssertTrue(button("settings.section.about").waitForExistence(timeout: 4))
        if !button("settings.section.about").isHittable { app.swipeUp() }
        tap("settings.section.about")
        let entry = button("更新记录")
        for _ in 0..<5 {
            if entry.isHittable { break }
            app.swipeUp()
        }
        tap("更新记录")
        let heading = app.staticTexts["这次更新了什么"].firstMatch
        XCTAssertTrue(heading.waitForExistence(timeout: 4))
        let left = heading.frame.minX
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.52, dy: 0.75))
        start.press(forDuration: 0.08, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -260)))
        let guide = app.staticTexts["Mark II 功能一览"].firstMatch
        XCTAssertTrue(guide.waitForExistence(timeout: 4))
        XCTAssertEqual(left, guide.frame.minX, accuracy: 1)
        let shooting = app.descendants(matching: .any)["装卷与拍摄"].firstMatch
        XCTAssertTrue(shooting.waitForExistence(timeout: 4))
        let location = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "记录拍摄位置")).firstMatch
        XCTAssertTrue(location.waitForExistence(timeout: 4))
        XCTAssertTrue(location.isHittable)
        shooting.tap()
        XCTAssertTrue(location.waitForNonExistence(timeout: 3))
        shooting.tap()
        XCTAssertTrue(location.waitForExistence(timeout: 4))
        tap("知道了")
    }

    func testLoadedRollModeChange() {
        tap("camera.latch", timeout: 12)
        XCTAssertTrue(button("load.insert").waitForExistence(timeout: 6))
        XCTAssertFalse(app.descendants(matching: .any)["load.strict"].exists)
        tap("load.insert")
        shutter("请过片")
        for previous in ["1", "0"] {
            tap("camera.latch")
            if previous == "1" {
                XCTAssertFalse(button("confirm.accept").exists)
            } else {
                XCTAssertTrue(button("confirm.accept").waitForExistence(timeout: 4))
                tap("confirm.cancel")
            }
            tap("camera.settings")
            tap("settings.section.shooting")
            let strict = app.switches["settings.strict"].firstMatch
            waitFor(strict, "value", previous)
            strict.tap()
            waitFor(strict, "value", previous == "1" ? "0" : "1")
            XCTAssertTrue(strict.label.contains(previous == "1" ? "可提前卸卷" : "拍满后才能卸卷"), strict.label)
            tap("header.close")
            tap("合上")
            shutter("请过片")
        }
        tap("camera.latch")
        XCTAssertFalse(button("confirm.accept").exists)
    }

    func testOptionalUnload() {
        shutter("第 2 格 · 可拍")
        tap("camera.settings")
        tap("settings.section.shooting")
        let strict = app.switches["settings.strict"].firstMatch
        XCTAssertTrue(strict.waitForExistence(timeout: 5))
        XCTAssertTrue(strict.label.contains("严格模式") && strict.label.contains("拍满后才能卸卷"), strict.label)
        waitFor(strict, "value", "1")
        strict.tap()
        waitFor(strict, "value", "0")
        XCTAssertTrue(strict.label.contains("可提前卸卷，剩余格数作废"), strict.label)
        tap("header.close")
        tap("合上")
        tap("camera.latch")
        assertCovered("camera.shutter")
        tap("confirm.cancel")
        shutter("第 2 格 · 可拍")
        tap("camera.latch")
        waitFor(button("confirm.accept"), "label", "卸卷")
        tap("confirm.accept")
        XCTAssertTrue(button("lab.send").waitForExistence(timeout: 5))
    }

    #if DATA_UI
    // XCTest may end the activated app between runs. Retry in the same UI session.
    private func releaseTestBlocker() throws {
        let checkpoint = URL.documentsDirectory.appendingPathComponent("retry.request")
        try Data().write(to: checkpoint, options: .atomic)
        let deadline = Date().addingTimeInterval(20)
        while FileManager.default.fileExists(atPath: checkpoint.path) {
            guard Date() < deadline else { return XCTFail("Missing host storage verification") }
            Thread.sleep(forTimeInterval: 0.1)
        }
    }

    func testWriteFailureThenRetry() throws {
        testStrictAndWriteFailure()
        try releaseTestBlocker()
        testRetryAndSelection()
    }

    func testResumeUnwrittenPrints() throws {
        tap("camera.album")
        tap("album.rollMenu")
        tap("album.exportRoll")
        tap("export.save")
        XCTAssertTrue(button("export.resume").waitForExistence(timeout: 25))
        XCTAssertEqual(button("export.resume").label, "继续导出 1 张")
        try releaseTestBlocker()
        tap("export.resume")
        XCTAssertTrue(app.staticTexts["4 张 · 保留片边"].waitForExistence(timeout: 25))
        tap("export.dismiss")
    }

    func testRetryPrintRecord() throws {
        tap("camera.album")
        tap("album.rollMenu")
        tap("album.exportRoll")
        waitFor(button("export.save"), "label", "导出 4 张")
        tap("export.save")
        XCTAssertTrue(button("export.checkpoint").waitForExistence(timeout: 25))
        XCTAssertFalse(button("export.resume").exists)
        try releaseTestBlocker()
        tap("export.checkpoint")
        XCTAssertTrue(app.staticTexts["4 张 · 保留片边"].waitForExistence(timeout: 25))
        tap("export.dismiss")
    }

    func testPhotoAssignment() throws {
        func shot(_ name: String) throws {
            Thread.sleep(forTimeInterval: 0.45)
            try XCUIScreen.main.screenshot().pngRepresentation.write(
                to: URL.documentsDirectory.appendingPathComponent("layout-play-" + name + ".png"))
        }
        func setAssignments(_ enabled: Bool) throws {
            tap("camera.settings", timeout: 10)
            let entry = button("settings.section.experiments")
            XCTAssertTrue(entry.waitForExistence(timeout: 5))
            if !entry.isHittable || entry.frame.maxY > app.frame.maxY - 44 { app.swipeUp() }
            tap("settings.section.experiments")
            let toggle = app.switches["settings.assignments"].firstMatch
            XCTAssertTrue(toggle.waitForExistence(timeout: 5))
            waitFor(toggle, "value", enabled ? "0" : "1")
            toggle.tap()
            waitFor(toggle, "value", enabled ? "1" : "0")
            if enabled { try shot("settings") }
            tap("header.close")
            tap("header.close")
        }
        tap("camera.album", timeout: 12)
        tap("album.page.1")
        tap("viewer.pickup")
        tap("pickup.returnTicket")
        XCTAssertTrue(button("pickup.returnTicket").label.contains("本来以为已经拍完了"))
        try shot("ticket")
        tap("header.close")
        tap("viewer.back")
        tap("album.close")
        tap("camera.latch")
        XCTAssertTrue(button("load.insert").waitForExistence(timeout: 6))
        XCTAssertFalse(button("load.assignment").exists)
        tap("header.close")
        try setAssignments(true)
        tap("camera.latch")
        XCTAssertTrue(button("load.assignment").waitForExistence(timeout: 6))
        if !button("load.assignment").isHittable { app.swipeUp() }
        tap("load.assignment")
        try shot("picker")
        tap("assignment.walk")
        tap("load.insert")
        shutter("请过片")
        rotate("camera.wind", winding: true, windStatus: "请过片")
        shutter("第 1 格 · 可拍")
        tap("camera.counter")
        XCTAssertTrue(app.staticTexts["左格 · 想带你去的地方"].waitForExistence(timeout: 4))
        tap("camera.assignment.pause")
        XCTAssertFalse(app.staticTexts["左格 · 想带你去的地方"].exists)
        tap("camera.assignment.pause")
        tap("camera.status.close")
        tap("camera.shutter")
        shutter("请过片")
        tap("camera.counter")
        XCTAssertTrue(app.staticTexts["右格 · 想多待一会儿的理由"].waitForExistence(timeout: 4))
        try shot("counter")
        tap("camera.status.close")
        try setAssignments(false)
        app.terminate()
        app.launch()
        tap("camera.counter", timeout: 12)
        XCTAssertTrue(button("camera.status.close").waitForExistence(timeout: 5))
        XCTAssertFalse(button("camera.assignment.pause").exists)
        XCTAssertFalse(app.staticTexts["右格 · 想多待一会儿的理由"].exists)
        tap("camera.status.close")
        try setAssignments(true)
        tap("camera.counter")
        XCTAssertTrue(app.staticTexts["右格 · 想多待一会儿的理由"].waitForExistence(timeout: 4))
    }

    func testTailAndMX() {
        for frame in 13...14 {
            shutter("可倒片，也可以再试着过片")
            rotate("camera.wind", winding: true, windStatus: "可倒片，也可以再试着过片")
            shutter("第 \(frame) 格 · 可拍")
            if frame == 14 {
                tap("camera.mx")
                tap("camera.shutter")
                shutter("无需过片，再拍一次")
                let crank = button("camera.rewind")
                XCTAssertFalse(crank.exists && crank.isEnabled, "Rewind must be unavailable during MX")
            }
            tap("camera.shutter")
        }
        shutter("胶卷已满，请倒片")
        tap("camera.counter")
        XCTAssertTrue(app.staticTexts["已拍 14 / 12 格"].waitForExistence(timeout: 5))
        tap("camera.status.close")
        rotate("camera.rewind", winding: false)
        shutter("请装卷")
        XCTAssertFalse(button("lab.send").exists)
    }
    #endif

    func testStrictAndWriteFailure() {
        XCTAssertNotNil(UIImage(systemName: "camera.macro"))
        shutter("请过片")
        tap("camera.latch")
        XCTAssertFalse(button("confirm.accept").exists)
        tap("camera.shutter")
        shutter("请过片")
        rotate("camera.wind", winding: true)
        shutter("第 1 格 · 可拍")
        tap("camera.shutter")
        XCTAssertTrue(button("confirm.accept").waitForExistence(timeout: 5))
    }

    func testRetryAndSelection() {
        waitFor(button("confirm.accept"), "label", "返回取景")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "写入失败")).firstMatch.exists)
        try? guidePhoto("write-error")
        tap("confirm.accept")
        shutter("第 1 格 · 可拍")
        XCTAssertFalse(button("confirm.accept").exists)
        tap("camera.shutter")
        shutter("请过片")
        tap("camera.latch")
        XCTAssertFalse(button("confirm.accept").exists)
        tap("camera.album")
        tap("album.page.2")
        assertCovered("album.settings")
        tap("album.frame.4")
        waitFor(button("viewer.export"), "label", "导出右格")
        tap("viewer.export")
        assertCovered("viewer.next")
        tap("export.dismiss")
        tap("viewer.zoom")
        let counter = app.staticTexts["viewer.count"].firstMatch
        waitFor(counter, "label", "04 / 07")
        tap("viewer.next")
        waitFor(counter, "label", "05 / 07")
        waitFor(button("viewer.export"), "label", "导出左格")
        tap("viewer.export")
        tap("export.save")
        // Includes image composition and the asynchronous Photos transaction.
        waitFor(button("export.dismiss"), "label", "完成", timeout: 25)
        tap("export.dismiss")
        tap("viewer.next")
        tap("viewer.next")
        waitFor(counter, "label", "07 / 07")
        tap("viewer.zoom")
        waitFor(button("viewer.export"), "label", "导出单格")
        XCTAssertFalse(button("viewer.next").isEnabled)
    }

    func testMXKeepAndResume() {
        shutter("请过片")
        tap("camera.mx")
        waitFor(button("camera.mx"), "value", "单次曝光")
        rotate("camera.wind", winding: true)
        for value in ["双曝已开启", "单次曝光", "双曝已开启"] {
            tap("camera.mx")
            waitFor(button("camera.mx"), "value", value)
        }
        tap("camera.shutter")
        shutter("无需过片，再拍一次")
        tap("camera.mx")
        tap("confirm.cancel")
        shutter("无需过片，再拍一次")
        tap("camera.mx")
        tap("confirm.accept")
        shutter("请过片")
        rotate("camera.wind", winding: true)
        shutter("第 2 格 · 可拍")
        tap("camera.mx")
        tap("camera.shutter")
        shutter("无需过片，再拍一次")
    }

    func testMXFinishAndExport() {
        shutter("无需过片，再拍一次")
        tap("camera.mode")
        tap("camera.shutter")
        shutter("已拍满，请转动左上倒片钮")
        rotate("camera.rewind", winding: false)
        shutter("请装卷")
        XCTAssertFalse(button("lab.send").exists)
        tap("camera.lab")
        tap("lab.send")
        let alert = XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch
        if alert.waitForExistence(timeout: 4) {
            let decline = alert.buttons.matching(NSPredicate(format: "label IN %@",
                ["不允许", "Don’t Allow", "Don't Allow"])).firstMatch
            XCTAssertTrue(decline.exists)
            decline.tap()
        }
        tap("lab.rush")
        tap("confirm.accept")
        tap("lab.collect", timeout: 12)
        tap("viewer.export", timeout: 40)
        tap("export.save")
        waitFor(button("export.dismiss"), "label", "完成")
        XCTAssertTrue(app.staticTexts["1 张 · 保留片边"].exists)
    }

    func testSingleAfterMX() {
        shutter("请装卷")
        tap("camera.latch")
        tap("load.capacity.12")
        tap("load.insert")
        shutter("请过片")
        rotate("camera.wind", winding: true)
        shutter("第 1 格 · 可拍")
        waitFor(button("camera.mx"), "value", "单次曝光")
        tap("camera.shutter")
        shutter("请过片")
    }

    func testDeniedRollExport() {
        tap("camera.album")
        tap("album.rollMenu")
        tap("album.exportRoll")
        tap("export.dismiss")
        tap("album.rollMenu")
        tap("album.exportRoll")
        tap("export.save")
        XCTAssertTrue(app.staticTexts["请在设置中允许添加照片"].waitForExistence(timeout: 12))
        XCTAssertTrue(button("前往设置").exists)
        tap("export.dismiss")
    }

    private func waitForContactSheet() {
        let export = button("album.exportRoll")
        waitFor(export, "label", "已全部导出")
        XCTAssertFalse(export.isEnabled)
        let action = button("album.contact")
        let expected = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label IN %@", ["整卷接触印样", "整卷接触印样, 新功能"]),
            object: action)
        XCTAssertEqual(XCTWaiter.wait(for: [expected], timeout: 6), .completed, action.label)
    }

    func testGrantedRollExport() {
        tap("camera.album")
        tap("album.rollMenu")
        tap("album.exportRoll")
        tap("export.save")
        XCTAssertTrue(app.staticTexts["4 张 · 保留片边"].waitForExistence(timeout: 25))
        tap("export.dismiss")
        tap("album.rollMenu")
        waitForContactSheet()
    }

    func testAlbumFavorites() throws {
        tap("camera.album", timeout: 12)
        func capture(_ name: String) throws {
            Thread.sleep(forTimeInterval: 0.45)
            try XCUIScreen.main.screenshot().pngRepresentation.write(to:
                URL.documentsDirectory.appendingPathComponent("layout-edge-\(name).png"))
        }
        Thread.sleep(forTimeInterval: 0.45)
        let shot = XCUIScreen.main.screenshot()
        try shot.pngRepresentation.write(to: URL.documentsDirectory.appendingPathComponent("layout-edge-rolls.png"))
        let first = button("album.page.1").frame
        let screen = shot.image
        let ratio = CGFloat(try XCTUnwrap(screen.cgImage).width) / app.frame.width
        let rect = first.applying(CGAffineTransform(scaleX: ratio, y: ratio)).integral
        let crop = try XCTUnwrap(screen.cgImage?.cropping(to: rect))
        try XCTUnwrap(UIImage(cgImage: crop).pngData()).write(to:
            URL.documentsDirectory.appendingPathComponent("layout-ascending.png"))
        tap("album.overview")
        XCTAssertTrue(button("album.proof.1").waitForExistence(timeout: 6))
        try capture("overview")
        tap("album.proof.1")
        waitFor(button("viewer.favorite"), "label", "收藏两格")
        tap("viewer.favorite")
        waitFor(button("viewer.favorite"), "label", "移出两格")
        tap("viewer.back")
        tap("精选")
        tap("album.exportFavorites")
        tap("export.save")
        XCTAssertTrue(app.staticTexts["3 张 · 保留片边"].waitForExistence(timeout: 25))
        tap("export.dismiss")
        let export = button("album.exportFavorites")
        XCTAssertTrue(export.waitForExistence(timeout: 8))
        XCTAssertFalse(export.isEnabled)
        try capture("favorites")
        tap("album.photo.1")
        XCTAssertTrue(button("viewer.stereo").waitForExistence(timeout: 8))
        try capture("single")
        waitFor(button("viewer.back"), "label", "精选")
        let forward = button("viewer.next").isEnabled
        tap(forward ? "viewer.next" : "viewer.previous")
        waitFor(button("viewer.favorite"), "label", "移出精选")
        tap("viewer.back")
        tap("album.photo.1")
        tap("viewer.zoom")
        try capture("spread")
        tap("viewer.back")
        tap("照片")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "album.photo.")).firstMatch.waitForExistence(timeout: 8))
        try capture("photos")
        let segment = button("照片").frame
        let photo = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "album.photo.")).firstMatch
        let photoTop = photo.frame.minY
        photo.tap()
        waitFor(button("viewer.back"), "label", "照片")
        tap("viewer.back")
        XCTAssertTrue(photo.waitForExistence(timeout: 6))
        XCTAssertEqual(photo.frame.minY, photoTop, accuracy: 1)
        for label in ["胶卷", "精选", "照片", "精选", "胶卷", "照片", "胶卷"] {
            tap(label)
            let content = label == "胶卷" ? button("album.page.1") : label == "精选" ? export : photo
            XCTAssertTrue(content.waitForExistence(timeout: 6))
            XCTAssertTrue(button(label).isSelected)
            XCTAssertEqual(button(label).frame.midY, segment.midY, accuracy: 1)
            if label == "胶卷" {
                XCTAssertEqual(content.frame.minY, first.minY, accuracy: 1)
            } else if label == "照片" {
                XCTAssertEqual(content.frame.minY, photoTop, accuracy: 1)
            }
        }
        try capture("returned")
        // Stop between rows. Restoring only the first visible ID loses the fractional offset.
        func scrollPartway() {
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.79))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.38))
            start.press(forDuration: 0.08, thenDragTo: end, withVelocity: 440, thenHoldForDuration: 0.35)
        }
        scrollPartway()
        try capture("rollsScrolled")
        let menu = button("album.rollMenu")
        let rollName = try XCTUnwrap(menu.value as? String)
        let rollY = menu.frame.midY
        tap("照片")
        scrollPartway()
        try capture("photosScrolled")
        // Lazy grids can retain offscreen accessibility elements. Compare the visible grid itself.
        func visibleGrid(_ name: String) throws -> Data {
            let url = URL.documentsDirectory.appendingPathComponent("layout-edge-\(name).png")
            let cg = try XCTUnwrap(UIImage(contentsOfFile: url.path)?.cgImage)
            let area = CGRect(x: 0, y: app.frame.height * 0.25, width: app.frame.width - 10,
                              height: app.frame.height * 0.6)
            let grid = try XCTUnwrap(cg.cropping(to: area.applying(CGAffineTransform(scaleX: ratio, y: ratio)).integral))
            return try XCTUnwrap(UIImage(cgImage: grid).pngData())
        }
        XCTAssertNotEqual(try visibleGrid("photos"), try visibleGrid("photosScrolled"))
        tap("精选")
        tap("胶卷")
        try capture("rollsRestored")
        XCTAssertEqual(menu.value as? String, rollName)
        XCTAssertEqual(menu.frame.midY, rollY, accuracy: 1)
        XCTAssertEqual(button("胶卷").frame.midY, segment.midY, accuracy: 1)
        tap("照片")
        try capture("photosRestored")
        XCTAssertEqual(try visibleGrid("photosScrolled"), try visibleGrid("photosRestored"))
        XCTAssertEqual(try visibleGrid("rollsScrolled"), try visibleGrid("rollsRestored"))
        XCTAssertEqual(button("照片").frame.midY, segment.midY, accuracy: 1)
    }

    func testHundredRollFilter() throws {
        tap("camera.album")
        waitFor(button("album.rollMenu"), "value", "QA-099")
        #if DATA_UI
        for page in 1...2 {
            let tile = button("album.page.\(page)")
            XCTAssertTrue(tile.waitForExistence(timeout: 5))
            try tile.screenshot().pngRepresentation.write(to:
                URL.documentsDirectory.appendingPathComponent("layout-cold-\(page).png"))
        }
        #endif
        tap("album.rollMenu")
        tap("clip.start")
        try captureClip("picking")
        tap("clip.frame.1")
        let second = app.buttons.matching(identifier: "clip.frame.2").element(boundBy: 1)
        XCTAssertTrue(second.waitForExistence(timeout: 4))
        second.tap()
        try captureClip("selected")
        tap("clip.done")
        XCTAssertTrue(button("clip.photo.1").waitForExistence(timeout: 5))
        func captureClip(_ name: String) throws {
            Thread.sleep(forTimeInterval: 0.5)
            try XCUIScreen.main.screenshot().pngRepresentation.write(to:
                URL.documentsDirectory.appendingPathComponent("layout-clip-\(name).png"))
        }
        try captureClip("desk")
        XCTAssertGreaterThanOrEqual(button("clip.pick").frame.minY, button("clip.photo.0").frame.maxY)
        tap("clip.loupe")
        try captureClip("loupe")
        tap("clip.photo.1")
        try captureClip("lensMoved")
        tap("clip.loupe")
        tap("clip.photo.0")
        tap("viewer.next")
        try captureClip("single")
        XCTAssertFalse(button("viewer.export").exists)
        XCTAssertTrue(button("viewer.clipOriginal").exists)
        waitFor(button("viewer.back"), "label", "选片夹")
        tap("viewer.clipOriginal")
        waitFor(button("viewer.export"), "label", "导出右格")
        tap("viewer.back")
        tap("clip.organize")
        try captureClip("organize")
        tap("clip.organize")
        tap("clip.close")
        waitFor(button("clip.open"), "value", "2")
        XCTAssertTrue(app.staticTexts["100 卷"].exists)
        try captureClip("rail")
        XCTAssertGreaterThan(button("clip.open").frame.minX, app.staticTexts["100 卷"].firstMatch.frame.maxX)
        tap("album.filter")
        let clipFilter = app.descendants(matching: .any)["filter.clip"].firstMatch
        XCTAssertTrue(clipFilter.waitForExistence(timeout: 4))
        clipFilter.tap()
        waitFor(button("filter.apply"), "label", "查看 2 卷 · 2 张")
        tap("filter.apply")
        try captureClip("filter")
        tap("album.filterSummary")
        tap("filter.clear")
        tap("filter.apply")
        waitFor(button("album.rollMenu"), "value", "QA-099")
        tap("clip.open")
        tap("clip.singles")
        XCTAssertTrue(button("clip.singles.save").waitForExistence(timeout: 5))
        tap("clip.singles.close")
        tap("clip.output")
        XCTAssertTrue(app.images["clip.printPreview"].waitForExistence(timeout: 20))
        try captureClip("print")
        tap("clip.export")
        XCTAssertTrue(app.descendants(matching: .any)["clip.saved"].firstMatch.waitForExistence(timeout: 25))
        tap("clip.dismiss")
        tap("clip.close")
        app.swipeUp()
        app.swipeDown()
        tap("album.filter")
        tap("filter.stock.kodak_portra_400")
        waitFor(button("filter.apply"), "label", "查看 50 卷 · 415 张")
        tap("最早显影")
        tap("filter.apply")
        waitFor(button("album.rollMenu"), "value", "QA-000")
        tap("album.page.1")
        XCTAssertTrue(button("viewer.export").waitForExistence(timeout: 8))
    }

    func testAlbumTools() {
        tap("camera.album")
        tap("album.filter")
        tap("filter.stock.kodak_portra_400")
        tap("filter.apply")
        tap("album.rollMenu")
        tap("胶卷命名")
        let title = app.textFields["album.name"]
        XCTAssertTrue(title.waitForExistence(timeout: 3))
        title.tap()
        title.typeText("Kyoto")
        tap("保存")
        waitFor(button("album.rollMenu"), "value", "Kyoto")
        tap("album.filter")
        tap("filter.clear")
        tap("filter.apply")
        tap("album.rollMenu")
        tap("单卷归档")
        let save = button("archive.run")
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        XCTAssertFalse(save.isEnabled)
        for key in ["archive.password", "archive.confirm"] {
            let field = app.secureTextFields[key]
            field.tap()
            field.typeText("trip2026")
        }
        XCTAssertTrue(save.isEnabled)
        save.tap()
        // The system document picker may follow the simulator language.
        let store = app.buttons.matching(NSPredicate(format: "label IN %@", ["存储", "Save"])).firstMatch
        XCTAssertTrue(store.waitForExistence(timeout: 10))
        store.tap()
        XCTAssertTrue(app.staticTexts["归档已保存"].waitForExistence(timeout: 10))
        tap("完成")
        tap("album.rollMenu")
        tap("album.deleteRoll")
        tap("confirm.accept")
        tap("album.settings")
        let restore = button("settings.restoreArchive")
        XCTAssertTrue(restore.waitForExistence(timeout: 5))
        for _ in 0..<3 where !restore.isHittable || restore.frame.maxY > app.frame.maxY - 30 { app.swipeUp() }
        restore.tap()
        tap("archive.pick")
        let file = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "HALF CAM - ")).firstMatch
        // Fresh simulators can open Files on an empty Recents tab after export.
        if !file.waitForExistence(timeout: 2) {
            let browse = app.buttons.matching(NSPredicate(format: "label IN %@", ["浏览", "Browse"])).firstMatch
            if browse.waitForExistence(timeout: 3) { browse.tap() }
            if !file.waitForExistence(timeout: 2) {
                let local = app.descendants(matching: .any).matching(NSPredicate(
                    format: "label IN %@", ["我的 iPhone", "我的iPhone", "On My iPhone", "我的 iPad", "On My iPad"]
                )).firstMatch
                if local.waitForExistence(timeout: 3) { local.tap() }
            }
        }
        XCTAssertTrue(file.waitForExistence(timeout: 10))
        file.tap()
        let field = app.secureTextFields["archive.password"]
        XCTAssertTrue(field.waitForExistence(timeout: 6))
        field.tap()
        field.typeText("trip2026")
        tap("archive.run")
        XCTAssertTrue(app.staticTexts["胶卷已恢复到相册"].waitForExistence(timeout: 10))
    }

    func testContactOdd() {
        tap("camera.album")
        tap("album.rollMenu")
        tap("album.exportRoll")
        tap("export.contact")
        tap("contact.frame.7")
        tap("contact.frame.3")
        #if DATA_UI
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL.documentsDirectory.appendingPathComponent("layout-contact.png"))
        #endif
        tap("contact.clear")
        XCTAssertTrue(app.alerts["清除 2 个圈？"].waitForExistence(timeout: 4))
        tap("清除全部圈选")
        XCTAssertTrue(button("contact.undo").waitForExistence(timeout: 4))
        XCTAssertFalse(button("contact.clear").exists)
        tap("contact.undo")
        XCTAssertTrue(button("contact.frame.7").isSelected)
        XCTAssertTrue(button("contact.frame.3").isSelected)
        tap("contact.clear")
        tap("清除全部圈选")
        tap("contact.zoom")
        tap("contact.zoom")
        tap("contact.frame.2")
        tap("contact.frame.7")
        XCTAssertTrue(button("contact.frame.2").isSelected)
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let from = button("contact.frame.2").frame
        let to = button("contact.frame.7").frame
        let begin = origin.withOffset(CGVector(dx: from.midX, dy: from.midY))
        let end = origin.withOffset(CGVector(dx: to.midX, dy: to.midY))
        tap("contact.pen")
        begin.press(forDuration: 0.15, thenDragTo: end)
        XCTAssertTrue(button("contact.strokeUndo").isEnabled)
        tap("contact.strokeUndo")
        XCTAssertFalse(button("contact.strokeUndo").isEnabled)
        begin.press(forDuration: 0.15, thenDragTo: end)
        tap("contact.pen")
        tap("contact.tape")
        tap("摆放")
        let paper = app.otherElements["contact.tapePlacement"]
        XCTAssertTrue(paper.waitForExistence(timeout: 4))
        let angle = app.sliders["contact.tapeAngle"]
        let initialAngle = angle.normalizedSliderPosition
        paper.rotate(.pi / 4, withVelocity: 1.5)
        XCTAssertGreaterThan(abs(angle.normalizedSliderPosition - initialAngle), 0.1)
        paper.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.3)).tap()
        tap("键盘输入")
        let note = app.textFields["contact.note"].firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 4))
        note.tap()
        note.typeText("Dec 20")
        tap("contact.applyTape")
        let label = button("contact.label")
        XCTAssertTrue(label.waitForExistence(timeout: 4))
        XCTAssertLessThan(label.frame.midX, app.frame.midX)
        tap("contact.share")
        XCTAssertTrue(button("contact.systemShare").waitForExistence(timeout: 5))
        tap("主图与印样")
        tap("9:16")
        tap("原版印样")
        tap("header.close")
        tap("contact.save")
        waitFor(button("contact.back"), "label", "完成")
        XCTAssertTrue(app.staticTexts["1 张"].exists)
        tap("contact.back")
        tap("album.rollMenu")
        tap("album.deleteRoll")
        XCTAssertTrue(button("confirm.exportFirst").waitForExistence(timeout: 4))
        tap("confirm.cancel")
    }

    func testContactLong() {
        tap("camera.album")
        tap("album.rollMenu")
        waitForContactSheet()
        tap("album.contact")
        XCTAssertTrue(button("contact.frame.2").waitForExistence(timeout: 10))
        XCTAssertTrue(button("contact.frame.2").isSelected)
        XCTAssertTrue(button("contact.frame.7").isSelected)
        tap("contact.frame.9", timeout: 10)
        tap("contact.next")
        tap("contact.frame.72", timeout: 10)
        tap("contact.clear")
        XCTAssertTrue(app.alerts["清除两页共 4 个圈？"].waitForExistence(timeout: 4))
        tap("取消")
        XCTAssertTrue(button("contact.frame.72").isSelected)
        tap("contact.clear")
        tap("清除全部圈选")
        XCTAssertFalse(button("contact.frame.72").isSelected)
        tap("contact.undo")
        XCTAssertTrue(button("contact.frame.72").isSelected)
        tap("contact.previous")
        XCTAssertTrue(button("contact.frame.9").waitForExistence(timeout: 10))
        XCTAssertTrue(button("contact.frame.9").isSelected)
        tap("contact.save")
        XCTAssertTrue(app.staticTexts["2 张"].waitForExistence(timeout: 25))
    }

    func testContactMissingLastFrame() {
        tap("camera.album")
        tap("album.rollMenu")
        tap("album.contact")
        XCTAssertTrue(button("contact.frame.1").waitForExistence(timeout: 10))
        tap("contact.save")
        XCTAssertTrue(app.staticTexts["导出未完成，请重试"].waitForExistence(timeout: 25))
        XCTAssertTrue(button("重试").exists)
    }

    func testAddOnStorageNotices() throws {
        tap("camera.settings")
        tap("settings.membership")
        let paper = button("membership.paper5")
        for _ in 0..<5 {
            if paper.exists && paper.frame.maxY <= app.frame.maxY - 135 { break }
            app.swipeUp()
        }
        XCTAssertTrue(paper.waitForExistence(timeout: 5))
        XCTAssertTrue(paper.label.contains("iCloud") && paper.label.contains("相纸"), paper.label)
        let tickets = button("membership.tickets3")
        XCTAssertTrue(tickets.label.contains("iCloud"), tickets.label)
        XCTAssertTrue(tickets.label.contains("本月赠券剩余") && tickets.label.contains("加购加急券剩余张数"), tickets.label)
        XCTAssertTrue(paper.label.contains("本月剩余") && paper.label.contains("加购立体相纸剩余枚数"), paper.label)
        try guidePhoto("add-ons")
        tap("合上")
        tap("合上")
        XCTAssertTrue(button("camera.shutter").waitForExistence(timeout: 5))
    }

    func testProtectedDelete() {
        tap("camera.album")
        tap("album.rollMenu")
        tap("album.deleteRoll")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "还有 4 张未导出")).firstMatch.waitForExistence(timeout: 4))
        tap("confirm.cancel")
        tap("album.rollMenu")
        tap("album.deleteRoll")
        tap("confirm.exportFirst")
        tap("export.dismiss")
        tap("album.rollMenu")
        tap("album.deleteRoll")
        tap("confirm.exportFirst")
        tap("export.save")
        waitFor(button("export.dismiss"), "label", "完成", timeout: 25)
        tap("export.dismiss")
        tap("album.rollMenu")
        tap("album.deleteRoll")
        XCTAssertTrue(button("confirm.accept").waitForExistence(timeout: 4))
        XCTAssertFalse(button("confirm.exportFirst").exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "无法确认已导出的照片")).firstMatch.exists)
        try? guidePhoto("protected-delete")
        tap("confirm.archiveFirst")
        XCTAssertTrue(button("archive.run").waitForExistence(timeout: 5))
        tap("取消")
        tap("album.rollMenu")
        tap("album.deleteRoll")
        tap("confirm.accept")
    }

    func testDeniedGuide() throws {
        XCTAssertTrue(button("guide.load").waitForExistence(timeout: 12))
        Thread.sleep(forTimeInterval: 1)
        try XCUIScreen.main.screenshot().pngRepresentation.write(to:
            URL.documentsDirectory.appendingPathComponent("layout-compact.png"))
        tap("guide.load")
        XCTAssertTrue(button("guide.permission").waitForExistence(timeout: 6))
        try XCUIScreen.main.screenshot().pngRepresentation.write(to:
            URL.documentsDirectory.appendingPathComponent("layout-denied.png"))
        tap("guide.pause")
        tap("跳过引导")
        XCTAssertTrue(button("camera.settings").waitForExistence(timeout: 5))
        XCTAssertFalse(button("guide.load").exists)
    }

    #if DATA_UI
    private func guidePhoto(_ name: String) throws {
        try XCUIScreen.main.screenshot().pngRepresentation.write(to:
            URL.documentsDirectory.appendingPathComponent("layout-fresh-" + name + ".png"))
    }

    func testFreshGuide() throws {
        XCTAssertTrue(button("guide.load").waitForExistence(timeout: 12))
        Thread.sleep(forTimeInterval: 1)
        try guidePhoto("intro")
        tap("guide.updates")
        tap("查看全部更新")
        for title in ["记录拍摄位置", "RAW 9 解码", "更清晰的导出", "全库备份"] {
            let feature = app.descendants(matching: .any)
                .matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
            for _ in 0..<5 {
                if feature.exists && feature.isHittable { break }
                app.swipeUp()
            }
            XCTAssertTrue(feature.isHittable, title)
        }
        tap("知道了")
        tap("guide.load")
        XCTAssertTrue(app.staticTexts["guide.caption"].waitForExistence(timeout: 6))
        XCTAssertFalse(button("guide.insert").exists)
        XCTAssertTrue(button("camera.latch").isHittable)
        try guidePhoto("insert")
        tap("camera.latch")
        // The first load waits for audio preparation and each rendered latch phase.
        shutter("请过片", timeout: 25)
        try guidePhoto("wind")
        tap("camera.shutter")
        shutter("请过片")
        rotate("camera.wind", winding: true)
        shutter("第 1 格 · 可拍")
        try guidePhoto("first")
        try releaseTestBlocker()
        tap("camera.shutter")
        XCTAssertTrue(button("confirm.accept").waitForExistence(timeout: 6))
        try guidePhoto("failure")
        waitFor(button("confirm.accept"), "label", "返回取景")
        tap("confirm.accept")
        shutter("第 1 格 · 可拍")
        XCTAssertFalse(button("confirm.accept").exists)
    }

    func testResumeFreshGuide() throws {
        shutter("第 1 格 · 可拍")
        XCTAssertFalse(button("guide.load").exists)
        tap("camera.shutter")
        shutter("请过片", timeout: 25)
        try guidePhoto("left")
        tap("guide.pause")
        tap("稍后继续")
        tap("camera.settings")
        let entry = button("settings.guide")
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        if entry.frame.maxY > app.frame.maxY - 44 || !entry.isHittable { app.swipeUp() }
        tap("settings.guide")
        shutter("请过片")
        rotate("camera.wind", winding: true)
        shutter("第 2 格 · 可拍")
        try guidePhoto("second")
        tap("camera.shutter")
        shutter("已拍满，请转动左上倒片钮", timeout: 25)
        try guidePhoto("rewind")
        rotate("camera.rewind", winding: false)
        shutter("请装卷")
        XCTAssertFalse(button("lab.send").exists)
        try guidePhoto("darkbox")
        tap("camera.lab")
        XCTAssertTrue(button("lab.send").waitForExistence(timeout: 6))
        try guidePhoto("send")
        tap("lab.send")
        let timer = app.staticTexts["lab.countdown"].firstMatch
        XCTAssertTrue(timer.waitForExistence(timeout: 3))
        XCTAssertFalse(button("lab.collect").exists)
        try guidePhoto("processing")
        XCTAssertTrue(button("lab.collect").waitForExistence(timeout: 20))
        XCTAssertTrue(app.descendants(matching: .any)["lab.ready"].waitForExistence(timeout: 3))
        XCTAssertTrue(timer.waitForNonExistence(timeout: 3))
        XCTAssertTrue(button("lab.collect").isHittable)
        Thread.sleep(forTimeInterval: 0.6)
        try guidePhoto("collect")
        tap("lab.collect")
        XCTAssertTrue(button("viewer.export").waitForExistence(timeout: 40))
        Thread.sleep(forTimeInterval: 2)
        XCTAssertFalse(button("viewer.loadFirst").exists)
        waitFor(button("viewer.export"), "label", "导出对页")
        try guidePhoto("reveal")
        tap("viewer.export")
        waitFor(button("export.save"), "label", "导出 1 张")
        try guidePhoto("confirm")
        tap("export.save")
        XCTAssertTrue(button("前往设置").waitForExistence(timeout: 12))
        tap("export.dismiss")
        XCTAssertFalse(button("viewer.loadFirst").exists)
        waitFor(button("viewer.finish"), "label", "暂不导出")
    }

    func testSaveFreshGuide() throws {
        tap("viewer.export", timeout: 15)
        tap("export.dismiss")
        XCTAssertFalse(button("viewer.loadFirst").exists)
        tap("viewer.export")
        let border = app.descendants(matching: .any)["export.border"].firstMatch
        XCTAssertTrue(border.waitForExistence(timeout: 5))
        border.tap()
        try guidePhoto("clean")
        tap("export.save")
        XCTAssertTrue(app.staticTexts["导出完成"].firstMatch.waitForExistence(timeout: 20))
        waitFor(button("export.dismiss"), "label", "完成")
        tap("export.dismiss")
        XCTAssertTrue(button("viewer.loadFirst").waitForExistence(timeout: 8))
        try guidePhoto("saved")
    }

    func testFinishFreshGuide() throws {
        XCTAssertTrue(button("viewer.loadFirst").waitForExistence(timeout: 12))
        waitFor(button("viewer.exploreAlbum"), "label", "教我找照片")
        tap("viewer.exploreAlbum")
        func tip(_ phase: String) throws {
            XCTAssertTrue(app.staticTexts["album.coach." + phase].firstMatch.waitForExistence(timeout: 6), phase)
            Thread.sleep(forTimeInterval: 0.45)
            try guidePhoto(phase)
        }
        try tip("entry")
        XCTAssertFalse(app.staticTexts["打开后盖，装入胶片"].exists)
        tap("camera.album")
        try tip("list")
        tap("album.page.1")
        try tip("select")
        tap("album.frame.1")
        waitFor(button("viewer.export"), "label", "导出左格")
        try tip("single")
        XCTAssertFalse(button("viewer.stereo").exists)
        tap("album.frame.2")
        waitFor(button("viewer.export"), "label", "导出右格")
        tap("album.frame.2")
        waitFor(button("viewer.export"), "label", "再次导出对页")
        XCTAssertFalse(app.staticTexts["album.coach.single"].firstMatch.exists)
        tap("viewer.back")
        XCTAssertFalse(app.staticTexts["album.coach.list"].firstMatch.exists)
        tap("album.close")
        tap("camera.album")
        tap("album.page.1")
        XCTAssertTrue(button("viewer.export").waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["album.coach.select"].firstMatch.exists)
        tap("viewer.back")
        tap("album.close")
        tap("camera.latch")
        XCTAssertTrue(button("load.insert").waitForExistence(timeout: 6))
    }

    func testFirstStandardRollAfterGuide() {
        if !button("load.insert").waitForExistence(timeout: 2) {
            tap("camera.latch")
        }
        tap("load.capacity.12")
        tap("load.insert")
        shutter("请过片")
        XCTAssertFalse(app.staticTexts["guide.caption"].exists)
    }

    #endif

    func testGuideAndReturn() throws {
        func captureGuide(_ step: String) throws {
            try XCUIScreen.main.screenshot().pngRepresentation.write(to:
                URL.documentsDirectory.appendingPathComponent("layout-guide-" + step + ".png"))
        }
        tap("camera.settings")
        let guide = button("settings.guide")
        XCTAssertTrue(guide.waitForExistence(timeout: 5))
        // A few pixels of this row can be visible behind the home indicator.
        // Scroll the whole button into view even if XCTest reports a hit point.
        if guide.frame.maxY > app.frame.maxY - 44 || !guide.isHittable { app.swipeUp() }
        XCTAssertTrue(guide.isHittable)
        tap("settings.guide")
        XCTAssertTrue(button("guide.load").waitForExistence(timeout: 5))
        try captureGuide("load")
        tap("guide.load")
        tap("camera.latch")
        for index in 1...2 {
            // The second wind is available only once the first photo is on disk.
            shutter("请过片", timeout: index == 2 ? 25 : 6)
            if index == 1 { try captureGuide("wind") }
            rotate("camera.wind", winding: true)
            shutter("第 \(index) 格 · 可拍")
            tap("camera.shutter")
        }
        shutter("已拍满，请转动左上倒片钮", timeout: 25)
        rotate("camera.rewind", winding: false)
        tap("camera.lab")
        XCTAssertTrue(button("lab.send").waitForExistence(timeout: 5))
        try captureGuide("send")
        tap("lab.send")
        XCTAssertFalse(button("lab.send").exists)
        XCTAssertTrue(button("lab.collect").waitForExistence(timeout: 12))
        try captureGuide("ready")
        Thread.sleep(forTimeInterval: 0.66)
        try captureGuide("pulse")
        tap("lab.collect", timeout: 12)
        // The viewer is laid out behind the print before the handoff finishes.
        // Tap exactly once, as soon as the control can receive the event.
        let finish = button("viewer.finish")
        XCTAssertTrue(finish.waitForExistence(timeout: 35))
        let available = NSPredicate { object, _ in
            guard let control = object as? XCUIElement else { return false }
            return control.exists && control.isEnabled && control.isHittable
        }
        let ready = XCTNSPredicateExpectation(predicate: available, object: finish)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 3), .completed)
        assertCovered("camera.shutter")
        assertCovered("album.settings")
        finish.tap()
        shutter("请过片")
    }
}
