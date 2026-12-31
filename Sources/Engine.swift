import CoreGraphics
import Foundation

// 그리기 엔진. 화면과 무관하며, 획을 벡터로 보관하고 비트맵에 다시 그린다.
// 파일 형식은 웹 버전의 프로젝트 파일(.json)과 같다.

enum OpKind: String, Codable, CaseIterable { case pen, pencil, marker, erase, fill }

/// 획의 한 점: 위치, 필압(0...1), 기울기(0...1)
struct Pt { var x, y, p, t: CGFloat }

/// 채운 모양. [시작 위치, 길이]가 번갈아 나온다. r은 채운 곳, e는 선 밑으로 번지는 가장자리.
struct Mask { var r: [Int32]; var e: [Int32] }

struct RGB: Hashable {
    var value: UInt32
    init(_ value: UInt32) { self.value = value & 0xffffff }
    init(hex: String) { self.init(UInt32(hex.dropFirst(hex.hasPrefix("#") ? 1 : 0), radix: 16) ?? 0) }
    var hex: String { String(format: "#%06x", value) }
    var cg: CGColor {
        CGColor(srgbRed: CGFloat(value >> 16 & 255) / 255, green: CGFloat(value >> 8 & 255) / 255,
                blue: CGFloat(value & 255) / 255, alpha: 1)
    }
}

final class Op: Hashable, @unchecked Sendable {
    let kind: OpKind
    let color: RGB
    let size: CGFloat
    let pts: [Pt]
    let at: Double              // 그린 시각(ms). 타임랩스 순서
    let erasers: [Op]           // 이 획에만 붙은 지우개 자국
    let x: Int, y: Int          // 채우기 시작점
    let transform: CGAffineTransform?   // 옮긴 채우기
    let canvasWidth: Int
    private(set) var mask: Mask?
    private(set) var box: CGRect = .null

    init(_ kind: OpKind, color: RGB, size: CGFloat = 1, pts: [Pt] = [], at: Double = 0, erasers: [Op] = [],
         x: Int = 0, y: Int = 0, mask: Mask? = nil, transform: CGAffineTransform? = nil, canvasWidth: Int) {
        self.kind = kind; self.color = color; self.size = size; self.pts = pts; self.at = at
        self.erasers = erasers; self.x = x; self.y = y; self.mask = mask
        self.transform = transform; self.canvasWidth = canvasWidth
        box = makeBox()
    }

