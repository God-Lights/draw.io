import XCTest

final class FlowTests: XCTestCase {
    private func shot(_ name: String) {
        try? FileManager.default.createDirectory(atPath: "/tmp/shots", withIntermediateDirectories: true)
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: "/tmp/shots/\(name).png"))
    }

    func testDrawAnimateAndSave() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .landscapeLeft
        let app = XCUIApplication()
        app.launch()
        let work = app.buttons["work"].firstMatch
        XCTAssertTrue(work.waitForExistence(timeout: 20))
        sleep(2)
        shot("1-gallery")
        work.tap()
        let canvas = app.descendants(matching: .any)["canvas"]
        XCTAssertTrue(canvas.waitForExistence(timeout: 20))
        func at(_ x: Double, _ y: Double) -> XCUICoordinate { canvas.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)) }
        func drag(_ a: (Double, Double), _ b: (Double, Double)) { at(a.0, a.1).press(forDuration: 0.05, thenDragTo: at(b.0, b.1)) }
        func ops(_ n: Int, _ why: String) { XCTAssertEqual(canvas.value as? String, "획 \(n)개", why) }

        app.staticTexts["count"].firstMatch.waitForExistence(timeout: 5)
        ops(5, "예시 첫 프레임")
        app.buttons["tool-pen"].tap()
        drag((0.25, 0.3), (0.4, 0.5)); ops(6, "펜")
        app.buttons["tool-marker"].tap()
        drag((0.65, 0.3), (0.8, 0.5)); ops(7, "마커")
        app.buttons["undo"].tap(); ops(6, "실행 취소")
        shot("2-draw")
        app.buttons["tool-cut"].tap()
        drag((0.25, 0.45), (0.4, 0.35)); ops(5, "획 지우개")
        app.buttons["tool-select"].tap()
        at(0.5, 0.21).tap()
        XCTAssertTrue(app.buttons["path"].waitForExistence(timeout: 5), "선택")
        app.buttons["all"].tap()
        sleep(1)
        shot("3-select")
        app.buttons["path"].tap()
        drag((0.35, 0.3), (0.7, 0.3))
        XCTAssertTrue(app.buttons["make-path"].isEnabled)
        shot("4-path")
        app.buttons["make-path"].tap()
        XCTAssertEqual(app.staticTexts["count"].label, "1 / 19")
        app.buttons["play"].tap()
        sleep(2)
        XCTAssertNotEqual(app.staticTexts["count"].label, "1 / 19", "재생")
        app.buttons["play"].tap()
        app.buttons["export"].tap()
        app.buttons["make"].tap()
        XCTAssertTrue(app.buttons["share"].waitForExistence(timeout: 60), "내보내기")
        shot("5-export")
        app.buttons["닫기"].tap()
        sleep(2)
        app.buttons["back"].tap()
        XCTAssertTrue(work.waitForExistence(timeout: 10))
        app.terminate()
        app.launch()
        XCTAssertTrue(work.waitForExistence(timeout: 20))
        work.tap()
        XCTAssertTrue(canvas.waitForExistence(timeout: 20))
        sleep(2)
        XCTAssertEqual(app.staticTexts["count"].label, "1 / 19", "자동 저장")
        XCUIDevice.shared.orientation = .portrait
        sleep(2)
        shot("6-portrait")
    }
}
