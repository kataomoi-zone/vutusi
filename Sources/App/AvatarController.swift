import AVFoundation
import AppKit
import UniformTypeIdentifiers
import os
import simd

private let logger = Logger(subsystem: logSubsystem, category: "AvatarController")

/// Owns the renderer, the tracker that drives it, the model library and the settings,
/// which are kept in UserDefaults.
@MainActor
@Observable
final class AvatarController {
    private(set) var status = "none"
    @ObservationIgnored let renderer: AvatarRenderer?
    @ObservationIgnored let preview = Preview()
    @ObservationIgnored private(set) var tracker: WebTracker?
    @ObservationIgnored private let library = ModelLibrary()

    /// Camera permission. Tracking reads the camera through a web view, which fails without
    /// telling why when access is off, so the app asks the system directly.
    private(set) var cameraAccess = AVCaptureDevice.authorizationStatus(for: .video)
    var cameraAccessDenied: Bool { cameraAccess == .denied || cameraAccess == .restricted }

    private var pageError: String?
    private(set) var capabilitySummary: String?
    private var engineError: String?
    var trackingError: String? { engineError ?? pageError }

    /// The camera view, to see what tracking detects; not kept across launches.
    var showsCameraView = false {
        didSet { tracker?.setVisible(showsCameraView) }
    }

    /// The models in the library.
    private(set) var models: [String] = []

    /// The model shown, by its name in the library; empty for none.
    var modelName = UserDefaults.standard.string(forKey: "modelName") ?? "" {
        didSet {
            guard modelName != oldValue else { return }
            UserDefaults.standard.set(modelName, forKey: "modelName")
            loadModel()
        }
    }

    /// The camera to track by name; empty picks one automatically.
    var cameraName = UserDefaults.standard.string(forKey: "cameraName") ?? "" {
        didSet {
            // Setting the tracker's camera reopens it, so an unchanged name is left alone.
            guard cameraName != oldValue else { return }
            UserDefaults.standard.set(cameraName, forKey: "cameraName")
            tracker?.cameraName = cameraName
        }
    }

    var smoothing = UserDefaults.standard.object(forKey: "smoothing") as? Float ?? TrackingSettings.defaultSmoothing {
        didSet {
            UserDefaults.standard.set(smoothing, forKey: "smoothing")
            renderer?.settings.smoothing = smoothing
        }
    }

    var trackedParts = Set(
        (UserDefaults.standard.stringArray(forKey: "trackedParts") ?? TrackingPart.allCases.map(\.rawValue))
            .compactMap(TrackingPart.init(rawValue:))
    ) {
        didSet {
            UserDefaults.standard.set(trackedParts.map(\.rawValue), forKey: "trackedParts")
            renderer?.settings.trackedParts = trackedParts
        }
    }

    var headFront = loadHeadFront(.standard) {
        didSet {
            UserDefaults.standard.set(headFront.components, forKey: "headFront")
            renderer?.settings.headFront = headFront
        }
    }

    /// Takes the head turn the camera reads now as facing front. Nothing changes without
    /// a face in view.
    func setCurrentHeadAsFront() {
        if let head = renderer?.detectedHead { headFront = head }
    }

    var light: Light = {
        let defaults = UserDefaults.standard
        var light = Light()
        if let v = defaults.object(forKey: "lightAzimuth") as? Float { light.azimuth = v }
        if let v = defaults.object(forKey: "lightElevation") as? Float { light.elevation = v }
        if let v = defaults.array(forKey: "lightColor") as? [Float], v.count == 3 { light.color = v }
        if let v = defaults.object(forKey: "lightIntensity") as? Float { light.intensity = v }
        return light
    }() {
        didSet {
            let defaults = UserDefaults.standard
            defaults.set(light.azimuth, forKey: "lightAzimuth")
            defaults.set(light.elevation, forKey: "lightElevation")
            defaults.set(light.color, forKey: "lightColor")
            defaults.set(light.intensity, forKey: "lightIntensity")
            renderer?.light = light
        }
    }

    var follow = CameraFollowSettings.load(.standard) {
        didSet {
            follow.save(.standard)
            renderer?.settings.follow = follow
        }
    }

    var framing = CameraFraming.load(.standard) {
        didSet {
            framing.save(.standard)
            renderer?.settings.framing = framing
        }
    }

    /// sRGB components of the solid background.
    var backgroundColor: [Float] = {
        if let v = UserDefaults.standard.array(forKey: "backgroundColor") as? [Float], v.count == 3 { return v }
        return AvatarController.defaultBackgroundColor
    }() {
        didSet {
            UserDefaults.standard.set(backgroundColor, forKey: "backgroundColor")
            applyBackground()
        }
    }

    /// Shown instead of the color when set; the app's own copy (see setBackgroundImage).
    var backgroundImagePath = UserDefaults.standard.string(forKey: "backgroundImagePath") ?? "" {
        didSet {
            UserDefaults.standard.set(backgroundImagePath, forKey: "backgroundImagePath")
            applyBackground()
        }
    }

    static let defaultBackgroundColor: [Float] = [0.2, 0.6, 0.4]

    func resetSettings() {
        cameraName = ""
        smoothing = TrackingSettings.defaultSmoothing
        trackedParts = Set(TrackingPart.allCases)
        headFront = simd_quatf.identity
        framing = CameraFraming()
        follow = CameraFollowSettings()
        light = Light()
        removeBackgroundImage()
        backgroundColor = Self.defaultBackgroundColor
    }

    func chooseBackgroundImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try setBackgroundImage(copying: url)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    func removeBackgroundImage() {
        try? setBackgroundImage(copying: nil)
    }

