import CoreGraphics
import Foundation

// 앱 폴더: 파일 앱 > 나의 iPad > 프레임 작화대

struct Work: Identifiable, Hashable {
    var file: String        // 확장자를 뺀 파일 이름이 곧 작품 이름
    var date: Date
    var id: String { file }
}

actor Store {
    static let shared = Store()
    private let fm = FileManager.default
    private let root = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    private var works: URL { root.appendingPathComponent("작품", isDirectory: true) }
    private var exports: URL { root.appendingPathComponent("내보내기", isDirectory: true) }

    private func prepare() {
        try? fm.createDirectory(at: works, withIntermediateDirectories: true)
        try? fm.createDirectory(at: exports, withIntermediateDirectories: true)
    }

    static func clean(_ name: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters).union(.newlines)
        var text = name.components(separatedBy: bad).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        while text.hasPrefix(".") { text.removeFirst() }
        text = String(text.prefix(60)).trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? "이름 없음" : text
    }

    private func url(_ file: String) -> URL { works.appendingPathComponent(file + ".json") }

    private func free(_ stem: String, _ ext: String, in folder: URL) -> String {
        var result = stem, n = 2
        while fm.fileExists(atPath: folder.appendingPathComponent("\(result).\(ext)").path) { result = "\(stem) \(n)"; n += 1 }
        return result
    }

    /// 저장하고 실제 파일 이름을 돌려준다. 이름이 바뀌었으면 파일 이름도 바꾼다.
    func save(file: String?, name: String, json: String) throws -> String {
        prepare()
        let wanted = Store.clean(name)
        var stem: String
        if let file, fm.fileExists(atPath: url(file).path) {
            stem = file
            let numbered = file.hasPrefix(wanted + " ") && Int(file.dropFirst(wanted.count + 1)) != nil
            if file != wanted && !numbered {
                stem = free(wanted, "json", in: works)
                try fm.moveItem(at: url(file), to: url(stem))
            }
        } else { stem = free(wanted, "json", in: works) }
        // 다 쓴 뒤 바꿔치기해서, 도중에 꺼져도 이전 저장본이 남는다.
        try Data(json.utf8).write(to: url(stem), options: .atomic)
        return stem
    }

    func load(_ file: String) throws -> Doc {
        var doc = try Doc(data: Data(contentsOf: url(file)))
        doc.name = file
        return doc
    }

    func list() -> [Work] {
        prepare()
        let key = URLResourceKey.contentModificationDateKey
        let all = (try? fm.contentsOfDirectory(at: works, includingPropertiesForKeys: [key], options: .skipsHiddenFiles)) ?? []
        return all.filter { $0.pathExtension.lowercased() == "json" }.map {
            Work(file: $0.deletingPathExtension().lastPathComponent,
                 date: (try? $0.resourceValues(forKeys: [key]))?.contentModificationDate ?? .distantPast)
        }.sorted { $0.date > $1.date }
    }

    func delete(_ file: String) throws { try fm.removeItem(at: url(file)) }

    func duplicate(_ file: String) throws {
        try fm.copyItem(at: url(file), to: url(free(file + " 사본", "json", in: works)))
    }

    func rename(_ file: String, to name: String) throws {
        let wanted = Store.clean(name)
        if wanted != file { try fm.moveItem(at: url(file), to: url(free(wanted, "json", in: works))) }
    }

    /// 다른 곳에서 가져온 프로젝트 파일을 확인하고 작품 폴더에 복사한다.
    func add(from source: URL) throws -> String {
        prepare()
        let open = source.startAccessingSecurityScopedResource()
        defer { if open { source.stopAccessingSecurityScopedResource() } }
        let data = try Data(contentsOf: source)
        _ = try Doc(data: data)
        let stem = free(Store.clean(source.deletingPathExtension().lastPathComponent), "json", in: works)
        try data.write(to: url(stem), options: .atomic)
        return stem
    }

    func exportURL(name: String, ext: String) -> URL {
        prepare()
        let stem = free(Store.clean(name), ext, in: exports)
        return exports.appendingPathComponent("\(stem).\(ext)")
    }

    private var covers: [Work: CGImage] = [:]
    /// 목록에 보일 그림: 그린 내용이 있는 첫 프레임
    func cover(_ work: Work) -> CGImage? {
        if let hit = covers[work] { return hit }
        guard let doc = try? load(work.file), let frame = doc.frames.first(where: { !$0.ops.isEmpty }) ?? doc.frames.first else { return nil }
        let k = 480 / Double(max(doc.w, doc.h))
        let image = ExportJob.flat(frame.ops, doc, Int(Double(doc.w) * k), Int(Double(doc.h) * k))
        covers[work] = image
        return image
    }
}
