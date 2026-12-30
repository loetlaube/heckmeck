import CHikmicro
import Combine
import SwiftUI
import UniformTypeIdentifiers

// Use the property wrapper on SDKs whose SwiftUI macros require full Xcode.
private typealias ViewState<Value> = State<Value>

@main
struct PreviewApp: App {
    var body: some Scene {
        Window("Heckmeck", id: "preview") {
            PreviewWindow()
                .frame(minWidth: 680, minHeight: 450)
        }
        .defaultSize(width: 940, height: 640)
    }
}

@MainActor
private final class PreviewModel: ObservableObject {
    struct LiveStatus {
        var accepted = 0
        var skipped = 0
        var lastFrameTime: Date?
    }

    struct Issue {
        let title: String
        let message: String
    }

    private enum PreferenceKey {
        static let livePreview = "preview.livePreview"
        static let mirror = "preview.mirror"
        static let rotation = "preview.rotation"
        static let temperatureScale = "preview.temperatureScale"
        static let pointerTemperature = "preview.pointerTemperature"
        static let palette = "preview.palette"
    }

    @Published private(set) var recording: Recording?
    @Published private(set) var frameIndex = 0
    @Published private(set) var frame: RenderedFrame?
    @Published private(set) var frameError: String?
    @Published private(set) var liveStatus: LiveStatus?
    @Published private(set) var wantsLivePreview: Bool {
        didSet { defaults.set(wantsLivePreview, forKey: PreferenceKey.livePreview) }
    }
    @Published private(set) var cameraAvailability = CameraAvailability.disconnected
    @Published private var syphon: SyphonPublisher?
    @Published var choosingRecording = false
    @Published var issue: Issue?
    @Published var isMirrored: Bool {
        didSet {
            defaults.set(isMirrored, forKey: PreferenceKey.mirror)
            refreshSyphon()
        }
    }
    @Published private(set) var rotation: ImageRotation {
        didSet {
            defaults.set(rotation.rawValue, forKey: PreferenceKey.rotation)
            refreshSyphon()
        }
    }
    @Published var showsTemperatureScale: Bool {
        didSet {
            defaults.set(showsTemperatureScale, forKey: PreferenceKey.temperatureScale)
            refreshSyphon()
        }
    }
    @Published var showsPointerTemperature: Bool {
        didSet { defaults.set(showsPointerTemperature, forKey: PreferenceKey.pointerTemperature) }
    }
    @Published var palette: PreviewPalette {
        didSet {
            defaults.set(palette.rawValue, forKey: PreferenceKey.palette)
            renderLiveFrame()
            if !isLivePreviewOn { renderPreview() }
        }
    }

