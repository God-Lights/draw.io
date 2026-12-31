import AVKit
import SwiftUI

struct EditorView: View {
    @ObservedObject var editor: Editor
    let close: () -> Void
    @Environment(\.horizontalSizeClass) private var width
    @State private var onionPanel = false
    @State private var export: ExportFormat?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    if width != .compact {
                        ToolRail(editor: editor, vertical: true)
                        Divider()
                    }
                    stage
                }
                Divider()
                if width == .compact {
                    ToolRail(editor: editor, vertical: false)
                    Divider()
                }
                TimelineBar(editor: editor)
            }
            .navigationTitle($editor.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar { bar }
        }
        .defersSystemGestures(on: .all)
        .sheet(item: $export) { ExportSheet(editor: editor, format: $0) }
    }

    @ToolbarContentBuilder private var bar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarLeading) {
            Button(action: close) { Label("작품", systemImage: "chevron.backward") }.accessibilityIdentifier("back")
            Button { editor.undo() } label: { Label("실행 취소", systemImage: "arrow.uturn.backward") }
                .disabled(editor.undoStack.isEmpty).keyboardShortcut("z").accessibilityIdentifier("undo")
            Button { editor.redo() } label: { Label("다시 실행", systemImage: "arrow.uturn.forward") }
                .disabled(editor.redoStack.isEmpty).keyboardShortcut("z", modifiers: [.command, .shift])
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button { onionPanel = true } label: {
                Label("전 프레임 흐리게 보기", systemImage: editor.options.onion ? "square.stack.3d.down.right.fill" : "square.stack.3d.down.right")
            }
            .popover(isPresented: $onionPanel) { OnionPanel(editor: editor) }
            Button { editor.canvas?.fit() } label: { Label("화면에 맞추기", systemImage: "arrow.up.left.and.down.right.magnifyingglass") }
            Button { editor.stop(); export = .lapse } label: { Label("타임랩스", systemImage: "timelapse") }
            Button { editor.stop(); export = .gif } label: { Label("내보내기", systemImage: "square.and.arrow.up") }.accessibilityIdentifier("export")
        }
    }

    private var stage: some View {
        CanvasStage(editor: editor)
            .overlay(alignment: .leading) {
                if editor.options.tool.hasSize && !editor.playing { SizeSlider(editor: editor).padding(.leading, 10) }
            }
            .overlay(alignment: .top) {
                VStack(spacing: 10) {
                    if let text = editor.toast {
                        Text(text).font(.callout).padding(.horizontal, 16).padding(.vertical, 10)
                            .background(.regularMaterial, in: Capsule()).allowsHitTesting(false).transition(.opacity)
                    }
                }
                .padding(10)
                .animation(.default, value: editor.toast)
            }
            .overlay(alignment: .bottom) {
                if editor.pathMode != .off { PathPanel(editor: editor).padding(10) }
                else if editor.options.tool == .select && !editor.selection.isEmpty && !editor.playing { SelectionBar(editor: editor).padding(10) }
            }
            .overlay { if editor.preparing { ProgressView("준비 중").padding(20).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14)) } }
    }
}

// MARK: - 도구

struct ToolRail: View {
    @ObservedObject var editor: Editor
    let vertical: Bool
    @State private var settings = false

    var body: some View {
        let layout = vertical ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 2))
        ScrollView(vertical ? .vertical : .horizontal, showsIndicators: false) {
            layout {
                ForEach(Tool.allCases) { tool in
                    let on = editor.options.tool == tool
                    Button { editor.options.tool = tool } label: {
                        Image(systemName: tool.icon).font(.system(size: 20)).frame(width: 46, height: 44)
                            .foregroundStyle(on ? Color(uiColor: .systemBackground) : Color.primary)
                            .background(on ? Color.primary : Color.clear, in: RoundedRectangle(cornerRadius: 11))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .hoverEffect()
                    .accessibilityLabel(tool.title)
                    .accessibilityIdentifier("tool-" + tool.rawValue)
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
                ColorPicker("색", selection: color, supportsOpacity: false).labelsHidden().frame(width: 46, height: 46)
                Button { settings = true } label: { Image(systemName: "slider.horizontal.3").font(.system(size: 20)).frame(width: 46, height: 44).contentShape(Rectangle()) }
                    .buttonStyle(.plain).accessibilityLabel("펜 설정")
                    .popover(isPresented: $settings) { SettingsPanel(editor: editor) }
            }
            .padding(vertical ? .vertical : .horizontal, 8)
        }
        .frame(width: vertical ? 62 : nil, height: vertical ? nil : 50)
        .background(.bar)
    }

    private var color: Binding<Color> {
        Binding {
            Color(cgColor: RGB(editor.options.color).cg)
        } set: {
            editor.options.color = $0.rgb.value
            if [.erase, .cut, .select].contains(editor.options.tool) { editor.options.tool = .pen }
        }
    }
}

