import SwiftUI
import AVFoundation
import AudioToolbox

final class PreviewUIView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    private var observation: NSKeyValueObservation?

    func attach(_ camera: CameraController) {
        guard let device = camera.device else { return }
        let rc = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: previewLayer)
        camera.rotationCoordinator = rc
        previewLayer.connection?.videoRotationAngle = rc.videoRotationAngleForHorizonLevelPreview
        observation = rc.observe(\.videoRotationAngleForHorizonLevelPreview, options: [.new]) { [weak self] rc, _ in
            DispatchQueue.main.async { self?.previewLayer.connection?.videoRotationAngle = rc.videoRotationAngleForHorizonLevelPreview }
        }
    }
}

struct CameraPreview: UIViewRepresentable {
    let camera: CameraController
    /// pinch to zoom (off during a run and once the project has photos, so all photos match)
    var zoomEnabled = true

    final class Coordinator: NSObject {
        var version = -1
        var camera: CameraController?
        var zoomEnabled = true
        private var startZoom: CGFloat = 1
        weak var view: PreviewUIView?
        @objc func tap(_ g: UITapGestureRecognizer) {
            guard let view, let camera, !camera.isLocked else { return }
            let p = g.location(in: view)
            camera.focus(at: view.previewLayer.captureDevicePointConverted(fromLayerPoint: p))
            // show where it focuses
            let box = UIView(frame: CGRect(x: p.x - 36, y: p.y - 36, width: 72, height: 72))
            box.layer.borderColor = UIColor.white.cgColor
            box.layer.borderWidth = 1.5
            box.isUserInteractionEnabled = false
            box.transform = CGAffineTransform(scaleX: 1.4, y: 1.4)
            view.addSubview(box)
            UIView.animate(withDuration: 0.2) { box.transform = .identity }
            UIView.animate(withDuration: 0.4, delay: 1.0, options: []) { box.alpha = 0 } completion: { _ in box.removeFromSuperview() }
        }
        @objc func pinch(_ g: UIPinchGestureRecognizer) {
            guard zoomEnabled, let camera else { return }
            switch g.state {
            case .began: startZoom = camera.zoom
            case .changed: camera.setZoom(startZoom * g.scale)
            default: break
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> PreviewUIView {
        let v = PreviewUIView()
        v.previewLayer.session = camera.session
        v.previewLayer.videoGravity = .resizeAspect
        v.backgroundColor = .black
        context.coordinator.view = v
        context.coordinator.camera = camera
        v.addGestureRecognizer(UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tap(_:))))
        v.addGestureRecognizer(UIPinchGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.pinch(_:))))
        return v
    }

    func updateUIView(_ v: PreviewUIView, context: Context) {
        context.coordinator.zoomEnabled = zoomEnabled
        if context.coordinator.version != camera.deviceVersion {
            context.coordinator.version = camera.deviceVersion
            v.attach(camera)
        }
    }
}

struct CaptureView: View {
    let project: Project
    var onFinish: () -> Void = {}

    @Environment(\.dismiss) private var dismiss
    @State private var camera = CameraController()
    @AppStorage(CaptureSettings.intervalKey) private var interval = CaptureSettings.defaultInterval
    @AppStorage(CaptureSettings.startDelayKey) private var startDelay = CaptureSettings.defaultStartDelay
    @State private var running = false
    @State private var countdown = 0
    @State private var timer: Timer?
    @State private var hudTimer: Timer?
    @State private var flash = false
    @State private var dome = DomeMIDI.shared
    @AppStorage(CaptureSettings.domeModeKey) private var domeMode = CaptureSettings.defaultDomeMode
    @State private var domeTask: Task<Void, Never>?
    @State private var domeLED: Int?
    @State private var domeMessage: String?
    @State private var showSettings = false
    @State private var onScreen = false
    /// the slider sets brightness or focus
    @State private var focusSlider = false

