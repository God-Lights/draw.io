import SwiftUI
import UIKit

/// 종이, 흐린 앞뒤 프레임, 그리는 층, 선택 표시를 겹친 캔버스. 펜슬과 손가락 입력을 직접 받는다.
final class CanvasView: UIView, CanvasPort, UIPencilInteractionDelegate {
    private let editor: Editor
    private let size: CGSize
    private let board = CALayer(), ink = CALayer(), top = CALayer(), film = CALayer()
    private let ghosts = (0..<6).map { _ in CALayer() }
    private let lines = CAShapeLayer(), frameLine = CAShapeLayer(), handles = CAShapeLayer()
    private let lasso = CAShapeLayer(), track = CAShapeLayer(), dots = CAShapeLayer(), ring = CAShapeLayer()
    private let raster: Raster, live: Raster
    private var scale: CGFloat = 1, origin = CGPoint.zero, fitted = true
    private var link: CADisplayLink?, reel: [CGImage] = [], order: [Int] = [], position = 0, clock = 0.0

    init(_ editor: Editor) {
        self.editor = editor
        size = CGSize(width: editor.w, height: editor.h)
        raster = Raster(editor.w, editor.h); live = Raster(editor.w, editor.h)
        super.init(frame: .zero)
        backgroundColor = .systemGray4
        clipsToBounds = true
        isMultipleTouchEnabled = true
        let all = CGRect(origin: .zero, size: size)
        board.anchorPoint = .zero; board.bounds = all
        board.shadowOpacity = 0.25; board.shadowRadius = 14; board.shadowOffset = CGSize(width: 0, height: 5)
        board.shadowPath = CGPath(rect: all, transform: nil)
        for l in ghosts + [ink, top, film] {
            l.anchorPoint = .zero; l.bounds = all; l.position = .zero
            l.minificationFilter = .trilinear
            board.addSublayer(l)
        }
        film.isHidden = true
        layer.addSublayer(board)
        for l in [lines, frameLine, handles, lasso, track, dots, ring] { l.fillColor = nil; layer.addSublayer(l) }
        let blue = UIColor.systemBlue.cgColor, red = UIColor.systemRed.cgColor
        lines.strokeColor = blue; lines.lineWidth = 1.5
        frameLine.strokeColor = blue; frameLine.lineWidth = 1.5; frameLine.lineDashPattern = [6, 5]
        handles.strokeColor = blue; handles.lineWidth = 2.5; handles.fillColor = UIColor.white.cgColor
        lasso.strokeColor = blue; lasso.lineWidth = 1.5; lasso.lineDashPattern = [6, 5]
        track.strokeColor = red; track.lineWidth = 3
        dots.fillColor = red; dots.strokeColor = UIColor.white.cgColor; dots.lineWidth = 1.5
        ring.strokeColor = UIColor.gray.cgColor; ring.lineWidth = 1

        let pencil = UIPencilInteraction()
        pencil.delegate = self
        addInteraction(pencil)
        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hover)))
        isAccessibilityElement = true
        accessibilityIdentifier = "canvas"
        accessibilityLabel = "캔버스"
        accessibilityTraits = .allowsDirectInteraction
        editor.canvas = self
        reload()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:)는 쓰지 않습니다") }

    override var editingInteractionConfiguration: UIEditingInteractionConfiguration { .none }

    private func quiet(_ body: () -> Void) {
        CATransaction.begin(); CATransaction.setDisableActions(true); body(); CATransaction.commit()
    }

    // MARK: 화면 맞추기

    override func layoutSubviews() {
        super.layoutSubviews()
        if fitted { fit() } else { place() }
    }

    func fit() {
        guard bounds.width > 40, bounds.height > 40 else { return }
        scale = min((bounds.width - 32) / size.width, (bounds.height - 32) / size.height)
        origin = CGPoint(x: (bounds.width - size.width * scale) / 2, y: (bounds.height - size.height * scale) / 2)
        fitted = true
        place()
    }

    private func place() {
        quiet {
            board.setAffineTransform(CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: origin.x, ty: origin.y))
            board.magnificationFilter = scale > 4 ? .nearest : .linear
        }
        reloadOverlay()
    }

    private func zoom(at c: CGPoint, by factor: CGFloat) {
        let new = min(12, max(0.08, scale * factor)), f = new / scale
        origin = CGPoint(x: c.x - (c.x - origin.x) * f, y: c.y - (c.y - origin.y) * f)
        scale = new
        fitted = false
    }

    // MARK: 다시 그리기

    func reload() {
        raster.replace(editor.image(editor.frame))
        quiet {
            board.backgroundColor = editor.paper.cg
            ink.contents = editor.image(editor.frame)
            top.contents = nil
            top.setAffineTransform(.identity)
        }
        accessibilityValue = "획 \(editor.frame.ops.count)개"
        reloadOnion()
        reloadOverlay()
    }

    func reloadOnion() {
        let o = editor.options
        quiet {
            for (i, ghost) in ghosts.enumerated() {
                // 먼 프레임이 아래에 오도록 3, 2, 1칸 순서로 쌓는다.
                let distance = 3 - i / 2, next = i % 2 == 0
                let index = editor.current + (next ? distance : -distance)
                guard o.onion, distance <= (next ? o.after : o.before), editor.frames.indices.contains(index),
                      !editor.frames[index].ops.isEmpty else { ghost.contents = nil; continue }
                var image = editor.image(editor.frames[index])
                if o.tint {
                    let r = Raster(editor.w, editor.h)
                    r.draw(image)
                    r.ctx.setBlendMode(.sourceAtop); r.ctx.setAlpha(0.85)
                    r.fill(RGB(next ? 0x1f6fe0 : 0xe0301f))
                    image = r.image()
                }
                ghost.contents = image
                ghost.opacity = Float(o.alpha / Double(distance))
            }
        }
    }

    func reloadOverlay() { drawOverlay() }

    private func drawOverlay(_ m: CGAffineTransform = .identity, lassoing: [CGPoint]? = nil, drawing: [CGPoint]? = nil) {
        let toView = CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: origin.x, ty: origin.y)
        func line(_ p: [CGPoint]) -> CGPath {
            let path = CGMutablePath()
            if p.count > 1 { path.addLines(between: p, transform: toView) }
            return path
        }
        quiet {
            let show = editor.options.tool == .select && !editor.playing
            var all = m.concatenating(toView)
            if show && !editor.selection.isEmpty {
                let strokes = CGMutablePath()
                for op in editor.selection where op.kind != .fill {
                    let step = max(1, op.pts.count / 80)
                    var p = stride(from: 0, to: op.pts.count, by: step).map { CGPoint(x: op.pts[$0].x, y: op.pts[$0].y) }
                    if let l = op.pts.last { p.append(CGPoint(x: l.x, y: l.y)) }
                    strokes.addLines(between: p, transform: all)
                }
                lines.path = strokes
                let box = editor.selectionBox
                frameLine.path = CGPath(rect: box, transform: &all)
                if m.isIdentity && editor.pathMode == .off && action == nil {
                    let knobs = CGMutablePath(), b = box.applying(toView)
                    knobs.move(to: CGPoint(x: b.midX, y: b.minY)); knobs.addLine(to: CGPoint(x: b.midX, y: b.minY - 28))
                    for c in [CGPoint(x: b.midX, y: b.minY - 36)] + corners(b) {
                        knobs.addEllipse(in: CGRect(x: c.x - 8, y: c.y - 8, width: 16, height: 16))
                    }
                    handles.path = knobs
                } else { handles.path = nil }
            } else { lines.path = nil; frameLine.path = nil; handles.path = nil }

            lasso.path = lassoing.map(line)
            let way = drawing ?? (show && editor.pathMode == .ready ? editor.path?.points : nil)
            track.path = way.map(line)
            if show, drawing == nil, editor.pathMode == .ready, let path = editor.path {
                let marks = CGMutablePath()
                for s in path.stops(editor.pathCount, ease: editor.pathEase) {
                    let c = s.point.applying(toView)
                    marks.addEllipse(in: CGRect(x: c.x - 5, y: c.y - 5, width: 10, height: 10))
                }
                dots.path = marks
            } else { dots.path = nil }
        }
    }

    private func corners(_ b: CGRect) -> [CGPoint] {
        [CGPoint(x: b.minX, y: b.minY), CGPoint(x: b.maxX, y: b.minY), CGPoint(x: b.minX, y: b.maxY), CGPoint(x: b.maxX, y: b.maxY)]
    }

    @objc private func hover(_ g: UIHoverGestureRecognizer) {
        quiet {
            guard g.state == .began || g.state == .changed, editor.options.tool.hasSize, !editor.playing else { ring.path = nil; return }
            let c = g.location(in: self), r = max(2, editor.size * scale / 2)
            ring.path = CGPath(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2), transform: nil)
        }
    }

    func pencilInteractionDidTap(_ interaction: UIPencilInteraction) { editor.toggleEraser() }

    // MARK: 입력

    private enum Kind { case draw, cut, lasso, path, move, scale, rotate }

    private final class Action {
        let touch: UITouch, kind: Kind, start: CGPoint
        var last: CGPoint, far: CGFloat = 0
        // 그리기
        var op: Op!, brush: Stroker!, pts: [Pt] = [], raw = CGPoint.zero, pressure: CGFloat?
        // 획 지우개
        var ops: [Op] = [], cut = 0
        // 선택
        var trail: [CGPoint] = [], pivot = CGPoint.zero, lifted = false, m = CGAffineTransform.identity
        init(_ touch: UITouch, _ kind: Kind, _ start: CGPoint) { self.touch = touch; self.kind = kind; self.start = start; last = start }
    }

    private struct Pinch { var center: CGPoint, distance: CGFloat, start: TimeInterval, moved: CGFloat = 0, count = 2 }

    private var action: Action?
    private var fingers: [UITouch] = []
    private var pinch: Pinch?
    private var lastPen: TimeInterval = -10
    var busy: Bool { action != nil }

    private func pos(_ t: UITouch) -> CGPoint {
        let c = t.preciseLocation(in: self)
        return CGPoint(x: (c.x - origin.x) / scale, y: (c.y - origin.y) / scale)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        if editor.playing || editor.preparing { editor.stop(); return }
        for t in touches {
            if t.type == .pencil {
                lastPen = t.timestamp
                if !editor.penSeen {
                    editor.penSeen = true
                    if editor.options.finger == nil { editor.say("애플펜슬 연결됨: 손바닥은 무시하고, 두 손가락으로 이동합니다") }
                }
                fingers = []; pinch = nil
                if action != nil { abort() }
                begin(t)
            } else if action?.touch.type != .pencil, t.timestamp - lastPen > 0.4 {
                fingers.append(t)
                if fingers.count == 1 {
                    if editor.fingerDraws || t.type == .indirectPointer { begin(t) }
                } else {
                    if action != nil { abort() }
                    if fingers.count == 2 { let g = spread(); pinch = Pinch(center: g.0, distance: g.1, start: t.timestamp) } else { pinch?.count = fingers.count }
                }
            }
        }
    }

    private func spread() -> (CGPoint, CGFloat) {
        let a = fingers[0].location(in: self), b = fingers[1].location(in: self)
        return (CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), max(1, hypot(a.x - b.x, a.y - b.y)))
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let a = action, touches.contains(a.touch) {
            if a.touch.type == .pencil { lastPen = a.touch.timestamp }
            for t in event?.coalescedTouches(for: a.touch) ?? [a.touch] { extend(a, t) }
            show(a)
            return
        }
        guard var p = pinch, p.count == 2, fingers.count == 2 else { return }
        let g = spread()
        p.moved += hypot(g.0.x - p.center.x, g.0.y - p.center.y) + abs(g.1 - p.distance)
        if p.moved > 10 {
            origin.x += g.0.x - p.center.x; origin.y += g.0.y - p.center.y
            zoom(at: g.0, by: g.1 / p.distance)
            place()
        }
        p.center = g.0; p.distance = g.1
        pinch = p
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { lift(touches, cancelled: false) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { lift(touches, cancelled: true) }

    private func lift(_ touches: Set<UITouch>, cancelled: Bool) {
        if let a = action, touches.contains(a.touch) {
            if a.touch.type == .pencil { lastPen = a.touch.timestamp }
            if cancelled && a.touch.type != .pencil { abort() } else { finish(a) }
        }
        fingers.removeAll { touches.contains($0) }
        guard fingers.isEmpty, let p = pinch else { return }
        pinch = nil
        let time = (touches.first?.timestamp ?? 0) - p.start
        if !cancelled && time < 0.3 && p.moved < 12 { p.count == 2 ? editor.undo() : editor.redo() }
    }

    private func begin(_ t: UITouch) {
        let c = pos(t), tool = editor.options.tool
        quiet { ring.path = nil }
        switch tool {
        case .fill:
            guard CGRect(origin: .zero, size: size).contains(c) else { return }
            let op = Op(.fill, color: RGB(editor.options.color), at: nowMS(), x: Int(c.x), y: Int(c.y), canvasWidth: editor.w)
            raster.draw(op)
            editor.setOps(editor.frame.ops + [op], rendered: raster.image())
        case .cut:
            let a = Action(t, .cut, c)
            a.ops = editor.frame.ops
            action = a
            cut(a, c)
        case .select:
            beginSelect(t, c)
        default:
            let a = Action(t, .draw, c)
            a.op = Op(tool.op!, color: RGB(editor.options.color), size: editor.size, canvasWidth: editor.w)
            if tool == .marker { live.clear(); quiet { top.opacity = 0.5 } }
            a.brush = Stroker(tool == .marker ? live.ctx : raster.ctx, a.op)
            action = a
            extend(a, t)
            show(a)
        }
    }

    private func extend(_ a: Action, _ t: UITouch) {
        let c = pos(t)
        a.far = max(a.far, hypot(c.x - a.start.x, c.y - a.start.y) * scale)
        switch a.kind {
        case .draw:
            let k = a.pts.isEmpty ? 1 : 1 - editor.options.steady * 0.92
            a.last.x += (c.x - a.last.x) * k; a.last.y += (c.y - a.last.y) * k
            a.raw = c
            var p: CGFloat = 0.6, tilt: CGFloat = 0
            if t.type == .pencil {
                if editor.options.pressure {
                    p = min(1, max(0.02, t.force / 2.5))
                    if let old = a.pressure { p = old + (p - old) * 0.5 }
                    a.pressure = p
                }
                if a.op.kind == .pencil { tilt = min(1, max(0, (0.85 - t.altitudeAngle) / 0.6)) }
            }
            if let l = a.pts.last, hypot(a.last.x - l.x, a.last.y - l.y) < 0.6 { return }
            a.pts.append(Pt(x: a.last.x, y: a.last.y, p: p, t: tilt))
        case .cut:
            let step = max(3, editor.size / 2), n = max(1, Int(hypot(c.x - a.last.x, c.y - a.last.y) / step) + 1), from = a.last
            for i in 1...n { let f = CGFloat(i) / CGFloat(n); cut(a, CGPoint(x: from.x + (c.x - from.x) * f, y: from.y + (c.y - from.y) * f)) }
            a.last = c
        case .lasso, .path:
            if let l = a.trail.last, hypot(c.x - l.x, c.y - l.y) * scale > 3 { a.trail.append(c) }
        case .move:
            a.m = CGAffineTransform(translationX: (c.x - a.start.x).rounded(), y: (c.y - a.start.y).rounded())
        case .rotate:
            a.m = .about(a.pivot, angle: atan2(c.y - a.pivot.y, c.x - a.pivot.x) - atan2(a.start.y - a.pivot.y, a.start.x - a.pivot.x))
        case .scale:
            let dx = a.start.x - a.pivot.x, dy = a.start.y - a.pivot.y
            let k = ((c.x - a.pivot.x) * dx + (c.y - a.pivot.y) * dy) / max(1, dx * dx + dy * dy)
            a.m = .about(a.pivot, scale: min(8, max(0.1, k)))
        }
    }

    private func show(_ a: Action) {
        switch a.kind {
        case .draw:
            a.brush.feed(a.pts, end: false)
            quiet { if a.op.kind == .marker { top.contents = live.image() } else { ink.contents = raster.image() } }
        case .cut: break
        case .lasso: drawOverlay(lassoing: a.trail + [a.trail[0]])
        case .path: drawOverlay(drawing: a.trail)
        case .move, .scale, .rotate:
            guard a.lifted || a.far > 5 else { return }
            if !a.lifted {
                a.lifted = true
                let n = normalized(editor.frame.ops), picked = Set(editor.selection.compactMap { n.map[$0] })
                raster.clear(); live.clear()
                for op in n.ops { (picked.contains(op) ? live : raster).draw(op) }
                quiet { ink.contents = raster.image(); top.contents = live.image(); top.opacity = 1 }
            }
            quiet { top.setAffineTransform(a.m) }
            drawOverlay(a.m)
        }
    }

    private func abort() {
        action = nil
        reload()
    }

    private func finish(_ a: Action) {
        switch a.kind {
        case .draw:
            if editor.options.steady > 0, let l = a.pts.last, hypot(a.raw.x - l.x, a.raw.y - l.y) > 1 {
                a.pts.append(Pt(x: a.raw.x, y: a.raw.y, p: l.p, t: l.t))
            }
            a.brush.feed(a.pts, end: true)
            let op = Op(a.op.kind, color: a.op.color, size: a.op.size, pts: a.pts, at: nowMS(), canvasWidth: editor.w)
            if op.kind == .marker { raster.draw(live.image(), alpha: 0.5) }
            action = nil
            editor.setOps(editor.frame.ops + [op], rendered: raster.image())
        case .cut:
            action = nil
            if a.cut == 0 && a.far < 8, let hit = a.ops.last(where: { $0.fillContains(a.start) }) { a.ops.removeAll { $0 == hit } }
            if a.ops.count != editor.frame.ops.count { editor.setOps(a.ops) }
        default:
            action = nil
            finishSelect(a)
        }
    }

    /// 획 지우개: 닿은 획을 통째로 뺀다. 이미 지워져 안 보이는 부분은 건드리지 않는다.
    private func cut(_ a: Action, _ c: CGPoint) {
        let r = editor.size / 2
        let hit = Set(a.ops.filter { $0.kind != .erase && $0.near(c, r) })
        guard !hit.isEmpty, raster.visible(around: c, r) else { return }
        a.ops.removeAll { hit.contains($0) }
        a.cut += hit.count
        raster.clear()
        for op in a.ops { raster.draw(op) }
        quiet { ink.contents = raster.image() }
    }

    // MARK: 선택

    private func beginSelect(_ t: UITouch, _ c: CGPoint) {
        var kind = Kind.lasso, pivot = CGPoint.zero
        if editor.pathMode != .off { kind = .path } else if !editor.selection.isEmpty {
            let b = editor.selectionBox, reach = 24 / scale, knobs = corners(b)
            let near = knobs.indices.min { hypot(c.x - knobs[$0].x, c.y - knobs[$0].y) < hypot(c.x - knobs[$1].x, c.y - knobs[$1].y) }!
            if hypot(c.x - b.midX, c.y - b.minY + 36 / scale) < reach { kind = .rotate; pivot = CGPoint(x: b.midX, y: b.midY) }
            else if hypot(c.x - knobs[near].x, c.y - knobs[near].y) < reach * 0.8 { kind = .scale; pivot = knobs[3 - near] }
            else if b.insetBy(dx: -reach / 2, dy: -reach / 2).contains(c), grabs(c, b) { kind = .move }
        }
        let a = Action(t, kind, c)
        a.trail = [c]; a.pivot = pivot
        action = a
    }

    /// 여러 개 모드에서 상자가 크면, 고른 획을 잡아야 이동하고 빈 곳에서 끌면 올가미가 된다.
    private func grabs(_ c: CGPoint, _ box: CGRect) -> Bool {
        if !editor.options.multi || max(box.width, box.height) * scale < 170 { return true }
        let r = min(editor.options.reach, 40) / scale
        return editor.selection.contains { $0.kind == .fill ? $0.fillContains(c) : $0.near(c, r) }
    }

    private func finishSelect(_ a: Action) {
        if a.lifted { quiet { top.contents = nil; top.setAffineTransform(.identity) }; editor.transformSelection(a.m); return }
        if a.kind == .path {
            let path = MotionPath(raw: a.trail)
            if path.length * scale < 20 { editor.say("조금 더 길게 그어 주세요"); editor.pathMode = .waiting; drawOverlay() } else {
                editor.path = path
                editor.pathMode = .ready
            }
            return
        }
        let ops = editor.frame.ops
        if a.far < 8 { tap(a.start, ops) } else if a.kind == .lasso {
            let loop = CGMutablePath()
            loop.addLines(between: a.trail); loop.closeSubpath()
            let got = Set(ops.filter { $0.kind != .erase && $0.share(inside: loop) >= 0.25 })
            if got.isEmpty { editor.say("올가미 안에 획이 없습니다") }
            editor.selection = editor.options.multi ? editor.selection.union(got) : got
        }
        drawOverlay()
    }

    /// 바로 닿은 획, 칠한 색, 가까운 획 순서로 찾는다. 여러 개 모드에서는 더하고, 다시 누르면 뺀다.
    private func tap(_ c: CGPoint, _ ops: [Op]) {
        let reach = editor.options.reach / scale, tight = min(12 / scale, reach)
        func stroke(_ r: CGFloat, skipping: Set<Op> = []) -> Op? { ops.last { $0.kind != .erase && $0.near(c, r) && !skipping.contains($0) } }
        func wide(_ skipping: Set<Op>) -> Op? { [0.4, 0.6, 0.8, 1].lazy.compactMap { stroke(reach * $0, skipping: skipping) }.first }
        let exact = stroke(tight) ?? ops.last { $0.fillContains(c) }
        if !editor.options.multi { editor.selection = (exact ?? wide([])).map { [$0] } ?? []; return }
        if let exact {
            if editor.selection.contains(exact) { editor.selection.remove(exact) } else { editor.selection.insert(exact) }
        } else if let more = wide(editor.selection) { editor.selection.insert(more) } else if wide([]) == nil { editor.selection = [] }
    }

    // MARK: 재생

    func play(_ frames: [CGImage], order: [Int]) {
        reel = frames; self.order = order
        position = editor.current == frames.count - 1 ? 0 : (order.firstIndex(of: editor.current) ?? 0)
        clock = 0
        quiet {
            film.isHidden = false; ink.isHidden = true; top.isHidden = true
            ghosts.forEach { $0.isHidden = true }
            film.contents = reel[order[position]]
        }
        reloadOverlay()
        link?.invalidate()
        link = CADisplayLink(target: self, selector: #selector(tick))
        link?.add(to: .main, forMode: .common)
    }

    @objc private func tick(_ link: CADisplayLink) {
        if clock == 0 { clock = link.timestamp; editor.shown(order[position]); return }
        let step = 1 / Double(editor.fps)
        if link.timestamp - clock > 1 { clock = link.timestamp - step }
        let old = position
        while link.timestamp - clock >= step { clock += step; position += 1 }
        guard position != old else { return }
        if position >= order.count {
            if !editor.loop { editor.shown(reel.count - 1); editor.stop(); return }
            position %= order.count
        }
        let index = order[position]
        quiet { film.contents = reel[index] }
        editor.shown(index)
    }

    func endPlay() {
        link?.invalidate(); link = nil
        reel = []
        quiet {
            film.isHidden = true; film.contents = nil; ink.isHidden = false; top.isHidden = false
            ghosts.forEach { $0.isHidden = false }
        }
    }

    override func willMove(toWindow window: UIWindow?) {
        super.willMove(toWindow: window)
        if window == nil { link?.invalidate(); link = nil }
    }
}

struct CanvasStage: UIViewRepresentable {
    let editor: Editor
    func makeUIView(context: Context) -> CanvasView { CanvasView(editor) }
    func updateUIView(_ view: CanvasView, context: Context) {}
}