    static func == (a: Op, b: Op) -> Bool { a === b }
    func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }

    func setMask(_ new: Mask) { mask = new; box = makeBox() }

    /// 옮기기 전 채움 영역
    var maskBounds: CGRect {
        guard let mask else { return .null }
        let w = Int32(canvasWidth)
        var x0 = Int32.max, y0 = Int32.max, x1 = Int32.min, y1 = Int32.min
        for runs in [mask.r, mask.e] {
            for i in stride(from: 0, to: runs.count - 1, by: 2) {
                let x = runs[i] % w, y = runs[i] / w
                x0 = min(x0, x); y0 = min(y0, y); x1 = max(x1, x + runs[i + 1]); y1 = max(y1, y + 1)
            }
        }
        return x1 <= x0 ? .null : CGRect(x: Int(x0), y: Int(y0), width: Int(x1 - x0), height: Int(y1 - y0))
    }

    private func makeBox() -> CGRect {
        if kind == .fill {
            let b = maskBounds
            return b.isNull ? b : b.applying(transform ?? .identity)
        }
        guard let first = pts.first else { return .null }
        var x0 = first.x, y0 = first.y, x1 = x0, y1 = y0, pad: CGFloat = 1
        for q in pts {
            x0 = min(x0, q.x); y0 = min(y0, q.y); x1 = max(x1, q.x); y1 = max(y1, q.y)
            pad = max(pad, width(q) / 2)
        }
        return CGRect(x: x0 - pad, y: y0 - pad, width: x1 - x0 + pad * 2, height: y1 - y0 + pad * 2)
    }

    func width(_ q: Pt) -> CGFloat {
        switch kind {
        case .marker: return size
        case .pencil: return max(1.5, size * (0.55 + 0.6 * q.p) * (1 + q.t * 3))
        default: return max(0.8, size * min(1.5, 0.15 + 1.35 * q.p))
        }
    }

    func copy(at: Double? = nil, erasers: [Op]? = nil) -> Op {
        Op(kind, color: color, size: size, pts: pts, at: at ?? self.at, erasers: erasers ?? self.erasers,
           x: x, y: y, mask: mask, transform: transform, canvasWidth: canvasWidth)
    }

    /// 이동, 회전, 크기 변경
    func warped(_ m: CGAffineTransform, at: Double? = nil) -> Op {
        let moved = erasers.map { $0.warped(m) }
        if kind == .fill {
            return Op(.fill, color: color, at: at ?? self.at, erasers: moved, x: x, y: y, mask: mask,
                      transform: (transform ?? .identity).concatenating(m), canvasWidth: canvasWidth)
        }
        let new = pts.map { q -> Pt in
            let c = CGPoint(x: q.x, y: q.y).applying(m)
            return Pt(x: c.x, y: c.y, p: q.p, t: q.t)
        }
        return Op(kind, color: color, size: size * hypot(m.a, m.b), pts: new, at: at ?? self.at,
                  erasers: moved, canvasWidth: canvasWidth)
    }

    /// 획 위나 획에서 reach만큼 떨어진 곳인지
    func near(_ c: CGPoint, _ reach: CGFloat) -> Bool {
        guard kind != .fill, box.insetBy(dx: -reach, dy: -reach).contains(c) else { return false }
        for i in pts.indices {
            let a = pts[max(0, i - 1)], b = pts[i], dx = b.x - a.x, dy = b.y - a.y, l = dx * dx + dy * dy
            let t = l == 0 ? 0 : min(1, max(0, ((c.x - a.x) * dx + (c.y - a.y) * dy) / l))
            if hypot(c.x - a.x - dx * t, c.y - a.y - dy * t) <= reach + width(b) / 2 { return true }
        }
        return false
    }

    /// 칠한 색 안쪽인지
    func fillContains(_ point: CGPoint) -> Bool {
        guard kind == .fill, let mask, box.contains(point) else { return false }
        let c = transform.map { point.applying($0.inverted()) } ?? point
        guard c.x >= 0, c.y >= 0, Int(c.x) < canvasWidth else { return false }
        let at = Int32(Int(c.y) * canvasWidth + Int(c.x))
        for i in stride(from: 0, to: mask.r.count - 1, by: 2) where at >= mask.r[i] && at < mask.r[i] + mask.r[i + 1] { return true }
        return false
    }

    /// 올가미 안에 들어온 비율
    func share(inside path: CGPath) -> CGFloat {
        var n = 0, hit = 0
        if kind == .fill, let mask {
            let step = max(1, mask.r.count / 160) * 2
            for i in stride(from: 0, to: mask.r.count - 1, by: step) {
                let c = CGPoint(x: CGFloat(Int(mask.r[i]) % canvasWidth) + CGFloat(mask.r[i + 1]) / 2,
                                y: CGFloat(Int(mask.r[i]) / canvasWidth)).applying(transform ?? .identity)
                n += 1; if path.contains(c) { hit += 1 }
            }
        } else {
            for q in pts { n += 1; if path.contains(CGPoint(x: q.x, y: q.y)) { hit += 1 } }
        }
        return n == 0 ? 0 : CGFloat(hit) / CGFloat(n)
    }

    /// 저장용 글자. 한 번 만들면 기억해 두어 큰 작품도 빠르게 저장한다.
    lazy var json: String = {
        var s = "{\"t\":\"\(kind.rawValue)\",\"at\":\(Int(at)),\"c\":\"\(color.hex)\""
        if !erasers.isEmpty { s += ",\"er\":[" + erasers.map(\.json).joined(separator: ",") + "]" }
        if kind == .fill {
            s += ",\"x\":\(x),\"y\":\(y)"
            if let m = mask {
                s += ",\"m\":{\"r\":[" + m.r.map(String.init).joined(separator: ",")
                    + "],\"e\":[" + m.e.map(String.init).joined(separator: ",") + "]}"
            }
            if let t = transform { s += ",\"T\":[\(t.a),\(t.b),\(t.c),\(t.d),\(t.tx),\(t.ty)]" }
        } else {
            s += ",\"s\":\(size),\"pts\":["
            s += pts.map { "\(Int(($0.x * 10).rounded())),\(Int(($0.y * 10).rounded())),\(Int(($0.p * 100).rounded())),\(Int(($0.t * 100).rounded()))" }
                .joined(separator: ",") + "]"
        }
        return s + "}"
    }()
}