    /// next piece of a larger cloth: a photo of the piece before, shown faintly where the cloth should go
    @State private var ghost: UIImage?
    @State private var ghostName = ""
    @State private var ghostOn = true

    /// a run is going, or its start timer
    private var busy: Bool { running || countdown > 0 }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            switch camera.status {
            case .running, .idle:
                CameraPreview(camera: camera, zoomEnabled: !busy && project.meta.frames.isEmpty && project.meta.like?.zoom == nil).ignoresSafeArea()
                if let ghost, ghostOn, !running, project.meta.frames.isEmpty { faint(ghost) }
            case .denied:
                message("Camera access is off", "Allow camera access for relightCam in Settings → Privacy & Security → Camera.")
            case .failed(let s):
                message("Camera unavailable", s + "\nYou can still import photos or generate a demo capture from the main screen.")
            }
            if flash { Color.white.opacity(0.35).ignoresSafeArea().allowsHitTesting(false) }
            if countdown > 0 {
                VStack(spacing: 4) {
                    Text("\(countdown)").font(.inter(size: 150, .thin)).monospacedDigit()
                        .contentTransition(.numericText(countsDown: true))
                    Text("Press the red button to cancel").font(.inter(.subheadline, .medium))
                        .padding(.horizontal, 14).padding(.vertical, 8).background(Self.glass, in: RoundedRectangle(cornerRadius: 8))
                }
                .foregroundStyle(.white).shadow(radius: 8)
                .animation(.default, value: countdown)
                .accessibilityElement(children: .combine)
            }
            VStack(spacing: 0) {
                topBar
                Spacer()
                if let n = domeLED {
                    Text("LED \(n + 1) of \(dome.ledCount)")
                        .font(.inter(.headline, .semibold)).monospacedDigit().foregroundStyle(.white)
                        .padding(.horizontal, 14).padding(.vertical, 8).background(Self.glass, in: RoundedRectangle(cornerRadius: 8))
                        .padding(.bottom, 8)
                } else if let m = domeMessage, !busy {
                    note(m)
                } else if project.meta.frames.isEmpty && !busy && project.meta.follows != nil {
                    pieceBar
                } else if project.meta.frames.isEmpty && !busy && project.isWhiteSheet {
                    note(whiteHint)
                } else if project.meta.frames.isEmpty && !busy {
                    domeMode ? note(domeHint) : note(hintText)
                }
                controls
            }
        }
        .statusBarHidden()
        .preferredColorScheme(.dark)
        .environment(\.colorScheme, .dark)
        .sheet(isPresented: $showSettings) { CaptureSettingsView(dome: dome) }
        .onChange(of: domeMode) { _, on in
            domeMessage = nil
            if on { dome.refresh(); dome.showPreview() } else { dome.allOff() }
            camera.fixedWhiteBalance = whiteBalance(on)
        }
        .onChange(of: camera.status) { _, s in
            // all pieces of a cloth, and the white sheet, need the same zoom
            if s == .running, let z = project.meta.like?.zoom, abs(Double(camera.zoom) - z) > 0.005 { camera.setZoom(CGFloat(z)) }
        }
        .task { await loadGhost() }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            camera.framesDir = project.framesDir
            camera.nextIndex = project.nextFrameIndex()
            camera.onSaved = { name, w, h in
                project.appendFrame(name, width: w, height: h)
                if project.meta.setup == nil { project.meta.setup = camera.setup(width: w, height: h); project.save() }
                // light dome: the photo gets its LED's direction from the dome's light file
                if project.meta.leds?[name] != nil, let l = dome.lights, dome.useLights {
                    project.applyDomeLights(source: l.name) { dome.direction(forLED: $0) }
                }
            }
            camera.fixedWhiteBalance = whiteBalance(domeMode)
            camera.start()
            hudTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in camera.refreshExposureText() }
            onScreen = true
            if domeMode { dome.refresh(); dome.showPreview() }
            #if DEBUG
            // test hook -zoom a,b,c: set these zooms one after another, 2 s apart
            let args = ProcessInfo.processInfo.arguments
            // (a trailing "s" = lens preset, e.g. 1s), and -focus p: set the lens position after that
            if let i = args.firstIndex(of: "-zoom"), i + 1 < args.count {
                for (k, item) in args[i + 1].split(separator: ",").enumerated() {
                    let snap = item.hasSuffix("s")
                    guard let z = Double(snap ? item.dropLast() : item) else { continue }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2 + 2 * Double(k)) { camera.setZoom(z, snap: snap) }
                }
            }
            if let i = args.firstIndex(of: "-focus"), i + 1 < args.count, let f = Float(args[i + 1]) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 12) {
                    camera.setFocus(f)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                        let d = camera.device
                        print("[focus] set \(f): lens position \(d?.lensPosition ?? -1), mode \(d?.focusMode.rawValue ?? -1), zoom \(camera.zoom)")
                    }
                }
            }
            // test hooks -open-settings, -manual (hand-held light) and -show-countdown (how the start timer looks)
            if args.contains("-manual") { domeMode = false } else if args.contains("-open-settings") { domeMode = true }
            if args.contains("-open-settings") { showSettings = true }
            if args.contains("-show-countdown") { countdown = 5 }
            // test hook -dome-autostart: start a dome run after the camera has settled
            if args.contains("-dome-autostart") {
                domeMode = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) { if !running { startDome() } }
            }
            #endif
        }
        .onDisappear {
            onScreen = false
            stopInterval()
            if domeMode { dome.allOff() }
            hudTimer?.invalidate()
            camera.stop()
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    private var topBar: some View {
        HStack {
            Button {
                stopInterval()
                onFinish()
                dismiss()
            } label: {
                Text("Done").font(.inter(.subheadline, .medium)).padding(.horizontal, 14).frame(minHeight: 40).background(Look.blue, in: RoundedRectangle(cornerRadius: 8))
            }
            Spacer()
            VStack(spacing: 2) {
                Text("\(project.meta.frames.count) photos").font(.inter(.body, .semibold)).monospacedDigit()
                Text([camera.resolutionText, camera.exposureText].filter { !$0.isEmpty }.joined(separator: ", "))
                    .font(.inter(.caption2)).monospacedDigit().foregroundStyle(Look.dim)
            }
            .padding(.horizontal, 12).padding(.vertical, 6).background(Self.glass, in: RoundedRectangle(cornerRadius: 8))
            Spacer()
            if !camera.availableLenses.isEmpty {
                Menu {
                    ForEach(camera.availableLenses.sorted { camera.base($0) < camera.base($1) }) { l in
                        Button(CameraController.zoomLabel(camera.base(l))) { camera.setZoom(camera.base(l), snap: true) }
                    }
                } label: {
                    Text(CameraController.zoomLabel(camera.zoom)).font(.inter(.subheadline, .medium)).monospacedDigit()
                        .frame(minWidth: 44, minHeight: 40).padding(.horizontal, 6)
                        .background(Self.glass, in: RoundedRectangle(cornerRadius: 8))
                }
                .disabled(busy || !project.meta.frames.isEmpty || project.meta.like?.zoom != nil)
            } else {
                Color.clear.frame(width: 44, height: 1)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal)
        .padding(.top, 8)
    }

    private static let glass = Color.black.opacity(0.62)

    private let hintText = "Hand-held light: use a tripod and a dark room, with a glossy black sphere in view.\nPinch to zoom, tap to focus (or set focus with the ◎ slider), lock, then move a hand-held light around the object between shots: low and high, all directions, same distance."

    private var domeHint: String {
        guard dome.hasOutput else { return "The light dome isn't connected yet. Connect it to the iPhone with a USB cable.\nNo dome? Choose Manual in the settings, left of the red button." }
        let what = dome.useLights && dome.lights != nil
            ? "the object (no sphere needed: the light file gives the directions)" : "the object and the sphere"
        let lit = dome.previewOn ? " with LED \(dome.previewLED + 1) on" : ""
        return "Light dome: frame \(what)\(lit). Pinch to zoom, tap or use the ◎ slider to focus, then Lock. The red button counts down \(CaptureSettings.validStartDelay(startDelay)) s, then lights each LED in turn and takes one photo per LED."
    }

    private var whiteHint: String {
        "White sheet: lay plain, matt white paper under the dome, as flat as the cloth, and focus on it. The sheet must fill the picture and look light grey, not glaring white (use the ☀ slider). Then press the red button."
    }

    private func whiteBalance(_ dome: Bool) -> [Double]? {
        dome ? PalletStore.whiteBalance ?? project.meta.like?.whiteBalance : nil
    }

    // MARK: next piece of a larger cloth

    private func loadGhost() async {
        guard let link = project.meta.follows,
              let before = Project.load(project.url.deletingLastPathComponent().appendingPathComponent(link.scan, isDirectory: true)) else { return }
        ghostName = before.meta.name
        // the photo under the LED that is on now looks most like the camera's picture
        guard let url = before.photosByLED[dome.previewLED] ?? before.frameURLs.first else { return }
        ghost = await Task.detached(priority: .userInitiated) { ImageUtils.load(url, maxPixel: 1400).map { UIImage(cgImage: $0) } }.value
    }

    /// The piece before, moved to where the cloth should lie now.
    private func faint(_ image: UIImage) -> some View {
        GeometryReader { g in
            let fit = min(g.size.width / image.size.width, g.size.height / image.size.height)
            let w = image.size.width * fit, h = image.size.height * fit
            let s: SIMD2<Double> = project.meta.follows?.shift(ratio: Double(h / w)) ?? SIMD2<Double>(0, 0)
            let x: CGFloat = g.size.width / 2 - CGFloat(s.x) * w
            let y: CGFloat = g.size.height / 2 - CGFloat(s.y) * w
            Image(uiImage: image).resizable().frame(width: w, height: h)
                .overlay { Rectangle().strokeBorder(Color.white, lineWidth: 2) }
                .opacity(0.5)
                .position(x: x, y: y)
        }
        .clipped()
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var pieceBar: some View {
        let moved = project.meta.follows?.moved ?? .left
        return VStack(spacing: 10) {
            Text("Next piece: slide the cloth \(moved.rawValue) until it covers the faint picture of “\(ghostName)”. Close is enough, the app does the rest. Keep the cloth flat.")
                .font(.inter(.footnote)).multilineTextAlignment(.center)
            HStack(spacing: 8) {
                ForEach(PieceLink.Moved.allCases) { m in
                    Button {
                        project.meta.follows?.moved = m
                        project.save()
                    } label: { pieceIcon("arrow.\(m.rawValue)", on: m == moved) }
                    .accessibilityLabel("The cloth moves \(m.rawValue)")
                }
                Spacer(minLength: 0)
                Button { ghostOn.toggle() } label: { pieceIcon(ghostOn ? "eye" : "eye.slash", on: false) }
                    .accessibilityLabel(ghostOn ? "Hide the faint picture" : "Show the faint picture")
            }
        }
        .foregroundStyle(.white)
        .padding(12).background(Self.glass, in: RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal).padding(.bottom, 8)
    }

    private func pieceIcon(_ name: String, on: Bool) -> some View {
        Image(systemName: name).font(.system(size: 17, weight: .medium))
            .frame(width: 44, height: 40)
            .background(on ? Look.blue : Color.clear, in: RoundedRectangle(cornerRadius: 8))
            .overlay { if !on { RoundedRectangle(cornerRadius: 8).strokeBorder(Look.edge) } }
            .contentShape(Rectangle())
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.inter(.footnote)).multilineTextAlignment(.center).foregroundStyle(.white)
            .padding(12).background(Self.glass, in: RoundedRectangle(cornerRadius: 8))
            .padding(.horizontal).padding(.bottom, 8)
    }

    /// Everything about the capture is behind this button: the dome or a hand-held light, the times, the LEDs.
    /// The red dot says that the dome isn't connected.
    private var settingsButton: some View {
        Button { showSettings = true } label: {
            Image(systemName: "gearshape").font(.system(size: 23, weight: .light))
                .frame(width: 56, height: 56)
                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Look.edge) }
                .overlay(alignment: .topTrailing) {
                    if domeMode && !dome.hasOutput {
                        Circle().fill(Look.shutter).frame(width: 11, height: 11).offset(x: 4, y: -4)
                    }
                }
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Capture settings")
        .accessibilityValue(domeMode ? (dome.hasOutput ? "Light dome" : "Light dome, not connected") : "Manual")
        .disabled(busy)
        .opacity(busy ? 0.4 : 1)
        .frame(width: 110, alignment: .leading)
    }

    private var controls: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                Button { focusSlider.toggle() } label: {
                    Image(systemName: focusSlider ? "scope" : "sun.max")
                        .frame(width: 40, height: 40)
                        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Look.edge) }
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(focusSlider ? "Slider sets focus; switch to brightness" : "Slider sets brightness; switch to focus")
                if focusSlider {
                    Slider(value: Binding(get: { Double(camera.lensPosition) }, set: { camera.setFocus(Float($0)) }), in: 0...1)
                        .disabled(camera.isLocked)
                    Text(camera.manualFocus ? String(format: "%.2f", camera.lensPosition) : "AF")
                        .font(.inter(.caption)).monospacedDigit().frame(width: 36)
                } else {
                    Slider(value: Binding(get: { Double(camera.exposureBias) }, set: { camera.setBias(Float($0)) }), in: -3...2)
                        .disabled(camera.isLocked)
                    Text(String(format: "%+.1f", camera.exposureBias)).font(.inter(.caption)).monospacedDigit().frame(width: 36)
                }
                Button {
                    camera.setLocked(!camera.isLocked)
                } label: {
                    Label(camera.isLocked ? "Locked" : "Lock", systemImage: camera.isLocked ? "lock.fill" : "lock.open")
                        .font(.inter(.subheadline, .medium))
                        .padding(.horizontal, 12).frame(minHeight: 40)
                        .background(camera.isLocked ? Look.blue : Color.clear, in: RoundedRectangle(cornerRadius: 8))
                        .overlay { if !camera.isLocked { RoundedRectangle(cornerRadius: 8).strokeBorder(Look.edge) } }
                        .foregroundStyle(.white)
                }
                .disabled(busy)
            }
            HStack {
                settingsButton
                Spacer()
                shutter
                Spacer()
                Group {
                    if let t = camera.lastThumbnail {
                        Image(uiImage: t).resizable().scaledToFill()
                    } else {
                        Color.white.opacity(0.15)
                    }
                }
                .frame(width: 56, height: 56).clipShape(RoundedRectangle(cornerRadius: 8))
                .frame(width: 110, alignment: .trailing)
            }
        }
        .foregroundStyle(.white)
        .padding()
        .background(Look.panel.ignoresSafeArea(edges: .bottom))
    }

    private var shutter: some View {
        Button(action: shutterTapped) {
            ZStack {
                Circle().stroke(.white, lineWidth: 2.5).frame(width: 74, height: 74)
                if (interval > 0 || domeMode) && busy {
                    RoundedRectangle(cornerRadius: 6).fill(Look.shutter).frame(width: 30, height: 30)
                } else {
                    Circle().fill(interval > 0 || domeMode ? Look.shutter : Color.white).frame(width: 62, height: 62)
                }
            }
        }
        .disabled(camera.status != .running)
    }

    private func shutterTapped() {
        // a second press stops a run or cancels the start timer
        if busy { stopInterval(); return }
        if domeMode {
            domeMessage = nil
            dome.refresh()
            guard dome.hasOutput else { showSettings = true; return }
            // With the framing LED on, focus and exposure are locked after the countdown (in startDome), when a cloth
            // over the dome keeps the room light out. Without that LED it would be dark by then, so lock now.
            dome.showPreview()
            if !dome.previewOn && !camera.isLocked { camera.setLocked(true) }
            startCountdown { startDome() }
            return
        }
        if !camera.isLocked { camera.setLocked(true) }
        if interval == 0 { shoot() } else { startCountdown { startInterval() } }
    }

    /// Start timer: counts down the chosen 5–20 s, then starts the run. stopInterval() cancels it.
    private func startCountdown(then start: @escaping () -> Void) {
        countdown = CaptureSettings.validStartDelay(startDelay)
        AudioServicesPlaySystemSound(1103)
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { t in
            countdown -= 1
            if countdown > 0 {
                AudioServicesPlaySystemSound(1103)
            } else {
                t.invalidate()
                timer = nil
                start()
            }
        }
    }

    /// Manual mode with a time between photos: one photo now, then one every `interval` seconds.
    private func startInterval() {
        running = true
        shoot()
        timer = Timer.scheduledTimer(withTimeInterval: max(1, interval), repeats: true) { _ in shoot() }
    }

    @discardableResult
    private func shoot() -> String? {
        guard let name = camera.capture() else { return nil }
        AudioServicesPlaySystemSound(1108)
        flash = true
        withAnimation(.easeOut(duration: 0.25)) { flash = false }
        return name
    }

    /// Light dome: one photo per LED, switched over MIDI (see DomeMIDI).
    private func startDome() {
        domeMessage = nil
        dome.refresh()
        guard dome.hasOutput else { showSettings = true; return }
        // lock with the framing LED still on, so exposure fits one LED
        if !camera.isLocked { camera.setLocked(true) }
        running = true
        let count = dome.ledCount
        dome.log("run started: \(count) LEDs, \(dome.settleMS) ms light, camera \(camera.exposureText)")
        domeTask = Task { @MainActor in
            camera.keepPortrait()
            // give the lock a moment to apply before the framing LED goes off
            try? await Task.sleep(for: .milliseconds(150))
            var current = 0
            let reason = await dome.runSequence(
                count: count,
                waitLit: {
                    await camera.waitForSaves(max: 1)
                    let ok = await camera.waitForFreshFrame()
                    if camera.lastFrameWait != "ok" { dome.log("frame wait: \(camera.lastFrameWait)") }
                    return ok
                },
                shoot: { n in
                    if let name = shoot() {
                        var leds = project.meta.leds ?? [:]
                        leds[name] = n
                        project.meta.leds = leds
                        dome.log("LED \(n + 1): photo \(name)")
                    } else {
                        dome.log("LED \(n + 1): no camera frame to save")
                    }
                },
                progress: { domeLED = $0; current = $0 })
            domeLED = nil
            running = false
            domeTask = nil
            switch reason {
            case .finished:
                domeMessage = dome.useLights && dome.lights != nil
                    ? "\(count) LEDs done, with light directions from \(dome.lights!.name). Tap Done to build the RTI, or the red button to capture again."
                    : "\(count) LEDs done. Tap Done to mark the sphere, or the red button to capture again."
            case .cancelled: domeMessage = "Stopped. The photos taken so far are kept."
            case .noFrames: domeMessage = "The camera stopped delivering frames at LED \(current + 1), so the run was stopped. The photos taken so far are kept."
            }
            if onScreen && domeMode { dome.showPreview() }
        }
    }

    private func stopInterval() {
        timer?.invalidate()
        timer = nil
        domeTask?.cancel()
        domeTask = nil
        domeLED = nil
        running = false
        countdown = 0
    }

    private func message(_ title: String, _ text: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "camera").font(.largeTitle.weight(.light))
            Text(title).font(.inter(.title2, .thin))
            Text(text).font(.inter(.footnote)).multilineTextAlignment(.center).foregroundStyle(Look.dim)
        }
        .foregroundStyle(.white).padding(40)
    }
}
