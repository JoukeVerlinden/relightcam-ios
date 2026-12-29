import SwiftUI
import UniformTypeIdentifiers

/// Scale and colour from the calibration pallet: put two marks on its checkered corners, 50 mm apart, and the
/// app reads the 12 patches of the colour card behind them.
struct PalletView: View {
    @Bindable var project: Project
    @State private var photo: UIImage?
    @State private var pose = PalletPose(left: [0, 0], right: [0, 0])
    @State private var poseStart: PalletPose?
    @State private var zoom: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var gestureStart: (zoom: CGFloat, pan: CGSize)?
    @State private var canvasSize: CGSize = .zero
    @State private var reading = false
    @State private var progress = 0.0
    @State private var message: String?
    @State private var reference = PalletStore.reference
    @State private var showImporter = false

    private var F: CGSize { CGSize(width: max(1, project.meta.frameWidth), height: max(1, project.meta.frameHeight)) }
    /// the calibration read from this scan's own photos
    private var own: PalletCalibration? {
        guard let c = project.meta.pallet, c.takenFrom == nil else { return nil }
        return c
    }
    private var isCurrent: Bool { own?.pose == pose }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geo in
                let G = geo.size
                let s = min(G.width / F.width, G.height / F.height) * zoom
                let o = CGPoint(x: (G.width - F.width * s) / 2 + pan.width, y: (G.height - F.height * s) / 2 + pan.height)
                ZStack {
                    Color.black
                    if let photo {
                        Image(uiImage: photo).resizable().interpolation(.medium)
                            .frame(width: F.width * s, height: F.height * s)
                            .position(x: o.x + F.width * s / 2, y: o.y + F.height * s / 2)
                        outline(s: s, o: o)
                        mark(\.left, letter: "L", s: s, o: o)
                        mark(\.right, letter: "R", s: s, o: o)
                    } else {
                        ProgressView().tint(.white)
                    }
                }
                .contentShape(Rectangle())
                .gesture(panZoomGesture)
                .onAppear { canvasSize = G }
                .onChange(of: G) { _, n in canvasSize = n }
            }
            .clipped()
            panel
        }
        .navigationTitle("Calibration pallet")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { referenceMenu }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.commaSeparatedText, .plainText]) { result in
            if case .success(let url) = result { importReference(url) }
        }
        .task { await prepare() }
    }

    // MARK: canvas

    /// where the app expects the 12 patches, for the marks as they are now
    private func outline(s: CGFloat, o: CGPoint) -> some View {
        Canvas { ctx, _ in
            guard pose.isValid else { return }
            func at(_ p: [Double]) -> CGPoint { CGPoint(x: o.x + p[0] * s, y: o.y + p[1] * s) }
            var line = Path()
            line.move(to: at(pose.left))
            line.addLine(to: at(pose.right))
            ctx.stroke(line, with: .color(.yellow), lineWidth: 1)
            for i in 0..<PalletLayout.patchCount {
                var p = Path()
                p.addLines(pose.patchCorners(i).map(at))
                p.closeSubpath()
                ctx.stroke(p, with: .color(.yellow), lineWidth: i == 0 ? 2.5 : 1)
            }
        }
        .allowsHitTesting(false)
    }

    /// A crosshair on one mark. It moves along with the finger from wherever it was grabbed, so the finger
    /// doesn't have to cover the mark.
    private func mark(_ key: WritableKeyPath<PalletPose, [Double]>, letter: String, s: CGFloat, o: CGPoint) -> some View {
        let p = pose[keyPath: key]
        return ZStack {
            Circle().fill(Color.yellow.opacity(0.08))
            Circle().stroke(Color.yellow, lineWidth: 2)
            Rectangle().fill(Color.yellow).frame(width: 1, height: 26)
            Rectangle().fill(Color.yellow).frame(width: 26, height: 1)
            Text(letter).font(.caption.bold()).foregroundStyle(.black)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(Color.yellow, in: Capsule())
                .offset(y: -38)
        }
        .frame(width: 56, height: 56)
        .contentShape(Circle())
        .position(x: o.x + p[0] * s, y: o.y + p[1] * s)
        .gesture(DragGesture(minimumDistance: 1).onChanged { v in
            let start = poseStart ?? pose
            poseStart = start
            let q = start[keyPath: key]
            pose[keyPath: key] = [min(max(q[0] + v.translation.width / s, 0), F.width),
                                  min(max(q[1] + v.translation.height / s, 0), F.height)]
        }.onEnded { _ in poseStart = nil })
        .accessibilityLabel(letter == "L" ? "Left mark, on the hook side" : "Right mark")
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

    // MARK: panel

    private var panel: some View {
        VStack(alignment: .leading, spacing: 10) {
            if reading {
                ProgressView(value: progress) { Text("Reading the colour card…").font(.footnote) }
            } else if let c = own, isCurrent {
                PalletResult(calibration: c, frameWidth: project.meta.frameWidth, isReference: isReference)
            } else {
                Text("Drag L and R onto the two checkered corners at the tip of the pallet, L on the side of the hook. The 12 yellow squares should then cover the colour patches. Pinch to zoom in.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let message, !reading {
                Label(message, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange)
            }
            HStack {
                Button { zoomToMarks() } label: { Label("Zoom to marks", systemImage: "scope") }
                    .buttonStyle(.bordered)
                Spacer()
                Button { Task { await read() } } label: { Label("Read pallet", systemImage: "eyedropper") }
                    .buttonStyle(.borderedProminent)
                    .disabled(photo == nil || reading || !pose.isValid)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .background(.bar)
    }

    private var referenceMenu: some View {
        Menu {
            Section(reference.map { "Reference: \($0.name)" } ?? "No reference colours yet") {
                Button { showImporter = true } label: { Label("Import measured values (.csv)", systemImage: "doc.badge.plus") }
                Button { useAsReference() } label: { Label("Use this scan as the reference", systemImage: "pin") }
                    .disabled(!isCurrent || (own?.observed.isEmpty ?? true))
                if reference != nil {
                    Button(role: .destructive) {
                        PalletStore.whiteBalance = nil
                        setReference(nil)
                    } label: { Label("Forget the reference", systemImage: "pin.slash") }
                }
            }
            if project.meta.pallet != nil {
                Button(role: .destructive) {
                    project.meta.pallet = nil
                    message = nil
                    project.save()
                } label: { Label("Remove this scan's calibration", systemImage: "trash") }
            }
        } label: { Label("Reference colours", systemImage: "paintpalette") }
        .disabled(reading)
    }

    // MARK: work

    /// This scan is itself the reference, so there is nothing to correct it to.
    private var isReference: Bool {
        guard let reference, !reference.measured else { return false }
        return reference.name == project.meta.name
    }

    private func prepare() async {
        let w = F.width, h = F.height
        pose = project.meta.pallet?.pose ?? PalletPose(left: [w * 0.4, h * 0.45], right: [w * 0.6, h * 0.45])
        // the photo lit from the highest lamp shows the pallet with the least shadow
        let hs = project.meta.highlights ?? []
        let best = project.usableIndices.max { hs[$0].dir[2] < hs[$1].dir[2] } ?? 0
        let urls = project.frameURLs
        guard urls.indices.contains(best) else { return }
        let url = urls[best]
        photo = await Task.detached(priority: .userInitiated) {
            ImageUtils.load(url, maxPixel: 3072).map { UIImage(cgImage: $0) }
        }.value
        if photo == nil { message = "Cannot open \(url.lastPathComponent)." }
    }

    private func read() async {
        let hs = project.meta.highlights ?? []
        let choice = PalletReader.framesForColour(project.usableIndices.map { ($0, hs[$0].dir) })
        let urls = choice.indices.map { project.frameURLs[$0] }
        let marks = pose, width = project.meta.frameWidth, ref = isReference ? nil : reference
        reading = true
        progress = 0
        message = nil
        defer { reading = false }
        do {
            let r = try await Task.detached(priority: .userInitiated) {
                try PalletReader.read(photos: urls, frameWidth: width, pose: marks, reference: ref) { p in
                    Task { @MainActor in progress = p }
                }
            }.value
            pose = r.calibration.pose
            store(r.calibration)
            if let problem = r.problem {
                message = problem
            } else if urls.isEmpty {
                message = "Only the scale was read. Do step 1 (light directions) first to read the colours too."
            } else if !choice.highOnly {
                message = "Fewer than 4 photos are lit from above 40°, so the shadow of the handle may fall on the card."
            }
        } catch {
            message = error.localizedDescription
        }
    }

    private func store(_ c: PalletCalibration) {
        project.meta.pallet = c
        project.save()
        // the dome's LEDs are the same in every scan; a hand-held lamp may not be
        if !c.observed.isEmpty, project.meta.leds != nil, let wb = project.meta.setup?.whiteBalance { PalletStore.whiteBalance = wb }
    }

    private func setReference(_ r: CardReference?) {
        PalletStore.reference = r
        reference = r
        guard var c = own, !c.observed.isEmpty else { return }
        c.reference = isReference ? nil : r
        c.fit = nil
        c.date = Date()
        message = nil
        if let use = c.reference {
            do { c.fit = try ColorFit.fit(observed: c.observed, reference: use) } catch { message = error.localizedDescription }
        }
        project.meta.pallet = c
        project.save()
    }

    private func useAsReference() {
        guard let c = own, !c.observed.isEmpty else { return }
        setReference(.fromScan(c.observed, name: project.meta.name))
    }

    private func importReference(_ url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        do {
            let data = try Data(contentsOf: url)
            guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252) else {
                throw RelightError.invalid("\(url.lastPathComponent) isn't a text file.")
            }
            setReference(try CardReference.parse(csv: text, name: url.deletingPathExtension().lastPathComponent))
        } catch {
            message = error.localizedDescription
        }
    }

    private func zoomToMarks() {
        let G = canvasSize
        guard G.width > 0, pose.isValid else { return }
        let s0 = min(G.width / F.width, G.height / F.height)
        let s = 0.6 * min(G.width, G.height) / pose.markDistancePX
        withAnimation {
            zoom = min(max(1, s / s0), 40)
            let sz = s0 * zoom
            pan = CGSize(width: (F.width / 2 - (pose.left[0] + pose.right[0]) / 2) * sz,
                         height: (F.height / 2 - (pose.left[1] + pose.right[1]) / 2) * sz)
        }
    }
}

/// Scale, the 12 patches (as photographed, corrected, as they should be) and the remaining colour difference.
private struct PalletResult: View {
    let calibration: PalletCalibration
    let frameWidth: Int
    let isReference: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(String(format: "50 mm = %.0f px · %.4f mm per pixel · photo is %.0f mm wide",
                        calibration.pose.markDistancePX, calibration.mmPerPixel, calibration.mmPerPixel * Double(frameWidth)))
                .font(.subheadline.bold())
            if !calibration.observed.isEmpty {
                HStack(spacing: 3) {
                    ForEach(calibration.observed.indices, id: \.self) { i in
                        VStack(spacing: 0) {
                            swatch(calibration.observed[i])
                            if let f = calibration.fit, let r = calibration.reference {
                                swatch(f.apply(calibration.observed[i]))
                                swatch(ColorMath.linear(lab: r.lab[i]).map { $0 * exposure(r) })
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 3))
                        .accessibilityLabel(PalletLayout.names[i])
                    }
                }
                Text(caption).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var caption: String {
        guard let f = calibration.fit, let r = calibration.reference else {
            return isReference
                ? "This scan is the reference for later scans. That makes scans comparable, but it isn't absolute colour."
                : "Colours read from \(calibration.photosUsed) photos. To correct them, import the card's measured values or use this scan as the reference (palette button)."
        }
        let numbers = String(format: "Colour difference ΔE00: median %.1f, worst %.1f (%.1f before). ", f.median, f.worst, f.medianBefore)
        return numbers + "Top to bottom: photo, corrected, reference. Each patch was tested with a correction made from the other 11. "
            + (r.measured ? "Reference: \(r.name)." : "Compared with your scan \(r.name), so not absolute colour.")
    }

    /// shows the reference at the photo's exposure
    private func exposure(_ r: CardReference) -> Double {
        ColorMath.luminance(calibration.observed[0]) / max(ColorMath.luminance(ColorMath.linear(lab: r.lab[0])), 1e-6)
    }

    private func swatch(_ rgb: [Double]) -> some View {
        let v = rgb.map { min(max($0, 0), 1) }
        return Color(.sRGBLinear, red: v[0], green: v[1], blue: v[2]).frame(height: 14)
    }
}

/// The pallet's part of the project screen.
struct PalletSection: View {
    @Bindable var project: Project
    @Binding var open: Bool
    @Environment(ProjectStore.self) private var store
    @State private var refused = false

    /// scans with the pallet in view, whose calibration this scan can take over
    private var sources: [Project] {
        store.projects.filter { $0 != project && $0.meta.pallet != nil && $0.meta.pallet?.takenFrom == nil }
    }

    /// the RTI was built before the calibration, or still has a correction that has been removed
    private var needsRebuild: Bool {
        guard project.hasRTI, let rti = project.meta.rti else { return false }
        guard let c = project.meta.pallet else { return rti.colour != nil }
        return rti.date < c.date
    }

    var body: some View {
        Section {
            if let c = project.meta.pallet {
                VStack(alignment: .leading, spacing: 4) {
                    Text(String(format: "%.4f mm per pixel", c.mmPerPixel)).font(.headline)
                    Text(status(c)).font(.caption).foregroundStyle(.secondary)
                }
            }
            if needsRebuild {
                Label("Rebuild the RTI to apply this.", systemImage: "arrow.clockwise").font(.footnote).foregroundStyle(.orange)
            }
            Button { open = true } label: {
                Label(project.meta.pallet == nil ? "Mark the pallet" : "Adjust the pallet", systemImage: "ruler")
            }
            .disabled(project.meta.frames.isEmpty)
            if !sources.isEmpty {
                Menu {
                    ForEach(sources) { p in
                        Button(p.meta.name) { refused = !project.takePallet(from: p) }
                    }
                } label: { Label("Use the calibration of another scan", systemImage: "square.on.square") }
                .disabled(project.meta.frames.isEmpty)
                .alert("Can't use that calibration", isPresented: $refused) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text("Both scans must be taken with this app's camera, at the same zoom and photo size. Scan the pallet again with the settings of this scan.")
                }
            }
        } header: { Text("Calibration pallet (optional)") } footer: {
            Text("Gives the RTI its real size and corrected colours. Scan once with the pallet in view, take it out, and use that calibration for the next scans with the same zoom and height.")
        }
    }

    private func status(_ c: PalletCalibration) -> String {
        var s = c.takenFrom.map { "Scale from \($0). " } ?? "Scale from the 50 mm marks. "
        if let f = c.fit, let r = c.reference {
            s += String(format: "Colours corrected, median ΔE00 %.1f", f.median) + (r.measured ? "." : " compared with \(r.name).")
        } else if c.takenFrom != nil {
            s += "Colours not corrected: that scan has no correction, or its white balance was different."
        } else {
            s += "Colours not corrected."
        }
        return s
    }
}
