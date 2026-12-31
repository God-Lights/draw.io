import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// GIF, 영상, 타임랩스 만들기. 모두 백그라운드에서 돈다.

struct ExportError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

enum ExportFormat: String, CaseIterable, Identifiable {
    case gif, video, lapse, png, project
    var id: String { rawValue }
    var title: String {
        switch self {
        case .gif: return "움직이는 GIF"
        case .video: return "영상"
        case .lapse: return "타임랩스"
        case .png: return "현재 프레임 그림"
        case .project: return "프로젝트 파일"
        }
    }
    var ext: String {
        switch self {
        case .gif: return "gif"
        case .video, .lapse: return "mp4"
        case .png: return "png"
        case .project: return "json"
        }
    }
}

struct ExportJob {
    var doc: Doc
    var current: Int
    var format: ExportFormat
    var longSide = 800
    var seconds = 20
    var finale = true

    /// url에 파일을 쓴다. progress는 0...1
    func run(to url: URL, progress: @escaping (Double) -> Void) throws {
        let k = Double(longSide) / Double(max(doc.w, doc.h))
        let w = Int((Double(doc.w) * k / 2).rounded()) * 2, h = Int((Double(doc.h) * k / 2).rounded()) * 2
        try? FileManager.default.removeItem(at: url)
        switch format {
        case .project:
            try Data(doc.json().utf8).write(to: url, options: .atomic)
        case .png:
            guard let out = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw ExportError("그림 파일을 만들지 못했습니다.") }
            CGImageDestinationAddImage(out, ExportJob.flat(doc.frames[current].ops, doc, doc.w, doc.h), nil)
            if !CGImageDestinationFinalize(out) { throw ExportError("그림 파일을 저장하지 못했습니다.") }
        case .gif:
            try gif(url, w, h, progress)
        case .video:
            var start = 0
            let times = doc.frames.map { f -> Int in defer { start += f.hold }; return start }
            try movie(url, w, h, times: times, end: start, scale: doc.fps, progress) { i, out in
                out.draw(ExportJob.flat(doc.frames[i].ops, doc, w, h))
            }
        case .lapse:
            guard let lapse = Timelapse(doc, w, h, seconds: Double(seconds), finale: finale) else { throw ExportError("아직 그린 내용이 없습니다.") }
            let n = max(1, Int(lapse.total * 30))
            try movie(url, w, h, times: Array(0..<n), end: n, scale: 30, progress) { i, out in lapse.draw(out, Double(i) / 30) }
        }
    }

    static func flat(_ ops: [Op], _ doc: Doc, _ w: Int, _ h: Int) -> CGImage {
        let out = Raster(w, h)
        out.fill(doc.paper)
        out.draw(Raster(ops: ops, doc.w, doc.h).image())
        return out.image()
    }

    private func gif(_ url: URL, _ w: Int, _ h: Int, _ progress: (Double) -> Void) throws {
        guard let out = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, doc.frames.count, nil) else { throw ExportError("GIF를 만들지 못했습니다.") }
        if doc.loop {
            CGImageDestinationSetProperties(out, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        }
        // GIF는 1/100초 단위라서, 어긋난 만큼을 다음 프레임에 넘긴다.
        var ideal = 0.0, done = 0
        for (i, f) in doc.frames.enumerated() {
            autoreleasepool {
                ideal += 100 * Double(f.hold) / Double(doc.fps)
                let cs = max(2, Int(ideal.rounded()) - done)
                done += cs
                let time = Double(cs) / 100
                CGImageDestinationAddImage(out, ExportJob.flat(f.ops, doc, w, h),
                    [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: time, kCGImagePropertyGIFUnclampedDelayTime: time]] as CFDictionary)
            }
            progress(Double(i + 1) / Double(doc.frames.count))
        }
        if !CGImageDestinationFinalize(out) { throw ExportError("GIF를 저장하지 못했습니다.") }
    }

    private func movie(_ url: URL, _ w: Int, _ h: Int, times: [Int], end: Int, scale: Int,
                       _ progress: (Double) -> Void, _ draw: (Int, Raster) -> Void) throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 8_000_000]
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? ExportError("영상을 만들지 못했습니다.") }
        writer.startSession(atSourceTime: .zero)
        let out = Raster(w, h)
        for (i, time) in times.enumerated() {
            try autoreleasepool {
                draw(i, out)
                while !input.isReadyForMoreMediaData {
                    if writer.status != .writing { throw writer.error ?? ExportError("영상을 만들지 못했습니다.") }
                    usleep(2000)
                }
                var made: CVPixelBuffer?
                guard let pool = adaptor.pixelBufferPool,
                      CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made) == kCVReturnSuccess, let buffer = made else { throw ExportError("영상 메모리가 부족합니다. 크기를 줄여 주세요.") }
                CVPixelBufferLockBaseAddress(buffer, [])
                let to = CVPixelBufferGetBaseAddress(buffer)!, row = CVPixelBufferGetBytesPerRow(buffer)
                for y in 0..<h { memcpy(to + y * row, out.ctx.data! + y * w * 4, w * 4) }
                CVPixelBufferUnlockBaseAddress(buffer, [])
                if !adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(time), timescale: CMTimeScale(scale))) {
                    throw writer.error ?? ExportError("영상을 만들지 못했습니다.")
                }
            }
            progress(Double(i + 1) / Double(times.count))
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(end), timescale: CMTimeScale(scale)))
        let wait = DispatchSemaphore(value: 0)
        writer.finishWriting { wait.signal() }
        wait.wait()
        if writer.status != .completed { throw writer.error ?? ExportError("영상을 저장하지 못했습니다.") }
    }
}

