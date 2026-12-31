import Combine
import SwiftUI

enum Tool: String, Codable, CaseIterable, Identifiable {
    case pen, pencil, marker, erase, cut, fill, select
    var id: String { rawValue }
    var title: String {
        switch self {
        case .pen: return "펜"
        case .pencil: return "연필"
        case .marker: return "마커"
        case .erase: return "지우개"
        case .cut: return "획 지우개"
        case .fill: return "채우기"
        case .select: return "선택과 이동"
        }
    }
    var icon: String {
        switch self {
        case .pen: return "pencil.tip"
        case .pencil: return "pencil"
        case .marker: return "highlighter"
        case .erase: return "eraser"
        case .cut: return "scissors"
        case .fill: return "drop.fill"
        case .select: return "lasso"
        }
    }
    var hasSize: Bool { self != .fill && self != .select }
    var op: OpKind? { OpKind(rawValue: rawValue) }
}

/// 다음에 켤 때도 남는 도구 설정
struct Options: Codable, Equatable {
    var tool = Tool.pen
    var color: UInt32 = 0x1b1b1f
    var sizes: [String: Double] = ["pen": 10, "pencil": 12, "marker": 44, "erase": 44, "cut": 24]
    var onion = true
    var before = 1
    var after = 0
    var alpha = 0.3
    var tint = false
    var steady = 0.35
    var pressure = true
    var finger: Bool?           // nil이면 펜슬을 쓰기 전까지만 손가락으로 그린다
    var reach = 40.0
    var multi = true

    static func load() -> Options {
        UserDefaults.standard.data(forKey: "options").flatMap { try? JSONDecoder().decode(Options.self, from: $0) } ?? Options()
    }
    func save() { UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: "options") }
}

enum PathMode: Equatable {
    case off, waiting, ready
}

/// 화면이 캔버스에 부탁하는 일
@MainActor protocol CanvasPort: AnyObject {
    func reload()               // 현재 프레임과 흐린 앞뒤 프레임
    func reloadOnion()
    func reloadOverlay()
    func fit()
    func play(_ frames: [CGImage], order: [Int])
    func endPlay()
    var busy: Bool { get }
}

@MainActor
final class Editor: ObservableObject {
    let id: String, w: Int, h: Int
    @Published var name: String { didSet { if name != oldValue { scheduleSave() } } }
    @Published var paper: RGB { didSet { canvas?.reload(); scheduleSave() } }
    @Published var fps: Int { didSet { if fps != oldValue { scheduleSave() } } }
    @Published var loop: Bool { didSet { scheduleSave() } }
    @Published private(set) var frames: [Frame]
    @Published private(set) var current = 0
    @Published private(set) var undoStack: [([Frame], Int)] = []
    @Published private(set) var redoStack: [([Frame], Int)] = []
    @Published var options = Options.load() {
        didSet {
            guard options != oldValue else { return }
            options.save()
            if options.tool != oldValue.tool { selection = []; pathMode = .off }
            canvas?.reloadOnion(); canvas?.reloadOverlay()
        }
    }
    @Published var selection: Set<Op> = [] { didSet { canvas?.reloadOverlay() } }
    @Published var pathMode = PathMode.off { didSet { canvas?.reloadOverlay() } }
    var path: MotionPath? { didSet { canvas?.reloadOverlay() } }
    @Published var pathCount = 12 { didSet { canvas?.reloadOverlay() } }
    @Published var pathEase = false { didSet { canvas?.reloadOverlay() } }
    @Published var pathTurn = false
    @Published var pathOver = false
    @Published private(set) var playing = false
    @Published private(set) var preparing = false
    @Published private(set) var saveText = ""
    @Published private(set) var saveFailed = false
    @Published var toast: String?
    @Published var penSeen = false
    @Published private(set) var thumbs: [Int: CGImage] = [:]

    weak var canvas: CanvasPort?
    private var file: String?
    private var saveTask: Task<Void, Never>?
    private var writing: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private var playToken = 0
    private var lastTool = Tool.pen
    private var cache: [(Int, CGImage)] = []
    private var thumbJobs = Set<Int>()
    private let thumbQueue = DispatchQueue(label: "thumbs", qos: .userInitiated)

    init(_ doc: Doc, file: String?) {
        id = doc.id; w = doc.w; h = doc.h
        name = doc.name; paper = doc.paper; fps = doc.fps; loop = doc.loop; frames = doc.frames
        self.file = file
        makeThumbs()
        if file == nil { scheduleSave() } else { saveText = "자동 저장됨" }
    }

    var frame: Frame { frames[current] }
    var doc: Doc {
        var d = Doc()
        d.id = id; d.name = name; d.w = w; d.h = h; d.paper = paper; d.fps = fps; d.loop = loop; d.frames = frames
        return d
    }
    var fingerDraws: Bool { options.finger ?? !penSeen }
    var size: Double {
        get { options.sizes[options.tool.rawValue] ?? 10 }
        set { options.sizes[options.tool.rawValue] = newValue }
    }

