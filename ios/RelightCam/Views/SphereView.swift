import SwiftUI

/// Place a circle on the reflective sphere (over the max-composite of all photos, like RelightLab),
/// then detect the highlight in every photo.
struct SphereView: View {
    @Bindable var project: Project
    @State private var composite: UIImage?
    @State private var compositeProgress = 0.0
    @State private var circle = SphereCircle(cx: 0, cy: 0, r: 0)
    @State private var zoom: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var gestureStart: (zoom: CGFloat, pan: CGSize)?
    @State private var circleStart: SphereCircle?
    @State private var detecting = false
    @State private var detectProgress = 0.0
    @State private var canvasSize: CGSize = .zero

    private var F: CGSize { CGSize(width: max(1, project.meta.frameWidth), height: max(1, project.meta.frameHeight)) }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geo in
                let G = geo.size
                let s0 = min(G.width / F.width, G.height / F.height)
                let s = s0 * zoom
                let o = CGPoint(x: (G.width - F.width * s) / 2 + pan.width, y: (G.height - F.height * s) / 2 + pan.height)
                let c = CGPoint(x: o.x + circle.cx * s, y: o.y + circle.cy * s)
                ZStack {
                    Look.page
                    if let composite {
                        Image(uiImage: composite).resizable().interpolation(.medium)
                            .frame(width: F.width * s, height: F.height * s)
                            .position(x: o.x + F.width * s / 2, y: o.y + F.height * s / 2)
                    } else {
                        ProgressView(value: compositeProgress) { Text("Combining photos…").font(.inter(.footnote)) }
                            .foregroundStyle(Look.ink).padding(40)
                    }
                    if let hs = project.meta.highlights, hs.count == project.meta.frames.count, project.meta.sphere == circle {
                        let ex = Set(project.meta.excluded)
                        ForEach(hs.indices, id: \.self) { i in
                            if hs[i].valid {
                                Circle().stroke(ex.contains(i) ? Color.gray : Look.ray, lineWidth: 2)
                                    .frame(width: 9, height: 9).overPhoto()
                                    .position(x: o.x + hs[i].x * s, y: o.y + hs[i].y * s)
                                    .allowsHitTesting(false)
                            }
                        }
                    }
                    if composite != nil {
                        // search area used by the detector
                        Circle().stroke(Color.white.opacity(0.8), style: StrokeStyle(lineWidth: 1, dash: [4, 4])).overPhoto()
                            .frame(width: 2 * circle.r * sin(LightDetector.maxAngle) * s, height: 2 * circle.r * sin(LightDetector.maxAngle) * s)
                            .position(c).allowsHitTesting(false)
                        Circle().stroke(Color.white, lineWidth: 2).overPhoto()
                            .background(Circle().fill(Color.white.opacity(0.08)))
                            .frame(width: 2 * circle.r * s, height: 2 * circle.r * s)
                            .contentShape(Circle())
                            .position(c)
                            .gesture(DragGesture().onChanged { v in
                                if circleStart == nil { circleStart = circle }
                                circle.cx = circleStart!.cx + v.translation.width / s
                                circle.cy = circleStart!.cy + v.translation.height / s
                            }.onEnded { _ in circleStart = nil })
                        Circle().fill(Look.blue).frame(width: 28, height: 28)
                            .overlay(Circle().strokeBorder(.white, lineWidth: 1.5))
                            .overlay(Image(systemName: "arrow.left.and.right").font(.caption2.bold()).foregroundStyle(.white))
                            .position(x: c.x + circle.r * s, y: c.y)
                            .gesture(DragGesture(coordinateSpace: .named("canvas")).onChanged { v in
                                let d = hypot(v.location.x - c.x, v.location.y - c.y)
                                circle.r = max(4, d / s)
                            })
                    }
                }
                .coordinateSpace(name: "canvas")
                .contentShape(Rectangle())
                .gesture(panZoomGesture)
                .onAppear { canvasSize = G }
                .onChange(of: G) { _, n in canvasSize = n }
            }
            .clipped()
            panel
        }
        .navigationTitle("Sphere and lights")
        .navigationBarTitleDisplayMode(.inline)
        .greyRoom()
        .task { await prepare() }
        .onDisappear { project.save() }
    }

    private var panGesture: some Gesture {
        DragGesture().onChanged { v in
            if gestureStart == nil { gestureStart = (zoom, pan) }
            pan = CGSize(width: gestureStart!.pan.width + v.translation.width, height: gestureStart!.pan.height + v.translation.height)
        }.onEnded { _ in gestureStart = nil }
    }

    private var panZoomGesture: some Gesture {
        SimultaneousGesture(panGesture, MagnifyGesture().onChanged { v in
            if gestureStart == nil { gestureStart = (zoom, pan) }
            let z = min(max(gestureStart!.zoom * v.magnification, 1), 40)
            let f = z / gestureStart!.zoom
            zoom = z
            pan = CGSize(width: gestureStart!.pan.width * f, height: gestureStart!.pan.height * f)
        }.onEnded { _ in gestureStart = nil })
    }

    private var panel: some View {
        VStack(spacing: 10) {
            if detecting {
                ProgressView(value: detectProgress) { Text("Finding highlights…").font(.inter(.footnote)) }
            } else if let hs = project.meta.highlights, hs.count == project.meta.frames.count, project.meta.sphere == circle {
                HStack(spacing: 12) {
                    LightPlan(directions: project.lightDirections, grey: Set(project.meta.excluded)).frame(width: 96, height: 96)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(project.usableIndices.count) of \(hs.count) photos have a usable highlight").font(.inter(.subheadline, .semibold)).foregroundStyle(Look.ink)
                        Text("Blue rings mark highlights. If any sit off the sphere's reflection, refine the circle and detect again, or leave photos out under Photos.").hint()
                    }
                }
            } else {
                Text("Drag the circle onto the shiny sphere and drag the handle to match its edge. Pinch to zoom in for precision.").hint()
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Text("Sphere diameter").font(.inter(.footnote)).foregroundStyle(Look.ink)
                TextField("mm", value: $project.meta.sphereDiameterMM, format: .number.precision(.fractionLength(0...1)))
                    .keyboardType(.decimalPad).textFieldStyle(.roundedBorder).frame(width: 80)
                    .onSubmit { project.save() }
                Text("mm").font(.inter(.footnote)).foregroundStyle(Look.dim)
                Spacer()
                Text("gives real size for the 3D viewer").font(.inter(.caption2)).foregroundStyle(Look.dim)
            }
            HStack {
                Button { zoomToSphere() } label: { Label("Zoom to sphere", systemImage: "scope") }
                    .buttonStyle(.box)
                Spacer()
                Button { Task { await detect() } } label: { Label("Detect lights", systemImage: "light.max") }
                    .buttonStyle(.boxMain)
                    .disabled(composite == nil || detecting || circle.r < 4)
            }
        }
        .padding()
        .background(Look.panel)
    }

    private func zoomToSphere() {
        let G = canvasSize
        guard G.width > 0 else { return }
        let s0 = min(G.width / F.width, G.height / F.height)
        let s = 0.7 * min(G.width, G.height) / (2 * circle.r)
        withAnimation {
            zoom = max(1, s / s0)
            let sz = s0 * zoom
            pan = CGSize(width: (F.width / 2 - circle.cx) * sz, height: (F.height / 2 - circle.cy) * sz)
        }
    }

    private func prepare() async {
        circle = project.meta.sphere ?? SphereCircle(cx: F.width * 0.15, cy: F.height * 0.18, r: min(F.width, F.height) * 0.08)
        let urls = project.frameURLs
        let compURL = project.compositeURL
        if project.meta.compositeCount == urls.count, let img = UIImage(contentsOfFile: compURL.path) {
            composite = img
            return
        }
        let img: CGImage? = await Task.detached(priority: .userInitiated) {
            let cg = LightDetector.maxComposite(frames: urls, maxSide: 3072) { p in
                Task { @MainActor in compositeProgress = p }
            }
            if let cg { try? ImageUtils.write(cg, to: compURL, quality: 0.9) }
            return cg
        }.value
        if let img {
            composite = UIImage(cgImage: img)
            project.meta.compositeCount = urls.count
            project.save()
        }
    }

    private func detect() async {
        detecting = true
        detectProgress = 0
        let sphere = circle
        let urls = project.frameURLs
        let fw = project.meta.frameWidth, fh = project.meta.frameHeight
        let results = await Task.detached(priority: .userInitiated) {
            LightDetector.detectAll(frames: urls, sphere: sphere, frameWidth: fw, frameHeight: fh) { p in
                Task { @MainActor in detectProgress = p }
            }
        }.value
        project.meta.sphere = sphere
        project.meta.highlights = results
        project.meta.lightsFrom = nil
        project.meta.excluded = []
        project.save()
        detecting = false
    }
}
