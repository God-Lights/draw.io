import AVFoundation
import ImageIO
import XCTest
@testable import FrameAnim

final class EngineTests: XCTestCase {
    private func line(_ kind: OpKind, _ a: CGPoint, _ b: CGPoint, _ size: CGFloat = 12, at: Double = 0, color: UInt32 = 0) -> Op {
        let pts = (0...40).map { i -> Pt in
            let t = CGFloat(i) / 40
            return Pt(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t, p: 0.6, t: 0)
        }
        return Op(kind, color: RGB(color), size: size, pts: pts, at: at, canvasWidth: 1600)
    }

    func testSampleFillAndOrientation() {
        let r = Raster(ops: Doc.sample().frames[3].ops, 1600, 900)
        XCTAssertEqual(r.pixel(800, 520), [242, 117, 44, 255])
        XCTAssertEqual(r.pixel(1300, 200)[3], 0)
        XCTAssertGreaterThan(r.pixel(800, 744)[3], 200)
        // 이미지로 복사해도 위아래가 뒤집히지 않는다.
        let copy = Raster(1600, 900)
        copy.draw(r.image())
        XCTAssertEqual(copy.pixel(800, 520), [242, 117, 44, 255])
        XCTAssertEqual(copy.pixel(800, 380)[3], 0)
    }

    func testFillKeepsShapeWithoutOutline() {
        let ops = Doc.sample().frames[3].ops
        let r = Raster(ops: ops.filter { $0 != ops[2] }, 1600, 900)
        XCTAssertEqual(r.pixel(800, 520)[3], 255)
        XCTAssertEqual(r.pixel(1300, 200)[3], 0)
    }

    func testMarkerIsHalfTransparent() {
        let r = Raster(ops: [line(.marker, CGPoint(x: 200, y: 200), CGPoint(x: 600, y: 200), 60, color: 0xff0000)], 1600, 900)
        XCTAssertEqual(Double(r.pixel(400, 200)[3]), 128, accuracy: 3)
    }

    func testErasedMarkFollowsMovedStroke() {
        var ops = Doc.sample().frames[3].ops
        ops.append(line(.erase, CGPoint(x: 660, y: 520), CGPoint(x: 760, y: 520), 44))
        let before = Raster(ops: ops, 1600, 900)
        XCTAssertEqual(before.pixel(740, 520)[3], 0)
        let n = normalized(ops)
        XCTAssertFalse(n.ops.contains { $0.kind == .erase })
        let picked = Set([2, 3, 4].map { n.map[ops[$0]]! }), shift = CGAffineTransform(translationX: -300, y: -200)
        let after = Raster(ops: n.ops.map { picked.contains($0) ? $0.warped(shift) : $0 }, 1600, 900)
        XCTAssertEqual(after.pixel(820, 540)[3], 0)
        XCTAssertEqual(after.pixel(520, 320), [242, 117, 44, 255])
        XCTAssertEqual(after.pixel(440, 320)[3], 0)
        XCTAssertGreaterThan(after.pixel(800, 744)[3], 200)
        let turned = Raster(ops: n.ops.map { picked.contains($0) ? $0.warped(.about(CGPoint(x: 800, y: 520), angle: .pi / 2, scale: 1.5)) : $0 }, 1600, 900)
        XCTAssertEqual(turned.pixel(800, 540)[0], 242)
        XCTAssertEqual(turned.pixel(800, 520 - 90)[3], 0)
    }

    func testFileRoundTrip() throws {
        var doc = Doc.sample()
        doc.name = "이름 \"따옴표\" \\ 시험"
        let ops = doc.frames[3].ops
        doc.frames[3].ops = ops + [ops[3].warped(CGAffineTransform(rotationAngle: 0.3)), ops[2].copy(erasers: [line(.erase, .zero, CGPoint(x: 900, y: 600), 30)])]
        let again = try Doc(data: Data(doc.json().utf8))
        XCTAssertEqual(again.name, doc.name)
        XCTAssertEqual(again.frames.count, 8)
        XCTAssertEqual(again.frames[0].hold, 2)
        XCTAssertEqual(again.json(), doc.json())
        let a = Raster(ops: doc.frames[3].ops, 1600, 900), b = Raster(ops: again.frames[3].ops, 1600, 900)
        for (x, y) in [(800, 520), (600, 700), (800, 744), (400, 266)] { XCTAssertEqual(a.pixel(x, y)[3], b.pixel(x, y)[3]) }
        XCTAssertThrowsError(try Doc(data: Data("{\"kind\":\"x\"}".utf8)))
    }