/// 획마다 남긴 시각 순서로 다시 그린다. 시간은 앞으로만 간다.
final class Timelapse {
    private struct Event { var i: Int, k: Int, at: Double, op: Op?, base: [Op], weight: Double }
    private final class Part {
        let op: Op, brush: Stroker, onTop: Bool
        var pts: [Pt] = []
        init(_ op: Op, _ brush: Stroker, onTop: Bool) { self.op = op; self.brush = brush; self.onTop = onTop }
    }

    let total: Double
    private let doc: Doc, seconds: Double, w: Int, h: Int
    private var events: [Event] = [], weight = 0.0
    private let base: Raster, top: Raster
    private var got: [[Op]], n = 0, sum = 0.0, shown = -1, part: Part?
    private var film: [CGImage] = [], order: [Int] = []

    init?(_ doc: Doc, _ w: Int, _ h: Int, seconds: Double, finale: Bool) {
        self.doc = doc; self.w = w; self.h = h; self.seconds = seconds
        base = Raster(doc.w, doc.h); top = Raster(doc.w, doc.h)
        got = doc.frames.map { _ in [] }
        for (i, f) in doc.frames.enumerated() {
            let old = f.ops.filter { $0.at < f.at }
            if !old.isEmpty { events.append(Event(i: i, k: -1, at: f.at, op: nil, base: old, weight: 6)) }
            for (k, op) in f.ops.enumerated() where op.at >= f.at {
                events.append(Event(i: i, k: k, at: op.at, op: op, base: [], weight: op.kind == .fill ? 10 : Double(min(160, max(6, op.pts.count)))))
            }
        }
        if events.isEmpty { total = 0; return nil }
        events.sort { ($0.at, $0.i, $0.k) < ($1.at, $1.i, $1.k) }
        weight = events.reduce(0) { $0 + $1.weight }
        var end = 0.0
        if finale && doc.frames.count > 1 {
            order = doc.frames.enumerated().flatMap { Array(repeating: $0.offset, count: $0.element.hold) }
            let one = Double(order.count) / Double(doc.fps)
            end = one * max(1, (2 / one).rounded(.up))
            film = doc.frames.map { ExportJob.flat($0.ops, doc, w, h) }
        }
        total = seconds + 0.6 + end
    }

    func draw(_ out: Raster, _ t: Double) {
        if !film.isEmpty && t >= seconds + 0.6 {
            out.draw(film[order[Int((t - seconds - 0.6) * Double(doc.fps)) % order.count]])
            return
        }
        let goal = min(1, t / seconds) * weight
        while n < events.count && goal > sum {
            let e = events[n]
            if e.i != shown { shown = e.i; base.clear(); for op in got[e.i] { base.draw(op) } }
            let k = min(1, (goal - sum) / e.weight)
            if let op = e.op, op.kind != .fill {
                if part == nil {
                    let onTop = op.kind == .marker || !op.erasers.isEmpty
                    part = Part(op, Stroker((onTop ? top : base).ctx, op), onTop: onTop)
                }
                let to = k >= 1 ? op.pts.count : Int(k * Double(op.pts.count))
                if to > part!.pts.count { part!.pts += op.pts[part!.pts.count..<to] }
                if to > 0 { part!.brush.feed(part!.pts, end: k >= 1) }
            }
            if k < 1 { break }
            if part?.onTop == true { top.clear(); base.draw(part!.op) }
            if let op = e.op { if op.kind == .fill { base.draw(op) }; got[e.i].append(op) } else {
                for op in e.base { base.draw(op) }
                got[e.i] += e.base
            }
            part = nil; sum += e.weight; n += 1
        }
        out.fill(doc.paper)
        out.draw(base.image())
        if let part, part.onTop { out.draw(top.image(), alpha: part.op.kind == .marker ? 0.5 : 1) }
    }
}