    private let defaults: UserDefaults
    private let cameraDiscovery = NativeCamera.discoverySession()
    private var cameraObservation: NSKeyValueObservation?
    private var camera: LiveCamera?
    private var liveTask: Task<Void, Never>?
    private var latestLiveFrame: Data?
    private var liveFrame: RenderedFrame?
    private var liveFrameError: String?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        wantsLivePreview = defaults.bool(forKey: PreferenceKey.livePreview)
        isMirrored = defaults.bool(forKey: PreferenceKey.mirror)
        rotation = ImageRotation(rawValue: defaults.integer(forKey: PreferenceKey.rotation)) ?? .upright
        showsTemperatureScale = defaults.bool(forKey: PreferenceKey.temperatureScale)
        showsPointerTemperature = defaults.bool(forKey: PreferenceKey.pointerTemperature)
        palette = defaults.string(forKey: PreferenceKey.palette).flatMap(PreviewPalette.init(rawValue:)) ?? .iron
    }

    func activate() {
        guard cameraObservation == nil else { return }
        cameraObservation = cameraDiscovery.observe(\.devices) { [weak self] _, _ in
            Task { @MainActor [weak self] in self?.refreshCameraAvailability() }
        }
        refreshCameraAvailability()
    }

    func open(_ url: URL) throws {
        let next = try Recording(url: url)
        wantsLivePreview = false
        recording = next
        frameIndex = 0
        updateCapture()
        renderPreview()
    }

    func startLivePreview() {
        refreshCameraAvailability()
        guard cameraAvailability == .connected else { return }
        if !wantsLivePreview { wantsLivePreview = true }
        updateCapture()
        renderPreview()
    }

    func stopLivePreview() {
        wantsLivePreview = false
        updateCapture()
        renderPreview()
    }

    var isLivePreviewOn: Bool { wantsLivePreview && liveStatus != nil }
    var isPublishingSyphon: Bool { syphon != nil }

    func rotateImage() {
        rotation = rotation.next
    }

    func toggleSyphon() {
        if syphon != nil {
            syphon = nil
        } else {
            do {
                syphon = try SyphonPublisher()
                refreshSyphon()
            } catch {
                issue = Issue(title: "Couldn’t start Syphon", message: error.localizedDescription)
                return
            }
        }
        updateCapture()
    }

    func shutdown() {
        cameraObservation = nil
        syphon = nil
        captureEnded()
    }

    private func updateCapture() {
        guard cameraObservation != nil, wantsLivePreview || isPublishingSyphon,
              cameraAvailability != .disconnected else {
            endCapture()
            return
        }
        guard camera == nil, cameraAvailability == .connected else { return }
        let camera = LiveCamera()
        self.camera = camera
        liveStatus = LiveStatus()
        if isLivePreviewOn { renderPreview() }
        camera.start()
        liveTask = Task { [weak self] in
            do {
                for try await sample in camera.frames {
                    guard let self, self.camera === camera, !Task.isCancelled else { return }
                    self.update(from: sample)
                }
                guard let self, self.camera === camera else { return }
                self.captureEnded()
            } catch {
                guard let self, self.camera === camera else { return }
                self.refreshCameraAvailability()
                guard self.camera === camera else { return }
                self.captureEnded()
                let cameraError = error as? CameraError
                if cameraError == .disconnected {
                    // Discovery can already see the replacement connection.
                    self.updateCapture()
                    return
                }
                guard self.cameraAvailability != .disconnected,
                      cameraError != .missingCamera else { return }
                self.issue = Issue(title: "Live camera stopped", message: error.localizedDescription)
            }
        }
    }

    func seek(to index: Int) {
        guard let recording, (0..<recording.frameCount).contains(index), index != frameIndex else {
            return
        }
        frameIndex = index
        renderPreview()
    }

    private func refreshCameraAvailability() {
        guard cameraObservation != nil else { return }
        let availability = CameraAvailability(cameraDiscovery)
        if availability == cameraAvailability {
            // A fast reconnect can leave the number of connected cameras unchanged.
            if camera == nil, availability == .connected { updateCapture() }
            return
        }
        cameraAvailability = availability
        if availability == .disconnected {
            captureEnded()
        } else {
            updateCapture()
        }
    }

    private func captureEnded() {
        endCapture()
        renderPreview()
    }

    private func endCapture() {
        guard let camera else { return }
        publishIdleFrame()
        liveTask?.cancel()
        liveTask = nil
        camera.stop()
        self.camera = nil
        latestLiveFrame = nil
        liveFrame = nil
        liveFrameError = nil
        liveStatus = nil
    }

    private func update(from sample: LiveCamera.Sample) {
        let newFrame = sample.accepted != liveStatus?.accepted
        liveStatus = LiveStatus(accepted: sample.accepted, skipped: sample.skipped, lastFrameTime: sample.lastFrameTime)
        if newFrame, let bytes = sample.frame {
            latestLiveFrame = bytes
            renderLiveFrame()
        }
    }

    private func renderLiveFrame() {
        do {
            liveFrame = try latestLiveFrame.map { try RenderedFrame.render($0, palette: palette) }
            liveFrameError = nil
            if let liveFrame { publish(liveFrame) }
        } catch {
            liveFrame = nil
            liveFrameError = error.localizedDescription
            publishIdleFrame()
        }
        if isLivePreviewOn { renderPreview() }
    }

    private func renderPreview() {
        if isLivePreviewOn {
            frame = liveFrame
            frameError = liveFrameError
            return
        }
        do {
            frame = try recording?.render(at: frameIndex, palette: palette)
            frameError = nil
        } catch {
            frame = nil
            frameError = error.localizedDescription
        }
    }

    private func publish(_ frame: RenderedFrame) {
        guard let syphon else { return }
        let scale = showsTemperatureScale ? TemperatureScale(summary: frame.summary, palette: palette) : nil
        syphon.publish(frame.image, rotation: rotation, mirrored: isMirrored,
                       highResolution: showsTemperatureScale, temperatureScale: scale)
    }

    private func refreshSyphon() {
        if let liveFrame {
            publish(liveFrame)
        } else {
            publishIdleFrame()
        }
    }

    private func publishIdleFrame() {
        syphon?.publishIdleFrame(rotation: rotation, highResolution: showsTemperatureScale)
    }
}