struct Frame: Identifiable {
    var id = String(UUID().uuidString.prefix(8))
    var hold = 1
    var at: Double = 0
    var ops: [Op] = [] { didSet { stamp = Frame.nextStamp() } }
    /// 그림이 바뀔 때마다 새 번호. 복제한 프레임은 같은 번호를 나눠 쓴다.
    private(set) var stamp = Frame.nextStamp()

    private static let lock = NSLock()
    private static var counter = 0
    private static func nextStamp() -> Int {
        lock.lock(); defer { lock.unlock() }
        counter += 1
        return counter
    }
}

func nowMS() -> Double { (Date().timeIntervalSince1970 * 1000).rounded() }

// MARK: - 비트맵

private let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

final class Raster {
    let w: Int, h: Int
    let ctx: CGContext
    var rect: CGRect { CGRect(x: 0, y: 0, width: w, height: h) }

    /// 왼쪽 위가 (0, 0)인 투명한 비트맵
    init(_ w: Int, _ h: Int) {
        self.w = max(1, w); self.h = max(1, h)
        ctx = CGContext(data: nil, width: self.w, height: self.h, bitsPerComponent: 8, bytesPerRow: self.w * 4, space: sRGB,
                        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        ctx.translateBy(x: 0, y: CGFloat(self.h)); ctx.scaleBy(x: 1, y: -1)
        ctx.setLineCap(.round); ctx.setLineJoin(.round)
        ctx.interpolationQuality = .high
    }

    convenience init(ops: [Op], _ w: Int, _ h: Int) {
        self.init(w, h)
        for op in ops { draw(op) }
    }

    func clear() { ctx.clear(rect) }
    func image() -> CGImage { ctx.makeImage()! }
    func fill(_ color: RGB) { ctx.setFillColor(color.cg); ctx.fill(rect) }

    /// 그림을 비트맵 전체에 맞춰 그린다.
    func draw(_ image: CGImage, alpha: CGFloat = 1, mode: CGBlendMode = .normal) {
        ctx.saveGState()
        ctx.setAlpha(alpha); ctx.setBlendMode(mode)
        ctx.translateBy(x: 0, y: CGFloat(h)); ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: rect)
        ctx.restoreGState()
    }

    func replace(_ image: CGImage) { clear(); draw(image) }

    /// (x, y) 둘레에 보이는 그림이 있는지
    func visible(around c: CGPoint, _ r: CGFloat) -> Bool {
        guard let data = ctx.data else { return false }
        let p = data.assumingMemoryBound(to: UInt8.self)
        let x0 = max(0, Int(c.x - r)), x1 = min(w - 1, Int(c.x + r)), y0 = max(0, Int(c.y - r)), y1 = min(h - 1, Int(c.y + r))
        guard x0 <= x1, y0 <= y1 else { return false }
        for y in y0...y1 { for x in x0...x1 where p[(y * w + x) * 4 + 3] > 20 { return true } }
        return false
    }

    /// 시험용: (빨강, 초록, 파랑, 불투명도)
    func pixel(_ x: Int, _ y: Int) -> [Int] {
        let p = ctx.data!.assumingMemoryBound(to: UInt8.self) + (y * w + x) * 4
        return [Int(p[2]), Int(p[1]), Int(p[0]), Int(p[3])]
    }