extension Color {
    var rgb: RGB {
        let c = UIColor(self).cgColor.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil)?.components ?? [0, 0, 0, 1]
        let v = c.prefix(3).map { UInt32((min(max($0, 0), 1) * 255).rounded()) }
        return v.count == 3 ? RGB(v[0] << 16 | v[1] << 8 | v[2]) : RGB(0)
    }
}

/// 왼쪽에 떠 있는 굵기 조절. 가는 쪽을 더 세밀하게 고를 수 있다.
struct SizeSlider: View {
    @ObservedObject var editor: Editor
    @State private var dragging = false
    private let length: CGFloat = 190

    var body: some View {
        VStack(spacing: 8) {
            Slider(value: Binding(get: { log(editor.size) / log(120) }, set: { editor.size = pow(120, $0).rounded() })) { dragging = $0 }
                .frame(width: length).rotationEffect(.degrees(-90)).frame(width: 32, height: length)
                .accessibilityLabel("굵기").accessibilityValue("\(Int(editor.size))")
            Text("\(Int(editor.size))").font(.footnote).monospacedDigit()
        }
        .padding(.vertical, 12).padding(.horizontal, 6)
        .background(.regularMaterial, in: Capsule())
        .overlay(alignment: .leading) {
            if dragging {
                Circle().fill(Color.primary).frame(width: min(editor.size, 120), height: min(editor.size, 120))
                    .frame(width: 140, height: 140).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16)).offset(x: 58)
            }
        }
    }
}

struct SettingsPanel: View {
    @ObservedObject var editor: Editor
    var body: some View {
        Form {
            Section("펜") {
                LabeledContent("손떨림 보정") { Slider(value: $editor.options.steady, in: 0...0.9) }
                Toggle("필압으로 굵기 조절", isOn: $editor.options.pressure)
                Toggle("손가락으로도 그리기", isOn: Binding(get: { editor.fingerDraws }, set: { editor.options.finger = $0 }))
            }
            Section("선택") {
                LabeledContent("획 선택 범위") { Slider(value: $editor.options.reach, in: 8...90) }
            }
            Section("종이") {
                ColorPicker("종이 색", selection: Binding(get: { Color(cgColor: editor.paper.cg) }, set: { editor.paper = $0.rgb }), supportsOpacity: false)
            }
        }
        .frame(minWidth: 340, minHeight: 430)
        .presentationDetents([.medium, .large])
    }
}

struct OnionPanel: View {
    @ObservedObject var editor: Editor
    var body: some View {
        Form {
            Toggle("전 프레임 흐리게 보기", isOn: $editor.options.onion)
            Group {
                Stepper("이전 프레임 \(editor.options.before)장", value: $editor.options.before, in: 0...3)
                Stepper("다음 프레임 \(editor.options.after)장", value: $editor.options.after, in: 0...3)
                LabeledContent("진하기") { Slider(value: $editor.options.alpha, in: 0.05...0.8) }
                Toggle("색으로 구분", isOn: $editor.options.tint)
            }
            .disabled(!editor.options.onion)
        }
        .frame(minWidth: 330, minHeight: 310)
        .presentationDetents([.medium])
    }
}

struct SelectionBar: View {
    @ObservedObject var editor: Editor
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                Button { editor.path = nil; editor.pathMode = .waiting } label: { Label("길 따라 움직이기", systemImage: "point.topleft.down.to.point.bottomright.curvepath") }
                    .accessibilityIdentifier("path")
                Toggle("여러 개", isOn: $editor.options.multi).toggleStyle(.button)
                Button("전체") { editor.selectAll() }.accessibilityIdentifier("all")
                Button { editor.duplicateSelection() } label: { Label("선택 복제", systemImage: "plus.square.on.square").labelStyle(.iconOnly) }
                Button(role: .destructive) { editor.deleteSelection() } label: { Label("선택 삭제", systemImage: "trash").labelStyle(.iconOnly) }
                Button { editor.selection = [] } label: { Label("선택 해제", systemImage: "xmark").labelStyle(.iconOnly) }
            }
            .buttonStyle(.bordered).padding(8)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 520)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
    }
}