    /// 웹 버전이 만든 파일 (채우기 모양이 없는 예전 형식 포함)
    func testWebFile() throws {
        let text = """
        {"kind":"frame-anim","v":1,"p":{"id":"ab","name":"웹","w":1600,"h":900,"paper":"#ffeecc","fps":8,"loop":false},"f":[{"id":"q1","hold":1,"ops":[{"t":"pen","c":"#1b1b1f","s":14,"pts":[1000,1000,60,0,5000,1000,60,0,5000,5000,60,0,1000,5000,60,0,1000,1000,60,0,1010,1010,60,0]},{"t":"fill","c":"#2458c5","x":300,"y":300},{"t":"none"}]}]}
        """
        let doc = try Doc(data: Data(text.utf8))
        XCTAssertEqual(doc.fps, 8); XCTAssertFalse(doc.loop); XCTAssertEqual(doc.paper.hex, "#ffeecc")
        let r = Raster(ops: doc.frames[0].ops, 1600, 900)
        XCTAssertEqual(r.pixel(300, 300), [0x24, 0x58, 0xc5, 255])
        XCTAssertEqual(r.pixel(900, 300)[3], 0)
        XCTAssertNotNil(doc.frames[0].ops[1].mask)
    }

    func testPathStops() {
        let open = MotionPath(raw: (0...50).map { CGPoint(x: CGFloat($0) * 10, y: 0) }).stops(11, ease: false)
        XCTAssertEqual(open[5].point.x, 250, accuracy: 4)
        XCTAssertEqual(open[10].point.x, 500, accuracy: 1)
        let ring = MotionPath(raw: (0...60).map { CGPoint(x: 100 * cos(CGFloat($0) / 60 * .pi * 2), y: 100 * sin(CGFloat($0) / 60 * .pi * 2)) }).stops(4, ease: false)
        XCTAssertEqual(ring[2].point.x, -100, accuracy: 6)
    }

    func testExports() async throws {
        let doc = Doc.sample(), dir = FileManager.default.temporaryDirectory
        for format in ExportFormat.allCases {
            let url = dir.appendingPathComponent("t-\(format.rawValue).\(format.ext)")
            try ExportJob(doc: doc, current: 3, format: format, longSide: 480, seconds: 10).run(to: url) { _ in }
            if format == .gif {
                let s = CGImageSourceCreateWithURL(url as CFURL, nil)!
                XCTAssertEqual(CGImageSourceGetCount(s), 8)
                XCTAssertEqual(CGImageSourceCreateImageAtIndex(s, 0, nil)!.width, 480)
            }
            if format.ext == "mp4" {
                let time = try await AVURLAsset(url: url).load(.duration).seconds
                XCTAssertEqual(time, format == .video ? 0.75 : 12.85, accuracy: 0.1)
            }
        }
    }

    func testTimelapseEndsWithTheDrawing() {
        let doc = Doc.sample(), lapse = Timelapse(doc, 1600, 900, seconds: 5, finale: false)!, out = Raster(1600, 900)
        lapse.draw(out, 0.05)
        XCTAssertEqual(out.pixel(800, 235), [255, 255, 255, 255])
        for i in 1...50 { lapse.draw(out, Double(i) / 10) }
        XCTAssertEqual(out.pixel(800, 235), [242, 117, 44, 255])
    }

    func testStoreRenamesAndKeepsFiles() async throws {
        let s = Store.shared, name = "시험" + String(UUID().uuidString.prefix(6))
        var file = try await s.save(file: nil, name: name, json: Doc.sample().json())
        XCTAssertEqual(file, name)
        file = try await s.save(file: file, name: name + "/새: 이름", json: Doc.sample().json())
        XCTAssertEqual(file, name + " 새  이름")
        let names = await s.list().map(\.file)
        XCTAssertTrue(names.contains(file)); XCTAssertFalse(names.contains(name))
        let doc = try await s.load(file)
        XCTAssertEqual(doc.frames.count, 8)
        try await s.delete(file)
    }

    func testSpeed() {
        let frames = Doc.sample().frames
        measure { for f in frames { _ = Raster(ops: f.ops, 1600, 900).image() } }
    }
}