    /// Keeps one copy, Application Support/vutusi/background-<uuid>.<ext>. The new copy is
    /// made before the old ones go, so a failed copy keeps the current background, and
    /// choosing the current copy itself still works.
    private func setBackgroundImage(copying source: URL?) throws {
        let fileManager = FileManager.default
        var copy: URL?
        if let source {
            try fileManager.createDirectory(at: AppFiles.directory, withIntermediateDirectories: true)
            let destination = AppFiles.directory.appending(path: "background-\(UUID().uuidString).\(source.pathExtension)")
            try fileManager.copyItem(at: source, to: destination)
            copy = destination
        }
        let files = (try? fileManager.contentsOfDirectory(at: AppFiles.directory, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.lastPathComponent.hasPrefix("background") && file != copy {
            try? fileManager.removeItem(at: file)
        }
        backgroundImagePath = copy?.path ?? ""
    }

    private func applyBackground() {
        guard let renderer else { return }
        if !backgroundImagePath.isEmpty {
            do {
                try renderer.setBackgroundImage(URL(fileURLWithPath: backgroundImagePath))
                return
            } catch {
                // Falls back to the color below, and forgets the image so that Settings does
                // not show one that is not there. Logged rather than put in `status`, which
                // is the model's line in the menu.
                logger.error("background image failed: \(error.localizedDescription, privacy: .public)")
                backgroundImagePath = ""
            }
        }
        let c = backgroundColor
        renderer.setBackground(red: c[0], green: c[1], blue: c[2])
    }

    init(bridge: VirtualCameraBridge) {
        do {
            renderer = try AvatarRenderer { [preview] frame in
                bridge.send(frame)
                preview.show(frame)
            }
        } catch {
            renderer = nil
            status = "renderer failed: \(error.localizedDescription)"
            return
        }
        renderer?.onEngineState = { [weak self] error, summary in
            self?.engineError = error
            self?.capabilitySummary = summary
        }
        tracker = WebTracker { [renderer, weak self] envelope, received in
            renderer?.observe(envelope, received: received)
            // Checked first: assigning on every result would redraw the menu 25 times a second.
            if self?.pageError != nil { self?.pageError = nil }
        }
        renderer?.onTrackingDraw = { [weak tracker] engine, now in tracker?.updateHUD(engine, at: now) }
        tracker?.cameraName = cameraName
        tracker?.onDelegate = { [renderer] in renderer?.trackingDelegate = $0 }
        tracker?.onHide = { [weak self] in self?.showsCameraView = false }
        tracker?.onError = { [weak self] message in
            self?.pageError = message.split(separator: "\n").first.map(String.init) ?? message
            self?.refreshCameraAccess()
        }
        refreshCameraAccess()
        renderer?.settings.smoothing = smoothing
        renderer?.settings.trackedParts = trackedParts
        renderer?.settings.headFront = headFront
        renderer?.settings.framing = framing
        renderer?.settings.follow = follow
        renderer?.onCameraMetrics = { [weak self] space in
            if let migrated = CameraFraming.migrate(.standard, convert: space.legacyFraming) { self?.framing = migrated }
        }
        renderer?.light = light
        applyBackground()
        models = library.names()
        // Selecting another model loads it, so only a model that is there is loaded here.
        if models.contains(modelName) { loadModel() } else { selectFirstModelIfMissing() }
    }

    /// The selected model can be gone: removed here, or its file deleted from the library
    /// folder since the name was saved. Neither picker has a row for a missing name.
    private func selectFirstModelIfMissing() {
        if !models.contains(modelName) { modelName = models.first ?? "" }
    }

    /// Granting access needs a relaunch (macOS offers one), so the status is read only at
    /// launch and when the camera fails to open.
    func refreshCameraAccess() {
        cameraAccess = AVCaptureDevice.authorizationStatus(for: .video)
    }

    func openCameraPrivacySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera")!)
    }

    /// Copies a VRM into the library and shows it.
    func addModel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "vrm") ?? .data]
        panel.allowsMultipleSelection = true
        NSApp.activate()
        guard panel.runModal() == .OK else { return }
        var added: String?
        var failure: (any Error)?
        for url in panel.urls {
            do {
                added = try library.add(url)
            } catch {
                failure = error
            }
        }
        // One alert for the selection, not one for each file that failed.
        if let failure { NSAlert(error: failure).runModal() }
        models = library.names()
        if let added {
            if added == modelName { loadModel() } else { modelName = added }
        }
    }

    /// Deletes the library's copy; the original file stays where it was.
    func removeModel(_ name: String) {
        do {
            try library.remove(name)
        } catch {
            NSAlert(error: error).runModal()
        }
        models = library.names()
        selectFirstModelIfMissing()
    }

    private func loadModel() {
        guard let renderer else { return }
        guard !modelName.isEmpty else {
            renderer.unload()
            status = "none"
            return
        }
        let name = modelName
        status = "loading \(name)"
        Task {
            do {
                try await renderer.load(library.url(for: name))
                if name == modelName { status = name }
            } catch {
                logger.error("loading \(name, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
                if name == modelName { status = "\(name) failed: \(error.localizedDescription)" }
            }
        }
    }
}

/// The rendered frames as a layer for the settings window.
@MainActor
final class Preview: Sendable {
    let layer: CALayer = {
        let layer = CALayer()
        layer.contentsGravity = .resizeAspect
        layer.backgroundColor = .black
        return layer
    }()

    nonisolated func show(_ frame: CVPixelBuffer) {
        // The frame's IOSurface is shown as is, with no copy; it is read on the main
        // thread only and not written to until the pool hands it out again.
        nonisolated(unsafe) let surface = CVPixelBufferGetIOSurface(frame)?.takeUnretainedValue()
        Task { @MainActor in layer.contents = surface }
    }
}
