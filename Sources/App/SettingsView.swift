import AVFoundation
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @Bindable var avatar: AvatarController
    let runtime: RuntimeState
    let installer: ExtensionInstaller
    @Bindable var updater: Updater
    @State private var cameras: [String] = []
    /// Mirrors only the preview, like a video app's self view; video apps get the frame as is.
    @AppStorage("mirrorPreview") private var mirrorPreview = false

    var body: some View {
        // The preview sits beside the form, large and never scrolled away, so the framing
        // and background can be adjusted while watching it.
        HStack(spacing: 0) {
            PreviewLayerView(layer: avatar.preview.layer)
                .scaleEffect(x: mirrorPreview ? -1 : 1, y: 1)
                .frame(width: 640, height: 360)
                .overlay {
                    if avatar.capabilitySummary != nil { OrbitInput(framing: $avatar.framing, mirrored: mirrorPreview) }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(alignment: .bottomTrailing) {
                    HStack {
                        Toggle(isOn: $avatar.showsCameraView) {
                            Image(systemName: "camera.viewfinder")
                        }
                        .help("Show the camera with what tracking detects")
                        // No tracker when the renderer failed to start.
                        .disabled(avatar.tracker == nil)
                        Toggle(isOn: $mirrorPreview) {
                            Image(systemName: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                        }
                        .help("Mirror the preview (video apps are not affected)")
                    }
                    .toggleStyle(.button)
                    .padding(8)
                }
                .padding(20)
            form
                .frame(width: 400)
        }
        .frame(height: 400)
        .onAppear {
            cameras = Self.physicalCameras()
            opensAtLogin = SMAppService.mainApp.status == .enabled
            // Tracking and rendering run while the preview shows, and stop when it closes.
            runtime.isPreviewOpen = true
        }
        .onDisappear {
            runtime.isPreviewOpen = false
            // Without the preview the camera may stop, which would leave the view black.
            avatar.showsCameraView = false
        }
    }

    private var form: some View {
        Form {
            if avatar.cameraAccessDenied {
                Section {
                    Label("Vutusi cannot use the camera, so the avatar does not move. "
                        + "Turn Vutusi on in Privacy & Security > Camera, then let macOS reopen it.",
                        systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Button("Open Privacy Settings…") { avatar.openCameraPrivacySettings() }
                }
            } else if let error = avatar.trackingError {
                Section {
                    Label("Tracking is not working, so the avatar does not move: \(error)",
                        systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
            }
            Section("Model") {
                Picker("Model", selection: $avatar.modelName) {
                    if avatar.models.isEmpty { Text("None").tag("") }
                    ForEach(avatar.models, id: \.self) { Text($0).tag($0) }
                }
                if avatar.status == avatar.modelName, let summary = avatar.capabilitySummary {
                    Text(summary).font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Spacer()
                    Button("Remove") { avatar.removeModel(avatar.modelName) }
                        .disabled(avatar.modelName.isEmpty)
                    Button("Add…") { avatar.addModel() }
                }
            }
            Section("Tracking") {
                Picker("Camera", selection: $avatar.cameraName) {
                    Text("Automatic").tag("")
                    ForEach(cameras, id: \.self) { Text($0).tag($0) }
                    // Keep a chosen camera that is unplugged right now selectable.
                    if !avatar.cameraName.isEmpty, !cameras.contains(avatar.cameraName) {
                        Text("\(avatar.cameraName) (not connected)").tag(avatar.cameraName)
                    }
                }
                VStack(alignment: .leading) {
                    Toggle("iPhone (iFacialMocap)", isOn: $avatar.phone.enabled)
                    TextField("Phone IP address", text: $avatar.phone.address, prompt: Text("192.168.1.10"))
                    Text(avatar.renderer?.phone.status ?? "Unavailable")
                        .font(.caption).foregroundStyle(.secondary)
                }
                LabeledContent("Smoothing") {
                    HStack {
                        Slider(value: $avatar.smoothing, in: 0...1)
                        Text(avatar.smoothing, format: .number.precision(.fractionLength(2)))
                            .monospacedDigit()
                            .frame(width: 36, alignment: .trailing)
                        ResetButton(value: $avatar.smoothing, initial: TrackingSettings.defaultSmoothing)
                    }
                }
                Text("Higher is steadier but lags more.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                LabeledContent("Follow") {
                    HStack {
                        Toggle("Face", isOn: tracks(.face))
                        Toggle("Torso", isOn: tracks(.body))
                        Toggle("Arms & Hands", isOn: tracks(.hands))
                    }
                }
                LabeledContent("Front") {
                    HStack {
                        Text(avatar.headFront.frontDescription)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        ResetButton(value: $avatar.headFront, initial: .identity)
                    }
                }
                HStack {
                    Spacer()
                    Button("Set Current Head") { avatar.setCurrentHeadAsFront() }
                        .disabled(!avatar.trackedParts.contains(.face))
                }
                Text("Face the screen and press, when the camera sits above, below or beside it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Framing") {
                slider("Height", $avatar.framing.offset.y, in: -1.5...0.5, initial: CameraFraming().offset.y)
                slider("Distance", $avatar.framing.distance, in: CameraFraming.distances.lowerBound...6,
                    initial: CameraFraming().distance)
                Button("Reset view") { avatar.framing = CameraFraming() }
                Picker("Camera follow", selection: $avatar.follow.cameraFollow) {
                    ForEach(CameraFollowMode.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                smoothingSlider("Position smoothing", value: $avatar.follow.positionSmoothing, control: CameraFollowSettings.position)
                    .disabled(avatar.follow.cameraFollow == .off)
                smoothingSlider("Angle smoothing", value: $avatar.follow.angleSmoothing, control: CameraFollowSettings.angle)
                    .disabled(avatar.follow.cameraFollow != .moving)
                RecenterButton(avatar: avatar)
            }
            .disabled(avatar.capabilitySummary == nil)
            Section("Light") {
                let initial = Light()
                slider("Sun yaw", $avatar.light.azimuth, in: Light.yawRange, initial: initial.azimuth)
                slider("Sun pitch", $avatar.light.elevation, in: Light.pitchRange, initial: initial.elevation)
                slider("Light", $avatar.light.intensity, in: Light.intensityRange, initial: initial.intensity)
                slider("Ambient", $avatar.light.ambient, in: Light.ambientRange, initial: initial.ambient)
                slider("Shadows", $avatar.light.shadows, in: Light.shadowRange, initial: initial.shadows)
                slider("Ambient occlusion", $avatar.light.occlusion, in: Light.occlusionRange, initial: initial.occlusion)
                colorPicker("Color", $avatar.light.color, initial: initial.color)
                Text("Models made with unlit materials ignore the light.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("sRGB colors", isOn: $avatar.light.srgbOutput)
                Text("Off makes the avatar darker, with more contrast.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Background") {
                colorPicker("Color", $avatar.backgroundColor, initial: AvatarController.defaultBackgroundColor)
                    .disabled(!avatar.backgroundImagePath.isEmpty)
                LabeledContent("Image") {
                    HStack {
                        Text(avatar.backgroundImagePath.isEmpty
                            ? "None" : URL(fileURLWithPath: avatar.backgroundImagePath).lastPathComponent)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(.secondary)
                        Button("Choose…") { avatar.chooseBackgroundImage() }
                        if !avatar.backgroundImagePath.isEmpty {
                            Button("Remove") { avatar.removeBackgroundImage() }
                        }
                    }
                }
            }
            Section("Camera Extension") {
                LabeledContent("Status") {
                    HStack {
                        Text(installer.state.label)
                            .foregroundStyle(.secondary)
                        if installer.state == .installed {
                            Button("Uninstall") { installer.deactivate() }
                        } else {
                            Button("Install") { installer.activate() }
                                .disabled(!installer.needsAttention)
                        }
                    }
                }
            }
            Section {
                Toggle("Open at Login", isOn: openAtLogin)
            }
            Section("Updates") {
                LabeledContent("Vutusi \(appVersion)") {
                    Button("Check Now") { updater.checkForUpdates() }
                }
                Toggle("Check for updates automatically", isOn: $updater.checksAutomatically)
            }
            .disabled(!updater.isEnabled)
            HStack {
                Button("Save Logs…") { saveLogs() }
                Spacer()
                Button("Reset to Defaults") {
                    avatar.resetSettings()
                    mirrorPreview = false
                }
            }
        }
        .formStyle(.grouped)
    }

    private func smoothingSlider(_ label: String, value: Binding<Double>, control: CameraFollowSettings.Control) -> some View {
        LabeledContent {
            HStack {
                Slider(value: value, in: control.range) { Text(label) }.labelsHidden()
                Text("\(value.wrappedValue, format: .number.precision(.fractionLength(2))) s").monospacedDigit()
                ResetButton(value: value, initial: control.initial)
            }
        } label: { Text(label) }
    }

    private func slider<Value: BinaryFloatingPoint>(
        _ label: String, _ value: Binding<Value>, in range: ClosedRange<Value>, initial: Value
    ) -> some View where Value.Stride: BinaryFloatingPoint {
        LabeledContent(label) {
            HStack {
                Slider(value: value, in: range)
                ResetButton(value: value, initial: initial)
            }
        }
    }

    private func colorPicker(_ label: String, _ components: Binding<[Float]>, initial: [Float]) -> some View {
        LabeledContent(label) {
            HStack {
                ColorPicker(label, selection: color(components), supportsOpacity: false).labelsHidden()
                ResetButton(value: components, initial: initial)
            }
        }
    }

    /// Mirrors the system's login item rather than a setting of its own, read again each
    /// time the window opens, so turning Vutusi off in System Settings > General > Login
    /// Items shows here too.
    @State private var opensAtLogin = SMAppService.mainApp.status == .enabled

    private var openAtLogin: Binding<Bool> {
        Binding {
            opensAtLogin
        } set: { enabled in
            try? enabled ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
            opensAtLogin = SMAppService.mainApp.status == .enabled
        }
    }

    private func tracks(_ part: TrackingPart) -> Binding<Bool> {
        Binding {
            avatar.trackedParts.contains(part)
        } set: { on in
            if on { avatar.trackedParts.insert(part) } else { avatar.trackedParts.remove(part) }
        }
    }

    /// The head offset in whole degrees.
    /// A color picker's binding onto sRGB components.
    private func color(_ components: Binding<[Float]>) -> Binding<Color> {
        Binding {
            let c = components.wrappedValue
            return Color(.sRGB, red: Double(c[0]), green: Double(c[1]), blue: Double(c[2]))
        } set: { color in
            guard let srgb = NSColor(color).usingColorSpace(.sRGB) else { return }
            components.wrappedValue = [Float(srgb.redComponent), Float(srgb.greenComponent), Float(srgb.blueComponent)]
        }
    }

    /// Cameras that can be tracked, leaving out Vutusi Camera itself.
    private static func physicalCameras() -> [String] {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
            mediaType: .video, position: .unspecified
        ).devices.map(\.localizedName).filter { !$0.hasPrefix(CameraIdentifiers.deviceName) }
    }
}

/// Hosts a layer that is updated outside SwiftUI, so frames do not re-render the form.
private struct PreviewLayerView: NSViewRepresentable {
    let layer: CALayer

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.layer = layer
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}

private struct OrbitInput: NSViewRepresentable {
    @Binding var framing: CameraFraming
    let mirrored: Bool

    final class Surface: NSView {
        var orbit: ((Double, Double, Double) -> Void)?
        var dolly: ((Double) -> Void)?
        private var last: CGPoint = .zero
        override var isFlipped: Bool { true }

        override func mouseDown(with event: NSEvent) { last = convert(event.locationInWindow, from: nil) }
        override func mouseDragged(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            if bounds.height > 0 { orbit?(point.x - last.x, point.y - last.y, bounds.height) }
            last = point
        }
        override func scrollWheel(with event: NSEvent) {
            dolly?(exp(-event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.01 : 0.1)))
        }
    }

    func makeNSView(context: Context) -> Surface { Surface() }
    func updateNSView(_ view: Surface, context: Context) {
        view.orbit = { framing.orbit(dx: $0, dy: $1, height: $2, mirrored: mirrored) }
        view.dolly = { framing.dolly(by: $0) }
    }
}

/// Puts one setting back to its default; disabled while it already is.
private struct ResetButton<Value: Equatable>: View {
    @Binding var value: Value
    let initial: Value

    var body: some View {
        Button { value = initial } label: { Image(systemName: "arrow.counterclockwise") }
            .buttonStyle(.borderless)
            .help("Reset to default")
            .disabled(value == initial)
    }
}

struct RecenterButton: View {
    let avatar: AvatarController

    var body: some View {
        Button("Recenter") { avatar.renderer?.recenter() }
            .disabled(avatar.capabilitySummary == nil)
    }
}