    func draw(_ op: Op) {
        if op.kind == .fill { return drawFill(op) }
        if op.kind != .marker && op.erasers.isEmpty { return Stroker(ctx, op).feed(op.pts, end: true) }
        layer(op.box, alpha: op.kind == .marker ? 0.5 : 1, mode: .normal) {
            Stroker(ctx, op).feed(op.pts, end: true)
            for e in op.erasers { Stroker(ctx, e).feed(e.pts, end: true) }
        }
    }

    private func layer(_ box: CGRect, alpha: CGFloat, mode: CGBlendMode, _ body: () -> Void) {
        let area = box.insetBy(dx: -3, dy: -3).intersection(rect).integral
        guard !area.isNull, !area.isEmpty else { return }
        ctx.saveGState()
        ctx.clip(to: area)
        ctx.setAlpha(alpha); ctx.setBlendMode(mode)
        ctx.beginTransparencyLayer(in: area, auxiliaryInfo: nil)
        body()
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }

    private func drawFill(_ op: Op) {
        if op.mask == nil { op.setMask(floodMask(x: op.x, y: op.y)) }
        guard let mask = op.mask else { return }
        if op.transform == nil && op.erasers.isEmpty {
            ctx.saveGState()
            ctx.setFillColor(op.color.cg); ctx.setShouldAntialias(false)
            ctx.fill(rects(mask.r, op.canvasWidth))
            ctx.setBlendMode(.destinationOver)
            ctx.fill(rects(mask.e, op.canvasWidth))
            ctx.restoreGState()
            return
        }
        // 먼저 채운 곳을 위에, 그다음 가장자리까지를 선 밑에 깐다.
        for under in [false, true] {
            layer(op.box, alpha: 1, mode: under ? .destinationOver : .normal) {
                let b = op.maskBounds
                guard !b.isNull else { return }
                let part = Raster(Int(b.width), Int(b.height))
                part.ctx.translateBy(x: -b.minX, y: -b.minY)
                part.ctx.setFillColor(op.color.cg); part.ctx.setShouldAntialias(false)
                part.ctx.fill(rects(mask.r, op.canvasWidth))
                if under { part.ctx.fill(rects(mask.e, op.canvasWidth)) }
                ctx.saveGState()
                if let t = op.transform { ctx.concatenate(t) }
                ctx.translateBy(x: b.minX, y: b.maxY); ctx.scaleBy(x: 1, y: -1)
                ctx.draw(part.image(), in: CGRect(origin: .zero, size: b.size))
                ctx.restoreGState()
                for e in op.erasers { Stroker(ctx, e).feed(e.pts, end: true) }
            }
        }
    }

    private func rects(_ runs: [Int32], _ width: Int) -> [CGRect] {
        stride(from: 0, to: runs.count - 1, by: 2).map {
            CGRect(x: Int(runs[$0]) % width, y: Int(runs[$0]) / width, width: Int(runs[$0 + 1]), height: 1)
        }
    }

    /// 누른 곳과 이어진 영역을 찾는다.
    func floodMask(x: Int, y: Int) -> Mask {
        let w = self.w, h = self.h, d = ctx.data!.assumingMemoryBound(to: UInt8.self)
        let sx = min(max(x, 0), w - 1), sy = min(max(y, 0), h - 1), o = (sy * w + sx) * 4
        let b0 = Int(d[o]), g0 = Int(d[o + 1]), r0 = Int(d[o + 2]), a0 = Int(d[o + 3])
        var m = [UInt8](repeating: 0, count: w * h)
        var filled: [Int] = [sy * w + sx], stack = filled
        m.withUnsafeMutableBufferPointer { m in
            func ok(_ i: Int) -> Bool {
                if m[i] != 0 { return false }
                let k = i * 4, a = Int(d[k + 3])
                if a0 < 40 { return a < 130 }
                return a >= 130 && abs(Int(d[k]) - b0) + abs(Int(d[k + 1]) - g0) + abs(Int(d[k + 2]) - r0) < 96
            }
            m[stack[0]] = 1
            while let i = stack.popLast() {
                let row = i / w
                var l = i, e = i
                while l > row * w && ok(l - 1) { l -= 1; m[l] = 1; filled.append(l) }
                while e < row * w + w - 1 && ok(e + 1) { e += 1; m[e] = 1; filled.append(e) }
                for dy in [-w, w] {
                    if dy < 0 ? row == 0 : row == h - 1 { continue }
                    var run = false
                    for k in (l + dy)...(e + dy) {
                        if ok(k) {
                            if !run { m[k] = 1; filled.append(k); stack.append(k); run = true }
                        } else { run = m[k] == 1 && run }
                    }
                }
            }
            var edge = filled
            for _ in 0..<3 {
                var next: [Int] = []
                for i in edge {
                    let c = i % w
                    for j in [c > 0 ? i - 1 : -1, c < w - 1 ? i + 1 : -1, i - w, i + w] where j >= 0 && j < w * h && m[j] == 0 {
                        m[j] = 2; next.append(j)
                    }
                }
                edge = next
            }
        }
        var out = Mask(r: [], e: [])
        for row in 0..<h {
            var c = 0
            while c < w {
                let v = m[row * w + c]
                var n = 1
                while c + n < w && m[row * w + c + n] == v { n += 1 }
                if v == 1 { out.r += [Int32(row * w + c), Int32(n)] } else if v == 2 { out.e += [Int32(row * w + c), Int32(n)] }
                c += n
            }
        }
        return out
    }
}