struct PathPanel: View {
    @ObservedObject var editor: Editor
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(editor.pathMode == .ready ? "점 하나가 한 프레임입니다" : "움직일 길을 한 획으로 그어 주세요").font(.headline)
            if editor.pathMode == .ready {
                HStack {
                    Text("\(editor.pathCount)프레임").monospacedDigit().frame(width: 84, alignment: .leading)
                    Slider(value: Binding(get: { Double(editor.pathCount) }, set: { editor.pathCount = Int($0.rounded()) }), in: 2...60)
                }
                Toggle("천천히 출발하고 멈추기", isOn: $editor.pathEase)
                Toggle("길 방향으로 회전", isOn: $editor.pathTurn)
                Toggle("이미 있는 뒤 프레임에 겹쳐 넣기", isOn: $editor.pathOver)
            }
            HStack {
                Button("취소") { editor.path = nil; editor.pathMode = .off }.buttonStyle(.bordered)
                Spacer()
                Button("프레임 만들기") { editor.makePath() }.buttonStyle(.borderedProminent).disabled(editor.pathMode != .ready)
                    .accessibilityIdentifier("make-path")
            }
        }
        .padding(16)
        .frame(maxWidth: 380)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
    }
}

// MARK: - 타임라인

struct TimelineBar: View {
    @ObservedObject var editor: Editor

    var body: some View {
        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    Button { editor.togglePlay() } label: { Image(systemName: editor.playing ? "pause.fill" : "play.fill").frame(width: 26, height: 22) }
                        .buttonStyle(.borderedProminent).keyboardShortcut(.space, modifiers: [])
                        .accessibilityLabel(editor.playing ? "멈춤" : "재생").accessibilityIdentifier("play")
                    icon("이전 프레임", "chevron.left") { editor.previous() }.keyboardShortcut(.leftArrow, modifiers: [])
                    Text("\(editor.current + 1) / \(editor.frames.count)").monospacedDigit().frame(minWidth: 58).accessibilityIdentifier("count")
                    icon("다음 프레임", "chevron.right") { editor.next() }.keyboardShortcut(.rightArrow, modifiers: [])
                    Toggle(isOn: $editor.loop) { Label("반복 재생", systemImage: "repeat").labelStyle(.iconOnly) }.toggleStyle(.button)
                    Stepper("\(editor.fps) fps", value: $editor.fps, in: 1...30).monospacedDigit().fixedSize()
                    Divider().frame(height: 24)
                    icon("빈 프레임 추가", "plus.rectangle") { editor.add() }.accessibilityIdentifier("add")
                    icon("프레임 복제", "plus.rectangle.on.rectangle") { editor.add(copying: editor.current) }
                    Stepper("길이 \(editor.frame.hold)", value: Binding(get: { editor.frame.hold }, set: { editor.hold($0, at: editor.current) }), in: 1...60).monospacedDigit().fixedSize()
                    Button("비우기") { editor.clear() }.disabled(editor.frame.ops.isEmpty)
                    icon("프레임 삭제", "trash") { editor.delete(editor.current) }
                    Text(editor.saveText).font(.footnote).foregroundStyle(editor.saveFailed ? Color.red : Color.secondary).accessibilityIdentifier("saved")
                }
                .padding(.horizontal, 14)
            }
            .frame(height: 50)
            strip
        }
        .background(.bar)
    }

    private func icon(_ title: String, _ name: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: name).font(.system(size: 18)).frame(minWidth: 30, minHeight: 40).contentShape(Rectangle()) }.accessibilityLabel(title)
    }

    private var strip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 8) {
                    ForEach(Array(editor.frames.enumerated()), id: \.element.id) { i, f in cell(i, f).id(f.id) }
                    Button { editor.addAtEnd() } label: {
                        Image(systemName: "plus").frame(width: 58, height: 58).background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain).accessibilityLabel("끝에 프레임 추가").padding(.bottom, 18)
                }
                .padding(.horizontal, 14)
            }
            .frame(height: 88)
            .onChange(of: editor.current) { _ in
                if editor.playing { proxy.scrollTo(editor.frame.id) } else { withAnimation { proxy.scrollTo(editor.frame.id) } }
            }
            .onAppear { proxy.scrollTo(editor.frame.id) }
        }
    }

    private func cell(_ i: Int, _ f: Frame) -> some View {
        let on = i == editor.current
        return VStack(spacing: 4) {
            ZStack {
                Color(cgColor: editor.paper.cg)
                if let image = editor.thumbs[f.stamp] { Image(decorative: image, scale: 1).resizable() }
            }
            .aspectRatio(CGFloat(editor.w) / CGFloat(editor.h), contentMode: .fit).frame(height: 58)
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(on ? Color.red : Color.gray.opacity(0.35), lineWidth: on ? 3 : 1))
            Text(f.hold > 1 ? "\(i + 1)  ×\(f.hold)" : "\(i + 1)").font(.caption).monospacedDigit().foregroundStyle(on ? Color.red : Color.secondary)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .onTapGesture { editor.go(i) }
        .draggable(f.id)
        .dropDestination(for: String.self) { ids, _ in
            guard let id = ids.first else { return false }
            editor.move(id, to: i)
            return true
        }
        .contextMenu {
            Button { editor.add(copying: i) } label: { Label("복제", systemImage: "plus.square.on.square") }
            Button { if i > 0 { editor.move(f.id, to: i - 1) } } label: { Label("앞으로 옮기기", systemImage: "arrow.left") }.disabled(i == 0)
            Button { editor.move(f.id, to: i + 1) } label: { Label("뒤로 옮기기", systemImage: "arrow.right") }.disabled(i == editor.frames.count - 1)
            Button(role: .destructive) { editor.delete(i) } label: { Label("삭제", systemImage: "trash") }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("프레임 \(i + 1)")
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }
}

