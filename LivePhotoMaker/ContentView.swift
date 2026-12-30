import SwiftUI
import PhotosUI

struct ContentView: View {
    @State private var selectedItems: [PhotosPickerItem] = []
    @State private var images: [UIImage] = []
    @State private var settings = LivePhotoSettings()
    @State private var busy = false
    @State private var done = 0
    @State private var total = 0
    @State private var statusText = "选图后点「批量生成实况图」"
    @State private var errorMessage: String?

    private let engine = LivePhotoEngine()

    var body: some View {
        NavigationStack {
            Form {
                Section("1. 选择图片（可多选整组）") {
                    PhotosPicker(selection: $selectedItems,
                                 matching: .images,
                                 photoLibrary: .shared()) {
                        Label("从相册选图", systemImage: "photo.on.rectangle.angled")
                    }
                    .disabled(busy)
                    .onChange(of: selectedItems) { newItems in
                        Task { await loadImages(newItems) }
                    }
                    if !images.isEmpty {
                        Text("已选 \(images.count) 张")
                            .font(.caption).foregroundStyle(.secondary)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(images.indices, id: \.self) { idx in
                                    ZStack(alignment: .topTrailing) {
                                        Image(uiImage: images[idx])
                                            .resizable().scaledToFill()
                                            .frame(width: 72, height: 96)
                                            .clipped().cornerRadius(8)
                                        Button {
                                            images.remove(at: idx)
                                        } label: {
                                            Image(systemName: "xmark.circle.fill")
                                                .foregroundStyle(.white, .black.opacity(0.6))
                                                .font(.caption)
                                        }
                                        .buttonStyle(.plain)
                                        .padding(2)
                                    }
                                }
                            }
                        }
                        Button("清空选图", role: .destructive) {
                            images.removeAll(); selectedItems.removeAll()
                        }.font(.caption)
                    }
                }

                Section("2. 批量加字（留空即不加字）") {
                    TextField("主标题 / 封面大字", text: $settings.overlayText)
                    TextField("副标题 / 价格 / 角标（可选）", text: $settings.subtitle)
                    Picker("文字位置", selection: $settings.textPosition) {
                        ForEach(LivePhotoSettings.TextPosition.allCases) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented)
                    HStack {
                        Text("字号")
                        Slider(value: $settings.fontSize, in: 28...96, step: 2)
                        Text("\(Int(settings.fontSize))").monospacedDigit().frame(width: 34)
                    }
                    HStack {
                        Text("颜色")
                        ColorPicker("", selection: $settings.textColor, supportsOpacity: false)
                        Toggle("描边阴影", isOn: $settings.shadowEnabled)
                    }
                }

                Section("3. 动效参数") {
                    Picker("动效", selection: $settings.motion) {
                        ForEach(LivePhotoSettings.MotionType.allCases) { Text($0.rawValue).tag($0) }
                    }
                    HStack {
                        Text("时长")
                        Slider(value: $settings.duration, in: 1.5...3.0, step: 0.5)
                        Text(String(format: "%.1f 秒", settings.duration)).frame(width: 62)
                    }
                    Text("统一输出 3:4 竖版 1080×1440，HEIC + H.264 MOV 原生配对")
                        .font(.caption).foregroundStyle(.secondary)
                }

                Section {
                    Button {
                        runBatch()
                    } label: {
                        HStack {
                            Spacer()
                            if busy {
                                ProgressView().tint(.white)
                                Text("生成中 \(done)/\(total)")
                            } else {
                                Text("批量生成实况图（\(images.count) 张）").bold()
                            }
                            Spacer()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(busy || images.isEmpty)

                    if busy {
                        ProgressView(value: total > 0 ? Double(done) / Double(total) : 0)
                        Text(statusText).font(.caption).foregroundStyle(.secondary)
                    }
                    if let errorMessage {
                        Text(errorMessage).font(.caption).foregroundStyle(.red)
                    }
                } footer: {
                    Text("生成后自动存入 iPhone 相册，长按即可动；可直接在小红书发布页从相册选这些实况图。")
                }
            }
            .navigationTitle("静图转实况")
        }
    }

    @MainActor
    private func loadImages(_ items: [PhotosPickerItem]) async {
        guard !items.isEmpty else { return }
        var loaded: [UIImage] = []
        for item in items {
            if let data = try? await item.loadTransferable(type: Data.self),
               let img = UIImage(data: data) {
                loaded.append(img)
            }
        }
        if !loaded.isEmpty { images = loaded }
        statusText = "已就绪 \(images.count) 张"
    }

    @MainActor
    private func runBatch() {
        guard !images.isEmpty, !busy else { return }
        busy = true
        errorMessage = nil
        done = 0
        total = images.count
        let snapshot = images
        let cfg = settings
        Task { @MainActor in
            do {
                try await engine.convert(images: snapshot, settings: cfg) { current, all, text in
                    Task { @MainActor in
                        done = current; total = all; statusText = text
                    }
                }
            } catch {
                errorMessage = error.localizedDescription
                statusText = "失败：\(error.localizedDescription)"
            }
            busy = false
        }
    }
}