// MARK: - 붓

/// 실시간으로 그릴 때와 다시 그릴 때 같은 코드를 쓴다. 점이 늘어나면 새 점만 이어 그린다.
final class Stroker {
    private let ctx: CGContext, op: Op
    private var i = 0, m = CGPoint.zero, mw: CGFloat = 0, rest: CGFloat = 0, seed = 9973
    private var stamp: CGImage?

    init(_ ctx: CGContext, _ op: Op) {
        self.ctx = ctx; self.op = op
        if op.kind == .pencil { stamp = Grain.tinted(op.color) }
    }

    func feed(_ p: [Pt], end: Bool) {
        guard !p.isEmpty else { return }
        ctx.saveGState()
        ctx.setLineCap(.round); ctx.setLineJoin(.round)
        ctx.setStrokeColor(op.color.cg); ctx.setFillColor(op.color.cg)
        ctx.setBlendMode(op.kind == .erase ? .destinationOut : .normal)
        if op.kind == .pencil { ctx.interpolationQuality = .low }
        while i < p.count {
            let q = p[i]
            if i == 0 {
                m = CGPoint(x: q.x, y: q.y); mw = op.width(q)
                if op.kind == .pencil { put(m, mw, 0.3) } else {
                    ctx.fillEllipse(in: CGRect(x: m.x - mw / 2, y: m.y - mw / 2, width: mw, height: mw))
                }
            } else {
                let b = p[i - 1], mid = CGPoint(x: (b.x + q.x) / 2, y: (b.y + q.y) / 2), w = (op.width(b) + op.width(q)) / 2
                segment(CGPoint(x: b.x, y: b.y), mid, w, q)
                m = mid; mw = w
            }
            i += 1
        }
        if end, p.count > 1, let q = p.last {
            let c = CGPoint(x: q.x, y: q.y)
            segment(CGPoint(x: (m.x + c.x) / 2, y: (m.y + c.y) / 2), c, op.width(q), q)
        }
        ctx.restoreGState()
    }

    private func random() -> CGFloat { seed = seed * 16807 % 2147483647; return CGFloat(seed) / 2147483647 }

    private func put(_ c: CGPoint, _ size: CGFloat, _ alpha: CGFloat) {
        guard let stamp else { return }
        ctx.saveGState()
        ctx.setAlpha(alpha); ctx.translateBy(x: c.x, y: c.y); ctx.rotate(by: random() * .pi * 2)
        ctx.draw(stamp, in: CGRect(x: -size / 2, y: -size / 2, width: size, height: size))
        ctx.restoreGState()
    }