// MARK: - 내보내기

struct ExportSheet: View {
    let editor: Editor
    @State var format: ExportFormat
    @AppStorage("exportSize") private var side = 800
    @AppStorage("lapseSeconds") private var seconds = 20
    @AppStorage("lapseFinale") private var finale = true
    @State private var progress: Double?
    @State private var result: URL?
    @State private var player: AVPlayer?
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("형식", selection: $format) { ForEach(ExportFormat.allCases) { Text($0.title).tag($0) } }
                    if format == .lapse {
                        Picker("그리는 과정 길이", selection: $seconds) { ForEach([10, 20, 30, 60], id: \.self) { Text("\($0)초").tag($0) } }
                        Toggle("끝에 완성된 애니메이션 붙이기", isOn: $finale)
                    }
                    if [.gif, .video, .lapse].contains(format) {
                        Picker("크기", selection: $side) { Text("작게").tag(480); Text("보통").tag(800); Text("크게").tag(1280) }
                    }
                } footer: {
                    Text(format == .project ? "나중에 다시 가져와 이어 그릴 수 있습니다." : "파일 앱의 나의 iPad > 프레임 작화대 > 내보내기에 저장됩니다.")
                }
                .disabled(progress != nil)
                if let progress { Section { ProgressView(value: progress) { Text("만드는 중") } } }
                if let failure { Section { Text(failure).foregroundStyle(.red) } }
                if let result {
                    Section("완성") {
                        if let player { VideoPlayer(player: player).frame(height: 240).listRowInsets(EdgeInsets()) } else if format != .project {
                            AsyncImage(url: result) { $0.resizable().scaledToFit() } placeholder: { ProgressView() }.frame(maxHeight: 240)
                        }
                        ShareLink(item: result) { Label("\(result.lastPathComponent) 공유하기", systemImage: "square.and.arrow.up") }.accessibilityIdentifier("share")
                    }
                }
            }
            .navigationTitle("내보내기").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("닫기") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("만들기", action: start).disabled(progress != nil).accessibilityIdentifier("make") }
            }
            .onChange(of: format) { _ in result = nil; player = nil; failure = nil }
        }
        .interactiveDismissDisabled(progress != nil)
    }

    private func start() {
        result = nil; player = nil; failure = nil; progress = 0
        let job = ExportJob(doc: editor.doc, current: editor.current, format: format, longSide: side, seconds: seconds, finale: finale)
        let name = editor.name + (format == .lapse ? " 타임랩스" : "")
        Task {
            let url = await Store.shared.exportURL(name: name, ext: job.format.ext)
            do {
                try await Task.detached(priority: .userInitiated) {
                    var last = 0.0
                    try job.run(to: url) { p in
                        if p - last > 0.02 { last = p; Task { @MainActor in if progress != nil { progress = p } } }
                    }
                }.value
                result = url
                if url.pathExtension == "mp4" { player = AVPlayer(url: url); player?.play() }
            } catch {
                try? FileManager.default.removeItem(at: url)
                failure = (error as? ExportError)?.errorDescription ?? "만들지 못했습니다. 크기를 줄여 다시 해 보세요."
            }
            progress = nil
        }
    }
}