    func say(_ text: String) {
        toast = text
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            if !Task.isCancelled { self?.toast = nil }
        }
    }

    // MARK: 그림 캐시

    func image(_ frame: Frame) -> CGImage {
        if let i = cache.firstIndex(where: { $0.0 == frame.stamp }) {
            let hit = cache.remove(at: i)
            cache.append(hit)
            return hit.1
        }
        let image = Raster(ops: frame.ops, w, h).image()
        remember(frame.stamp, image)
        return image
    }

    private func remember(_ stamp: Int, _ image: CGImage) {
        cache.append((stamp, image))
        if cache.count > 12 { cache.removeFirst() }
    }

    private func makeThumbs() {
        let live = Set(frames.map(\.stamp))
        // 되돌리기로 돌아올 수 있으니 조금 넉넉히 남긴다.
        if thumbs.count > live.count + 120 { thumbs = thumbs.filter { live.contains($0.key) } }
        for f in frames where thumbs[f.stamp] == nil && thumbJobs.insert(f.stamp).inserted {
            let ops = f.ops, stamp = f.stamp, w = self.w, h = self.h, known = cache.first { $0.0 == stamp }?.1
            thumbQueue.async { [weak self] in
                let small = Raster(200 * w / max(w, h), 200 * h / max(w, h))
                small.draw(known ?? Raster(ops: ops, w, h).image())
                let image = small.image()
                Task { @MainActor [weak self] in
                    self?.thumbs[stamp] = image
                    self?.thumbJobs.remove(stamp)
                }
            }
        }
    }

    // MARK: 바꾸기와 되돌리기

    private func commit(_ new: [Frame], _ index: Int? = nil) {
        undoStack.append((frames, current))
        if undoStack.count > 150 { undoStack.removeFirst() }
        redoStack = []
        apply(new, index ?? current)
    }

    private func apply(_ new: [Frame], _ index: Int) {
        current = min(current, new.count - 1)
        frames = new
        current = min(max(index, 0), new.count - 1)
        prune()
        makeThumbs()
        canvas?.reload()
        scheduleSave()
    }

    private func prune() {
        if !selection.isEmpty {
            let kept = selection.intersection(frame.ops)
            if kept != selection { selection = kept }
        }
        if selection.isEmpty && pathMode != .off { pathMode = .off }
    }

    func undo() {
        guard canvas?.busy != true, let last = undoStack.popLast() else { return }
        stop()
        redoStack.append((frames, current)); apply(last.0, last.1)
    }

    func redo() {
        guard canvas?.busy != true, let next = redoStack.popLast() else { return }
        stop()
        undoStack.append((frames, current)); apply(next.0, next.1)
    }

    /// 획이 끝났을 때. rendered는 방금 화면에 그린 결과라서 다시 그리지 않는다.
    func setOps(_ ops: [Op], rendered: CGImage? = nil) {
        var new = frames
        new[current].ops = ops
        if let rendered { remember(new[current].stamp, rendered) }
        commit(new)
    }

    // MARK: 프레임

    func go(_ index: Int) {
        stop()
        guard canvas?.busy != true, frames.indices.contains(index), index != current else { return }
        current = index
        prune()
        canvas?.reload()
    }
    func previous() { go(current == 0 ? frames.count - 1 : current - 1) }
    func next() { go(current == frames.count - 1 ? 0 : current + 1) }

    func add(copying source: Int? = nil) {
        stop()
        var new = Frame(), at = current
        if let source { new = frames[source]; new.id = Frame().id; new.hold = 1; at = source }
        new.at = nowMS()
        var list = frames
        list.insert(new, at: at + 1)
        commit(list, at + 1)
    }

    func addAtEnd() {
        stop()
        var new = Frame()
        new.at = nowMS()
        commit(frames + [new], frames.count)
    }

    func delete(_ index: Int) {
        stop()
        var list = frames
        list.remove(at: index)
        if list.isEmpty { list = [Frame()] }
        commit(list, index < current ? current - 1 : (index == current ? max(0, current - 1) : current))
        say("삭제했습니다. 실행 취소로 되돌릴 수 있어요")
    }

    func clear() {
        stop()
        selection = []
        setOps([])
        say("비웠습니다. 실행 취소로 되돌릴 수 있어요")
    }

    func hold(_ value: Int, at index: Int) {
        stop()
        var list = frames
        list[index].hold = min(max(value, 1), 60)
        commit(list)
    }

    func move(_ frameID: String, to target: Int) {
        stop()
        guard let from = frames.firstIndex(where: { $0.id == frameID }), from != target, frames.indices.contains(target) else { return }
        var list = frames
        let f = list.remove(at: from)
        list.insert(f, at: target)
        commit(list, target)
    }

    // MARK: 도구

    func toggleEraser() {
        guard canvas?.busy != true else { return }
        if options.tool == .erase { options.tool = lastTool } else { lastTool = options.tool; options.tool = .erase }
    }

    func selectAll() { selection = Set(frame.ops.filter { $0.kind != .erase }) }

    func deleteSelection() {
        let gone = selection
        selection = []
        setOps(frame.ops.filter { !gone.contains($0) })
    }

    func duplicateSelection() {
        _ = image(frame)
        let n = normalized(frame.ops), t = nowMS(), shift = CGAffineTransform(translationX: 40, y: 40)
        let copies = frame.ops.filter { selection.contains($0) }.map { n.map[$0]!.warped(shift, at: t) }
        let ops = frame.ops + copies
        selection = []
        setOps(ops)
        selection = Set(copies)
    }

    /// 선택한 획을 옮긴 결과로 바꾼다.
    func transformSelection(_ m: CGAffineTransform) {
        let n = normalized(frame.ops), picked = Set(selection.compactMap { n.map[$0] })
        var moved = Set<Op>()
        let ops = n.ops.map { op -> Op in
            guard picked.contains(op) else { return op }
            let new = op.warped(m)
            moved.insert(new)
            return new
        }
        selection = []
        setOps(ops)
        selection = moved
    }

    var selectionBox: CGRect { selection.reduce(CGRect.null) { $0.union($1.box) } }

    func makePath() {
        guard let path, !selection.isEmpty else { return }
        _ = image(frame)
        let stops = path.stops(pathCount, ease: pathEase)
        guard let first = stops.first else { return }
        let n = normalized(frame.ops), picked = Set(selection.compactMap { n.map[$0] }), t = nowMS()
        let center = CGPoint(x: selectionBox.midX, y: selectionBox.midY)
        var list = frames, added: [Frame] = []
        for (k, stop) in stops.enumerated() where k > 0 {
            var dx = stop.point.x - first.point.x, dy = stop.point.y - first.point.y
            if !pathTurn { dx = dx.rounded(); dy = dy.rounded() }
            let turn = pathTurn ? CGAffineTransform.about(center, angle: stop.angle - first.angle) : .identity
            let m = turn.concatenating(CGAffineTransform(translationX: dx, y: dy))
            if pathOver {
                let ops = n.ops.filter { picked.contains($0) }.map { $0.warped(m) }
                if list.indices.contains(current + k) { list[current + k].ops += ops } else {
                    var f = Frame(); f.at = t; f.ops = ops
                    list.append(f)
                }
            } else {
                var f = Frame(); f.at = t; f.hold = frame.hold
                f.ops = n.ops.map { picked.contains($0) ? $0.warped(m) : $0 }
                added.append(f)
            }
        }
        list.insert(contentsOf: added, at: current + 1)
        pathMode = .off
        self.path = nil
        commit(list)
        say("\(stops.count)프레임 움직임을 만들었습니다")
    }

    // MARK: 재생

    func togglePlay() { playing || preparing ? stop() : play() }

    private func play() {
        guard canvas?.busy != true else { return }
        pathMode = .off
        preparing = true
        playToken += 1
        let token = playToken, list = frames, w = self.w, h = self.h
        // 프레임이 많으면 해상도를 낮춰 메모리를 약 200MB 안에 둔다.
        let unique = Set(list.map(\.stamp)).count
        let k = min(1, (200_000_000 / Double(unique * w * h * 4)).squareRoot())
        let known = Dictionary(cache.map { ($0.0, $0.1) }, uniquingKeysWith: { a, _ in a })
        Task.detached(priority: .userInitiated) { [weak self] in
            var made: [Int: CGImage] = [:]
            for f in list where made[f.stamp] == nil {
                if await self?.playToken != token { return }
                autoreleasepool {
                    let full = known[f.stamp] ?? Raster(ops: f.ops, w, h).image()
                    if k == 1 { made[f.stamp] = full } else {
                        let small = Raster(Int(Double(w) * k), Int(Double(h) * k))
                        small.draw(full)
                        made[f.stamp] = small.image()
                    }
                }
            }
            let images = list.map { made[$0.stamp]! }
            await self?.start(images, token)
        }
    }

    private func start(_ images: [CGImage], _ token: Int) {
        guard token == playToken, preparing else { return }
        preparing = false; playing = true
        canvas?.play(images, order: frames.enumerated().flatMap { Array(repeating: $0.offset, count: $0.element.hold) })
    }

    func shown(_ index: Int) { if playing && index != current { current = index } }

    func stop() {
        guard playing || preparing else { return }
        playToken += 1
        playing = false; preparing = false
        canvas?.endPlay()
        prune()
        canvas?.reload()
    }

    // MARK: 자동 저장

    func scheduleSave() {
        saveText = "저장 중"
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            if !Task.isCancelled { self?.write() }
        }
    }

    private func write() {
        saveTask?.cancel(); saveTask = nil
        let json = doc.json(), name = self.name, before = writing
        writing = Task {
            await before?.value
            do {
                file = try await Store.shared.save(file: file, name: name, json: json)
                saveFailed = false
                if saveTask == nil { saveText = "자동 저장됨 " + Date().formatted(date: .omitted, time: .shortened) }
            } catch {
                saveFailed = true; saveText = "저장 실패"
                say("저장하지 못했습니다. 저장 공간을 확인해 주세요")
            }
        }
    }

    /// 화면을 나가거나 앱이 뒤로 갈 때 남은 변경을 바로 저장한다.
    func flush() async {
        if saveTask != nil { write() }
        await writing?.value
    }
}