    private func segment(_ c: CGPoint, _ b: CGPoint, _ w1: CGFloat, _ q: Pt) {
        let a = m, w0 = mw
        func at(_ t: CGFloat) -> CGPoint {
            let u = 1 - t
            return CGPoint(x: u * u * a.x + 2 * u * t * c.x + t * t * b.x, y: u * u * a.y + 2 * u * t * c.y + t * t * b.y)
        }
        if op.kind == .pencil {
            let length = hypot(c.x - a.x, c.y - a.y) + hypot(b.x - c.x, b.y - c.y)
            let alpha = min(0.9, max(0.05, (0.12 + 0.75 * q.p) / (1 + q.t * 1.6)))
            var d = rest
            while d < length {
                let t = d / length, r = w0 + (w1 - w0) * t
                put(at(t), r, alpha)
                d += max(0.9, r * 0.16)
            }
            rest = d - length
            return
        }
        let n = min(10, max(1, Int((abs(w1 - w0) / 0.6).rounded(.up))))
        if n == 1 {
            ctx.setLineWidth((w0 + w1) / 2)
            ctx.move(to: a); ctx.addQuadCurve(to: b, control: c); ctx.strokePath()
            return
        }
        var from = a
        for j in 1...n {
            let t = CGFloat(j) / CGFloat(n), to = at(t)
            ctx.setLineWidth(w0 + (w1 - w0) * (t - 0.5 / CGFloat(n)))
            ctx.move(to: from); ctx.addLine(to: to); ctx.strokePath()
            from = to
        }
    }
}

/// 연필의 거친 알갱이
private enum Grain {
    private static let lock = NSLock()
    private static var cache: [RGB: CGImage] = [:]
    private static let base: CGImage = {
        let r = Raster(64, 64), p = r.ctx.data!.assumingMemoryBound(to: UInt8.self)
        var s = 7
        func rnd() -> Double { s = s * 16807 % 2147483647; return Double(s) / 2147483647 }
        for i in 0..<4096 {
            let q = hypot(Double(i % 64) - 31.5, Double(i / 64) - 31.5) / 32
            p[i * 4 + 3] = q < 1 && rnd() > 0.42 ? UInt8(255 * (1 - q * q * q) * (0.4 + 0.6 * rnd())) : 0
        }
        return r.image()
    }()

    static func tinted(_ color: RGB) -> CGImage {
        lock.lock(); defer { lock.unlock() }
        if let hit = cache[color] { return hit }
        let r = Raster(64, 64)
        r.draw(base)
        r.ctx.setBlendMode(.sourceIn)
        r.fill(color)
        let image = r.image()
        if cache.count > 40 { cache.removeAll() }
        cache[color] = image
        return image
    }
}

// MARK: - 선택과 길

/// 일반 지우개 자국을 각 획에 붙여, 획을 옮겨도 지운 모양이 따라가게 한다.
func normalized(_ ops: [Op]) -> (ops: [Op], map: [Op: Op]) {
    guard ops.contains(where: { $0.kind == .erase }) else {
        return (ops, Dictionary(uniqueKeysWithValues: ops.map { ($0, $0) }))
    }
    var out: [Op] = [], map: [Op: Op] = [:]
    for (i, op) in ops.enumerated() where op.kind != .erase {
        let cuts = ops[(i + 1)...].filter { $0.kind == .erase && $0.box.intersects(op.box) }
        let new = cuts.isEmpty ? op : op.copy(erasers: op.erasers + cuts)
        out.append(new); map[op] = new
    }
    return (out, map)
}

struct Stop { var point: CGPoint; var angle: CGFloat }

struct MotionPath {
    let points: [CGPoint]
    let length: CGFloat

    init(raw: [CGPoint]) {
        points = raw.indices.map { i in
            let k = min(3, i, raw.count - 1 - i), part = raw[(i - k)...(i + k)], n = CGFloat(part.count)
            return CGPoint(x: part.reduce(0) { $0 + $1.x } / n, y: part.reduce(0) { $0 + $1.y } / n)
        }
        length = zip(points, points.dropFirst()).reduce(0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
    }

    private func at(_ distance: CGFloat) -> CGPoint {
        var d = min(max(distance, 0), length)
        for (a, b) in zip(points, points.dropFirst()) {
            let l = hypot(b.x - a.x, b.y - a.y)
            if d <= l { let t = l == 0 ? 0 : d / l; return CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t) }
            d -= l
        }
        return points.last ?? .zero
    }

