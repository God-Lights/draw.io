import SwiftUI
import UniformTypeIdentifiers

@main
struct FrameAnimApp: App {
    var body: some Scene { WindowGroup { RootView() } }
}

struct RootView: View {
    @State private var editor: Editor?
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Group {
            if let editor {
                EditorView(editor: editor) {
                    Task { await editor.flush(); self.editor = nil }
                }
                .id(ObjectIdentifier(editor))
            } else {
                GalleryView { doc, file in editor = Editor(doc, file: file) }
            }
        }
        .tint(.red)
        .onChange(of: phase) { new in
            guard new != .active, let editor else { return }
            editor.stop()
            let app = UIApplication.shared
            var id = UIBackgroundTaskIdentifier.invalid
            id = app.beginBackgroundTask { app.endBackgroundTask(id) }
            Task { await editor.flush(); app.endBackgroundTask(id) }
        }
    }
}

// MARK: - 작품 목록

struct GalleryView: View {
    let open: (Doc, String?) -> Void
    @State private var works: [Work]?
    @State private var covers: [Work: CGImage] = [:]
    @State private var importing = false
    @State private var renaming: Work?
    @State private var newName = ""
    @State private var deleting: Work?
    @State private var problem: String?
    @State private var loading: Work?

    private let shapes: [(String, String, Int, Int)] = [
        ("가로 16:9", "rectangle", 1600, 900), ("4:3", "rectangle", 1440, 1080),
        ("정사각형", "square", 1200, 1200), ("세로 9:16", "rectangle.portrait", 900, 1600)
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                if let works {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 20)], spacing: 24) {
                        ForEach(works) { cell($0) }
                    }
                    .padding(20)
                    if works.isEmpty {
                        VStack(spacing: 12) {
                            Image(systemName: "film.stack").font(.system(size: 44)).foregroundStyle(.secondary)
                            Text("아직 작품이 없습니다").font(.title3)
                            Text("오른쪽 위 더하기를 눌러 시작하세요.").foregroundStyle(.secondary)
                        }
                        .padding(.top, 120)
                    }
                }
            }
            .navigationTitle("작품")
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { importing = true } label: { Label("가져오기", systemImage: "square.and.arrow.down") }
                    Menu {
                        ForEach(shapes, id: \.0) { s in
                            Button {
                                var doc = Doc()
                                doc.w = s.2; doc.h = s.3
                                open(doc, nil)
                            } label: { Label(s.0, systemImage: s.1) }
                        }
                    } label: { Label("새 작품", systemImage: "plus") }
                    .accessibilityIdentifier("new")
                }
            }
        }
        .task { await refresh(first: true) }
        .refreshable { await refresh() }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            guard case .success(let url) = result else { return }
            act("프로젝트 파일이 아니거나 손상된 파일입니다.") { _ = try await Store.shared.add(from: url) }
        }
        .alert("이름 바꾸기", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("작품 이름", text: $newName)
            Button("취소", role: .cancel) {}
            Button("바꾸기") { if let w = renaming { let n = newName; act("이름을 바꾸지 못했습니다.") { try await Store.shared.rename(w.file, to: n) } } }
        }
        .confirmationDialog("\(deleting?.file ?? "") 작품을 삭제할까요?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("영구 삭제", role: .destructive) { if let w = deleting { act("삭제하지 못했습니다.") { try await Store.shared.delete(w.file) } } }
        } message: { Text("되돌릴 수 없습니다.") }
        .alert("알림", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("확인", role: .cancel) {}
        } message: { Text(problem ?? "") }
    }

    private func cell(_ work: Work) -> some View {
        Button {
            guard loading == nil else { return }
            loading = work
            Task {
                do { open(try await Store.shared.load(work.file), work.file) } catch { problem = "열 수 없는 파일입니다." }
                loading = nil
            }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12).fill(Color(uiColor: .secondarySystemBackground))
                    if let image = covers[work] {
                        Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 4)).padding(10)
                    }
                    if loading == work { ProgressView().padding(14).background(.regularMaterial, in: Circle()) }
                }
                .aspectRatio(16 / 10, contentMode: .fit)
                Text(work.file).font(.headline).lineLimit(1)
                Text(work.date, format: .dateTime.month().day().hour().minute()).font(.subheadline).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("work")
        .contextMenu {
            Button { newName = work.file; renaming = work } label: { Label("이름 바꾸기", systemImage: "pencil") }
            Button { act("복제하지 못했습니다.") { try await Store.shared.duplicate(work.file) } } label: { Label("복제", systemImage: "plus.square.on.square") }
            Button(role: .destructive) { deleting = work } label: { Label("삭제", systemImage: "trash") }
        }
        .task(id: work) { covers[work] = await Store.shared.cover(work) }
    }

    private func act(_ failure: String, _ body: @escaping () async throws -> Void) {
        Task {
            do { try await body() } catch { problem = failure }
            await refresh()
        }
    }

    private func refresh(first: Bool = false) async {
        var list = await Store.shared.list()
        if first && list.isEmpty && !UserDefaults.standard.bool(forKey: "seeded") {
            let doc = await Task.detached { Doc.sample() }.value
            _ = try? await Store.shared.save(file: nil, name: doc.name, json: doc.json())
            list = await Store.shared.list()
        }
        UserDefaults.standard.set(true, forKey: "seeded")
        works = list
    }
}