private struct PreviewWindow: View {
    @StateObject private var model = PreviewModel()
    @ViewState private var isSavingSnapshot = false
    @ViewState private var snapshotSavedAt: Date?

    private var frameCount: Int { model.recording?.frameCount ?? 0 }
    private var isLive: Bool { model.isLivePreviewOn }
    private var canStartLive: Bool { model.cameraAvailability == .connected }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                canvas
                Divider()
                inspector
            }
            if frameCount > 0, !isLive {
                Divider()
                timeline
            }
        }
        .toolbar {
            Button {
                if model.wantsLivePreview { model.stopLivePreview() } else { model.startLivePreview() }
            } label: {
                Label(model.wantsLivePreview ? "Stop Live Preview" : "Live Preview",
                      systemImage: model.wantsLivePreview ? "stop.circle" : "video")
            }
            .disabled(!model.wantsLivePreview && !canStartLive)
            Button(action: saveSnapshot) {
                Label(isSavingSnapshot ? "Saving Snapshot…" : "Take Snapshot", systemImage: "camera")
            }
            .disabled(model.frame == nil || isSavingSnapshot)
            .help("Save the current thermal image to Photos")
            Button {
                model.choosingRecording = true
            } label: {
                Label("Open Recording…", systemImage: "folder")
            }
            .keyboardShortcut("o")
            Button {
                model.toggleSyphon()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: model.isPublishingSyphon ? "stop.fill" : "dot.radiowaves.left.and.right")
                        .accessibilityHidden(true)
                    Text(model.isPublishingSyphon ? "Stop Syphon" : "Start Syphon")
                }
            }
            .disabled(!SyphonPublisher.isAvailable)
            .help(SyphonPublisher.isAvailable
                  ? (model.isPublishingSyphon ? "Stop sharing with OBS" : "Share the live thermal image with OBS")
                  : "Install OBS Studio and rebuild Heckmeck to enable Syphon")
        }
        .fileImporter(isPresented: $model.choosingRecording, allowedContentTypes: [.data]) { selection in
            do {
                open(try selection.get())
            } catch {
                model.issue = .init(title: "Couldn’t open recording", message: error.localizedDescription)
            }
        }
        .alert(model.issue?.title ?? "Preview error", isPresented: Binding(
            get: { model.issue != nil },
            set: { if !$0 { model.issue = nil } }
        )) {
            Button("OK") { model.issue = nil }
        } message: {
            Text(model.issue?.message ?? "")
        }
        .onAppear {
            if model.recording == nil, CommandLine.arguments.count == 2,
               let path = CommandLine.arguments.last, !path.hasPrefix("-") {
                open(URL(fileURLWithPath: path))
            }
            model.activate()
        }
        .onDisappear { model.shutdown() }
        .task(id: snapshotSavedAt) {
            guard snapshotSavedAt != nil else { return }
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { snapshotSavedAt = nil }
        }
    }

    private var canvas: some View {
        ZStack {
            Color(red: 0.045, green: 0.054, blue: 0.073)
            if let frame = model.frame {
                thermalImage(for: frame, showsPointerTemperature: model.showsPointerTemperature)
                    .padding(22)
            } else if let problem = model.frameError {
                VStack(spacing: 8) {
                    Text(isLive ? "Live frame is unreadable" : "Frame \(model.frameIndex + 1) is unreadable")
                        .font(.headline)
                    Text(problem)
                        .foregroundStyle(.secondary)
                }
                .padding()
            } else if isLive, let live = model.liveStatus {
                VStack(spacing: 12) {
                    ProgressView().controlSize(.small)
                    Text(live.skipped > 0 ? "Waiting for an intact thermal frame…" : "Waiting for thermal frames…")
                        .foregroundStyle(.secondary)
                }
                .padding()
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "waveform.path")
                        .font(.system(size: 30, weight: .light))
                        .accessibilityHidden(true)
                    HStack {
                        if model.wantsLivePreview && model.cameraAvailability == .disconnected {
                            Text("Waiting for the camera to reconnect…")
                                .foregroundStyle(.secondary)
                        } else {
                            Button("Live Preview") { model.startLivePreview() }
                                .buttonStyle(.borderedProminent)
                                .disabled(!canStartLive)
                        }
                        Button("Open Recording…") { model.choosingRecording = true }
                    }
                }
                .padding()
            }
        }
        .overlay(alignment: .bottom) {
            if snapshotSavedAt != nil {
                Label("Saved to Photos", systemImage: "checkmark.circle.fill")
                    .padding(8)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.bottom, 12)
                    .allowsHitTesting(false)
            }
        }
        .environment(\.colorScheme, .dark)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func thermalImage(for frame: RenderedFrame, showsPointerTemperature: Bool = false) -> ThermalImage {
        ThermalImage(frame: frame, isMirrored: model.isMirrored, rotation: model.rotation,
                     temperatureScale: model.showsTemperatureScale
                         ? TemperatureScale(summary: frame.summary, palette: model.palette) : nil,
                     showsPointerTemperature: showsPointerTemperature)
    }

    private func saveSnapshot() {
        guard let frame = model.frame, !isSavingSnapshot else { return }
        let takenAt = Date.now
        let size = model.rotation.size
        let renderer = ImageRenderer(content: thermalImage(for: frame)
            .frame(width: size.width, height: size.height)
            .environment(\.colorScheme, .dark))
        renderer.scale = 4
        guard let image = renderer.cgImage else {
            model.issue = .init(title: "Couldn’t save snapshot", message: Snapshot.SaveError.encoding.localizedDescription)
            return
        }
        snapshotSavedAt = nil
        isSavingSnapshot = true
        Task {
            defer { isSavingSnapshot = false }
            do {
                try await Snapshot.save(image, takenAt: takenAt)
                snapshotSavedAt = .now
            } catch {
                model.issue = .init(title: "Couldn’t save snapshot", message: error.localizedDescription)
            }
        }
    }

    private var inspector: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let live = model.liveStatus {
                    liveIndicator(live)
                } else {
                    cameraIndicator
                }
                Divider()
                if let recording = model.recording, !isLive {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(recording.name)
                            .font(.headline)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(recording.name)
                        Text("\(Int(model.rotation.size.width)) × \(Int(model.rotation.size.height)) thermal preview")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Divider()
                }
                VStack(alignment: .leading, spacing: 8) {
                    Group {
                        Text("Palette").font(.headline)
                        Picker("Palette", selection: $model.palette) {
                            ForEach(PreviewPalette.allCases, id: \.self) { palette in
                                Text(palette.rawValue).tag(palette)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        Toggle("Mirror Image", isOn: $model.isMirrored)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .help("Flip the displayed image left to right")
                        Button {
                            model.rotateImage()
                        } label: {
                            Label("Rotate 90°", systemImage: "rotate.right")
                        }
                        .help("Rotate the thermal image 90° clockwise")
                        Toggle("Temperature Scale", isOn: $model.showsTemperatureScale)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .help("Show an approximate color scale using the camera’s minimum and maximum temperatures")
                    }
                    .disabled(model.recording == nil && !isLive && !model.isPublishingSyphon)
                    Toggle("Temperature at Pointer", isOn: $model.showsPointerTemperature)
                        .toggleStyle(.checkbox)
                        .help("Show the estimated Celsius temperature under the pointer")
                }

                if model.recording != nil || isLive {
                    Divider()
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Temperatures").font(.headline)
                        if let summary = model.frame?.summary {
                            pointRow("Maximum", point: summary.hot, color: .orange)
                            pointRow("Minimum", point: summary.cold, color: .cyan)
                        } else {
                            Text("Summary unavailable")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 232)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(.regularMaterial)
    }

    private var cameraIndicator: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Mini2Plus V2").font(.headline)
            switch model.cameraAvailability {
            case .disconnected:
                Label("Disconnected", systemImage: "video.slash")
                    .foregroundStyle(.secondary)
            case .connected:
                Label("Connected", systemImage: "video")
                    .foregroundStyle(.secondary)
            case .multiple:
                Label("Connect one camera", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func liveIndicator(_ status: PreviewModel.LiveStatus) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Mini2Plus V2").font(.headline)
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let active = status.lastFrameTime.map { context.date.timeIntervalSince($0) < 1 } ?? false
                let status = isLive ? "Live" : "Streaming to Syphon"
                Label(active ? status : "Waiting for intact frames", systemImage: active ? "video.fill" : "video")
                    .foregroundStyle(active ? Color.green : Color.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func pointRow(_ title: String, point: HikmicroPoint, color: Color) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)
            Text(title)
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 2) {
                Text("\(point.celsius, format: .number.precision(.fractionLength(1))) °C")
                    .fontWeight(.semibold)
                Text("(\(point.x), \(point.y))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }

    private var timeline: some View {
        HStack(spacing: 12) {
            Button {
                model.seek(to: model.frameIndex - 1)
            } label: {
                Label("Previous frame", systemImage: "chevron.left").labelStyle(.iconOnly)
            }
            .disabled(model.frameIndex == 0)
            .help("Previous frame")
            Button {
                model.seek(to: model.frameIndex + 1)
            } label: {
                Label("Next frame", systemImage: "chevron.right").labelStyle(.iconOnly)
            }
            .disabled(model.frameIndex >= frameCount - 1)
            .help("Next frame")
            Slider(value: Binding(
                get: { Double(model.frameIndex) },
                set: { model.seek(to: Int($0)) }
            ), in: 0...Double(max(1, frameCount - 1)), step: 1) {
                Text("Frame")
            }
            .labelsHidden()
            .disabled(frameCount < 2)
            Text("\(model.frameIndex + 1) / \(frameCount)")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .accessibilityLabel("Frame \(model.frameIndex + 1) of \(frameCount)")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(.bar)
    }

    private func open(_ url: URL) {
        do {
            try model.open(url)
        } catch {
            model.issue = .init(title: "Couldn’t open recording", message: error.localizedDescription)
        }
    }
}

private struct ThermalImage: View {
    let frame: RenderedFrame
    let isMirrored: Bool
    let rotation: ImageRotation
    let temperatureScale: TemperatureScale?
    let showsPointerTemperature: Bool

    var body: some View {
        GeometryReader { geometry in
            let size = rotation.size
            let scale = min(geometry.size.width / size.width, geometry.size.height / size.height)
            ZStack(alignment: .topLeading) {
                Image(frame.image, scale: 1, label: Text("Thermal preview"))
                    .resizable()
                    .interpolation(.none)
                    .frame(width: ImageRotation.sourceSize.width * scale,
                           height: ImageRotation.sourceSize.height * scale)
                    .rotationEffect(.degrees(Double(rotation.rawValue) * 90))
                    .scaleEffect(x: isMirrored ? -1 : 1, y: 1)
                    .position(x: size.width * scale / 2, y: size.height * scale / 2)
                if let summary = frame.summary {
                    marker(summary.hot, color: .orange, scale: scale)
                    marker(summary.cold, color: .cyan, scale: scale)
                }
                if let temperatureScale {
                    Canvas { context, _ in
                        context.withCGContext { graphics in
                            graphics.scaleBy(x: scale, y: scale)
                            temperatureScale.draw(in: graphics, size: size)
                        }
                    }
                    .accessibilityLabel(temperatureScale.accessibilityLabel)
                }
            }
            .frame(width: size.width * scale, height: size.height * scale)
            .clipped()
            .overlay { Rectangle().strokeBorder(.white.opacity(0.15)) }
            .overlay {
                if showsPointerTemperature {
                    TemperatureHover(frame: frame, rotation: rotation, isMirrored: isMirrored, scale: scale)
                }
            }
            .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
        }
    }

    private func marker(_ point: HikmicroPoint, color: Color, scale: CGFloat) -> some View {
        let center = CGPoint(x: CGFloat(point.x) + 0.5, y: CGFloat(point.y) + 0.5)
            .applying(rotation.transform(mirrored: isMirrored))
        return Circle()
            .strokeBorder(.black.opacity(0.75), lineWidth: 4)
            .overlay { Circle().strokeBorder(color, lineWidth: 2) }
            .frame(width: 13, height: 13)
            .position(x: center.x * scale, y: center.y * scale)
            .accessibilityHidden(true)
    }
}

private struct TemperatureHover: View {
    let frame: RenderedFrame
    let rotation: ImageRotation
    let isMirrored: Bool
    let scale: CGFloat
    @ViewState private var pointer: CGPoint?

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let location): pointer = location
                case .ended: pointer = nil
                }
            }
            .overlay(alignment: .topLeading) {
                if let pointer, scale > 0,
                   let pixel = rotation.sourcePixel(
                       at: CGPoint(x: pointer.x / scale, y: pointer.y / scale), mirrored: isMirrored
                   ),
                   let celsius = frame.estimatedCelsius(x: pixel.x, y: pixel.y) {
                    Text("≈ \(celsius, format: .number.precision(.fractionLength(1))) °C")
                        .font(.caption.monospacedDigit())
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 5))
                        .fixedSize()
                        .alignmentGuide(.leading) { label in
                            let right = pointer.x + 12
                            return right + label.width <= rotation.size.width * scale
                                ? -right : label.width + 12 - pointer.x
                        }
                        .alignmentGuide(.top) { label in
                            let below = pointer.y + 12
                            return below + label.height <= rotation.size.height * scale
                                ? -below : label.height + 12 - pointer.y
                        }
                        .allowsHitTesting(false)
                }
            }
    }
}