    /// 길을 n칸으로 나눈다. 처음으로 돌아오는 길이면 마지막 칸이 처음과 겹치지 않게 한다.
    func stops(_ n: Int, ease: Bool) -> [Stop] {
        guard let a = points.first, let b = points.last, length > 0, n > 1 else { return [] }
        let closed = hypot(a.x - b.x, a.y - b.y) < length * 0.06, w = min(length / 8, 30)
        return (0..<n).map { k in
            var t = CGFloat(k) / CGFloat(closed && !ease ? n : n - 1)
            if ease { t = t * t * (3 - 2 * t) }
            let p = at(t * length - w), q = at(t * length + w)
            return Stop(point: at(t * length), angle: atan2(q.y - p.y, q.x - p.x))
        }
    }
}

extension CGAffineTransform {
    static func about(_ c: CGPoint, angle: CGFloat = 0, scale: CGFloat = 1) -> CGAffineTransform {
        CGAffineTransform(translationX: c.x, y: c.y).rotated(by: angle).scaledBy(x: scale, y: scale).translatedBy(x: -c.x, y: -c.y)
    }
}

// MARK: - 작품 파일

struct Doc {
    var id = String(UUID().uuidString.prefix(8))
    var name = "새 애니메이션"
    var w = 1600, h = 900
    var paper = RGB(0xffffff)
    var fps = 12
    var loop = true
    var frames: [Frame] = [Frame()]

    enum Failure: Error { case notProject }

    private struct RawOp: Decodable {
        struct M: Decodable { var r, e: [Double] }
        var t: String; var at: Double?; var c: String?; var s: Double?; var pts: [Double]?
        var er: [RawOp]?; var x, y: Double?; var m: M?; var T: [Double]?

        func op(_ w: Int, _ h: Int) -> Op? {
            guard let kind = OpKind(rawValue: t) else { return nil }
            let color = RGB(hex: c ?? "#000000"), cuts = (er ?? []).compactMap { $0.op(w, h) }.filter { $0.kind == .erase }
            if kind == .fill {
                func runs(_ a: [Double]) -> [Int32]? {
                    guard a.count % 2 == 0 else { return nil }
                    for i in stride(from: 0, to: a.count, by: 2) where a[i] < 0 || a[i + 1] < 1 || a[i] + a[i + 1] > Double(w * h) { return nil }
                    return a.map { Int32($0) }
                }
                var mask: Mask?
                if let m, let r = runs(m.r), let e = runs(m.e) { mask = Mask(r: r, e: e) }
                var tf: CGAffineTransform?
                if let T, T.count == 6 { tf = CGAffineTransform(a: T[0], b: T[1], c: T[2], d: T[3], tx: T[4], ty: T[5]) }
                return Op(.fill, color: color, at: at ?? 0, erasers: cuts, x: Int(min(max(x ?? 0, 0), 9999)), y: Int(min(max(y ?? 0, 0), 9999)),
                          mask: mask, transform: tf, canvasWidth: w)
            }
            guard let pts, pts.count >= 4, pts.count % 4 == 0, pts.allSatisfy({ abs($0) < 1e6 }) else { return nil }
            let list = stride(from: 0, to: pts.count, by: 4).map {
                Pt(x: pts[$0] / 10, y: pts[$0 + 1] / 10, p: pts[$0 + 2] / 100, t: pts[$0 + 3] / 100)
            }
            return Op(kind, color: color, size: min(max(s ?? 8, 0.1), 900), pts: list, at: at ?? 0, erasers: cuts, canvasWidth: w)
        }
    }
    private struct RawFrame: Decodable { var id: String?; var hold, at: Double?; var ops: [RawOp]? }
    private struct RawDoc: Decodable { var id, name, paper: String?; var w, h, fps: Double?; var loop: Bool? }
    private struct Raw: Decodable { var kind: String; var p: RawDoc; var f: [RawFrame] }

    init() {}

    init(data: Data) throws {
        let raw = try JSONDecoder().decode(Raw.self, from: data)
        guard raw.kind == "frame-anim", !raw.f.isEmpty else { throw Failure.notProject }
        id = raw.p.id ?? id
        name = raw.p.name ?? name
        w = Int(min(max(raw.p.w ?? 1600, 100), 2000)); h = Int(min(max(raw.p.h ?? 900, 100), 2000))
        paper = RGB(hex: raw.p.paper ?? "#ffffff")
        fps = Int(min(max(raw.p.fps ?? 12, 1), 30)); loop = raw.p.loop ?? true
        var used = Set<String>()
        frames = raw.f.map { f in
            var new = Frame()
            if let id = f.id, !id.isEmpty, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }), used.insert(id).inserted { new.id = id }
            new.hold = Int(min(max(f.hold ?? 1, 1), 60)); new.at = f.at ?? 0
            new.ops = (f.ops ?? []).compactMap { $0.op(w, h) }
            // 예전 파일의 채우기에는 모양이 없으므로 한 번 그려서 만든다.
            if new.ops.contains(where: { $0.kind == .fill && $0.mask == nil }) { _ = Raster(ops: new.ops, w, h) }
            for op in new.ops { _ = op.json }
            return new
        }
    }

    func json() -> String {
        func quote(_ s: String) -> String { String(data: (try? JSONEncoder().encode(s)) ?? Data("\"\"".utf8), encoding: .utf8)! }
        let f = frames.map { "{\"id\":\"\($0.id)\",\"hold\":\($0.hold),\"at\":\(Int($0.at)),\"ops\":[" + $0.ops.map(\.json).joined(separator: ",") + "]}" }
        return "{\"kind\":\"frame-anim\",\"v\":1,\"p\":{\"id\":\(quote(id)),\"name\":\(quote(name)),\"w\":\(w),\"h\":\(h),\"paper\":\"\(paper.hex)\",\"fps\":\(fps),\"loop\":\(loop)},\"f\":["
            + f.joined(separator: ",") + "]}"
    }

    /// 처음 켰을 때 보이는 예시: 튀는 공
    static func sample() -> Doc {
        var doc = Doc()
        doc.name = "예시 튀는 공"
        let ink = RGB(0x1b1b1f), ys: [CGFloat] = [190, 235, 345, 520, 662, 520, 345, 235], sq: [CGFloat] = [1, 1, 0.95, 0.86, 1.32, 0.86, 0.95, 1]
        func arc(_ y: CGFloat, _ rx: CGFloat, _ ry: CGFloat, _ a: Double, _ b: Double, _ s: CGFloat, _ c: RGB) -> Op {
            let p = stride(from: a, through: b, by: 0.14).map { t in
                Pt(x: 800 + rx * CGFloat(cos(t)), y: y + ry * CGFloat(sin(t)), p: 0.45 + 0.2 * CGFloat(sin(t * 1.5)), t: 0)
            }
            return Op(.pen, color: c, size: s, pts: p, canvasWidth: 1600)
        }
        doc.frames = ys.enumerated().map { i, y in
            let rx = 100 * sq[i], ry = 100 / sq[i], half = 30 + 90 * (y / 662) * (y / 662)
            let shadow = stride(from: -half, through: half, by: 8).map { Pt(x: 800 + $0, y: 766, p: 0.6, t: 0) }
            let ground = stride(from: CGFloat(330), through: 1270, by: 20).map { Pt(x: $0, y: 744 + 1.2 * sin($0 / 60 + CGFloat(i)), p: 0.5, t: 0) }
            var f = Frame()
            f.hold = i == 0 ? 2 : 1
            f.ops = [Op(.marker, color: RGB(0x6d7075), size: 16, pts: shadow, canvasWidth: 1600),
                     Op(.pen, color: ink, size: 8, pts: ground, canvasWidth: 1600),
                     arc(y, rx, ry, 0, 6.6, 9, ink),
                     Op(.fill, color: RGB(0xf2752c), x: 800, y: Int(y), canvasWidth: 1600),
                     arc(y, rx * 0.68, ry * 0.68, 3.5, 4.5, 14, RGB(0xffe98a))]
            _ = Raster(ops: f.ops, 1600, 900)
            return f
        }
        return doc
    }
}
